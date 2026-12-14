-- ══════════════════════════════════════════════════════════════════════════
-- 05_catalogo_precio_tpv.sql  —  F2: catálogo y venta devuelven el precio de
--                                lista resuelto por TPV.
--
-- Plan:      tasks/plan_listas_precios_tpv.md  (§2 regla de resolución, §3.3)
-- Contrato:  sql_updates/listas_precio_tpv/00_contrato.md  (§2 y §5)
--
-- QUÉ HACE
--   Cada función de catálogo/venta añade a su resultado, además de lo que ya
--   devolvía:
--       precio_lista_cup  numeric   -- precio EFECTIVO del TPV (lista o general)
--       precio_lista_usd  numeric   -- precio EFECTIVO del TPV (lista o general)
--       origen_precio     text      -- 'lista' | 'general'
--       id_lista          bigint    -- lista aplicada, o NULL
--   El precio base que ya devolvía cada función NO cambia: el cliente lo usa
--   como «General». Nunca se reimplementa la regla de listas: se llama UNA vez
--   por consulta a public.fn_resolver_precio_tpv(p_id_tpv, ids) y se une por
--   (id_producto). No hay llamadas al resolvedor por fila.
--
--   REGLA EXACTA DE LAS CUATRO COLUMNAS NUEVAS
--     origen_precio = 'lista'   -> precio_lista_usd/cup = el de la LISTA
--                                  (y `cup` es NULL si la tienda no tiene tasa
--                                  USD->CUP vigente, D15: no se usa el general
--                                  como respaldo). id_lista = la lista.
--     origen_precio = 'general' -> precio_lista_usd/cup = EXACTAMENTE el
--                                  precio general que ya devuelve la función
--                                  (`precio_venta` / `precio_actual` / el USD
--                                  general de la vista). id_lista = NULL.
--   El precio general NO se recalcula a partir de la tasa actual: es un valor
--   guardado y el resolvedor sólo lo devuelve en `usd_general`/`cup_general`.
--   Por eso, cuando el origen es 'general', se copia el precio general de la
--   propia función y no `items[].cup` del resolvedor: así, sin lista, el
--   resultado es idéntico al de antes de esta migración.
--   Si el resolvedor no emitiera fila para un producto (producto de otra
--   tienda, TPV sin lista, fallo), el resultado cae en la rama 'general'.
--
-- DEPENDENCIAS (aplicar en este orden):
--   01_tablas_listas_precio.sql      -> tablas app_dat_lista_precio*
--   02_helpers_listas_precio.sql     -> fn_lista_precio_* (redondeo, tasa...)
--   03_rpc_gestion_listas.sql        -> RPC de gestión (no usadas aquí)
--   04_rpc_lectura_tpv.sql           -> fn_lista_precio_tpv + fn_resolver_precio_tpv
--   05_catalogo_precio_tpv.sql       -> ESTE ARCHIVO
--   Si 04 no está aplicado, este archivo se crea igual (plpgsql no resuelve
--   cuerpos al crear) pero las funciones fallan en ejecución.
--
-- NOTAS DE IMPLEMENTACIÓN
--   * `create or replace` de una función existente repite los DEFAULT exactos
--     de pg_get_function_arguments (no de pg_get_function_identity_arguments,
--     que los oculta): 42P13 si desaparecen.
--   * `fn_productos_cocina_tpv`, `fn_ofertas_tpv`, `fn_top_productos_tpv` y
--     `fn_listar_servicentro_productos` devuelven `record` con
--     RETURNS TABLE(...): añadir columnas CAMBIA el tipo de retorno y
--     `create or replace` falla (42P13 «cannot change return type»). Por eso
--     se hace `drop function if exists` + `create`; las cuatro conservan
--     nombre, argumentos y DEFAULT, así que el cliente viejo sigue llamando
--     igual. Los cuatro nuevos campos van AL FINAL del TABLE, para no romper a
--     quien lea por posición.
--   * Las versiones nuevas (`_v2`, `_v4`) NO tocan la función original.
--   * `search_path`: los cuerpos que conservan referencias sin calificar
--     (`app_dat_*`, `unaccent`, `fn_stock_producto_almacen`) usan
--     `pg_catalog, public`, que es lo que ya tenían en la práctica
--     (`public`, o `''` + `set_config('search_path','public, pg_catalog')`).
--     Los cuerpos nuevos, totalmente calificados, usan solo `pg_catalog`.
--     Se elimina el `set_config(..., is_local => false)` de las versiones
--     viejas: dejaba `public` en el search_path de la SESIÓN para el resto de
--     la transacción (fuga entre llamadas del mismo pool).
--   * Carnaval y marketplace NO se tocan. `fn_registrar_venta_v3`,
--     producto-v1, mesa y pendientes tampoco: aceptan el precio del cliente.
--
-- IDEMPOTENTE: se puede reaplicar completo (create or replace / drop if exists
-- + create). Todo va en una transacción.
-- ══════════════════════════════════════════════════════════════════════════

begin;

-- ══════════════════════════════════════════════════════════════════════════
-- 1) get_productos_by_categoria_tpv_search_meta_v4  (nueva; catálogo del TPV)
--    Base: get_productos_by_categoria_tpv_search_meta_v3
--    Mismo contrato de entrada. Se añaden las 4 columnas al final.
-- ══════════════════════════════════════════════════════════════════════════
create or replace function public.get_productos_by_categoria_tpv_search_meta_v4(
    id_categoria_param     bigint,
    id_tienda_param        bigint,
    id_tpv_param           bigint,
    text_search            text,
    solo_disponibles_param boolean default false
)
returns table(
    id_producto         bigint,
    sku                 text,
    denominacion        text,
    descripcion         text,
    um                  text,
    es_refrigerado      boolean,
    es_fragil           boolean,
    es_vendible         boolean,
    codigo_barras       text,
    id_subcategoria     bigint,
    subcategoria_nombre text,
    id_categoria        bigint,
    categoria_nombre    text,
    precio_venta        numeric,
    imagen              text,
    stock_disponible    numeric,
    tiene_stock         boolean,
    metadata            jsonb,
    precio_lista_cup    numeric,
    precio_lista_usd    numeric,
    origen_precio       text,
    id_lista            bigint
)
language plpgsql
security definer
set search_path to 'pg_catalog', 'public'
as $function$
DECLARE
    tiene_suscripcion_activa BOOLEAN := FALSE;
    primer_producto          RECORD;
    primera_subcategoria     RECORD;
    primera_categoria        RECORD;
    v_text_search            TEXT := NULLIF(trim(text_search), '');
    v_id_almacen             bigint;
