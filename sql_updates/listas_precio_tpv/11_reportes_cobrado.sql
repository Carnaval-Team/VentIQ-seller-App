-- ============================================================================
-- 11 — Reportes: ingreso, ganancia y margen sobre lo COBRADO (F7 / §5)
-- ============================================================================
-- Plan: tasks/plan_listas_precios_tpv.md §5 (D9, D13, D17, D25, D31).
-- Contrato: sql_updates/listas_precio_tpv/00_contrato.md.
-- Entorno de aplicación y prueba: newa (MCP supabase-debug). main solo lectura.
--
-- OBJETIVO
--   La ganancia y los ingresos de los reportes salen del importe real de la
--   línea vendida (lo cobrado), no del precio general del catálogo. El valor
--   del inventario a precio de venta (`valor_inventario_venta`) SIGUE usando el
--   precio general.
--
-- DE DÓNDE SALE «LO COBRADO»
--   public.app_dat_extraccion_productos (línea de la operación de venta):
--     · importe                       -> importe cobrado en CUP (lo escriben todas
--                                        las rutas de venta, incluidas producto-v1)
--     · importe_neto_cup_equivalente  -> mismo importe en CUP para las líneas v1
--     · cantidad, precio_unitario     -> precio unitario cobrado (NULL en USD)
--     · snapshot_precio               -> snapshot de la línea
--   Para las líneas de una lista de precios el TPV guarda en `snapshot_precio`:
--     { "origen_precio": "lista" | "general", "id_lista": <bigint>,
--       "tasa_lista": <numeric>, "metodo_redondeo": <text>, ... }
--   `fn_lista_precio_linea_es_lista(jsonb)` centraliza esa lectura (acepta
--   también `origen` y `origenPrecio` como alias, por si el cliente F4 usa el
--   nombre del modelo Dart).
--
-- POR QUÉ HAY UN COALESCE AL COMPORTAMIENTO ACTUAL (regla dura nº 2)
--   Las ventas anteriores a las listas NO tienen snapshot de lista. Y, medido en
--   newa (tienda 4), el precio general vigente YA no coincide con lo cobrado en
--   el histórico: producto 2 «Agua Pura» general 8000.00 CUP y media cobrada
--   6946.6 CUP; producto 8 «Refresco» general 5100.00 y la última fila de
--   app_dat_precio_venta 1000.00. Por eso el cambio SOLO aplica a las líneas
--   con origen `lista`; en el resto se conserva exactamente la fórmula anterior
--   y, sin listas asignadas, la salida es idéntica fila a fila (verificado).
--   Pasar TODO el histórico a lo cobrado es una decisión de negocio aparte:
--   cambiaría los reportes de las tiendas sin listas (§ «Riesgos» del informe).
--
-- REGLAS RESPETADAS
--   · No se recalculan ventas, pagos, costos ni liquidaciones: solo cambia la
--     lectura que hacen los reportes.
--   · D25: los productos que son solo ingredientes siguen excluidos (no tienen
--     línea de venta propia); se comprueba antes y después.
--   · D17: `fn_reporte_ventas_con_proveedor_precios_actuales` NO se toca.
--   · Sin cambios: `fn_vista_precios_productos3`, `get_margenes_comerciales_by_tienda`.
--   · `create or replace` conserva DEFAULT, privilegios, SECURITY INVOKER y
--     search_path actuales de cada función (no se añade `SET search_path` ni
--     SECURITY DEFINER: ver nota de seguridad al final del encabezado).
--
-- NOTA DE SEGURIDAD (desviación consciente de la regla «SECURITY DEFINER»)
--   `obtener_ipv` y `fn_reporte_ventas_ganancias` son hoy SECURITY INVOKER y
--   tienen EXECUTE para PUBLIC/anon. Convertirlas a SECURITY DEFINER las haría
--   correr como `postgres` (superusuario, sin RLS): cualquier `anon` podría
--   volcar ventas e inventario de cualquier tienda. `obtener_ipv` además no
--   llama a `check_user_has_access_to_tienda`. Se conserva el modo actual.
--   Si se quisiera DEFINER, primero hay que añadir esa comprobación de tienda.
--
-- ORDEN DE APLICACIÓN: 01 → 02 → 03 → 04 → 05 → 08 → 10 → **11**.
-- Idempotente: se puede volver a ejecutar.
-- Dependencias: el DDL solo necesita `app_dat_extraccion_productos` (columnas
-- `snapshot_precio`, `importe*`, `precio_unitario`, `cantidad`), que ya existe en
-- main y en newa. El bloque de verificación V7 sí lee `app_dat_lista_precio*`
-- (script 01): si F1 no está aplicado, V7 falla y el resto de bloques no.
-- ============================================================================


-- ============================================================================
-- 11.0 Helper: ¿la línea se cobró con precio de lista?
-- ============================================================================
-- IMMUTABLE y sin acceso a tablas: solo lee el jsonb recibido.
-- Se deja EXECUTE para PUBLIC a propósito: las funciones de reporte son
-- SECURITY INVOKER y la llaman; revocarlo rompería a los mismos roles.
create or replace function public.fn_lista_precio_linea_es_lista(p_snapshot jsonb)
returns boolean
language sql
immutable
parallel safe
set search_path = pg_catalog
as $function$
    select coalesce(
               lower(coalesce(
                   p_snapshot ->> 'origen_precio',
                   p_snapshot ->> 'origen',
                   p_snapshot ->> 'origenPrecio'
               )) = 'lista',
               false
           );
$function$;

comment on function public.fn_lista_precio_linea_es_lista(jsonb) is
'D9/D13: true si el snapshot_precio de la línea de venta declara precio de LISTA
(origen_precio = lista). NULL/vacío/sin origen -> false (comportamiento general).';


-- ============================================================================
-- 11.1 obtener_ipv  (IPV — InventoryService)
-- ============================================================================
-- CAMBIO
--   `valor_total_ventas` (y `margen_porcentaje`) pasan a lo cobrado SOLO en la
--   porción de ventas cuya línea trae snapshot de lista.
--   `valor_inventario_venta` NO cambia: sigue con el precio general.
--   Sin líneas de lista, la fórmula es exactamente la anterior.
-- ============================================================================
create or replace function public.obtener_ipv(
    p_id_tienda bigint,
    p_id_almacen bigint default null::bigint,
    p_fecha_desde text default null::text,
    p_fecha_hasta text default null::text,
    p_include_zero boolean default false
)
returns table(
    id_almacen bigint, almacen text, id_ubicacion bigint, ubicacion text,
    id_producto bigint, nombre_producto text, codigo text, categoria text,
    cantidad_disponible numeric, reservado numeric, cantidad_inicial numeric,
    cantidad_final numeric, cantidad_entradas numeric, cantidad_extracciones numeric,
    cantidad_ventas numeric, valor_total_ventas numeric, precio_venta numeric,
    costo_promedio_usd numeric, costo_promedio_cup numeric, costo_inventario_usd numeric,
    costo_inventario_cup numeric, valor_inventario_venta numeric, dias_inventario numeric,
    rotacion_anual numeric, margen_porcentaje numeric, tasa_conversion numeric,
    fecha_consulta timestamp without time zone, tiene_inventario boolean, sku text,
    id_categoria bigint, nombre_comercial text, denominacion_corta text, descripcion text,
    descripcion_corta text, um text, es_refrigerado boolean, es_fragil boolean,
    es_peligroso boolean, es_vendible boolean, es_comprable boolean,
    es_inventariable boolean, es_por_lotes boolean, dias_alert_caducidad numeric,
    producto_created_at timestamp without time zone, imagen text, es_elaborado boolean,
    es_servicio boolean, deleted_at timestamp without time zone
)
language plpgsql
stable
as $function$
DECLARE
    v_fecha_desde_ts TIMESTAMP;
    v_fecha_hasta_ts TIMESTAMP;
