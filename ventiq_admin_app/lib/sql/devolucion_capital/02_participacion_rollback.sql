-- ============================================================================
-- 02_participacion_rollback.sql — deshace 02_participacion.sql
-- Solo objetos de esta fase. No borra compras, aportes ni ventas.
-- ============================================================================

BEGIN;

DROP FUNCTION IF EXISTS public.fn_fdi_participacion_producto(bigint, bigint);
DROP VIEW IF EXISTS public.fdi_v_aporte_linea;
DROP FUNCTION IF EXISTS public.fn_fdi_aplicar_remanente(numeric[], numeric, integer);

DO $rb$
BEGIN
    IF to_regclass('public.fdi_v_aporte_linea') IS NOT NULL THEN
        RAISE EXCEPTION 'La vista fdi_v_aporte_linea sigue presente';
    END IF;
    IF to_regprocedure('public.fn_fdi_participacion_producto(bigint,bigint)') IS NOT NULL THEN
        RAISE EXCEPTION 'fn_fdi_participacion_producto sigue presente';
    END IF;
END;
$rb$;

COMMIT;
