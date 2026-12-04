-- Lectura. No escribe. Fase 4 en newa.
SELECT n, chequeo, ok, actual
FROM (
SELECT 1 AS n,
       'tabla de FIFO con RLS' AS chequeo,
       c.relrowsecurity AND EXISTS (
           SELECT 1 FROM pg_policy p
            WHERE p.polrelid = c.oid AND p.polname = 'fdi_venta_linea_select'
       ) AS ok,
       c.relrowsecurity::text AS actual
  FROM pg_class c
  JOIN pg_namespace ns ON ns.oid = c.relnamespace
 WHERE ns.nspname = 'public' AND c.relname = 'fdi_dat_venta_linea'
UNION ALL
SELECT 2,
       'vista fdi_v_pendiente_pagar',
       c.relkind = 'v'
       AND COALESCE((SELECT option_value FROM pg_options_to_table(c.reloptions) WHERE option_name = 'security_invoker'), '') = 'true'
       AND position('remanente' IN pg_get_viewdef(c.oid, true)) > 0,
       c.relkind::text AS actual
  FROM pg_class c
  JOIN pg_namespace ns ON ns.oid = c.relnamespace
 WHERE ns.nspname = 'public' AND c.relname = 'fdi_v_pendiente_pagar'
UNION ALL
SELECT 3,
       'tipo reparto_ganancia y devolucion_capital',
       position('reparto_ganancia' IN pg_get_constraintdef(con.oid)) > 0
       AND position('devolucion_capital' IN pg_get_constraintdef(con.oid)) > 0
       AND position('retiro' IN pg_get_constraintdef(con.oid)) > 0,
       'check'
  FROM pg_constraint con
 WHERE con.conname = 'fdi_dat_movimiento_tipo_check'
UNION ALL
SELECT 4,
       'preview estable y sin escritura',
       p.provolatile = 's'
       AND position('capital_a_devolver' IN pg_get_functiondef(p.oid)) > 0
       AND position('pendiente_anterior' IN pg_get_functiondef(p.oid)) > 0
       AND position('INSERT INTO' IN pg_get_functiondef(p.oid)) = 0
       AND position('UPDATE public.' IN pg_get_functiondef(p.oid)) = 0
       AND position('DELETE FROM' IN pg_get_functiondef(p.oid)) = 0,
       p.provolatile::text
  FROM pg_proc p
  JOIN pg_namespace n ON n.oid = p.pronamespace
 WHERE n.nspname = 'public' AND p.proname = 'fn_fdi_liquidacion_general_preview'
UNION ALL
SELECT 5,
       'liquidación general sigue en 11 y engancha el capital',
       (SELECT count(*) = 1
          FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public' AND p.proname = 'fn_fdi_crear_liquidacion'
           AND pg_get_function_identity_arguments(p.oid) LIKE '%p_repartir_igual boolean%')
       AND position('fn_fdi_registrar_devolucion_general' IN d.def) > 0
       AND position('fn_fdi_aplicar_destino_ganancia' IN d.def) > 0
       AND position('remanente' IN d.def) > 0
       AND position('No hay órdenes elegibles' IN d.def) > 0
       AND position('destinos_ganancia' IN d.def) > 0,
       '11'
  FROM (SELECT pg_get_functiondef('public.fn_fdi_crear_liquidacion(bigint,date,date,text,bigint,jsonb,numeric,boolean,text,uuid,boolean)'::regprocedure) AS def) d
UNION ALL
SELECT 6,
       'el cliente no escribe directo',
       NOT has_function_privilege('authenticated', 'public.fn_fdi_registrar_devolucion_general(bigint,bigint,date,date,text,jsonb)', 'EXECUTE')
       AND NOT has_function_privilege('authenticated', 'public.fn_fdi_aplicar_destino_ganancia(bigint,jsonb)', 'EXECUTE')
       AND has_function_privilege('authenticated', 'public.fn_fdi_liquidacion_general_preview(bigint,date,date,text)', 'EXECUTE')
       AND has_table_privilege('authenticated', 'public.fdi_v_pendiente_pagar', 'SELECT'),
       'privilegios'
UNION ALL
SELECT 7,
       'reparto admite cuenta y remanente',
       EXISTS (
           SELECT 1 FROM information_schema.columns
            WHERE table_schema = 'public' AND table_name = 'fdi_dat_inversor_reparto'
              AND column_name = 'remanente'
       )
       AND EXISTS (
           SELECT 1 FROM information_schema.columns
            WHERE table_schema = 'public' AND table_name = 'fdi_dat_inversor_reparto'
              AND column_name = 'destino'
       ),
       'columnas'
UNION ALL
SELECT 8,
       'el reparto de cero sigue antes del dueño',
       (SELECT position('monto_ganancia_retirada = 0' IN d) > 0
               AND position('monto_ganancia_retirada = 0' IN d) < position('Solo el dueño puede liquidar' IN d)
          FROM (SELECT pg_get_functiondef('public.fn_fdi_repartir_ganancia'::regproc) AS d) s),
       'orden'
) x
ORDER BY n;
