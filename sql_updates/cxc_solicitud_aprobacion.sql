-- ============================================================================
-- Solicitudes de CxC con aprobación por TPV
-- ----------------------------------------------------------------------------
-- El TPV habilitado crea la venta como CxC y una solicitud pendiente.
-- Dueño, gerente y supervisor aprueban o deniegan. Denegar cancela la
-- operación (estado 3) por el camino que devuelve inventario.
-- Offline: el TPV envía el hash de la llave maestra, nunca el texto plano.
-- Idempotente. Aplicar en newa; main solo cuando el usuario lo ejecute.
-- ============================================================================

BEGIN;

ALTER TABLE public.app_dat_tpv
  ADD COLUMN IF NOT EXISTS puede_crear_solicitud_cxc boolean NOT NULL DEFAULT false;

ALTER TABLE public.app_dat_tpv
  ADD COLUMN IF NOT EXISTS llave_maestra_cxc text;

COMMENT ON COLUMN public.app_dat_tpv.puede_crear_solicitud_cxc IS
  'Si es true, este TPV puede crear solicitudes de cuenta por cobrar.';
COMMENT ON COLUMN public.app_dat_tpv.llave_maestra_cxc IS
  'Hash SHA-256 hex de la llave maestra CxC del TPV. Nunca se guarda el texto plano.';

CREATE TABLE IF NOT EXISTS public.app_dat_cxc_solicitud (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  id_tienda bigint NOT NULL REFERENCES public.app_dat_tienda(id),
  id_tpv bigint NOT NULL REFERENCES public.app_dat_tpv(id),
  id_operacion bigint NOT NULL REFERENCES public.app_dat_operaciones(id),
  id_cliente_cxc bigint NOT NULL REFERENCES public.app_dat_cliente_cxc(id),
  monto numeric NOT NULL CHECK (monto > 0),
  estado text NOT NULL DEFAULT 'pendiente'
    CHECK (estado IN ('pendiente', 'aprobada', 'denegada')),
  via text NOT NULL CHECK (via IN ('online', 'offline_llave')),
  solicitado_por uuid REFERENCES auth.users(id),
  autorizado_por_uuid uuid REFERENCES auth.users(id),
  autorizado_por_nombre text,
  autorizado_en timestamptz,
  motivo_denegacion text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT app_dat_cxc_solicitud_operacion_uk UNIQUE (id_operacion)
);

COMMENT ON TABLE public.app_dat_cxc_solicitud IS
  'Solicitud de venta a cuenta por cobrar. pendiente no entra a cartera; aprobada sí; denegada cancela la venta.';

CREATE INDEX IF NOT EXISTS idx_cxc_solicitud_tienda_estado
  ON public.app_dat_cxc_solicitud (id_tienda, estado);
CREATE INDEX IF NOT EXISTS idx_cxc_solicitud_cliente
  ON public.app_dat_cxc_solicitud (id_cliente_cxc);

ALTER TABLE public.app_dat_cxc_solicitud ENABLE ROW LEVEL SECURITY;

-- El TPV vende con usuario vendedor. `fn_user_can_access_tienda` solo mira
-- dueño/gerente/supervisor/auditor, así que el vendedor recibía SIN_ACCESO_TIENDA.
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

DROP POLICY IF EXISTS app_dat_cxc_solicitud_select ON public.app_dat_cxc_solicitud;
CREATE POLICY app_dat_cxc_solicitud_select
  ON public.app_dat_cxc_solicitud
  FOR SELECT
  TO authenticated
  USING (public.fn_cxc_usuario_tpv_tienda(id_tienda));

DROP POLICY IF EXISTS app_dat_cxc_solicitud_insert ON public.app_dat_cxc_solicitud;
CREATE POLICY app_dat_cxc_solicitud_insert
  ON public.app_dat_cxc_solicitud
  FOR INSERT
  TO authenticated
  WITH CHECK (public.fn_user_can_access_tienda(id_tienda));

DROP POLICY IF EXISTS app_dat_cxc_solicitud_update ON public.app_dat_cxc_solicitud;
CREATE POLICY app_dat_cxc_solicitud_update
  ON public.app_dat_cxc_solicitud
  FOR UPDATE
  TO authenticated
  USING (public.fn_user_can_access_tienda(id_tienda))
  WITH CHECK (public.fn_user_can_access_tienda(id_tienda));

-- ── Helpers de rol ─────────────────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.fn_cxc_puede_aprobar(p_id_tienda bigint)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.app_dat_dueno d
     WHERE d.id_tienda = p_id_tienda AND d.uuid = auth.uid()
  ) OR EXISTS (
    SELECT 1 FROM public.app_dat_gerente g
     WHERE g.id_tienda = p_id_tienda AND g.uuid = auth.uid()
  ) OR EXISTS (
    SELECT 1 FROM public.app_dat_supervisor s
     WHERE s.id_tienda = p_id_tienda AND s.uuid = auth.uid()
  );
$$;

