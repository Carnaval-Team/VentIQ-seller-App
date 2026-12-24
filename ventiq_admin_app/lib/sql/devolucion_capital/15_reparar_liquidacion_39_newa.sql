-- ============================================================================
-- 15_reparar_liquidacion_39_newa.sql — SOLO newa (tienda 44)
--
-- La liquidación 39 se creó antes de 14_capital_ajustes_y_costo_recepcion.sql
-- y devolvió 2.00 USD/u en vez de 2.2357 USD/u por las 200 u vendidas:
--   - ajuste de compra financiado (2 540 USD): faltan 21.62 USD
--   - costo de recepción de Yoelvis (fuente 18, 3 000 USD): faltan 25.53 USD
--
-- Completa la devolución en la misma cuenta y medio de cada inversor,
-- repartida entre las monedas cobradas con la tasa de la venta (igual que 13):
--   - venta: suma a la fila existente (una por aporte y moneda) y abona la
--     diferencia con un movimiento nuevo.
--   - costo_recepcion: filas nuevas.
--
-- v_aplicar = false → solo calcula y aborta mostrando el resultado.
-- Idempotente: si ya existe el movimiento de corrección, no hace nada.
-- Requiere 13 y 14 aplicados. No se lleva a main: los ids son de newa.
-- ============================================================================

DO $fix$
DECLARE
    v_aplicar   boolean := true;
    v_liq       bigint  := 39;
    v_tienda    bigint;
    v_obs       text    := 'Corrección liquidación 39: capital de ajustes y costo de recepción';
    v_ops       bigint[];
    v_mon       text[];
    v_pesos     numeric[];
    v_tasas     numeric[];
    v_tasa_usd  numeric;
    v_qty       numeric;
    v_r         record;
    v_falta     numeric;
    v_partes    numeric[];
    v_eq        numeric;
    v_monto     numeric;
    v_tasa_ap   numeric;
    v_tasa_conv numeric;
    v_mov       bigint;
    v_dest      record;
    v_log       text := '';
    j           integer;
