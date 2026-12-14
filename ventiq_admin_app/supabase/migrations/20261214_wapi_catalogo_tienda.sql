-- ============================================================================
--  WAPI — catálogo de la difusión por tienda / almacén / ubicación
--  Fecha: 2026-12-14
--  Plan: docs/planes/notificacion-clientes/PLAN_CATALOGO_ALMACEN.md (fase 1)
--
--  POR QUÉ
--  -------
--  El selector de la difusión usaba `get_productos_marketplace`, que exige
--  `mostrar_en_catalogo`, filtra por `layout_catalogo` y resuelve el precio por
--  `created_at`; y `wapi-send-products` volvía a resolver precio y stock por su
--  cuenta (histórico de precios y suma cruda de `cantidad_final`, que mezcla
--  cajas con unidades). Esta RPC es la fuente ÚNICA del catálogo de la
--  difusión: el mismo dato para lo que se ve en el selector y lo que se envía.
--
--  CONTRATO (fijado en el plan; no improvisar)
--  ------------------------------------------
--  * Alcance: `p_id_almacen` / `p_id_ubicacion` nullables. Ambos null = toda
--    la tienda (todas las ubicaciones de los almacenes no borrados). Se valida
--    que el almacén pertenezca a la tienda y que la ubicación pertenezca al
--    almacén (o a la tienda si no se indicó almacén); si no, 22023. Esto evita
--    leer stock de otra tienda por un id colado.
--  * Precio vigente: `app_v_precio_venta_base_vigente` (CURRENT_DATE + id
--    mayor, una fila por producto con la variante base). Sin fila vigente →
--    `precio_cup = 0` y `precio_usd = NULL`.
--  * Stock: `fn_stock_saldos_presentacion(p.id, p_id_almacen, p_id_ubicacion,
--    true)` en LATERAL. `cantidad_base` = suma de `equivalente_base`, el número
--    comparable entre presentaciones. `stock_texto` = "2 Cajas + 3 Unidades".
--    Nota: a nivel de tienda la suma se apoya en que las filas de inventario de
--    un producto viven en ubicaciones de su propia tienda (verificado en newa:
--    0 filas cruzadas entre tiendas al 2026-12-14; el script de verificación
--    deja ese invariante comprobado).
--  * Stock desconocido ≠ agotado (D8): sin filas de inventario en el alcance,
--    `stock_conocido = false` y `stock_texto = NULL`; "Agotado" solo cuando hay
--    filas y el equivalente en base es 0. Las filas con saldo 0 no se meten en
--    `stock_desglose` (el texto sale vacío y se resuelve a "Agotado"/NULL).
--  * Promo: UNA por producto, prioridad producto > categoría > subcategoría >
--    `aplica_todo`, luego `fecha_inicio DESC` y `id DESC`. Solo activas
--    (`estado`, `fecha_inicio <= now()`, `fecha_fin IS NULL OR >= now()`).
--    `promo_tipo` se mapea por `id_tipo_promocion` (1,10 = porcentaje;
--    2-7,11 = monto; 8 = recargo_monto; 9 = recargo_porcentaje).
--    `promo_precio_*` solo para los tipos de descuento (se calcula igual aunque
--    la promo esté condicionada: quien decide aplicarlo es
--    `promo_incondicional`, y el mensaje de la fase 2 solo cambia el precio si
--    es incondicional). `promo_requiere_medio_pago` pliega el flag con
--    `id_medio_pago_requerido` (es lo mismo que exige `promo_incondicional`).
--  * Pre-filtro de `p_solo_disponibles`: es una APROXIMACIÓN barata (EXISTS de
--    la última fila por clave con `cantidad_final > 0`). Si los saldos de un
--    producto se cancelan entre sí, el equivalente en base puede quedar en 0 y
--    la fila saldría con `tiene_stock = false`; la garantía final la da el
--    envío, que vuelve a filtrar con `stock_conocido`/`tiene_stock`.
--  * Una fila por producto (D7). El join con subcategorías puede duplicar
--    filas; aquí la subcategoría sale de un LATERAL `order by sc.id limit 1` y
--    la categoría cae a `p.id_categoria`. Así `total_count` es exacto y el
--    offset no se salta productos. Orden `denominacion, id`.
--  * Modo ids (`p_ids` no null): devuelve esos ids en el orden del array
--    (`array_position`), omitiendo ids de otra tienda y duplicados; ignora
--    búsqueda/categoría/filtros/paginación; `total_count` = filas devueltas y
--    tope de seguridad de 500 ids. NO filtra por `es_vendible` ni por imagen:
--    es el camino de "manda esto que ya elegí".
--  * Modo listado: `p.id_tienda`, `deleted_at is null`, `es_vendible`,
--    categoría, `p_solo_con_imagen`, búsqueda `unaccent` (denominación,
--    descripción, sku, código de barras, categoría, subcategoría) y
--    `p_solo_disponibles` con el pre-filtro barato: EXISTS de la última fila
--    por `(producto, variante, opción, presentación, ubicación, lote)` con
--    `cantidad_final > 0` dentro del alcance. `p_limite` se sanea a [1..200].
--  * Evaluación en dos pasos (rendimiento). `filtrados` resuelve subcategoría,
--    categoría, los filtros y `total_count` sobre todo el catálogo filtrado;
--    `pagina` aplica orden + LIMIT/OFFSET; y los LATERAL caros (presentación,
--    precio, stock, promo) corren SOLO sobre las filas de la página. Con main
--    (~10.642 productos) una página de 20 llama a
--    `fn_stock_saldos_presentacion` 20 veces, no 10.642. La semántica no cambia:
--    `total_count` se calcula en `filtrados`, antes del límite.
--
--  SEGURIDAD (D10)
--  ---------------
--  `SECURITY DEFINER` con `search_path` fijo y `EXECUTE` solo para
--  `authenticated` y `service_role` (`anon` revocado). Si `auth.uid()` no es
--  null exige `fn_user_can_access_tienda`; si es null (service_role o SQL
--  directo) no exige usuario, porque `anon` no puede ejecutarla. No se usa
--  `check_user_has_access_to_tienda` porque lanza para service_role.
--
--  IDEMPOTENTE: `create or replace`. No toca datos ni otras funciones.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.fn_wapi_catalogo_tienda(
    p_id_tienda        bigint,
    p_id_almacen       bigint   DEFAULT NULL,
    p_id_ubicacion     bigint   DEFAULT NULL,
    p_ids              bigint[] DEFAULT NULL,
    p_busqueda         text     DEFAULT NULL,
    p_id_categoria     bigint   DEFAULT NULL,
    p_solo_disponibles boolean  DEFAULT false,
    p_solo_con_imagen  boolean  DEFAULT false,
    p_limite           integer  DEFAULT 50,
    p_offset           integer  DEFAULT 0
)
RETURNS TABLE (
    id_producto               bigint,
    sku                       text,
    denominacion              text,
    descripcion               text,
    imagen                    text,
    id_categoria              bigint,
    categoria_nombre          text,
    id_subcategoria           bigint,
    subcategoria_nombre       text,
    presentacion_base         text,
    precio_cup                numeric,
    precio_usd                numeric,
    promo_id                  bigint,
    promo_nombre              text,
    promo_codigo              text,
    promo_tipo                text,
    promo_valor               numeric,
    promo_min_compra          numeric,
    promo_requiere_medio_pago boolean,
    promo_precio_cup          numeric,
    promo_precio_usd          numeric,
    promo_incondicional       boolean,
    cantidad                  numeric,
    cantidad_base             numeric,
    stock_texto               text,
    stock_desglose            jsonb,
    stock_conocido            boolean,
    tiene_stock               boolean,
    total_count               bigint
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_catalog
AS $function$
DECLARE
    v_limite   integer;
    v_offset   integer;
    v_ids      bigint[];
    v_busqueda text;
BEGIN
    -- ── 1 · Guard por tienda (D10) ─────────────────────────────────────────
    -- `anon` no tiene EXECUTE, así que la única llamada sin usuario es
    -- service_role o SQL directo; en ese caso no se exige pertenencia.
    IF auth.uid() IS NOT NULL
       AND NOT public.fn_user_can_access_tienda(p_id_tienda) THEN
        RAISE EXCEPTION 'Sin acceso a la tienda %', p_id_tienda
            USING ERRCODE = '42501',
                  HINT = 'fn_wapi_catalogo_tienda: el usuario no pertenece a la tienda';
    END IF;

    -- ── 2 · Validación del alcance ─────────────────────────────────────────
    IF p_id_almacen IS NOT NULL
       AND NOT EXISTS (SELECT 1
                         FROM public.app_dat_almacen a
                        WHERE a.id = p_id_almacen
                          AND a.id_tienda = p_id_tienda
                          AND a.deleted_at IS NULL) THEN
        RAISE EXCEPTION 'El almacén % no pertenece a la tienda %', p_id_almacen, p_id_tienda
            USING ERRCODE = '22023';
    END IF;

    IF p_id_ubicacion IS NOT NULL
       AND NOT EXISTS (SELECT 1
                         FROM public.app_dat_layout_almacen la
                         JOIN public.app_dat_almacen a ON a.id = la.id_almacen
                        WHERE la.id = p_id_ubicacion
                          AND la.deleted_at IS NULL
                          AND a.deleted_at IS NULL
                          AND a.id_tienda = p_id_tienda
                          AND (p_id_almacen IS NULL OR la.id_almacen = p_id_almacen)) THEN
        RAISE EXCEPTION 'La ubicación % no pertenece a la tienda % (almacén %)',
              p_id_ubicacion, p_id_tienda, COALESCE(p_id_almacen::text, 'cualquiera')
            USING ERRCODE = '22023';
    END IF;

    -- ── 3 · Saneado de parámetros ──────────────────────────────────────────
    v_busqueda := NULLIF(btrim(COALESCE(p_busqueda, '')), '');
    v_limite   := LEAST(GREATEST(COALESCE(p_limite, 50), 1), 200);
    v_offset   := GREATEST(COALESCE(p_offset, 0), 0);

    -- En modo ids el array se deduplica conservando el orden de la primera
    -- aparición, y se recorta al tope de seguridad de 500.
    IF p_ids IS NOT NULL THEN
        SELECT array_agg(t.id ORDER BY t.ord)
          INTO v_ids
          FROM (SELECT DISTINCT ON (x.id) x.id, x.ord
                  FROM unnest(p_ids[1:500]) WITH ORDINALITY AS x(id, ord)
                 ORDER BY x.id, x.ord) t;
    END IF;

    -- ── 4 · Consulta ───────────────────────────────────────────────────────
    -- Tres pasos a propósito:
    --   prods     → filas candidatas (ids pedidos o vendibles de la tienda).
    --   filtrados → subcategoría/categoría, filtros finos y total_count. Aquí
    --               todavía NO se toca precio, promo, stock ni presentación.
    --   pagina    → orden + LIMIT/OFFSET.
    --   SELECT    → LATERAL caros solo sobre las filas de la página.
    RETURN QUERY
    WITH prods AS (
        -- Modo ids: los ids pedidos de la tienda, sin otros filtros (ni
        -- `es_vendible`, que en este camino ya lo decidió quien seleccionó).
        SELECT p.*
          FROM public.app_dat_producto p
         WHERE p_ids IS NOT NULL
           AND p.id = ANY (v_ids)
           AND p.id_tienda = p_id_tienda
           AND p.deleted_at IS NULL
        UNION ALL
        -- Modo listado: los vendibles de la tienda; los filtros finos van
        -- fuera para que la búsqueda pueda usar la categoría resuelta.
        SELECT p.*
          FROM public.app_dat_producto p
         WHERE p_ids IS NULL
           AND p.id_tienda = p_id_tienda
           AND p.deleted_at IS NULL
           AND COALESCE(p.es_vendible, false)
    ),
    filtrados AS (
        SELECT p.*,
               sub.id_subcategoria,
               sub.subcategoria_nombre,
               sub.id_categoria_padre,
               cat.categoria_nombre,
               count(*) OVER () AS total_count
          FROM prods p
          -- Subcategoría: una sola, determinista (D7).
          LEFT JOIN LATERAL (
              SELECT sc.id              AS id_subcategoria,
                     sc.denominacion    AS subcategoria_nombre,
                     sc.idcategoria     AS id_categoria_padre
                FROM public.app_dat_productos_subcategorias ps
                JOIN public.app_dat_subcategorias sc ON sc.id = ps.id_sub_categoria
               WHERE ps.id_producto = p.id
               ORDER BY sc.id
               LIMIT 1
          ) sub ON TRUE
          -- Categoría: la de la subcategoría o el fallback del producto.
          LEFT JOIN LATERAL (
              SELECT c.denominacion AS categoria_nombre
                FROM public.app_dat_categoria c
               WHERE c.id = COALESCE(sub.id_categoria_padre, p.id_categoria)
               LIMIT 1
          ) cat ON TRUE
         WHERE p_ids IS NOT NULL
            OR (
                   (p_id_categoria IS NULL
                    OR COALESCE(sub.id_categoria_padre, p.id_categoria) = p_id_categoria)
               AND (NOT COALESCE(p_solo_con_imagen, false)
                    OR COALESCE(p.imagen, '') <> '')
               AND (v_busqueda IS NULL
                    OR public.unaccent(p.denominacion)    ILIKE public.unaccent('%' || v_busqueda || '%')
                    OR public.unaccent(p.descripcion)     ILIKE public.unaccent('%' || v_busqueda || '%')
                    OR public.unaccent(p.sku)             ILIKE public.unaccent('%' || v_busqueda || '%')
                    OR public.unaccent(p.codigo_barras)   ILIKE public.unaccent('%' || v_busqueda || '%')
                    OR public.unaccent(cat.categoria_nombre)    ILIKE public.unaccent('%' || v_busqueda || '%')
                    OR public.unaccent(sub.subcategoria_nombre) ILIKE public.unaccent('%' || v_busqueda || '%'))
               AND (NOT COALESCE(p_solo_disponibles, false)
                    OR EXISTS (
                           SELECT 1
                             FROM public.app_dat_inventario_productos ip
                             JOIN public.app_dat_layout_almacen la ON la.id = ip.id_ubicacion
                             JOIN public.app_dat_almacen a ON a.id = la.id_almacen
                            WHERE ip.id_producto = p.id
                              AND a.id_tienda = p_id_tienda
                              AND la.deleted_at IS NULL
                              AND a.deleted_at IS NULL
                              AND ip.cantidad_final > 0
                              AND (p_id_almacen IS NULL OR la.id_almacen = p_id_almacen)
                              AND (p_id_ubicacion IS NULL OR ip.id_ubicacion = p_id_ubicacion)
                              AND ip.id = (
                                      SELECT max(ip2.id)
                                        FROM public.app_dat_inventario_productos ip2
                                       WHERE ip2.id_producto = ip.id_producto
                                         AND COALESCE(ip2.id_variante, 0)         = COALESCE(ip.id_variante, 0)
                                         AND COALESCE(ip2.id_opcion_variante, 0)  = COALESCE(ip.id_opcion_variante, 0)
                                         AND COALESCE(ip2.id_presentacion, 0)     = COALESCE(ip.id_presentacion, 0)
                                         AND COALESCE(ip2.id_ubicacion, 0)        = COALESCE(ip.id_ubicacion, 0)
                                         AND COALESCE(ip2.id_lote, 0)             = COALESCE(ip.id_lote, 0)
                              )
                      ))
               )
    ),
    pagina AS (
        SELECT f.*
          FROM filtrados f
         ORDER BY CASE WHEN p_ids IS NOT NULL THEN array_position(v_ids, f.id) END NULLS LAST,
                  f.denominacion,
                  f.id
         LIMIT  CASE WHEN p_ids IS NOT NULL THEN 500 ELSE v_limite END
         OFFSET CASE WHEN p_ids IS NOT NULL THEN 0   ELSE v_offset END
    )
    SELECT
        p.id,
        p.sku::text,
        p.denominacion::text,
        p.descripcion::text,
        p.imagen::text                                          AS imagen,
        COALESCE(p.id_categoria_padre, p.id_categoria)          AS id_categoria,
        p.categoria_nombre::text                                AS categoria_nombre,
        p.id_subcategoria                                       AS id_subcategoria,
        p.subcategoria_nombre::text                             AS subcategoria_nombre,
        pres.denominacion::text                                 AS presentacion_base,
        COALESCE(pv.precio_venta_cup, 0)::numeric               AS precio_cup,
        pv.precio_venta_usd::numeric                            AS precio_usd,
        promo.id                                                AS promo_id,
        promo.nombre::text                                      AS promo_nombre,
        promo.codigo_promocion::text                            AS promo_codigo,
        CASE
            WHEN promo.id_tipo_promocion IN (1, 10)             THEN 'porcentaje'
            WHEN promo.id_tipo_promocion IN (2, 3, 4, 5, 6, 7, 11) THEN 'monto'
            WHEN promo.id_tipo_promocion = 8                    THEN 'recargo_monto'
            WHEN promo.id_tipo_promocion = 9                    THEN 'recargo_porcentaje'
        END                                                     AS promo_tipo,
        promo.valor_descuento::numeric                          AS promo_valor,
        promo.min_compra::numeric                               AS promo_min_compra,
        promo.requiere_medio_pago::boolean                      AS promo_requiere_medio_pago,
        -- Precio promocional solo para descuentos (los recargos no abaratan
        -- nada y el catálogo de la difusión no los aplica como precio).
        CASE
            WHEN promo.id IS NULL OR pv.precio_venta_cup IS NULL       THEN NULL
            WHEN promo.id_tipo_promocion IN (1, 10)
                THEN round(pv.precio_venta_cup * (1 - COALESCE(promo.valor_descuento, 0) / 100.0))
            WHEN promo.id_tipo_promocion IN (2, 3, 4, 5, 6, 7, 11)
                THEN GREATEST(round(pv.precio_venta_cup - COALESCE(promo.valor_descuento, 0)), 0)
        END                                                     AS promo_precio_cup,
        CASE
            WHEN promo.id IS NULL OR pv.precio_venta_usd IS NULL       THEN NULL
            WHEN promo.id_tipo_promocion IN (1, 10)
                THEN round(pv.precio_venta_usd * (1 - COALESCE(promo.valor_descuento, 0) / 100.0))
            WHEN promo.id_tipo_promocion IN (2, 3, 4, 5, 6, 7, 11)
                THEN GREATEST(round(pv.precio_venta_usd - COALESCE(promo.valor_descuento, 0)), 0)
        END                                                     AS promo_precio_usd,
        COALESCE(
            promo.id_tipo_promocion IN (1, 10, 2, 3, 4, 5, 6, 7, 11)
            AND COALESCE(promo.min_compra, 0) <= 1
            AND NOT COALESCE(promo.requiere_medio_pago, false),
            false)                                              AS promo_incondicional,
        st.cantidad                                             AS cantidad,
        st.cantidad_base                                        AS cantidad_base,
        CASE
            WHEN jsonb_array_length(st.desglose) > 0
                THEN public.fn_formatear_stock_mixto(st.desglose, false, NULL)
            WHEN st.filas > 0 THEN 'Agotado'
        END                                                     AS stock_texto,
        st.desglose                                             AS stock_desglose,
        (st.filas > 0)                                          AS stock_conocido,
        (st.cantidad_base > 0)                                  AS tiene_stock,
        p.total_count                                           AS total_count
      FROM pagina p
      -- Presentación base (sin recursión): la marcada `es_base`, si no la menor.
      LEFT JOIN LATERAL (
          SELECT np.denominacion
            FROM public.app_dat_producto_presentacion pp
            JOIN public.app_nom_presentacion np ON np.id = pp.id_presentacion
           WHERE pp.id_producto = p.id
           ORDER BY pp.es_base DESC NULLS LAST, pp.id
           LIMIT 1
      ) pres ON TRUE
      -- Precio vigente de la variante base (una fila por producto).
      LEFT JOIN public.app_v_precio_venta_base_vigente pv
             ON pv.id_producto = p.id
      -- Stock exacto por fila, en el alcance pedido (solo para la página).
      LEFT JOIN LATERAL (
          SELECT COALESCE(sum(s.saldo), 0)            AS cantidad,
                 COALESCE(sum(s.equivalente_base), 0) AS cantidad_base,
                 count(*)                             AS filas,
                 COALESCE(
                     jsonb_agg(
                         jsonb_build_object(
                             'id_presentacion', s.id_presentacion,
                             'nombre',          s.presentacion_nombre,
                             'sku_codigo',      s.sku_codigo,
                             'cantidad',        s.saldo,
                             'factor_rel',      s.factor_rel,
                             'es_base',         s.es_base,
                             'nivel',           s.nivel,
                             'equivalente_base', s.equivalente_base
                         )
                         ORDER BY s.nivel NULLS LAST, s.id_presentacion
                     ) FILTER (WHERE COALESCE(s.saldo, 0) <> 0),
                     '[]'::jsonb)                     AS desglose
            FROM public.fn_stock_saldos_presentacion(
                     p.id, p_id_almacen, p_id_ubicacion, true) AS s
      ) st ON TRUE
      -- Promo: una sola por producto, por prioridad y luego la más reciente.
      LEFT JOIN LATERAL (
          SELECT pr.id,
                 pr.nombre,
                 pr.codigo_promocion,
                 pr.id_tipo_promocion,
                 pr.valor_descuento,
                 pr.min_compra,
                 (COALESCE(pr.requiere_medio_pago, false)
                  OR pr.id_medio_pago_requerido IS NOT NULL) AS requiere_medio_pago
            FROM public.app_mkt_promociones pr
            CROSS JOIN LATERAL (
                SELECT CASE
                           WHEN EXISTS (
                                   SELECT 1
                                     FROM public.app_mkt_promocion_productos pp
                                    WHERE pp.id_promocion = pr.id
                                      AND pp.id_producto = p.id) THEN 1
                           WHEN COALESCE(p.id_categoria_padre, p.id_categoria) IS NOT NULL
                                AND EXISTS (
                                   SELECT 1
                                     FROM public.app_mkt_promocion_productos pp
                                    WHERE pp.id_promocion = pr.id
                                      AND pp.id_categoria = COALESCE(p.id_categoria_padre, p.id_categoria)) THEN 2
                           WHEN p.id_subcategoria IS NOT NULL AND EXISTS (
                                   SELECT 1
                                     FROM public.app_mkt_promocion_productos pp
                                    WHERE pp.id_promocion = pr.id
                                      AND pp.id_subcategoria = p.id_subcategoria) THEN 3
                           WHEN COALESCE(pr.aplica_todo, false) THEN 4
                       END AS prioridad
            ) m
           WHERE pr.id_tienda = p_id_tienda
             AND COALESCE(pr.estado, false)
             AND pr.fecha_inicio <= now()
             AND (pr.fecha_fin IS NULL OR pr.fecha_fin >= now())
             AND m.prioridad IS NOT NULL
           ORDER BY m.prioridad, pr.fecha_inicio DESC NULLS LAST, pr.id DESC
           LIMIT 1
      ) promo ON TRUE
     ORDER BY CASE WHEN p_ids IS NOT NULL THEN array_position(v_ids, p.id) END NULLS LAST,
              p.denominacion,
              p.id;
END;
$function$;

COMMENT ON FUNCTION public.fn_wapi_catalogo_tienda(
    bigint, bigint, bigint, bigint[], text, bigint, boolean, boolean, integer, integer) IS
    'Catálogo de la difusión de WAPI: productos vendibles (o los ids pedidos) de '
    'una tienda en un alcance tienda/almacén/ubicación, con precio vigente, una '
    'promo resuelta por prioridad, cantidad mixta por presentación y total_count. '
    'Fuente única del selector del admin y del caption/resumen del envío. '
    'Los LATERAL caros (precio, promo, stock, presentación) corren solo sobre la '
    'página, no sobre todo el catálogo.';

REVOKE ALL ON FUNCTION public.fn_wapi_catalogo_tienda(
    bigint, bigint, bigint, bigint[], text, bigint, boolean, boolean, integer, integer)
    FROM public, anon;
GRANT EXECUTE ON FUNCTION public.fn_wapi_catalogo_tienda(
    bigint, bigint, bigint, bigint[], text, bigint, boolean, boolean, integer, integer)
    TO authenticated, service_role;

-- ----------------------------------------------------------------------------
-- Verificación manual (NO se ejecuta automáticamente):
--
--   SELECT p.proname, pg_get_function_identity_arguments(p.oid)
--     FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
--    WHERE n.nspname = 'public' AND p.proname = 'fn_wapi_catalogo_tienda';
--
--   SELECT has_function_privilege('anon',
--            'public.fn_wapi_catalogo_tienda(bigint,bigint,bigint,bigint[],text,bigint,boolean,boolean,integer,integer)',
--            'execute') AS anon_puede;           -- false
--
--   SELECT count(*) AS filas, max(total_count) AS total
--     FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, NULL, NULL, false, false, 5, 0);
--
-- El script completo está en lib/sql/wapi/verificar_catalogo_tienda.sql.
-- ----------------------------------------------------------------------------
