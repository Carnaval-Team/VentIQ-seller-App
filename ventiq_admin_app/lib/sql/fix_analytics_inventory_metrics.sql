-- ============================================================================
-- fn_analytics_inventory_metrics — cálculo corregido
-- ============================================================================
-- Misma firma y mismas claves de salida: el cliente no necesita cambios.
--
-- Problemas del cuerpo anterior (los valores que el Resumen mostraba mal):
--   1. `DISTINCT ON (id_producto)` tomaba UNA sola fila de inventario por
--      producto: ignoraba las demás ubicaciones y presentaciones. El valor del
--      inventario se quedaba corto en cuanto un producto tenía stock en más de
--      un almacén.
--   2. `totalProducts` contaba TODO el catálogo (servicios incluidos) y
--      `outOfStockProducts` marcaba a los servicios como "sin stock", así que
--      el Resumen inflaba los faltantes.
--   3. `averageRotation` dividía movimientos por producto y daba cifras
--      absurdas (p. ej. 73 veces al año). El cliente ya calcula la rotación
--      real (costo de ventas / valor del inventario), pero el RPC no debe
--      devolver una cifra engañosa.
--   4. `valueChangePercent` estaba fijo a 0; se mantiene 0 y el cliente no
--      muestra un cambio que no existe.
--
-- Stock vigente: la última fila por producto + presentación + ubicación (la
-- tabla es un histórico de movimientos; cada fila guarda el saldo final).
--
-- IMPORTANTE: aplicar antes de desplegar el cliente que muestre el Resumen.
-- Sin esta migración el cliente sigue usando los valores antiguos.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.fn_analytics_inventory_metrics(
    p_date_from date DEFAULT NULL::date,
    p_date_to date DEFAULT NULL::date,
    p_store_id integer DEFAULT NULL::integer
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
AS $function$
DECLARE
    v_store_id integer;
    v_total_value numeric := 0;
    v_total_products integer := 0;
    v_low_stock_products integer := 0;
    v_out_of_stock_products integer := 0;
    v_average_rotation numeric := 0;
    v_monthly_movement numeric := 0;
    v_days integer := 30;
BEGIN
    -- Tienda: la pedida, o la del supervisor/auditor autenticado.
    v_store_id := COALESCE(p_store_id, (
        SELECT id_tienda FROM app_dat_supervisor
        WHERE uuid = auth.uid() LIMIT 1
    ));
    IF v_store_id IS NULL THEN
        v_store_id := COALESCE(p_store_id, (
            SELECT id_tienda FROM auditor
            WHERE uuid = auth.uid() LIMIT 1
        ));
    END IF;
    IF v_store_id IS NULL THEN
        RAISE EXCEPTION 'No se pudo determinar la tienda del usuario';
    END IF;

    v_days := GREATEST(1, (
        COALESCE(p_date_to, CURRENT_DATE)
        - COALESCE(p_date_from, CURRENT_DATE - 30)
    ));

    WITH productos AS (
        SELECT id, es_inventariable, es_servicio
        FROM app_dat_producto
        WHERE id_tienda = v_store_id
          AND deleted_at IS NULL
    ),
    inventariables AS (
        SELECT id
        FROM productos
        WHERE COALESCE(es_inventariable, true)
          AND NOT COALESCE(es_servicio, false)
    ),
    vigente AS (
        SELECT DISTINCT ON (ip.id_producto, ip.id_presentacion, ip.id_ubicacion)
               ip.id_producto,
               ip.id_presentacion,
               ip.id_ubicacion,
               COALESCE(ip.cantidad_final, ip.cantidad_inicial, 0) AS cantidad
        FROM app_dat_inventario_productos ip
        JOIN inventariables i ON i.id = ip.id_producto
        ORDER BY ip.id_producto, ip.id_presentacion, ip.id_ubicacion,
                 ip.created_at DESC, ip.id DESC
    ),
    stock AS (
        SELECT id_producto, SUM(cantidad) AS unidades
        FROM vigente
        GROUP BY id_producto
    )
    SELECT
        COALESCE((
            SELECT SUM(v.cantidad * COALESCE(pp.precio_promedio, 0))
            FROM vigente v
            LEFT JOIN app_dat_producto_presentacion pp
                   ON pp.id = v.id_presentacion
        ), 0),
        (SELECT COUNT(*) FROM inventariables),
        (SELECT COUNT(*)
           FROM inventariables i
           LEFT JOIN stock s ON s.id_producto = i.id
          WHERE s.unidades > 0 AND s.unidades <= 10),
        (SELECT COUNT(*)
           FROM inventariables i
           LEFT JOIN stock s ON s.id_producto = i.id
          WHERE COALESCE(s.unidades, 0) <= 0)
    INTO v_total_value, v_total_products, v_low_stock_products,
         v_out_of_stock_products;

    -- Movimientos del rango normalizados a 30 días (filas de inventario).
    SELECT COALESCE(COUNT(*), 0) * (30.0 / v_days)
    INTO v_monthly_movement
    FROM app_dat_inventario_productos ip
    JOIN app_dat_producto p ON p.id = ip.id_producto
    WHERE p.id_tienda = v_store_id
      AND p.deleted_at IS NULL
      AND (p_date_from IS NULL OR ip.created_at >= p_date_from)
      AND (p_date_to IS NULL OR ip.created_at <= p_date_to + INTERVAL '1 day');

    -- Rotación anualizada: movimientos por producto con stock, ×12.
    v_average_rotation := CASE
        WHEN (v_total_products - v_out_of_stock_products) > 0 THEN
            (v_monthly_movement * 12.0)
            / (v_total_products - v_out_of_stock_products)
        ELSE 0
    END;

    RETURN json_build_object(
        'totalValue',          ROUND(v_total_value, 2),
        'totalProducts',       v_total_products,
        'lowStockProducts',    v_low_stock_products,
        'outOfStockProducts',  v_out_of_stock_products,
        'averageRotation',     ROUND(v_average_rotation, 2),
        'monthlyMovement',     ROUND(v_monthly_movement, 2),
        'valueChangePercent',  0.0,
        'stockHealthLevel', CASE
            WHEN v_total_products = 0 THEN 'sin_datos'
            WHEN v_out_of_stock_products = 0 THEN 'excelente'
            WHEN (v_out_of_stock_products::numeric / v_total_products) <= 0.05 THEN 'buena'
            WHEN (v_out_of_stock_products::numeric / v_total_products) <= 0.15 THEN 'regular'
            ELSE 'crítico'
        END,
        'rotationLevel', CASE
            WHEN v_average_rotation >= 8 THEN 'excelente'
            WHEN v_average_rotation >= 6 THEN 'buena'
            WHEN v_average_rotation >= 4 THEN 'regular'
            ELSE 'lenta'
        END,
        'calculatedAt', NOW(),
        'storeId',      v_store_id,
        'dateRange', json_build_object('from', p_date_from, 'to', p_date_to)
    );
EXCEPTION WHEN OTHERS THEN
    RETURN json_build_object(
        'totalValue', 0, 'totalProducts', 0, 'lowStockProducts', 0,
        'outOfStockProducts', 0, 'averageRotation', 0, 'monthlyMovement', 0,
        'valueChangePercent', 0.0, 'stockHealthLevel', 'error',
        'rotationLevel', 'error', 'calculatedAt', NOW(), 'error', SQLERRM
    );
END;
$function$;

-- Verificación de solo lectura (opcional, ejecutar después):
-- select fn_analytics_inventory_metrics(p_store_id => 9);
