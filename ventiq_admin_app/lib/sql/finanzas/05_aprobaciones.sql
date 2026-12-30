-- Finanzas · Gastos (5/5): límite por tienda y aprobaciones.
-- Requiere 01, 02, 03 y 04. Idempotente.
--
-- Decisiones P3 y P4 del plan:
--  * Sin límite configurado no hay aprobación.
--  * El límite se compara en CUP y también se aplica al clasificar egresos.
--  * Un gasto manual que supere el límite queda pendiente SIN descontar.
--  * Un egreso/salida del Fondo que supere el límite queda pendiente de
--    reconocer; su dinero ya salió y no se vuelve a mover.
--  * Solo el dueño o un superadmin activo aprueba o rechaza (servidor).

BEGIN;

-- 1. Configuración financiera por tienda ---------------------------------------
CREATE TABLE IF NOT EXISTS public.app_cont_config_financiera (
  id_tienda bigint PRIMARY KEY REFERENCES public.app_dat_tienda(id),
  limite_gasto_cup numeric(14, 2),
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid
);

ALTER TABLE public.app_cont_config_financiera
  DROP CONSTRAINT IF EXISTS app_cont_config_financiera_limite_check;
ALTER TABLE public.app_cont_config_financiera
  ADD CONSTRAINT app_cont_config_financiera_limite_check
  CHECK (limite_gasto_cup IS NULL OR limite_gasto_cup > 0);

ALTER TABLE public.app_cont_config_financiera ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS config_financiera_select ON public.app_cont_config_financiera;
CREATE POLICY config_financiera_select ON public.app_cont_config_financiera
  FOR SELECT TO authenticated
  USING (public.fn_gasto_puede_leer(id_tienda));
REVOKE ALL ON public.app_cont_config_financiera FROM PUBLIC, anon;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.app_cont_config_financiera FROM authenticated;
GRANT SELECT ON public.app_cont_config_financiera TO authenticated, service_role;

-- 2. Aprobaciones: integridad y permisos --------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'app_cont_aprobacion_gastos_id_gasto_fkey') THEN
    ALTER TABLE public.app_cont_aprobacion_gastos
      ADD CONSTRAINT app_cont_aprobacion_gastos_id_gasto_fkey
      FOREIGN KEY (id_gasto) REFERENCES public.app_cont_gastos(id) ON DELETE SET NULL;
  END IF;
END $$;
CREATE UNIQUE INDEX IF NOT EXISTS uq_aprobacion_gasto_pendiente
  ON public.app_cont_aprobacion_gastos (id_gasto)
  WHERE id_gasto IS NOT NULL AND estado = 1;
CREATE INDEX IF NOT EXISTS idx_aprobacion_gastos_tienda_estado
  ON public.app_cont_aprobacion_gastos (id_tienda, estado);

DROP POLICY IF EXISTS app_cont_aprobacion_gastos_all ON public.app_cont_aprobacion_gastos;
DROP POLICY IF EXISTS aprobaciones_gasto_select ON public.app_cont_aprobacion_gastos;
ALTER TABLE public.app_cont_aprobacion_gastos ENABLE ROW LEVEL SECURITY;
CREATE POLICY aprobaciones_gasto_select ON public.app_cont_aprobacion_gastos
  FOR SELECT TO authenticated
  USING (public.fn_gasto_puede_leer(id_tienda));
REVOKE ALL ON public.app_cont_aprobacion_gastos FROM PUBLIC, anon;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.app_cont_aprobacion_gastos FROM authenticated;
GRANT SELECT ON public.app_cont_aprobacion_gastos TO authenticated, service_role;

-- 3. Helpers -------------------------------------------------------------------
-- Aprueba/rechaza y edita el límite: dueño de la tienda o superadmin activo.
CREATE OR REPLACE FUNCTION public.fn_gasto_puede_aprobar(p_id_tienda bigint)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.app_dat_dueno WHERE uuid = auth.uid() AND id_tienda = p_id_tienda)
    OR EXISTS (
      SELECT 1 FROM public.app_dat_superadmin WHERE uuid = auth.uid() AND activo);
$$;

CREATE OR REPLACE FUNCTION public._gasto_limite_cup(p_id_tienda bigint)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
  SELECT limite_gasto_cup FROM public.app_cont_config_financiera WHERE id_tienda = p_id_tienda;
$$;

CREATE OR REPLACE FUNCTION public.fn_gasto_limite_leer(p_id_tienda bigint)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
BEGIN
  IF NOT public.fn_gasto_puede_leer(p_id_tienda) THEN
    RAISE EXCEPTION 'Sin acceso a la configuración financiera de esta tienda'
      USING ERRCODE = '42501', HINT = 'GASTO_SIN_PERMISO';
  END IF;
  RETURN jsonb_build_object(
    'limite_gasto_cup', public._gasto_limite_cup(p_id_tienda),
    'puede_editar', public.fn_gasto_puede_aprobar(p_id_tienda));
