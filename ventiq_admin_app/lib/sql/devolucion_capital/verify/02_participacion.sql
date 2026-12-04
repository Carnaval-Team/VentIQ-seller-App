-- ============================================================================
-- verify/02_participacion.sql — fase 2, solo lectura
-- ============================================================================

DROP TABLE IF EXISTS pg_temp._fdi_d14_verify;

CREATE TEMP TABLE _fdi_d14_verify AS
WITH checks AS (
    SELECT 1 AS n,
           'vista fdi_v_aporte_linea' AS chequeo,
           'security invoker' AS esperado,
           CASE WHEN COALESCE((
               SELECT c.reloptions
                 FROM pg_class c
                 JOIN pg_namespace n ON n.oid = c.relnamespace
                WHERE n.nspname = 'public' AND c.relname = 'fdi_v_aporte_linea'
           )::text, '') LIKE '%security_invoker=true%'
                THEN 'security invoker' ELSE 'ausente o sin invoker' END AS actual,
           COALESCE((
               SELECT c.reloptions
                 FROM pg_class c
                 JOIN pg_namespace n ON n.oid = c.relnamespace
                WHERE n.nspname = 'public' AND c.relname = 'fdi_v_aporte_linea'
           )::text, '') LIKE '%security_invoker=true%' AS ok

    UNION ALL
    SELECT 2,
           'la vista une aporte y cuenta',
           'ambas vías',
           CASE WHEN position('fdi_dat_compra_aporte' in pg_get_viewdef('public.fdi_v_aporte_linea'::regclass, true)) > 0
                 AND position('origen = ''fondo''' in pg_get_viewdef('public.fdi_v_aporte_linea'::regclass, true)) > 0
                THEN 'ambas vías' ELSE 'incompleta' END,
           position('fdi_dat_compra_aporte' in pg_get_viewdef('public.fdi_v_aporte_linea'::regclass, true)) > 0
           AND position('fdi_dat_cuenta' in pg_get_viewdef('public.fdi_v_aporte_linea'::regclass, true)) > 0
           AND position('fondo' in pg_get_viewdef('public.fdi_v_aporte_linea'::regclass, true)) > 0

    UNION ALL
    SELECT 3,
           'remanente visible en la vista',
           'columna',
           CASE WHEN (
               SELECT count(*) FROM information_schema.columns
                WHERE table_schema = 'public' AND table_name = 'fdi_v_aporte_linea'
                  AND column_name IN ('remanente_centavos', 'es_aporte_mayor', 'aporte_unidad', 'via')
           ) = 4 THEN 'columna' ELSE 'ausente' END,
           (
               SELECT count(*) FROM information_schema.columns
                WHERE table_schema = 'public' AND table_name = 'fdi_v_aporte_linea'
                  AND column_name IN ('remanente_centavos', 'es_aporte_mayor', 'aporte_unidad', 'via')
           ) = 4

    UNION ALL
    SELECT 4,
           'el centavo cae en el mayor',
           '{3.34,3.33,3.33}',
           public.fn_fdi_aplicar_remanente(ARRAY[3.33, 3.33, 3.33], 10, 1)::text,
           public.fn_fdi_aplicar_remanente(ARRAY[3.33, 3.33, 3.33], 10, 1)
               = ARRAY[3.34, 3.33, 3.33]::numeric[]

    UNION ALL
    SELECT 5,
           'reparto exacto quieto',
           '{60,40}',
           public.fn_fdi_aplicar_remanente(ARRAY[60, 40], 100, 1)::text,
           public.fn_fdi_aplicar_remanente(ARRAY[60, 40], 100, 1)
               = ARRAY[60, 40]::numeric[]

    UNION ALL
    SELECT 6,
           'fn_fdi_participacion_producto',
           'security definer',
           CASE WHEN EXISTS (
               SELECT 1 FROM pg_proc p
                 JOIN pg_namespace n ON n.oid = p.pronamespace
                WHERE n.nspname = 'public'
                  AND p.proname = 'fn_fdi_participacion_producto'
                  AND p.prosecdef
           ) THEN 'security definer' ELSE 'ausente' END,
           EXISTS (
               SELECT 1 FROM pg_proc p
                 JOIN pg_namespace n ON n.oid = p.pronamespace
                WHERE n.nspname = 'public'
                  AND p.proname = 'fn_fdi_participacion_producto'
                  AND p.prosecdef
                  AND position('fn_combustible_asignacion_fifo' in pg_get_functiondef(p.oid)) > 0
                  AND position('fdi_v_aporte_linea' in pg_get_functiondef(p.oid)) > 0
                  AND position('isotanque' in pg_get_functiondef(p.oid)) > 0
           )

    UNION ALL
    SELECT 7,
           'authenticated lee la vista y la función',
           'grant',
           CASE WHEN has_table_privilege('authenticated', 'public.fdi_v_aporte_linea', 'SELECT')
                 AND has_function_privilege(
                        'authenticated',
                        'public.fn_fdi_participacion_producto(bigint,bigint)',
                        'EXECUTE')
                THEN 'grant' ELSE 'sin grant' END,
           has_table_privilege('authenticated', 'public.fdi_v_aporte_linea', 'SELECT')
           AND has_function_privilege(
                  'authenticated',
                  'public.fn_fdi_participacion_producto(bigint,bigint)',
                  'EXECUTE')
)
SELECT n, chequeo, esperado, actual, ok FROM checks;

DO $verify$
DECLARE
    v_detalle text;
BEGIN
    IF EXISTS (SELECT 1 FROM _fdi_d14_verify WHERE ok IS NOT TRUE) THEN
        SELECT string_agg(
                   format('%s: esperaba %s, hay %s', chequeo, esperado, coalesce(actual, 'null')),
                   E'\n' ORDER BY n)
          INTO v_detalle
          FROM _fdi_d14_verify
         WHERE ok IS NOT TRUE;
        RAISE EXCEPTION E'verify fase 2\n%', v_detalle;
    END IF;
END;
$verify$;

SELECT n, chequeo, esperado, actual, ok
  FROM _fdi_d14_verify
 ORDER BY n;
