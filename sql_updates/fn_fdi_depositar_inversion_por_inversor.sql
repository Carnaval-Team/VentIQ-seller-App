-- ============================================================================
-- Inversión de liquidación general → cuenta de cada inversor.
-- ============================================================================
-- Antes, con capital FIFO vacío, todo monto_inversion iba a p_id_cuenta_destino
-- (una sola cuenta). El cliente ahora manda destinos_capital[].depositos por
-- inversor; esta función los acredita y el enganche salta el depósito único.
--
-- NO pegar este archivo en el SQL Editor del dashboard: el DO $enganche$ es
-- largo y el pegado se trunca → "unterminated dollar-quoted string".
-- En newa ya está aplicado por MCP. Para reaplicar solo el helper:
--   fn_fdi_depositar_inversion_por_inversor_helper.sql
-- ============================================================================

CREATE OR REPLACE FUNCTION public.fn_fdi_depositar_inversion_por_destinos(
    p_id_tienda       bigint,
    p_id_liquidacion  bigint,
    p_destinos        jsonb
) RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_elem   record;
    v_dep    record;
    v_inv    bigint;
    v_cuenta bigint;
    v_medio  smallint;
    v_suma_dep numeric := 0;
    v_suma_det numeric := 0;
BEGIN
    IF p_destinos IS NULL OR jsonb_typeof(p_destinos) <> 'array' THEN
        RETURN;
    END IF;

    SELECT COALESCE(sum(d.monto_inversion), 0)
      INTO v_suma_det
      FROM public.fdi_dat_liquidacion_detalle d
     WHERE d.id_liquidacion = p_id_liquidacion;

    FOR v_elem IN SELECT value FROM jsonb_array_elements(p_destinos) LOOP
        v_inv := NULLIF(v_elem.value->>'id_inversor', '')::bigint;
        IF v_inv IS NULL
           OR v_elem.value->'depositos' IS NULL
           OR jsonb_typeof(v_elem.value->'depositos') <> 'array' THEN
            CONTINUE;
        END IF;

        FOR v_dep IN
            SELECT NULLIF(f.value->>'moneda', '') AS moneda,
                   round(COALESCE(NULLIF(f.value->>'monto', '')::numeric, 0), 2) AS imp,
                   NULLIF(f.value->>'id_medio_pago', '')::smallint AS medio,
                   NULLIF(f.value->>'id_cuenta', '')::bigint AS cuenta
              FROM jsonb_array_elements(v_elem.value->'depositos') f
        LOOP
            IF v_dep.imp < 0 THEN
                RAISE EXCEPTION 'El depósito de inversión no puede ser negativo'
                    USING ERRCODE = '22023';
            END IF;
            IF v_dep.imp = 0 OR v_dep.moneda IS NULL THEN
                CONTINUE;
            END IF;
            v_cuenta := COALESCE(
                v_dep.cuenta,
                NULLIF(v_elem.value->>'id_cuenta', '')::bigint);
            v_medio := v_dep.medio;
            IF v_cuenta IS NULL OR v_medio IS NULL THEN
                RAISE EXCEPTION 'El depósito de inversión pide cuenta y medio de pago'
                    USING ERRCODE = '22023';
            END IF;
            IF NOT EXISTS (
                SELECT 1 FROM public.fdi_dat_cuenta c
                 WHERE c.id = v_cuenta
                   AND c.id_inversor = v_inv
                   AND c.id_tienda = p_id_tienda
                   AND c.activo
            ) THEN
                RAISE EXCEPTION 'La cuenta % no es de ese inversor', v_cuenta
                    USING ERRCODE = '42501';
            END IF;
            PERFORM public._fdi_aplicar_movimiento(
                p_id_tienda, v_cuenta, v_medio, v_dep.moneda, v_dep.imp,
                'liquidacion',
                p_id_liquidacion := p_id_liquidacion,
                p_observacion := 'Inversión de liquidación al fondo del inversor');
            v_suma_dep := v_suma_dep + v_dep.imp;
        END LOOP;
    END LOOP;

    IF v_suma_dep > 0 AND abs(v_suma_dep - v_suma_det) > 0.02 THEN
        RAISE EXCEPTION
            'Los depósitos por inversor (%) no cuadran con la inversión del detalle (%)',
            v_suma_dep, v_suma_det
            USING ERRCODE = '22023';
    END IF;
END;
$function$;

REVOKE ALL ON FUNCTION public.fn_fdi_depositar_inversion_por_destinos(bigint, bigint, jsonb)
    FROM PUBLIC, anon, authenticated;

COMMENT ON FUNCTION public.fn_fdi_depositar_inversion_por_destinos(bigint, bigint, jsonb) IS
    'Acredita monto_inversion en la cuenta de cada inversor (destinos_capital.depositos). La llama fn_fdi_crear_liquidacion.';

-- Engancha: si hay depositos por inversor, no volcar todo a p_id_cuenta_destino.
DO $enganche$
DECLARE
    v text;
    v_nueva text;