CREATE OR REPLACE FUNCTION public.fn_cxc_puede_configurar_tpv(p_id_tienda bigint)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.app_dat_dueno d
     WHERE d.id_tienda = p_id_tienda AND d.uuid = auth.uid()
  ) OR EXISTS (
    SELECT 1 FROM public.app_dat_gerente g
     WHERE g.id_tienda = p_id_tienda AND g.uuid = auth.uid()
  );
$$;

CREATE OR REPLACE FUNCTION public.fn_cxc_venta_en_cartera(p_id_operacion bigint)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
  SELECT NOT EXISTS (
    SELECT 1
      FROM public.app_dat_cxc_solicitud s
     WHERE s.id_operacion = p_id_operacion
       AND s.estado IS DISTINCT FROM 'aprobada'
  )
  AND COALESCE((
    SELECT e.estado
      FROM public.app_dat_estado_operacion e
     WHERE e.id_operacion = p_id_operacion
     ORDER BY e.created_at DESC, e.id DESC
     LIMIT 1
  ), 0) NOT IN (3, 4);
$$;

CREATE OR REPLACE FUNCTION public.fn_cxc_hash_llave(p_llave text)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = pg_catalog, public, extensions
AS $$
  SELECT encode(extensions.digest(convert_to(p_llave, 'UTF8'), 'sha256'), 'hex');
$$;

