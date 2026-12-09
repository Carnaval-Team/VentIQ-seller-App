-- Verificación de SOLO LECTURA de las RPC y columnas que el módulo Finanzas
-- del admin invoca. No contiene DDL ni DML: seguro de ejecutar en main.
--
-- Uso:
--   * MCP de Supabase: `execute_sql` con el contenido de este archivo.
--   * psql: `psql "$DATABASE_URL" -f lib/sql/verificar_rpc_finanzas.sql`
--
-- Interpretación:
--   existe = false        -> la RPC hay que crearla (fase 4 del plan).
--   anon_expuesto = true  -> `PUBLIC`/`anon` pueden ejecutarla; la fase 4 lo revoca.
-- Las firmas son informativas: el cliente llama por nombre de parámetro.

-- == 1. RPC que invocan financial_dashboard_service / financial_reports_service
WITH esperadas (nombre, uso) AS (
    VALUES
        ('fn_profit_and_loss',                 'dashboard: estado de resultados'),
        ('fn_sales_metrics',                   'dashboard: métricas de ventas'),
        ('fn_inventory_metrics',               'dashboard: métricas de inventario'),
        ('fn_product_profitability',           'dashboard: rentabilidad por producto'),
        ('fn_category_profitability',          'dashboard: rentabilidad por categoría'),
        ('fn_cash_flow_projections',           'reportes: proyección de caja (sustituida por fn_fin_flujo_caja)'),
        ('fn_historical_trends',               'dashboard: tendencias'),
        ('fn_profitability_report',            'reportes: informe de rentabilidad'),
        ('fn_category_profitability_analysis', 'reportes: análisis por categoría'),
        ('fn_low_profitability_products',      'reportes: productos de baja rentabilidad'),
        ('fn_historical_cash_flow',            'reportes: flujo de caja histórico'),
        ('fn_historical_comparison',           'reportes: comparación de periodos'),
        ('fn_trend_analysis',                  'reportes: análisis de tendencia'),
        ('fn_budget_variance_analysis',        'reportes: presupuesto vs real'),
        ('fn_fdi_reporte_caja',                'reportes: caja y liquidez (existe)')
)
SELECT '1_rpc_invocadas' AS seccion,
       e.nombre AS objeto,
       e.uso AS uso,
       (p.oid IS NOT NULL) AS existe,
       COALESCE(pg_get_function_identity_arguments(p.oid), '') AS firma,
       COALESCE(p.prosecdef, false) AS security_definer,
       COALESCE(p.proacl::text LIKE '%anon=%', false) AS anon_expuesto
FROM esperadas e
LEFT JOIN pg_proc p ON p.proname = e.nombre
LEFT JOIN pg_namespace n ON n.oid = p.pronamespace AND n.nspname = 'public'
ORDER BY e.nombre;

-- == 2. RPC existentes que la fase 4 reutiliza como fuente (deben estar todas)
WITH fuentes (nombre) AS (
    VALUES
        ('fn_analisis_ventas_filtrado'),
        ('fn_reporte_ventas_gananciasv5'),
        ('fn_analisis_productos_venta3'),
        ('fn_top_utilidad_productos'),
        ('fn_productos_utilidad_negativa'),
        ('fn_obtener_utilidad_producto'),
        ('get_margenes_comerciales_by_tienda'),
        ('get_inventario_analisis_tienda_json'),
        ('fn_dashboard_analisis_tienda'),
        ('fn_fdi_reporte_caja')
)
SELECT '2_rpc_fuente' AS seccion,
       f.nombre AS objeto,
       (p.oid IS NOT NULL) AS existe,
       COALESCE(pg_get_function_identity_arguments(p.oid), '') AS firma,
       COALESCE(p.prosecdef, false) AS security_definer,
       COALESCE(p.proacl::text LIKE '%anon=%', false) AS anon_expuesto,
       COALESCE(position('fn_validar_acceso_tienda' IN p.prosrc) > 0, false) AS valida_tienda
FROM fuentes f
LEFT JOIN pg_proc p ON p.proname = f.nombre
LEFT JOIN pg_namespace n ON n.oid = p.pronamespace AND n.nspname = 'public'
ORDER BY f.nombre;

-- == 3. Columnas de app_mkt_* que las pantallas pintan
WITH esperadas (tabla, columna) AS (
    VALUES
        ('app_mkt_campanas', 'metricas'),
        ('app_mkt_comunicaciones', 'metricas'),
        ('app_mkt_comunicaciones', 'estado'),
        ('app_mkt_segmentos', 'criterios'),
        ('app_mkt_criterios_segmentacion', 'campo_db')
)
SELECT '3_columnas_mkt' AS seccion,
       e.tabla || '.' || e.columna AS objeto,
       (c.column_name IS NOT NULL) AS existe,
       COALESCE(c.data_type, '') AS tipo
FROM esperadas e
LEFT JOIN information_schema.columns c
       ON c.table_schema = 'public'
      AND c.table_name = e.tabla
      AND c.column_name = e.columna
ORDER BY 1, 2;

-- == 4. Columnas de los compromisos de caja (flujo de caja)
WITH esperadas (tabla, columna) AS (
    VALUES
        ('prv_dat_factura', 'id_estado'),
        ('prv_dat_factura', 'moneda'),
        ('prv_dat_factura', 'valor'),
        ('imp_dat_factura', 'id_estado'),
        ('imp_dat_factura', 'moneda'),
        ('imp_dat_factura', 'valor'),
        ('fdi_dat_compra', 'total_financiado'),
        ('fdi_dat_compra_pago', 'monto_eq_total'),
        ('prv_nom_estado_factura', 'denominacion'),
        ('imp_nom_estado_factura', 'denominacion')
)
SELECT '4_columnas_caja' AS seccion,
       e.tabla || '.' || e.columna AS objeto,
       (c.column_name IS NOT NULL) AS existe,
       COALESCE(c.data_type, '') AS tipo
FROM esperadas e
LEFT JOIN information_schema.columns c
       ON c.table_schema = 'public'
      AND c.table_name = e.tabla
      AND c.column_name = e.columna
ORDER BY 1, 2;

-- == 5. Tablas del backend financiero (deben faltar antes de la fase 4)
WITH tablas (nombre) AS (
    VALUES ('app_cont_presupuesto'), ('app_cont_aprobacion_gastos')
)
SELECT '5_tablas_finanzas' AS seccion,
       t.nombre AS objeto,
       EXISTS (
           SELECT 1 FROM information_schema.tables i
           WHERE i.table_schema = 'public' AND i.table_name = t.nombre
       ) AS existe
FROM tablas t
ORDER BY t.nombre;
