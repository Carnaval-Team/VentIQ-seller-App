-- Lectura. No escribe. Fase 5 en newa.
SELECT n, chequeo, ok, actual
FROM (
SELECT 1 AS n,
       'tabla de crédito con RLS' AS chequeo,
       c.relrowsecurity
       AND EXISTS (
           SELECT 1 FROM pg_policy p
            WHERE p.polrelid = c.oid AND p.polname = 'fdi_proveedor_credito_select'
       )
       AND EXISTS (
           SELECT 1 FROM pg_policy p
            WHERE p.polrelid = c.oid AND p.polname = 'fdi_proveedor_credito_insert'
       ) AS ok,
       c.relrowsecurity::text AS actual
  FROM pg_class c
  JOIN pg_namespace ns ON ns.oid = c.relnamespace
 WHERE ns.nspname = 'public' AND c.relname = 'fdi_dat_proveedor_credito'
UNION ALL
SELECT 2,
       'vista fdi_v_proveedor_credito',
       c.relkind = 'v'
       AND COALESCE((SELECT option_value FROM pg_options_to_table(c.reloptions) WHERE option_name = 'security_invoker'), '') = 'true'
       AND position('saldo' IN pg_get_viewdef(c.oid, true)) > 0,
       c.relkind::text
  FROM pg_class c
  JOIN pg_namespace ns ON ns.oid = c.relnamespace
 WHERE ns.nspname = 'public' AND c.relname = 'fdi_v_proveedor_credito'
UNION ALL
SELECT 3,
       'origen y fuente admiten wallet y conservan fondo y aporte',
       position('wallet_proveedor' IN pg_get_constraintdef(origen.oid)) > 0
       AND position('fondo' IN pg_get_constraintdef(origen.oid)) > 0
       AND position('aporte' IN pg_get_constraintdef(origen.oid)) > 0
       AND position('wallet_proveedor' IN pg_get_constraintdef(fuente.oid)) > 0
       AND position('id_aporte IS NOT NULL' IN pg_get_constraintdef(fuente.oid)) > 0
       AND position('id_cuenta IS NULL' IN pg_get_constraintdef(fuente.oid)) > 0
       AND position('id_movimiento IS NULL' IN pg_get_constraintdef(fuente.oid)) > 0
       AND position('id_movimiento IS NOT NULL' IN pg_get_constraintdef(fuente.oid)) > 0,
       'checks'
  FROM pg_constraint origen
  JOIN pg_constraint fuente ON fuente.conname = 'fdi_pago_fuente_check'
 WHERE origen.conname = 'fdi_dat_compra_pago_origen_check'
UNION ALL
SELECT 4,
       'cierre_credito y el disparador de recepción',
       EXISTS (
           SELECT 1 FROM information_schema.columns
            WHERE table_schema = 'public' AND table_name = 'fdi_dat_compra'
              AND column_name = 'cierre_credito'
       )
       AND EXISTS (
           SELECT 1 FROM pg_trigger t
            JOIN pg_class c ON c.oid = t.tgrelid
            JOIN pg_namespace n ON n.oid = c.relnamespace
           WHERE n.nspname = 'public' AND c.relname = 'fdi_dat_compra_recepcion'
             AND t.tgname = 'trg_fdi_recepcion_cierre_credito' AND NOT t.tgisinternal
       ),
       'cierre'
UNION ALL
SELECT 5,
       'reserva y pago descuentan el crédito y conservan la firma',
       (SELECT count(*) = 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public' AND p.proname = 'fn_fdi_compra_reservar'
           AND pg_get_function_identity_arguments(p.oid) = 'p_id_compra bigint, p_fuentes jsonb, p_idempotency_key uuid')
       AND position('wallet_proveedor' IN pg_get_functiondef('public.fn_fdi_compra_reservar(bigint,jsonb,uuid)'::regprocedure)) > 0
       AND (SELECT count(*) = 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public' AND p.proname = 'fn_fdi_compra_pagar'
           AND pg_get_function_identity_arguments(p.oid) = 'p_id_compra bigint, p_tasa_pago numeric')
       AND position('wallet_proveedor' IN pg_get_functiondef('public.fn_fdi_compra_pagar(bigint,numeric)'::regprocedure)) > 0,
       'firmas'
UNION ALL
SELECT 6,
       'coherencia conserva los dos modos y deja pasar el crédito',
       position('wallet_proveedor' IN pg_get_functiondef(p.oid)) > 0
       AND position('ningún pago sale del fondo' IN pg_get_functiondef(p.oid)) > 0
       AND position('no admite pagos con aportes' IN pg_get_functiondef(p.oid)) > 0,
       p.prosecdef::text
  FROM pg_proc p
  JOIN pg_namespace n ON n.oid = p.pronamespace
 WHERE n.nspname = 'public' AND p.proname = 'fn_fdi_pago_coherente'
UNION ALL
SELECT 7,
       'el cliente lee el saldo y declara o usa el crédito',
       has_table_privilege('authenticated', 'public.fdi_v_proveedor_credito', 'SELECT')
       AND has_function_privilege('authenticated', 'public.fn_fdi_declarar_credito_proveedor(bigint)', 'EXECUTE')
       AND has_function_privilege('authenticated', 'public.fn_fdi_compra_usar_credito_proveedor(bigint,numeric)', 'EXECUTE')
       AND NOT has_function_privilege('anon', 'public.fn_fdi_declarar_credito_proveedor(bigint)', 'EXECUTE')
       AND NOT has_function_privilege('authenticated', 'public.fn_fdi_proveedor_credito_guardar()', 'EXECUTE'),
       'privilegios'
) q
ORDER BY n;
