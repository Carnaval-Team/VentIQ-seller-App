-- ============================================================================
-- fn_analytics_rotation_by_product: rotación REAL por producto, en unidades.
--
-- Reemplaza en la pantalla de Rotación de inventario a
-- `fn_analytics_product_movements`, que inventaba la rotación desde el stock
-- actual (stock > 100 -> 6.5, > 50 -> 4.2...) sin mirar ventas.
--
-- Definición (decidida por el dueño el 2026-12-25):
--   rotacion_anual  = unidades_vendidas / stock_actual * (365 / dias)
--   dias_cobertura  = stock_actual / (unidades_vendidas / dias)
-- Solo cuentan ventas completadas y pagadas (último estado = 2 y
-- es_pagada = true), igual que fn_reporte_ventas_con_proveedor4 y que
-- get_bcg_productos_sin_log tras fix_bcg_productos_ventas_completadas.sql.
-- El stock actual es la última fila de inventario por producto/variante/
-- opción/presentación/ubicación (mismo criterio que fn_inventory_valuation_rows).
--
-- Devuelve JSON: {dias, desde, resumen{...}, productos[...]} ordenado de menor
-- a mayor rotación (sin movimiento primero) para revisar el bajo movimiento.
-- Sin tabla nueva: no aplica RLS de tabla; el acceso se valida con
-- check_user_has_access_to_tienda (SECURITY DEFINER).
-- ============================================================================

