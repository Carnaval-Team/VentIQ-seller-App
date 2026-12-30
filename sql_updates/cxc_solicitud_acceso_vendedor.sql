-- Parche: el vendedor del TPV puede leer config CxC, asegurar cliente,
-- crear/sincronizar solicitud y consultar su estado.
-- `fn_user_can_access_tienda` no incluye vendedor; las RPC del TPV deben
-- usar `fn_cxc_usuario_tpv_tienda`.
-- Idempotente. Aplicar en newa después de cxc_solicitud_aprobacion.sql.
-- No aplicar en main desde el agente.

BEGIN;

CREATE OR REPLACE FUNCTION public.fn_cxc_importe_venta(p_id_operacion bigint)
RETURNS numeric
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
  SELECT COALESCE(
    NULLIF(ov.importe_total, 0),
    (
      SELECT SUM(COALESCE(ep.importe_neto_cup_equivalente, ep.importe, 0))
        FROM public.app_dat_extraccion_productos ep
       WHERE ep.id_operacion = ov.id_operacion
    ),
    0
  )
  FROM public.app_dat_operacion_venta ov
  WHERE ov.id_operacion = p_id_operacion;
$$;

CREATE OR REPLACE FUNCTION public.fn_cxc_usuario_tpv_tienda(p_id_tienda bigint)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.app_dat_vendedor v
     WHERE v.uuid = auth.uid()
       AND v.id_tpv IN (SELECT t.id FROM public.app_dat_tpv t WHERE t.id_tienda = p_id_tienda)
  ) OR EXISTS (
    SELECT 1 FROM public.app_dat_almacenero a
     WHERE a.uuid = auth.uid()
       AND a.id_almacen IN (SELECT al.id FROM public.app_dat_almacen al WHERE al.id_tienda = p_id_tienda)
  ) OR COALESCE(public.fn_user_can_access_tienda(p_id_tienda), false);
$$;

GRANT EXECUTE ON FUNCTION public.fn_cxc_usuario_tpv_tienda(bigint) TO authenticated;

DROP POLICY IF EXISTS app_dat_cxc_solicitud_select ON public.app_dat_cxc_solicitud;
CREATE POLICY app_dat_cxc_solicitud_select
  ON public.app_dat_cxc_solicitud
  FOR SELECT
  TO authenticated
  USING (public.fn_cxc_usuario_tpv_tienda(id_tienda));