BEGIN
    -- Validaciones
    IF p_id_tienda IS NULL THEN
        RAISE EXCEPTION 'El id_tienda es obligatorio';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM app_dat_tienda t WHERE t.id = p_id_tienda) THEN
        RAISE EXCEPTION 'La tienda con ID % no existe', p_id_tienda;
    END IF;

    IF p_id_almacen IS NOT NULL THEN
        IF NOT EXISTS (SELECT 1 FROM app_dat_almacen a WHERE a.id = p_id_almacen) THEN
            RAISE EXCEPTION 'El almacén con ID % no existe', p_id_almacen;
        END IF;
    END IF;

    IF p_fecha_desde IS NOT NULL AND p_fecha_hasta IS NOT NULL AND p_fecha_desde > p_fecha_hasta THEN
        RAISE EXCEPTION 'La fecha desde no puede ser mayor que la fecha hasta';
    END IF;

    -- CONVERSIÓN CORRECTA DE FECHAS A TIMESTAMP
    -- p_fecha_desde: inicio del día (00:00:00)
    -- p_fecha_hasta: fin del día (23:59:59)
    v_fecha_desde_ts := CASE WHEN p_fecha_desde IS NOT NULL THEN p_fecha_desde::TIMESTAMP ELSE NULL END;
    v_fecha_hasta_ts := CASE WHEN p_fecha_hasta IS NOT NULL THEN (p_fecha_hasta::DATE + INTERVAL '1 day' - INTERVAL '1 second')::TIMESTAMP ELSE NULL END;

    RAISE NOTICE 'DEBUG: v_fecha_desde_ts = %, v_fecha_hasta_ts = %', v_fecha_desde_ts, v_fecha_hasta_ts;

    RETURN QUERY
    WITH precio_venta_productos AS (
        SELECT DISTINCT ON (pv.id_producto)
            pv.id_producto, pv.precio_venta_cup
        FROM app_dat_precio_venta pv
        WHERE pv.id_variante IS NULL OR pv.id_variante = 0
        ORDER BY pv.id_producto, pv.created_at DESC
    ),
    productos_base AS (
        SELECT DISTINCT p.id, p.denominacion AS nombre_producto_base, p.codigo_barras as codigo,
            c.denominacion as categoria, COALESCE(pv.precio_venta_cup, 0) as precio_venta, t.id as id_tienda_filtro,
            p.sku, p.id_categoria, p.nombre_comercial, p.denominacion_corta, p.descripcion, p.descripcion_corta,
            p.um, p.es_refrigerado, p.es_fragil, p.es_peligroso, p.es_vendible, p.es_comprable,
            p.es_inventariable, p.es_por_lotes, p.dias_alert_caducidad, p.created_at AS producto_created_at,
            p.imagen, p.es_elaborado, p.es_servicio, p.deleted_at
        FROM app_dat_producto p
        INNER JOIN app_dat_tienda t ON p.id_tienda = t.id
        LEFT JOIN precio_venta_productos pv ON p.id = pv.id_producto
        LEFT JOIN app_dat_categoria c ON p.id_categoria = c.id
        WHERE p.es_inventariable = true AND t.id = p_id_tienda
          AND (p.es_elaborado IS NULL OR p.es_elaborado = false)
          AND (p.es_servicio IS NULL OR p.es_servicio = false)
    ),
    ubicaciones_filtro AS (
        SELECT l.id AS id_ubicacion, l.denominacion AS ubicacion, a.id AS id_almacen, a.denominacion AS almacen, t.id AS id_tienda
        FROM app_dat_layout_almacen l
        INNER JOIN app_dat_almacen a ON l.id_almacen = a.id
        INNER JOIN app_dat_tienda t ON a.id_tienda = t.id
        WHERE t.id = p_id_tienda AND (p_id_almacen IS NULL OR a.id = p_id_almacen)
    ),
    primer_registro_rango AS (
        SELECT DISTINCT ON (i.id_producto, COALESCE(i.id_presentacion, 0), COALESCE(i.id_ubicacion, 0))
            i.id_producto, i.id_ubicacion, i.id_presentacion,
            i.cantidad_inicial
        FROM app_dat_inventario_productos i
        INNER JOIN ubicaciones_filtro uf ON i.id_ubicacion = uf.id_ubicacion
        WHERE (v_fecha_desde_ts IS NULL OR i.created_at >= v_fecha_desde_ts)
          AND (v_fecha_hasta_ts IS NULL OR i.created_at <= v_fecha_hasta_ts)
        ORDER BY i.id_producto, COALESCE(i.id_presentacion, 0), COALESCE(i.id_ubicacion, 0), i.created_at ASC, i.id ASC
    ),
    ultimo_registro_antes AS (
        SELECT DISTINCT ON (i.id_producto, COALESCE(i.id_presentacion, 0), COALESCE(i.id_ubicacion, 0))
            i.id_producto, i.id_ubicacion, i.id_presentacion,
            i.cantidad_final
        FROM app_dat_inventario_productos i
        INNER JOIN ubicaciones_filtro uf ON i.id_ubicacion = uf.id_ubicacion
        WHERE v_fecha_desde_ts IS NOT NULL AND i.created_at < v_fecha_desde_ts
        ORDER BY i.id_producto, COALESCE(i.id_presentacion, 0), COALESCE(i.id_ubicacion, 0), i.created_at DESC, i.id DESC
    ),
    inventario_inicial AS (
        SELECT 
            COALESCE(prr.id_producto, ura.id_producto) as id_producto,
            COALESCE(prr.id_ubicacion, ura.id_ubicacion) as id_ubicacion,
            COALESCE(prr.id_presentacion, ura.id_presentacion) as id_presentacion,
            CASE 
                WHEN prr.id_producto IS NOT NULL THEN prr.cantidad_inicial
                WHEN ura.id_producto IS NOT NULL THEN ura.cantidad_final
                ELSE 0 
            END as cantidad_inicial
        FROM primer_registro_rango prr
        FULL OUTER JOIN ultimo_registro_antes ura ON (
            prr.id_producto = ura.id_producto 
            AND COALESCE(prr.id_presentacion, 0) = COALESCE(ura.id_presentacion, 0)
            AND prr.id_ubicacion = ura.id_ubicacion
        )
    ),
    inventario_final AS (
        SELECT DISTINCT ON (i.id_producto, COALESCE(i.id_presentacion, 0), COALESCE(i.id_ubicacion, 0))
            i.id_producto, i.id_ubicacion, i.id_presentacion,
            i.cantidad_final, i.created_at
        FROM app_dat_inventario_productos i
        INNER JOIN ubicaciones_filtro uf ON i.id_ubicacion = uf.id_ubicacion
        WHERE (v_fecha_hasta_ts IS NULL OR i.created_at <= v_fecha_hasta_ts)
        ORDER BY i.id_producto, COALESCE(i.id_presentacion, 0), COALESCE(i.id_ubicacion, 0), i.created_at DESC, i.id DESC
    ),
    inventario_completo AS (
        SELECT 
            COALESCE(ii.id_producto, ifin.id_producto) as id_producto,
            COALESCE(ii.id_ubicacion, ifin.id_ubicacion) as id_ubicacion,
            COALESCE(ii.id_presentacion, ifin.id_presentacion) as id_presentacion,
            COALESCE(ii.cantidad_inicial, 0) as cantidad_inicial,
            COALESCE(ifin.cantidad_final, 0) as cantidad_final
        FROM inventario_inicial ii
        FULL OUTER JOIN inventario_final ifin ON (
            ii.id_producto = ifin.id_producto
            AND COALESCE(ii.id_presentacion, 0) = COALESCE(ifin.id_presentacion, 0)
            AND COALESCE(ii.id_ubicacion, 0) = COALESCE(ifin.id_ubicacion, 0)
        )
    ),
    estados_actuales AS (
        -- Obtener el último estado de cada operación de forma segura
        SELECT DISTINCT ON (id_operacion) 
            id_operacion, 
            estado
        FROM app_dat_estado_operacion
        ORDER BY id_operacion, created_at DESC, id DESC
    ),
    stock_reservado AS (
        SELECT ep.id_producto, 
            COALESCE(ep.id_presentacion, 0) as id_presentacion,
            ep.id_ubicacion, SUM(ep.cantidad) AS reservado
        FROM app_dat_extraccion_productos ep
        INNER JOIN app_dat_operaciones o ON ep.id_operacion = o.id
        INNER JOIN estados_actuales ea ON o.id = ea.id_operacion
        WHERE ea.estado = 1 -- Solo si su estado ACTUAL es PENDIENTE
        GROUP BY ep.id_producto, COALESCE(ep.id_presentacion, 0), ep.id_ubicacion
    ),
    entradas_periodo AS (
        SELECT rp.id_producto, COALESCE(rp.id_presentacion, 0) as id_presentacion,
            rp.id_ubicacion, SUM(rp.cantidad) as cantidad_entradas
        FROM app_dat_operacion_recepcion orp
        INNER JOIN app_dat_operaciones o ON orp.id_operacion = o.id
        INNER JOIN app_dat_recepcion_productos rp ON o.id = rp.id_operacion
        INNER JOIN app_dat_inventario_productos i ON rp.id = i.id_recepcion
        INNER JOIN estados_actuales ea ON o.id = ea.id_operacion
        WHERE o.id_tienda = p_id_tienda
          AND ea.estado = 2 -- Solo si su estado ACTUAL es COMPLETADA
          AND (v_fecha_hasta_ts IS NULL OR i.created_at <= v_fecha_hasta_ts)
          AND (v_fecha_desde_ts IS NULL OR i.created_at >= v_fecha_desde_ts)
        GROUP BY rp.id_producto, COALESCE(rp.id_presentacion, 0), rp.id_ubicacion
    ),
    extracciones_periodo AS (
        SELECT ep.id_producto, COALESCE(ep.id_presentacion, 0) as id_presentacion,
            ep.id_ubicacion, SUM(ep.cantidad) as cantidad_extracciones
        FROM app_dat_operacion_extraccion oe
        INNER JOIN app_dat_operaciones o ON oe.id_operacion = o.id
        INNER JOIN app_dat_extraccion_productos ep ON o.id = ep.id_operacion
        INNER JOIN app_dat_inventario_productos i ON ep.id = i.id_extraccion
        INNER JOIN estados_actuales ea ON o.id = ea.id_operacion
        WHERE o.id_tienda = p_id_tienda
          AND ea.estado = 2 -- Solo si su estado ACTUAL es COMPLETADA
          AND (v_fecha_hasta_ts IS NULL OR i.created_at <= v_fecha_hasta_ts)
          AND (v_fecha_desde_ts IS NULL OR i.created_at >= v_fecha_desde_ts)
        GROUP BY ep.id_producto, COALESCE(ep.id_presentacion, 0), ep.id_ubicacion
    ),
    -- D9/D13: se separa la porción de unidades cobradas con precio de LISTA
    -- (snapshot de la línea) del resto, que conserva la fórmula histórica.
    ventas_periodo AS (
        SELECT ep.id_producto, COALESCE(ep.id_presentacion, 0) as id_presentacion,
            ep.id_ubicacion, SUM(ep.cantidad) as cantidad_ventas,
            SUM(CASE WHEN public.fn_lista_precio_linea_es_lista(ep.snapshot_precio)
                     THEN ep.cantidad ELSE 0 END) as cantidad_ventas_lista,
            SUM(CASE WHEN public.fn_lista_precio_linea_es_lista(ep.snapshot_precio)
                     THEN COALESCE(ep.importe_neto_cup_equivalente, ep.importe,
                                   ep.cantidad * ep.precio_unitario) ELSE 0 END) as importe_ventas_lista
        FROM app_dat_operacion_venta ov
        INNER JOIN app_dat_operaciones o ON ov.id_operacion = o.id
        INNER JOIN app_dat_extraccion_productos ep ON o.id = ep.id_operacion
        INNER JOIN app_dat_inventario_productos i ON ep.id = i.id_extraccion
        INNER JOIN estados_actuales ea ON o.id = ea.id_operacion
        WHERE o.id_tienda = p_id_tienda
          AND ea.estado = 2 -- Solo si su estado ACTUAL es COMPLETADA
          AND (v_fecha_hasta_ts IS NULL OR i.created_at <= v_fecha_hasta_ts)
          AND (v_fecha_desde_ts IS NULL OR i.created_at >= v_fecha_desde_ts)
        GROUP BY ep.id_producto, COALESCE(ep.id_presentacion, 0), ep.id_ubicacion
    ),
    -- Ajustes e inventario (origen_cambio=3): positivos son entradas, negativos son salidas
    ajustes_entrada_periodo AS (
        SELECT i.id_producto, COALESCE(i.id_presentacion, 0) as id_presentacion,
            i.id_ubicacion, SUM(i.cantidad_final - i.cantidad_inicial) as cantidad_ajuste_entrada
        FROM app_dat_inventario_productos i
        INNER JOIN ubicaciones_filtro uf ON i.id_ubicacion = uf.id_ubicacion
        WHERE i.id_recepcion IS NULL
          AND i.id_extraccion IS NULL
          AND i.id_control IS NULL
          AND (i.cantidad_final - i.cantidad_inicial) > 0  -- Solo ajustes que suman
          AND (v_fecha_hasta_ts IS NULL OR i.created_at <= v_fecha_hasta_ts)
          AND (v_fecha_desde_ts IS NULL OR i.created_at >= v_fecha_desde_ts)
        GROUP BY i.id_producto, COALESCE(i.id_presentacion, 0), i.id_ubicacion
    ),
    ajustes_salida_periodo AS (
        SELECT i.id_producto, COALESCE(i.id_presentacion, 0) as id_presentacion,
            i.id_ubicacion, SUM(ABS(i.cantidad_final - i.cantidad_inicial)) as cantidad_ajuste_salida
        FROM app_dat_inventario_productos i
        INNER JOIN ubicaciones_filtro uf ON i.id_ubicacion = uf.id_ubicacion
        WHERE i.id_recepcion IS NULL
          AND i.id_extraccion IS NULL
          AND i.id_control IS NULL
          AND (i.cantidad_final - i.cantidad_inicial) < 0  -- Solo ajustes que restan
          AND (v_fecha_hasta_ts IS NULL OR i.created_at <= v_fecha_hasta_ts)
          AND (v_fecha_desde_ts IS NULL OR i.created_at >= v_fecha_desde_ts)
        GROUP BY i.id_producto, COALESCE(i.id_presentacion, 0), i.id_ubicacion
    ),
    costo_promedio_productos AS (
        SELECT rp.id_producto, COALESCE(rp.id_presentacion, 0) as id_presentacion,
            CASE WHEN SUM(rp.cantidad) > 0 THEN
                SUM(CASE WHEN rp.costo_real IS NOT NULL AND rp.costo_real > 0 THEN rp.costo_real * rp.cantidad
                         WHEN rp.precio_unitario IS NOT NULL AND rp.precio_unitario > 0 THEN rp.precio_unitario * rp.cantidad
                         ELSE 0 END) / SUM(rp.cantidad)
                ELSE 0 END AS costo_promedio_usd,
            SUM(rp.cantidad) as cantidad_total_recibida
        FROM app_dat_recepcion_productos rp
        INNER JOIN app_dat_operaciones o ON rp.id_operacion = o.id
        INNER JOIN app_dat_operacion_recepcion orp ON o.id = orp.id_operacion
        WHERE ((rp.precio_unitario IS NOT NULL AND rp.precio_unitario > 0) OR
               (rp.costo_real IS NOT NULL AND rp.costo_real > 0))
          AND (v_fecha_hasta_ts IS NULL OR rp.created_at <= v_fecha_hasta_ts)
        GROUP BY rp.id_producto, COALESCE(rp.id_presentacion, 0)
    ),
    tasa_conversion AS (
        SELECT tasa, fecha_actualizacion FROM tasas_conversion 
        WHERE moneda_origen = 'USD' AND moneda_destino = 'CUP'
        ORDER BY fecha_actualizacion DESC LIMIT 1
    ),
    presentacion_info AS (
        SELECT pp.id, np.denominacion AS presentacion_nombre
        FROM app_dat_producto_presentacion pp
        LEFT JOIN app_nom_presentacion np ON pp.id_presentacion = np.id
    ),
    variante_info AS (
        SELECT v.id as id_variante, a.denominacion as nombre_atributo, ao.valor as valor_opcion
        FROM app_dat_variantes v
        LEFT JOIN app_dat_atributos a ON v.id_atributo = a.id
        LEFT JOIN app_dat_atributo_opcion ao ON v.id = ao.id_atributo
    ),
    combinaciones_con_actividad AS (
        -- Consolidar todas las combinaciones reales que tienen ALGO de actividad (ignorando variantes)
        SELECT ic_comb.id_producto, ic_comb.id_presentacion, ic_comb.id_ubicacion FROM inventario_completo ic_comb
        UNION
        SELECT ep_comb.id_producto, ep_comb.id_presentacion, ep_comb.id_ubicacion FROM entradas_periodo ep_comb
        UNION
        SELECT ex_comb.id_producto, ex_comb.id_presentacion, ex_comb.id_ubicacion FROM extracciones_periodo ex_comb
        UNION
        SELECT vp_comb.id_producto, vp_comb.id_presentacion, vp_comb.id_ubicacion FROM ventas_periodo vp_comb
        UNION
        SELECT ae_comb.id_producto, ae_comb.id_presentacion, ae_comb.id_ubicacion FROM ajustes_entrada_periodo ae_comb
        UNION
        SELECT as_comb.id_producto, as_comb.id_presentacion, as_comb.id_ubicacion FROM ajustes_salida_periodo as_comb
    ),
    productos_inventario_completo AS (
        SELECT 
            pb.*,
            uf.id_almacen, uf.almacen, uf.ubicacion,
            cca.id_ubicacion as actividad_id_ubicacion,
            COALESCE(cca.id_presentacion, 0) as inv_id_presentacion,
            COALESCE(ic.cantidad_inicial, 0) as cantidad_inicial,
            COALESCE(ic.cantidad_final, 0) as cantidad_final,
            CASE WHEN ic.id_producto IS NOT NULL THEN TRUE ELSE FALSE END as tiene_inventario
        FROM combinaciones_con_actividad cca
        INNER JOIN productos_base pb ON cca.id_producto = pb.id
        INNER JOIN ubicaciones_filtro uf ON cca.id_ubicacion = uf.id_ubicacion
        LEFT JOIN inventario_completo ic ON (
            cca.id_producto = ic.id_producto 
            AND cca.id_ubicacion = ic.id_ubicacion
            AND COALESCE(cca.id_presentacion, 0) = COALESCE(ic.id_presentacion, 0)
        )
    )
    SELECT pic.id_almacen::BIGINT, pic.almacen::TEXT, pic.actividad_id_ubicacion::BIGINT, pic.ubicacion::TEXT, pic.id::BIGINT as id_producto,
        CASE WHEN pic.inv_id_presentacion IS NOT NULL AND pres.presentacion_nombre IS NOT NULL
            THEN CONCAT(pic.nombre_producto_base, ' (', pres.presentacion_nombre, ')')
            ELSE pic.nombre_producto_base END::TEXT AS nombre_producto,
        pic.codigo::TEXT, pic.categoria::TEXT,
        GREATEST(COALESCE(pic.cantidad_final, 0) - COALESCE(sr.reservado, 0), 0)::NUMERIC,
        COALESCE(sr.reservado, 0)::NUMERIC, COALESCE(pic.cantidad_inicial, 0)::NUMERIC,
        COALESCE(pic.cantidad_final, 0)::NUMERIC,
        -- Entradas: recepciones + ajustes/cancelaciones que suman inventario
        (COALESCE(ent.cantidad_entradas, 0) + COALESCE(ajent.cantidad_ajuste_entrada, 0))::NUMERIC,
        -- Extracciones: extracciones directas + ajustes/cancelaciones que restan inventario
        (COALESCE(ext.cantidad_extracciones, 0) + COALESCE(ajsal.cantidad_ajuste_salida, 0))::NUMERIC,
        COALESCE(vent.cantidad_ventas, 0)::NUMERIC,
        -- D9/D13: ventas cobradas. Porción de lista a importe real; el resto,
        -- como antes (cantidad × precio general).
        vv.valor_total_ventas::NUMERIC,
        pic.precio_venta::NUMERIC, COALESCE(cp.costo_promedio_usd, 0)::NUMERIC,
        ROUND(COALESCE(cp.costo_promedio_usd, 0) * COALESCE(tc.tasa, 1), 2)::NUMERIC,
        ROUND(GREATEST(COALESCE(pic.cantidad_final, 0) - COALESCE(sr.reservado, 0), 0) * COALESCE(cp.costo_promedio_usd, 0), 2)::NUMERIC,
        ROUND(GREATEST(COALESCE(pic.cantidad_final, 0) - COALESCE(sr.reservado, 0), 0) * ROUND(COALESCE(cp.costo_promedio_usd, 0) * COALESCE(tc.tasa, 1), 2), 2)::NUMERIC,
        -- El valor del inventario a precio de venta SIGUE con el precio general.
        ROUND(GREATEST(COALESCE(pic.cantidad_final, 0) - COALESCE(sr.reservado, 0), 0) * pic.precio_venta, 2)::NUMERIC,
        CASE WHEN COALESCE(vent.cantidad_ventas, 0) > 0 AND GREATEST(COALESCE(pic.cantidad_final, 0) - COALESCE(sr.reservado, 0), 0) > 0 
            THEN ROUND((GREATEST(COALESCE(pic.cantidad_final, 0) - COALESCE(sr.reservado, 0), 0) / COALESCE(vent.cantidad_ventas, 0)) * 30, 1) ELSE NULL END::NUMERIC,
        CASE WHEN COALESCE(vent.cantidad_ventas, 0) > 0 AND GREATEST(COALESCE(pic.cantidad_final, 0) - COALESCE(sr.reservado, 0), 0) > 0 
            THEN ROUND((COALESCE(vent.cantidad_ventas, 0) / GREATEST(COALESCE(pic.cantidad_final, 0) - COALESCE(sr.reservado, 0), 0)) * 12, 2) ELSE 0 END::NUMERIC,
        -- Margen sobre lo cobrado cuando hay ventas de lista; si no, igual que antes.
        CASE WHEN ROUND(COALESCE(cp.costo_promedio_usd, 0) * COALESCE(tc.tasa, 1), 2) > 0 AND vv.precio_efectivo > 0 
            THEN ROUND(((vv.precio_efectivo / ROUND(COALESCE(cp.costo_promedio_usd, 0) * COALESCE(tc.tasa, 1), 2)) - 1) * 100, 2) ELSE 0 END::NUMERIC,
        COALESCE(tc.tasa, 1)::NUMERIC, NOW()::TIMESTAMP, pic.tiene_inventario::BOOLEAN,
        COALESCE(pic.sku, '')::TEXT, pic.id_categoria::BIGINT, COALESCE(pic.nombre_comercial, '')::TEXT,
        COALESCE(pic.denominacion_corta, '')::TEXT, COALESCE(pic.descripcion, '')::TEXT,
        COALESCE(pic.descripcion_corta, '')::TEXT, COALESCE(pic.um, '')::TEXT,
        COALESCE(pic.es_refrigerado, false)::BOOLEAN, COALESCE(pic.es_fragil, false)::BOOLEAN,
        COALESCE(pic.es_peligroso, false)::BOOLEAN, COALESCE(pic.es_vendible, true)::BOOLEAN,
        COALESCE(pic.es_comprable, true)::BOOLEAN, COALESCE(pic.es_inventariable, true)::BOOLEAN,
        COALESCE(pic.es_por_lotes, false)::BOOLEAN, pic.dias_alert_caducidad::NUMERIC,
        pic.producto_created_at::TIMESTAMP, COALESCE(pic.imagen, '')::TEXT,
        COALESCE(pic.es_elaborado, false)::BOOLEAN, COALESCE(pic.es_servicio, false)::BOOLEAN, pic.deleted_at::TIMESTAMP
    FROM productos_inventario_completo pic
    LEFT JOIN stock_reservado sr ON (pic.id = sr.id_producto 
        AND pic.inv_id_presentacion = sr.id_presentacion
        AND pic.actividad_id_ubicacion = sr.id_ubicacion)
    LEFT JOIN entradas_periodo ent ON (pic.id = ent.id_producto 
        AND pic.inv_id_presentacion = ent.id_presentacion
        AND pic.actividad_id_ubicacion = ent.id_ubicacion)
    LEFT JOIN extracciones_periodo ext ON (pic.id = ext.id_producto 
        AND pic.inv_id_presentacion = ext.id_presentacion
        AND pic.actividad_id_ubicacion = ext.id_ubicacion)
    LEFT JOIN ventas_periodo vent ON (pic.id = vent.id_producto 
        AND pic.inv_id_presentacion = vent.id_presentacion
        AND pic.actividad_id_ubicacion = vent.id_ubicacion)
    LEFT JOIN ajustes_entrada_periodo ajent ON (pic.id = ajent.id_producto
        AND pic.inv_id_presentacion = ajent.id_presentacion
        AND pic.actividad_id_ubicacion = ajent.id_ubicacion)
    LEFT JOIN ajustes_salida_periodo ajsal ON (pic.id = ajsal.id_producto
        AND pic.inv_id_presentacion = ajsal.id_presentacion
        AND pic.actividad_id_ubicacion = ajsal.id_ubicacion)
    LEFT JOIN costo_promedio_productos cp ON (pic.id = cp.id_producto 
        AND pic.inv_id_presentacion = cp.id_presentacion)
    LEFT JOIN presentacion_info pres ON pic.inv_id_presentacion = pres.id
    CROSS JOIN tasa_conversion tc
    -- D9/D13: valor de las ventas del período. Base histórica (cantidad × precio
    -- general) y, para la porción de lista, se sustituye por el importe cobrado.
    LEFT JOIN LATERAL (
        SELECT
            ROUND(COALESCE(vent.cantidad_ventas, 0) * pic.precio_venta
                  - COALESCE(vent.cantidad_ventas_lista, 0) * pic.precio_venta
                  + COALESCE(vent.importe_ventas_lista, 0), 2) AS valor_total_ventas,
            CASE
                WHEN COALESCE(vent.cantidad_ventas, 0) > 0
                    THEN (COALESCE(vent.cantidad_ventas, 0) * pic.precio_venta
                          - COALESCE(vent.cantidad_ventas_lista, 0) * pic.precio_venta
                          + COALESCE(vent.importe_ventas_lista, 0)) / COALESCE(vent.cantidad_ventas, 0)
                ELSE pic.precio_venta
            END AS precio_efectivo
    ) vv ON TRUE
    WHERE (CASE WHEN p_include_zero = TRUE THEN pic.tiene_inventario = TRUE
        ELSE (GREATEST(COALESCE(pic.cantidad_final, 0) - COALESCE(sr.reservado, 0), 0) > 0
            OR COALESCE(pic.cantidad_inicial, 0) > 0 OR COALESCE(pic.cantidad_final, 0) > 0
            OR COALESCE(ent.cantidad_entradas, 0) > 0 OR COALESCE(ext.cantidad_extracciones, 0) > 0
            OR COALESCE(vent.cantidad_ventas, 0) > 0) END)
    ORDER BY pic.tiene_inventario DESC, pic.almacen, pic.ubicacion, pic.nombre_producto_base;