BEGIN
    PERFORM public.check_user_has_access_to_tienda(id_tienda_param);

    SELECT EXISTS(
        SELECT 1
          FROM public.app_suscripciones
         WHERE id_tienda = id_tienda_param
           AND estado = 1
           AND (fecha_fin IS NULL OR fecha_fin > now())
         ORDER BY created_at DESC
         LIMIT 1
    ) INTO tiene_suscripcion_activa;

    IF NOT tiene_suscripcion_activa THEN
        SELECT p.id, p.sku, p.um, p.es_refrigerado, p.es_fragil, p.es_vendible,
               p.codigo_barras, p.imagen, p.es_elaborado, p.es_servicio
          INTO primer_producto
          FROM public.app_dat_producto p
         WHERE p.id_tienda = id_tienda_param
         LIMIT 1;

        SELECT sc.id, sc.denominacion
          INTO primera_subcategoria
          FROM public.app_dat_subcategorias sc
         WHERE sc.idcategoria = id_categoria_param
         LIMIT 1;

        SELECT c.id, c.denominacion
          INTO primera_categoria
          FROM public.app_dat_categoria c
         WHERE c.id = id_categoria_param;

        IF primer_producto IS NULL THEN
            primer_producto.id            := 999999;
            primer_producto.sku           := 'CONTACT-ADMIN';
            primer_producto.um            := 'Unidad';
            primer_producto.es_refrigerado:= FALSE;
            primer_producto.es_fragil     := FALSE;
            primer_producto.es_vendible   := FALSE;
            primer_producto.codigo_barras := '';
            primer_producto.imagen        := '';
            primer_producto.es_elaborado  := FALSE;
            primer_producto.es_servicio   := TRUE;
        END IF;

        IF primera_subcategoria IS NULL THEN
            primera_subcategoria.id          := 999999;
            primera_subcategoria.denominacion:= 'Administracion';
        END IF;

        IF primera_categoria IS NULL THEN
            primera_categoria.id           := COALESCE(id_categoria_param, 999999);
            primera_categoria.denominacion := 'Administracion';
        END IF;

        RETURN QUERY
        SELECT primer_producto.id::bigint,
               COALESCE(primer_producto.sku, 'CONTACT-ADMIN')::text,
               'CONTACTAR VIA WHATSAPP AL 53765120 O supportinvenntia@gmail.com'::text,
               'escribir a soporteinventtia@gmail.com o via whatsapp al 53765120'::text,
               COALESCE(primer_producto.um, 'Unidad')::text,
               COALESCE(primer_producto.es_refrigerado, FALSE)::boolean,
               COALESCE(primer_producto.es_fragil, FALSE)::boolean,
               FALSE::boolean,
               COALESCE(primer_producto.codigo_barras, '')::text,
               primera_subcategoria.id::bigint,
               primera_subcategoria.denominacion::text,
               primera_categoria.id::bigint,
               primera_categoria.denominacion::text,
               0::numeric,
               COALESCE(primer_producto.imagen, '')::text,
               0::numeric,
               FALSE::boolean,
               jsonb_build_object(
                   'es_elaborado',       COALESCE(primer_producto.es_elaborado, FALSE),
                   'es_servicio',        COALESCE(primer_producto.es_servicio, TRUE),
                   'es_paquete',         FALSE,
                   'reservado_carnaval', 0
               ),
               -- Sin suscripción no hay catálogo: precio resuelto en cero.
               0::numeric,
               0::numeric,
               'general'::text,
               NULL::bigint;

        RETURN;
    END IF;

    SELECT t.id_almacen
      INTO v_id_almacen
      FROM public.app_dat_tpv t
     WHERE t.id = id_tpv_param
       AND t.id_tienda = id_tienda_param;

    IF v_id_almacen IS NULL THEN
        RETURN;
    END IF;

    RETURN QUERY
    WITH catalogo AS (
        SELECT p.id::bigint                                        AS id_producto,
               p.sku::text                                         AS sku,
               p.denominacion::text                                AS denominacion,
               p.descripcion::text                                 AS descripcion,
               p.um::text                                          AS um,
               p.es_refrigerado::boolean                           AS es_refrigerado,
               p.es_fragil::boolean                                AS es_fragil,
               p.es_vendible::boolean                              AS es_vendible,
               p.codigo_barras::text                               AS codigo_barras,
               sc.id::bigint                                       AS id_subcategoria,
               sc.denominacion::text                               AS subcategoria_nombre,
               c.id::bigint                                        AS id_categoria,
               c.denominacion::text                                AS categoria_nombre,
               COALESCE(pv.precio_venta_cup, 0)::numeric           AS precio_venta,
               pv.precio_venta_usd::numeric                        AS precio_venta_usd,
               p.imagen::text                                      AS imagen,
               COALESCE((
                   SELECT sum(ip.cantidad_final)
                     FROM public.app_dat_inventario_productos ip
                     JOIN public.app_dat_layout_almacen la ON la.id = ip.id_ubicacion
                    WHERE ip.id_producto = p.id
                      AND la.id_almacen = v_id_almacen
                      AND ip.cantidad_final > 0
                      AND ip.id = (
                          SELECT max(ip2.id)
                            FROM public.app_dat_inventario_productos ip2
                           WHERE ip2.id_producto = ip.id_producto
                             AND COALESCE(ip2.id_variante, 0)         = COALESCE(ip.id_variante, 0)
                             AND COALESCE(ip2.id_opcion_variante, 0)  = COALESCE(ip.id_opcion_variante, 0)
                             AND COALESCE(ip2.id_presentacion, 0)     = COALESCE(ip.id_presentacion, 0)
                             AND COALESCE(ip2.id_ubicacion, 0)        = COALESCE(ip.id_ubicacion, 0)
                      )
               ), 0)::numeric                                      AS stock_disponible,
               COALESCE((
                   SELECT CASE WHEN sum(ip.cantidad_final) > 0 THEN true ELSE false END
                     FROM public.app_dat_inventario_productos ip
                     JOIN public.app_dat_layout_almacen la ON la.id = ip.id_ubicacion
                    WHERE ip.id_producto = p.id
                      AND la.id_almacen = v_id_almacen
                      AND ip.cantidad_final > 0
                      AND ip.id = (
                          SELECT max(ip2.id)
                            FROM public.app_dat_inventario_productos ip2
                           WHERE ip2.id_producto = ip.id_producto
                             AND COALESCE(ip2.id_variante, 0)         = COALESCE(ip.id_variante, 0)
                             AND COALESCE(ip2.id_opcion_variante, 0)  = COALESCE(ip.id_opcion_variante, 0)
                             AND COALESCE(ip2.id_presentacion, 0)     = COALESCE(ip.id_presentacion, 0)
                             AND COALESCE(ip2.id_ubicacion, 0)        = COALESCE(ip.id_ubicacion, 0)
                      )
               ), false)::boolean                                  AS tiene_stock,
               jsonb_build_object(
                   'es_elaborado',       p.es_elaborado,
                   'es_servicio',        p.es_servicio,
                   'es_paquete',         p.es_paquete,
                   'reservado_carnaval', COALESCE((
                       SELECT sum(cart.quantity)
                         FROM public.relation_products_carnaval rpc
                         JOIN carnavalapp."Carrito" cart ON cart.product_id = rpc.id_producto_carnaval
                        WHERE rpc.id_producto = p.id
                   ), 0)
               ) || public.fn_catalogo_stock_meta(p.id, v_id_almacen)  AS metadata
          FROM public.app_dat_producto p
          JOIN public.app_dat_productos_subcategorias ps ON p.id = ps.id_producto
          JOIN public.app_dat_subcategorias sc ON ps.id_sub_categoria = sc.id
          JOIN public.app_dat_categoria c ON sc.idcategoria = c.id
          LEFT JOIN LATERAL (
              SELECT pv_inner.precio_venta_cup, pv_inner.precio_venta_usd
                FROM public.app_v_precio_venta_vigente pv_inner
               WHERE pv_inner.id_producto = p.id
                 AND (pv_inner.id_variante IS NULL OR pv_inner.id_variante = 0)
                 AND (pv_inner.fecha_hasta IS NULL OR pv_inner.fecha_hasta >= CURRENT_DATE)
               ORDER BY pv_inner.fecha_desde DESC
               LIMIT 1
          ) pv ON TRUE
         WHERE p.id_tienda = id_tienda_param
           AND p.es_vendible = true
           AND c.visible_vendedor = true
           AND (id_categoria_param IS NULL OR c.id = id_categoria_param)
           AND (
                 v_text_search IS NULL
                 OR public.unaccent(p.denominacion) ILIKE public.unaccent('%' || v_text_search || '%')
                 OR public.unaccent(p.descripcion)  ILIKE public.unaccent('%' || v_text_search || '%')
                 OR public.unaccent(p.sku)          ILIKE public.unaccent('%' || v_text_search || '%')
               )
           AND EXISTS (
                 SELECT 1
                   FROM public.app_dat_inventario_productos ip
                   JOIN public.app_dat_layout_almacen la ON la.id = ip.id_ubicacion
                  WHERE ip.id_producto = p.id
                    AND la.id_almacen = v_id_almacen
                    AND (
                          NOT solo_disponibles_param
                          OR (
                              ip.cantidad_final > 0
                              AND ip.id = (
                                  SELECT max(ip2.id)
                                    FROM public.app_dat_inventario_productos ip2
                                   WHERE ip2.id_producto = ip.id_producto
                                     AND COALESCE(ip2.id_variante, 0)        = COALESCE(ip.id_variante, 0)
                                     AND COALESCE(ip2.id_opcion_variante, 0) = COALESCE(ip.id_opcion_variante, 0)
                                     AND COALESCE(ip2.id_presentacion, 0)    = COALESCE(ip.id_presentacion, 0)
                                     AND COALESCE(ip2.id_ubicacion, 0)       = COALESCE(ip.id_ubicacion, 0)
                              )
                          )
                    )
               )
    ),
    -- UNA sola llamada al resolvedor para todo el catálogo de la consulta.
    -- MATERIALIZED garantiza que se evalúe una vez, no una por fila.
    resuelto AS MATERIALIZED (
        SELECT public.fn_resolver_precio_tpv(
                   id_tpv_param,
                   ARRAY(SELECT c.id_producto FROM catalogo c)
               ) AS j
    ),
    precios AS (
        SELECT (e ->> 'id_producto')::bigint                  AS id_producto,
               (e ->> 'usd')::numeric                         AS r_usd,
               (e ->> 'cup')::numeric                         AS r_cup,
               COALESCE(e ->> 'origen', 'general')            AS r_origen,
               (e ->> 'id_lista')::bigint                     AS r_id_lista
          FROM resuelto r
          CROSS JOIN LATERAL jsonb_array_elements(
              CASE WHEN jsonb_typeof(r.j -> 'items') = 'array'
                   THEN r.j -> 'items'
                   ELSE '[]'::jsonb
              END) e
         -- Solo la fila BASE (id_variante NULL): el resolvedor emite además
         -- una fila por variante con precio propio; unirlas todas duplicaría
         -- el producto. La variante hereda o usa su general en el cliente.
         WHERE (e ->> 'id_variante') IS NULL
    )
    SELECT c.id_producto,
           c.sku,
           c.denominacion,
           c.descripcion,
           c.um,
           c.es_refrigerado,
           c.es_fragil,
           c.es_vendible,
           c.codigo_barras,
           c.id_subcategoria,
           c.subcategoria_nombre,
           c.id_categoria,
           c.categoria_nombre,
           c.precio_venta,
           c.imagen,
           c.stock_disponible,
           c.tiene_stock,
           c.metadata,
           -- origen 'lista'  -> precio de la lista (D15: cup NULL si no hay tasa)
           -- origen 'general'-> el MISMO precio general que ya devuelve la
           --                    función, para no mover ni un centavo cuando el
           --                    producto no está en ninguna lista.
           (CASE WHEN pr.r_origen = 'lista' THEN pr.r_cup
                 ELSE c.precio_venta END)::numeric           AS precio_lista_cup,
           (CASE WHEN pr.r_origen = 'lista' THEN pr.r_usd
                 ELSE c.precio_venta_usd END)::numeric       AS precio_lista_usd,
           COALESCE(pr.r_origen, 'general')::text            AS origen_precio,
           (CASE WHEN pr.r_origen = 'lista'
                 THEN pr.r_id_lista END)::bigint             AS id_lista
      FROM catalogo c
      LEFT JOIN precios pr ON pr.id_producto = c.id_producto
     ORDER BY c.denominacion;
END;
$function$;

revoke all on function public.get_productos_by_categoria_tpv_search_meta_v4(bigint, bigint, bigint, text, boolean) from public, anon;
grant execute on function public.get_productos_by_categoria_tpv_search_meta_v4(bigint, bigint, bigint, text, boolean) to authenticated;


-- ══════════════════════════════════════════════════════════════════════════
-- 2) fn_productos_cocina_tpv  (recreada: ya recibe id_tpv_param)
--    Cambia RETURNS TABLE -> drop + create. Mismos argumentos y DEFAULT.
-- ══════════════════════════════════════════════════════════════════════════
drop function if exists public.fn_productos_cocina_tpv(bigint, bigint, bigint, text, boolean);

create function public.fn_productos_cocina_tpv(
    id_categoria_param     bigint,
    id_tienda_param        bigint,
    id_tpv_param           bigint,
    text_search            text default null::text,
    solo_disponibles_param boolean default false
)
returns table(
    id_producto         bigint,
    sku                 text,
    denominacion        text,
    descripcion         text,
    um                  text,
    es_refrigerado      boolean,
    es_fragil           boolean,
    es_vendible         boolean,
    codigo_barras       text,
    id_subcategoria     bigint,
    subcategoria_nombre text,
    id_categoria        bigint,
    categoria_nombre    text,
    precio_venta        numeric,
    imagen              text,
    stock_disponible    numeric,
    tiene_stock         boolean,
    metadata            jsonb,
    precio_lista_cup    numeric,
    precio_lista_usd    numeric,
    origen_precio       text,
    id_lista            bigint
)
language plpgsql
stable
security definer
set search_path to 'pg_catalog', 'public'
as $function$
DECLARE
    v_almacen_tpv  bigint;
    v_text_search  text := NULLIF(trim(text_search), '');