END $$;

CREATE OR REPLACE FUNCTION public.fn_gasto_limite_guardar(p_id_tienda bigint, p_limite_cup numeric)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
BEGIN
  IF NOT public.fn_gasto_puede_aprobar(p_id_tienda) THEN
    RAISE EXCEPTION 'Solo el dueño o un superadmin puede cambiar el límite de gastos'
      USING ERRCODE = '42501', HINT = 'GASTO_LIMITE_SIN_PERMISO';
  END IF;
  IF p_limite_cup IS NOT NULL AND (
       p_limite_cup::text IN ('NaN', 'Infinity', '-Infinity')
       OR p_limite_cup <= 0
       OR p_limite_cup <> round(p_limite_cup, 2)) THEN
    RAISE EXCEPTION 'El límite debe ser mayor que cero y tener como máximo dos decimales; déjelo vacío para no usar límite'
      USING ERRCODE = '22023', HINT = 'GASTO_LIMITE_INVALIDO';
  END IF;
  INSERT INTO public.app_cont_config_financiera
    (id_tienda, limite_gasto_cup, updated_at, updated_by)
  VALUES (p_id_tienda, p_limite_cup, now(), auth.uid())
  ON CONFLICT (id_tienda) DO UPDATE
    SET limite_gasto_cup = excluded.limite_gasto_cup,
        updated_at = excluded.updated_at,
        updated_by = excluded.updated_by;
  RETURN jsonb_build_object('limite_gasto_cup', p_limite_cup);
END $$;

-- 4. Anular: conserva D7/P6 y cancela la aprobación pendiente ------------------
CREATE OR REPLACE FUNCTION public._gasto_anular(p_id_gasto bigint, p_motivo text)
RETURNS public.app_cont_gastos LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_gasto public.app_cont_gastos;
  v_saldo numeric;
  v_mov bigint;
BEGIN
  SELECT * INTO v_gasto FROM public.app_cont_gastos WHERE id = p_id_gasto FOR UPDATE;
  IF v_gasto.estado = 'anulado' THEN
    RETURN v_gasto;
  END IF;

  IF v_gasto.id_deposito IS NOT NULL THEN
    SELECT saldo_disponible INTO v_saldo FROM public.dep_dat_saldo
    WHERE idtienda = v_gasto.id_tienda AND id_banco = v_gasto.id_banco FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'No se encontró el saldo de la cuenta del gasto' USING HINT = 'GASTO_SIN_SALDO';
    END IF;
    UPDATE public.dep_dat_saldo SET saldo_disponible = v_saldo + v_gasto.monto, updated_at = now()
    WHERE idtienda = v_gasto.id_tienda AND id_banco = v_gasto.id_banco;
    INSERT INTO public.dep_hist_saldo
      (idtienda, id_banco, monto_anterior, monto_nuevo, diferencia, tipo_operacion, referencia)
    VALUES (v_gasto.id_tienda, v_gasto.id_banco, v_saldo, v_saldo + v_gasto.monto, v_gasto.monto,
            'devolucion_gasto', format('Gasto #%s anulado: %s', v_gasto.id, p_motivo));
    UPDATE public.dep_dat_deposito
    SET observacion = concat_ws(' · ', observacion, format('ANULADO, saldo devuelto: %s', p_motivo))
    WHERE id = v_gasto.id_deposito;
  ELSIF v_gasto.id_movimiento_fdi IS NOT NULL AND v_gasto.client_uuid IS NOT NULL THEN
    -- Gasto manual del Fondo de Inversión: el dinero sí salió por este gasto.
    v_mov := public._fdi_aplicar_movimiento(
      v_gasto.id_tienda, v_gasto.id_cuenta_fdi, v_gasto.id_medio_pago, v_gasto.moneda, v_gasto.monto,
      'ajuste_correccion', p_observacion := format('Gasto #%s anulado: %s', v_gasto.id, p_motivo));
  END IF;
  -- Un gasto creado al clasificar un movimiento ya existente del Fondo
  -- (client_uuid NULL) no devuelve dinero: el egreso real sigue existiendo y
  -- el movimiento vuelve a la bandeja.

  UPDATE public.app_cont_gastos
  SET estado = 'anulado', anulado_por = auth.uid(), anulado_at = now(), motivo_anulacion = p_motivo,
      id_movimiento_devolucion = v_mov, updated_at = now()
  WHERE id = p_id_gasto RETURNING * INTO v_gasto;

  -- El egreso del TPV vuelve a la bandeja; su dinero ya había salido de la caja.
  DELETE FROM public.app_cont_egresos_procesados WHERE id_egreso = v_gasto.id_egreso;

  -- Si había una aprobación pendiente, queda rechazada/cancelada.
  UPDATE public.app_cont_aprobacion_gastos
  SET estado = 3, motivo = p_motivo, resuelto_por = auth.uid(), resuelto_at = now()
  WHERE id_gasto = p_id_gasto AND estado = 1;

  PERFORM public._gasto_historial(v_gasto, 'ANULACION', 'Gasto anulado: ' || p_motivo);
  RETURN v_gasto;
