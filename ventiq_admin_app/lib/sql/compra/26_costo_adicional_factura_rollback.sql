-- ============================================================================
-- 26_costo_adicional_factura_rollback.sql
-- Restaura el alta posterior de main: el costo nace sin subir total_financiado
-- y el historial vuelve a decir «queda por financiar».
-- No borra aportes ni pagos ya escritos por el alta nueva.
-- ============================================================================

BEGIN;

DROP FUNCTION IF EXISTS public.fn_fdi_compra_ajuste_agregar(bigint, bigint, text, numeric, text, boolean, uuid, jsonb, jsonb);

CREATE OR REPLACE FUNCTION public.fn_fdi_compra_modo_inmutable()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
    IF NEW.modo_liquidacion IS DISTINCT FROM OLD.modo_liquidacion THEN
        IF OLD.estado <> 'creada' THEN
            RAISE EXCEPTION 'El modo de liquidación de la compra #% no cambia fuera de creada (actual: %)',
                OLD.id, OLD.estado USING ERRCODE = '22023';
        END IF;
        IF EXISTS (SELECT 1 FROM public.fdi_dat_compra_aporte a WHERE a.id_compra = OLD.id)
           OR EXISTS (SELECT 1 FROM public.fdi_dat_compra_reserva r WHERE r.id_compra = OLD.id) THEN
            RAISE EXCEPTION 'La compra #% ya tiene dinero comprometido: no se cambia el modo de liquidación',
                OLD.id USING ERRCODE = '22023';
        END IF;
    END IF;

    IF NEW.total_financiado IS DISTINCT FROM OLD.total_financiado
       AND OLD.estado <> 'creada' THEN
        RAISE EXCEPTION 'El total financiado de la compra #% está congelado fuera de creada (actual: %)',
            OLD.id, OLD.estado USING ERRCODE = '22023';
    END IF;

    RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_fdi_aporte_validar()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
    v_modo      text;
    v_total     numeric;
    v_tienda    bigint;
    v_estado    text;
    v_vigentes  numeric;
    v_faltante  numeric;
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'Un aporte no se borra: devuélvalo (queda el rastro del dinero)'
            USING ERRCODE = '22023';
    END IF;

    SELECT c.modo_liquidacion, c.total_financiado, c.id_tienda, c.estado
      INTO v_modo, v_total, v_tienda, v_estado
      FROM public.fdi_dat_compra c
     WHERE c.id = NEW.id_compra
       FOR UPDATE OF c;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'La compra % no existe', NEW.id_compra USING ERRCODE = 'P0002';
    END IF;

    IF v_modo <> 'inversores' THEN
        RAISE EXCEPTION 'La compra #% se liquida con el fondo: no admite aportes de inversores',
            NEW.id_compra USING ERRCODE = '22023';
    END IF;

    IF NEW.id_tienda <> v_tienda THEN
        RAISE EXCEPTION 'El aporte es de la tienda % y la compra de la %',
            NEW.id_tienda, v_tienda USING ERRCODE = '42501';
    END IF;

    IF TG_OP = 'UPDATE' THEN
        IF NEW.id_compra    <> OLD.id_compra
           OR NEW.id_tienda <> OLD.id_tienda
           OR NEW.id_inversor <> OLD.id_inversor
           OR NEW.naturaleza  <> OLD.naturaleza
           OR NEW.moneda      <> OLD.moneda
           OR NEW.monto       <> OLD.monto
           OR NEW.tasa_a_total <> OLD.tasa_a_total
           OR NEW.tasa_interes IS DISTINCT FROM OLD.tasa_interes
           OR NEW.comprobante IS DISTINCT FROM OLD.comprobante
           OR NEW.created_at  <> OLD.created_at THEN
            RAISE EXCEPTION 'Un aporte registrado es inmutable: sólo cambia su estado a devuelto'
                USING ERRCODE = '22023';
        END IF;
        IF OLD.estado = 'devuelto' AND NEW.estado = 'aportado' THEN
            RAISE EXCEPTION 'Un aporte devuelto no se reactiva: registre uno nuevo'
                USING ERRCODE = '22023';
        END IF;
        RETURN NEW;
    END IF;

    IF v_estado <> 'creada' THEN
        RAISE EXCEPTION 'Sólo se aporta a una compra en estado creada (actual: %)', v_estado
            USING ERRCODE = '22023';
    END IF;

    IF NEW.tasa_interes IS NOT NULL AND NEW.naturaleza <> 'pasivo' THEN
        RAISE EXCEPTION 'Sólo un aporte con naturaleza pasivo devenga interés (recibido: %)',
            NEW.naturaleza USING ERRCODE = '22023';
    END IF;

    IF NEW.estado = 'aportado' THEN
        SELECT COALESCE(sum(a.monto_eq_total), 0) INTO v_vigentes
          FROM public.fdi_dat_compra_aporte a
         WHERE a.id_compra = NEW.id_compra
           AND a.estado = 'aportado';

        v_faltante := v_total - v_vigentes;
        IF NEW.monto_eq_total > v_faltante THEN
            RAISE EXCEPTION 'El aporte de % excede el faltante de la compra #% (faltan %)',
                NEW.monto_eq_total, NEW.id_compra, round(v_faltante, 2)
                USING ERRCODE = '22023';
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_fdi_compra_ajuste_agregar(
    p_id_compra bigint,
    p_id_tipo_costo bigint,
    p_base text DEFAULT 'global'::text,
    p_valor numeric DEFAULT NULL::numeric,
    p_reparto text DEFAULT 'valor'::text,
    p_afecta_inventario boolean DEFAULT true,
    p_idempotency_key uuid DEFAULT NULL::uuid
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_c      record;
    v_id     bigint;
    v_existe bigint;
    v_cant   numeric;
    v_monto  numeric;
BEGIN
    IF p_idempotency_key IS NOT NULL THEN
        SELECT id INTO v_existe FROM public.fdi_dat_compra_ajuste
         WHERE idempotency_key = p_idempotency_key;
        IF FOUND THEN
            RETURN jsonb_build_object('status', 'ok', 'id_ajuste', v_existe, 'duplicada', true);
        END IF;
    END IF;

    SELECT * INTO v_c FROM public.fdi_dat_compra WHERE id = p_id_compra FOR UPDATE;
    IF v_c.id IS NULL THEN
        RAISE EXCEPTION 'Compra % no encontrada', p_id_compra USING ERRCODE = 'P0002';
    END IF;
    IF auth.uid() IS NOT NULL
       AND NOT COALESCE(public.fn_user_is_gerente_or_superadmin(v_c.id_tienda), false) THEN
        RAISE EXCEPTION 'Solo gerente o superadmin' USING ERRCODE = '42501';
    END IF;
    IF v_c.estado NOT IN ('pagada', 'entrega_parcial', 'completada') THEN
        RAISE EXCEPTION 'El ajuste posterior al pago requiere una compra pagada (actual: %)', v_c.estado
            USING ERRCODE = '22023';
    END IF;
    IF p_base NOT IN ('global', 'porcentaje', 'unidad') THEN
        RAISE EXCEPTION 'Base de ajuste inválida: %', p_base USING ERRCODE = '22023';
    END IF;
    IF p_reparto NOT IN ('valor', 'peso', 'cantidad') THEN
        RAISE EXCEPTION 'Reparto inválido: %', p_reparto USING ERRCODE = '22023';
    END IF;
    IF p_valor IS NULL OR p_valor <= 0 THEN
        RAISE EXCEPTION 'El valor del ajuste debe ser > 0' USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.app_cont_tipo_costo WHERE id = p_id_tipo_costo) THEN
        RAISE EXCEPTION 'El tipo de costo % no existe', p_id_tipo_costo USING ERRCODE = 'P0002';
    END IF;

    SELECT COALESCE(sum(cantidad), 0) INTO v_cant
      FROM public.fdi_dat_compra_linea WHERE id_compra = p_id_compra;

    v_monto := CASE p_base
                 WHEN 'porcentaje' THEN round(v_c.total_mercancia * p_valor / 100, 2)
                 WHEN 'unidad'     THEN round(p_valor * v_cant, 2)
                 ELSE round(p_valor, 2)
               END;

    INSERT INTO public.fdi_dat_compra_ajuste (
        id_compra, id_tienda, id_tipo_costo, base, valor, reparto,
        monto_capitalizado, afecta_inventario, origen_pago, estado, idempotency_key
    ) VALUES (
        p_id_compra, v_c.id_tienda, p_id_tipo_costo, p_base, p_valor, 'cantidad',
        v_monto, COALESCE(p_afecta_inventario, true), 'fondo',
        CASE WHEN v_c.modo_liquidacion = 'inversores' THEN 'declarado' ELSE 'por_financiar' END, p_idempotency_key
    ) RETURNING id INTO v_id;

    PERFORM public.fn_fdi_compra_recalcular(p_id_compra);

    INSERT INTO public.fdi_hist_estado_compra
        (id_compra, id_tienda, estado_anterior, estado_nuevo, origen, motivo, created_by)
    VALUES (p_id_compra, v_c.id_tienda, v_c.estado, v_c.estado, 'automatico',
            format('Ajuste de costo #%s agregado por %s %s · queda por financiar',
                   v_id, v_monto, v_c.moneda_total), auth.uid());

    RETURN jsonb_build_object(
        'status', 'ok',
        'id_ajuste', v_id,
        'id_compra', p_id_compra,
        'monto_capitalizado', v_monto,
        'estado', 'por_financiar',
        'total_financiado', v_c.total_financiado);
END;
$$;

REVOKE ALL ON FUNCTION public.fn_fdi_compra_ajuste_agregar(bigint, bigint, text, numeric, text, boolean, uuid)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_fdi_compra_ajuste_agregar(bigint, bigint, text, numeric, text, boolean, uuid)
    TO authenticated, service_role;

COMMIT;

NOTIFY pgrst, 'reload schema';