BEGIN
    PERFORM public.check_user_has_access_to_tienda(id_tienda_param);

    SELECT t.id_almacen INTO v_almacen_tpv
      FROM public.app_dat_tpv t
     WHERE t.id = id_tpv_param
       AND t.id_tienda = id_tienda_param;

    -- TPV inexistente o de otra tienda: lista vacia, no error. La app
    -- concatena resultados y un error aqui tumbaria todo el catalogo.
    IF v_almacen_tpv IS NULL THEN
        RETURN;
    END IF;

    RETURN QUERY
    WITH cocinas_ligadas AS (
        -- Las cocinas ACTIVAS que este TPV tiene ligadas.
        SELECT co.id AS id_cocina, co.denominacion, co.id_almacen, co.impresora
          FROM public.app_dat_tpv_cocina tc
          JOIN public.app_dat_cocina co ON co.id = tc.id_cocina
         WHERE tc.id_tpv = id_tpv_param
           AND co.id_tienda = id_tienda_param
           AND co.activa = true
           AND co.deleted_at IS NULL
    ),
    base AS (
        SELECT
            p.id,
            p.sku,
            p.denominacion,
            p.descripcion,
            p.um,
            p.es_refrigerado,
            p.es_fragil,
            p.es_vendible,
            p.codigo_barras,
            p.imagen,
            p.es_elaborado,
            p.es_servicio,
            p.es_paquete,
            COALESCE(p.modo_elaboracion, 'al_pedido') AS modo_elaboracion,
            sc.id            AS id_subcategoria,
            sc.denominacion  AS subcategoria_nombre,
            c.id             AS id_categoria,
            c.denominacion   AS categoria_nombre,
            COALESCE(pv.precio_venta_cup, 0) AS precio_venta,
            pv.precio_venta_usd              AS precio_venta_usd,
            cl.id_cocina,
            cl.denominacion  AS cocina_nombre,
            cl.id_almacen    AS almacen_cocina,
            cl.impresora
          FROM public.app_dat_producto p
          JOIN cocinas_ligadas cl ON cl.id_cocina = p.id_cocina
          JOIN public.app_dat_productos_subcategorias ps ON ps.id_producto = p.id
          JOIN public.app_dat_subcategorias sc ON sc.id = ps.id_sub_categoria
          JOIN public.app_dat_categoria c ON c.id = sc.idcategoria
          LEFT JOIN LATERAL (
              SELECT pv_inner.precio_venta_cup, pv_inner.precio_venta_usd
                FROM public.app_v_precio_venta_vigente pv_inner
               WHERE pv_inner.id_producto = p.id
                 AND (pv_inner.id_variante IS NULL OR pv_inner.id_variante = 0)
                 AND (pv_inner.fecha_hasta IS NULL
                      OR pv_inner.fecha_hasta >= CURRENT_DATE)
               ORDER BY pv_inner.created_at DESC
               LIMIT 1
          ) pv ON TRUE
         WHERE p.id_tienda = id_tienda_param
           AND p.es_vendible = true
           AND p.deleted_at IS NULL
           AND c.visible_vendedor = true
           AND (id_categoria_param IS NULL OR c.id = id_categoria_param)
           AND (
                v_text_search IS NULL
                OR public.unaccent(p.denominacion) ILIKE public.unaccent('%' || v_text_search || '%')
                OR public.unaccent(p.descripcion)  ILIKE public.unaccent('%' || v_text_search || '%')
                OR public.unaccent(p.sku)          ILIKE public.unaccent('%' || v_text_search || '%')
           )
           -- Anti-duplicado: si el producto ya tiene stock en la barra, lo
           -- devuelve la funcion original. Aqui solo va lo que NO esta a mano.
           AND public.fn_stock_producto_almacen(p.id, v_almacen_tpv) <= 0
    ),
    con_disponibilidad AS (
        SELECT
            b.*,
            CASE
                -- Un servicio elaborado no consume MP: siempre disponible.
                WHEN b.es_servicio AND NOT b.es_elaborado THEN NULL

                -- por_tanda: porciones ya hechas en la cocina.
                WHEN b.modo_elaboracion = 'por_tanda' THEN
                    public.fn_stock_producto_almacen(b.id, b.almacen_cocina)

                -- al_pedido con receta: limite segun la MP de esa cocina.
                WHEN EXISTS (
                    SELECT 1 FROM public.app_dat_producto_ingredientes pi
                     WHERE pi.id_producto_elaborado = b.id
                ) THEN (
                    SELECT COALESCE(MIN(
                               floor(
                                   public.fn_stock_producto_almacen(ing.id_ingrediente,
                                                                    b.almacen_cocina)
                                   / NULLIF(ing.cantidad_total_necesaria, 0)
                               )
                           ), 0)
                      FROM public.fn_obtener_ingredientes_recursivos(b.id, 1) ing
                )

                -- Elaborado sin receta: no se puede producir.
                ELSE 0
            END AS disponible
          FROM base b
    ),
    -- UNA sola llamada al resolvedor para todos los productos de la cocina.
    resuelto AS MATERIALIZED (
        SELECT public.fn_resolver_precio_tpv(
                   id_tpv_param,
                   ARRAY(SELECT DISTINCT cd.id FROM con_disponibilidad cd)
               ) AS j
    ),
    precios AS (
        SELECT (e ->> 'id_producto')::bigint       AS id_producto,
               (e ->> 'usd')::numeric              AS r_usd,
               (e ->> 'cup')::numeric              AS r_cup,
               COALESCE(e ->> 'origen', 'general') AS r_origen,
               (e ->> 'id_lista')::bigint          AS r_id_lista
          FROM resuelto r
          CROSS JOIN LATERAL jsonb_array_elements(
              CASE WHEN jsonb_typeof(r.j -> 'items') = 'array'
                   THEN r.j -> 'items'
                   ELSE '[]'::jsonb
              END) e
         -- Solo la fila BASE (id_variante NULL): ver nota en la función 1.
         WHERE (e ->> 'id_variante') IS NULL
    )
    SELECT
        cd.id::bigint,
        cd.sku::text,
        cd.denominacion::text,
        cd.descripcion::text,
        cd.um::text,
        cd.es_refrigerado::boolean,
        cd.es_fragil::boolean,
        cd.es_vendible::boolean,
        cd.codigo_barras::text,
        cd.id_subcategoria::bigint,
        cd.subcategoria_nombre::text,
        cd.id_categoria::bigint,
        cd.categoria_nombre::text,
        cd.precio_venta::numeric,
        cd.imagen::text,
        COALESCE(cd.disponible, 0)::numeric AS stock_disponible,
        -- Un servicio (disponible NULL) siempre se puede vender.
        (cd.disponible IS NULL OR cd.disponible > 0)::boolean AS tiene_stock,
        jsonb_build_object(
            'es_elaborado',       cd.es_elaborado,
            'es_servicio',        cd.es_servicio,
            'es_paquete',         cd.es_paquete,
            'reservado_carnaval', 0,
            -- Datos de cocina: la UI pinta el chip sin otra consulta.
            'origen',             'cocina',
            'id_cocina',          cd.id_cocina,
            'cocina',             cd.cocina_nombre,
            'id_almacen_cocina',  cd.almacen_cocina,
            'impresora',          cd.impresora,
            'modo_elaboracion',   cd.modo_elaboracion,
            'ilimitado',          (cd.disponible IS NULL)
        ) AS metadata,
        -- origen 'lista' -> precio de la lista; 'general' -> el mismo precio
        -- general de siempre (no se mueve ni un centavo).
        (CASE WHEN pr.r_origen = 'lista' THEN pr.r_cup
              ELSE cd.precio_venta END)::numeric                  AS precio_lista_cup,
        (CASE WHEN pr.r_origen = 'lista' THEN pr.r_usd
              ELSE cd.precio_venta_usd END)::numeric              AS precio_lista_usd,
        COALESCE(pr.r_origen, 'general')::text                    AS origen_precio,
        (CASE WHEN pr.r_origen = 'lista'
              THEN pr.r_id_lista END)::bigint                     AS id_lista
      FROM con_disponibilidad cd
      LEFT JOIN precios pr ON pr.id_producto = cd.id
     WHERE NOT solo_disponibles_param
        OR cd.disponible IS NULL
        OR cd.disponible > 0
     ORDER BY cd.denominacion;
END;
$function$;

revoke all on function public.fn_productos_cocina_tpv(bigint, bigint, bigint, text, boolean) from public, anon;
grant execute on function public.fn_productos_cocina_tpv(bigint, bigint, bigint, text, boolean) to authenticated;