END $$;

-- 5. Registrar manual: si supera el límite, pendiente sin descontar -----------
CREATE OR REPLACE FUNCTION public.fn_gasto_registrar(
  p_id_tienda bigint, p_client_uuid uuid, p_id_subcategoria bigint, p_monto numeric, p_moneda text,
  p_fecha date, p_descripcion text, p_origen text, p_id_cuenta bigint DEFAULT NULL,
  p_id_medio_pago smallint DEFAULT NULL, p_beneficiario text DEFAULT NULL, p_comprobante text DEFAULT NULL,
  p_id_centro_costo bigint DEFAULT NULL, p_dimensiones jsonb DEFAULT NULL,
  p_confirma_cuenta_inversor boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_gasto public.app_cont_gastos;
  v_moneda text := upper(btrim(COALESCE(p_moneda, '')));
  v_moneda_banco text;
  v_inversor bigint;
  v_deposito bigint;
  v_mov bigint;
  v_limite numeric;
  v_pendiente boolean := false;
BEGIN
  IF NOT public.fn_gasto_puede_escribir(p_id_tienda) THEN
    RAISE EXCEPTION 'Solo el dueño, el gerente o un superadmin puede registrar gastos'
      USING ERRCODE = '42501', HINT = 'GASTO_SIN_PERMISO';
  END IF;
  IF p_client_uuid IS NULL THEN
    RAISE EXCEPTION 'Falta la clave de la solicitud' USING ERRCODE = '22023', HINT = 'GASTO_SIN_CLAVE';
  END IF;
  IF p_fecha IS NULL OR p_fecha > current_date THEN
    RAISE EXCEPTION 'La fecha es obligatoria y no puede ser futura'
      USING ERRCODE = '22023', HINT = 'GASTO_FECHA_INVALIDA';
  END IF;
  IF p_origen IS NULL OR p_origen NOT IN ('fondo_caja', 'fondo_inversion', 'sin_salida') THEN
    RAISE EXCEPTION 'Indique de dónde sale el dinero' USING ERRCODE = '22023', HINT = 'GASTO_ORIGEN_INVALIDO';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended('gasto:' || p_id_tienda || ':' || p_client_uuid, 0));
  SELECT * INTO v_gasto FROM public.app_cont_gastos
  WHERE id_tienda = p_id_tienda AND client_uuid = p_client_uuid;
  IF FOUND THEN
    IF (v_gasto.monto, v_gasto.moneda, v_gasto.fecha, v_gasto.origen_dinero, COALESCE(v_gasto.id_banco, v_gasto.id_cuenta_fdi))
       IS DISTINCT FROM (p_monto, v_moneda, p_fecha, p_origen, CASE WHEN p_origen <> 'sin_salida' THEN p_id_cuenta END) THEN
      RAISE EXCEPTION 'Esta solicitud ya registró un gasto con otros datos'
        USING ERRCODE = '22023', HINT = 'GASTO_SOLICITUD_DISTINTA';
    END IF;
    RETURN jsonb_build_object('duplicado', true, 'gasto', to_jsonb(v_gasto),
      'pendiente_aprobacion', v_gasto.estado = 'pendiente_aprobacion');
  END IF;

  IF p_origen = 'fondo_caja' THEN
    SELECT upper(m.codigo) INTO v_moneda_banco
    FROM public.dep_dat_banco b JOIN public.dep_nom_moneda m ON m.id = b.id_moneda
    WHERE b.id = p_id_cuenta AND b.idtienda = p_id_tienda AND b.activo;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'La cuenta no existe, está inactiva o es de otra tienda'
        USING ERRCODE = '22023', HINT = 'GASTO_CUENTA_INVALIDA';
    END IF;
    IF v_moneda_banco <> v_moneda THEN
      RAISE EXCEPTION 'La cuenta es en % y el gasto en %', v_moneda_banco, v_moneda
        USING ERRCODE = '22023', HINT = 'GASTO_MONEDA_CUENTA';
    END IF;
  ELSIF p_origen = 'fondo_inversion' THEN
    IF NOT public._gasto_plan_avanzado(p_id_tienda) THEN
      RAISE EXCEPTION 'El Fondo de Inversión requiere el plan Avanzado activo'
        USING ERRCODE = '22023', HINT = 'GASTO_PLAN_SIN_FONDO';
    END IF;
    SELECT id_inversor INTO v_inversor FROM public.fdi_dat_cuenta
    WHERE id = p_id_cuenta AND id_tienda = p_id_tienda AND activo;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'La cuenta no existe, está inactiva o es de otra tienda'
        USING ERRCODE = '22023', HINT = 'GASTO_CUENTA_INVALIDA';
    END IF;
    IF p_id_medio_pago IS NULL THEN
      RAISE EXCEPTION 'Indique el medio de pago de la cuenta' USING ERRCODE = '22023', HINT = 'GASTO_SIN_MEDIO';
    END IF;
    IF v_inversor IS NOT NULL AND NOT COALESCE(p_confirma_cuenta_inversor, false) THEN
      RAISE EXCEPTION 'La cuenta pertenece a un inversor: confirme que el gasto sale de su dinero'
        USING ERRCODE = '22023', HINT = 'GASTO_CONFIRMAR_INVERSOR';
    END IF;
  END IF;

  v_limite := public._gasto_limite_cup(p_id_tienda);
  v_gasto := public._gasto_insertar(
    p_id_tienda, p_id_subcategoria, p_monto, v_moneda,
    LEAST(now(), (p_fecha + 1)::timestamptz - interval '1 second'), p_descripcion, p_origen, NULL,
    CASE WHEN p_origen = 'fondo_caja' THEN p_id_cuenta END,
    CASE WHEN p_origen = 'fondo_inversion' THEN p_id_cuenta END,
    CASE WHEN p_origen <> 'sin_salida' THEN p_id_medio_pago END,
    p_beneficiario, p_comprobante, p_id_centro_costo, p_dimensiones, p_client_uuid);

  IF v_limite IS NOT NULL AND v_gasto.monto_cup > v_limite THEN
    UPDATE public.app_cont_gastos
    SET estado = 'pendiente_aprobacion', updated_at = now()
    WHERE id = v_gasto.id RETURNING * INTO v_gasto;
    INSERT INTO public.app_cont_aprobacion_gastos
      (id_tienda, id_gasto, monto, descripcion, estado, solicitado_por)
    VALUES (p_id_tienda, v_gasto.id, v_gasto.monto_cup, v_gasto.descripcion, 1, auth.uid());
    v_pendiente := true;
  END IF;

  IF NOT v_pendiente THEN
    IF p_origen = 'fondo_caja' THEN
      v_deposito := (public.dep_crear_extraccion_atomica(
        p_id_tienda::integer, p_id_cuenta, 'gasto-' || p_client_uuid, 'GASTO-' || v_gasto.id, p_monto, p_fecha,
        NULL, format('Gasto #%s: %s', v_gasto.id, v_gasto.descripcion))->>'id')::bigint;
    ELSIF p_origen = 'fondo_inversion' THEN
      v_mov := public._fdi_aplicar_movimiento(
        p_id_tienda, p_id_cuenta, p_id_medio_pago, v_moneda, -p_monto, 'gasto',
        p_observacion := format('Gasto #%s: %s', v_gasto.id, v_gasto.descripcion),
        p_idempotency_key := p_client_uuid);
    END IF;
  END IF;

  UPDATE public.app_cont_gastos SET id_deposito = v_deposito, id_movimiento_fdi = v_mov
  WHERE id = v_gasto.id RETURNING * INTO v_gasto;
  RETURN jsonb_build_object('duplicado', false, 'gasto', to_jsonb(v_gasto),
    'pendiente_aprobacion', v_pendiente);
