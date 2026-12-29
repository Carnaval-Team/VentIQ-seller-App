-- ============================================================================
-- 11_credito_aportes_inversores.sql
--
-- En modo inversores, usar crédito del proveedor:
--   1) consume el wallet (pago origen wallet_proveedor);
--   2) registra aportes `naturaleza = credito_proveedor` repartidos por el %
--      de cada inversor activo (capital retornable);
--   3) el faltante de efectivo = total − Σ aportes (incluido el crédito).
--
-- Pagar no duplica pagos de aportes de crédito. Anular salta wallet_proveedor
-- y revierte el consumo del crédito.
--
-- newa. ROLLBACK: 11_credito_aportes_inversores_rollback.sql
-- ============================================================================

BEGIN;

DO $pre$
BEGIN
    IF to_regclass('public.fdi_dat_compra_aporte') IS NULL THEN
        RAISE EXCEPTION '11: falta fdi_dat_compra_aporte (07).';
    END IF;
    IF to_regprocedure('public.fn_fdi_compra_usar_credito_proveedor(bigint,numeric)') IS NULL THEN
        RAISE EXCEPTION '11: falta fn_fdi_compra_usar_credito_proveedor (05).';
    END IF;
    IF to_regprocedure('public.fn_fdi_compra_aportes(bigint)') IS NULL
       OR to_regprocedure('public.fn_fdi_compra_pagar(bigint,numeric)') IS NULL
       OR to_regprocedure('public.fn_fdi_compra_anular(bigint,text)') IS NULL THEN
        RAISE EXCEPTION '11: faltan aportes/pagar/anular (07).';
    END IF;
END;
$pre$;

ALTER TABLE public.fdi_dat_compra_aporte
    DROP CONSTRAINT IF EXISTS fdi_dat_compra_aporte_naturaleza_check;
ALTER TABLE public.fdi_dat_compra_aporte
    ADD CONSTRAINT fdi_dat_compra_aporte_naturaleza_check
    CHECK (naturaleza IN ('anticipo', 'pasivo', 'capital', 'credito_proveedor'));

