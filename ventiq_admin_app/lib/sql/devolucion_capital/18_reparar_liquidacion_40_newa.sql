-- ============================================================================
-- 18_reparar_liquidacion_40_newa.sql — SOLO newa (tienda 44)
--
-- La liquidación 40 se creó antes del 17: la ganancia de cada moneda salió del
-- reporte (precio promedio) y capital + ganancia superó lo vendido en
-- 21 572.97 CUP y 25.37 USD. La ganancia está pendiente de pago en efectivo.
--
-- Ganancia correcta por moneda = vendido − capital devuelto. Se reparte a
-- partes iguales (como se creó), truncando a centavos; el sobrante va al
-- remanente de quien ya lo tenía.
--
-- v_aplicar = false → solo calcula y aborta mostrando el resultado.
-- Se niega si hay algo pagado, ganancia al fondo o destino a cuenta.
-- ============================================================================

DO $fix$
DECLARE
    v_aplicar  boolean := true;
    v_liq      bigint  := 40;
    v_det      record;
    v_capital  numeric;
    v_ganancia numeric;
    v_n        integer;
    v_parte    numeric;
    v_rem      numeric;
    v_log      text := '';
BEGIN
    IF (SELECT id_tienda FROM public.fdi_dat_liquidacion WHERE id = v_liq) IS DISTINCT FROM 44 THEN
        RAISE EXCEPTION 'La liquidación % no es de la tienda 44 (¿entorno equivocado?)', v_liq;
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.fdi_dat_inversor_reparto r
          JOIN public.fdi_dat_liquidacion_detalle d ON d.id = r.id_detalle
         WHERE d.id_liquidacion = v_liq
           AND (r.pagado_at IS NOT NULL OR r.destino <> 'efectivo' OR r.remanente_pagado)
    ) OR EXISTS (
        SELECT 1 FROM public.fdi_dat_movimiento m
         WHERE m.id_liquidacion = v_liq AND m.tipo = 'reparto_ganancia'
    ) THEN
        RAISE EXCEPTION 'La liquidación % tiene ganancia pagada, a cuenta o al fondo: corregir a mano', v_liq;
    END IF;

    FOR v_det IN
        SELECT d.id, d.moneda, d.monto_vendido, d.monto_ganancia_retirada
          FROM public.fdi_dat_liquidacion_detalle d
         WHERE d.id_liquidacion = v_liq
    LOOP
        SELECT COALESCE(sum(iv.monto), 0) INTO v_capital
          FROM public.fdi_dat_inversor_devolucion iv
         WHERE iv.id_liquidacion = v_liq AND iv.moneda = v_det.moneda;

        v_ganancia := GREATEST(round(v_det.monto_vendido - v_capital, 2), 0);
        IF v_ganancia >= v_det.monto_ganancia_retirada THEN
            v_log := v_log || format(E'\n%s: ya cuadra (ganancia %s)', v_det.moneda, v_det.monto_ganancia_retirada);
            CONTINUE;
        END IF;

        SELECT count(*) INTO v_n FROM public.fdi_dat_inversor_reparto r WHERE r.id_detalle = v_det.id;
        IF v_n = 0 THEN CONTINUE; END IF;

        v_parte := trunc(v_ganancia * 100 / v_n) / 100;
        v_rem := round(v_ganancia - v_parte * v_n, 2);

        UPDATE public.fdi_dat_inversor_reparto r
           SET monto = v_parte,
               remanente = CASE WHEN r.id = (SELECT r2.id FROM public.fdi_dat_inversor_reparto r2
                                              WHERE r2.id_detalle = v_det.id
                                              ORDER BY r2.remanente DESC, r2.id LIMIT 1)
                                THEN v_rem ELSE 0 END
         WHERE r.id_detalle = v_det.id;

        UPDATE public.fdi_dat_liquidacion_detalle
           SET monto_ganancia_retirada = v_ganancia
         WHERE id = v_det.id;

        v_log := v_log || format(E'\n%s: vendido %s − capital %s = ganancia %s (antes %s) → %s × %s c/u, remanente %s',
                     v_det.moneda, v_det.monto_vendido, v_capital, v_ganancia,
                     v_det.monto_ganancia_retirada, v_n, v_parte, v_rem);
    END LOOP;

    UPDATE public.fdi_dat_liquidacion l
       SET ganancia_retirada_equivalente = COALESCE((
               SELECT sum(d.monto_ganancia_retirada) FROM public.fdi_dat_liquidacion_detalle d
                WHERE d.id_liquidacion = v_liq AND d.moneda = 'CUP'), 0)
     WHERE l.id = v_liq;

    IF NOT v_aplicar THEN
        RAISE EXCEPTION 'SIMULACIÓN (sin cambios):%', v_log;
    END IF;
    RAISE NOTICE 'Liquidación % corregida:%', v_liq, v_log;
END;
$fix$;
