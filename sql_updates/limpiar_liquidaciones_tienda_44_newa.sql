-- ============================================================================
-- Limpia TODAS las liquidaciones FDI de tienda 44 (newa) para reliquidar.
-- Conserva inversores, cuentas y aportes. Solo newa / tienda 44.
-- ============================================================================

BEGIN;

DO $limpiar$
DECLARE
    v_tienda bigint := 44;
    v_ids bigint[];
    v_n int;
BEGIN
    IF (SELECT count(*) FROM public.app_dat_tienda) > 50 THEN
        RAISE EXCEPTION 'Esto parece producción (% tiendas). Abortado.',
            (SELECT count(*) FROM public.app_dat_tienda);
    END IF;

    SELECT coalesce(array_agg(id ORDER BY id), ARRAY[]::bigint[])
      INTO v_ids
      FROM public.fdi_dat_liquidacion
     WHERE id_tienda = v_tienda;

    IF coalesce(array_length(v_ids, 1), 0) = 0 THEN
        -- Sin liquidaciones: solo forzar saldos a cero.
        UPDATE public.fdi_dat_saldo s
           SET saldo = 0, updated_at = now()
          FROM public.fdi_dat_cuenta c
         WHERE c.id = s.id_cuenta AND s.id_tienda = v_tienda;
        RETURN;
    END IF;

    -- Restar de saldos lo que esas liquidaciones metieron.
    UPDATE public.fdi_dat_saldo s
       SET saldo = round(s.saldo - x.monto, 2),
           updated_at = now()
      FROM (
        SELECT id_cuenta, id_medio_pago, upper(btrim(moneda)) AS moneda, sum(monto) AS monto
          FROM public.fdi_dat_movimiento
         WHERE id_liquidacion = ANY (v_ids)
           AND id_tienda = v_tienda
         GROUP BY id_cuenta, id_medio_pago, upper(btrim(moneda))
      ) x
     WHERE s.id_cuenta = x.id_cuenta
       AND s.id_medio_pago = x.id_medio_pago
       AND s.moneda = x.moneda
       AND s.id_tienda = v_tienda;

    -- Borrar repartos/devoluciones antes que movimientos (FK id_movimiento).
    DELETE FROM public.fdi_dat_inversor_reparto r
     USING public.fdi_dat_liquidacion_detalle d
     WHERE d.id = r.id_detalle
       AND d.id_liquidacion = ANY (v_ids);

    DELETE FROM public.fdi_dat_inversor_devolucion
     WHERE id_liquidacion = ANY (v_ids);

    DELETE FROM public.fdi_dat_movimiento
     WHERE id_liquidacion = ANY (v_ids)
       AND id_tienda = v_tienda;

    DELETE FROM public.fdi_dat_liquidacion
     WHERE id = ANY (v_ids)
       AND id_tienda = v_tienda;

    UPDATE public.fdi_dat_saldo s
       SET saldo = 0, updated_at = now()
      FROM public.fdi_dat_cuenta c
     WHERE c.id = s.id_cuenta
       AND s.id_tienda = v_tienda;

    SELECT count(*) INTO v_n FROM public.fdi_dat_liquidacion WHERE id_tienda = v_tienda;
    IF v_n > 0 THEN
        RAISE EXCEPTION 'Aún hay % liquidaciones en la tienda %', v_n, v_tienda;
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.fdi_dat_movimiento m
         WHERE m.id_tienda = v_tienda AND m.id_liquidacion = ANY (v_ids)
    ) THEN
        RAISE EXCEPTION 'Quedaron movimientos de liquidaciones borradas';
    END IF;
END;
$limpiar$;

COMMIT;
