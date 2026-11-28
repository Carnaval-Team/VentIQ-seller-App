-- ============================================================================
-- 01_esquema_rollback.sql — deshace 01_esquema.sql
--
-- Elimina SOLO lo creado por esta fase: las dos tablas del sub-libro, el
-- normalizador y la columna `isotanque`.
--
-- La semilla del motivo «Merma» solo se borra si sigue sin usarse (ninguna
-- extracción la referencia); si la fase 6 ya la usó, se queda.
--
-- ORDEN DE ROLLBACK: 03 → 02 → 01 (el detalle nuevo lee `l.isotanque`).
-- ADVERTENCIA: borrar las tablas destruye el sub-libro de combustible. Si hay
-- recepciones registradas, se pierden sus filas de tanque (el stock real, en
-- app_dat_inventario_productos, NO se toca).
-- ============================================================================

BEGIN;

DROP TABLE IF EXISTS public.fdi_dat_combustible_venta;
DROP TABLE IF EXISTS public.fdi_dat_combustible_movimiento;

DROP FUNCTION IF EXISTS public.fn_combustible_normalizar(text);

ALTER TABLE public.fdi_dat_compra_linea
    DROP COLUMN IF EXISTS isotanque;

DELETE FROM public.app_nom_motivo_extraccion m
 WHERE lower(btrim(m.denominacion)) = 'merma'
   AND NOT EXISTS (
       SELECT 1 FROM public.app_dat_operacion_extraccion oe
        WHERE oe.id_motivo_operacion = m.id
   );

DO $$
BEGIN
    IF to_regclass('public.fdi_dat_combustible_movimiento') IS NOT NULL THEN
        RAISE EXCEPTION 'El rollback no eliminó fdi_dat_combustible_movimiento';
    END IF;
    IF to_regclass('public.fdi_dat_combustible_venta') IS NOT NULL THEN
        RAISE EXCEPTION 'El rollback no eliminó fdi_dat_combustible_venta';
    END IF;
    IF EXISTS (SELECT 1 FROM information_schema.columns
                WHERE table_schema = 'public' AND table_name = 'fdi_dat_compra_linea'
                  AND column_name = 'isotanque') THEN
        RAISE EXCEPTION 'El rollback no eliminó fdi_dat_compra_linea.isotanque';
    END IF;
END;
$$;

NOTIFY pgrst, 'reload schema';

COMMIT;