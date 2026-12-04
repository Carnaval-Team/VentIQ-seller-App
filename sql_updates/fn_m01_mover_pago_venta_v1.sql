-- Traslado del desglose en una venta producto-v1.
-- El trigger m01_pago_v1_directo rechaza el UPDATE/INSERT directo
-- ("El cobro producto-v1 no se escribe directo"). Esta función marca
-- la escritura interna y reparte el monto entre las atribuciones del
-- medio origen, partiendo una línea si el monto no la cubre entera.
-- La firma no cambia. Una venta anterior, sin atribución, sigue el
-- traslado de siempre una vez marcada la escritura interna.

CREATE OR REPLACE FUNCTION public.fn_m01_mover_pago_venta(
    p_client_uuid uuid,
    p_id_operacion bigint,
    p_id_medio_origen bigint,
    p_id_medio_destino bigint,
    p_monto numeric,
    p_moneda text DEFAULT NULL,
    p_tasa numeric DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request jsonb;
    v_existing public.app_dat_operacion_offline_idempotencia%ROWTYPE;
    v_store bigint;
    v_tpv bigint;
    v_src record;
    v_dst record;
    v_moneda text;
    v_tasa numeric;
    v_base numeric;
    v_nuevo numeric;
    v_tipo smallint;
    v_version text;
BEGIN
    IF v_actor IS NULL OR p_client_uuid IS NULL OR p_id_operacion IS NULL
       OR p_id_medio_origen IS NULL OR p_id_medio_destino IS NULL
       OR p_monto IS NULL OR p_monto <= 0
       OR p_id_medio_origen = p_id_medio_destino THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_request := jsonb_build_object(
        'version', 1,
        'id_operacion', p_id_operacion,
        'medio_origen', p_id_medio_origen,
        'medio_destino', p_id_medio_destino,
        'monto', p_monto,
        'moneda', upper(btrim(COALESCE(p_moneda, ''))),
        'tasa', p_tasa
    );
    PERFORM pg_advisory_xact_lock(hashtextextended(p_client_uuid::text, 0));
    SELECT * INTO v_existing
    FROM public.app_dat_operacion_offline_idempotencia
    WHERE client_uuid = p_client_uuid
    FOR UPDATE;
    IF FOUND THEN
        IF v_existing.tipo IS DISTINCT FROM 'mover_pago'
           OR v_existing.uuid_usuario IS DISTINCT FROM v_actor
           OR v_existing.m01_solicitud IS DISTINCT FROM v_request
           OR v_existing.m01_id_tienda IS NULL
           OR v_existing.id_operacion IS DISTINCT FROM p_id_operacion THEN
            RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada; requiere revision'
                USING ERRCODE = '42501';
        END IF;
        RETURN jsonb_build_object(
            'success', true, 'idempotent', true, 'moved_amount', p_monto
        );
    END IF;

    SELECT o.id_tienda, ov.id_tpv, ov.version_monetaria
    INTO v_store, v_tpv, v_version
    FROM public.app_dat_operaciones o
    JOIN public.app_dat_operacion_venta ov ON ov.id_operacion = o.id
    WHERE o.id = p_id_operacion
    FOR SHARE OF o, ov;
    IF NOT FOUND OR v_store IS NULL OR v_tpv IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    IF public.fn_config_tienda_puede_escribir(v_store) IS DISTINCT FROM true
       AND NOT EXISTS (
            SELECT 1
            FROM public.app_dat_vendedor s
            JOIN public.app_dat_trabajadores w ON w.id = s.id_trabajador
            WHERE s.uuid = v_actor AND s.id_tpv = v_tpv
              AND w.uuid = v_actor AND w.deleted_at IS NULL
              AND w.id_tienda = v_store
       ) THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;

    SELECT pv.id, pv.monto, pv.moneda, pv.tasa_cambio, pv.tasa_usd, pv.monto_cup_equivalente
    INTO v_src
    FROM public.app_dat_pago_venta pv
    WHERE pv.id_operacion_venta = p_id_operacion
      AND pv.id_medio_pago = p_id_medio_origen
      AND (p_moneda IS NULL OR upper(btrim(COALESCE(pv.moneda, 'CUP'))) = upper(btrim(p_moneda)))
    ORDER BY pv.id
    LIMIT 1
    FOR UPDATE;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('success', false, 'message', 'El pago origen no fue encontrado');
    END IF;
    IF p_monto > v_src.monto + 0.001 THEN
        RETURN jsonb_build_object(
            'success', false,
            'message', 'El monto a mover no puede ser mayor al saldo del método origen'
        );
    END IF;
    v_moneda := upper(btrim(COALESCE(v_src.moneda, 'CUP')));
    v_tasa := CASE
        WHEN v_moneda = 'CUP' THEN 1
        ELSE COALESCE(NULLIF(v_src.tasa_cambio, 0), NULLIF(v_src.tasa_usd, 0), 0)
    END;
    IF v_tasa <= 0 THEN
        RETURN jsonb_build_object('success', false, 'message', 'El pago origen no tiene una tasa válida');
    END IF;
    IF p_tasa IS NOT NULL AND v_moneda <> 'CUP' AND v_tasa IS DISTINCT FROM p_tasa THEN
        RETURN jsonb_build_object('success', false, 'message', 'El pago origen no fue encontrado');
    END IF;

    IF v_version = 'producto-v1' THEN
        PERFORM pg_catalog.set_config('app.m01_venta_v1_interna', 'yes', true);
        IF EXISTS (
            SELECT 1 FROM public.app_dat_pago_aplicacion WHERE id_pago = v_src.id
        ) THEN
            DECLARE
                v_app record;
                v_restante numeric := p_monto;
                v_movido numeric := 0;
                v_tomar numeric;
                v_cup_tomar numeric;
                v_dest_id bigint;
                v_dest_app bigint;
            BEGIN
                SELECT pv.id
                  INTO v_dest_id
                FROM public.app_dat_pago_venta pv
                WHERE pv.id_operacion_venta = p_id_operacion
                  AND pv.id_medio_pago = p_id_medio_destino
                  AND upper(btrim(COALESCE(pv.moneda, 'CUP'))) = v_moneda
                  AND (
                      v_moneda = 'CUP'
                      OR COALESCE(NULLIF(pv.tasa_cambio, 0), NULLIF(pv.tasa_usd, 0), 0) = v_tasa
                  )
                ORDER BY pv.id
                LIMIT 1
                FOR UPDATE;
                IF NOT FOUND THEN
                    v_tipo := CASE WHEN p_id_medio_destino = 1 THEN 1 ELSE 2 END;
                    INSERT INTO public.app_dat_pago_venta (
                        id_operacion_venta, id_medio_pago, monto, moneda, tasa_cambio, tasa_usd,
                        monto_cup_equivalente, tipo_pago, referencia_pago, creado_por
                    ) VALUES (
                        p_id_operacion, p_id_medio_destino, p_monto, v_moneda, v_tasa,
                        CASE WHEN v_moneda = 'USD' THEN v_tasa ELSE NULL END,
                        round(p_monto * v_tasa, 2), v_tipo, 'Ajuste Inventtia Caja', v_actor
                    )
                    RETURNING id INTO v_dest_id;
                END IF;

                FOR v_app IN
                    SELECT a.id, a.id_extraccion, a.id_linea_cliente, a.moneda,
                           a.monto_nativo, a.tasa_cambio_cup, a.importe_cup_equivalente
                    FROM public.app_dat_pago_aplicacion a
                    WHERE a.id_pago = v_src.id
                    ORDER BY a.id
                    FOR UPDATE
                LOOP
                    EXIT WHEN v_restante <= 0.001;
                    IF v_app.monto_nativo <= v_restante + 0.001 THEN
                        v_tomar := v_app.monto_nativo;
                        v_cup_tomar := v_app.importe_cup_equivalente;
                    ELSE
                        v_tomar := v_restante;
                        v_cup_tomar := LEAST(
                            v_app.importe_cup_equivalente,
                            round(v_app.importe_cup_equivalente * v_tomar / v_app.monto_nativo, 2)
                        );
                    END IF;
                    v_restante := v_restante - v_tomar;
                    v_movido := v_movido + v_tomar;

                    SELECT a.id
                      INTO v_dest_app
                    FROM public.app_dat_pago_aplicacion a
                    WHERE a.id_pago = v_dest_id
                      AND a.id_extraccion = v_app.id_extraccion
                    FOR UPDATE;

                    IF v_app.monto_nativo - v_tomar <= 0.001 THEN
                        IF v_dest_app IS NULL THEN
                            UPDATE public.app_dat_pago_aplicacion
                            SET id_pago = v_dest_id
                            WHERE id = v_app.id;
                        ELSE
                            UPDATE public.app_dat_pago_aplicacion
                            SET monto_nativo = monto_nativo + v_tomar,
                                importe_cup_equivalente = importe_cup_equivalente + v_cup_tomar
                            WHERE id = v_dest_app;
                            DELETE FROM public.app_dat_pago_aplicacion WHERE id = v_app.id;
                        END IF;
                    ELSE
                        UPDATE public.app_dat_pago_aplicacion
                        SET monto_nativo = monto_nativo - v_tomar,
                            importe_cup_equivalente = importe_cup_equivalente - v_cup_tomar
                        WHERE id = v_app.id;
                        IF v_dest_app IS NULL THEN
                            INSERT INTO public.app_dat_pago_aplicacion (
                                id_pago, id_extraccion, id_linea_cliente, moneda,
                                monto_nativo, tasa_cambio_cup, importe_cup_equivalente
                            ) VALUES (
                                v_dest_id, v_app.id_extraccion, v_app.id_linea_cliente, v_app.moneda,
                                v_tomar, v_app.tasa_cambio_cup, v_cup_tomar
                            );
                        ELSE
                            UPDATE public.app_dat_pago_aplicacion
                            SET monto_nativo = monto_nativo + v_tomar,
                                importe_cup_equivalente = importe_cup_equivalente + v_cup_tomar
                            WHERE id = v_dest_app;
                        END IF;
                    END IF;
                END LOOP;

                IF v_restante > 0.001 THEN
                    RAISE EXCEPTION 'El monto a mover no puede ser mayor al saldo del método origen'
                        USING ERRCODE = '23514';
                END IF;

                UPDATE public.app_dat_extraccion_productos e
                SET id_medio_pago_seleccionado = p_id_medio_destino::smallint
                WHERE e.id_operacion = p_id_operacion
                  AND EXISTS (
                      SELECT 1 FROM public.app_dat_pago_aplicacion a
                      WHERE a.id_extraccion = e.id AND a.id_pago = v_dest_id
                  )
                  AND NOT EXISTS (
                      SELECT 1
                      FROM public.app_dat_pago_aplicacion a
                      JOIN public.app_dat_pago_venta p ON p.id = a.id_pago
                      WHERE a.id_extraccion = e.id
                        AND p.id_medio_pago IS DISTINCT FROM p_id_medio_destino
                  );

                UPDATE public.app_dat_pago_venta p
                SET monto = s.monto,
                    monto_cup_equivalente = s.cup,
                    tasa_cambio = COALESCE(s.tasa, p.tasa_cambio)
                FROM (
                    SELECT a.id_pago,
                           sum(a.monto_nativo) AS monto,
                           sum(a.importe_cup_equivalente) AS cup,
                           CASE
                               WHEN count(DISTINCT a.tasa_cambio_cup) = 1 THEN min(a.tasa_cambio_cup)
                               ELSE NULL
                           END AS tasa
                    FROM public.app_dat_pago_aplicacion a
                    WHERE a.id_pago IN (v_src.id, v_dest_id)
                    GROUP BY a.id_pago
                ) s
                WHERE p.id = s.id_pago;

                DELETE FROM public.app_dat_pago_venta src
                WHERE src.id = v_src.id
                  AND NOT EXISTS (
                      SELECT 1 FROM public.app_dat_pago_aplicacion a WHERE a.id_pago = src.id
                  );

                INSERT INTO public.app_dat_operacion_offline_idempotencia
                    (client_uuid, id_operacion, tipo, uuid_usuario, m01_solicitud, m01_id_tienda)
                VALUES (p_client_uuid, p_id_operacion, 'mover_pago', v_actor, v_request, v_store);
                RETURN jsonb_build_object(
                    'success', true, 'idempotent', false,
                    'source_amount', v_src.monto,
                    'new_source_amount', GREATEST(v_src.monto - v_movido, 0),
                    'moved_amount', v_movido
                );
            END;
        END IF;
    END IF;

    v_base := p_monto * v_tasa;
    v_nuevo := v_src.monto - p_monto;
    IF v_nuevo <= 0.0001 THEN
        DELETE FROM public.app_dat_pago_venta WHERE id = v_src.id;
    ELSE
        UPDATE public.app_dat_pago_venta
        SET monto = v_nuevo,
            monto_cup_equivalente = GREATEST(COALESCE(v_src.monto_cup_equivalente, v_src.monto * v_tasa) - v_base, 0)
        WHERE id = v_src.id;
    END IF;

    SELECT pv.id, pv.monto, pv.monto_cup_equivalente
    INTO v_dst
    FROM public.app_dat_pago_venta pv
    WHERE pv.id_operacion_venta = p_id_operacion
      AND pv.id_medio_pago = p_id_medio_destino
      AND upper(btrim(COALESCE(pv.moneda, 'CUP'))) = v_moneda
      AND (
          v_moneda = 'CUP'
          OR COALESCE(NULLIF(pv.tasa_cambio, 0), NULLIF(pv.tasa_usd, 0), 0) = v_tasa
      )
    ORDER BY pv.id
    LIMIT 1
    FOR UPDATE;
    IF FOUND THEN
        UPDATE public.app_dat_pago_venta
        SET monto = v_dst.monto + p_monto,
            monto_cup_equivalente = COALESCE(v_dst.monto_cup_equivalente, 0) + v_base
        WHERE id = v_dst.id;
    ELSE
        v_tipo := CASE WHEN p_id_medio_destino = 1 THEN 1 ELSE 2 END;
        INSERT INTO public.app_dat_pago_venta (
            id_operacion_venta, id_medio_pago, monto, moneda, tasa_cambio, tasa_usd,
            monto_cup_equivalente, tipo_pago, referencia_pago, creado_por
        ) VALUES (
            p_id_operacion, p_id_medio_destino, p_monto, v_moneda, v_tasa,
            CASE WHEN v_moneda = 'USD' THEN v_tasa ELSE NULL END,
            v_base, v_tipo, 'Ajuste Inventtia Caja', v_actor
        );
    END IF;

    INSERT INTO public.app_dat_operacion_offline_idempotencia
        (client_uuid, id_operacion, tipo, uuid_usuario, m01_solicitud, m01_id_tienda)
    VALUES (p_client_uuid, p_id_operacion, 'mover_pago', v_actor, v_request, v_store);
    RETURN jsonb_build_object(
        'success', true, 'idempotent', false,
        'source_amount', v_src.monto,
        'new_source_amount', GREATEST(v_nuevo, 0),
        'moved_amount', p_monto
    );
END;
$function$;