-- ══════════════════════════════════════════════════════════════════════════
-- 3) get_detalle_producto_v2  (nueva; p_id_tpv opcional)
--    Misma respuesta + 4 claves dentro de `producto`:
--      precio_lista_cup, precio_lista_usd, origen_precio, id_lista
--    `precio_actual` (general, CUP) se conserva tal cual.
--    Con p_id_tpv NULL no se llama al resolvedor: origen 'general'.
-- ══════════════════════════════════════════════════════════════════════════
create or replace function public.get_detalle_producto_v2(
    id_producto_param bigint,
    p_id_tpv          bigint default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'pg_catalog'
as $function$
DECLARE
    producto_data jsonb;
    inventario_data jsonb[];
    almacenes_accesibles bigint[];
    tiendas_accesibles bigint[];
    tiendas_gerencia_supervisor bigint[];
    v_res                jsonb;
    v_cup                numeric;
    v_usd                numeric;
    v_origen             text;
    v_id_lista           bigint;
    v_cup_general        numeric;
    v_usd_general        numeric;
BEGIN
    -- Tiendas a las que el usuario tiene acceso (gerente / supervisor /
    -- almacenero / vendedor).
    SELECT ARRAY(
        SELECT DISTINCT id_tienda FROM (
            SELECT id_tienda FROM public.app_dat_gerente WHERE uuid = auth.uid()
            UNION
            SELECT id_tienda FROM public.app_dat_supervisor WHERE uuid = auth.uid()
            UNION
            SELECT a.id_tienda FROM public.app_dat_almacenero al
            JOIN public.app_dat_almacen a ON al.id_almacen = a.id
            WHERE al.uuid = auth.uid()
            UNION
            SELECT tpv.id_tienda FROM public.app_dat_vendedor v
            JOIN public.app_dat_tpv tpv ON v.id_tpv = tpv.id
            WHERE v.uuid = auth.uid()
        ) AS t
    ) INTO tiendas_accesibles;

    -- Tiendas donde el usuario es gerente/supervisor (acceso a TODOS los
    -- almacenes de la tienda).
    SELECT ARRAY(
        SELECT DISTINCT id_tienda FROM (
            SELECT id_tienda FROM public.app_dat_gerente WHERE uuid = auth.uid()
            UNION
            SELECT id_tienda FROM public.app_dat_supervisor WHERE uuid = auth.uid()
        ) AS t
    ) INTO tiendas_gerencia_supervisor;

    -- Almacenes accesibles: vendedor (SOLO su TPV), almacenero (SOLO su
    -- almacen) y todos los almacenes de tiendas donde es gerente/supervisor.
    SELECT ARRAY(
        SELECT DISTINCT id_almacen FROM (
            SELECT tpv.id_almacen
            FROM public.app_dat_vendedor v
            JOIN public.app_dat_tpv tpv ON v.id_tpv = tpv.id
            WHERE v.uuid = auth.uid()
            UNION
            SELECT al.id_almacen
            FROM public.app_dat_almacenero al
            WHERE al.uuid = auth.uid()
            UNION
            SELECT a.id
            FROM public.app_dat_almacen a
            WHERE a.id_tienda = ANY(tiendas_gerencia_supervisor)
        ) AS alms
    ) INTO almacenes_accesibles;

    -- Verificar acceso al producto.
    IF NOT EXISTS (
        SELECT 1
        FROM public.app_dat_producto p
        WHERE p.id = id_producto_param
          AND p.id_tienda = ANY(tiendas_accesibles)
    ) THEN
        RAISE EXCEPTION 'Acceso denegado: No tienes permisos para ver este producto';
    END IF;

    -- Precio resuelto por lista: UNA sola llamada al resolvedor.
    -- Si el resolvedor fallara (TPV borrado, sin lectura...), el detalle NO se
    -- cae: se degrada a precio general (las 4 claves nuevas son aditivas).
    IF p_id_tpv IS NOT NULL THEN
        BEGIN
            v_res := public.fn_resolver_precio_tpv(p_id_tpv, ARRAY[id_producto_param]);
        EXCEPTION WHEN OTHERS THEN
            v_res := NULL;
        END;

        SELECT (e ->> 'cup')::numeric,
               (e ->> 'usd')::numeric,
               COALESCE(e ->> 'origen', 'general'),
               (e ->> 'id_lista')::bigint
          INTO v_cup, v_usd, v_origen, v_id_lista
          FROM jsonb_array_elements(
                   CASE WHEN jsonb_typeof(v_res -> 'items') = 'array'
                        THEN v_res -> 'items'
                        ELSE '[]'::jsonb
                   END) e
         WHERE (e ->> 'id_producto')::bigint = id_producto_param
           AND (e ->> 'id_variante') IS NULL   -- fila base del producto
         LIMIT 1;
    END IF;

    -- Precio general vigente base (misma expresión que `precio_actual`).
    SELECT pv.precio_venta_cup, pv.precio_venta_usd
      INTO v_cup_general, v_usd_general
      FROM public.app_v_precio_venta_base_vigente pv
     WHERE pv.id_producto = id_producto_param
       AND COALESCE(pv.id_variante, 0) = 0
       AND (pv.fecha_hasta IS NULL OR pv.fecha_hasta >= CURRENT_DATE)
     ORDER BY pv.fecha_desde DESC
     LIMIT 1;

    -- Datos generales del producto.
    SELECT jsonb_build_object(
        'id', p.id,
        'sku', p.sku,
        'denominacion', p.denominacion,
        'nombre_comercial', p.nombre_comercial,
        'descripcion', p.descripcion,
        'um', p.um,
        'es_paquete', p.es_paquete,
        'es_refrigerado', p.es_refrigerado,
        'es_fragil', p.es_fragil,
        'es_peligroso', p.es_peligroso,
        'es_elaborado', (p.es_elaborado OR p.es_servicio),
        'codigo_barras', p.codigo_barras,
        'imagen', p.imagen,
        'categoria', jsonb_build_object(
            'id', c.id,
            'denominacion', c.denominacion,
            'sku_codigo', c.sku_codigo
        ),
        'precio_actual', COALESCE(v_cup_general, 0),
        -- Precio resuelto por lista (efectivo). `precio_actual` es el general.
        -- Con origen 'general' se repite el general: mismo número que
        -- `precio_actual` / `precio_venta_usd`, sin recalcular el CUP.
        'precio_lista_cup', CASE WHEN v_origen = 'lista' THEN v_cup
                                 ELSE COALESCE(v_cup_general, 0) END,
        'precio_lista_usd', CASE WHEN v_origen = 'lista' THEN v_usd
                                 ELSE v_usd_general END,
        'origen_precio', COALESCE(v_origen, 'general'),
        'id_lista', CASE WHEN v_origen = 'lista' THEN v_id_lista END,
        'subcategorias', (
            SELECT jsonb_agg(jsonb_build_object(
                'id', sc.id,
                'denominacion', sc.denominacion,
                'sku_codigo', sc.sku_codigo
            ))
            FROM public.app_dat_productos_subcategorias ps
            JOIN public.app_dat_subcategorias sc ON ps.id_sub_categoria = sc.id
            WHERE ps.id_producto = p.id
        ),
        'presentaciones', (
            SELECT jsonb_agg(jsonb_build_object(
                'id', pp.id,
                'presentacion', np.denominacion,
                'es_fraccionable', np.es_fraccionable,
                'cantidad', pp.cantidad,
                'es_base', pp.es_base,
                'sku_codigo', np.sku_codigo
            ))
            FROM public.app_dat_producto_presentacion pp
            JOIN public.app_nom_presentacion np ON pp.id_presentacion = np.id
            WHERE pp.id_producto = p.id
        ),
        'multimedias', (
            SELECT jsonb_agg(media)
            FROM public.app_dat_producto_multimedias
            WHERE id_producto = p.id
        ),
        'etiquetas', (
            SELECT jsonb_agg(etiqueta)
            FROM public.app_dat_producto_etiquetas
            WHERE id_producto = p.id
        )
    ) INTO producto_data
    FROM public.app_dat_producto p
    JOIN public.app_dat_categoria c ON p.id_categoria = c.id
    WHERE p.id = id_producto_param;

    -- Inventario disponible.
    SELECT array_agg(
        jsonb_build_object(
            'id_inventario', ip.id,
            'variante', CASE
                WHEN v.id IS NOT NULL THEN jsonb_build_object(
                    'id', v.id,
                    'atributo', jsonb_build_object(
                        'id', a.id,
                        'denominacion', a.denominacion,
                        'label', a.label
                    ),
                    'opcion', jsonb_build_object(
                        'id', ao.id,
                        'valor', ao.valor,
                        'sku_codigo', ao.sku_codigo
                    )
                )
                ELSE NULL
            END,
            'presentacion', jsonb_build_object(
                'id', pp.id,
                'denominacion', np.denominacion,
                'es_fraccionable', np.es_fraccionable,
                'sku_codigo', np.sku_codigo,
                'cantidad', pp.cantidad
            ),
            'ubicacion', jsonb_build_object(
                'id', la.id,
                'denominacion', la.denominacion,
                'sku_codigo', la.sku_codigo,
                'almacen', jsonb_build_object(
                    'id', alm.id,
                    'denominacion', alm.denominacion
                )
            ),
            'cantidad_disponible', ip.cantidad_final,
            'reservado_carnaval',
                COALESCE(
                    (SELECT SUM(ca.quantity)
                     FROM carnavalapp."Carrito" ca
                     WHERE ca.product_id IN (
                         SELECT DISTINCT rpc.id_producto_carnaval
                         FROM public.relation_products_carnaval rpc
                         WHERE rpc.id_producto = ip.id_producto
                           AND rpc.id_ubicacion = ip.id_ubicacion
                     )),
                    0
                ),
            'en_ordenes_carnaval', COALESCE(
                (SELECT SUM(od.quantity)
                 FROM public.relation_products_carnaval rpc
                 JOIN carnavalapp."OrderDetails" od ON od.product_id = rpc.id_producto_carnaval
                 JOIN carnavalapp."Orders" o ON o.id = od.order_id
                 WHERE rpc.id_producto = ip.id_producto
                   AND rpc.id_ubicacion = ip.id_ubicacion
                   AND o.status IN ('Nuevo', 'Nueva', 'Procesando', 'Asignado', 'Pendiente de Pago')),
                0
            ),
            'ultima_actualizacion', ip.created_at,
            'proveedor', CASE
                WHEN pr.id IS NOT NULL THEN jsonb_build_object(
                    'id', pr.id,
                    'denominacion', pr.denominacion,
                    'sku_codigo', pr.sku_codigo
                )
                ELSE NULL
            END
        )
    ) INTO inventario_data
    FROM public.app_dat_inventario_productos ip
    LEFT JOIN public.app_dat_variantes v ON ip.id_variante = v.id
    LEFT JOIN public.app_dat_atributos a ON v.id_atributo = a.id
    LEFT JOIN public.app_dat_atributo_opcion ao ON ip.id_opcion_variante = ao.id
    LEFT JOIN public.app_dat_producto_presentacion pp ON ip.id_presentacion = pp.id
    LEFT JOIN public.app_nom_presentacion np ON pp.id_presentacion = np.id
    LEFT JOIN public.app_dat_layout_almacen la ON ip.id_ubicacion = la.id
    LEFT JOIN public.app_dat_almacen alm ON la.id_almacen = alm.id
    LEFT JOIN public.app_dat_proveedor pr ON ip.id_proveedor = pr.id
    WHERE ip.id_producto = id_producto_param
      AND ip.cantidad_final > 0
      AND alm.id = ANY(almacenes_accesibles)
      AND ip.id = (
          SELECT MAX(id)
          FROM public.app_dat_inventario_productos
          WHERE id_producto = ip.id_producto
            AND COALESCE(id_variante, 0) = COALESCE(ip.id_variante, 0)
            AND COALESCE(id_opcion_variante, 0) = COALESCE(ip.id_opcion_variante, 0)
            AND COALESCE(id_presentacion, 0) = COALESCE(ip.id_presentacion, 0)
            AND COALESCE(id_ubicacion, 0) = COALESCE(ip.id_ubicacion, 0)
      );

    RETURN jsonb_build_object(
        'producto', producto_data,
        'inventario', COALESCE(to_jsonb(inventario_data), '[]'::jsonb)
    );
END;
$function$;

revoke all on function public.get_detalle_producto_v2(bigint, bigint) from public, anon;
grant execute on function public.get_detalle_producto_v2(bigint, bigint) to authenticated;


-- ══════════════════════════════════════════════════════════════════════════
-- 4) get_detalles_productos_batch_v2  (nueva; p_id_tpv opcional)
--    Mismo objeto por producto ({producto, inventario}) + las 4 claves dentro
--    de `producto`. UNA sola llamada al resolvedor por lote.
-- ══════════════════════════════════════════════════════════════════════════
create or replace function public.get_detalles_productos_batch_v2(
    ids_param bigint[],
    p_id_tpv  bigint default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'pg_catalog'
as $function$
DECLARE
    resultado jsonb := '{}'::jsonb;
    producto_data jsonb;
    inventario_data jsonb[];
    almacenes_accesibles bigint[];
    tiendas_accesibles bigint[];
    tiendas_gerencia_supervisor bigint[];
    rec record;
    v_res         jsonb;
    v_items       jsonb := '[]'::jsonb;
    v_cup         numeric;
    v_usd         numeric;
    v_origen      text;
    v_id_lista    bigint;
    v_cup_general numeric;
    v_usd_general numeric;
BEGIN
    -- Tiendas a las que el usuario tiene acceso (gerente / supervisor /
    -- almacenero / vendedor), igual criterio que get_detalle_producto.
    SELECT ARRAY(
        SELECT DISTINCT id_tienda FROM (
            SELECT id_tienda FROM public.app_dat_gerente WHERE uuid = auth.uid()
            UNION
            SELECT id_tienda FROM public.app_dat_supervisor WHERE uuid = auth.uid()
            UNION
            SELECT a.id_tienda FROM public.app_dat_almacenero al
            JOIN public.app_dat_almacen a ON al.id_almacen = a.id
            WHERE al.uuid = auth.uid()
            UNION
            SELECT tpv.id_tienda FROM public.app_dat_vendedor v
            JOIN public.app_dat_tpv tpv ON v.id_tpv = tpv.id
            WHERE v.uuid = auth.uid()
        ) AS t
    ) INTO tiendas_accesibles;

    -- Tiendas donde el usuario es gerente/supervisor (acceso a TODOS los
    -- almacenes de la tienda, para prep full offline). NO incluye vendedor
    -- ni almacenero, para no ampliar por error su alcance a otros almacenes.
    SELECT ARRAY(
        SELECT DISTINCT id_tienda FROM (
            SELECT id_tienda FROM public.app_dat_gerente WHERE uuid = auth.uid()
            UNION
            SELECT id_tienda FROM public.app_dat_supervisor WHERE uuid = auth.uid()
        ) AS t
    ) INTO tiendas_gerencia_supervisor;

    -- Almacenes accesibles: vendedor (SOLO el almacén de su TPV), almacenero
    -- (SOLO su almacén) y todos los almacenes de tiendas donde el usuario es
    -- gerente/supervisor (prep full offline).
    SELECT ARRAY(
        SELECT DISTINCT id_almacen FROM (
            SELECT tpv.id_almacen
            FROM public.app_dat_vendedor v
            JOIN public.app_dat_tpv tpv ON v.id_tpv = tpv.id
            WHERE v.uuid = auth.uid()
            UNION
            SELECT al.id_almacen
            FROM public.app_dat_almacenero al
            WHERE al.uuid = auth.uid()
            UNION
            SELECT a.id
            FROM public.app_dat_almacen a
            WHERE a.id_tienda = ANY(tiendas_gerencia_supervisor)
        ) AS alms
    ) INTO almacenes_accesibles;

    -- Precio resuelto por lista: UNA sola llamada al resolvedor para el lote.
    -- Si fallara se degrada a precio general (las 4 claves son aditivas).
    IF p_id_tpv IS NOT NULL AND COALESCE(cardinality(ids_param), 0) > 0 THEN
        BEGIN
            v_res := public.fn_resolver_precio_tpv(p_id_tpv, ids_param);
        EXCEPTION WHEN OTHERS THEN
            v_res := NULL;
        END;
        IF jsonb_typeof(v_res -> 'items') = 'array' THEN
            v_items := v_res -> 'items';
        END IF;
    END IF;

    -- Iterar SOLO sobre los productos solicitados que pertenecen a una tienda
    -- accesible. Los demás se omiten silenciosamente.
    FOR rec IN
        SELECT p.id
        FROM public.app_dat_producto p
        WHERE p.id = ANY(ids_param)
          AND p.id_tienda = ANY(tiendas_accesibles)
    LOOP
        -- Precio general vigente base (misma expresión que `precio_actual`).
        SELECT pv.precio_venta_cup, pv.precio_venta_usd
          INTO v_cup_general, v_usd_general
          FROM public.app_v_precio_venta_base_vigente pv
         WHERE pv.id_producto = rec.id
           AND COALESCE(pv.id_variante, 0) = 0
           AND (pv.fecha_hasta IS NULL OR pv.fecha_hasta >= CURRENT_DATE)
         ORDER BY pv.fecha_desde DESC
         LIMIT 1;

        -- Precio resuelto por lista para ESTE producto (búsqueda en el jsonb
        -- ya resuelto; no hay llamada al resolvedor dentro del bucle).
        SELECT (e ->> 'cup')::numeric,
               (e ->> 'usd')::numeric,
               COALESCE(e ->> 'origen', 'general'),
               (e ->> 'id_lista')::bigint
          INTO v_cup, v_usd, v_origen, v_id_lista
          FROM jsonb_array_elements(v_items) e
         WHERE (e ->> 'id_producto')::bigint = rec.id
           AND (e ->> 'id_variante') IS NULL   -- fila base del producto
         LIMIT 1;

        -- --- Datos generales del producto (idéntico a get_detalle_producto) ---
        SELECT jsonb_build_object(
            'id', p.id,
            'sku', p.sku,
            'denominacion', p.denominacion,
            'nombre_comercial', p.nombre_comercial,
            'descripcion', p.descripcion,
            'um', p.um,
            'es_paquete', p.es_paquete,
            'es_refrigerado', p.es_refrigerado,
            'es_fragil', p.es_fragil,
            'es_peligroso', p.es_peligroso,
            'es_elaborado', (p.es_elaborado OR p.es_servicio),
            'codigo_barras', p.codigo_barras,
            'imagen', p.imagen,
            'categoria', jsonb_build_object(
                'id', c.id,
                'denominacion', c.denominacion,
                'sku_codigo', c.sku_codigo
            ),
            'precio_actual', COALESCE(v_cup_general, 0),
            -- Precio resuelto por lista (efectivo). `precio_actual` es el general.
            -- Con origen 'general' se repite el general, sin recalcular el CUP.
            'precio_lista_cup', CASE WHEN v_origen = 'lista' THEN v_cup
                                     ELSE COALESCE(v_cup_general, 0) END,
            'precio_lista_usd', CASE WHEN v_origen = 'lista' THEN v_usd
                                     ELSE v_usd_general END,
            'origen_precio', COALESCE(v_origen, 'general'),
            'id_lista', CASE WHEN v_origen = 'lista' THEN v_id_lista END,
            'subcategorias', (
                SELECT jsonb_agg(jsonb_build_object(
                    'id', sc.id,
                    'denominacion', sc.denominacion,
                    'sku_codigo', sc.sku_codigo
                ))
                FROM public.app_dat_productos_subcategorias ps
                JOIN public.app_dat_subcategorias sc ON ps.id_sub_categoria = sc.id
                WHERE ps.id_producto = p.id
            ),
            'presentaciones', (
                SELECT jsonb_agg(jsonb_build_object(
                    'id', pp.id,
                    'presentacion', np.denominacion,
                    'es_fraccionable', np.es_fraccionable,
                    'cantidad', pp.cantidad,
                    'es_base', pp.es_base,
                    'sku_codigo', np.sku_codigo
                ))
                FROM public.app_dat_producto_presentacion pp
                JOIN public.app_nom_presentacion np ON pp.id_presentacion = np.id
                WHERE pp.id_producto = p.id
            ),
            'multimedias', (
                SELECT jsonb_agg(media)
                FROM public.app_dat_producto_multimedias
                WHERE id_producto = p.id
            ),
            'etiquetas', (
                SELECT jsonb_agg(etiqueta)
                FROM public.app_dat_producto_etiquetas
                WHERE id_producto = p.id
            )
        ) INTO producto_data
        FROM public.app_dat_producto p
        JOIN public.app_dat_categoria c ON p.id_categoria = c.id
        WHERE p.id = rec.id;

        -- --- Inventario disponible (idéntico a get_detalle_producto) ---
        SELECT array_agg(
            jsonb_build_object(
                'id_inventario', ip.id,
                'variante', CASE
                    WHEN v.id IS NOT NULL THEN jsonb_build_object(
                        'id', v.id,
                        'atributo', jsonb_build_object(
                            'id', a.id,
                            'denominacion', a.denominacion,
                            'label', a.label
                        ),
                        'opcion', jsonb_build_object(
                            'id', ao.id,
                            'valor', ao.valor,
                            'sku_codigo', ao.sku_codigo
                        )
                    )
                    ELSE NULL
                END,
                'presentacion', jsonb_build_object(
                    'id', pp.id,
                    'denominacion', np.denominacion,
                    'es_fraccionable', np.es_fraccionable,
                    'sku_codigo', np.sku_codigo,
                    'cantidad', pp.cantidad
                ),
                'ubicacion', jsonb_build_object(
                    'id', la.id,
                    'denominacion', la.denominacion,
                    'sku_codigo', la.sku_codigo,
                    'almacen', jsonb_build_object(
                        'id', alm.id,
                        'denominacion', alm.denominacion
                    )
                ),
                'cantidad_disponible', ip.cantidad_final,
                'reservado_carnaval', COALESCE(
                    (SELECT SUM(cart.quantity)
                     FROM public.relation_products_carnaval rpc
                     JOIN carnavalapp."Carrito" cart ON cart.product_id = rpc.id_producto_carnaval
                     WHERE rpc.id_producto = ip.id_producto
                     AND rpc.id_ubicacion = ip.id_ubicacion
                    ), 0),
                'ultima_actualizacion', ip.created_at,
                'proveedor', CASE
                    WHEN pr.id IS NOT NULL THEN jsonb_build_object(
                        'id', pr.id,
                        'denominacion', pr.denominacion,
                        'sku_codigo', pr.sku_codigo
                    )
                    ELSE NULL
                END
            )
        ) INTO inventario_data
        FROM public.app_dat_inventario_productos ip
        LEFT JOIN public.app_dat_variantes v ON ip.id_variante = v.id
        LEFT JOIN public.app_dat_atributos a ON v.id_atributo = a.id
        LEFT JOIN public.app_dat_atributo_opcion ao ON ip.id_opcion_variante = ao.id
        LEFT JOIN public.app_dat_producto_presentacion pp ON ip.id_presentacion = pp.id
        LEFT JOIN public.app_nom_presentacion np ON pp.id_presentacion = np.id
        LEFT JOIN public.app_dat_layout_almacen la ON ip.id_ubicacion = la.id
        LEFT JOIN public.app_dat_almacen alm ON la.id_almacen = alm.id
        LEFT JOIN public.app_dat_proveedor pr ON ip.id_proveedor = pr.id
        WHERE ip.id_producto = rec.id
          AND ip.cantidad_final > 0
          AND alm.id = ANY(almacenes_accesibles)
          AND ip.id = (
              SELECT MAX(id)
              FROM public.app_dat_inventario_productos
              WHERE id_producto = ip.id_producto
                AND COALESCE(id_variante, 0) = COALESCE(ip.id_variante, 0)
                AND COALESCE(id_opcion_variante, 0) = COALESCE(ip.id_opcion_variante, 0)
                AND COALESCE(id_presentacion, 0) = COALESCE(ip.id_presentacion, 0)
                AND COALESCE(id_ubicacion, 0) = COALESCE(ip.id_ubicacion, 0)
          );

        -- Agregar al objeto resultado, indexado por id de producto (texto).
        -- inventario vacío → [] (nunca null) para que el cliente sume stock bien.
        resultado := resultado || jsonb_build_object(
            rec.id::text,
            jsonb_build_object(
                'producto', producto_data,
                'inventario', COALESCE(to_jsonb(inventario_data), '[]'::jsonb)
            )
        );
    END LOOP;

    RETURN resultado;
END;
$function$;

revoke all on function public.get_detalles_productos_batch_v2(bigint[], bigint) from public, anon;
grant execute on function public.get_detalles_productos_batch_v2(bigint[], bigint) to authenticated;


-- ══════════════════════════════════════════════════════════════════════════
-- 5) buscar_producto_por_codigo_barras_v4  (nueva; p_id_tpv opcional)
--    Misma respuesta + 4 claves dentro de `producto`.
--    Las variantes con precio propio siguen devolviendo el general (D3b).
-- ══════════════════════════════════════════════════════════════════════════
create or replace function public.buscar_producto_por_codigo_barras_v4(
    p_barcode text,
    p_id_tpv  bigint default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'pg_catalog'
as $function$
DECLARE
    v_producto_id BIGINT;
    v_tienda_id BIGINT;
    v_codigo_fabricante TEXT;
    v_prefijo_pais TEXT;
    resultado jsonb;
    v_res      jsonb;
    v_cup      numeric;
    v_usd      numeric;
    v_origen   text;
    v_id_lista bigint;
BEGIN

    -- ═══════════════════════════════════════════════════════
    -- PASO 1: Buscar match exacto
    -- ═══════════════════════════════════════════════════════

    -- 1a. Buscar en app_dat_producto.codigo_barras
    SELECT id, id_tienda INTO v_producto_id, v_tienda_id
    FROM public.app_dat_producto
    WHERE codigo_barras = p_barcode
    LIMIT 1;

    -- 1b. Si no encontró, buscar en app_dat_codigos_barras
    IF v_producto_id IS NULL THEN
        SELECT cb.id_producto, p.id_tienda INTO v_producto_id, v_tienda_id
        FROM public.app_dat_codigos_barras cb
        JOIN public.app_dat_producto p ON cb.id_producto = p.id
        WHERE cb.codigo_barras = p_barcode
        LIMIT 1;
    END IF;

    -- 1c. Si no encontró, buscar en codigo_producto
    IF v_producto_id IS NULL THEN
        SELECT cp.id_producto, p.id_tienda INTO v_producto_id, v_tienda_id
        FROM public.codigo_producto cp
        JOIN public.app_dat_producto p ON cp.id_producto = p.id
        WHERE cp.codigo_barras = p_barcode
        LIMIT 1;
    END IF;

    -- ═══════════════════════════════════════════════════════
    -- PASO 2: Extraer dígitos para búsqueda de similitud
    -- ═══════════════════════════════════════════════════════

    -- Intentar obtener el desglose del código de la tabla codigo_producto
    SELECT cp.codigo_fabricante, cp.prefijo_pais
    INTO v_codigo_fabricante, v_prefijo_pais
    FROM public.codigo_producto cp
    WHERE cp.codigo_barras = p_barcode
    LIMIT 1;

    -- Si no hay desglose guardado y es EAN-13, parsear en vivo
    IF v_codigo_fabricante IS NULL AND length(regexp_replace(p_barcode, '[^0-9]', '', 'g')) = 13 THEN
        v_prefijo_pais := substring(p_barcode from 1 for 3);
        v_codigo_fabricante := substring(p_barcode from 4 for 4);
    END IF;

    -- Si es UPC-A (12 dígitos), parsear en vivo
    IF v_codigo_fabricante IS NULL AND length(regexp_replace(p_barcode, '[^0-9]', '', 'g')) = 12 THEN
        v_prefijo_pais := '000';
        v_codigo_fabricante := substring(p_barcode from 2 for 5);
    END IF;

    -- Precio resuelto por lista: UNA sola llamada al resolvedor.
    -- Si fallara se degrada a precio general (las 4 claves son aditivas).
    IF p_id_tpv IS NOT NULL AND v_producto_id IS NOT NULL THEN
        BEGIN
            v_res := public.fn_resolver_precio_tpv(p_id_tpv, ARRAY[v_producto_id]);
        EXCEPTION WHEN OTHERS THEN
            v_res := NULL;
        END;

        SELECT (e ->> 'cup')::numeric,
               (e ->> 'usd')::numeric,
               COALESCE(e ->> 'origen', 'general'),
               (e ->> 'id_lista')::bigint
          INTO v_cup, v_usd, v_origen, v_id_lista
          FROM jsonb_array_elements(
                   CASE WHEN jsonb_typeof(v_res -> 'items') = 'array'
                        THEN v_res -> 'items'
                        ELSE '[]'::jsonb
                   END) e
         WHERE (e ->> 'id_producto')::bigint = v_producto_id
           AND (e ->> 'id_variante') IS NULL   -- fila base del producto
         LIMIT 1;
    END IF;

    -- ═══════════════════════════════════════════════════════
    -- PASO 3: Construir respuesta
    -- ═══════════════════════════════════════════════════════

    WITH
    -- Stock: último inventario por producto/variante/presentación/ubicación
    ultimo_inventario AS (
        SELECT DISTINCT ON (
            id_producto,
            COALESCE(id_variante, 0),
            COALESCE(id_opcion_variante, 0),
            COALESCE(id_presentacion, 0),
            COALESCE(id_ubicacion, 0)
        )
            id_producto,
            id_variante,
            id_opcion_variante,
            id_presentacion,
            id_ubicacion,
            cantidad_final,
            id_proveedor,
            created_at,
            id AS inventario_id
        FROM public.app_dat_inventario_productos
        ORDER BY id_producto, COALESCE(id_variante, 0), COALESCE(id_opcion_variante, 0),
                 COALESCE(id_presentacion, 0), COALESCE(id_ubicacion, 0), id DESC
    ),
    stock_productos AS (
        SELECT
            id_producto,
            ROUND(SUM(cantidad_final))::integer AS stock_total,
            SUM(cantidad_final) > 0 AS tiene_stock
        FROM ultimo_inventario
        GROUP BY id_producto
    ),
    -- Precio actual (sin variante = precio base)
    precios_actuales AS (
        SELECT DISTINCT ON (id_producto)
            id_producto,
            precio_venta_cup,
            precio_venta_usd
        FROM public.app_dat_precio_venta
        WHERE (id_variante IS NULL OR id_variante = 0)
          AND (fecha_hasta IS NULL OR fecha_hasta >= CURRENT_DATE)
        ORDER BY id_producto, id DESC
    ),
    -- Producto exacto encontrado
    producto_exacto AS (
        SELECT
            p.id,
            p.sku,
            p.denominacion,
            p.nombre_comercial,
            p.descripcion,
            p.descripcion_corta,
            p.um,
            p.codigo_barras,
            p.imagen,
            p.es_refrigerado,
            p.es_fragil,
            p.es_peligroso,
            p.es_vendible,
            p.es_comprable,
            p.es_inventariable,
            p.es_por_lotes,
            p.es_elaborado,
            p.es_servicio,
            -- Categoría
            jsonb_build_object(
                'id', c.id,
                'denominacion', c.denominacion,
                'sku_codigo', c.sku_codigo
            ) AS categoria,
            -- Precio (general)
            COALESCE(pa.precio_venta_cup, 0) AS precio_venta,
            COALESCE(pa.precio_venta_usd, 0) AS precio_venta_usd,
            -- Precio resuelto por lista (efectivo) + origen
            (CASE WHEN v_origen = 'lista' THEN v_cup
                  ELSE COALESCE(pa.precio_venta_cup, 0) END) AS precio_lista_cup,
            (CASE WHEN v_origen = 'lista' THEN v_usd
                  ELSE pa.precio_venta_usd END) AS precio_lista_usd,
            COALESCE(v_origen, 'general') AS origen_precio,
            (CASE WHEN v_origen = 'lista' THEN v_id_lista END) AS id_lista,
            -- Stock
            COALESCE(sp.stock_total, 0) AS stock_disponible,
            COALESCE(sp.tiene_stock, false) AS tiene_stock,
            -- Presentaciones
            COALESCE((
                SELECT jsonb_agg(
                    jsonb_build_object(
                        'id', pp.id,
                        'presentacion', np.denominacion,
                        'cantidad', pp.cantidad,
                        'es_base', pp.es_base,
                        'sku_codigo', np.sku_codigo
                    )
                )
                FROM public.app_dat_producto_presentacion pp
                JOIN public.app_nom_presentacion np ON pp.id_presentacion = np.id
                WHERE pp.id_producto = p.id
            ), '[]'::jsonb) AS presentaciones,
            -- Subcategorías
            COALESCE((
                SELECT jsonb_agg(
                    jsonb_build_object(
                        'id', sc.id,
                        'denominacion', sc.denominacion,
                        'sku_codigo', sc.sku_codigo
                    )
                )
                FROM public.app_dat_productos_subcategorias ps
                JOIN public.app_dat_subcategorias sc ON ps.id_sub_categoria = sc.id
                WHERE ps.id_producto = p.id
            ), '[]'::jsonb) AS subcategorias,
            -- Variantes con precios (precio propio = general, D3b)
            COALESCE((
                SELECT jsonb_agg(
                    jsonb_build_object(
                        'id', v.id,
                        'atributo', jsonb_build_object(
                            'id', a.id,
                            'denominacion', a.denominacion,
                            'label', a.label
                        ),
                        'opcion', jsonb_build_object(
                            'id', ao.id,
                            'valor', ao.valor,
                            'sku_codigo', ao.sku_codigo
                        ),
                        'precio', pv.precio_venta_cup,
                        'stock', COALESCE((
                            SELECT ROUND(SUM(ui2.cantidad_final))::integer
                            FROM ultimo_inventario ui2
                            WHERE ui2.id_producto = p.id
                              AND ui2.id_variante = v.id
                        ), 0)
                    )
                )
                FROM public.app_dat_precio_venta pv
                JOIN public.app_dat_variantes v ON pv.id_variante = v.id
                JOIN public.app_dat_atributos a ON v.id_atributo = a.id
                LEFT JOIN public.app_dat_atributo_opcion ao ON ao.id_atributo = a.id
                WHERE pv.id_producto = p.id
                  AND pv.id_variante IS NOT NULL
                  AND (pv.fecha_hasta IS NULL OR pv.fecha_hasta >= CURRENT_DATE)
            ), '[]'::jsonb) AS variantes,
            -- Proveedor
            CASE WHEN pr.id IS NOT NULL THEN
                jsonb_build_object(
                    'id', pr.id,
                    'denominacion', pr.denominacion
                )
            ELSE NULL END AS proveedor
        FROM public.app_dat_producto p
        JOIN public.app_dat_categoria c ON p.id_categoria = c.id
        LEFT JOIN stock_productos sp ON p.id = sp.id_producto
        LEFT JOIN precios_actuales pa ON p.id = pa.id_producto
        LEFT JOIN public.app_dat_proveedor pr ON p.id_proveedor = pr.id
        WHERE p.id = v_producto_id
    ),
    -- Productos similares (mismo fabricante, distinto producto)
    productos_similares AS (
        SELECT
            p.id,
            p.denominacion,
            p.nombre_comercial,
            p.imagen,
            COALESCE(pa.precio_venta_cup, 0) AS precio_venta,
            COALESCE(sp.stock_total, 0) AS stock_disponible,
            c.denominacion AS categoria_nombre
        FROM public.codigo_producto cp
        JOIN public.app_dat_producto p ON cp.id_producto = p.id
        JOIN public.app_dat_categoria c ON p.id_categoria = c.id
        LEFT JOIN stock_productos sp ON p.id = sp.id_producto
        LEFT JOIN precios_actuales pa ON p.id = pa.id_producto
        WHERE cp.codigo_fabricante = v_codigo_fabricante
          AND v_codigo_fabricante IS NOT NULL
          AND cp.id_producto != COALESCE(v_producto_id, 0)
          AND p.es_vendible = true
        GROUP BY p.id, p.denominacion, p.nombre_comercial, p.imagen,
                 pa.precio_venta_cup, sp.stock_total, c.denominacion
        LIMIT 10
    )
    -- Armar JSON final
    SELECT jsonb_build_object(
        'encontrado', v_producto_id IS NOT NULL,
        'codigo_barras', p_barcode,
        -- Desglose del código
        'desglose', jsonb_build_object(
            'prefijo_pais', v_prefijo_pais,
            'codigo_fabricante', v_codigo_fabricante,
            'codigo_producto', CASE
                WHEN length(regexp_replace(p_barcode, '[^0-9]', '', 'g')) = 13
                    THEN substring(p_barcode from 8 for 5)
                WHEN length(regexp_replace(p_barcode, '[^0-9]', '', 'g')) = 12
                    THEN substring(p_barcode from 7 for 5)
                ELSE NULL
            END,
            'digito_control', CASE
                WHEN length(regexp_replace(p_barcode, '[^0-9]', '', 'g')) IN (8, 12, 13)
                    THEN right(regexp_replace(p_barcode, '[^0-9]', '', 'g'), 1)
                ELSE NULL
            END
        ),
        -- Producto exacto (null si no se encontró)
        'producto', (SELECT row_to_json(pe)::jsonb FROM producto_exacto pe),
        -- Productos del mismo fabricante
        'similares', COALESCE(
            (SELECT jsonb_agg(
                jsonb_build_object(
                    'id', ps.id,
                    'denominacion', ps.denominacion,
                    'nombre_comercial', ps.nombre_comercial,
                    'imagen', ps.imagen,
                    'precio_venta', ps.precio_venta,
                    'stock_disponible', ps.stock_disponible,
                    'categoria', ps.categoria_nombre
                )
            ) FROM productos_similares ps),
            '[]'::jsonb
        ),
        'total_similares', (SELECT count(*) FROM productos_similares)
    ) INTO resultado;

    RETURN resultado;
END;
$function$;

revoke all on function public.buscar_producto_por_codigo_barras_v4(text, bigint) from public, anon;
grant execute on function public.buscar_producto_por_codigo_barras_v4(text, bigint) to authenticated;


-- ══════════════════════════════════════════════════════════════════════════
-- 6) fn_ofertas_tpv  (recreada: ya recibe p_id_tpv)
--    Cambia RETURNS TABLE -> drop + create. Mismos argumentos y DEFAULT.
--    `precio_venta`, `precio_descuento` y `porcentaje` se conservan tal cual
--    (están calculados sobre el precio general); el descuento real contra el
--    precio de lista se puede derivar de precio_lista_cup/precio_descuento.
-- ══════════════════════════════════════════════════════════════════════════
drop function if exists public.fn_ofertas_tpv(bigint, integer);

