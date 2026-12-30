-- Parche: el monto de una CxC producto-v1 sale de las líneas cuando
-- app_dat_operacion_venta.importe_total queda NULL.
-- Idempotente. Aplicar en newa después de cxc_solicitud_aprobacion.sql,
-- cxc_solicitud_acceso_vendedor.sql y cxc_solicitud_notificacion.sql.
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

CREATE OR REPLACE FUNCTION public.fn_cxc_listar_clientes(p_id_tienda bigint)
RETURNS TABLE(
  id_cliente bigint,
  nombre_completo character varying,
  telefono character varying,
  codigo_cliente character varying,
  bloqueado_cxc boolean,
  saldo_pendiente numeric,
  ordenes_pendientes bigint,
  fecha_mas_antigua timestamp with time zone
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
  SELECT
    c.id,
    c.nombre_completo,
    c.telefono,
    c.codigo_cliente,
    c.bloqueado_cxc,
    SUM(public.fn_cxc_importe_venta(ov.id_operacion) - COALESCE(pv.abonado, 0)) AS saldo_pendiente,
    COUNT(DISTINCT ov.id_operacion) AS ordenes_pendientes,
    MIN(o.created_at) AS fecha_mas_antigua
  FROM public.app_dat_operacion_venta ov
  JOIN public.app_dat_operaciones o ON o.id = ov.id_operacion
  JOIN public.app_dat_cliente_cxc c ON c.id = ov.id_cliente_cxc
  LEFT JOIN LATERAL (
    SELECT SUM(pv.monto) AS abonado
    FROM public.app_dat_pago_venta pv
    WHERE pv.id_operacion_venta = ov.id_operacion
  ) pv ON true
  WHERE c.id_tienda = p_id_tienda
    AND ov.es_pagada = false
    AND ov.id_cliente_cxc IS NOT NULL
    AND public.fn_cxc_venta_en_cartera(ov.id_operacion)
  GROUP BY c.id, c.nombre_completo, c.telefono, c.codigo_cliente, c.bloqueado_cxc
  HAVING SUM(public.fn_cxc_importe_venta(ov.id_operacion) - COALESCE(pv.abonado, 0)) > 0
  ORDER BY saldo_pendiente DESC;
$$;

CREATE OR REPLACE FUNCTION public.fn_cxc_saldo_cliente(p_id_cliente bigint)
RETURNS numeric
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
  SELECT COALESCE(SUM(
    public.fn_cxc_importe_venta(ov.id_operacion) - COALESCE((
      SELECT SUM(pv.monto) FROM public.app_dat_pago_venta pv
      WHERE pv.id_operacion_venta = ov.id_operacion
    ), 0)
  ), 0)
  FROM public.app_dat_operacion_venta ov
  WHERE ov.id_cliente_cxc = p_id_cliente
    AND ov.es_pagada = false
    AND public.fn_cxc_venta_en_cartera(ov.id_operacion);
$$;

CREATE OR REPLACE FUNCTION public.fn_cxc_historial_cliente(p_id_cliente bigint)
RETURNS TABLE(
  id_operacion bigint,
  fecha timestamp with time zone,
  denominacion character varying,
  importe_total numeric,
  abonado numeric,
  saldo numeric,
  es_pagada boolean,
  solicitud_estado text,
  autorizado_por_nombre text
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
  SELECT
    ov.id_operacion,
    o.created_at AS fecha,
    ov.denominacion,
    public.fn_cxc_importe_venta(ov.id_operacion) AS importe_total,
    COALESCE(pv.abonado, 0) AS abonado,
    public.fn_cxc_importe_venta(ov.id_operacion) - COALESCE(pv.abonado, 0) AS saldo,
    ov.es_pagada,
    s.estado AS solicitud_estado,
    s.autorizado_por_nombre
  FROM public.app_dat_operacion_venta ov
  JOIN public.app_dat_operaciones o ON o.id = ov.id_operacion
  LEFT JOIN public.app_dat_cxc_solicitud s ON s.id_operacion = ov.id_operacion
  LEFT JOIN LATERAL (
    SELECT SUM(pv.monto) AS abonado
    FROM public.app_dat_pago_venta pv
    WHERE pv.id_operacion_venta = ov.id_operacion
  ) pv ON true
  WHERE ov.id_cliente_cxc = p_id_cliente
  ORDER BY o.created_at DESC;
$$;

CREATE OR REPLACE FUNCTION public.fn_cxc_registrar_liquidacion(
  p_id_cliente bigint,
  p_id_tienda bigint,
  p_monto numeric,
  p_id_medio_pago smallint,
  p_referencia character varying,
  p_creado_por uuid,
  p_observaciones text DEFAULT NULL::text,
  p_distribucion jsonb DEFAULT NULL::jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
AS $function$
DECLARE
  v_id_liquidacion bigint;
  v_restante numeric := p_monto;
  v_aplicado numeric;
  v_item jsonb;
  v_id_operacion bigint;
  v_monto_item numeric;
  v_saldo_venta numeric;
  v_total_aplicado numeric := 0;
  rec record;
BEGIN
  IF p_monto IS NULL OR p_monto <= 0 THEN
    RAISE EXCEPTION 'El monto a liquidar debe ser mayor que 0';
  END IF;

  INSERT INTO public.app_dat_liquidacion_cxc (
    id_cliente_cxc, id_tienda, monto_total, id_medio_pago,
    referencia_pago, observaciones, creado_por
  ) VALUES (
    p_id_cliente, p_id_tienda, p_monto, p_id_medio_pago,
    p_referencia, p_observaciones, p_creado_por
  ) RETURNING id INTO v_id_liquidacion;

  IF p_distribucion IS NOT NULL THEN
    FOR v_item IN SELECT * FROM jsonb_array_elements(p_distribucion) LOOP
      v_id_operacion := (v_item->>'id_operacion_venta')::bigint;
      v_monto_item := (v_item->>'monto')::numeric;
      IF v_monto_item IS NULL OR v_monto_item <= 0 THEN
        CONTINUE;
      END IF;

      INSERT INTO public.app_dat_pago_venta (
        id_operacion_venta, id_medio_pago, monto, referencia_pago,
        creado_por, importe_sin_descuento, id_liquidacion
      ) VALUES (
        v_id_operacion, p_id_medio_pago, v_monto_item, p_referencia,
        p_creado_por, v_monto_item, v_id_liquidacion
      );

      v_total_aplicado := v_total_aplicado + v_monto_item;

      UPDATE public.app_dat_operacion_venta ov
      SET es_pagada = (
        public.fn_cxc_importe_venta(ov.id_operacion) <= (
          SELECT SUM(pv.monto) FROM public.app_dat_pago_venta pv
          WHERE pv.id_operacion_venta = ov.id_operacion
        )
      )
      WHERE ov.id_operacion = v_id_operacion;
    END LOOP;
  ELSE
    FOR rec IN
      SELECT ov.id_operacion,
             public.fn_cxc_importe_venta(ov.id_operacion) - COALESCE((
               SELECT SUM(pv.monto) FROM public.app_dat_pago_venta pv
               WHERE pv.id_operacion_venta = ov.id_operacion
             ), 0) AS saldo
      FROM public.app_dat_operacion_venta ov
      JOIN public.app_dat_operaciones o ON o.id = ov.id_operacion
      WHERE ov.id_cliente_cxc = p_id_cliente
        AND ov.es_pagada = false
        AND o.id_tienda = p_id_tienda
      ORDER BY o.created_at ASC
    LOOP
      EXIT WHEN v_restante <= 0;
      v_saldo_venta := rec.saldo;
      IF v_saldo_venta <= 0 THEN
        CONTINUE;
      END IF;

      v_aplicado := LEAST(v_saldo_venta, v_restante);

      INSERT INTO public.app_dat_pago_venta (
        id_operacion_venta, id_medio_pago, monto, referencia_pago,
        creado_por, importe_sin_descuento, id_liquidacion
      ) VALUES (
        rec.id_operacion, p_id_medio_pago, v_aplicado, p_referencia,
        p_creado_por, v_aplicado, v_id_liquidacion
      );

      UPDATE public.app_dat_operacion_venta ov
      SET es_pagada = (v_aplicado >= v_saldo_venta)
      WHERE ov.id_operacion = rec.id_operacion;

      v_restante := v_restante - v_aplicado;
      v_total_aplicado := v_total_aplicado + v_aplicado;
    END LOOP;
  END IF;

  RETURN jsonb_build_object(
    'id_liquidacion', v_id_liquidacion,
    'monto_total', p_monto,
    'monto_aplicado', v_total_aplicado,
    'sobrante_sin_aplicar', p_monto - v_total_aplicado
  );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.fn_cxc_solicitud_crear(bigint, bigint, bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_solicitud_offline(bigint, bigint, bigint, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_listar_clientes(bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_saldo_cliente(bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_historial_cliente(bigint) TO authenticated;

COMMIT;