CREATE OR REPLACE FUNCTION public.fn_cxc_tpv_config_leer(p_id_tpv bigint)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_row public.app_dat_tpv%ROWTYPE;
BEGIN
  SELECT * INTO v_row FROM public.app_dat_tpv WHERE id = p_id_tpv;
  IF v_row.id IS NULL THEN
    RAISE EXCEPTION 'TPV_NO_ENCONTRADO';
  END IF;
  IF NOT COALESCE(public.fn_cxc_usuario_tpv_tienda(v_row.id_tienda), false) THEN
    RAISE EXCEPTION 'SIN_ACCESO_TIENDA';
  END IF;
  RETURN jsonb_build_object(
    'id_tpv', v_row.id,
    'id_tienda', v_row.id_tienda,
    'puede_crear_solicitud_cxc', COALESCE(v_row.puede_crear_solicitud_cxc, false),
    'llave_maestra_cxc', v_row.llave_maestra_cxc,
    'tiene_llave', v_row.llave_maestra_cxc IS NOT NULL
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_cxc_asegurar_cliente(
  p_id_tienda bigint,
  p_nombre text,
  p_telefono text DEFAULT NULL
)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_nombre text := trim(COALESCE(p_nombre, ''));
  v_codigo text;
  v_id bigint;
  v_bloqueado boolean;
BEGIN
  IF NOT COALESCE(public.fn_cxc_usuario_tpv_tienda(p_id_tienda), false) THEN
    RAISE EXCEPTION 'SIN_ACCESO_TIENDA';
  END IF;
  IF v_nombre = '' THEN
    RAISE EXCEPTION 'CLIENTE_CXC_NOMBRE_REQUERIDO';
  END IF;
  v_codigo := 'CLI' || substr(md5(lower(v_nombre) || '|' || p_id_tienda::text), 1, 13);

  SELECT c.id, c.bloqueado_cxc INTO v_id, v_bloqueado
    FROM public.app_dat_cliente_cxc c
   WHERE c.id_tienda = p_id_tienda
     AND c.codigo_cliente = v_codigo;

  IF v_id IS NULL THEN
    INSERT INTO public.app_dat_cliente_cxc (
      id_tienda, codigo_cliente, nombre_completo, telefono
    ) VALUES (
      p_id_tienda, v_codigo, v_nombre, NULLIF(trim(COALESCE(p_telefono, '')), '')
    )
    RETURNING id INTO v_id;
  ELSIF v_bloqueado THEN
    RAISE EXCEPTION 'CLIENTE_CXC_BLOQUEADO';
  END IF;

  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_cxc_solicitud_crear(
  p_id_operacion bigint,
  p_id_cliente_cxc bigint,
  p_id_tpv bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_tienda bigint;
  v_tpv public.app_dat_tpv%ROWTYPE;
  v_monto numeric;
  v_id bigint;
  v_existente public.app_dat_cxc_solicitud%ROWTYPE;
BEGIN
  SELECT o.id_tienda INTO v_tienda
    FROM public.app_dat_operaciones o
   WHERE o.id = p_id_operacion;
  IF v_tienda IS NULL THEN
    RAISE EXCEPTION 'OPERACION_NO_ENCONTRADA';
  END IF;
  IF NOT COALESCE(public.fn_cxc_usuario_tpv_tienda(v_tienda), false) THEN
    RAISE EXCEPTION 'SIN_ACCESO_TIENDA';
  END IF;

  SELECT * INTO v_tpv FROM public.app_dat_tpv WHERE id = p_id_tpv;
  IF v_tpv.id IS NULL OR v_tpv.id_tienda <> v_tienda THEN
    RAISE EXCEPTION 'TPV_NO_ENCONTRADO';
  END IF;
  IF NOT COALESCE(v_tpv.puede_crear_solicitud_cxc, false) THEN
    RAISE EXCEPTION 'TPV_SIN_SOLICITUD_CXC';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.app_dat_cliente_cxc c
     WHERE c.id = p_id_cliente_cxc AND c.id_tienda = v_tienda
  ) THEN
    RAISE EXCEPTION 'CLIENTE_CXC_NO_ENCONTRADO';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.app_dat_cliente_cxc c
     WHERE c.id = p_id_cliente_cxc AND c.bloqueado_cxc
  ) THEN
    RAISE EXCEPTION 'CLIENTE_CXC_BLOQUEADO';
  END IF;

  SELECT * INTO v_existente
    FROM public.app_dat_cxc_solicitud
   WHERE id_operacion = p_id_operacion;
  IF v_existente.id IS NOT NULL THEN
    RETURN jsonb_build_object(
      'id', v_existente.id,
      'estado', v_existente.estado,
      'via', v_existente.via
    );
  END IF;

  v_monto := public.fn_cxc_importe_venta(p_id_operacion);
  IF v_monto IS NULL OR v_monto <= 0 THEN
    RAISE EXCEPTION 'MONTO_CXC_INVALIDO';
  END IF;

  UPDATE public.app_dat_operacion_venta
     SET es_pagada = false,
         id_cliente_cxc = p_id_cliente_cxc
   WHERE id_operacion = p_id_operacion;

  INSERT INTO public.app_dat_cxc_solicitud (
    id_tienda, id_tpv, id_operacion, id_cliente_cxc, monto,
    estado, via, solicitado_por
  ) VALUES (
    v_tienda, p_id_tpv, p_id_operacion, p_id_cliente_cxc, v_monto,
    'pendiente', 'online', auth.uid()
  )
  RETURNING id INTO v_id;

  PERFORM public.fn_cxc_notificar_solicitud(v_id);

  RETURN jsonb_build_object('id', v_id, 'estado', 'pendiente', 'via', 'online');
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_cxc_solicitud_offline(
  p_id_operacion bigint,
  p_id_cliente_cxc bigint,
  p_id_tpv bigint,
  p_autorizado_por_nombre text,
  p_llave_hash text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_tienda bigint;
  v_tpv public.app_dat_tpv%ROWTYPE;
  v_monto numeric;
  v_id bigint;
  v_nombre text := trim(COALESCE(p_autorizado_por_nombre, ''));
  v_existente public.app_dat_cxc_solicitud%ROWTYPE;
BEGIN
  SELECT o.id_tienda INTO v_tienda
    FROM public.app_dat_operaciones o
   WHERE o.id = p_id_operacion;
  IF v_tienda IS NULL THEN
    RAISE EXCEPTION 'OPERACION_NO_ENCONTRADA';
  END IF;
  IF NOT COALESCE(public.fn_cxc_usuario_tpv_tienda(v_tienda), false) THEN
    RAISE EXCEPTION 'SIN_ACCESO_TIENDA';
  END IF;
  IF v_nombre = '' THEN
    RAISE EXCEPTION 'AUTORIZADOR_NOMBRE_REQUERIDO';
  END IF;

  SELECT * INTO v_tpv FROM public.app_dat_tpv WHERE id = p_id_tpv;
  IF v_tpv.id IS NULL OR v_tpv.id_tienda <> v_tienda THEN
    RAISE EXCEPTION 'TPV_NO_ENCONTRADO';
  END IF;
  IF NOT COALESCE(v_tpv.puede_crear_solicitud_cxc, false) THEN
    RAISE EXCEPTION 'TPV_SIN_SOLICITUD_CXC';
  END IF;
  IF v_tpv.llave_maestra_cxc IS NULL
     OR v_tpv.llave_maestra_cxc <> lower(trim(COALESCE(p_llave_hash, ''))) THEN
    RAISE EXCEPTION 'LLAVE_CXC_INVALIDA';
  END IF;

  SELECT * INTO v_existente
    FROM public.app_dat_cxc_solicitud
   WHERE id_operacion = p_id_operacion;
  IF v_existente.id IS NOT NULL THEN
    RETURN jsonb_build_object(
      'id', v_existente.id,
      'estado', v_existente.estado,
      'via', v_existente.via,
      'autorizado_por_nombre', v_existente.autorizado_por_nombre
    );
  END IF;

  v_monto := public.fn_cxc_importe_venta(p_id_operacion);
  IF v_monto IS NULL OR v_monto <= 0 THEN
    RAISE EXCEPTION 'MONTO_CXC_INVALIDO';
  END IF;

  UPDATE public.app_dat_operacion_venta
     SET es_pagada = false,
         id_cliente_cxc = p_id_cliente_cxc
   WHERE id_operacion = p_id_operacion;

  INSERT INTO public.app_dat_cxc_solicitud (
    id_tienda, id_tpv, id_operacion, id_cliente_cxc, monto,
    estado, via, solicitado_por,
    autorizado_por_nombre, autorizado_en
  ) VALUES (
    v_tienda, p_id_tpv, p_id_operacion, p_id_cliente_cxc, v_monto,
    'aprobada', 'offline_llave', auth.uid(),
    v_nombre, now()
  )
  RETURNING id INTO v_id;

  RETURN jsonb_build_object(
    'id', v_id,
    'estado', 'aprobada',
    'via', 'offline_llave',
    'autorizado_por_nombre', v_nombre
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_cxc_solicitud_por_operacion(p_id_operacion bigint)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_sol public.app_dat_cxc_solicitud%ROWTYPE;
BEGIN
  SELECT * INTO v_sol
    FROM public.app_dat_cxc_solicitud
   WHERE id_operacion = p_id_operacion;
  IF v_sol.id IS NULL THEN
    RETURN NULL;
  END IF;
  IF NOT COALESCE(public.fn_cxc_usuario_tpv_tienda(v_sol.id_tienda), false) THEN
    RAISE EXCEPTION 'SIN_ACCESO_TIENDA';
  END IF;
  RETURN jsonb_build_object(
    'id', v_sol.id,
    'estado', v_sol.estado,
    'via', v_sol.via,
    'autorizado_por_nombre', v_sol.autorizado_por_nombre,
    'autorizado_en', v_sol.autorizado_en,
    'motivo_denegacion', v_sol.motivo_denegacion,
    'monto', v_sol.monto
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.fn_cxc_tpv_config_leer(bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_asegurar_cliente(bigint, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_solicitud_crear(bigint, bigint, bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_solicitud_offline(bigint, bigint, bigint, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_solicitud_por_operacion(bigint) TO authenticated;

COMMIT;
