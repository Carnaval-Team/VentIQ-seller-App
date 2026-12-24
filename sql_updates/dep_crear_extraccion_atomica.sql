BEGIN;

ALTER TABLE public.dep_dat_deposito ADD COLUMN IF NOT EXISTS solicitud_id text;
CREATE UNIQUE INDEX IF NOT EXISTS dep_deposito_solicitud_uq
ON public.dep_dat_deposito (idtienda, solicitud_id) WHERE solicitud_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.dep_crear_extraccion_atomica(
    p_idtienda integer,
    p_id_banco bigint,
    p_solicitud_id text,
    p_numero_deposito text,
    p_valor numeric,
    p_fecha_procesamiento date,
    p_id_tipo_extraccion bigint DEFAULT NULL,
    p_observacion text DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
DECLARE
    v_deposito public.dep_dat_deposito%ROWTYPE;
    v_saldo numeric;
    v_estado bigint;
BEGIN
    IF auth.uid() IS NULL OR NOT COALESCE(public.fn_user_can_access_tienda(p_idtienda::bigint), false) THEN
        RAISE EXCEPTION 'Sin acceso a la tienda' USING ERRCODE = '42501';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.app_dat_gerente WHERE uuid = auth.uid() AND id_tienda = p_idtienda)
       AND NOT EXISTS (SELECT 1 FROM public.app_dat_dueno WHERE uuid = auth.uid() AND id_tienda = p_idtienda)
       AND NOT EXISTS (SELECT 1 FROM public.app_dat_superadmin WHERE uuid = auth.uid() AND activo = true) THEN
        RAISE EXCEPTION 'Solo dueno, gerente o superadmin puede registrar extracciones' USING ERRCODE = '42501';
    END IF;
    IF p_solicitud_id IS NULL OR length(btrim(p_solicitud_id)) NOT BETWEEN 16 AND 128
       OR NULLIF(btrim(p_numero_deposito), '') IS NULL
       OR p_valor IS NULL OR p_valor <= 0 OR p_valor::text IN ('NaN','Infinity','-Infinity')
       OR p_valor <> round(p_valor, 2) OR p_fecha_procesamiento IS NULL THEN
        RAISE EXCEPTION 'Datos de extraccion invalidos' USING ERRCODE = '22023';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended(p_idtienda::text || ':' || p_solicitud_id, 0));
    SELECT * INTO v_deposito FROM public.dep_dat_deposito
    WHERE idtienda = p_idtienda AND solicitud_id = p_solicitud_id;
    IF FOUND THEN
        IF v_deposito.id_banco IS DISTINCT FROM p_id_banco
           OR v_deposito.numero_deposito IS DISTINCT FROM btrim(p_numero_deposito)
           OR v_deposito.valor IS DISTINCT FROM p_valor
           OR v_deposito.fecha_procesamiento IS DISTINCT FROM p_fecha_procesamiento
           OR v_deposito.id_tipo_extraccion IS DISTINCT FROM p_id_tipo_extraccion
           OR v_deposito.observacion IS DISTINCT FROM NULLIF(btrim(p_observacion), '') THEN
            RAISE EXCEPTION 'La solicitud ya existe con otros datos; conserve los datos originales para reintentar'
                USING ERRCODE = '22023';
        END IF;
        RETURN to_jsonb(v_deposito);
    END IF;

    PERFORM 1 FROM public.dep_dat_banco
    WHERE id = p_id_banco AND idtienda = p_idtienda AND activo = true FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Cuenta inexistente, inactiva o sin acceso' USING ERRCODE = '42501';
    END IF;
    IF EXISTS (SELECT 1 FROM public.dep_dat_deposito
               WHERE idtienda = p_idtienda AND id_banco = p_id_banco
                 AND btrim(numero_deposito) = btrim(p_numero_deposito)) THEN
        RAISE EXCEPTION 'Ya existe una extraccion con ese numero en esta cuenta' USING ERRCODE = '23505';
    END IF;
    SELECT saldo_disponible INTO v_saldo FROM public.dep_dat_saldo
    WHERE idtienda = p_idtienda AND id_banco = p_id_banco FOR UPDATE;
    IF NOT FOUND OR v_saldo IS NULL OR v_saldo < p_valor THEN
        RAISE EXCEPTION 'Saldo insuficiente' USING ERRCODE = '22023';
    END IF;
    SELECT id INTO v_estado FROM public.dep_nom_estado_deposito
    WHERE activo = true ORDER BY orden, id LIMIT 1;
    IF v_estado IS NULL THEN
        RAISE EXCEPTION 'No hay estado inicial configurado';
    END IF;

    INSERT INTO public.dep_dat_deposito
        (idtienda, id_banco, solicitud_id, numero_deposito, valor, fecha_procesamiento,
         id_estado, id_tipo_extraccion, observacion)
    VALUES (p_idtienda, p_id_banco, p_solicitud_id, btrim(p_numero_deposito), p_valor,
            p_fecha_procesamiento, v_estado, p_id_tipo_extraccion, NULLIF(btrim(p_observacion), ''))
    RETURNING * INTO v_deposito;

    UPDATE public.dep_dat_saldo SET saldo_disponible = v_saldo - p_valor, updated_at = now()
    WHERE idtienda = p_idtienda AND id_banco = p_id_banco;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'No se pudo actualizar el saldo' USING ERRCODE = '42501';
    END IF;
    INSERT INTO public.dep_hist_saldo
        (idtienda, id_banco, monto_anterior, monto_nuevo, diferencia, tipo_operacion, referencia)
    VALUES (p_idtienda, p_id_banco, v_saldo, v_saldo - p_valor, -p_valor,
            'descuento_deposito', 'Depósito #' || btrim(p_numero_deposito) || ': -$' || p_valor::text);
    INSERT INTO public.dep_hist_estado_deposito
        (id_deposito, id_estado_anterior, id_estado_nuevo, observacion)
    VALUES (v_deposito.id, v_estado, v_estado, 'Depósito creado');
    RETURN to_jsonb(v_deposito);
END;
$$;

REVOKE ALL ON FUNCTION public.dep_crear_extraccion_atomica(integer,bigint,text,text,numeric,date,bigint,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dep_crear_extraccion_atomica(integer,bigint,text,text,numeric,date,bigint,text) TO authenticated;

COMMIT;
