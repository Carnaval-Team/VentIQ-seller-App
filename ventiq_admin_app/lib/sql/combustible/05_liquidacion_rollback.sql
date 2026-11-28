-- ============================================================================
-- 05_liquidacion_rollback.sql — deshace SOLO la fase 7 (liquidación por isotanque)
--
-- Plan: docs/planes/combustibles/PLAN.md · Fase 7.
-- Requiere que 05_liquidacion.sql esté aplicado. NO toca:
--   · el esquema de la fase 2 (ledger, asignación de venta, motivo «Merma»,
--     fn_combustible_normalizar/resumen/fifo/detalle),
--   · las acciones de la fase 6 (04_acciones.sql),
--   · la compra (03_compra.sql),
--   · `fn_fdi_crear_liquidacion` (11 parámetros) ni el motor FDI.
--
-- IMPORTANTE: este rollback NO borra datos de liquidación. Las liquidaciones ya
-- creadas siguen en `fdi_dat_liquidacion` / `_detalle` / `_orden` y las ventas
-- ya congeladas siguen en `fdi_dat_combustible_venta.id_liquidacion` (que es la
-- garantía del no-solape). Se pierde el alcance (producto/isotanque) que daba la
-- tabla satélite: exporte antes `fdi_dat_liquidacion_combustible` si necesita
-- reconstruirlo. Si se quiere volver atrás de verdad, es un borrado de datos
-- deliberado y fuera del alcance de este archivo.
-- ============================================================================

BEGIN;

-- 1) Permisos y funciones de la fase 7
REVOKE ALL ON FUNCTION public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public._fdi_combustible_ventas_elegibles(bigint,bigint,text,date,date,text) FROM PUBLIC, anon, authenticated, service_role;

DROP FUNCTION IF EXISTS public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean);
DROP FUNCTION IF EXISTS public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text);
DROP FUNCTION IF EXISTS public._fdi_combustible_ventas_elegibles(bigint,bigint,text,date,date,text);

-- 2) Tabla satélite (el índice y la policy caen con ella)
DROP TABLE IF EXISTS public.fdi_dat_liquidacion_combustible;

NOTIFY pgrst, 'reload schema';

COMMIT;