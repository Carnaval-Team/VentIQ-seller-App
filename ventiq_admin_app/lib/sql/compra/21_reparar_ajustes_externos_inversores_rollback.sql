-- ============================================================================
-- 21_reparar_ajustes_externos_inversores_rollback.sql — reversa de la
-- reparación de datos
--
-- Qué deshace: devuelve a `externo` la clasificación de los ajustes que 21 pasó
-- a `fondo`, sólo en las compras que 21 marcó en el historial y que siguen en
-- `creada`. Vuelve a recalcular cada compra (el total financiado baja otra vez).
--
-- Qué NO puede deshacer, y por qué:
--   · el estado `pagada` de las compras reparadas: 21 las devolvió a `creada`
--     porque con el total incompleto no estaban realmente cubiertas;
--   · las filas de pago espejo (`origen = 'aporte'`) que 21 borró: se regeneran
--     al pagar de nuevo con `fn_fdi_compra_pagar`, y volver a crearlas aquí
--     inventaría pagos.
--
-- Idempotente: si ya no hay nada marcado, no hace nada.
-- ============================================================================

BEGIN;

DO $$
DECLARE
    v_c record;
    v_n integer;
    v_total integer := 0;
BEGIN
    FOR v_c IN
        SELECT DISTINCT c.id
          FROM public.fdi_dat_compra c
          JOIN public.fdi_hist_estado_compra h ON h.id_compra = c.id
         WHERE c.modo_liquidacion = 'inversores'
           AND c.estado = 'creada'
           AND h.motivo LIKE 'Reparacion: los costos adicionales%'
           AND EXISTS (
                 SELECT 1 FROM public.fdi_dat_compra_ajuste a
                  WHERE a.id_compra = c.id
                    AND a.origen_pago = 'fondo'
                    AND a.afecta_inventario IS TRUE)
         ORDER BY c.id
    LOOP
        UPDATE public.fdi_dat_compra_ajuste
           SET origen_pago = 'externo'
         WHERE id_compra = v_c.id
           AND origen_pago = 'fondo'
           AND afecta_inventario IS TRUE;
        GET DIAGNOSTICS v_n = ROW_COUNT;
        v_total := v_total + v_n;

        PERFORM public.fn_fdi_compra_recalcular(v_c.id);
        RAISE NOTICE 'rollback 21: compra #% (% ajuste(s) devueltos a externo)', v_c.id, v_n;
    END LOOP;

    RAISE NOTICE 'rollback 21: % ajuste(s) devueltos a externo', v_total;
END;
$$;

COMMIT;
