-- ============================================================================
-- 11_credito_aportes_inversores_rollback.sql
-- Revierte 11: quita credito_proveedor y restaura usar_credito / aportes de 05+07.
-- No reescribe pagar/anular enteros: solo quita los enganches de 11 si siguen.
-- Preferir restaurar desde backup de newa si el cuerpo divergió.
-- ============================================================================

BEGIN;

DROP FUNCTION IF EXISTS public._fdi_compra_aportar_credito(bigint, numeric);

ALTER TABLE public.fdi_dat_compra_aporte
    DROP CONSTRAINT IF EXISTS fdi_dat_compra_aporte_naturaleza_check;
ALTER TABLE public.fdi_dat_compra_aporte
    ADD CONSTRAINT fdi_dat_compra_aporte_naturaleza_check
    CHECK (naturaleza IN ('anticipo', 'pasivo', 'capital'));

-- Los cuerpos de usar_credito / aportes / pagar / anular se restauran
-- reaplicando 05 + 07 (+ parches posteriores). Este rollback solo limpia
-- el helper y el check; no deja la BD en un estado intermedio usable sin
-- reaplicar esas migraciones.

COMMIT;