END;
$function$;


-- ============================================================================
-- 11.2 fn_reporte_ventas_ganancias  (SalesService — reporte de ganancias)
-- ============================================================================
-- CAMBIO
--   · `precio_venta_cup` y `ganancia_unitaria`: para las líneas cobradas con
--     lista, precio unitario cobrado = Σ importe de lista ÷ Σ cantidad de lista.
--     El resto sigue con COALESCE(precio general vigente, promedio vendido, 0).
--   · `ingresos_totales` ya era SUM(ep.importe) (lo cobrado) y no cambia.
--   · `ganancia_total` = ingresos_totales − costo_total_vendido (ya correcto).
-- ============================================================================
create or replace function public.fn_reporte_ventas_ganancias(
    p_id_tienda integer,
    p_fecha_desde date default null::date,
    p_fecha_hasta date default null::date
)
returns table(
    id_tienda bigint, id_producto bigint, nombre_producto character varying,
    precio_venta_cup numeric, precio_costo numeric, valor_usd numeric,
    precio_costo_cup numeric, total_vendido numeric, ingresos_totales numeric,
    costo_total_vendido numeric, ganancia_unitaria numeric, ganancia_total numeric
)
language plpgsql
as $function$
BEGIN
    -- Establecer contexto
    SET search_path = public;

    -- Verificar permisos
    PERFORM check_user_has_access_to_tienda(p_id_tienda);

    RETURN QUERY
    WITH ventas AS (
        -- USAR LA MISMA LÓGICA EXITOSA: Obtener ventas por producto
        SELECT 
            ep.id_producto,
            ep.id_variante,
            SUM(ep.cantidad) AS total_vendido,
            SUM(ep.importe) AS ingresos_totales,
            AVG(ep.precio_unitario) AS precio_promedio,
            -- D9/D13: porción cobrada con precio de lista (snapshot de la línea)
            SUM(CASE WHEN public.fn_lista_precio_linea_es_lista(ep.snapshot_precio)
                     THEN ep.cantidad ELSE 0 END) AS cantidad_lista,
            SUM(CASE WHEN public.fn_lista_precio_linea_es_lista(ep.snapshot_precio)
                     THEN COALESCE(ep.importe_neto_cup_equivalente, ep.importe,
                                   ep.cantidad * ep.precio_unitario) ELSE 0 END) AS importe_lista
        FROM app_dat_operaciones o
        JOIN app_dat_operacion_venta ov ON o.id = ov.id_operacion
        JOIN app_dat_extraccion_productos ep ON o.id = ep.id_operacion
        JOIN app_dat_estado_operacion eo ON o.id = eo.id_operacion
        WHERE o.id_tienda = p_id_tienda
          AND eo.estado = 2 -- Solo operaciones completadas
          AND eo.id = (SELECT MAX(id) FROM app_dat_estado_operacion WHERE id_operacion = o.id)
          AND ov.es_pagada = true -- Solo ventas pagadas
          AND o.id_tipo_operacion = (SELECT id FROM app_nom_tipo_operacion WHERE LOWER(denominacion) = 'venta')
          AND (p_fecha_desde IS NULL OR o.created_at::DATE >= p_fecha_desde)
          AND (p_fecha_hasta IS NULL OR o.created_at::DATE <= p_fecha_hasta)
        GROUP BY ep.id_producto, ep.id_variante
        HAVING SUM(ep.cantidad) > 0
    ),
    ep_avg AS (
        -- Precio promedio de ventas como respaldo
        SELECT 
            ep.id_producto,
            ep.id_variante,
            AVG(ep.precio_unitario) AS precio_promedio
        FROM app_dat_operaciones o
        JOIN app_dat_operacion_venta ov ON o.id = ov.id_operacion
        JOIN app_dat_extraccion_productos ep ON o.id = ep.id_operacion
        JOIN app_dat_estado_operacion eo ON o.id = eo.id_operacion
        WHERE o.id_tienda = p_id_tienda
          AND eo.estado = 2
          AND eo.id = (SELECT MAX(id) FROM app_dat_estado_operacion WHERE id_operacion = o.id)
        GROUP BY ep.id_producto, ep.id_variante
    ),
    pv AS (
        -- Obtener el precio de venta más reciente para cada producto
        SELECT DISTINCT ON (ven.id_producto, COALESCE(ven.id_variante, 0)) 
            ven.id_producto,
            ven.id_variante,
            ven.precio_venta_cup
        FROM app_dat_precio_venta ven
        WHERE (fecha_hasta IS NULL OR fecha_hasta >= CURRENT_DATE)
            AND fecha_desde <= CURRENT_DATE
        ORDER BY ven.id_producto, COALESCE(ven.id_variante, 0), created_at DESC
    ),
    rp AS (
        -- Obtener el costo más reciente de recepción para cada producto
        SELECT DISTINCT ON (rp.id_producto, COALESCE(rp.id_variante, 0))
            rp.id_producto,
            rp.id_variante,
            COALESCE(rp.costo_real, rp.precio_unitario, 0) AS precio_costo
        FROM app_dat_recepcion_productos rp
        INNER JOIN app_dat_operaciones o ON rp.id_operacion = o.id
        WHERE o.id_tienda = p_id_tienda
        ORDER BY rp.id_producto, COALESCE(rp.id_variante, 0), o.created_at DESC
    ),
    tc AS (
        -- Obtener la tasa de cambio USD más reciente
        SELECT 
            tasa
        FROM tasas_conversion 
        WHERE moneda_origen = 'USD' AND moneda_destino = 'CUP'
        ORDER BY fecha_actualizacion DESC
        LIMIT 1
    ),
    precios AS (
        SELECT 
            p.id_tienda,
            p.id AS id_producto,
            p.denominacion AS nombre_producto,
            -- D9/D13: precio unitario cobrado cuando la línea trae lista;
            -- si no, exactamente el COALESCE de siempre.
            CASE
                WHEN COALESCE(ventas.cantidad_lista, 0) > 0
                    THEN ROUND(ventas.importe_lista / ventas.cantidad_lista, 2)
                ELSE COALESCE(pv.precio_venta_cup, ep_avg.precio_promedio, 0)
            END AS precio_venta_cup,
            COALESCE(rp.precio_costo, 0) AS precio_costo,
            COALESCE(tc.tasa, 1) AS valor_usd,
            COALESCE(rp.precio_costo, 0) * COALESCE(tc.tasa, 1) AS precio_costo_cup,
            COALESCE(ventas.total_vendido, 0) AS total_vendido,
            COALESCE(ventas.ingresos_totales, 0) AS ingresos_totales,
            COALESCE(ventas.total_vendido, 0) * (COALESCE(rp.precio_costo, 0) * COALESCE(tc.tasa, 1)) AS costo_total_vendido
        FROM ventas
        JOIN app_dat_producto p ON ventas.id_producto = p.id
        LEFT JOIN ep_avg ON p.id = ep_avg.id_producto AND COALESCE(ventas.id_variante, 0) = COALESCE(ep_avg.id_variante, 0)
        LEFT JOIN pv ON p.id = pv.id_producto AND COALESCE(ventas.id_variante, 0) = COALESCE(pv.id_variante, 0)
        LEFT JOIN rp ON p.id = rp.id_producto AND COALESCE(ventas.id_variante, 0) = COALESCE(rp.id_variante, 0)
        LEFT JOIN tc ON true
        WHERE p.id_tienda = p_id_tienda
    )
    SELECT 
        pr.id_tienda,
        pr.id_producto,
        pr.nombre_producto::VARCHAR,
        COALESCE(pr.precio_venta_cup, 0) AS precio_venta_cup,
        COALESCE(pr.precio_costo, 0) AS precio_costo,
        COALESCE(pr.valor_usd, 1) AS valor_usd,
        COALESCE(pr.precio_costo_cup, 0) AS precio_costo_cup,
        pr.total_vendido,
        pr.ingresos_totales,
        pr.costo_total_vendido,
        COALESCE(pr.precio_venta_cup, 0) - COALESCE(pr.precio_costo_cup, 0) AS ganancia_unitaria,
        pr.ingresos_totales - pr.costo_total_vendido AS ganancia_total
    FROM precios pr
    ORDER BY pr.ingresos_totales DESC, pr.nombre_producto;