create function public.fn_ofertas_tpv(
    p_id_tpv bigint,
    p_limit  integer default 12
)
returns table(
    id_producto         bigint,
    denominacion        character varying,
    imagen              text,
    precio_venta        numeric,
    precio_descuento    numeric,
    porcentaje          numeric,
    categoria_nombre    character varying,
    subcategoria_nombre character varying,
    precio_lista_cup    numeric,
    precio_lista_usd    numeric,
    origen_precio       text,
    id_lista            bigint
)
language plpgsql
security definer
set search_path to 'pg_catalog', 'public'
as $function$
declare
  v_almacen bigint;
  v_limite  integer;
begin
  perform public.check_user_has_access_to_any_tienda();

  select t.id_almacen into v_almacen
    from public.app_dat_tpv t
   where t.id = p_id_tpv;

  -- TPV inexistente (o p_id_tpv NULL): resultado vacío.
  -- Sin esta guarda el resolvedor lanzaría 22023 y, antes de esta migración,
  -- la consulta devolvía ofertas de cualquier tienda al quedarse sin almacén
  -- por el que filtrar.
  if not exists (select 1 from public.app_dat_tpv t where t.id = p_id_tpv) then
      return;
  end if;

  v_limite := least(greatest(coalesce(p_limit, 12), 1), 50);

  return query
  with base as (
    select p.id                                                   as id_producto,
           p.denominacion::varchar                                as denominacion,
           p.imagen                                               as imagen,
           pr.precio_venta_cup                                     as precio_venta,
           pr.precio_venta_usd                                     as precio_venta_usd,
           pr.precio_descuento                                     as precio_descuento,
           round((1 - (pr.precio_descuento / nullif(pr.precio_venta_cup, 0))) * 100)::numeric
                                                                  as porcentaje,
           c.denominacion::varchar                                 as categoria_nombre,
           (select s.denominacion::varchar
              from public.app_dat_productos_subcategorias psc
              join public.app_dat_subcategorias s on s.id = psc.id_sub_categoria
             where psc.id_producto = p.id
             order by s.denominacion
             limit 1)                                              as subcategoria_nombre
      from public.app_dat_producto p
      join public.app_dat_precio_venta pr on pr.id = (
        select pv.id
          from public.app_dat_precio_venta pv
         where pv.id_producto = p.id
         order by pv.id desc
         limit 1)
      left join public.app_dat_categoria c on c.id = p.id_categoria
     where p.deleted_at is null
       and p.es_vendible
       and pr.precio_descuento is not null
       and pr.precio_descuento > 0
       and pr.precio_venta_cup is not null
       and pr.precio_descuento < pr.precio_venta_cup
       and (pr.fecha_desde is null or pr.fecha_desde <= current_date)
       and (pr.fecha_hasta is null or pr.fecha_hasta >= current_date)
       and (
         v_almacen is null
         or exists (
           select 1
             from public.app_dat_inventario_productos ip
             join public.app_dat_layout_almacen la on la.id = ip.id_ubicacion
            where ip.id_producto = p.id
              and la.id_almacen = v_almacen
         )
       )
  ),
  -- UNA sola llamada al resolvedor para todas las ofertas de la consulta.
  resuelto as materialized (
    select public.fn_resolver_precio_tpv(
             p_id_tpv,
             array(select b.id_producto from base b)
           ) as j
  ),
  precios as (
    select (e ->> 'id_producto')::bigint       as id_producto,
           (e ->> 'usd')::numeric              as r_usd,
           (e ->> 'cup')::numeric              as r_cup,
           coalesce(e ->> 'origen', 'general') as r_origen,
           (e ->> 'id_lista')::bigint          as r_id_lista
      from resuelto r
      cross join lateral jsonb_array_elements(
          case when jsonb_typeof(r.j -> 'items') = 'array'
               then r.j -> 'items'
               else '[]'::jsonb
          end) e
     -- Solo la fila BASE (id_variante NULL): ver nota en la función 1.
     where (e ->> 'id_variante') is null
  )
  select b.id_producto,
         b.denominacion,
         b.imagen,
         b.precio_venta,
         b.precio_descuento,
         b.porcentaje,
         b.categoria_nombre,
         b.subcategoria_nombre,
         (case when pr.r_origen = 'lista' then pr.r_cup
               else b.precio_venta end)::numeric         as precio_lista_cup,
         (case when pr.r_origen = 'lista' then pr.r_usd
               else b.precio_venta_usd end)::numeric     as precio_lista_usd,
         coalesce(pr.r_origen, 'general')::text           as origen_precio,
         (case when pr.r_origen = 'lista'
               then pr.r_id_lista end)::bigint            as id_lista
    from base b
    left join precios pr on pr.id_producto = b.id_producto
   order by 6 desc nulls last, b.denominacion
   limit v_limite;