BEGIN
    SELECT id_tienda INTO v_tienda FROM public.fdi_dat_liquidacion WHERE id = v_liq;
    IF v_tienda IS DISTINCT FROM 44 THEN
        RAISE EXCEPTION 'La liquidación % no es de la tienda 44 (¿entorno equivocado?)', v_liq;
    END IF;

    IF EXISTS (SELECT 1 FROM public.fdi_dat_movimiento m
                WHERE m.id_liquidacion = v_liq AND m.observacion = v_obs) THEN
        RAISE NOTICE 'Liquidación % ya corregida', v_liq;
        RETURN;
    END IF;

    SELECT array_agg(lo.id_operacion_venta) INTO v_ops
      FROM public.fdi_dat_liquidacion_orden lo WHERE lo.id_liquidacion = v_liq;

    SELECT array_agg(d.moneda ORDER BY d.total_cup DESC, d.moneda),
           array_agg(d.peso ORDER BY d.total_cup DESC, d.moneda),
           array_agg(d.tasa_a_cup ORDER BY d.total_cup DESC, d.moneda),
           max(d.tasa_usd_venta)
      INTO v_mon, v_pesos, v_tasas, v_tasa_usd
      FROM public._fdi_distribucion_monedas_venta(v_ops) d;

    ALTER TABLE public.fdi_dat_inversor_devolucion DISABLE TRIGGER trg_fdi_devolucion_guardar;

    -- 1. Capital de aportes (incluye ahora el ajuste de compra financiado).
    FOR v_r IN
        SELECT al.id_aporte, al.id_pago, al.id_inversor, al.id_compra_linea, al.moneda AS moneda_aporte,
               max(d.cantidad) AS qty,
               round(max(d.cantidad) * al.aporte_linea / al.cantidad_linea, 2)
                 - sum(COALESCE(d.monto_equivalente_aporte, d.monto)) AS falta
          FROM public.fdi_dat_inversor_devolucion d
          JOIN public.fdi_v_aporte_linea al
            ON al.id_compra_linea = d.id_compra_linea
           AND al.id_aporte IS NOT DISTINCT FROM d.id_aporte
           AND al.id_pago IS NOT DISTINCT FROM d.id_pago
         WHERE d.id_liquidacion = v_liq AND d.tipo_origen = 'venta'
         GROUP BY al.id_aporte, al.id_pago, al.id_inversor, al.id_compra_linea, al.moneda,
                  al.aporte_linea, al.cantidad_linea
    LOOP
        v_falta := round(v_r.falta, 2);
        IF v_falta <= 0 THEN CONTINUE; END IF;

        SELECT array_agg(round(v_falta * v_pesos[k], 2) ORDER BY k) INTO v_partes
          FROM generate_subscripts(v_mon, 1) k;
        v_partes := public.fn_fdi_aplicar_remanente(v_partes, v_falta, 1);
        v_tasa_ap := public._fdi_tasa_a_cup(v_r.moneda_aporte, v_tasa_usd);

        FOR j IN 1 .. cardinality(v_mon) LOOP
            v_eq := v_partes[j];
            IF v_eq <= 0 THEN CONTINUE; END IF;
            v_tasa_conv := CASE WHEN v_mon[j] = v_r.moneda_aporte THEN 1
                                ELSE v_tasa_ap / NULLIF(v_tasas[j], 0) END;
            v_monto := round(v_eq * v_tasa_conv, 2);

            SELECT d.id, d.destino, d.id_cuenta, d.id_medio_pago INTO v_dest
              FROM public.fdi_dat_inversor_devolucion d
             WHERE d.id_liquidacion = v_liq AND d.tipo_origen = 'venta'
               AND d.id_compra_linea = v_r.id_compra_linea
               AND d.id_aporte IS NOT DISTINCT FROM v_r.id_aporte
               AND d.id_pago IS NOT DISTINCT FROM v_r.id_pago
               AND d.moneda = v_mon[j];
            IF v_dest.id IS NULL THEN
                RAISE EXCEPTION 'Falta la fila % del aporte % para completar', v_mon[j], v_r.id_aporte;
            END IF;

            UPDATE public.fdi_dat_inversor_devolucion
               SET monto = monto + v_monto,
                   monto_equivalente_aporte = COALESCE(monto_equivalente_aporte, 0) + v_eq
             WHERE id = v_dest.id;

            IF v_dest.destino = 'cuenta' THEN
                v_mov := public._fdi_aplicar_movimiento(
                    v_tienda, v_dest.id_cuenta, v_dest.id_medio_pago, v_mon[j],
                    v_monto, 'devolucion_capital',
                    p_id_liquidacion := v_liq, p_observacion := v_obs);
            END IF;
            v_log := v_log || format(E'\naporte %s inv %s: +%s %s (eq %s %s)',
                         v_r.id_aporte, v_r.id_inversor, v_monto, v_mon[j], v_eq, v_r.moneda_aporte);
        END LOOP;
    END LOOP;

    -- 2. Costos de recepción (no se devolvían en la liquidación general).
    SELECT max(d.cantidad) INTO v_qty
      FROM public.fdi_dat_inversor_devolucion d WHERE d.id_liquidacion = v_liq;

    FOR v_r IN
        SELECT p.id_fuente, p.id_inversor, p.inversor, p.id_compra_linea,
               COALESCE(c.moneda_total, p.moneda) AS moneda_ref, p.pendiente,
               (SELECT sum(rl.cantidad_recibida) FROM public.fdi_dat_compra_recepcion_linea rl
                 WHERE rl.id_compra_linea = p.id_compra_linea) AS recibida
          FROM public.fdi_v_recepcion_costo_pendiente p
          JOIN public.fdi_dat_compra_linea cl ON cl.id = p.id_compra_linea
          JOIN public.fdi_dat_compra c ON c.id = cl.id_compra
         WHERE p.id_compra_linea IN (SELECT DISTINCT d.id_compra_linea
                                       FROM public.fdi_dat_inversor_devolucion d
                                      WHERE d.id_liquidacion = v_liq)
           AND p.pendiente > 0
    LOOP
        v_falta := LEAST(v_r.pendiente, round(v_qty / v_r.recibida * v_r.pendiente, 2));
        IF v_falta <= 0 THEN CONTINUE; END IF;

        SELECT array_agg(round(v_falta * v_pesos[k], 2) ORDER BY k) INTO v_partes
          FROM generate_subscripts(v_mon, 1) k;
        v_partes := public.fn_fdi_aplicar_remanente(v_partes, v_falta, 1);
        v_tasa_ap := public._fdi_tasa_a_cup(v_r.moneda_ref, v_tasa_usd);

        -- Mismo destino que su capital de venta en esta liquidación.
        SELECT d.destino, d.id_cuenta, d.id_medio_pago, d.nombre_snapshot INTO v_dest
          FROM public.fdi_dat_inversor_devolucion d
         WHERE d.id_liquidacion = v_liq AND d.id_inversor = v_r.id_inversor
         ORDER BY d.id LIMIT 1;

        FOR j IN 1 .. cardinality(v_mon) LOOP
            v_eq := v_partes[j];
            IF v_eq <= 0 THEN CONTINUE; END IF;
            v_tasa_conv := CASE WHEN v_mon[j] = v_r.moneda_ref THEN 1
                                ELSE v_tasa_ap / NULLIF(v_tasas[j], 0) END;
            v_monto := round(v_eq * v_tasa_conv, 2);

            v_mov := NULL;
            IF COALESCE(v_dest.destino, 'efectivo') = 'cuenta' THEN
                v_mov := public._fdi_aplicar_movimiento(
                    v_tienda, v_dest.id_cuenta, v_dest.id_medio_pago, v_mon[j],
                    v_monto, 'devolucion_capital',
                    p_id_liquidacion := v_liq, p_observacion := v_obs);
            END IF;

            INSERT INTO public.fdi_dat_inversor_devolucion (
                id_tienda, id_liquidacion, id_inversor, id_aporte, id_pago,
                id_recepcion_costo_fuente, id_compra_linea, isotanque, moneda, monto,
                cantidad, tipo_origen, destino, id_cuenta, id_medio_pago, id_movimiento,
                pagado_at, nombre_snapshot, monto_equivalente_aporte, tasa_venta
            ) VALUES (
                v_tienda, v_liq, v_r.id_inversor, NULL, NULL,
                v_r.id_fuente, v_r.id_compra_linea, NULL, v_mon[j], v_monto,
                v_qty, 'costo_recepcion',
                CASE WHEN v_mov IS NULL THEN 'efectivo' ELSE 'cuenta' END,
                CASE WHEN v_mov IS NULL THEN NULL ELSE v_dest.id_cuenta END,
                CASE WHEN v_mov IS NULL THEN NULL ELSE v_dest.id_medio_pago END,
                v_mov,
                CASE WHEN v_mov IS NULL THEN NULL ELSE now() END,
                COALESCE(v_r.inversor, v_dest.nombre_snapshot, 'Inversor'),
                v_eq, round(v_tasa_conv, 6)
            );
            v_log := v_log || format(E'\ncosto rx %s inv %s: +%s %s (eq %s %s)',
                         v_r.id_fuente, v_r.id_inversor, v_monto, v_mon[j], v_eq, v_r.moneda_ref);
        END LOOP;
    END LOOP;

    ALTER TABLE public.fdi_dat_inversor_devolucion ENABLE TRIGGER trg_fdi_devolucion_guardar;

    IF NOT v_aplicar THEN
        RAISE EXCEPTION 'SIMULACIÓN (sin cambios):%', v_log;
    END IF;
    RAISE NOTICE 'Liquidación % corregida:%', v_liq, v_log;
END;
$fix$;