END;
$function$;


-- ============================================================================
-- 11.3 Funciones auditadas SIN CAMBIO (con la evidencia)
-- ============================================================================
-- `fn_reporte_ventas_con_proveedor5` (y su base `_v4`) — YA cobra bien:
--     precio_venta_cup_op = COALESCE(NULLIF(precio_unitario,0),
--                                   importe / cantidad,
--                                   <precio general histórico>)   -- solo último recurso
--     ingresos_totales    = SUM(COALESCE(importe, cantidad * precio_unitario))
--     ganancia_total      = ingresos_totales - costo_total_vendido
--   El precio general aparece únicamente cuando la línea no trae ni
--   `precio_unitario` ni `importe` (ventas sin precio registrado). No se toca:
--   cambiarlo alteraría el histórico.
--
-- `fn_reporte_ventas_con_proveedor_por_turno_v2` — YA cobra bien: mismo
--   `importe_op` y mismo `precio_venta_cup_op` que la v4. No se toca.
--
-- `fn_reporte_cronologico_producto` — YA cobra bien: `precio_venta = importe /
--   cantidad`; `ingreso_total = precio_venta * cantidad`. El CTE `precios_venta`
--   solo alimenta los eventos `cambio_precio_venta` (catálogo), no el ingreso.
--   No se toca.
--
-- `fn_reporte_ventas_producto_por_moneda` — YA cobra bien:
--   `ingresos_linea` = importe_neto_nativo (USD v1) | precio_unitario_neto_nativo *
--   cantidad | importe_neto_cup_equivalente (v1 CUP) | importe | cantidad *
--   precio_unitario; el precio general es el último recurso. `ganancia_nativa` =
--   ingresos − costo. No se toca.
--
-- `fn_reporte_ventas_con_proveedor_precios_actuales` — NO se toca (D17: precio
--   vigente × cantidad es su contrato propio).
-- `fn_vista_precios_productos3`, `get_margenes_comerciales_by_tienda` — NO se
--   tocan (catálogo a precio general por diseño).
--
-- Consulta con la que se comprobó (devuelve el cuerpo y deja ver el uso de
-- `importe` frente a `app_dat_precio_venta`):
--   select p.proname, pg_get_functiondef(p.oid)
--   from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--   where n.nspname = 'public'
--     and p.proname in ('fn_reporte_ventas_con_proveedor4',
--                       'fn_reporte_ventas_con_proveedor_por_turno_v2',
--                       'fn_reporte_cronologico_producto',
--                       'fn_reporte_ventas_producto_por_moneda');


