-- ============================================================================
-- verify/01_cuentas.sql — fase 1, solo lectura
--
-- La cuenta pertenece a un inversor, el concepto ya no es columna, el retiro
-- exige motivo y descripción, y fn_fdi_extraer solo la nombra el dueño.
-- ============================================================================

DROP TABLE IF EXISTS pg_temp._fdi_d14_verify;

CREATE TEMP TABLE _fdi_d14_verify AS
WITH checks AS (
    SELECT 1 AS n,
           'id_inversor NOT NULL' AS chequeo,
           'not null' AS esperado,
           CASE WHEN EXISTS (
               SELECT 1 FROM information_schema.columns
                WHERE table_schema = 'public' AND table_name = 'fdi_dat_cuenta'
                  AND column_name = 'id_inversor' AND is_nullable = 'NO'
           ) THEN 'not null' ELSE 'ausente o nulo' END AS actual,
           EXISTS (
               SELECT 1 FROM information_schema.columns
                WHERE table_schema = 'public' AND table_name = 'fdi_dat_cuenta'
                  AND column_name = 'id_inversor' AND is_nullable = 'NO'
           ) AS ok

    UNION ALL
    SELECT 2,
           'id_concepto salió de la cuenta',
           'ausente',
           CASE WHEN EXISTS (
               SELECT 1 FROM information_schema.columns
                WHERE table_schema = 'public' AND table_name = 'fdi_dat_cuenta'
                  AND column_name = 'id_concepto'
           ) THEN 'presente' ELSE 'ausente' END,
           NOT EXISTS (
               SELECT 1 FROM information_schema.columns
                WHERE table_schema = 'public' AND table_name = 'fdi_dat_cuenta'
                  AND column_name = 'id_concepto'
           )

    UNION ALL
    SELECT 3,
           'fdi_dat_concepto sigue (legada)',
           'existe',
           CASE WHEN to_regclass('public.fdi_dat_concepto') IS NOT NULL
                THEN 'existe' ELSE 'ausente' END,
           to_regclass('public.fdi_dat_concepto') IS NOT NULL

    UNION ALL
    SELECT 4,
           'FK cuenta → inversor de la misma tienda',
           'presente',
           CASE WHEN EXISTS (
               SELECT 1 FROM pg_constraint
                WHERE conrelid = 'public.fdi_dat_cuenta'::regclass
                  AND conname = 'fdi_dat_cuenta_inversor_tienda_fkey'
                  AND pg_get_constraintdef(oid) LIKE '%id_inversor, id_tienda%'
                  AND pg_get_constraintdef(oid) LIKE '%fdi_dat_inversor%'
           ) THEN 'presente' ELSE 'ausente' END,
           EXISTS (
               SELECT 1 FROM pg_constraint
                WHERE conrelid = 'public.fdi_dat_cuenta'::regclass
                  AND conname = 'fdi_dat_cuenta_inversor_tienda_fkey'
                  AND pg_get_constraintdef(oid) LIKE '%id_inversor, id_tienda%'
           )

    UNION ALL
    SELECT 5,
           'UNIQUE (id_inversor, nombre)',
           'presente',
           CASE WHEN EXISTS (
               SELECT 1 FROM pg_constraint
                WHERE conrelid = 'public.fdi_dat_cuenta'::regclass
                  AND conname = 'fdi_dat_cuenta_inversor_nombre_key'
           ) THEN 'presente' ELSE 'ausente' END,
           EXISTS (
               SELECT 1 FROM pg_constraint
                WHERE conrelid = 'public.fdi_dat_cuenta'::regclass
                  AND conname = 'fdi_dat_cuenta_inversor_nombre_key'
                  AND pg_get_constraintdef(oid) LIKE '%id_inversor, nombre%'
           )

    UNION ALL
    SELECT 6,
           'tipos abono_inversor y retiro',
           'ambos, y gasto sigue',
           (SELECT pg_get_constraintdef(oid)
              FROM pg_constraint
             WHERE conrelid = 'public.fdi_dat_movimiento'::regclass
               AND conname = 'fdi_dat_movimiento_tipo_check'),
           EXISTS (
               SELECT 1 FROM pg_constraint
                WHERE conrelid = 'public.fdi_dat_movimiento'::regclass
                  AND conname = 'fdi_dat_movimiento_tipo_check'
                  AND pg_get_constraintdef(oid) LIKE '%abono_inversor%'
                  AND pg_get_constraintdef(oid) LIKE '%retiro%'
                  AND pg_get_constraintdef(oid) LIKE '%gasto%'
                  AND pg_get_constraintdef(oid) LIKE '%pago_compra%'
           )

    UNION ALL
    SELECT 7,
           'retiro exige motivo y descripción',
           'trigger diferible',
           CASE WHEN EXISTS (
               SELECT 1
                 FROM pg_trigger t
                 JOIN pg_class c ON c.oid = t.tgrelid
                WHERE c.relname = 'fdi_dat_movimiento'
                  AND t.tgname = 'trg_fdi_retiro_texto'
                  AND t.tgdeferrable
                  AND NOT t.tginitdeferred
           ) THEN 'trigger diferible' ELSE 'ausente' END,
           EXISTS (
               SELECT 1
                 FROM pg_trigger t
                 JOIN pg_class c ON c.oid = t.tgrelid
                WHERE c.relname = 'fdi_dat_movimiento'
                  AND t.tgname = 'trg_fdi_retiro_texto'
                  AND t.tgdeferrable
                  AND NOT t.tginitdeferred
           )
           AND position(
               'motivo' in pg_get_functiondef('public.fn_fdi_retiro_exige_texto()'::regprocedure)
           ) > 0
           AND position(
               'descripcion' in pg_get_functiondef('public.fn_fdi_retiro_exige_texto()'::regprocedure)
           ) > 0

    UNION ALL
    SELECT 8,
           'fn_fdi_extraer es del dueño',
           'security definer + SOLO_DUENO + retiro',
           CASE WHEN to_regprocedure('public.fn_fdi_extraer(bigint,bigint,smallint,text,numeric,text,text,uuid)') IS NULL
                THEN 'ausente' ELSE 'presente' END,
           EXISTS (
               SELECT 1
                 FROM pg_proc p
                 JOIN pg_namespace n ON n.oid = p.pronamespace
                WHERE n.nspname = 'public'
                  AND p.proname = 'fn_fdi_extraer'
                  AND p.prosecdef
                  AND position('fn_user_is_dueno' in pg_get_functiondef(p.oid)) > 0
                  AND position('SOLO_DUENO' in pg_get_functiondef(p.oid)) > 0
                  AND position('''retiro''' in pg_get_functiondef(p.oid)) > 0
                  AND position('p_motivo' in pg_get_functiondef(p.oid)) > 0
                  AND position('p_descripcion' in pg_get_functiondef(p.oid)) > 0
           )

    UNION ALL
    SELECT 9,
           'ninguna función lee el concepto',
           '0',
           (SELECT count(*)::text
              FROM pg_proc p
              JOIN pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'public'
               AND p.prokind = 'f'
               AND (
                   position('fdi_dat_concepto' in pg_get_functiondef(p.oid)) > 0
                   OR position('c.id_concepto' in pg_get_functiondef(p.oid)) > 0
               )),
           NOT EXISTS (
               SELECT 1
                 FROM pg_proc p
                 JOIN pg_namespace n ON n.oid = p.pronamespace
                WHERE n.nspname = 'public'
                  AND p.prokind = 'f'
                  AND (
                      position('fdi_dat_concepto' in pg_get_functiondef(p.oid)) > 0
                      OR position('c.id_concepto' in pg_get_functiondef(p.oid)) > 0
                  )
           )

    UNION ALL
    SELECT 10,
           'fn_fdi_movimientos conserva p_id_concepto',
           'argumento presente',
           CASE WHEN position(
                    'p_id_concepto' in pg_get_function_identity_arguments(
                        'public.fn_fdi_movimientos(bigint,date,date,bigint,bigint,smallint,text,character varying,integer)'::regprocedure
                    )) > 0
                THEN 'argumento presente' ELSE 'ausente' END,
           position(
               'p_id_concepto' in pg_get_function_identity_arguments(
                   'public.fn_fdi_movimientos(bigint,date,date,bigint,bigint,smallint,text,character varying,integer)'::regprocedure
               )) > 0

    UNION ALL
    SELECT 11,
           'los saldos leen al inversor',
           'join presente',
           CASE WHEN position(
                    'fdi_dat_inversor' in pg_get_functiondef('public.fn_fdi_saldos(bigint)'::regprocedure)
                ) > 0 THEN 'join presente' ELSE 'ausente' END,
           position(
               'fdi_dat_inversor' in pg_get_functiondef('public.fn_fdi_saldos(bigint)'::regprocedure)
           ) > 0

    UNION ALL
    SELECT 12,
           'RLS de la cuenta sigue',
           'activo',
           CASE WHEN (
               SELECT c.relrowsecurity
                 FROM pg_class c
                 JOIN pg_namespace n ON n.oid = c.relnamespace
                WHERE n.nspname = 'public' AND c.relname = 'fdi_dat_cuenta'
           ) THEN 'activo' ELSE 'apagado' END,
           COALESCE((
               SELECT c.relrowsecurity
                 FROM pg_class c
                 JOIN pg_namespace n ON n.oid = c.relnamespace
                WHERE n.nspname = 'public' AND c.relname = 'fdi_dat_cuenta'
           ), false)

    UNION ALL
    SELECT 13,
           'authenticated puede ejecutar la extracción',
           'grant',
           CASE WHEN has_function_privilege(
                    'authenticated',
                    'public.fn_fdi_extraer(bigint,bigint,smallint,text,numeric,text,text,uuid)',
                    'EXECUTE')
                THEN 'grant' ELSE 'sin grant' END,
           has_function_privilege(
               'authenticated',
               'public.fn_fdi_extraer(bigint,bigint,smallint,text,numeric,text,text,uuid)',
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
        RAISE EXCEPTION E'verify fase 1\n%', v_detalle;
    END IF;
END;
$verify$;

SELECT n, chequeo, esperado, actual, ok
  FROM _fdi_d14_verify
 ORDER BY n;