BEGIN
    v := pg_get_functiondef(
        'public.fn_fdi_crear_liquidacion(bigint,date,date,text,bigint,jsonb,numeric,boolean,text,uuid,boolean)'::regprocedure);

    IF position('fn_fdi_depositar_inversion_por_destinos' IN v) > 0 THEN
        RETURN;
    END IF;

    IF position('v_destinos_capital' IN v) = 0 THEN
        RAISE EXCEPTION 'Falta el enganche de destinos_capital (04_liquidacion_general) antes de depositar por inversor';
    END IF;

    -- Declarar flag de depósitos repartidos.
    v_nueva := regexp_replace(
        v,
        'v_pedida\s+numeric;',
        E'v_pedida           numeric;\n    v_tiene_depositos  boolean := false;',
        1, 1);
    IF v_nueva = v THEN
        RAISE EXCEPTION 'No encontré v_pedida para declarar v_tiene_depositos';
    END IF;
    v := v_nueva;

    -- Tras parsear destinos, marcar si hay depositos[].
    v_nueva := replace(
        v,
        '        IF jsonb_typeof(v_pagos) <> ''array''' || E'\n' ||
        '           OR jsonb_typeof(v_destinos_capital) <> ''array''' || E'\n' ||
        '           OR jsonb_typeof(v_destinos_ganancia) <> ''array'' THEN' || E'\n' ||
        '            RAISE EXCEPTION ''DETALLE_INVALIDO: pagos y destinos deben ser listas''' || E'\n' ||
        '                USING ERRCODE = ''22023'';' || E'\n' ||
        '        END IF;',
        '        IF jsonb_typeof(v_pagos) <> ''array''' || E'\n' ||
        '           OR jsonb_typeof(v_destinos_capital) <> ''array''' || E'\n' ||
        '           OR jsonb_typeof(v_destinos_ganancia) <> ''array'' THEN' || E'\n' ||
        '            RAISE EXCEPTION ''DETALLE_INVALIDO: pagos y destinos deben ser listas''' || E'\n' ||
        '                USING ERRCODE = ''22023'';' || E'\n' ||
        '        END IF;' || E'\n' ||
        '        SELECT EXISTS (' || E'\n' ||
        '            SELECT 1' || E'\n' ||
        '              FROM jsonb_array_elements(v_destinos_capital) e,' || E'\n' ||
        '                   jsonb_array_elements(COALESCE(e.value->''depositos'', ''[]''::jsonb)) d' || E'\n' ||
        '             WHERE COALESCE((d->>''monto'')::numeric, 0) > 0' || E'\n' ||
        '        ) INTO v_tiene_depositos;');
    IF v_nueva = v THEN
        RAISE EXCEPTION 'No pude marcar v_tiene_depositos tras parsear destinos';
    END IF;
    v := v_nueva;

    -- Saltar el depósito único cuando hay depositos por inversor.
    v_nueva := replace(
        v,
        '        IF v_inversion > 0 THEN' || E'\n' ||
        '            PERFORM public._fdi_aplicar_movimiento(' || E'\n' ||
        '                p_id_tienda, p_id_cuenta_destino, v_id_medio, v_moneda,' || E'\n' ||
        '                v_inversion, ''liquidacion'',' || E'\n' ||
        '                p_id_liquidacion := v_id_liquidacion,' || E'\n' ||
        '                p_observacion := ''Liquidación '' || p_desde || '' a '' || p_hasta);' || E'\n' ||
        '        END IF;',
        '        IF v_inversion > 0 AND NOT v_tiene_depositos THEN' || E'\n' ||
        '            PERFORM public._fdi_aplicar_movimiento(' || E'\n' ||
        '                p_id_tienda, p_id_cuenta_destino, v_id_medio, v_moneda,' || E'\n' ||
        '                v_inversion, ''liquidacion'',' || E'\n' ||
        '                p_id_liquidacion := v_id_liquidacion,' || E'\n' ||
        '                p_observacion := ''Liquidación '' || p_desde || '' a '' || p_hasta);' || E'\n' ||
        '        END IF;');
    IF v_nueva = v THEN
        RAISE EXCEPTION 'No pude condicionar el depósito único de inversión';
    END IF;
    v := v_nueva;

    -- Antes de la devolución general / destinos de ganancia, depositar por inversor.
    IF position('fn_fdi_registrar_devolucion_general' IN v) > 0 THEN
        v_nueva := replace(
            v,
            '    v_capital := public.fn_fdi_registrar_devolucion_general(',
            '    IF v_tiene_depositos THEN' || E'\n' ||
            '        PERFORM public.fn_fdi_depositar_inversion_por_destinos(' || E'\n' ||
            '            p_id_tienda, v_id_liquidacion, v_destinos_capital);' || E'\n' ||
            '    END IF;' || E'\n\n' ||
            '    v_capital := public.fn_fdi_registrar_devolucion_general(');
    ELSE
        v_nueva := replace(
            v,
            '    INSERT INTO public.fdi_dat_liquidacion_orden (id_liquidacion, id_operacion_venta)',
            '    IF v_tiene_depositos THEN' || E'\n' ||
            '        PERFORM public.fn_fdi_depositar_inversion_por_destinos(' || E'\n' ||
            '            p_id_tienda, v_id_liquidacion, v_destinos_capital);' || E'\n' ||
            '    END IF;' || E'\n\n' ||
            '    INSERT INTO public.fdi_dat_liquidacion_orden (id_liquidacion, id_operacion_venta)');
    END IF;
    IF v_nueva = v THEN
        RAISE EXCEPTION 'No pude enganchar fn_fdi_depositar_inversion_por_destinos';
    END IF;
    IF position('fn_fdi_depositar_inversion_por_destinos' IN v_nueva) = 0 THEN
        RAISE EXCEPTION 'El enganche de depósitos por inversor no quedó en el cuerpo';
    END IF;
    EXECUTE v_nueva;
END;
$enganche$;
