-- Solo lectura: sirve en newa y en main después de aplicar 01 a 05.
-- Todas las filas deben dar ok = true.

SELECT 'subcategorías comunes con dimensiones (38)' AS prueba,
       (SELECT count(*) FROM public.app_nom_subcategoria_gasto WHERE id_tienda IS NULL) >= 38 AS ok
UNION ALL SELECT 'cuatro subcategorías sin salida de dinero',
       (SELECT count(*) FROM public.app_nom_subcategoria_gasto WHERE id_tienda IS NULL AND NOT sale_dinero) = 4
UNION ALL SELECT 'estado inicial de Fondo de Caja',
       EXISTS (SELECT 1 FROM public.dep_nom_estado_deposito WHERE activo)
UNION ALL SELECT 'sin trigger de gasto por recepción',
       NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_registrar_gasto_post_recepcion')
UNION ALL SELECT 'RLS en las tablas de gastos',
       (SELECT bool_and(relrowsecurity) FROM pg_class WHERE oid IN (
         'public.app_cont_gastos'::regclass, 'public.app_cont_gasto_asignacion'::regclass,
         'public.app_cont_historial_gastos'::regclass, 'public.app_cont_egresos_procesados'::regclass,
         'public.app_cont_historial_actividades'::regclass, 'public.app_cont_centro_costo'::regclass,
         'public.app_nom_categoria_gasto'::regclass, 'public.app_nom_subcategoria_gasto'::regclass))
UNION ALL SELECT 'ninguna política abierta a todas las tiendas',
       NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'public' AND qual = 'true' AND tablename IN (
         'app_cont_gastos', 'app_cont_gasto_asignacion', 'app_cont_historial_gastos', 'app_cont_egresos_procesados',
         'app_cont_historial_actividades', 'app_cont_centro_costo', 'app_nom_categoria_gasto', 'app_nom_subcategoria_gasto'))
UNION ALL SELECT 'un cliente no escribe ni borra gastos',
       NOT (has_table_privilege('authenticated', 'public.app_cont_gastos', 'INSERT')
         OR has_table_privilege('authenticated', 'public.app_cont_gastos', 'UPDATE')
         OR has_table_privilege('authenticated', 'public.app_cont_gastos', 'DELETE'))
UNION ALL SELECT 'anon no lee gastos', NOT has_table_privilege('anon', 'public.app_cont_gastos', 'SELECT')
UNION ALL SELECT 'anon no ejecuta funciones de gastos',
       NOT EXISTS (SELECT 1 FROM pg_proc WHERE pronamespace = 'public'::regnamespace
         AND (proname LIKE 'fn\_gasto\_%' OR proname LIKE '\_gasto\_%') AND has_function_privilege('anon', oid, 'EXECUTE'))
UNION ALL SELECT 'las internas no se llaman desde un cliente',
       NOT EXISTS (SELECT 1 FROM pg_proc WHERE pronamespace = 'public'::regnamespace
         AND proname LIKE '\_gasto\_%' AND has_function_privilege('authenticated', oid, 'EXECUTE'))
UNION ALL SELECT 'las funciones antiguas están cerradas',
       NOT EXISTS (SELECT 1 FROM pg_proc WHERE pronamespace = 'public'::regnamespace
         AND proname IN ('fn_registrar_gasto', 'fn_modificar_gasto', 'fn_eliminar_gasto')
         AND has_function_privilege('authenticated', oid, 'EXECUTE'))
UNION ALL SELECT 'los reportes leen solo gastos confirmados',
       (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace
         AND proname IN ('fn_fin_resumen', 'fn_fin_tendencias', 'fn_fin_presupuesto_vs_real', 'fn_fin_flujo_caja', 'obtener_analisis_tienda')
         AND prosrc ~ 'app_v_gasto_confirmado' AND prosrc !~ 'app_cont_gastos') = 5
UNION ALL SELECT 'tabla de límite financiero con RLS y sin escritura de cliente',
       EXISTS (SELECT 1 FROM pg_class
         WHERE oid = 'public.app_cont_config_financiera'::regclass AND relrowsecurity)
       AND NOT (has_table_privilege('authenticated', 'public.app_cont_config_financiera', 'INSERT')
         OR has_table_privilege('authenticated', 'public.app_cont_config_financiera', 'UPDATE')
         OR has_table_privilege('authenticated', 'public.app_cont_config_financiera', 'DELETE'))
       AND NOT has_table_privilege('anon', 'public.app_cont_config_financiera', 'SELECT')
UNION ALL SELECT 'aprobaciones sin escritura directa de cliente',
       NOT (has_table_privilege('authenticated', 'public.app_cont_aprobacion_gastos', 'INSERT')
         OR has_table_privilege('authenticated', 'public.app_cont_aprobacion_gastos', 'UPDATE')
         OR has_table_privilege('authenticated', 'public.app_cont_aprobacion_gastos', 'DELETE'))
UNION ALL SELECT 'resolver aprobación exige dueño/superadmin',
       EXISTS (SELECT 1 FROM pg_proc
         WHERE pronamespace = 'public'::regnamespace
           AND proname = 'fn_fin_resolver_aprobacion'
           AND prosecdef AND prosrc ~ 'fn_gasto_puede_aprobar')
UNION ALL SELECT 'listar aprobaciones permite al auditor',
       EXISTS (SELECT 1 FROM pg_proc
         WHERE pronamespace = 'public'::regnamespace
           AND proname = 'fn_fin_listar_aprobaciones'
           AND prosrc ~ 'fn_gasto_puede_leer')
UNION ALL SELECT 'gastos y egresos respetan el límite y exponen la aprobación',
       (SELECT count(*) FROM pg_proc
         WHERE pronamespace = 'public'::regnamespace
           AND proname IN ('fn_gasto_registrar', 'fn_gasto_clasificar_egresos')
           AND prosrc ~ '_gasto_limite_cup') = 2
       AND EXISTS (SELECT 1 FROM pg_proc
         WHERE pronamespace = 'public'::regnamespace
           AND proname = 'fn_gasto_listar' AND prosrc ~ 'id_aprobacion');
