-- Solo la función auxiliar (cabe en el SQL Editor del dashboard).
-- El enganche a fn_fdi_crear_liquidacion está en
-- fn_fdi_depositar_inversion_por_inversor.sql y ya está aplicado en newa.
-- No pegues el archivo completo del enganche en el dashboard: se trunca.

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