-- ── Configuración del TPV ──────────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.fn_cxc_tpv_configurar(
  p_id_tpv bigint,
  p_puede boolean,
  p_llave text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, extensions
AS $$
DECLARE
  v_tienda bigint;
  v_hash text;
BEGIN
  SELECT t.id_tienda INTO v_tienda
    FROM public.app_dat_tpv t
   WHERE t.id = p_id_tpv;
  IF v_tienda IS NULL THEN
    RAISE EXCEPTION 'TPV_NO_ENCONTRADO';
  END IF;
  IF NOT COALESCE(public.fn_user_can_access_tienda(v_tienda), false)
     OR NOT public.fn_cxc_puede_configurar_tpv(v_tienda) THEN
    RAISE EXCEPTION 'SIN_PERMISO_CXC_TPV';
  END IF;

  IF p_llave IS NOT NULL AND length(trim(p_llave)) > 0 THEN
    v_hash := public.fn_cxc_hash_llave(trim(p_llave));
    UPDATE public.app_dat_tpv
       SET puede_crear_solicitud_cxc = COALESCE(p_puede, false),
           llave_maestra_cxc = v_hash
     WHERE id = p_id_tpv;
  ELSE
    UPDATE public.app_dat_tpv
       SET puede_crear_solicitud_cxc = COALESCE(p_puede, false)
     WHERE id = p_id_tpv;
  END IF;

  RETURN jsonb_build_object(
    'id_tpv', p_id_tpv,
    'puede_crear_solicitud_cxc', COALESCE(p_puede, false),
    'tiene_llave', EXISTS (
      SELECT 1 FROM public.app_dat_tpv
       WHERE id = p_id_tpv AND llave_maestra_cxc IS NOT NULL
    )
  );
END;
$$;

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

-- ── Cliente CxC al vuelo ───────────────────────────────────────────────────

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

-- ── Aviso a quien puede aprobar ────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.fn_cxc_notificar_solicitud(p_id_solicitud bigint)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_sol public.app_dat_cxc_solicitud%ROWTYPE;
  v_user uuid;
  v_cliente text;
  v_aviso jsonb;
  v_enviados integer := 0;
BEGIN
  SELECT * INTO v_sol FROM public.app_dat_cxc_solicitud WHERE id = p_id_solicitud;
  IF v_sol.id IS NULL THEN
    RETURN;
  END IF;
  SELECT c.nombre_completo INTO v_cliente
    FROM public.app_dat_cliente_cxc c
   WHERE c.id = v_sol.id_cliente_cxc;

  FOR v_user IN
    SELECT DISTINCT u
      FROM (
        SELECT d.uuid AS u FROM public.app_dat_dueno d WHERE d.id_tienda = v_sol.id_tienda
        UNION ALL
        SELECT g.uuid FROM public.app_dat_gerente g WHERE g.id_tienda = v_sol.id_tienda
        UNION ALL
        SELECT s.uuid FROM public.app_dat_supervisor s WHERE s.id_tienda = v_sol.id_tienda
      ) x
     WHERE u IS NOT NULL
  LOOP
    v_aviso := public.fn_crear_notificacion(
      p_user_id := v_user,
      p_tipo := 'venta',
      p_titulo := 'Solicitud de cuenta por cobrar',
      p_mensaje := 'Hay una solicitud de CxC de ' || COALESCE(v_cliente, 'un cliente')
        || ' por ' || trim(to_char(v_sol.monto, '999999990.00')) || '.',
      p_data := jsonb_build_object(
        'id_solicitud', v_sol.id,
        'id_operacion', v_sol.id_operacion,
        'id_tienda', v_sol.id_tienda
      ),
      p_prioridad := 'alta',
      p_accion := '/cuentas-por-cobrar'
    );
    IF COALESCE((v_aviso->>'success')::boolean, false) IS NOT TRUE THEN
      RAISE EXCEPTION 'NO_SE_PUDO_NOTIFICAR_CXC: %',
        COALESCE(v_aviso->>'error', v_aviso::text);
    END IF;
    v_enviados := v_enviados + 1;
  END LOOP;

  IF v_enviados = 0 THEN
    RAISE EXCEPTION 'NO_HAY_DESTINATARIO_CXC';
  END IF;
END;
$$;

-- producto-v1 deja importe_total NULL; el comparable CUP está en las líneas.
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

-- ── Crear solicitud online ─────────────────────────────────────────────────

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

-- ── Autorización offline con llave ─────────────────────────────────────────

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

-- ── Completar la venta al confirmar la CxC ─────────────────────────────────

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

  UPDATE public.app_dat_operacion_venta
     SET es_pagada = false
   WHERE id_operacion = p_id_operacion
     AND id_cliente_cxc IS NOT NULL
     AND es_pagada IS DISTINCT FROM false;
END;
$$;

-- ── Aprobar / denegar ──────────────────────────────────────────────────────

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

CREATE OR REPLACE FUNCTION public.fn_cxc_solicitud_denegar(
  p_id bigint,
  p_motivo text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_sol public.app_dat_cxc_solicitud%ROWTYPE;
  v_cancel jsonb;
BEGIN
  SELECT * INTO v_sol FROM public.app_dat_cxc_solicitud WHERE id = p_id FOR UPDATE;
  IF v_sol.id IS NULL THEN
    RAISE EXCEPTION 'SOLICITUD_NO_ENCONTRADA';
  END IF;
  IF NOT COALESCE(public.fn_user_can_access_tienda(v_sol.id_tienda), false)
     OR NOT public.fn_cxc_puede_aprobar(v_sol.id_tienda) THEN
    RAISE EXCEPTION 'SIN_PERMISO_APROBAR_CXC';
  END IF;
  IF v_sol.estado = 'denegada' THEN
    RETURN jsonb_build_object('id', v_sol.id, 'estado', 'denegada');
  END IF;
  IF v_sol.estado <> 'pendiente' THEN
    RAISE EXCEPTION 'SOLICITUD_NO_PENDIENTE';
  END IF;

  v_cancel := public.fn_registrar_cambio_estado_operacion_mejorado(
    v_sol.id_operacion,
    3::smallint,
    auth.uid()
  );
  IF v_cancel IS NULL OR COALESCE((v_cancel->>'success')::boolean, false) IS NOT TRUE THEN
    RAISE EXCEPTION 'NO_SE_PUDO_ANULAR_CXC: %', COALESCE(v_cancel->>'message', v_cancel::text);
  END IF;

  UPDATE public.app_dat_cxc_solicitud
     SET estado = 'denegada',
         autorizado_por_uuid = auth.uid(),
         autorizado_en = now(),
         motivo_denegacion = NULLIF(trim(COALESCE(p_motivo, '')), '')
   WHERE id = p_id;

  RETURN jsonb_build_object('id', p_id, 'estado', 'denegada');
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_cxc_solicitud_listar_pendientes(p_id_tienda bigint)
RETURNS TABLE (
  id bigint,
  id_operacion bigint,
  id_tpv bigint,
  id_cliente_cxc bigint,
  cliente_nombre character varying,
  monto numeric,
  created_at timestamptz,
  via text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF NOT COALESCE(public.fn_user_can_access_tienda(p_id_tienda), false) THEN
    RAISE EXCEPTION 'SIN_ACCESO_TIENDA';
  END IF;
  RETURN QUERY
  SELECT s.id, s.id_operacion, s.id_tpv, s.id_cliente_cxc,
         c.nombre_completo, s.monto, s.created_at, s.via
    FROM public.app_dat_cxc_solicitud s
    JOIN public.app_dat_cliente_cxc c ON c.id = s.id_cliente_cxc
   WHERE s.id_tienda = p_id_tienda
     AND s.estado = 'pendiente'
   ORDER BY s.created_at ASC;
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

-- ── Cartera: pendiente/denegada no se cobra ─────────────────────────────────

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

-- El historial gana columnas: hay que tirar la firma anterior.
DROP FUNCTION IF EXISTS public.fn_cxc_historial_cliente(bigint);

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

GRANT EXECUTE ON FUNCTION public.fn_cxc_puede_aprobar(bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_puede_configurar_tpv(bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_usuario_tpv_tienda(bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_venta_en_cartera(bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_tpv_configurar(bigint, boolean, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_tpv_config_leer(bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_asegurar_cliente(bigint, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_solicitud_crear(bigint, bigint, bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_solicitud_offline(bigint, bigint, bigint, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_solicitud_aprobar(bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_solicitud_denegar(bigint, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_solicitud_listar_pendientes(bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_solicitud_por_operacion(bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_listar_clientes(bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_saldo_cliente(bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_cxc_historial_cliente(bigint) TO authenticated;

COMMIT;
