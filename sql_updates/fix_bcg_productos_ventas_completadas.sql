-- ============================================================================
-- get_bcg_productos_sin_log: la matriz BCG solo cuenta ventas completadas.
--
-- Antes sumaba toda extracción de una operación de tipo "venta" de los
-- últimos 60 días, sin mirar el estado: pendientes y canceladas inflaban la
-- cuota y el crecimiento. Ahora una venta cuenta si su ÚLTIMO estado
-- (app_dat_estado_operacion, id mayor) es 2 = completada y está pagada,
-- igual que fn_reporte_ventas_con_proveedor4.
--
-- Costo en USD: si la recepción no trae tasa o trae 1 (no es una tasa a CUP),
-- se usa la tasa USD→CUP activa de la tienda (tasa_cambio_extraoficial 2→1);
-- la global de tasas_conversion queda como último respaldo. Decidido por el
-- dueño el 2026-12-25 (tienda 44: costo 1.91 USD leído como 1.91 CUP).
--
-- También limpia dos literales que tenían un salto de línea y espacios dentro
-- ('Interrogante con alto potencial', 'Construir selectivamente'). Ningún
-- cliente los lee hoy.
--
-- Parte del cuerpo de newa del 2026-12-25. Versiona por primera vez la
-- función (antes era deuda en docs/planes/vistas-mock/INVENTARIO.md §6.2).
-- El mínimo de productos para clasificar se aplica en el cliente
-- (ProductsDashboardScreen), no aquí.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.get_bcg_productos_sin_log(p_id_tienda bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
    resultado_json JSONB;
    usuario_id uuid;
    v_tasa_usd_cup numeric;
    v_tasa_tienda numeric;
BEGIN
    usuario_id := auth.uid();

    PERFORM check_user_has_access_to_tienda(p_id_tienda);

    -- Tasa USD->CUP global (más reciente): último respaldo.
    SELECT tasa
      INTO v_tasa_usd_cup
      FROM tasas_conversion
     WHERE moneda_origen = 'USD' AND moneda_destino = 'CUP'
     ORDER BY fecha_actualizacion DESC
     LIMIT 1;

    -- Tasa USD(2)->CUP(1) activa de la tienda.
    SELECT valor_cambio
      INTO v_tasa_tienda
      FROM tasa_cambio_extraoficial
     WHERE id_tienda = p_id_tienda
       AND id_moneda_origen = 2
       AND id_moneda_destino = 1
       AND activo
     ORDER BY updated_at DESC NULLS LAST, id DESC
     LIMIT 1;

    WITH
    -- IDs de tipo de operación 'venta' (denominación contiene "venta")
    tipos_venta AS (
        SELECT id FROM app_nom_tipo_operacion WHERE denominacion ILIKE '%venta%'
    ),
    -- Ventas de los últimos 60 días cuyo último estado es 2 (completada) y
    -- están pagadas. Pendientes y canceladas no cuentan.
    ops_venta AS MATERIALIZED (
        SELECT o.id, o.created_at
          FROM app_dat_operaciones o
          JOIN app_dat_operacion_venta ov
            ON ov.id_operacion = o.id
           AND ov.es_pagada = true
          CROSS JOIN LATERAL (
              SELECT eo.estado
                FROM app_dat_estado_operacion eo
               WHERE eo.id_operacion = o.id
               ORDER BY eo.id DESC
               LIMIT 1
          ) e
         WHERE o.id_tienda = p_id_tienda
           AND o.id_tipo_operacion IN (SELECT id FROM tipos_venta)
           AND o.created_at >= CURRENT_DATE - INTERVAL '60 days'
           AND e.estado = 2
    ),
    -- Ventas (extracciones) del último mes para la tienda
    ventas_actual AS (
        SELECT
            ep.id_producto,
            ep.importe,
            ep.cantidad
        FROM app_dat_extraccion_productos ep
        JOIN ops_venta o ON o.id = ep.id_operacion
        WHERE o.created_at >= CURRENT_DATE - INTERVAL '30 days'
    ),
    -- Ventas del mes anterior (60–30 días)
    ventas_anterior AS (
        SELECT
            ep.id_producto,
            SUM(ep.importe) AS valor_ventas_cup
        FROM app_dat_extraccion_productos ep
        JOIN ops_venta o ON o.id = ep.id_operacion
        WHERE o.created_at <  CURRENT_DATE - INTERVAL '30 days'
        GROUP BY ep.id_producto
    ),
    ventas_tienda_actual AS (
        SELECT COALESCE(SUM(importe), 0) AS total_ventas_cup
        FROM ventas_actual
    ),
    ventas_producto_actual AS (
        SELECT
            p.id            AS id_producto,
            p.denominacion,
            p.sku,
            p.es_elaborado,
            SUM(va.importe)  AS valor_ventas_cup,
            SUM(va.cantidad) AS cantidad_vendida
        FROM ventas_actual va
        JOIN app_dat_producto p ON p.id = va.id_producto AND p.deleted_at IS NULL
        GROUP BY p.id, p.denominacion, p.sku, p.es_elaborado
    ),
    -- Último costo conocido por producto (en CUP), tomando la recepción de
    -- compra (motivo = 1) más reciente. Si la factura es USD se convierte con
    -- la tasa de la operación cuando es una tasa real (> 1); si no, con la de
    -- la tienda y, como último respaldo, la global.
    ultimo_costo AS (
        SELECT DISTINCT ON (rp.id_producto)
            rp.id_producto,
            CASE
                WHEN orp.moneda_factura = 'USD'
                    THEN COALESCE(rp.costo_real, rp.precio_unitario)
                         * COALESCE(
                               CASE WHEN orp.tasa_cambio_aplicada > 1
                                    THEN orp.tasa_cambio_aplicada END,
                               v_tasa_tienda, v_tasa_usd_cup, 1)
                ELSE COALESCE(rp.costo_real, rp.precio_unitario)
            END AS costo_unitario_cup,
            orp.moneda_factura,
            COALESCE(
                CASE WHEN orp.tasa_cambio_aplicada > 1
                     THEN orp.tasa_cambio_aplicada END,
                v_tasa_tienda, v_tasa_usd_cup) AS tasa_cambio
        FROM app_dat_recepcion_productos rp
        JOIN app_dat_operacion_recepcion orp ON orp.id_operacion = rp.id_operacion
        JOIN app_dat_operaciones o ON o.id = rp.id_operacion
        WHERE o.id_tienda = p_id_tienda
          AND orp.motivo = 1
        ORDER BY rp.id_producto, rp.created_at DESC
    ),
    metricas_producto AS (
        SELECT
            vp.id_producto,
            vp.denominacion,
            vp.sku,
            vp.es_elaborado,
            vp.valor_ventas_cup,
            vp.cantidad_vendida,
            (vp.valor_ventas_cup / NULLIF(vt.total_ventas_cup, 0)) * 100
                AS cuota_mercado,
            CASE
                WHEN va.valor_ventas_cup IS NULL OR va.valor_ventas_cup = 0 THEN
                    CASE WHEN vp.valor_ventas_cup > 0 THEN 100 ELSE 0 END
                ELSE ((vp.valor_ventas_cup - va.valor_ventas_cup)
                       / NULLIF(va.valor_ventas_cup, 0)) * 100
            END AS tasa_crecimiento,
            COALESCE(uc.costo_unitario_cup, 0) * vp.cantidad_vendida
                AS costo_total_cup,
            CASE
                WHEN vp.valor_ventas_cup > 0 THEN
                    ((vp.valor_ventas_cup
                      - COALESCE(uc.costo_unitario_cup, 0) * vp.cantidad_vendida)
                     / vp.valor_ventas_cup) * 100
                ELSE 0
            END AS margen_rentabilidad
        FROM ventas_producto_actual vp
        CROSS JOIN ventas_tienda_actual vt
        LEFT JOIN ventas_anterior va ON va.id_producto = vp.id_producto
        LEFT JOIN ultimo_costo  uc ON uc.id_producto = vp.id_producto
        WHERE vt.total_ventas_cup > 0
    ),
    total_ventas_general AS (
        SELECT COALESCE(SUM(valor_ventas_cup), 0) AS total_ventas_cup
        FROM metricas_producto
    ),
    promedios_basicos AS (
        SELECT
            COALESCE(AVG(cuota_mercado), 0)        AS promedio_cuota,
            COALESCE(AVG(tasa_crecimiento), 0)     AS promedio_crecimiento,
            COALESCE(AVG(margen_rentabilidad), 0)  AS promedio_rentabilidad
        FROM metricas_producto
        WHERE cuota_mercado IS NOT NULL
          AND tasa_crecimiento IS NOT NULL
    ),
    umbrales AS (
        SELECT
            promedio_cuota                       AS umbral_cuota,
            promedio_crecimiento                 AS umbral_crecimiento,
            promedio_cuota * 0.8                 AS umbral_cuota_baja,
            promedio_crecimiento * 1.2           AS umbral_crecimiento_alto,
            promedio_cuota * 0.6                 AS umbral_cuota_estrategia,
            promedio_crecimiento * 0.8           AS umbral_crecimiento_estrategia,
            promedio_rentabilidad                AS umbral_rentabilidad
        FROM promedios_basicos
    ),
    clasificacion_bcg AS (
        SELECT
            mp.id_producto,
            mp.denominacion,
            mp.sku,
            mp.es_elaborado,
            mp.cuota_mercado,
            mp.tasa_crecimiento,
            mp.margen_rentabilidad           AS rentabilidad,
            mp.valor_ventas_cup              AS valor_ventas,
            CASE
                WHEN mp.cuota_mercado >  u.umbral_cuota AND mp.tasa_crecimiento >  u.umbral_crecimiento THEN 'Estrella'
                WHEN mp.cuota_mercado >  u.umbral_cuota AND mp.tasa_crecimiento <= u.umbral_crecimiento THEN 'Vaca lechera'
                WHEN mp.cuota_mercado <= u.umbral_cuota AND mp.tasa_crecimiento >  u.umbral_crecimiento THEN 'Interrogante'
                ELSE 'Perro'
            END AS clasificacion_tradicional,
            CASE
                WHEN mp.cuota_mercado >  u.umbral_cuota AND mp.tasa_crecimiento >  u.umbral_crecimiento THEN 'Estrella'
                WHEN mp.cuota_mercado >  u.umbral_cuota AND mp.tasa_crecimiento <= u.umbral_crecimiento THEN 'Vaca lechera'
                WHEN mp.cuota_mercado >  u.umbral_cuota_baja AND mp.tasa_crecimiento >  u.umbral_crecimiento_alto THEN 'Interrogante con alto potencial'
                WHEN mp.cuota_mercado <= u.umbral_cuota AND mp.tasa_crecimiento >  u.umbral_crecimiento THEN 'Interrogante'
                ELSE 'Perro'
            END AS clasificacion_extendida,
            CASE
                WHEN mp.cuota_mercado >  u.umbral_cuota_estrategia AND mp.tasa_crecimiento >  u.umbral_crecimiento_estrategia THEN 'Construir'
                WHEN mp.cuota_mercado >  u.umbral_cuota_estrategia AND mp.tasa_crecimiento <= u.umbral_crecimiento_estrategia THEN 'Mantener'
                WHEN mp.cuota_mercado <= u.umbral_cuota_estrategia AND mp.tasa_crecimiento >  u.umbral_crecimiento_estrategia THEN 'Construir selectivamente'
                ELSE 'Desinvertir'
            END AS estrategia_recomendada,
            CASE
                WHEN mp.cuota_mercado >  u.umbral_cuota AND mp.tasa_crecimiento >  u.umbral_crecimiento AND mp.margen_rentabilidad > u.umbral_rentabilidad THEN 'Alto valor estratégico'
                WHEN mp.cuota_mercado >  u.umbral_cuota AND mp.tasa_crecimiento <= u.umbral_crecimiento THEN 'Valor estable'
                WHEN mp.cuota_mercado <= u.umbral_cuota AND mp.tasa_crecimiento >  u.umbral_crecimiento THEN 'Alto potencial'
                ELSE 'Bajo valor'
            END AS valor_clasificacion,
            CASE
                WHEN mp.cuota_mercado >  u.umbral_cuota * 1.2 AND mp.tasa_crecimiento >  u.umbral_crecimiento * 1.2 THEN 'Estrella líder'
                WHEN mp.cuota_mercado >  u.umbral_cuota * 1.2 AND mp.tasa_crecimiento >  u.umbral_crecimiento       THEN 'Estrella fuerte'
                WHEN mp.cuota_mercado >  u.umbral_cuota       AND mp.tasa_crecimiento >  u.umbral_crecimiento       THEN 'Estrella'
                WHEN mp.cuota_mercado >  u.umbral_cuota * 1.2 AND mp.tasa_crecimiento <= u.umbral_crecimiento * 0.8 THEN 'Vaca lechera premium'
                WHEN mp.cuota_mercado >  u.umbral_cuota       AND mp.tasa_crecimiento <= u.umbral_crecimiento       THEN 'Vaca lechera'
                WHEN mp.cuota_mercado >  u.umbral_cuota * 0.8 AND mp.tasa_crecimiento <= u.umbral_crecimiento * 0.8 THEN 'Vaca lechera básica'
                WHEN mp.cuota_mercado >  u.umbral_cuota * 0.8 AND mp.tasa_crecimiento >  u.umbral_crecimiento * 1.2 THEN 'Interrogante con alto potencial'
                WHEN mp.cuota_mercado >  u.umbral_cuota * 0.8 AND mp.tasa_crecimiento >  u.umbral_crecimiento       THEN 'Interrogante'
                ELSE 'Perro'
            END AS clasificacion_detallada
        FROM metricas_producto mp
        CROSS JOIN umbrales u
    )
    SELECT jsonb_build_object(
        'metadata', jsonb_build_object(
            'fecha_generacion', now(),
            'id_tienda', p_id_tienda,
            'usuario_solicitante', usuario_id,
            'sistema_moneda', 'USD/CUP',
            'tasa_usd_cup_respaldo', v_tasa_usd_cup,
            'tasa_usd_cup_tienda', v_tasa_tienda,
            'periodo_actual_dias', 30,
            'periodo_comparacion_dias', 30,
            'solo_ventas_completadas', true
        ),
        'umbrales', jsonb_build_object(
            'umbral_cuota',                  COALESCE((SELECT umbral_cuota                  FROM umbrales), 0),
            'umbral_crecimiento',            COALESCE((SELECT umbral_crecimiento            FROM umbrales), 0),
            'umbral_cuota_baja',             COALESCE((SELECT umbral_cuota_baja             FROM umbrales), 0),
            'umbral_crecimiento_alto',       COALESCE((SELECT umbral_crecimiento_alto       FROM umbrales), 0),
            'umbral_cuota_estrategia',       COALESCE((SELECT umbral_cuota_estrategia       FROM umbrales), 0),
            'umbral_crecimiento_estrategia', COALESCE((SELECT umbral_crecimiento_estrategia FROM umbrales), 0),
            'umbral_rentabilidad',           COALESCE((SELECT umbral_rentabilidad           FROM umbrales), 0)
        ),
        'productos', (
            SELECT COALESCE(jsonb_agg(jsonb_build_object(
                'id_producto',              cb.id_producto,
                'denominacion',             cb.denominacion,
                'sku',                      cb.sku,
                'es_elaborado',             cb.es_elaborado,
                'cuota_mercado',            ROUND(cb.cuota_mercado::numeric, 2),
                'tasa_crecimiento',         ROUND(cb.tasa_crecimiento::numeric, 2),
                'rentabilidad',             ROUND(cb.rentabilidad::numeric, 2),
                'valor_ventas',             cb.valor_ventas,
                'tamanio_relativo',         ROUND((cb.valor_ventas / NULLIF(tvg.total_ventas_cup, 0) * 100)::numeric, 2),
                'clasificacion_tradicional',cb.clasificacion_tradicional,
                'clasificacion_extendida',  cb.clasificacion_extendida,
                'estrategia_recomendada',   cb.estrategia_recomendada,
                'valor_clasificacion',      cb.valor_clasificacion,
                'clasificacion_detallada',  cb.clasificacion_detallada
            )), '[]'::jsonb)
            FROM clasificacion_bcg cb
            CROSS JOIN total_ventas_general tvg
        ),
        'resumen', jsonb_build_object(
            'total_productos',     (SELECT COUNT(*) FROM metricas_producto),
            'estrellas',           (SELECT COUNT(*) FROM clasificacion_bcg WHERE clasificacion_tradicional = 'Estrella'),
            'vacas_lecheras',      (SELECT COUNT(*) FROM clasificacion_bcg WHERE clasificacion_tradicional = 'Vaca lechera'),
            'interrogantes',       (SELECT COUNT(*) FROM clasificacion_bcg WHERE clasificacion_tradicional = 'Interrogante'),
            'perros',              (SELECT COUNT(*) FROM clasificacion_bcg WHERE clasificacion_tradicional = 'Perro'),
            'ventas_totales_cup',  (SELECT total_ventas_cup FROM total_ventas_general),
            'distribucion_por_categoria', (
                SELECT COALESCE(jsonb_object_agg(
                    cs.clasificacion_tradicional,
                    jsonb_build_object(
                        'total',             cs.total_productos,
                        'porcentaje_ventas', ROUND((cs.total_ventas_categoria / NULLIF(tvg.total_ventas_cup, 0) * 100)::numeric, 2),
                        'margen_promedio',   ROUND(cs.margen_promedio::numeric, 2)
                    )
                ), '{}'::jsonb)
                FROM (
                    SELECT
                        cb.clasificacion_tradicional,
                        COUNT(*)                  AS total_productos,
                        SUM(cb.valor_ventas)      AS total_ventas_categoria,
                        AVG(cb.rentabilidad)      AS margen_promedio
                    FROM clasificacion_bcg cb
                    GROUP BY cb.clasificacion_tradicional
                ) cs
                CROSS JOIN total_ventas_general tvg
            )
        )
    ) INTO resultado_json;

    RETURN resultado_json;
END;
$function$;