-- ============================================================================
-- 11.4 VERIFICACIÓN (solo lectura) — ejecutar tras aplicar este archivo
-- ============================================================================
-- Convención: cada bloque devuelve una sola fila con `chequeo` y el resultado.
-- Los valores esperados van comentados encima de cada bloque.

-- V1. Los tres objetos existen con la firma, volatilidad y seguridad esperadas.
--     Esperado: helper `i` (immutable) e INVOKER; obtener_ipv `s` (stable) e
--     INVOKER; ganancias `v` (volatile) e INVOKER. proconfig = NULL en las tres.
select 'V1' as chequeo,
       p.proname,
       pg_get_function_arguments(p.oid) as argumentos,
       p.prosecdef as security_definer,
       p.provolatile as volatilidad,
       p.proconfig as search_path
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname in ('fn_lista_precio_linea_es_lista',
                    'obtener_ipv',
                    'fn_reporte_ventas_ganancias')
order by p.proname;

-- V2. Los DEFAULT siguen ahí (create or replace falla con 42P13 si desaparecen).
--     Esperados: obtener_ipv (NULL, NULL, NULL, false);
--     fn_reporte_ventas_ganancias (NULL, NULL).
select 'V2' as chequeo, p.proname, pg_get_function_arguments(p.oid) as argumentos_con_default
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname in ('obtener_ipv', 'fn_reporte_ventas_ganancias')
order by p.proname;

