-- Rollback de 07_registrar_costo_fuente.sql
DROP FUNCTION IF EXISTS public.fn_fdi_registrar_recepcion_costo_fuentes(
    bigint, bigint, bigint, bigint[], text, numeric
);
