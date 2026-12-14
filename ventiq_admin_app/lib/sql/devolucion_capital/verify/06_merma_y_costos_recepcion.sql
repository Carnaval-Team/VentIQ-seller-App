-- verify/06_merma_y_costos_recepcion.sql — solo lectura
SELECT 'fdi_dat_inversor_devolucion.tipo_origen' AS check,
       EXISTS (
           SELECT 1 FROM information_schema.columns
            WHERE table_schema = 'public'
              AND table_name = 'fdi_dat_inversor_devolucion'
              AND column_name = 'tipo_origen'
       ) AS ok
UNION ALL
SELECT 'uq_fdi_devolucion_aporte_origen',
       EXISTS (
           SELECT 1 FROM pg_indexes
            WHERE schemaname = 'public' AND indexname = 'uq_fdi_devolucion_aporte_origen'
       )
UNION ALL
SELECT 'fdi_dat_recepcion_costo_fuente',
       to_regclass('public.fdi_dat_recepcion_costo_fuente') IS NOT NULL
UNION ALL
SELECT 'fdi_dat_recepcion_costo_fuente_rls',
       EXISTS (
           SELECT 1 FROM pg_class c
           JOIN pg_namespace n ON n.oid = c.relnamespace
           WHERE n.nspname = 'public' AND c.relname = 'fdi_dat_recepcion_costo_fuente'
             AND c.relrowsecurity
       )
UNION ALL
SELECT 'trg_fdi_recepcion_costo_fuente_guardar',
       EXISTS (
           SELECT 1 FROM pg_trigger t
           JOIN pg_class c ON c.oid = t.tgrelid
           JOIN pg_namespace n ON n.oid = c.relnamespace
           WHERE n.nspname = 'public'
             AND c.relname = 'fdi_dat_recepcion_costo_fuente'
             AND t.tgname = 'trg_fdi_recepcion_costo_fuente_guardar'
             AND NOT t.tgisinternal
       )
UNION ALL
SELECT 'fdi_v_devolucion_capital.tipo_origen',
       EXISTS (
           SELECT 1 FROM information_schema.columns
            WHERE table_schema = 'public'
              AND table_name = 'fdi_v_devolucion_capital'
              AND column_name = 'tipo_origen'
       )
UNION ALL
SELECT 'fdi_v_capital_pendiente.filtra_tipo_origen',
       position('tipo_origen' in pg_get_viewdef('public.fdi_v_capital_pendiente'::regclass, true)) > 0
       AND position('''venta''' in pg_get_viewdef('public.fdi_v_capital_pendiente'::regclass, true)) > 0
       AND position('''merma''' in pg_get_viewdef('public.fdi_v_capital_pendiente'::regclass, true)) > 0
UNION ALL
SELECT 'fdi_v_recepcion_costo_pendiente',
       to_regclass('public.fdi_v_recepcion_costo_pendiente') IS NOT NULL
UNION ALL
SELECT 'fdi_v_merma_capital_pendiente',
       to_regclass('public.fdi_v_merma_capital_pendiente') IS NOT NULL
UNION ALL
SELECT 'vistas_grant_authenticated',
       has_table_privilege('authenticated', 'public.fdi_v_recepcion_costo_pendiente', 'SELECT')
       AND has_table_privilege('authenticated', 'public.fdi_v_merma_capital_pendiente', 'SELECT')
       AND has_table_privilege('authenticated', 'public.fdi_v_devolucion_capital', 'SELECT')
       AND has_table_privilege('authenticated', 'public.fdi_v_capital_pendiente', 'SELECT');