-- V3. El helper clasifica bien el snapshot.
--     Esperado: f, f, f, t, t, f.
select 'V3' as chequeo, v.snapshot,
       public.fn_lista_precio_linea_es_lista(v.snapshot) as es_precio_lista
from (values
        (null::jsonb),
        ('{"valor_publicado":"950.00"}'::jsonb),
        ('{"origen_precio":"general","id_lista":null}'::jsonb),
        ('{"origen_precio":"lista","id_lista":7,"tasa_lista":950}'::jsonb),
        ('{"origen":"LISTA"}'::jsonb),
        ('{"origenPrecio":"general"}'::jsonb)
     ) as v(snapshot);

-- V4. Los reportes ya leen el snapshot (no el precio general) para el ingreso.
--     Esperado: t y t.
select 'V4' as chequeo,
       position('cantidad_ventas_lista' in
                pg_get_functiondef('public.obtener_ipv(bigint,bigint,text,text,boolean)'::regprocedure)) > 0 as ipv_usa_snapshot,
       position('cantidad_lista' in
                pg_get_functiondef('public.fn_reporte_ventas_ganancias(integer,date,date)'::regprocedure)) > 0 as ganancias_usa_snapshot;

-- V5. El valor del inventario a precio de venta NO cambió: la columna
--     `valor_inventario_venta` sigue siendo stock × precio general.
--     Esperado: t (la expresión literal sigue presente en el cuerpo).
select 'V5' as chequeo,
       position('GREATEST(COALESCE(pic.cantidad_final, 0) - COALESCE(sr.reservado, 0), 0) * pic.precio_venta, 2)::NUMERIC' in
                pg_get_functiondef('public.obtener_ipv(bigint,bigint,text,text,boolean)'::regprocedure)) > 0 as inventario_a_precio_general,
       position('COALESCE(vent.cantidad_ventas_lista, 0) * pic.precio_venta' in
                pg_get_functiondef('public.obtener_ipv(bigint,bigint,text,text,boolean)'::regprocedure)) > 0 as ventas_ajustadas_por_lista;

