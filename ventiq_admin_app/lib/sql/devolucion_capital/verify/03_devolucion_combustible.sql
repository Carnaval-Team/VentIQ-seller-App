-- ============================================================================
-- verify/03_devolucion_combustible.sql — fase 3, solo lectura
-- ============================================================================

DROP TABLE IF EXISTS pg_temp._fdi_d14_verify;

CREATE TEMP TABLE _fdi_d14_verify AS
WITH checks AS (
    SELECT 1 AS n,
           'tabla con RLS' AS chequeo,
           'rls' AS esperado,
           CASE WHEN c.relrowsecurity THEN 'rls' ELSE 'sin rls' END AS actual,
           c.relrowsecurity AS ok
      FROM pg_class c
      JOIN pg_namespace ns ON ns.oid = c.relnamespace
     WHERE ns.nspname = 'public' AND c.relname = 'fdi_dat_inversor_devolucion'

    UNION ALL
    SELECT 2,
           'vista de pendiente',
           'security invoker',
           CASE WHEN COALESCE(c.reloptions::text, '') LIKE '%security_invoker=true%'
                THEN 'security invoker' ELSE 'ausente' END,
           COALESCE(c.reloptions::text, '') LIKE '%security_invoker=true%'
             AND EXISTS (
                 SELECT 1 FROM information_schema.columns col
                  WHERE col.table_schema = 'public'
                    AND col.table_name = 'fdi_v_capital_pendiente'
                    AND col.column_name = 'pendiente'
             )
      FROM pg_class c
      JOIN pg_namespace ns ON ns.oid = c.relnamespace
     WHERE ns.nspname = 'public' AND c.relname = 'fdi_v_capital_pendiente'

    UNION ALL
    SELECT 3,
           'vista de lo declarado',
           'security invoker',
           CASE WHEN COALESCE(c.reloptions::text, '') LIKE '%security_invoker=true%'
                THEN 'security invoker' ELSE 'ausente' END,
           COALESCE(c.reloptions::text, '') LIKE '%security_invoker=true%'
             AND position('fdi_dat_inversor_devolucion' IN pg_get_viewdef(c.oid, true)) > 0
      FROM pg_class c
      JOIN pg_namespace ns ON ns.oid = c.relnamespace
     WHERE ns.nspname = 'public' AND c.relname = 'fdi_v_devolucion_capital'

    UNION ALL
    SELECT 4,
           'tipo devolucion_capital',
           'en el check',
           CASE WHEN position('devolucion_capital' IN pg_get_constraintdef(con.oid)) > 0
                 AND position('reparto_ganancia' IN pg_get_constraintdef(con.oid)) = 0
                THEN 'en el check' ELSE 'mal' END,
           position('devolucion_capital' IN pg_get_constraintdef(con.oid)) > 0
           AND position('retiro' IN pg_get_constraintdef(con.oid)) > 0
           AND position('reparto_ganancia' IN pg_get_constraintdef(con.oid)) = 0
      FROM pg_constraint con
     WHERE con.conrelid = 'public.fdi_dat_movimiento'::regclass
       AND con.conname = 'fdi_dat_movimiento_tipo_check'

    UNION ALL
    SELECT 5,
           'preview muestra el capital y no escribe',
           'capital_a_devolver',
           CASE WHEN position('capital_a_devolver' IN d) > 0
                 AND position('fn_fdi_capital_a_devolver' IN d) > 0
                 AND position('INSERT INTO' IN d) = 0
                THEN 'capital_a_devolver' ELSE 'incompleto' END,
           position('capital_a_devolver' IN d) > 0
           AND position('fn_fdi_capital_a_devolver' IN d) > 0
           AND position('INSERT INTO' IN d) = 0
           AND position('UPDATE public.' IN d) = 0
           AND position('DELETE FROM' IN d) = 0
      FROM (SELECT pg_get_functiondef('public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)'::regprocedure) AS d) s

    UNION ALL
    SELECT 6,
           'liquidación sigue en 11 y escribe el capital',
           '11',
           COALESCE(array_length(p.proargnames, 1), 0)::text,
           COALESCE(array_length(p.proargnames, 1), 0) = 11
           AND position('fn_fdi_registrar_devolucion_capital' IN pg_get_functiondef(p.oid)) > 0
           AND position('VENTA_MIXTA' IN pg_get_functiondef(p.oid)) > 0
           AND position('CONGELADO_INCOMPLETO' IN pg_get_functiondef(p.oid)) > 0
           AND position('capital_devuelto' IN pg_get_functiondef(p.oid)) > 0
           AND position('ALTER TABLE' IN pg_get_functiondef(p.oid)) = 0
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public' AND p.proname = 'fn_fdi_crear_liquidacion_combustible'

    UNION ALL
    SELECT 7,
           'el cálculo es stable y el registro no es del cliente',
           'stable / sin execute',
           CASE WHEN p.provolatile = 's' THEN 'stable' ELSE 'no stable' END,
           p.provolatile = 's'
           AND NOT has_function_privilege(
                  'authenticated',
                  'public.fn_fdi_registrar_devolucion_capital(bigint,bigint,text,bigint,numeric,jsonb)',
                  'EXECUTE')
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public' AND p.proname = 'fn_fdi_capital_a_devolver'

    UNION ALL
    SELECT 8,
           'authenticated lee las dos vistas',
           'grant',
           CASE WHEN has_table_privilege('authenticated', 'public.fdi_v_capital_pendiente', 'SELECT')
                 AND has_table_privilege('authenticated', 'public.fdi_v_devolucion_capital', 'SELECT')
                THEN 'grant' ELSE 'sin grant' END,
           has_table_privilege('authenticated', 'public.fdi_v_capital_pendiente', 'SELECT')
           AND has_table_privilege('authenticated', 'public.fdi_v_devolucion_capital', 'SELECT')

    UNION ALL
    SELECT 9,
           'guarda de tope e inmutabilidad',
           'trigger',
           CASE WHEN EXISTS (
               SELECT 1 FROM pg_trigger t
                WHERE t.tgrelid = 'public.fdi_dat_inversor_devolucion'::regclass
                  AND t.tgname = 'trg_fdi_devolucion_guardar'
                  AND NOT t.tgisinternal
           ) THEN 'trigger' ELSE 'ausente' END,
           EXISTS (
               SELECT 1 FROM pg_trigger t
                WHERE t.tgrelid = 'public.fdi_dat_inversor_devolucion'::regclass
                  AND t.tgname = 'trg_fdi_devolucion_guardar'
                  AND NOT t.tgisinternal
           )
           AND position('supera el aporte' IN pg_get_functiondef('public.fn_fdi_devolucion_guardar()'::regprocedure)) > 0
)
SELECT n, chequeo, esperado, actual, ok FROM checks;

DO $verify$
DECLARE
    v_detalle text;
    v_n integer;
BEGIN
    SELECT count(*) INTO v_n FROM _fdi_d14_verify;
    IF v_n <> 9 OR EXISTS (SELECT 1 FROM _fdi_d14_verify WHERE ok IS NOT TRUE) THEN
        SELECT string_agg(
                   format('%s: esperaba %s, hay %s', chequeo, esperado, coalesce(actual, 'null')),
                   E'\n' ORDER BY n)
          INTO v_detalle
          FROM _fdi_d14_verify
         WHERE ok IS NOT TRUE;
        RAISE EXCEPTION E'verify fase 3 (% cheques)\n%', v_n, coalesce(v_detalle, 'faltan cheques');
    END IF;
END;
$verify$;

SELECT n, chequeo, esperado, actual, ok
  FROM _fdi_d14_verify
 ORDER BY n;
