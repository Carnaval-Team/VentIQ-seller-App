CREATE OR REPLACE FUNCTION public.fn_fdi_aplicar_destino_ganancia(
    p_id_liquidacion bigint,
    p_destinos jsonb
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_tienda bigint;
    v_fila   jsonb;
    v_elem   record;
    v_rep    record;
    v_mon    record;
    v_dest   text;
    v_cuenta bigint;
    v_medio  smallint;
    v_mov    bigint;
    v_visto  bigint[] := ARRAY[]::bigint[];
    v_uid    uuid := auth.uid();
    v_inv    bigint;
    v_saldar boolean;
    v_fondo  record;
BEGIN
    SELECT id_tienda INTO v_tienda
      FROM public.fdi_dat_liquidacion
     WHERE id = p_id_liquidacion
       FOR UPDATE;
    IF v_tienda IS NULL THEN
        RAISE EXCEPTION 'Liquidación % no encontrada', p_id_liquidacion USING ERRCODE = 'P0002';
    END IF;
    IF p_destinos IS NOT NULL AND jsonb_typeof(p_destinos) <> 'array' THEN
        RAISE EXCEPTION 'destinos_ganancia debe ser una lista' USING ERRCODE = '22023';
    END IF;

    FOR v_elem IN SELECT value FROM jsonb_array_elements(COALESCE(p_destinos, '[]'::jsonb)) LOOP
        v_fila := v_elem.value;
        IF (v_fila->>'id_inversor')::bigint = ANY (v_visto) THEN
            RAISE EXCEPTION 'Destino de ganancia repetido para el inversor %', v_fila->>'id_inversor'
                USING ERRCODE = '22023';
        END IF;
        v_visto := v_visto || (v_fila->>'id_inversor')::bigint;
    END LOOP;

    FOR v_rep IN
        SELECT r.id, r.id_inversor, r.moneda, r.monto, r.remanente, d.id_medio_pago
          FROM public.fdi_dat_inversor_reparto r
          JOIN public.fdi_dat_liquidacion_detalle d ON d.id = r.id_detalle
         WHERE d.id_liquidacion = p_id_liquidacion
           AND r.destino = 'efectivo'
    LOOP
        v_dest := 'efectivo';
        v_cuenta := NULL;
        v_medio := NULL;
        v_saldar := false;
        SELECT COALESCE(e.value->>'destino', 'efectivo'),
               NULLIF(e.value->>'id_cuenta', '')::bigint,
               NULLIF(e.value->>'id_medio_pago', '')::smallint,
               COALESCE(e.value->>'saldar_pendiente', 'false') IN ('true', 't', '1')
          INTO v_dest, v_cuenta, v_medio, v_saldar
          FROM jsonb_array_elements(COALESCE(p_destinos, '[]'::jsonb)) e
         WHERE (e.value->>'id_inversor')::bigint = v_rep.id_inversor
         LIMIT 1;
        v_dest := COALESCE(v_dest, 'efectivo');
        IF v_dest = 'efectivo' THEN
            CONTINUE;
        END IF;
        IF v_dest <> 'cuenta' THEN
            RAISE EXCEPTION 'Destino de ganancia inválido: %', v_dest USING ERRCODE = '22023';
        END IF;
        v_medio := COALESCE(v_medio, v_rep.id_medio_pago);
        IF v_cuenta IS NULL OR v_medio IS NULL THEN
            RAISE EXCEPTION 'El abono de ganancia pide cuenta y medio de pago'
                USING ERRCODE = '22023';
        END IF;
        IF NOT EXISTS (
            SELECT 1 FROM public.fdi_dat_cuenta c
             WHERE c.id = v_cuenta AND c.id_inversor = v_rep.id_inversor
               AND c.id_tienda = v_tienda AND c.activo
        ) THEN
            RAISE EXCEPTION 'La cuenta % no es de ese inversor', v_cuenta USING ERRCODE = '42501';
        END IF;
        IF v_rep.monto + v_rep.remanente <= 0 THEN
            CONTINUE;
        END IF;
        v_mov := public._fdi_aplicar_movimiento(
            v_tienda, v_cuenta, v_medio, v_rep.moneda,
            v_rep.monto + v_rep.remanente, 'reparto_ganancia',
            p_id_liquidacion := p_id_liquidacion,
            p_observacion := 'Reparto de ganancia de la liquidación');
        UPDATE public.fdi_dat_inversor_reparto
           SET destino = 'cuenta',
               id_cuenta = v_cuenta,
               id_medio_pago = v_medio,
               id_movimiento = v_mov,
               pagado_at = now(),
               pagado_por = v_uid,
               remanente_pagado = true,
               referencia_pago = 'Abono de liquidación'
         WHERE id = v_rep.id;
    END LOOP;

    FOR v_elem IN SELECT value FROM jsonb_array_elements(COALESCE(p_destinos, '[]'::jsonb)) LOOP
        v_fila := v_elem.value;
        v_saldar := COALESCE(v_fila->>'saldar_pendiente', 'false') IN ('true', 't', '1');
        IF NOT v_saldar OR COALESCE(v_fila->>'destino', 'efectivo') <> 'cuenta' THEN
            CONTINUE;
        END IF;
        v_inv := (v_fila->>'id_inversor')::bigint;
        v_cuenta := NULLIF(v_fila->>'id_cuenta', '')::bigint;
        v_medio := NULLIF(v_fila->>'id_medio_pago', '')::smallint;
        IF v_cuenta IS NULL OR v_medio IS NULL THEN
            RAISE EXCEPTION 'Saldar el pendiente pide cuenta y medio de pago'
                USING ERRCODE = '22023';
        END IF;

        FOR v_mon IN
            SELECT d.moneda, sum(d.monto) AS imp
              FROM public.fdi_dat_inversor_devolucion d
             WHERE d.id_tienda = v_tienda
               AND d.id_inversor = v_inv
               AND d.destino = 'efectivo'
               AND d.pagado_at IS NULL
               AND d.id_liquidacion <> p_id_liquidacion
             GROUP BY d.moneda
            HAVING sum(d.monto) > 0
        LOOP
            v_mov := public._fdi_aplicar_movimiento(
                v_tienda, v_cuenta, v_medio, v_mon.moneda, v_mon.imp, 'devolucion_capital',
                p_id_liquidacion := p_id_liquidacion,
                p_observacion := 'Saldo del capital pendiente');
            UPDATE public.fdi_dat_inversor_devolucion
               SET pagado_at = now(),
                   pagado_por = v_uid,
                   referencia_pago = 'Saldado en liquidación ' || p_id_liquidacion
             WHERE id_tienda = v_tienda
               AND id_inversor = v_inv
               AND destino = 'efectivo'
               AND pagado_at IS NULL
               AND id_liquidacion <> p_id_liquidacion
               AND moneda = v_mon.moneda;
        END LOOP;

        FOR v_mon IN
            SELECT r.moneda,
                   sum((CASE WHEN r.pagado_at IS NULL THEN r.monto ELSE 0 END)
                       + (CASE WHEN NOT r.remanente_pagado THEN r.remanente ELSE 0 END)) AS imp
              FROM public.fdi_dat_inversor_reparto r
              JOIN public.fdi_dat_liquidacion_detalle d ON d.id = r.id_detalle
             WHERE r.id_tienda = v_tienda
               AND r.id_inversor = v_inv
               AND d.id_liquidacion <> p_id_liquidacion
               AND (r.pagado_at IS NULL OR NOT r.remanente_pagado)
             GROUP BY r.moneda
            HAVING sum((CASE WHEN r.pagado_at IS NULL THEN r.monto ELSE 0 END)
                       + (CASE WHEN NOT r.remanente_pagado THEN r.remanente ELSE 0 END)) > 0
        LOOP
            v_mov := public._fdi_aplicar_movimiento(
                v_tienda, v_cuenta, v_medio, v_mon.moneda, v_mon.imp, 'reparto_ganancia',
                p_id_liquidacion := p_id_liquidacion,
                p_observacion := 'Saldo de la ganancia pendiente');
            UPDATE public.fdi_dat_inversor_reparto r
               SET pagado_at = COALESCE(r.pagado_at, now()),
                   pagado_por = COALESCE(r.pagado_por, v_uid),
                   remanente_pagado = true,
                   referencia_pago = COALESCE(r.referencia_pago, 'Saldado en liquidación ' || p_id_liquidacion)
              FROM public.fdi_dat_liquidacion_detalle d
             WHERE d.id = r.id_detalle
               AND r.id_tienda = v_tienda
               AND r.id_inversor = v_inv
               AND d.id_liquidacion <> p_id_liquidacion
               AND r.moneda = v_mon.moneda
               AND (r.pagado_at IS NULL OR NOT r.remanente_pagado);
        END LOOP;
    END LOOP;

    -- La ganancia que entra al fondo no va a una cuenta única: cada inversor
    -- recibe su monto en su propia cuenta.
    FOR v_elem IN SELECT value FROM jsonb_array_elements(COALESCE(p_destinos, '[]'::jsonb)) LOOP
        v_fila := v_elem.value;
        v_inv := NULLIF(v_fila->>'id_inversor', '')::bigint;
        IF v_inv IS NULL
           OR v_fila->'fondo' IS NULL
           OR jsonb_typeof(v_fila->'fondo') <> 'array' THEN
            CONTINUE;
        END IF;
        FOR v_fondo IN
            SELECT NULLIF(f.value->>'moneda', '') AS moneda,
                   round(COALESCE(NULLIF(f.value->>'monto', '')::numeric, 0), 2) AS imp,
                   NULLIF(f.value->>'id_medio_pago', '')::smallint AS medio,
                   NULLIF(f.value->>'id_cuenta', '')::bigint AS cuenta
              FROM jsonb_array_elements(v_fila->'fondo') f
        LOOP
            IF v_fondo.imp < 0 THEN
                RAISE EXCEPTION 'El monto al fondo no puede ser negativo'
                    USING ERRCODE = '22023';
            END IF;
            IF v_fondo.imp = 0 OR v_fondo.moneda IS NULL THEN
                CONTINUE;
            END IF;
            v_cuenta := COALESCE(v_fondo.cuenta, NULLIF(v_fila->>'id_cuenta', '')::bigint);
            v_medio := v_fondo.medio;
            IF v_cuenta IS NULL OR v_medio IS NULL THEN
                RAISE EXCEPTION 'La ganancia al fondo pide cuenta y medio de pago'
                    USING ERRCODE = '22023';
            END IF;
            IF NOT EXISTS (
                SELECT 1 FROM public.fdi_dat_cuenta c
                 WHERE c.id = v_cuenta AND c.id_inversor = v_inv
                   AND c.id_tienda = v_tienda AND c.activo
            ) THEN
                RAISE EXCEPTION 'La cuenta % no es de ese inversor', v_cuenta
                    USING ERRCODE = '42501';
            END IF;
            v_mov := public._fdi_aplicar_movimiento(
                v_tienda, v_cuenta, v_medio, v_fondo.moneda, v_fondo.imp, 'reparto_ganancia',
                p_id_liquidacion := p_id_liquidacion,
                p_observacion := 'Ganancia ingresada al fondo');
        END LOOP;
    END LOOP;

    RETURN COALESCE((
        SELECT jsonb_agg(to_jsonb(r) ORDER BY r.id)
          FROM public.fdi_dat_inversor_reparto r
          JOIN public.fdi_dat_liquidacion_detalle d ON d.id = r.id_detalle
         WHERE d.id_liquidacion = p_id_liquidacion
    ), '[]'::jsonb);
END;
$function$;