-- V6. D25 — los productos que son SOLO ingredientes no aparecen en las ventas ni
--     en las ganancias. Comprobación estructural: el reporte de ganancias arma
--     sus filas únicamente desde líneas de venta y NO expande recetas (no toca
--     `app_dat_producto_ingredientes`), así que un ingrediente nunca vendido no
--     puede entrar. El IPV sí lista el stock del ingrediente, pero con
--     cantidad_ventas = 0.
--     Esperado: t, t y 0. (Si `tasas_conversion` está vacía —newa— el IPV
--     devuelve 0 filas y el tercer valor es 0 por vacío, no por datos.)
--     Cambia el `4::bigint` por la tienda a revisar.
select 'V6' as chequeo,
       position('app_dat_extraccion_productos' in
                pg_get_functiondef('public.fn_reporte_ventas_ganancias(integer,date,date)'::regprocedure)) > 0 as filas_desde_lineas_de_venta,
       position('app_dat_producto_ingredientes' in
                pg_get_functiondef('public.fn_reporte_ventas_ganancias(integer,date,date)'::regprocedure)) = 0 as no_expande_recetas,
       (select count(*)
          from public.obtener_ipv(4::bigint) r
         where exists (select 1 from app_dat_producto_ingredientes pi
                        where pi.id_ingrediente = r.id_producto)
           and coalesce(r.cantidad_ventas, 0) > 0) as ingredientes_con_ventas_en_ipv;