end;
$function$;

revoke all on function public.fn_ofertas_tpv(bigint, integer) from public, anon;
grant execute on function public.fn_ofertas_tpv(bigint, integer) to authenticated;


-- ══════════════════════════════════════════════════════════════════════════
-- 7) fn_top_productos_tpv  (recreada: ya recibe p_id_tpv)
--    Cambia RETURNS TABLE -> drop + create. Mismos argumentos y DEFAULT.
-- ══════════════════════════════════════════════════════════════════════════
drop function if exists public.fn_top_productos_tpv(bigint, integer, integer);

create function public.fn_top_productos_tpv(
    p_id_tpv bigint,
    p_dias   integer default 30,
    p_limit  integer default 12
)
returns table(
    id_producto       bigint,
    denominacion      character varying,
    imagen            text,
    precio_venta      numeric,
    precio_descuento  numeric,
    unidades_vendidas numeric,
    operaciones       bigint,
    total_vendido     numeric,
    precio_lista_cup  numeric,
    precio_lista_usd  numeric,
    origen_precio     text,
    id_lista          bigint
)
language plpgsql
security definer
set search_path to 'pg_catalog', 'public'
as $function$
declare
  v_almacen bigint;
  v_desde   timestamp with time zone;
  v_limite  integer;
begin
  perform public.check_user_has_access_to_any_tienda();

  select t.id_almacen into v_almacen
    from public.app_dat_tpv t
   where t.id = p_id_tpv;

  -- TPV inexistente (o p_id_tpv NULL): resultado vacío.
  -- Solo después de esta guarda se puede llamar al resolvedor (22023).
  if not exists (select 1 from public.app_dat_tpv t where t.id = p_id_tpv) then
      return;
  end if;

  v_desde := now() - make_interval(days => greatest(coalesce(p_dias, 30), 1));
  v_limite := least(greatest(coalesce(p_limit, 12), 1), 50);

  return query
  with lineas as (
    select ep.id_producto,
           ep.cantidad,
           ep.importe,
           o.id as id_operacion
      from public.app_dat_operaciones o
      join public.app_dat_operacion_venta ov on ov.id_operacion = o.id
      join public.app_dat_extraccion_productos ep on ep.id_operacion = o.id
     where ov.id_tpv = p_id_tpv
       and o.id_tipo_operacion = (
             -- nto.denominacion calificado a propósito: `denominacion` también
             -- es parámetro OUT de esta función y sin calificar Postgres lanza
             -- 42702 «column reference is ambiguous».
             select nto.id from public.app_nom_tipo_operacion nto
              where lower(nto.denominacion) = 'venta' limit 1)
       and o.created_at >= v_desde
  ),
  agg as (
    select l.id_producto,
           sum(l.cantidad)                  as unidades,
           count(distinct l.id_operacion)   as operaciones,
           sum(l.importe)                   as total
      from lineas l
     group by l.id_producto
  ),
  resumen as (
    select a.id_producto,
           a.unidades,
           a.operaciones,
           a.total,
           p.denominacion::varchar                                as denominacion,
           p.imagen                                                as imagen,
           pr.precio_venta_cup                                      as precio_venta,
           pr.precio_venta_usd                                      as precio_venta_usd,
           case
             when pr.precio_descuento is not null
              and pr.precio_descuento > 0
              and (pr.fecha_desde is null or pr.fecha_desde <= current_date)
              and (pr.fecha_hasta is null or pr.fecha_hasta >= current_date)
             then pr.precio_descuento
           end                                                     as precio_descuento
      from agg a
      join public.app_dat_producto p on p.id = a.id_producto
      left join lateral (
        select pv.precio_venta_cup, pv.precio_venta_usd, pv.precio_descuento,
               pv.fecha_desde, pv.fecha_hasta
          from public.app_dat_precio_venta pv
         where pv.id_producto = a.id_producto
         order by pv.id desc
         limit 1
      ) pr on true
     where p.deleted_at is null
       and p.es_vendible
       -- Si la caja tiene almacén, el producto debe existir en él (mismo
       -- criterio que el listado y los contadores del Home).
       and (
         v_almacen is null
         or exists (
           select 1
             from public.app_dat_inventario_productos ip
             join public.app_dat_layout_almacen la on la.id = ip.id_ubicacion
            where ip.id_producto = a.id_producto
              and la.id_almacen = v_almacen
         )
       )
     order by a.total desc nulls last
     limit v_limite
  ),
  -- UNA sola llamada al resolvedor para los productos del top.
  resuelto as materialized (
    select public.fn_resolver_precio_tpv(
             p_id_tpv,
             array(select r.id_producto from resumen r)
           ) as j
  ),
  precios as (
    select (e ->> 'id_producto')::bigint       as id_producto,
           (e ->> 'usd')::numeric              as r_usd,
           (e ->> 'cup')::numeric              as r_cup,
           coalesce(e ->> 'origen', 'general') as r_origen,
           (e ->> 'id_lista')::bigint          as r_id_lista
      from resuelto r
      cross join lateral jsonb_array_elements(
          case when jsonb_typeof(r.j -> 'items') = 'array'
               then r.j -> 'items'
               else '[]'::jsonb
          end) e
     -- Solo la fila BASE (id_variante NULL): ver nota en la función 1.
     where (e ->> 'id_variante') is null
  )
  select r.id_producto,
         r.denominacion,
         r.imagen,
         r.precio_venta,
         r.precio_descuento,
         r.unidades,
         r.operaciones,
         r.total,
         (case when pr.r_origen = 'lista' then pr.r_cup
               else r.precio_venta end)::numeric         as precio_lista_cup,
         (case when pr.r_origen = 'lista' then pr.r_usd
               else r.precio_venta_usd end)::numeric     as precio_lista_usd,
         coalesce(pr.r_origen, 'general')::text           as origen_precio,
         (case when pr.r_origen = 'lista'
               then pr.r_id_lista end)::bigint            as id_lista
    from resumen r
    left join precios pr on pr.id_producto = r.id_producto
   order by r.total desc nulls last;