END $$;

-- 6. Clasificar egresos/salidas del Fondo: también respeta el límite ----------
CREATE OR REPLACE FUNCTION public.fn_gasto_clasificar_egresos(
  p_id_tienda bigint, p_ids bigint[], p_clasificacion text, p_id_subcategoria bigint DEFAULT NULL,
  p_nota text DEFAULT NULL, p_id_centro_costo bigint DEFAULT NULL, p_dimensiones jsonb DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_ids bigint[];
  v_ids_tpv bigint[];
  v_ids_fdi bigint[];
  v_egreso record;
  v_anterior text;
  v_gasto public.app_cont_gastos;
  v_nota text := NULLIF(btrim(p_nota), '');
  v_cambiados integer := 0;
  v_cuenta_fdi bigint;
  v_medio_fdi smallint;
  v_mov_fdi bigint;
  v_limite numeric;
BEGIN
  IF NOT public.fn_gasto_puede_escribir(p_id_tienda) THEN
    RAISE EXCEPTION 'Solo el dueño, el gerente o un superadmin puede clasificar salidas de caja'
      USING ERRCODE = '42501', HINT = 'GASTO_SIN_PERMISO';
  END IF;
  IF p_clasificacion IS NULL OR p_clasificacion NOT IN
     ('gasto', 'traslado', 'divisa', 'mercancia', 'ajuste_cobro', 'otro', 'pendiente') THEN
    RAISE EXCEPTION 'Clasificación no válida: %', p_clasificacion
      USING ERRCODE = '22023', HINT = 'GASTO_CLASIFICACION_INVALIDA';
  END IF;
  IF p_clasificacion = 'otro' AND v_nota IS NULL THEN
    RAISE EXCEPTION 'Explique en la nota qué fue esta salida' USING ERRCODE = '22023', HINT = 'GASTO_SIN_NOTA';
  END IF;

  SELECT array_agg(DISTINCT x ORDER BY x) INTO v_ids FROM unnest(p_ids) x WHERE x IS NOT NULL;
  IF v_ids IS NULL OR cardinality(v_ids) > 200 THEN
    RAISE EXCEPTION 'Seleccione entre 1 y 200 salidas' USING ERRCODE = '22023', HINT = 'GASTO_SELECCION_INVALIDA';
  END IF;
  SELECT array_agg(x ORDER BY x) INTO v_ids_tpv FROM unnest(v_ids) x WHERE x > 0;
  SELECT array_agg(-x ORDER BY -x) INTO v_ids_fdi FROM unnest(v_ids) x WHERE x < 0;

  IF v_ids_tpv IS NOT NULL THEN
    PERFORM 1 FROM public.app_dat_entregas_parciales_caja
    WHERE id = ANY (v_ids_tpv) ORDER BY id FOR UPDATE;
  END IF;
  IF v_ids_fdi IS NOT NULL THEN
    PERFORM 1 FROM public.fdi_dat_movimiento
    WHERE id = ANY (v_ids_fdi) ORDER BY id FOR UPDATE;
  END IF;
  IF (SELECT count(*) FROM public._gasto_egresos(p_id_tienda, NULL, NULL) e WHERE e.id = ANY (v_ids))
     <> cardinality(v_ids) THEN
    RAISE EXCEPTION 'Alguna salida no existe o es de otra tienda'
      USING ERRCODE = '22023', HINT = 'GASTO_EGRESO_INVALIDO';
  END IF;

  v_limite := public._gasto_limite_cup(p_id_tienda);
  FOR v_egreso IN
    SELECT * FROM public._gasto_egresos(p_id_tienda, NULL, NULL) e WHERE e.id = ANY (v_ids) ORDER BY e.id
  LOOP
    IF v_egreso.a_fondo_caja AND p_clasificacion <> 'traslado' THEN
      RAISE EXCEPTION 'La salida #% entró al Fondo de Caja: es un traslado. Registre el gasto desde esa cuenta', v_egreso.id
        USING ERRCODE = '22023', HINT = 'GASTO_EGRESO_EN_FONDO';
    END IF;
    v_anterior := COALESCE(v_egreso.clasificacion, 'pendiente');
    IF v_anterior = 'gasto' AND p_clasificacion = 'gasto' THEN
      IF (SELECT id_subcategoria_gasto FROM public.app_cont_gastos WHERE id = v_egreso.id_gasto)
         IS DISTINCT FROM p_id_subcategoria THEN
        RAISE EXCEPTION 'La salida #% ya es un gasto. Edítelo para cambiar su categoría', v_egreso.id
          USING ERRCODE = '22023', HINT = 'GASTO_YA_REGISTRADO';
      END IF;
      CONTINUE;
    END IF;

    v_gasto := NULL;
    IF v_egreso.id_gasto IS NOT NULL THEN
      PERFORM public._gasto_anular(
        v_egreso.id_gasto, COALESCE(v_nota, 'Salida reclasificada como ' || p_clasificacion));
    END IF;

    IF p_clasificacion = 'gasto' THEN
      IF v_egreso.id < 0 THEN
        v_mov_fdi := -v_egreso.id;
        SELECT id_cuenta, id_medio_pago INTO v_cuenta_fdi, v_medio_fdi
        FROM public.fdi_dat_movimiento WHERE id = v_mov_fdi;
        v_gasto := public._gasto_insertar(
          p_id_tienda, p_id_subcategoria, v_egreso.monto, v_egreso.moneda, v_egreso.fecha,
          COALESCE(NULLIF(btrim(v_egreso.motivo), ''), 'Gasto del Fondo de Inversión #' || v_mov_fdi),
          'fondo_inversion', NULL, NULL, v_cuenta_fdi, v_medio_fdi,
          NULL, NULL, p_id_centro_costo, p_dimensiones, NULL);
        UPDATE public.app_cont_gastos
        SET id_movimiento_fdi = v_mov_fdi
        WHERE id = v_gasto.id RETURNING * INTO v_gasto;
        UPDATE public.fdi_dat_movimiento
        SET clasificacion = NULL, clasificado_por = NULL, clasificado_at = NULL
        WHERE id = v_mov_fdi;
      ELSE
        v_gasto := public._gasto_insertar(
          p_id_tienda, p_id_subcategoria, v_egreso.monto, v_egreso.moneda, v_egreso.fecha,
          COALESCE(NULLIF(btrim(v_egreso.motivo), ''), 'Salida de caja #' || v_egreso.id), 'egreso_tpv',
          v_egreso.id, NULL, NULL,
          (SELECT id_medio_pago FROM public.app_dat_entregas_parciales_caja WHERE id = v_egreso.id),
          v_egreso.recibe, NULL, p_id_centro_costo, p_dimensiones, NULL);
      END IF;
      IF v_limite IS NOT NULL AND v_gasto.monto_cup > v_limite THEN
        UPDATE public.app_cont_gastos
        SET estado = 'pendiente_aprobacion', updated_at = now()
        WHERE id = v_gasto.id RETURNING * INTO v_gasto;
        INSERT INTO public.app_cont_aprobacion_gastos
          (id_tienda, id_gasto, monto, descripcion, estado, solicitado_por)
        VALUES (p_id_tienda, v_gasto.id, v_gasto.monto_cup, v_gasto.descripcion, 1, auth.uid());
      END IF;
    END IF;

    IF v_egreso.id < 0 THEN
      IF p_clasificacion <> 'gasto' THEN
        UPDATE public.fdi_dat_movimiento
        SET clasificacion = CASE WHEN p_clasificacion = 'pendiente' THEN NULL ELSE p_clasificacion END,
            nota = v_nota, clasificado_por = auth.uid(), clasificado_at = now()
        WHERE id = -v_egreso.id;
      END IF;
    ELSE
      IF p_clasificacion = 'pendiente' THEN
        DELETE FROM public.app_cont_egresos_procesados WHERE id_egreso = v_egreso.id;
      ELSE
        INSERT INTO public.app_cont_egresos_procesados
          (id_egreso, id_tienda, estado, clasificacion, nota, procesado_por, fecha_procesado)
        VALUES (v_egreso.id, p_id_tienda, CASE WHEN p_clasificacion = 'gasto' THEN 'aceptado' ELSE 'rechazado' END,
                p_clasificacion, v_nota, auth.uid(), now())
        ON CONFLICT (id_egreso) DO UPDATE SET id_tienda = excluded.id_tienda, estado = excluded.estado,
          clasificacion = excluded.clasificacion, nota = excluded.nota,
          procesado_por = excluded.procesado_por, fecha_procesado = excluded.fecha_procesado;
      END IF;
    END IF;

    INSERT INTO public.app_cont_historial_actividades
      (tipo_actividad, descripcion, entidad_tipo, entidad_id, monto, usuario_id, id_tienda, metadata)
    VALUES ('egreso_clasificado',
      format('Salida de caja #%s: de %s a %s', abs(v_egreso.id), v_anterior, p_clasificacion),
      'operacion', v_egreso.id, v_egreso.monto, auth.uid(), p_id_tienda, jsonb_build_object(
        'moneda', v_egreso.moneda, 'anterior', v_anterior, 'nueva', p_clasificacion, 'nota', v_nota,
        'id_gasto', v_gasto.id, 'id_gasto_anulado', v_egreso.id_gasto,
        'fuente', CASE WHEN v_egreso.id < 0 THEN 'fondo_inversion' ELSE 'egreso_tpv' END));
    v_cambiados := v_cambiados + 1;
  END LOOP;

  RETURN jsonb_build_object('solicitados', cardinality(v_ids), 'cambiados', v_cambiados);
END $$;

-- 7. Listar gastos: incluye la aprobación pendiente del gasto ------------------
CREATE OR REPLACE FUNCTION public.fn_gasto_listar(
  p_id_tienda bigint, p_desde date DEFAULT NULL, p_hasta date DEFAULT NULL, p_estado text DEFAULT 'confirmado',
  p_busqueda text DEFAULT NULL, p_subcategorias bigint[] DEFAULT NULL, p_moneda text DEFAULT NULL,
  p_origen text DEFAULT NULL, p_dimensiones jsonb DEFAULT NULL, p_limit integer DEFAULT 50, p_offset integer DEFAULT 0)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_busca text := '%' || replace(replace(replace(NULLIF(btrim(p_busqueda), ''), '\', '\\'), '%', '\%'), '_', '\_') || '%';
  v_dim jsonb := COALESCE(p_dimensiones, '{}'::jsonb);
BEGIN
  IF NOT public.fn_gasto_puede_leer(p_id_tienda) THEN
    RAISE EXCEPTION 'Sin acceso a los gastos de esta tienda' USING ERRCODE = '42501', HINT = 'GASTO_SIN_PERMISO';
  END IF;
  RETURN (
    WITH base AS (
      SELECT g.*, s.denominacion AS subcategoria, c.denominacion AS categoria, cc.denominacion AS centro_costo,
             COALESCE(b.denominacion, concat_ws(' · ', f.nombre, i.nombre)) AS cuenta,
             (SELECT a.id FROM public.app_cont_aprobacion_gastos a
               WHERE a.id_gasto = g.id AND a.estado = 1 ORDER BY a.id LIMIT 1) AS id_aprobacion
      FROM public.app_cont_gastos g
      LEFT JOIN public.app_nom_subcategoria_gasto s ON s.id = g.id_subcategoria_gasto
      LEFT JOIN public.app_nom_categoria_gasto c ON c.id = s.id_categoria_gasto
      LEFT JOIN public.app_cont_centro_costo cc ON cc.id = g.id_centro_costo
      LEFT JOIN public.dep_dat_banco b ON b.id = g.id_banco
      LEFT JOIN public.fdi_dat_cuenta f ON f.id = g.id_cuenta_fdi
      LEFT JOIN public.fdi_dat_inversor i ON i.id = f.id_inversor
      WHERE g.id_tienda = p_id_tienda
        AND (p_desde IS NULL OR g.fecha >= p_desde) AND (p_hasta IS NULL OR g.fecha <= p_hasta)
        AND (p_estado = 'todos' OR g.estado = p_estado)
        AND (p_subcategorias IS NULL OR g.id_subcategoria_gasto = ANY (p_subcategorias))
        AND (p_moneda IS NULL OR g.moneda = upper(p_moneda))
        AND (p_origen IS NULL OR g.origen_dinero = p_origen)
        AND (NOT v_dim ? 'naturaleza' OR g.naturaleza = v_dim->>'naturaleza')
        AND (NOT v_dim ? 'funcion' OR g.funcion = v_dim->>'funcion')
        AND (NOT v_dim ? 'relacion_operacion' OR g.relacion_operacion = v_dim->>'relacion_operacion')
        AND (NOT v_dim ? 'comportamiento' OR g.comportamiento = v_dim->>'comportamiento')
        AND (v_busca IS NULL OR concat_ws(' ', g.descripcion, g.beneficiario, g.comprobante, s.denominacion) ILIKE v_busca)
    ), validos AS (SELECT * FROM base WHERE estado = 'confirmado'),
    dims AS (
      SELECT d.dimension, d.valor, sum(v.monto_cup) AS monto_cup, count(*) AS cantidad
      FROM validos v CROSS JOIN LATERAL (VALUES ('naturaleza', v.naturaleza), ('funcion', v.funcion),
        ('relacion_operacion', v.relacion_operacion), ('comportamiento', v.comportamiento)) d(dimension, valor)
      GROUP BY 1, 2
    )
    SELECT jsonb_build_object(
      'total', (SELECT count(*) FROM base),
      'total_cup', (SELECT COALESCE(sum(monto_cup), 0) FROM validos),
      'por_moneda', COALESCE((SELECT jsonb_agg(to_jsonb(m) ORDER BY m.moneda) FROM (
        SELECT moneda, sum(monto) AS monto, sum(monto_cup) AS monto_cup, count(*) AS cantidad
        FROM validos GROUP BY moneda) m), '[]'::jsonb),
      'por_dimension', COALESCE((SELECT jsonb_object_agg(x.dimension, x.filas) FROM (
        SELECT dimension, jsonb_agg(jsonb_build_object('valor', valor, 'monto_cup', monto_cup, 'cantidad', cantidad)
          ORDER BY monto_cup DESC) AS filas FROM dims GROUP BY dimension) x), '{}'::jsonb),
      'items', COALESCE((SELECT jsonb_agg(to_jsonb(p) ORDER BY p.fecha DESC, p.id DESC) FROM (
        SELECT * FROM base ORDER BY fecha DESC, id DESC
        LIMIT LEAST(GREATEST(COALESCE(p_limit, 50), 1), 1000) OFFSET GREATEST(COALESCE(p_offset, 0), 0)) p), '[]'::jsonb)));
END $$;

-- 8. Aprobaciones: listar (lectura) y resolver (solo dueño/superadmin) ---------
CREATE OR REPLACE FUNCTION public.fn_fin_listar_aprobaciones(p_id_tienda bigint, p_estado smallint DEFAULT NULL::smallint)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
BEGIN
  IF NOT public.fn_gasto_puede_leer(p_id_tienda) THEN
    RAISE EXCEPTION 'Sin acceso a las aprobaciones de esta tienda'
      USING ERRCODE = '42501', HINT = 'GASTO_SIN_PERMISO';
  END IF;
  RETURN COALESCE((
    SELECT jsonb_agg(to_jsonb(a) ORDER BY a.created_at DESC)
    FROM public.app_cont_aprobacion_gastos a
    WHERE a.id_tienda = p_id_tienda
      AND (p_estado IS NULL OR a.estado = p_estado)
  ), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION public.fn_fin_resolver_aprobacion(
  p_id_aprobacion bigint, p_estado smallint, p_motivo text DEFAULT NULL::text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_ap public.app_cont_aprobacion_gastos;
  v_gasto public.app_cont_gastos;
  v_deposito bigint;
  v_mov bigint;
BEGIN
  IF p_estado NOT IN (2, 3) THEN
    RAISE EXCEPTION 'Estado inválido: %', p_estado USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_ap FROM public.app_cont_aprobacion_gastos
  WHERE id = p_id_aprobacion FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Aprobación no encontrada: %', p_id_aprobacion USING ERRCODE = '22023';
  END IF;
  IF NOT public.fn_gasto_puede_aprobar(v_ap.id_tienda) THEN
    RAISE EXCEPTION 'Solo el dueño o un superadmin puede aprobar o rechazar gastos'
      USING ERRCODE = '42501', HINT = 'GASTO_APROBACION_SIN_PERMISO';
  END IF;
  IF p_estado = 3 AND length(btrim(COALESCE(p_motivo, ''))) < 3 THEN
    RAISE EXCEPTION 'Indique el motivo del rechazo' USING ERRCODE = '22023', HINT = 'GASTO_SIN_MOTIVO';
  END IF;
  IF v_ap.estado = p_estado THEN
    RETURN true; -- reintento idempotente
  END IF;
  IF v_ap.estado <> 1 THEN
    RAISE EXCEPTION 'La aprobación ya fue resuelta'
      USING ERRCODE = '22023', HINT = 'GASTO_APROBACION_YA_RESUELTA';
  END IF;

  IF v_ap.id_gasto IS NOT NULL THEN
    SELECT * INTO v_gasto FROM public.app_cont_gastos
    WHERE id = v_ap.id_gasto FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'El gasto de la aprobación no existe'
        USING ERRCODE = '22023', HINT = 'GASTO_APROBACION_SIN_GASTO';
    END IF;

    IF p_estado = 2 THEN
      IF v_gasto.estado = 'anulado' THEN
        RAISE EXCEPTION 'El gasto fue anulado y no se puede aprobar'
          USING ERRCODE = '22023', HINT = 'GASTO_ANULADO';
      END IF;
      IF v_gasto.estado = 'pendiente_aprobacion' THEN
        IF v_gasto.origen_dinero = 'fondo_caja' THEN
          v_deposito := (public.dep_crear_extraccion_atomica(
            v_gasto.id_tienda::integer, v_gasto.id_banco,
            'gasto-' || COALESCE(v_gasto.client_uuid::text, v_gasto.id::text),
            'GASTO-' || v_gasto.id, v_gasto.monto, v_gasto.fecha,
            NULL, format('Gasto #%s aprobado: %s', v_gasto.id, v_gasto.descripcion))->>'id')::bigint;
          UPDATE public.app_cont_gastos SET id_deposito = v_deposito WHERE id = v_gasto.id;
        ELSIF v_gasto.origen_dinero = 'fondo_inversion'
              AND v_gasto.id_movimiento_fdi IS NULL THEN
          v_mov := public._fdi_aplicar_movimiento(
            v_gasto.id_tienda, v_gasto.id_cuenta_fdi, v_gasto.id_medio_pago, v_gasto.moneda,
            -v_gasto.monto, 'gasto',
            p_observacion := format('Gasto #%s aprobado: %s', v_gasto.id, v_gasto.descripcion),
            p_idempotency_key := COALESCE(v_gasto.client_uuid, gen_random_uuid()));
          UPDATE public.app_cont_gastos SET id_movimiento_fdi = v_mov WHERE id = v_gasto.id;
        END IF;
        -- TPV, movimiento FDI ya existente y sin salida: no mover dinero.
        UPDATE public.app_cont_gastos
        SET estado = 'confirmado', updated_at = now()
        WHERE id = v_gasto.id RETURNING * INTO v_gasto;
        PERFORM public._gasto_historial(v_gasto, 'APROBACION', 'Gasto aprobado');
      ELSIF v_gasto.estado <> 'confirmado' THEN
        RAISE EXCEPTION 'El gasto no está pendiente de aprobación'
          USING ERRCODE = '22023', HINT = 'GASTO_NO_PENDIENTE';
      END IF;
    ELSE
      IF v_gasto.estado = 'pendiente_aprobacion' THEN
        PERFORM public._gasto_anular(v_gasto.id, btrim(p_motivo));
      ELSIF v_gasto.estado <> 'anulado' THEN
        RAISE EXCEPTION 'El gasto ya está confirmado; no se puede rechazar'
          USING ERRCODE = '22023', HINT = 'GASTO_NO_PENDIENTE';
      END IF;
    END IF;
  END IF;

  UPDATE public.app_cont_aprobacion_gastos
  SET estado = p_estado, motivo = NULLIF(btrim(p_motivo), ''),
      resuelto_por = auth.uid(), resuelto_at = now()
  WHERE id = p_id_aprobacion;
  RETURN true;
END $$;

-- 9. Permisos -------------------------------------------------------------------
REVOKE ALL ON FUNCTION public._gasto_limite_cup(bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fn_gasto_puede_aprobar(bigint),
  public.fn_gasto_limite_leer(bigint),
  public.fn_gasto_limite_guardar(bigint, numeric),
  public.fn_fin_listar_aprobaciones(bigint, smallint),
  public.fn_fin_resolver_aprobacion(bigint, smallint, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_gasto_puede_aprobar(bigint),
  public.fn_gasto_limite_leer(bigint),
  public.fn_gasto_limite_guardar(bigint, numeric),
  public.fn_fin_listar_aprobaciones(bigint, smallint),
  public.fn_fin_resolver_aprobacion(bigint, smallint, text)
  TO authenticated, service_role;

COMMIT;
