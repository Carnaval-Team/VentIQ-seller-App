-- ============================================================================
-- 02_funciones_rollback.sql — deshace 02_funciones.sql
--
-- Las tres funciones son de LECTURA y no tienen datos propios: se eliminan.
-- No toca el sub-libro ni la compra.
-- ORDEN DE ROLLBACK: 03 → 02 → 01.
-- ============================================================================

BEGIN;

DROP FUNCTION IF EXISTS public.fn_combustible_detalle(bigint, bigint, text, date, date);
DROP FUNCTION IF EXISTS public.fn_combustible_resumen(bigint, date, date);
DROP FUNCTION IF EXISTS public.fn_combustible_asignacion_fifo(bigint, bigint, date, date);

NOTIFY pgrst, 'reload schema';

COMMIT;