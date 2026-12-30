-- Parche: al confirmar una CxC la operación pasa a completada (estado 2)
-- y la deuda sigue en cartera (es_pagada = false, id_cliente_cxc).
-- Cubre aprobación online y autorización offline con llave.
-- También completa las CxC ya aprobadas que siguen en estado 1, para que
-- el turno abierto pueda cerrarse.
-- Idempotente. Aplicar en newa después de cxc_solicitud_aprobacion.sql,
-- cxc_solicitud_acceso_vendedor.sql, cxc_solicitud_notificacion.sql y
-- cxc_solicitud_monto_v1.sql. No aplicar en main desde el agente.

BEGIN;

CREATE OR REPLACE FUNCTION public.fn_cxc_completar_operacion_aprobada(p_id_operacion bigint)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_estado smallint;
  v_cliente bigint;
  v_cambio jsonb;
BEGIN
  SELECT ov.id_cliente_cxc
    INTO v_cliente
    FROM public.app_dat_operacion_venta ov
   WHERE ov.id_operacion = p_id_operacion;
  IF v_cliente IS NULL THEN
    RAISE EXCEPTION 'CXC_SIN_CLIENTE';
  END IF;

  SELECT e.estado
    INTO v_estado
    FROM public.app_dat_estado_operacion e
   WHERE e.id_operacion = p_id_operacion
   ORDER BY e.created_at DESC, e.id DESC
   LIMIT 1;

  IF v_estado IN (3, 4) THEN
    RAISE EXCEPTION 'CXC_OPERACION_ANULADA';
  END IF;
  IF COALESCE(v_estado, 1) = 2 THEN
    RETURN;
  END IF;

  v_cambio := public.fn_registrar_cambio_estado_operacion_mejorado(
    p_id_operacion,
    2::smallint,
    auth.uid()
  );
  IF v_cambio IS NULL
     OR COALESCE((v_cambio->>'success')::boolean, false) IS NOT TRUE THEN
    RAISE EXCEPTION 'NO_SE_PUDO_COMPLETAR_CXC: %',
      COALESCE(v_cambio->>'message', v_cambio::text);
  END IF;

  -- La cartera vive en es_pagada/id_cliente_cxc. Completar no cobra.
  UPDATE public.app_dat_operacion_venta
     SET es_pagada = false
   WHERE id_operacion = p_id_operacion
     AND id_cliente_cxc IS NOT NULL
     AND es_pagada IS DISTINCT FROM false;
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_cxc_solicitud_aprobar(p_id bigint)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_sol public.app_dat_cxc_solicitud%ROWTYPE;
  v_nombre text;
BEGIN
  SELECT * INTO v_sol FROM public.app_dat_cxc_solicitud WHERE id = p_id FOR UPDATE;
  IF v_sol.id IS NULL THEN
    RAISE EXCEPTION 'SOLICITUD_NO_ENCONTRADA';
  END IF;
  IF NOT COALESCE(public.fn_user_can_access_tienda(v_sol.id_tienda), false)
     OR NOT public.fn_cxc_puede_aprobar(v_sol.id_tienda) THEN
    RAISE EXCEPTION 'SIN_PERMISO_APROBAR_CXC';
  END IF;
  IF v_sol.estado = 'aprobada' THEN
    PERFORM public.fn_cxc_completar_operacion_aprobada(v_sol.id_operacion);
    RETURN jsonb_build_object('id', v_sol.id, 'estado', 'aprobada');
  END IF;
  IF v_sol.estado <> 'pendiente' THEN
    RAISE EXCEPTION 'SOLICITUD_NO_PENDIENTE';
  END IF;

  SELECT COALESCE(
           NULLIF(trim(COALESCE(t.nombres, '') || ' ' || COALESCE(t.apellidos, '')), ''),
           auth.uid()::text
         )
    INTO v_nombre
    FROM public.app_dat_trabajadores t
   WHERE t.uuid = auth.uid()
   LIMIT 1;
  IF v_nombre IS NULL THEN
    v_nombre := auth.uid()::text;
  END IF;

  UPDATE public.app_dat_cxc_solicitud
     SET estado = 'aprobada',
         autorizado_por_uuid = auth.uid(),
         autorizado_por_nombre = v_nombre,
         autorizado_en = now()
   WHERE id = p_id;

  PERFORM public.fn_cxc_completar_operacion_aprobada(v_sol.id_operacion);

  RETURN jsonb_build_object(
    'id', p_id,
    'estado', 'aprobada',
    'autorizado_por_nombre', v_nombre
  );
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
    IF v_existente.estado = 'aprobada' THEN
      PERFORM public.fn_cxc_completar_operacion_aprobada(p_id_operacion);
    END IF;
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

  PERFORM public.fn_cxc_completar_operacion_aprobada(p_id_operacion);

  RETURN jsonb_build_object(
    'id', v_id,
    'estado', 'aprobada',
    'via', 'offline_llave',
    'autorizado_por_nombre', v_nombre
  );
END;
$$;

DO $$
DECLARE
  r record;
BEGIN
  FOR r IN
    SELECT s.id_operacion
      FROM public.app_dat_cxc_solicitud s
      JOIN LATERAL (
        SELECT e.estado
          FROM public.app_dat_estado_operacion e
         WHERE e.id_operacion = s.id_operacion
         ORDER BY e.created_at DESC, e.id DESC
         LIMIT 1
      ) e ON true
     WHERE s.estado = 'aprobada'
       AND COALESCE(e.estado, 1) = 1
  LOOP
    PERFORM public.fn_cxc_completar_operacion_aprobada(r.id_operacion);
  END LOOP;
END;
$$;

GRANT EXECUTE ON FUNCTION public.fn_cxc_solicitud_aprobar(bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_solicitud_offline(bigint, bigint, bigint, text, text) TO authenticated;

COMMIT;