end;
$function$;

revoke all on function public.fn_top_productos_tpv(bigint, integer, integer) from public, anon;
grant execute on function public.fn_top_productos_tpv(bigint, integer, integer) to authenticated;


-- ══════════════════════════════════════════════════════════════════════════
-- 8) fn_listar_servicentro_productos  (recreada: ya recibe p_id_tpv)
--    Cambia RETURNS TABLE -> drop + create. Mismo argumento.
--    El precio por litro del combustible usa el precio resuelto (D24).
-- ══════════════════════════════════════════════════════════════════════════
drop function if exists public.fn_listar_servicentro_productos(bigint);

create function public.fn_listar_servicentro_productos(p_id_tpv bigint)
returns table(
    id                bigint,
    id_producto       bigint,
    orden             smallint,
    color             text,
    denominacion      text,
    sku               text,
    um                text,
    imagen            text,
    precio_venta      numeric,
    stock_disponible  numeric,
    tiene_stock       boolean,
    precio_lista_cup  numeric,
    precio_lista_usd  numeric,
    origen_precio     text,
    id_lista          bigint
)
language plpgsql
security definer
set search_path to 'pg_catalog', 'public'
as $function$
DECLARE
    v_id_tienda  bigint;
    v_id_almacen bigint;
    v_res        jsonb;
    v_items      jsonb := '[]'::jsonb;
BEGIN
    SELECT tpv.id_tienda, tpv.id_almacen
      INTO v_id_tienda, v_id_almacen
      FROM public.app_dat_tpv tpv
     WHERE tpv.id = p_id_tpv;

    IF v_id_tienda IS NULL THEN
        RETURN;
    END IF;

    PERFORM public.check_user_has_access_to_tienda(v_id_tienda);

    -- Precio resuelto por lista: UNA sola llamada para todos los combustibles.
    v_res := public.fn_resolver_precio_tpv(p_id_tpv, ARRAY(
        SELECT sp.id_producto
          FROM public.app_dat_servicentro_producto sp
          JOIN public.app_dat_producto p ON p.id = sp.id_producto
         WHERE sp.id_tpv = p_id_tpv
           AND p.deleted_at IS NULL
           AND p.es_combustible = true
           AND p.es_vendible = true));
    IF jsonb_typeof(v_res -> 'items') = 'array' THEN
        v_items := v_res -> 'items';
    END IF;

    RETURN QUERY
    SELECT
        sp.id,
        sp.id_producto,
        sp.orden,
        sp.color,
        p.denominacion::text,
        p.sku::text,
        p.um::text,
        p.imagen::text,
        COALESCE(pv.precio_venta_cup, 0)::numeric AS precio_venta,
        COALESCE((
            SELECT SUM(ip.cantidad_final)
              FROM public.app_dat_inventario_productos ip
              JOIN public.app_dat_layout_almacen la ON ip.id_ubicacion = la.id
             WHERE ip.id_producto = p.id
               AND la.id_almacen = v_id_almacen
               AND ip.cantidad_final > 0
               AND ip.id = (
                   SELECT MAX(ip2.id)
                     FROM public.app_dat_inventario_productos ip2
                    WHERE ip2.id_producto = ip.id_producto
                      AND COALESCE(ip2.id_variante, 0) = COALESCE(ip.id_variante, 0)
                      AND COALESCE(ip2.id_opcion_variante, 0) = COALESCE(ip.id_opcion_variante, 0)
                      AND COALESCE(ip2.id_presentacion, 0) = COALESCE(ip.id_presentacion, 0)
                      AND COALESCE(ip2.id_ubicacion, 0) = COALESCE(ip.id_ubicacion, 0)
               )
        ), 0)::numeric AS stock_disponible,
        COALESCE((
            SELECT SUM(ip.cantidad_final) > 0
              FROM public.app_dat_inventario_productos ip
              JOIN public.app_dat_layout_almacen la ON ip.id_ubicacion = la.id
             WHERE ip.id_producto = p.id
               AND la.id_almacen = v_id_almacen
               AND ip.cantidad_final > 0
               AND ip.id = (
                   SELECT MAX(ip2.id)
                     FROM public.app_dat_inventario_productos ip2
                    WHERE ip2.id_producto = ip.id_producto
                      AND COALESCE(ip2.id_variante, 0) = COALESCE(ip.id_variante, 0)
                      AND COALESCE(ip2.id_opcion_variante, 0) = COALESCE(ip.id_opcion_variante, 0)
                      AND COALESCE(ip2.id_presentacion, 0) = COALESCE(ip.id_presentacion, 0)
                      AND COALESCE(ip2.id_ubicacion, 0) = COALESCE(ip.id_ubicacion, 0)
               )
        ), false) AS tiene_stock,
        (CASE WHEN rs.r_origen = 'lista' THEN rs.r_cup
              ELSE COALESCE(pv.precio_venta_cup, 0) END)::numeric AS precio_lista_cup,
        (CASE WHEN rs.r_origen = 'lista' THEN rs.r_usd
              ELSE pv.precio_venta_usd END)::numeric              AS precio_lista_usd,
        COALESCE(rs.r_origen, 'general')::text                    AS origen_precio,
        (CASE WHEN rs.r_origen = 'lista'
              THEN rs.r_id_lista END)::bigint                     AS id_lista
    FROM public.app_dat_servicentro_producto sp
    JOIN public.app_dat_producto p ON p.id = sp.id_producto
    LEFT JOIN LATERAL (
        SELECT pv_inner.precio_venta_cup, pv_inner.precio_venta_usd
          FROM public.app_dat_precio_venta pv_inner
         WHERE pv_inner.id_producto = p.id
           AND (pv_inner.id_variante IS NULL OR pv_inner.id_variante = 0)
           AND (pv_inner.fecha_hasta IS NULL OR pv_inner.fecha_hasta >= CURRENT_DATE)
         ORDER BY pv_inner.fecha_desde DESC
         LIMIT 1
    ) pv ON TRUE
    LEFT JOIN LATERAL (
        SELECT (e ->> 'usd')::numeric              AS r_usd,
               (e ->> 'cup')::numeric              AS r_cup,
               COALESCE(e ->> 'origen', 'general') AS r_origen,
               (e ->> 'id_lista')::bigint          AS r_id_lista
          FROM jsonb_array_elements(v_items) e
         WHERE (e ->> 'id_producto')::bigint = p.id
           AND (e ->> 'id_variante') IS NULL   -- fila base del producto
         LIMIT 1
    ) rs ON TRUE
    WHERE sp.id_tpv = p_id_tpv
      AND p.deleted_at IS NULL
      AND p.es_combustible = true
      AND p.es_vendible = true
    ORDER BY sp.orden ASC, sp.id ASC;
