-- ============================================================================
-- 04_acciones_rollback.sql — deshace SOLO la fase 6 (acciones del isotanque)
--
-- Plan: docs/planes/combustibles/PLAN.md · Fase 6.
-- Requiere que 04_acciones.sql esté aplicado. NO toca el esquema de la fase 2
-- (tablas, RLS, motivo «Merma», fn_combustible_normalizar/resumen/fifo/detalle)
-- ni la compra (03). Deja intactas las filas del sub-libro ya escritas: si se
-- quiere volver atrás de verdad, exporte antes las filas de
-- `fdi_dat_combustible_movimiento` con tipo inicial/merma/recepcion de esta
-- entrega.
-- ============================================================================

BEGIN;

-- 1) Permisos y funciones de acción
REVOKE ALL ON FUNCTION public.fn_combustible_recibir_mas(bigint,bigint,text,numeric,numeric,bigint,text,uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_combustible_registrar_merma(bigint,bigint,text,numeric,text,bigint,text,uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_combustible_asignar_inicial(bigint,bigint,text,numeric,text) FROM PUBLIC, anon, authenticated, service_role;

DROP FUNCTION IF EXISTS public.fn_combustible_recibir_mas(bigint,bigint,text,numeric,numeric,bigint,text,uuid);
DROP FUNCTION IF EXISTS public.fn_combustible_registrar_merma(bigint,bigint,text,numeric,text,bigint,text,uuid);
DROP FUNCTION IF EXISTS public.fn_combustible_asignar_inicial(bigint,bigint,text,numeric,text);

-- 2) Índice único de la existencia inicial (creado en 04)
DROP INDEX IF EXISTS public.uq_combustible_mov_inicial;

NOTIFY pgrst, 'reload schema';

COMMIT;