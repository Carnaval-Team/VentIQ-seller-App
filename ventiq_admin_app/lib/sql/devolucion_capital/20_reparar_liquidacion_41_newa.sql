-- =============================================================================
-- 20 · Reparar la liquidación 41 de newa a enteros (L12) — SOLO NEWA
-- =============================================================================
-- Creada con el trigger de centavos: 105 484.99 CUP y 124.09 USD por inversor
-- (+0.03 de remanente a Yoelvis). Lo pedido era 316 455.00 CUP y 372.30 USD.
-- Con enteros: 105 485 CUP cada uno (remanente 0) y 124 USD cada uno
-- (remanente 0.30 al de mayor %, desempate por id_inversor, igual que 04).
-- Nada estaba pagado; aborta si algo cambió.
-- =============================================================================

DO $$
DECLARE
    v_det    record;
    v_pedida numeric;
    v_n      integer;
    v_cada   numeric;
    v_top    bigint;
BEGIN
    IF EXISTS (
        SELECT 1
          FROM public.fdi_dat_inversor_reparto r
          JOIN public.fdi_dat_liquidacion_detalle d ON d.id = r.id_detalle
         WHERE d.id_liquidacion = 41
           AND (r.pagado_at IS NOT NULL OR r.remanente_pagado OR r.destino <> 'efectivo')
    ) THEN
        RAISE EXCEPTION 'La liquidación 41 ya tiene repartos pagados o abonados: no se toca';
    END IF;

    FOR v_det IN
        SELECT d.id, d.moneda, d.monto_ganancia_retirada
          FROM public.fdi_dat_liquidacion_detalle d
         WHERE d.id_liquidacion = 41
    LOOP
        SELECT d.monto_ganancia_retirada + COALESCE(sum(r.remanente), 0), count(*)
          INTO v_pedida, v_n
          FROM public.fdi_dat_liquidacion_detalle d
          JOIN public.fdi_dat_inversor_reparto r ON r.id_detalle = d.id
         WHERE d.id = v_det.id
         GROUP BY d.monto_ganancia_retirada;

        IF v_n IS NULL OR v_n = 0 THEN
            CONTINUE;
        END IF;

        v_cada := trunc(v_pedida / v_n);

        SELECT r.id INTO v_top
          FROM public.fdi_dat_inversor_reparto r
         WHERE r.id_detalle = v_det.id
         ORDER BY r.porcentaje_snapshot DESC, r.id_inversor
         LIMIT 1;

        UPDATE public.fdi_dat_inversor_reparto r
           SET monto = v_cada,
               remanente = CASE WHEN r.id = v_top
                                THEN round(v_pedida - v_cada * v_n, 2)
                                ELSE 0 END
         WHERE r.id_detalle = v_det.id;

        UPDATE public.fdi_dat_liquidacion_detalle
           SET monto_ganancia_retirada = v_cada * v_n
         WHERE id = v_det.id;

        RAISE NOTICE 'Detalle % (%): pedida %, % por inversor, remanente %',
            v_det.id, v_det.moneda, v_pedida, v_cada, round(v_pedida - v_cada * v_n, 2);
    END LOOP;

    -- Sin tasa de validación el equivalente solo suma CUP (igual que la RPC).
    UPDATE public.fdi_dat_liquidacion l
       SET ganancia_retirada_equivalente = (
               SELECT COALESCE(sum(d.monto_ganancia_retirada), 0)
                 FROM public.fdi_dat_liquidacion_detalle d
                WHERE d.id_liquidacion = l.id AND d.moneda = 'CUP')
     WHERE l.id = 41 AND l.tasa_validacion IS NULL;
END $$;
