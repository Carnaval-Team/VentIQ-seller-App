CREATE OR REPLACE FUNCTION public.fn_fdi_registrar_devolucion_general(
    p_id_tienda bigint,
    p_id_liquidacion bigint,
    p_desde date,
    p_hasta date,
    p_modo text,
    p_destinos jsonb
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_tienda bigint;
    v_calc   jsonb;
    v_fila   jsonb;
    v_elem   record;
    v_dest   text;
    v_cuenta bigint;
    v_medio  smallint;
    v_mov    bigint;
    v_visto  bigint[] := ARRAY[]::bigint[];
    v_uid    uuid := auth.uid();
    v_cups   jsonb := '{}'::jsonb;
    v_cob    record;
    v_key    text;
    v_cup    jsonb;
    v_monto  numeric;
    v_extraer numeric;
    v_a_cuenta numeric;
    v_en_orig numeric;
    v_falta  numeric;
    v_entrega text;
    v_tasa   numeric;
    v_medio_entrega smallint;
    v_mov_entrega bigint;
BEGIN
    SELECT l.id_tienda INTO v_tienda
      FROM public.fdi_dat_liquidacion l
     WHERE l.id = p_id_liquidacion
       FOR UPDATE;
    IF v_tienda IS NULL OR v_tienda <> p_id_tienda THEN
        RAISE EXCEPTION 'La liquidación % no es de la tienda %', p_id_liquidacion, p_id_tienda
            USING ERRCODE = 'P0002';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.fdi_dat_venta_linea v WHERE v.id_liquidacion = p_id_liquidacion
    ) OR EXISTS (
        SELECT 1 FROM public.fdi_dat_inversor_devolucion d WHERE d.id_liquidacion = p_id_liquidacion
    ) THEN
        RETURN COALESCE((
            SELECT jsonb_agg(to_jsonb(v) ORDER BY v.id)
              FROM public.fdi_v_devolucion_capital v
             WHERE v.id_liquidacion = p_id_liquidacion
        ), '[]'::jsonb);
    END IF;

    IF p_destinos IS NOT NULL AND jsonb_typeof(p_destinos) <> 'array' THEN
        RAISE EXCEPTION 'destinos_capital debe ser una lista' USING ERRCODE = '22023';
    END IF;
    FOR v_elem IN SELECT value FROM jsonb_array_elements(COALESCE(p_destinos, '[]'::jsonb)) LOOP
        v_fila := v_elem.value;
        IF (v_fila->>'id_inversor')::bigint = ANY (v_visto) THEN
            RAISE EXCEPTION 'Destino de capital repetido para el inversor %', v_fila->>'id_inversor'
                USING ERRCODE = '22023';
        END IF;
        v_visto := v_visto || (v_fila->>'id_inversor')::bigint;
    END LOOP;

    v_calc := public.fn_fdi_capital_general(
        p_id_tienda, p_desde, p_hasta, p_modo, p_id_liquidacion);

    -- Cobertura por inversor y moneda: cuánto se devuelve en la moneda del
    -- aporte y, si falta, cuánto se convierte desde otra moneda recaudada.
    FOR v_elem IN SELECT value FROM jsonb_array_elements(COALESCE(p_destinos, '[]'::jsonb)) LOOP
        v_fila := v_elem.value;
        IF v_fila->'coberturas' IS NULL
           OR jsonb_typeof(v_fila->'coberturas') <> 'array' THEN
            CONTINUE;
        END IF;
        FOR v_cob IN SELECT value FROM jsonb_array_elements(v_fila->'coberturas') LOOP
            v_key := (v_fila->>'id_inversor') || ':' || COALESCE(v_cob.value->>'moneda', '');
            v_cups := v_cups || jsonb_build_object(
                v_key,
                jsonb_build_object(
                    'original', COALESCE((v_cob.value->>'en_original')::numeric, 0),
                    'extraer', COALESCE((v_cob.value->>'monto_extraer')::numeric, 0),
                    'entrega', NULLIF(btrim(COALESCE(v_cob.value->>'moneda_entrega', '')), ''),
                    'tasa', NULLIF(v_cob.value->>'tasa', '')::numeric,
                    'medio', NULLIF(v_cob.value->>'id_medio_pago', '')::int,
                    'medio_entrega', NULLIF(v_cob.value->>'id_medio_entrega', '')::int
                )
            );
        END LOOP;
    END LOOP;

    INSERT INTO public.fdi_dat_venta_linea (
        id_tienda, id_liquidacion, id_producto, id_compra_linea, cantidad
    )
    SELECT p_id_tienda,
           p_id_liquidacion,
           (c->>'id_producto')::bigint,
           (c->>'id_compra_linea')::bigint,
           (c->>'cantidad')::numeric
      FROM jsonb_array_elements(COALESCE(v_calc->'consumo', '[]'::jsonb)) c;

    FOR v_elem IN SELECT value FROM jsonb_array_elements(COALESCE(v_calc->'filas', '[]'::jsonb)) LOOP
        v_fila := v_elem.value;
        v_dest := 'efectivo';
        v_cuenta := NULL;
        v_medio := NULL;
        v_mov := NULL;
        v_falta := 0;
        v_entrega := NULL;
        v_tasa := NULL;
        SELECT d.value->>'destino',
               NULLIF(d.value->>'id_cuenta', '')::bigint,
               NULLIF(d.value->>'id_medio_pago', '')::smallint
          INTO v_dest, v_cuenta, v_medio
          FROM jsonb_array_elements(COALESCE(p_destinos, '[]'::jsonb)) d
         WHERE (d.value->>'id_inversor')::bigint = (v_fila->>'id_inversor')::bigint
         LIMIT 1;
        v_dest := COALESCE(v_dest, 'efectivo');
        IF v_dest = 'cuenta' THEN
            IF v_cuenta IS NULL OR v_medio IS NULL THEN
                RAISE EXCEPTION 'El abono de capital pide cuenta y medio de pago'
                    USING ERRCODE = '22023';
            END IF;
            IF NOT EXISTS (
                SELECT 1 FROM public.fdi_dat_cuenta c
                 WHERE c.id = v_cuenta
                   AND c.id_inversor = (v_fila->>'id_inversor')::bigint
                   AND c.id_tienda = p_id_tienda
                   AND c.activo
            ) THEN
                RAISE EXCEPTION 'La cuenta % no es de ese inversor', v_cuenta
                    USING ERRCODE = '42501';
            END IF;
            v_monto := (v_fila->>'monto')::numeric;
            v_key := (v_fila->>'id_inversor') || ':' || COALESCE(v_fila->>'moneda', '');
            v_extraer := 0;
            v_a_cuenta := v_monto;
            v_en_orig := v_monto;
            v_falta := 0;
            v_entrega := NULL;
            v_tasa := NULL;
            v_medio_entrega := v_medio;
            v_mov_entrega := NULL;
            IF v_cups ? v_key THEN
                v_cup := v_cups->v_key;
                v_extraer := LEAST(v_monto, GREATEST(COALESCE((v_cup->>'extraer')::numeric, 0), 0));
                v_a_cuenta := round(v_monto - v_extraer, 2);
                v_cups := jsonb_set(
                    v_cups,
                    ARRAY[v_key, 'extraer'],
                    to_jsonb(round(GREATEST(COALESCE((v_cup->>'extraer')::numeric, 0) - v_extraer, 0), 2))
                );
                v_en_orig := LEAST(v_a_cuenta, GREATEST(COALESCE((v_cup->>'original')::numeric, 0), 0));
                v_falta := round(v_a_cuenta - v_en_orig, 2);
                v_entrega := v_cup->>'entrega';
                v_tasa := NULLIF(v_cup->>'tasa', '')::numeric;
                v_medio := COALESCE(NULLIF(v_cup->>'medio', '')::smallint, v_medio);
                v_medio_entrega := COALESCE(NULLIF(v_cup->>'medio_entrega', '')::smallint, v_medio);
                v_cups := jsonb_set(
                    v_cups,
                    ARRAY[v_key, 'original'],
                    to_jsonb(round(GREATEST(COALESCE((v_cup->>'original')::numeric, 0) - v_en_orig, 0), 2))
                );
            END IF;
            IF v_en_orig > 0 THEN
                v_mov := public._fdi_aplicar_movimiento(
                    p_id_tienda, v_cuenta, v_medio, v_fila->>'moneda',
                    v_en_orig, 'devolucion_capital',
                    p_id_liquidacion := p_id_liquidacion,
                    p_observacion := 'Devolución de capital de la liquidación general');
            END IF;
            IF v_falta > 0 THEN
                IF v_entrega IS NULL OR v_tasa IS NULL OR v_tasa <= 0 OR v_medio_entrega IS NULL THEN
                    RAISE EXCEPTION 'Faltan % % del inversor % sin una moneda para convertir',
                        v_falta, v_fila->>'moneda', v_fila->>'id_inversor'
                        USING ERRCODE = '22023';
                END IF;
                v_mov_entrega := public._fdi_aplicar_movimiento(
                    p_id_tienda, v_cuenta, v_medio_entrega, v_entrega,
                    round(v_falta * v_tasa, 2), 'devolucion_capital',
                    p_id_liquidacion := p_id_liquidacion,
                    p_observacion := 'Conversión del capital que no alcanzó en ' || (v_fila->>'moneda'));
                v_mov := COALESCE(v_mov, v_mov_entrega);
            END IF;
            IF v_a_cuenta <= 0 THEN
                v_dest := 'efectivo';
                v_cuenta := NULL;
                v_medio := NULL;
                v_mov := NULL;
            END IF;
        ELSIF v_dest <> 'efectivo' THEN
            RAISE EXCEPTION 'Destino de capital inválido: %', v_dest USING ERRCODE = '22023';
        END IF;

        INSERT INTO public.fdi_dat_inversor_devolucion (
            id_tienda, id_liquidacion, id_inversor, id_aporte, id_pago,
            id_compra_linea, isotanque, moneda, monto, cantidad, destino,
            id_cuenta, id_medio_pago, id_movimiento, pagado_at, pagado_por,
            nombre_snapshot, created_by, moneda_entregada, tasa_entrega
        ) VALUES (
            p_id_tienda, p_id_liquidacion, (v_fila->>'id_inversor')::bigint,
            NULLIF(v_fila->>'id_aporte', '')::bigint,
            NULLIF(v_fila->>'id_pago', '')::bigint,
            (v_fila->>'id_compra_linea')::bigint,
            NULL,
            v_fila->>'moneda',
            (v_fila->>'monto')::numeric,
            (v_fila->>'cantidad')::numeric,
            v_dest,
            CASE WHEN v_dest = 'cuenta' THEN v_cuenta END,
            CASE WHEN v_dest = 'cuenta' THEN v_medio END,
            CASE WHEN v_dest = 'cuenta' THEN v_mov END,
            CASE WHEN v_dest = 'cuenta' THEN now() END,
            CASE WHEN v_dest = 'cuenta' THEN v_uid END,
            COALESCE(v_fila->>'nombre', 'Inversor'),
            v_uid,
            CASE WHEN v_falta > 0 THEN v_entrega END,
            CASE WHEN v_falta > 0 THEN v_tasa END
        );
    END LOOP;

    RETURN COALESCE((
        SELECT jsonb_agg(to_jsonb(v) ORDER BY v.id)
          FROM public.fdi_v_devolucion_capital v
         WHERE v.id_liquidacion = p_id_liquidacion
    ), '[]'::jsonb);
END;
$function$;