CREATE OR REPLACE FUNCTION public.fn_analytics_rotation_by_product(
    p_id_tienda bigint,
    p_dias integer DEFAULT 90
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_dias integer := GREATEST(1, LEAST(COALESCE(p_dias, 90), 3650));
    v_resultado jsonb;
BEGIN
    PERFORM public.check_user_has_access_to_tienda(p_id_tienda);

    WITH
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
           AND o.id_tipo_operacion IN (
               SELECT id FROM app_nom_tipo_operacion WHERE denominacion ILIKE '%venta%'
           )
           AND o.created_at >= CURRENT_DATE - v_dias
           AND e.estado = 2
    ),
    ventas AS (
        SELECT
            ep.id_producto,
            COALESCE(SUM(ep.cantidad), 0) AS unidades_vendidas,
            COUNT(DISTINCT ep.id_operacion) AS operaciones,
            MAX(o.created_at) AS ultima_venta
          FROM app_dat_extraccion_productos ep
          JOIN ops_venta o ON o.id = ep.id_operacion
         GROUP BY ep.id_producto
    ),
    stock AS (
        SELECT
            u.id_producto,
            COALESCE(SUM(COALESCE(u.cantidad_final, 0)), 0) AS stock_actual
          FROM (
              SELECT DISTINCT ON (
                         ip.id_producto,
                         COALESCE(ip.id_variante, 0),
                         COALESCE(ip.id_opcion_variante, 0),
                         ip.id_presentacion,
                         ip.id_ubicacion
                     )
                     ip.id_producto,
                     ip.cantidad_final
                FROM app_dat_inventario_productos ip
                JOIN app_dat_producto p ON p.id = ip.id_producto
               WHERE p.id_tienda = p_id_tienda
                 AND p.deleted_at IS NULL
                 AND ip.id_ubicacion IS NOT NULL
               ORDER BY ip.id_producto,
                        COALESCE(ip.id_variante, 0),
                        COALESCE(ip.id_opcion_variante, 0),
                        ip.id_presentacion,
                        ip.id_ubicacion,
                        ip.id DESC
          ) u
         GROUP BY u.id_producto
    ),
    productos AS (
        SELECT
            p.id AS id_producto,
            p.denominacion,
            p.sku,
            COALESCE(c.denominacion, 'Sin categoría') AS categoria,
            p.um,
            COALESCE(s.stock_actual, 0) AS stock_actual,
            COALESCE(v.unidades_vendidas, 0) AS unidades_vendidas,
            COALESCE(v.operaciones, 0) AS operaciones,
            v.ultima_venta
          FROM app_dat_producto p
          LEFT JOIN app_dat_categoria c ON c.id = p.id_categoria
          LEFT JOIN stock s ON s.id_producto = p.id
          LEFT JOIN ventas v ON v.id_producto = p.id
         WHERE p.id_tienda = p_id_tienda
           AND p.deleted_at IS NULL
           AND COALESCE(p.es_inventariable, true)
    ),
    calc AS (
        SELECT
            *,
            CASE
                WHEN stock_actual > 0 AND unidades_vendidas > 0
                    THEN ROUND((unidades_vendidas / stock_actual)::numeric
                               * (365.0 / v_dias), 4)
            END AS rotacion_anual,
            CASE
                WHEN unidades_vendidas > 0
                    THEN ROUND((stock_actual / (unidades_vendidas / v_dias))::numeric, 1)
            END AS dias_cobertura,
            CASE
                WHEN stock_actual <= 0 AND unidades_vendidas = 0 THEN 'Sin stock'
                WHEN stock_actual <= 0 THEN 'Agotado'
                WHEN unidades_vendidas = 0 THEN 'Sin movimiento'
                WHEN (unidades_vendidas / stock_actual) * (365.0 / v_dias) >= 12 THEN 'Alta'
                WHEN (unidades_vendidas / stock_actual) * (365.0 / v_dias) >= 6 THEN 'Buena'
                WHEN (unidades_vendidas / stock_actual) * (365.0 / v_dias) >= 3 THEN 'Regular'
                ELSE 'Lenta'
            END AS clasificacion
          FROM productos
    )
    SELECT jsonb_build_object(
        'dias', v_dias,
        'desde', CURRENT_DATE - v_dias,
        'resumen', (
            SELECT jsonb_build_object(
                'total_productos', COUNT(*),
                'con_stock', COUNT(*) FILTER (WHERE stock_actual > 0),
                'sin_stock', COUNT(*) FILTER (WHERE stock_actual <= 0),
                'sin_movimiento', COUNT(*) FILTER (WHERE stock_actual > 0 AND unidades_vendidas = 0),
                'alta', COUNT(*) FILTER (WHERE clasificacion = 'Alta'),
                'buena', COUNT(*) FILTER (WHERE clasificacion = 'Buena'),
                'regular', COUNT(*) FILTER (WHERE clasificacion = 'Regular'),
                'lenta', COUNT(*) FILTER (WHERE clasificacion = 'Lenta'),
                'agotados', COUNT(*) FILTER (WHERE clasificacion = 'Agotado'),
                'unidades_vendidas', COALESCE(SUM(unidades_vendidas), 0),
                'stock_total', COALESCE(SUM(stock_actual), 0),
                'rotacion_promedio',
                    CASE
                        WHEN COALESCE(SUM(stock_actual), 0) > 0
                            THEN ROUND((COALESCE(SUM(unidades_vendidas), 0)
                                        / SUM(stock_actual))::numeric
                                       * (365.0 / v_dias), 4)
                    END
            )
            FROM calc
        ),
        'productos', (
            SELECT COALESCE(jsonb_agg(
                jsonb_build_object(
                    'id_producto', id_producto,
                    'denominacion', denominacion,
                    'sku', sku,
                    'categoria', categoria,
                    'um', um,
                    'stock_actual', stock_actual,
                    'unidades_vendidas', unidades_vendidas,
                    'operaciones', operaciones,
                    'ultima_venta', ultima_venta,
                    'rotacion_anual', rotacion_anual,
                    'dias_cobertura', dias_cobertura,
                    'clasificacion', clasificacion
                )
                ORDER BY CASE WHEN unidades_vendidas = 0 THEN 0 ELSE 1 END,
                         rotacion_anual ASC NULLS LAST,
                         denominacion
            ), '[]'::jsonb)
            FROM calc
        )
    ) INTO v_resultado;

    RETURN v_resultado;
END;
$$;

GRANT EXECUTE ON FUNCTION public.fn_analytics_rotation_by_product(bigint, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_analytics_rotation_by_product(bigint, integer) TO service_role;