CREATE OR REPLACE FUNCTION public._fdi_compra_aportar_credito(
    p_id_compra bigint,
    p_monto     numeric
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_c         record;
    v_inv       record;
    v_suma_pct  numeric := 0;
    v_n         int := 0;
    v_i         int := 0;
    v_parte     numeric;
    v_asignado  numeric := 0;
    v_ids       bigint[] := ARRAY[]::bigint[];
    v_id        bigint;
BEGIN
    IF p_monto IS NULL OR p_monto <= 0 THEN
        RETURN jsonb_build_object('status', 'ok', 'aportes', '[]'::jsonb, 'monto', 0);
    END IF;

    SELECT * INTO v_c FROM public.fdi_dat_compra WHERE id = p_id_compra FOR UPDATE;
    IF v_c.id IS NULL THEN
        RAISE EXCEPTION 'Compra % no encontrada', p_id_compra USING ERRCODE = 'P0002';
    END IF;
    IF v_c.modo_liquidacion <> 'inversores' THEN
        RETURN jsonb_build_object('status', 'ok', 'aportes', '[]'::jsonb, 'monto', 0);
    END IF;

    SELECT COALESCE(sum(i.porcentaje), 0), count(*)
      INTO v_suma_pct, v_n
      FROM public.fdi_dat_inversor i
     WHERE i.id_tienda = v_c.id_tienda
       AND i.activo IS TRUE
       AND i.porcentaje > 0;

    IF v_n = 0 OR v_suma_pct <= 0 THEN
        RAISE EXCEPTION
            'La compra #% usa crédito en modo inversores: hace falta al menos un inversor activo con porcentaje',
            v_c.numero_compra USING ERRCODE = '22023';
    END IF;

    FOR v_inv IN
        SELECT i.id, i.porcentaje
          FROM public.fdi_dat_inversor i
         WHERE i.id_tienda = v_c.id_tienda
           AND i.activo IS TRUE
           AND i.porcentaje > 0
         ORDER BY i.porcentaje DESC, i.id
    LOOP
        v_i := v_i + 1;
        IF v_i = v_n THEN
            v_parte := round(p_monto - v_asignado, 2);
        ELSE
            v_parte := round(p_monto * v_inv.porcentaje / v_suma_pct, 2);
        END IF;
        IF v_parte <= 0 THEN
            CONTINUE;
        END IF;

        INSERT INTO public.fdi_dat_compra_aporte (
            id_compra, id_tienda, id_inversor, naturaleza, moneda, monto,
            tasa_a_total, observacion, created_by
        ) VALUES (
            p_id_compra, v_c.id_tienda, v_inv.id, 'credito_proveedor',
            v_c.moneda_total, v_parte, 1,
            'Aporte por crédito del proveedor ('
                || btrim(to_char(v_inv.porcentaje, 'FM999999990.##')) || ' %)',
            auth.uid()
        ) RETURNING id INTO v_id;

        v_ids := v_ids || v_id;
        v_asignado := v_asignado + v_parte;
    END LOOP;

    IF round(v_asignado, 2) <> round(p_monto, 2) THEN
        RAISE EXCEPTION 'El reparto del crédito (%) no cuadra con el monto (%)',
            v_asignado, p_monto USING ERRCODE = '22023';
    END IF;

    RETURN jsonb_build_object(
        'status', 'ok',
        'monto', p_monto,
        'aportes', to_jsonb(v_ids)
    );
END;
$function$;

REVOKE ALL ON FUNCTION public._fdi_compra_aportar_credito(bigint, numeric)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._fdi_compra_aportar_credito(bigint, numeric)
    TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.fn_fdi_compra_usar_credito_proveedor(
    p_id_compra bigint,
    p_monto numeric
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_c       record;
    v_saldo   numeric;
    v_ya      numeric;
    v_id      bigint;
    v_estado  text;
    v_aportes jsonb;
BEGIN
    IF p_monto IS NULL OR p_monto <= 0 OR p_monto <> round(p_monto, 2) THEN
        RAISE EXCEPTION 'El monto del crédito debe ser mayor que cero y de dos decimales'
            USING ERRCODE = '22023';
    END IF;
    SELECT * INTO v_c FROM public.fdi_dat_compra WHERE id = p_id_compra FOR UPDATE;
    IF v_c.id IS NULL THEN
        RAISE EXCEPTION 'Compra % no encontrada', p_id_compra USING ERRCODE = 'P0002';
    END IF;
    IF auth.uid() IS NOT NULL
       AND NOT COALESCE(public.fn_user_is_gerente_or_superadmin(v_c.id_tienda), false) THEN
        RAISE EXCEPTION 'Solo gerente o superadmin' USING ERRCODE = '42501';
    END IF;
    IF v_c.estado <> 'creada' THEN
        RAISE EXCEPTION 'El crédito se aplica en una compra creada (actual: %)', v_c.estado
            USING ERRCODE = '22023';
    END IF;

    SELECT saldo INTO v_saldo
      FROM public.fdi_v_proveedor_credito
     WHERE id_tienda = v_c.id_tienda
       AND id_proveedor = v_c.id_proveedor
       AND moneda = v_c.moneda_total;
    IF COALESCE(v_saldo, 0) < p_monto THEN
        RAISE EXCEPTION 'El crédito del proveedor no alcanza: hay % y se usan %',
            COALESCE(v_saldo, 0), p_monto USING ERRCODE = '22023';
    END IF;

    SELECT COALESCE(sum(monto_eq_total), 0) INTO v_ya
      FROM public.fdi_dat_compra_pago WHERE id_compra = p_id_compra;
    IF v_ya + p_monto > v_c.total_financiado THEN
        RAISE EXCEPTION 'El crédito más lo ya pagado (%) pasa el total %',
            v_ya + p_monto, v_c.total_financiado USING ERRCODE = '22023';
    END IF;

    INSERT INTO public.fdi_dat_proveedor_credito (
        id_tienda, id_proveedor, id_compra, moneda, tipo, monto, created_by
    ) VALUES (
        v_c.id_tienda, v_c.id_proveedor, p_id_compra, v_c.moneda_total,
        'consumo', p_monto, auth.uid()
    ) RETURNING id INTO v_id;

    INSERT INTO public.fdi_dat_compra_pago (
        id_compra, id_tienda, moneda, monto, tasa_a_total, monto_eq_total,
        origen, created_by
    ) VALUES (
        p_id_compra, v_c.id_tienda, v_c.moneda_total, p_monto, 1, p_monto,
        'wallet_proveedor', auth.uid()
    );

    v_aportes := public._fdi_compra_aportar_credito(p_id_compra, p_monto);

    IF v_ya + p_monto = v_c.total_financiado THEN
        UPDATE public.fdi_dat_compra
           SET estado = 'pagada', updated_at = now()
         WHERE id = p_id_compra;
        INSERT INTO public.fdi_hist_estado_compra (
            id_compra, id_tienda, estado_anterior, estado_nuevo, origen, motivo, created_by
        ) VALUES (
            p_id_compra, v_c.id_tienda, 'creada', 'pagada', 'automatico',
            'Pago con crédito del proveedor', auth.uid()
        );
        v_estado := 'pagada';
    ELSE
        v_estado := 'creada';
    END IF;

    RETURN jsonb_build_object(
        'status', 'ok',
        'id', v_id,
        'id_compra', p_id_compra,
        'monto', p_monto,
        'estado', v_estado,
        'faltante', GREATEST(v_c.total_financiado - (v_ya + p_monto), 0),
        'aportes_credito', v_aportes
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.fn_fdi_compra_usar_credito_proveedor(bigint, numeric)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_fdi_compra_usar_credito_proveedor(bigint, numeric)
    TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.fn_fdi_compra_aportes(p_id_compra bigint)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_c              record;
    v_vigente        numeric := 0;
    v_devuelto       numeric := 0;
    v_credito        numeric := 0;
    v_aportado_efec  numeric := 0;
    v_faltante       numeric := 0;
    v_pct            numeric := 0;
    v_motivo         text;
    v_aportes        jsonb := '[]'::jsonb;
    v_credito_aportes numeric := 0;
BEGIN
    SELECT * INTO v_c FROM public.fdi_dat_compra WHERE id = p_id_compra;
    IF v_c.id IS NULL THEN
        RAISE EXCEPTION 'Compra % no encontrada', p_id_compra USING ERRCODE = 'P0002';
    END IF;
    IF auth.uid() IS NOT NULL
       AND NOT COALESCE(public.fn_user_can_access_tienda(v_c.id_tienda), false) THEN
        RAISE EXCEPTION 'Sin acceso a la compra %', p_id_compra USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(sum(a.monto_eq_total) FILTER (WHERE a.estado = 'aportado'), 0),
           COALESCE(sum(a.monto_eq_total) FILTER (WHERE a.estado = 'devuelto'), 0),
           COALESCE(sum(a.monto_eq_total) FILTER (
               WHERE a.estado = 'aportado' AND a.naturaleza = 'credito_proveedor'), 0),
           COALESCE(sum(a.monto_eq_total) FILTER (
               WHERE a.estado = 'aportado' AND a.naturaleza <> 'credito_proveedor'), 0)
      INTO v_vigente, v_devuelto, v_credito_aportes, v_aportado_efec
      FROM public.fdi_dat_compra_aporte a
     WHERE a.id_compra = p_id_compra;

    SELECT COALESCE(sum(p.monto_eq_total), 0) INTO v_credito
      FROM public.fdi_dat_compra_pago p
     WHERE p.id_compra = p_id_compra AND p.origen = 'wallet_proveedor';

    -- Preferir aportes de crédito (atribuidos). Si solo hay wallet legado, descontar.
    IF v_credito_aportes > 0 THEN
        v_credito := v_credito_aportes;
        v_faltante := GREATEST(v_c.total_financiado - v_vigente, 0);
    ELSE
        v_faltante := GREATEST(v_c.total_financiado - v_vigente - v_credito, 0);
    END IF;

    IF v_c.total_financiado > 0 THEN
        v_pct := round((v_c.total_financiado - v_faltante) / v_c.total_financiado * 100, 2);
    END IF;

    SELECT COALESCE(jsonb_agg(jsonb_build_object(
               'id', a.id,
               'id_inversor', a.id_inversor,
               'inversor', i.nombre,
               'porcentaje_inversor', i.porcentaje,
               'naturaleza', a.naturaleza,
               'moneda', a.moneda,
               'monto', a.monto,
               'tasa_a_total', a.tasa_a_total,
               'monto_eq_total', a.monto_eq_total,
               'tasa_interes', a.tasa_interes,
               'interes_estimado',
                   round(a.monto_eq_total * COALESCE(a.tasa_interes, 0), 2),
               'comprobante', a.comprobante,
               'observacion', a.observacion,
               'estado', a.estado,
               'devuelto_at', a.devuelto_at,
               'motivo_devolucion', a.motivo_devolucion,
               'created_at', a.created_at
           ) ORDER BY a.id), '[]'::jsonb)
      INTO v_aportes
      FROM public.fdi_dat_compra_aporte a
      JOIN public.fdi_dat_inversor i ON i.id = a.id_inversor
     WHERE a.id_compra = p_id_compra;

    v_motivo := CASE
        WHEN v_c.modo_liquidacion <> 'inversores'
             THEN 'La compra se liquida con el fondo'
        WHEN v_c.estado = 'pagada' THEN 'La compra ya está pagada'
        WHEN v_c.estado IN ('entrega_parcial','completada')
             THEN 'La compra ya está pagada'
        WHEN v_c.estado = 'cancelada' THEN 'La compra está cancelada'
        WHEN v_c.estado = 'anulada' THEN 'La compra está anulada'
        WHEN v_c.estado <> 'creada'
             THEN 'La compra está en estado ' || v_c.estado
        WHEN v_c.total_financiado <= 0
             THEN 'La compra no tiene total a financiar'
        WHEN v_faltante > 0
             THEN 'Faltan ' || btrim(to_char(v_faltante, 'FM999999999990.00'))
                  || ' ' || v_c.moneda_total
        ELSE NULL
    END;

    RETURN jsonb_build_object(
        'id_compra',            p_id_compra,
        'modo_liquidacion',     v_c.modo_liquidacion,
        'estado',               v_c.estado,
        'moneda',               v_c.moneda_total,
        'total',                v_c.total_financiado,
        'aportado',             v_vigente,
        'aportado_efectivo',    v_aportado_efec,
        'credito_aplicado',     v_credito,
        'devuelto',             v_devuelto,
        'faltante',             v_faltante,
        'pct',                  v_pct,
        'puede_registrar',      (v_c.estado = 'creada'
                                  AND v_c.total_financiado > 0
                                  AND v_faltante > 0),
        'puede_devolver',       (v_c.estado IN ('creada','pagada')
                                  AND v_vigente > 0),
        'puede_pagar',          (v_motivo IS NULL),
        'motivo_bloqueo',       v_motivo,
        'aportes',              v_aportes
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.fn_fdi_compra_aportes(bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_fdi_compra_aportes(bigint) TO authenticated;

-- Pagar: no insertar pago por aportes de crédito (ya está wallet_proveedor).
DO $patch_pagar$
DECLARE
    v text;
    v_nueva text;
    v_old text :=
        '        LOOP' || E'\n' ||
        '            -- Sin cuenta, sin medio de pago y sin movimiento: el aporte es dinero' || E'\n' ||
        '            -- del inversor, no del fondo.' || E'\n' ||
        '            INSERT INTO public.fdi_dat_compra_pago (';
    v_new text :=
        '        LOOP' || E'\n' ||
        '            -- El crédito ya tiene pago wallet_proveedor: no se duplica.' || E'\n' ||
        '            IF v_a.naturaleza = ''credito_proveedor'' THEN' || E'\n' ||
        '                CONTINUE;' || E'\n' ||
        '            END IF;' || E'\n' ||
        '            -- Sin cuenta, sin medio de pago y sin movimiento: el aporte es dinero' || E'\n' ||
        '            -- del inversor, no del fondo.' || E'\n' ||
        '            INSERT INTO public.fdi_dat_compra_pago (';
BEGIN
    v := pg_get_functiondef('public.fn_fdi_compra_pagar(bigint,numeric)'::regprocedure);
    v := replace(v, E'\r\n', E'\n');
    IF position('credito_proveedor' IN v) = 0 THEN
        v_nueva := replace(v, v_old, v_new);
        IF v_nueva = v THEN
            RAISE EXCEPTION '11: no encontré el bucle de aportes en fn_fdi_compra_pagar';
        END IF;
        EXECUTE v_nueva;
    END IF;
END;
$patch_pagar$;

-- Registrar: el cliente no puede inventar naturaleza credito_proveedor.
DO $patch_reg$
DECLARE
    v text;
    v_nueva text;
BEGIN
    v := pg_get_functiondef(
        'public.fn_fdi_compra_aporte_registrar(bigint,bigint,text,numeric,numeric,text,numeric,text,text,uuid)'::regprocedure);
    v := replace(v, E'\r\n', E'\n');
    IF position('credito_proveedor solo lo registra' IN v) = 0 THEN
        v_nueva := replace(
            v,
            'v_nat := lower(btrim(COALESCE(p_naturaleza, ''anticipo'')));',
            'v_nat := lower(btrim(COALESCE(p_naturaleza, ''anticipo'')));' || E'\n' ||
            '    IF v_nat = ''credito_proveedor'' THEN' || E'\n' ||
            '        RAISE EXCEPTION ''El aporte por crédito del proveedor solo lo registra el servidor al usar el crédito''' || E'\n' ||
            '            USING ERRCODE = ''22023'';' || E'\n' ||
            '    END IF;'
        );
        IF v_nueva = v THEN
            RAISE EXCEPTION '11: no pude enganchar la guarda en aporte_registrar';
        END IF;
        EXECUTE v_nueva;
    END IF;
END;
$patch_reg$;

-- Anular: saltar wallet_proveedor y revertir consumo de crédito.
DO $patch_anular$
DECLARE
    v text;
    v_nueva text;
    v_old text :=
        '        IF v_p.origen = ''aporte'' THEN' || E'\n' ||
        '            CONTINUE;' || E'\n' ||
        '        END IF;';
    v_new text :=
        '        IF v_p.origen IN (''aporte'', ''wallet_proveedor'') THEN' || E'\n' ||
        '            CONTINUE;' || E'\n' ||
        '        END IF;';
BEGIN
    v := pg_get_functiondef('public.fn_fdi_compra_anular(bigint,text)'::regprocedure);
    v := replace(v, E'\r\n', E'\n');
    IF position('''wallet_proveedor''' IN v) = 0
       OR position('IN (''aporte'', ''wallet_proveedor'')' IN v) = 0 THEN
        v_nueva := replace(v, v_old, v_new);
        IF v_nueva = v THEN
            RAISE EXCEPTION '11: no encontré el CONTINUE de aportes en anular';
        END IF;
        -- Revertir consumo de crédito antes del UPDATE a anulada.
        IF position('DELETE FROM public.fdi_dat_proveedor_credito' IN v_nueva) = 0 THEN
            v_nueva := replace(
                v_nueva,
                '    UPDATE public.fdi_dat_compra SET estado = ''anulada'', updated_at = now()' || E'\n' ||
                '     WHERE id = p_id_compra;',
                '    DELETE FROM public.fdi_dat_proveedor_credito' || E'\n' ||
                '     WHERE id_compra = p_id_compra AND tipo = ''consumo'';' || E'\n\n' ||
                '    UPDATE public.fdi_dat_compra SET estado = ''anulada'', updated_at = now()' || E'\n' ||
                '     WHERE id = p_id_compra;'
            );
            IF position('DELETE FROM public.fdi_dat_proveedor_credito' IN v_nueva) = 0 THEN
                RAISE EXCEPTION '11: no pude enganchar la reversión del crédito en anular';
            END IF;
        END IF;
        EXECUTE v_nueva;
    END IF;
END;
$patch_anular$;

DO $verify$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
         WHERE conrelid = 'public.fdi_dat_compra_aporte'::regclass
           AND contype = 'c'
           AND pg_get_constraintdef(oid) LIKE '%credito_proveedor%'
    ) THEN
        RAISE EXCEPTION '11: el check de naturaleza no admite credito_proveedor';
    END IF;
    IF to_regprocedure('public._fdi_compra_aportar_credito(bigint,numeric)') IS NULL THEN
        RAISE EXCEPTION '11: falta _fdi_compra_aportar_credito';
    END IF;
    IF position('credito_aplicado' IN
        (SELECT prosrc FROM pg_proc WHERE oid = 'public.fn_fdi_compra_aportes(bigint)'::regprocedure)
    ) = 0 THEN
        RAISE EXCEPTION '11: fn_fdi_compra_aportes no expone credito_aplicado';
    END IF;
END;
$verify$;

COMMIT;
