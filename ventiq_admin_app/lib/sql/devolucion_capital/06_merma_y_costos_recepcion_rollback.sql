-- Rollback de 06_merma_y_costos_recepcion.sql
BEGIN;

DROP TRIGGER IF EXISTS trg_fdi_recepcion_costo_fuente_guardar
    ON public.fdi_dat_recepcion_costo_fuente;
DROP FUNCTION IF EXISTS public.fn_fdi_recepcion_costo_fuente_guardar();
DROP TABLE IF EXISTS public.fdi_dat_recepcion_costo_fuente;

DROP INDEX IF EXISTS public.uq_fdi_devolucion_aporte_origen;
DROP INDEX IF EXISTS public.uq_fdi_devolucion_pago_origen;

CREATE UNIQUE INDEX IF NOT EXISTS uq_fdi_devolucion_aporte
    ON public.fdi_dat_inversor_devolucion (id_liquidacion, id_compra_linea, id_aporte)
    WHERE id_aporte IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_fdi_devolucion_pago
    ON public.fdi_dat_inversor_devolucion (id_liquidacion, id_compra_linea, id_pago)
    WHERE id_pago IS NOT NULL;

ALTER TABLE public.fdi_dat_inversor_devolucion
    DROP CONSTRAINT IF EXISTS fdi_devolucion_tipo_origen_check;
ALTER TABLE public.fdi_dat_inversor_devolucion
    DROP COLUMN IF EXISTS tipo_origen;

COMMIT;