END;
$function$;

revoke all on function public.fn_listar_servicentro_productos(bigint) from public, anon;
grant execute on function public.fn_listar_servicentro_productos(bigint) to authenticated;


-- ══════════════════════════════════════════════════════════════════════════
-- 9) fn_get_servicentro_config  (recreada: ya recibe p_id_tpv; devuelve jsonb,
--    así que el tipo de retorno NO cambia -> create or replace)
--    Cada elemento de `productos` gana las 4 claves.
-- ══════════════════════════════════════════════════════════════════════════
create or replace function public.fn_get_servicentro_config(p_id_tpv bigint)
returns jsonb
language plpgsql
security definer
set search_path to 'pg_catalog', 'public'
as $function$
DECLARE
    v_id_tienda bigint;
    v_modo      boolean := false;
    v_columnas  smallint := 2;
    v_nombre    text;
    v_productos jsonb;
    v_res       jsonb;
    v_items     jsonb := '[]'::jsonb;
BEGIN
    SELECT tpv.id_tienda, COALESCE(tpv.modo_servicentro, false),
           COALESCE(tpv.servicentro_columnas, 2), tpv.denominacion
      INTO v_id_tienda, v_modo, v_columnas, v_nombre
      FROM public.app_dat_tpv tpv
     WHERE tpv.id = p_id_tpv;

    IF v_id_tienda IS NULL THEN
        RETURN jsonb_build_object(
            'status', 'error',
            'message', 'TPV no encontrado',
            'error_code', 'TPV_NOT_FOUND'
        );
    END IF;

    PERFORM public.check_user_has_access_to_tienda(v_id_tienda);

    -- Precio resuelto por lista: UNA sola llamada para todos los productos.
    v_res := public.fn_resolver_precio_tpv(p_id_tpv, ARRAY(
        SELECT sp.id_producto
          FROM public.app_dat_servicentro_producto sp
          JOIN public.app_dat_producto p ON p.id = sp.id_producto
         WHERE sp.id_tpv = p_id_tpv
           AND p.deleted_at IS NULL));
    IF jsonb_typeof(v_res -> 'items') = 'array' THEN
        v_items := v_res -> 'items';
    END IF;

    SELECT COALESCE(jsonb_agg(row_to_json(x)::jsonb ORDER BY x.orden, x.id), '[]'::jsonb)
      INTO v_productos
      FROM (
        SELECT sp.id,
               sp.id_producto,
               sp.orden,
               sp.color,
               p.denominacion,
               p.sku,
               p.um,
               p.imagen,
               p.es_combustible,
               p.es_vendible,
               COALESCE(pv.precio_venta_cup, 0) AS precio_venta,
               (CASE WHEN rs.r_origen = 'lista' THEN rs.r_cup
                     ELSE COALESCE(pv.precio_venta_cup, 0) END) AS precio_lista_cup,
               (CASE WHEN rs.r_origen = 'lista' THEN rs.r_usd
                     ELSE pv.precio_venta_usd END)              AS precio_lista_usd,
               COALESCE(rs.r_origen, 'general')                     AS origen_precio,
               (CASE WHEN rs.r_origen = 'lista'
                     THEN rs.r_id_lista END)                        AS id_lista
          FROM public.app_dat_servicentro_producto sp
          JOIN public.app_dat_producto p ON p.id = sp.id_producto
          LEFT JOIN LATERAL (
              SELECT pv_inner.precio_venta_cup, pv_inner.precio_venta_usd
                FROM public.app_dat_precio_venta pv_inner
               WHERE pv_inner.id_producto = p.id
                 AND (pv_inner.id_variante IS NULL OR pv_inner.id_variante = 0)
                 AND (pv_inner.fecha_hasta IS NULL OR pv_inner.fecha_hasta >= CURRENT_DATE)
               ORDER BY pv_inner.fecha_desde DESC
               LIMIT 1
          ) pv ON TRUE
          LEFT JOIN LATERAL (
              SELECT (e ->> 'usd')::numeric              AS r_usd,
                     (e ->> 'cup')::numeric              AS r_cup,
                     COALESCE(e ->> 'origen', 'general') AS r_origen,
                     (e ->> 'id_lista')::bigint          AS r_id_lista
                FROM jsonb_array_elements(v_items) e
               WHERE (e ->> 'id_producto')::bigint = p.id
                 AND (e ->> 'id_variante') IS NULL   -- fila base del producto
               LIMIT 1
          ) rs ON TRUE
         WHERE sp.id_tpv = p_id_tpv
           AND p.deleted_at IS NULL
      ) x;

    RETURN jsonb_build_object(
        'status', 'success',
        'id_tpv', p_id_tpv,
        'id_tienda', v_id_tienda,
        'tpv_denominacion', v_nombre,
        'modo_servicentro', v_modo,
        'servicentro_columnas', v_columnas,
        'productos', v_productos
    );
END;
$function$;

revoke all on function public.fn_get_servicentro_config(bigint) from public, anon;
grant execute on function public.fn_get_servicentro_config(bigint) to authenticated;


commit;

-- ══════════════════════════════════════════════════════════════════════════
-- OBJETOS QUE CREA / RECREA ESTE ARCHIVO
--
--   NUEVAS (no tocan la función original; el cliente viejo sigue igual)
--     1. public.get_productos_by_categoria_tpv_search_meta_v4(
--            bigint, bigint, bigint, text, boolean)
--        RETURNS TABLE(... 18 columnas de v3 ..., precio_lista_cup,
--            precio_lista_usd, origen_precio, id_lista)
--     3. public.get_detalle_producto_v2(bigint, bigint DEFAULT NULL)
--        jsonb: producto + {precio_lista_cup, precio_lista_usd,
--                           origen_precio, id_lista}
--     4. public.get_detalles_productos_batch_v2(bigint[], bigint DEFAULT NULL)
--        jsonb por producto con las mismas 4 claves
--     5. public.buscar_producto_por_codigo_barras_v4(text, bigint DEFAULT NULL)
--        jsonb: producto + las mismas 4 claves
--
--   RECREADAS (misma firma y DEFAULT; +4 columnas al final del TABLE)
--     2. public.fn_productos_cocina_tpv(bigint, bigint, bigint,
--            text DEFAULT NULL, boolean DEFAULT false)
--     6. public.fn_ofertas_tpv(bigint, integer DEFAULT 12)
--     7. public.fn_top_productos_tpv(bigint, integer DEFAULT 30,
--            integer DEFAULT 12)
--     8. public.fn_listar_servicentro_productos(bigint)
--     9. public.fn_get_servicentro_config(bigint)   -- jsonb, create or replace
--
--   PRIVILEGIOS: las nueve quedan SECURITY DEFINER, sin EXECUTE para public ni
--   anon, y con EXECUTE para authenticated. Las recreadas con `drop` pierden
--   el ACL viejo (que incluía anon): se les vuelve a conceder aquí.
--
-- ORDEN DE APLICACIÓN EN newa (y luego en main, misma huella):
--   01_tablas_listas_precio.sql
--   02_helpers_listas_precio.sql
--   03_rpc_gestion_listas.sql
--   04_rpc_lectura_tpv.sql          <-- fn_resolver_precio_tpv debe existir
--   05_catalogo_precio_tpv.sql      <-- ESTE ARCHIVO
--   Después: desplegar el cliente `ventiq_app` que lee los campos nuevos.
--   Las funciones `_v2`/`_v4` son aditivas: sin cliente nuevo no cambia nada
--   de lo que ve el TPV.
--
-- DECISIONES Y DESVIACIONES RESPECTO DEL ORIGINAL (ver informe de la tarea):
--   a) `precio_lista_cup/usd` llevan el precio EFECTIVO: el de la lista cuando
--      `origen_precio = 'lista'`, y el MISMO precio general que ya devolvía la
--      función cuando `origen_precio = 'general'`. No se usa el `cup` que el
--      resolvedor recalcula para la rama general (ese `cup` sale de
--      `usd_general * tasa_actual` y podría no coincidir con el CUP guardado
--      del precio general): sin lista, el resultado sigue siendo idéntico.
--   b) Se conserva `porcentaje`, `precio_venta` y `precio_descuento` de
--      `fn_ofertas_tpv` calculados sobre el precio general. Con origen 'lista'
--      el cliente debe recalcular el % de ahorro contra `precio_lista_cup`
--      (el dato ya viaja en la misma fila). No se cambia el filtro de filas.
--   c) `fn_ofertas_tpv` y `fn_top_productos_tpv` ya no hacen
--      `set_config('search_path', ...)` en el cuerpo: el `search_path` va en la
--      definición (`pg_catalog, public`). Antes lo fijaban con is_local = false,
--      lo que dejaba `public` al frente del search_path de la SESIÓN para el
--      resto de la transacción.
--   d) `get_detalle_producto_v2` y `get_detalles_productos_batch_v2` calculan
--      `precio_actual` desde la MISMA consulta que el resto (precio base
--      vigente) para no duplicarla; el valor devuelto es idéntico al de v1.
--   e) El resolvedor se llama UNA vez por consulta. En las funciones con
--      `RETURNS TABLE` se usa una CTE `MATERIALIZED` para garantizar una sola
--      evaluación; en las de jsonb (servicentro) se resuelve antes del SELECT
--      y se une con `LATERAL jsonb_array_elements` sobre el jsonb ya obtenido.
--      No hay ninguna llamada por fila.
--   f) Con `p_id_tpv` NULL (o TPV inexistente) no se llama al resolvedor y
--      todo queda con origen 'general' y las 4 columnas nuevas en el precio
--      general: el contrato viejo no cambia.
--   g) El resolvedor lanza 22023 si el TPV no existe y 42501 si el usuario no
--      puede leer su tienda. Para que un precio no tumbe la venta:
--        - las funciones que ya validan el TPV (catálogo v4, cocina y los dos
--          servicentro) no pueden llegar a ese error;
--        - `fn_ofertas_tpv` y `fn_top_productos_tpv` devuelven vacío si el TPV
--          no existe (antes devolvían ofertas de CUALQUIER tienda cuando no
--          había almacén por el que filtrar: se cierra ese hueco);
--        - `get_detalle_producto_v2`, `get_detalles_productos_batch_v2` y
--          `buscar_producto_por_codigo_barras_v4` envuelven la llamada en un
--          bloque con EXCEPTION y degradan a precio general.
--   h) `p_id_tpv` se resuelve en el servidor a partir del TPV que manda el
--      cliente; ningún cliente puede pedir el precio de una tienda que no
--      puede leer (`fn_lista_precio_exigir_lectura` dentro del resolvedor).
-- ══════════════════════════════════════════════════════════════════════════