-- V7. Riesgo §8 / F7 — tiendas con al menos una lista ACTIVA asignada a un TPV
--     cuyas ventas NO llevan snapshot de lista. No es un fallo de estas
--     funciones: significa que el TPV que vendió no tenía la lista aplicada
--     (versión vieja, sin sync o vendió antes del piloto). `app_dat_operaciones`
--     no guarda el TPV, así que el alcance es la tienda, no el TPV.
--     Esperado al 2026-12-10 en newa: 0 filas (no hay listas creadas). Tras el
--     piloto en main solo deberían aparecer ventas anteriores a la asignación.
select 'V7' as chequeo,
       o.id_tienda,
       count(*) as lineas_venta,
       count(*) filter (where not public.fn_lista_precio_linea_es_lista(ep.snapshot_precio))
           as lineas_sin_snapshot_de_lista
from app_dat_extraccion_productos ep
join app_dat_operaciones o on o.id = ep.id_operacion
where o.id_tipo_operacion = 2
  and exists (
        select 1
        from app_dat_lista_precio_tpv lpt
        join app_dat_lista_precio lp on lp.id = lpt.id_lista
        join app_dat_tpv t on t.id = lpt.id_tpv
        where t.id_tienda = o.id_tienda
          and coalesce(lp.es_activa, false) = true
          and lp.deleted_at is null
     )
group by o.id_tienda
order by o.id_tienda;

-- V8. Líneas cobradas con lista: cuántas hay hoy y cuánto suman.
--     Esperado sin listas: 0 y 0.
select 'V8' as chequeo,
       count(*) as lineas_con_precio_lista,
       coalesce(sum(ep.importe), 0) as importe_cobrado_lista
from app_dat_extraccion_productos ep
where public.fn_lista_precio_linea_es_lista(ep.snapshot_precio);

-- V9. Paridad sin listas (reproducible en newa antes/después). Requiere haber
--     creado las sombras de la versión previa en la misma sesión:
--       do $$
--       declare d text;
--       begin
--         d := pg_get_functiondef('public.obtener_ipv(bigint,bigint,text,text,boolean)'::regprocedure);
--         d := replace(d, 'FUNCTION public.obtener_ipv(', 'FUNCTION public._old_obtener_ipv(');
--         execute d;
--         d := pg_get_functiondef('public.fn_reporte_ventas_ganancias(integer,date,date)'::regprocedure);
--         d := replace(d, 'FUNCTION public.fn_reporte_ventas_ganancias(', 'FUNCTION public._old_fn_reporte_ventas_ganancias(');
--         execute d;
--       end $$;
--     y luego, con permisos de una tienda con ventas (auth.uid() de un dueño):
--       select count(*) as filas_distintas from (
--         (select * from public._old_fn_reporte_ventas_ganancias(4) except
--          select * from public.fn_reporte_ventas_ganancias(4))
--         union all
--         (select * from public.fn_reporte_ventas_ganancias(4) except
--          select * from public._old_fn_reporte_ventas_ganancias(4))
--       ) x;
--     Esperado: 0. Borrar después las sombras con:
--       drop function if exists public._old_obtener_ipv(bigint,bigint,text,text,boolean);
--       drop function if exists public._old_fn_reporte_ventas_ganancias(integer,date,date);
