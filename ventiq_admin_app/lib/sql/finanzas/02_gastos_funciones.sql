-- Finanzas · Gastos (2/3): funciones. Requiere 01_gastos_estructura.sql.
-- Los errores de negocio llevan un código estable en HINT para el cliente.
-- IMPORTANTE: 04_salidas_fdi.sql reemplaza _gasto_egresos y
-- fn_gasto_clasificar_egresos para incluir los gastos del Fondo de Inversión.
-- 05_aprobaciones.sql reemplaza _gasto_anular, fn_gasto_registrar,
-- fn_gasto_clasificar_egresos y fn_gasto_listar para añadir límite y aprobaciones.
-- Si se vuelve a aplicar este script, aplicar 04 y 05 después, en ese orden.

BEGIN;

-- 1. Internas (sin acceso desde el cliente) ------------------------------------

CREATE OR REPLACE FUNCTION public._gasto_historial(
  p_gasto public.app_cont_gastos, p_accion text, p_descripcion text, p_detalle jsonb DEFAULT NULL)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
  INSERT INTO public.app_cont_historial_gastos (
    id_gasto_original, id_subcategoria_gasto, monto, fecha, id_centro_costo, id_tienda,
    id_tipo_costo, accion, realizado_por, descripcion_cambio, comprobante, detalle)
  VALUES (p_gasto.id, p_gasto.id_subcategoria_gasto, p_gasto.monto, p_gasto.fecha, p_gasto.id_centro_costo,
    p_gasto.id_tienda, p_gasto.id_tipo_costo, p_accion, auth.uid(), p_descripcion, p_gasto.comprobante, p_detalle);

  INSERT INTO public.app_cont_historial_actividades (
    tipo_actividad, descripcion, entidad_tipo, entidad_id, monto, usuario_id, id_tienda, metadata)
  VALUES (CASE p_accion WHEN 'CREACION' THEN 'gasto_registrado' WHEN 'ANULACION' THEN 'gasto_anulado'
                        ELSE 'gasto_actualizado' END,
    p_descripcion, 'gasto', p_gasto.id, p_gasto.monto, auth.uid(), p_gasto.id_tienda,
    jsonb_build_object('moneda', p_gasto.moneda, 'monto_cup', p_gasto.monto_cup));
$$;

-- Valida subcategoría, centro, moneda y tasa, e inserta. No mueve dinero.
CREATE OR REPLACE FUNCTION public._gasto_insertar(
  p_id_tienda bigint, p_id_subcategoria bigint, p_monto numeric, p_moneda text, p_momento timestamptz,
  p_descripcion text, p_origen text, p_id_egreso bigint, p_id_banco bigint, p_id_cuenta_fdi bigint,
  p_id_medio_pago smallint, p_beneficiario text, p_comprobante text, p_id_centro_costo bigint,
  p_dimensiones jsonb, p_client_uuid uuid)
RETURNS public.app_cont_gastos LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_sub public.app_nom_subcategoria_gasto;
  v_gasto public.app_cont_gastos;
  v_moneda text := upper(btrim(COALESCE(p_moneda, '')));
  v_tasa numeric;
  v_dim jsonb := COALESCE(p_dimensiones, '{}'::jsonb);
BEGIN
  IF p_monto IS NULL OR p_monto::text IN ('NaN', 'Infinity', '-Infinity') OR p_monto <= 0
     OR p_monto <> round(p_monto, 2) THEN
    RAISE EXCEPTION 'El importe debe ser mayor que cero y tener como máximo dos decimales'
      USING ERRCODE = '22023', HINT = 'GASTO_MONTO_INVALIDO';
  END IF;
  IF NULLIF(btrim(p_descripcion), '') IS NULL THEN
    RAISE EXCEPTION 'La descripción es obligatoria' USING ERRCODE = '22023', HINT = 'GASTO_SIN_DESCRIPCION';
  END IF;

  SELECT * INTO v_sub FROM public.app_nom_subcategoria_gasto
  WHERE id = p_id_subcategoria AND (id_tienda IS NULL OR id_tienda = p_id_tienda);
  IF NOT FOUND THEN
    RAISE EXCEPTION 'La subcategoría no existe o es de otra tienda'
      USING ERRCODE = '22023', HINT = 'GASTO_SUBCATEGORIA_INVALIDA';
  END IF;
  IF v_sub.sale_dinero = (p_origen = 'sin_salida') THEN
    RAISE EXCEPTION '%', CASE WHEN v_sub.sale_dinero
        THEN format('«%s» necesita indicar de dónde sale el dinero', v_sub.denominacion)
        ELSE format('«%s» no descuenta dinero de ninguna cuenta', v_sub.denominacion) END
      USING ERRCODE = '22023', HINT = 'GASTO_ORIGEN_INCOMPATIBLE';
  END IF;
  IF p_id_centro_costo IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.app_cont_centro_costo WHERE id = p_id_centro_costo AND id_tienda = p_id_tienda) THEN
    RAISE EXCEPTION 'El centro de costo no pertenece a la tienda'
      USING ERRCODE = '22023', HINT = 'GASTO_CENTRO_INVALIDO';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_object_keys(v_dim) k
             WHERE k NOT IN ('naturaleza', 'funcion', 'relacion_operacion', 'comportamiento')) THEN
    RAISE EXCEPTION 'Clasificación desconocida: %', v_dim USING ERRCODE = '22023', HINT = 'GASTO_DIMENSION_INVALIDA';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.monedas WHERE codigo = v_moneda AND activo) THEN
    RAISE EXCEPTION 'La moneda % no existe o no está activa', v_moneda
      USING ERRCODE = '22023', HINT = 'GASTO_MONEDA_INVALIDA';
  END IF;
  v_tasa := public.fn_tasa_cambio(v_moneda, 'CUP', p_id_tienda, p_momento);
  IF v_tasa IS NULL OR v_tasa <= 0 THEN
    RAISE EXCEPTION 'No hay tasa de % a CUP para esa fecha. Configúrela antes de registrar el gasto', v_moneda
      USING ERRCODE = '22023', HINT = 'GASTO_SIN_TASA';
  END IF;

  INSERT INTO public.app_cont_gastos (
    id_tienda, id_subcategoria_gasto, monto, moneda, tasa_cup, monto_cup, fecha, descripcion, uuid,
    id_centro_costo, id_medio_pago, beneficiario, comprobante,
    naturaleza, funcion, relacion_operacion, comportamiento,
    origen_dinero, id_egreso, id_banco, id_cuenta_fdi, client_uuid, tipo_origen, id_referencia_origen)
  VALUES (
    p_id_tienda, v_sub.id, p_monto, v_moneda, v_tasa, round(p_monto * v_tasa, 2), p_momento::date,
    btrim(p_descripcion), auth.uid(), p_id_centro_costo, p_id_medio_pago,
    NULLIF(btrim(p_beneficiario), ''), NULLIF(btrim(p_comprobante), ''),
    COALESCE(v_dim->>'naturaleza', v_sub.naturaleza), COALESCE(v_dim->>'funcion', v_sub.funcion),
    COALESCE(v_dim->>'relacion_operacion', v_sub.relacion_operacion),
    COALESCE(v_dim->>'comportamiento', v_sub.comportamiento),
    p_origen, p_id_egreso, p_id_banco, p_id_cuenta_fdi, p_client_uuid,
    CASE WHEN p_origen = 'egreso_tpv' THEN 'egreso_efectivo' ELSE 'manual' END, p_id_egreso)
  RETURNING * INTO v_gasto;

  PERFORM public._gasto_historial(v_gasto, 'CREACION', 'Gasto registrado: ' || v_gasto.descripcion);
  RETURN v_gasto;
END $$;

-- Anula, devuelve el dinero a su origen y conserva la fila.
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
    -- 'devolucion_gasto' y no 'recarga': la pantalla de Fondo de Caja permite
    -- cancelar recargas, y eso desharía la devolución.
    INSERT INTO public.dep_hist_saldo
      (idtienda, id_banco, monto_anterior, monto_nuevo, diferencia, tipo_operacion, referencia)
    VALUES (v_gasto.id_tienda, v_gasto.id_banco, v_saldo, v_saldo + v_gasto.monto, v_gasto.monto,
            'devolucion_gasto', format('Gasto #%s anulado: %s', v_gasto.id, p_motivo));
    UPDATE public.dep_dat_deposito
    SET observacion = concat_ws(' · ', observacion, format('ANULADO, saldo devuelto: %s', p_motivo))
    WHERE id = v_gasto.id_deposito;
  ELSIF v_gasto.id_movimiento_fdi IS NOT NULL THEN
    v_mov := public._fdi_aplicar_movimiento(
      v_gasto.id_tienda, v_gasto.id_cuenta_fdi, v_gasto.id_medio_pago, v_gasto.moneda, v_gasto.monto,
      'ajuste_correccion', p_observacion := format('Gasto #%s anulado: %s', v_gasto.id, p_motivo));
  END IF;

  UPDATE public.app_cont_gastos
  SET estado = 'anulado', anulado_por = auth.uid(), anulado_at = now(), motivo_anulacion = p_motivo,
      id_movimiento_devolucion = v_mov, updated_at = now()
  WHERE id = p_id_gasto RETURNING * INTO v_gasto;

  -- El egreso del TPV vuelve a la bandeja; su dinero ya había salido de la caja.
  DELETE FROM public.app_cont_egresos_procesados WHERE id_egreso = v_gasto.id_egreso;

  PERFORM public._gasto_historial(v_gasto, 'ANULACION', 'Gasto anulado: ' || p_motivo);
  RETURN v_gasto;
END $$;

-- Sugerencia según el motivo escrito por el vendedor. Nunca clasifica sola.
CREATE OR REPLACE FUNCTION public._gasto_sugerir(p_motivo text, OUT clasificacion text, OUT subcategoria text)
LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog, public AS $$
DECLARE m text := translate(lower(COALESCE(p_motivo, '')), 'áéíóúü', 'aeiouu');
BEGIN
  IF m ~ '(cobrad[oa] en|venta .*\musd|vuelto|devoluc)' THEN clasificacion := 'ajuste_cobro';
  ELSIF m ~ '(\musd *[0-9]|[0-9] *usd *x|(compra|cambio) .*\m(usd|euros?|mlc|divisas?)\M)' THEN clasificacion := 'divisa';
  ELSIF m ~ '(deposit|\mbanco|traslad|\mguardar|\mfondo)' THEN clasificacion := 'traslado';
  ELSIF m ~ '(salario|sueldo|nomina|custodio|limpieza|pago (al? |de |del )?(trabajador|personal|emplead))' THEN
    clasificacion := 'gasto'; subcategoria := 'Salarios';
  ELSIF m ~ '(comision)' THEN clasificacion := 'gasto'; subcategoria := 'Comisiones';
  ELSIF m ~ '(electric|corriente|\mluz\M|\magua\M|\mgas\M|internet|telefono)' THEN
    clasificacion := 'gasto'; subcategoria := 'Servicios Públicos';
  ELSIF m ~ '(flete|transport|gasolina|petroleo|mensajer|paqueter)' THEN
    clasificacion := 'gasto'; subcategoria := 'Fletes';
  ELSIF m ~ '(alquiler|\mrenta\M)' THEN clasificacion := 'gasto'; subcategoria := 'Alquileres';
  ELSIF m ~ '(multa|sancion)' THEN clasificacion := 'gasto'; subcategoria := 'Multas y Sanciones';
  ELSIF m ~ '(impuesto|\monat\M)' THEN clasificacion := 'gasto'; subcategoria := 'Otros Impuestos';
  ELSIF m ~ '(publicidad|anuncio)' THEN clasificacion := 'gasto'; subcategoria := 'Publicidad';
  ELSIF m ~ '(proveedor|mercancia|factura|\mcompra)' THEN clasificacion := 'mercancia';
  END IF;
END $$;

-- Plan de la tienda para el Fondo de Inversión (riesgo del apartado 8):
-- Finanzas puede estar en un plan inferior; el Fondo solo se ofrece en Avanzado.
-- Se resuelve por denominación de plan, nunca por id (main y newa difieren).
CREATE OR REPLACE FUNCTION public._gasto_plan_avanzado(p_id_tienda bigint)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.app_suscripciones s
    JOIN public.app_suscripciones_plan p ON p.id = s.id_plan
    WHERE s.id_tienda = p_id_tienda
      AND s.estado = 1
      AND (s.fecha_fin IS NULL OR s.fecha_fin > now())
      AND (lower(p.denominacion) LIKE '%avanzado%' OR lower(p.denominacion) LIKE '%advanced%'));
$$;

-- Egresos de la tienda con su clasificación efectiva. NULL = pendiente. Lo que
-- entró al Fondo de Caja es un traslado aunque nadie lo haya marcado.
CREATE OR REPLACE FUNCTION public._gasto_egresos(p_id_tienda bigint, p_desde date, p_hasta date)
RETURNS TABLE (id bigint, id_turno bigint, tpv text, vendedor text, monto numeric, moneda text, motivo text,
  recibe text, autoriza text, fecha timestamptz, a_fondo_caja boolean, clasificacion text, nota text, id_gasto bigint)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
  SELECT e.id, e.id_turno, t.denominacion::text, NULLIF(btrim(concat_ws(' ', tr.nombres, tr.apellidos)), ''),
         e.monto_entrega, COALESCE(e.moneda::text, 'CUP'), e.motivo_entrega, e.nombre_recibe::text,
         e.nombre_autoriza::text, e.fecha_entrega, f.hay,
         CASE WHEN f.hay THEN 'traslado' ELSE ep.clasificacion END, ep.nota, g.id
  FROM public.app_dat_entregas_parciales_caja e
  JOIN public.app_dat_caja_turno ct ON ct.id = e.id_turno
  JOIN public.app_dat_tpv t ON t.id = ct.id_tpv
  LEFT JOIN public.app_dat_vendedor v ON v.id = ct.id_vendedor
  LEFT JOIN public.app_dat_trabajadores tr ON tr.id = v.id_trabajador
  LEFT JOIN public.app_cont_egresos_procesados ep ON ep.id_egreso = e.id
  LEFT JOIN public.app_cont_gastos g ON g.id_egreso = e.id AND g.estado <> 'anulado'
  CROSS JOIN LATERAL (SELECT EXISTS (
    SELECT 1 FROM public.dep_dat_recarga_saldo r WHERE r.id_egreso_origen = e.id) AS hay) f
  WHERE t.id_tienda = p_id_tienda
    AND (p_desde IS NULL OR e.fecha_entrega >= p_desde)
    AND (p_hasta IS NULL OR e.fecha_entrega < p_hasta + 1);
$$;

-- 2. Registrar ------------------------------------------------------------------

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
    RETURN jsonb_build_object('duplicado', true, 'gasto', to_jsonb(v_gasto));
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

  v_gasto := public._gasto_insertar(
    p_id_tienda, p_id_subcategoria, p_monto, v_moneda,
    LEAST(now(), (p_fecha + 1)::timestamptz - interval '1 second'), p_descripcion, p_origen, NULL,
    CASE WHEN p_origen = 'fondo_caja' THEN p_id_cuenta END,
    CASE WHEN p_origen = 'fondo_inversion' THEN p_id_cuenta END,
    CASE WHEN p_origen <> 'sin_salida' THEN p_id_medio_pago END,
    p_beneficiario, p_comprobante, p_id_centro_costo, p_dimensiones, p_client_uuid);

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

  UPDATE public.app_cont_gastos SET id_deposito = v_deposito, id_movimiento_fdi = v_mov
  WHERE id = v_gasto.id RETURNING * INTO v_gasto;
  RETURN jsonb_build_object('duplicado', false, 'gasto', to_jsonb(v_gasto));
END $$;

-- 3. Clasificar egresos del TPV (nunca mueve saldo) -------------------------------

CREATE OR REPLACE FUNCTION public.fn_gasto_clasificar_egresos(
  p_id_tienda bigint, p_ids bigint[], p_clasificacion text, p_id_subcategoria bigint DEFAULT NULL,
  p_nota text DEFAULT NULL, p_id_centro_costo bigint DEFAULT NULL, p_dimensiones jsonb DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_ids bigint[];
  v_egreso record;
  v_anterior text;
  v_gasto public.app_cont_gastos;
  v_nota text := NULLIF(btrim(p_nota), '');
  v_cambiados integer := 0;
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
  -- Mismo orden siempre: dos usuarios a la vez esperan, no se bloquean mutuamente.
  PERFORM 1 FROM public.app_dat_entregas_parciales_caja WHERE id = ANY (v_ids) ORDER BY id FOR UPDATE;
  IF (SELECT count(*) FROM public._gasto_egresos(p_id_tienda, NULL, NULL) e WHERE e.id = ANY (v_ids))
     <> cardinality(v_ids) THEN
    RAISE EXCEPTION 'Alguna salida no existe o es de otra tienda'
      USING ERRCODE = '22023', HINT = 'GASTO_EGRESO_INVALIDO';
  END IF;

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
      PERFORM public._gasto_anular(v_egreso.id_gasto, COALESCE(v_nota, 'Salida reclasificada como ' || p_clasificacion));
    END IF;
    IF p_clasificacion = 'gasto' THEN
      v_gasto := public._gasto_insertar(
        p_id_tienda, p_id_subcategoria, v_egreso.monto, v_egreso.moneda, v_egreso.fecha,
        COALESCE(NULLIF(btrim(v_egreso.motivo), ''), 'Salida de caja #' || v_egreso.id), 'egreso_tpv',
        v_egreso.id, NULL, NULL,
        (SELECT id_medio_pago FROM public.app_dat_entregas_parciales_caja WHERE id = v_egreso.id),
        v_egreso.recibe, NULL, p_id_centro_costo, p_dimensiones, NULL);
    END IF;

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

    INSERT INTO public.app_cont_historial_actividades
      (tipo_actividad, descripcion, entidad_tipo, entidad_id, monto, usuario_id, id_tienda, metadata)
    VALUES ('egreso_clasificado', format('Salida de caja #%s: de %s a %s', v_egreso.id, v_anterior, p_clasificacion),
      'operacion', v_egreso.id, v_egreso.monto, auth.uid(), p_id_tienda, jsonb_build_object(
        'moneda', v_egreso.moneda, 'anterior', v_anterior, 'nueva', p_clasificacion, 'nota', v_nota,
        'id_gasto', v_gasto.id, 'id_gasto_anulado', v_egreso.id_gasto));
    v_cambiados := v_cambiados + 1;
  END LOOP;

  RETURN jsonb_build_object('solicitados', cardinality(v_ids), 'cambiados', v_cambiados);
END $$;

-- 4. Editar y anular --------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.fn_gasto_editar(p_id_gasto bigint, p_cambios jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_campos constant text[] := ARRAY['descripcion', 'beneficiario', 'comprobante', 'id_subcategoria_gasto',
    'id_centro_costo', 'naturaleza', 'funcion', 'relacion_operacion', 'comportamiento'];
  v_antes public.app_cont_gastos;
  v_nuevo public.app_cont_gastos;
  v_sub public.app_nom_subcategoria_gasto;
  v_prohibido text;
  v_detalle jsonb;
BEGIN
  SELECT * INTO v_antes FROM public.app_cont_gastos WHERE id = p_id_gasto FOR UPDATE;
  IF NOT FOUND OR NOT public.fn_gasto_puede_escribir(v_antes.id_tienda) THEN
    RAISE EXCEPTION 'El gasto no existe o no tiene permiso para editarlo'
      USING ERRCODE = '42501', HINT = 'GASTO_SIN_PERMISO';
  END IF;
  IF v_antes.estado = 'anulado' THEN
    RAISE EXCEPTION 'Un gasto anulado no se puede editar' USING ERRCODE = '22023', HINT = 'GASTO_ANULADO';
  END IF;
  SELECT k INTO v_prohibido FROM jsonb_object_keys(COALESCE(p_cambios, '{}'::jsonb)) k WHERE k <> ALL (v_campos) LIMIT 1;
  IF v_prohibido IS NOT NULL THEN
    RAISE EXCEPTION 'No se puede editar «%». Para cambiar importe, moneda, cuenta o fecha, anule el gasto y regístrelo de nuevo', v_prohibido
      USING ERRCODE = '22023', HINT = 'GASTO_CAMPO_NO_EDITABLE';
  END IF;

  v_nuevo := v_antes;
  IF p_cambios ? 'id_subcategoria_gasto' THEN
    SELECT * INTO v_sub FROM public.app_nom_subcategoria_gasto
    WHERE id = (p_cambios->>'id_subcategoria_gasto')::bigint AND (id_tienda IS NULL OR id_tienda = v_antes.id_tienda);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'La subcategoría no existe o es de otra tienda'
        USING ERRCODE = '22023', HINT = 'GASTO_SUBCATEGORIA_INVALIDA';
    END IF;
    IF v_sub.sale_dinero = (v_antes.origen_dinero = 'sin_salida') THEN
      RAISE EXCEPTION '«%» no es compatible con el origen del dinero de este gasto', v_sub.denominacion
        USING ERRCODE = '22023', HINT = 'GASTO_ORIGEN_INCOMPATIBLE';
    END IF;
    IF v_sub.id IS DISTINCT FROM v_antes.id_subcategoria_gasto THEN
      v_nuevo.id_subcategoria_gasto := v_sub.id;
      v_nuevo.naturaleza := v_sub.naturaleza;
      v_nuevo.funcion := v_sub.funcion;
      v_nuevo.relacion_operacion := v_sub.relacion_operacion;
      v_nuevo.comportamiento := v_sub.comportamiento;
    END IF;
  END IF;
  -- Lo que venga explícito manda sobre los valores de la subcategoría.
  v_nuevo := jsonb_populate_record(v_nuevo, p_cambios - 'id_subcategoria_gasto');
  v_nuevo.descripcion := btrim(v_nuevo.descripcion);
  v_nuevo.beneficiario := NULLIF(btrim(v_nuevo.beneficiario), '');
  v_nuevo.comprobante := NULLIF(btrim(v_nuevo.comprobante), '');
  IF NULLIF(v_nuevo.descripcion, '') IS NULL THEN
    RAISE EXCEPTION 'La descripción es obligatoria' USING ERRCODE = '22023', HINT = 'GASTO_SIN_DESCRIPCION';
  END IF;
  IF v_nuevo.id_centro_costo IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.app_cont_centro_costo
      WHERE id = v_nuevo.id_centro_costo AND id_tienda = v_antes.id_tienda) THEN
    RAISE EXCEPTION 'El centro de costo no pertenece a la tienda'
      USING ERRCODE = '22023', HINT = 'GASTO_CENTRO_INVALIDO';
  END IF;

  SELECT jsonb_object_agg(a.key, jsonb_build_object('antes', a.value, 'despues', n.value)) INTO v_detalle
  FROM jsonb_each(to_jsonb(v_antes)) a JOIN jsonb_each(to_jsonb(v_nuevo)) n USING (key)
  WHERE a.value IS DISTINCT FROM n.value;
  IF v_detalle IS NULL THEN
    RETURN jsonb_build_object('cambiado', false, 'gasto', to_jsonb(v_antes));
  END IF;

  UPDATE public.app_cont_gastos SET
    descripcion = v_nuevo.descripcion, beneficiario = v_nuevo.beneficiario, comprobante = v_nuevo.comprobante,
    id_subcategoria_gasto = v_nuevo.id_subcategoria_gasto, id_centro_costo = v_nuevo.id_centro_costo,
    naturaleza = v_nuevo.naturaleza, funcion = v_nuevo.funcion,
    relacion_operacion = v_nuevo.relacion_operacion, comportamiento = v_nuevo.comportamiento, updated_at = now()
  WHERE id = p_id_gasto RETURNING * INTO v_nuevo;
  PERFORM public._gasto_historial(v_nuevo, 'EDICION', 'Gasto editado: ' || v_nuevo.descripcion, v_detalle);
  RETURN jsonb_build_object('cambiado', true, 'gasto', to_jsonb(v_nuevo));
END $$;

CREATE OR REPLACE FUNCTION public.fn_gasto_anular(p_id_gasto bigint, p_motivo text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_tienda bigint;
  v_egreso bigint;
  v_estado text;
BEGIN
  SELECT id_tienda, id_egreso INTO v_tienda, v_egreso FROM public.app_cont_gastos WHERE id = p_id_gasto;
  IF NOT FOUND OR NOT public.fn_gasto_puede_escribir(v_tienda) THEN
    RAISE EXCEPTION 'El gasto no existe o no tiene permiso para anularlo'
      USING ERRCODE = '42501', HINT = 'GASTO_SIN_PERMISO';
  END IF;
  IF length(btrim(COALESCE(p_motivo, ''))) < 3 THEN
    RAISE EXCEPTION 'Indique el motivo de la anulación' USING ERRCODE = '22023', HINT = 'GASTO_SIN_MOTIVO';
  END IF;
  -- Egreso antes que gasto, igual que al clasificar.
  PERFORM 1 FROM public.app_dat_entregas_parciales_caja WHERE id = v_egreso FOR UPDATE;
  SELECT estado INTO v_estado FROM public.app_cont_gastos WHERE id = p_id_gasto FOR UPDATE;
  RETURN jsonb_build_object('ya_anulado', v_estado = 'anulado',
    'gasto', to_jsonb(public._gasto_anular(p_id_gasto, btrim(p_motivo))));
END $$;

-- 5. Consultas --------------------------------------------------------------------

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
             COALESCE(b.denominacion, concat_ws(' · ', f.nombre, i.nombre)) AS cuenta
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

CREATE OR REPLACE FUNCTION public.fn_gasto_historial(p_id_gasto bigint)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE v_tienda bigint;
BEGIN
  SELECT id_tienda INTO v_tienda FROM public.app_cont_gastos WHERE id = p_id_gasto;
  IF NOT FOUND OR NOT public.fn_gasto_puede_leer(v_tienda) THEN
    RAISE EXCEPTION 'Sin acceso a este gasto' USING ERRCODE = '42501', HINT = 'GASTO_SIN_PERMISO';
  END IF;
  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_build_object('accion', h.accion, 'descripcion', h.descripcion_cambio,
      'detalle', h.detalle, 'fecha', h.fecha_modificacion, 'usuario', (
        SELECT NULLIF(btrim(concat_ws(' ', t.nombres, t.apellidos)), '') FROM public.app_dat_trabajadores t
        WHERE t.uuid = h.realizado_por ORDER BY (t.id_tienda = v_tienda) DESC NULLS LAST, t.id LIMIT 1)) ORDER BY h.id)
    FROM public.app_cont_historial_gastos h WHERE h.id_gasto_original = p_id_gasto), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION public.fn_gasto_pendientes(
  p_id_tienda bigint, p_desde date DEFAULT NULL, p_hasta date DEFAULT NULL, p_clasificacion text DEFAULT 'pendiente',
  p_limit integer DEFAULT 50, p_offset integer DEFAULT 0)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
BEGIN
  IF NOT public.fn_gasto_puede_leer(p_id_tienda) THEN
    RAISE EXCEPTION 'Sin acceso a las salidas de esta tienda' USING ERRCODE = '42501', HINT = 'GASTO_SIN_PERMISO';
  END IF;
  RETURN (
    WITH base AS (
      SELECT * FROM public._gasto_egresos(p_id_tienda, p_desde, p_hasta) e
      WHERE p_clasificacion = 'todos' OR COALESCE(e.clasificacion, 'pendiente') = p_clasificacion
    )
    SELECT jsonb_build_object(
      'total', (SELECT count(*) FROM base),
      'por_moneda', COALESCE((SELECT jsonb_agg(to_jsonb(m) ORDER BY m.moneda) FROM (
        SELECT moneda, sum(monto) AS monto, count(*) AS cantidad FROM base GROUP BY moneda) m), '[]'::jsonb),
      'items', COALESCE((SELECT jsonb_agg(to_jsonb(p) || jsonb_build_object('sugerencia',
          CASE WHEN p.clasificacion IS NULL AND s.clasificacion IS NOT NULL THEN jsonb_build_object(
            'clasificacion', s.clasificacion, 'subcategoria', s.subcategoria, 'id_subcategoria', (
              SELECT min(x.id) FROM public.app_nom_subcategoria_gasto x
              WHERE x.denominacion = s.subcategoria AND x.id_tienda IS NULL)) END)
          ORDER BY p.fecha DESC, p.id DESC)
        FROM (SELECT * FROM base ORDER BY fecha DESC, id DESC
              LIMIT LEAST(GREATEST(COALESCE(p_limit, 50), 1), 1000) OFFSET GREATEST(COALESCE(p_offset, 0), 0)) p
        CROSS JOIN LATERAL public._gasto_sugerir(p.motivo) s), '[]'::jsonb)));
END $$;

-- Cuentas desde las que se puede pagar, con su saldo.
CREATE OR REPLACE FUNCTION public.fn_gasto_cuentas(p_id_tienda bigint)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
BEGIN
  IF NOT public.fn_gasto_puede_escribir(p_id_tienda) THEN
    RAISE EXCEPTION 'Sin acceso a las cuentas de esta tienda' USING ERRCODE = '42501', HINT = 'GASTO_SIN_PERMISO';
  END IF;
  RETURN COALESCE((
    SELECT jsonb_agg(to_jsonb(c) ORDER BY c.origen, c.nombre, c.moneda) FROM (
      SELECT 'fondo_caja' AS origen, b.id AS id_cuenta, b.denominacion AS nombre, NULL::smallint AS id_medio_pago,
             NULL::text AS medio_pago, upper(m.codigo)::text AS moneda, COALESCE(s.saldo_disponible, 0) AS saldo,
             NULL::text AS inversor
      FROM public.dep_dat_banco b JOIN public.dep_nom_moneda m ON m.id = b.id_moneda
      LEFT JOIN public.dep_dat_saldo s ON s.id_banco = b.id AND s.idtienda = b.idtienda
      WHERE b.idtienda = p_id_tienda AND b.activo
      UNION ALL
      SELECT 'fondo_inversion', f.id, f.nombre, s.id_medio_pago, mp.denominacion, s.moneda, s.saldo, i.nombre
      FROM public.fdi_dat_cuenta f JOIN public.fdi_dat_saldo s ON s.id_cuenta = f.id
      JOIN public.app_nom_medio_pago mp ON mp.id = s.id_medio_pago
      LEFT JOIN public.fdi_dat_inversor i ON i.id = f.id_inversor
      WHERE f.id_tienda = p_id_tienda AND f.activo
        AND public._gasto_plan_avanzado(p_id_tienda)) c), '[]'::jsonb);
END $$;

-- G7: mismo contador que la bandeja. Conserva la firma que usan los clientes publicados.
CREATE OR REPLACE FUNCTION public.fn_count_pending_operations_optimized(
  p_id_tienda bigint, p_fecha_inicio date DEFAULT NULL, p_fecha_fin date DEFAULT NULL, p_user_uuid uuid DEFAULT NULL)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE v_total integer;
BEGIN
  IF NOT public.fn_gasto_puede_leer(p_id_tienda) THEN
    RETURN json_build_object('success', false, 'error', 'Usuario no autorizado para esta tienda',
      'total_count', 0, 'recepciones_count', 0, 'entregas_count', 0);
  END IF;
  SELECT count(*) INTO v_total FROM public._gasto_egresos(p_id_tienda, p_fecha_inicio, p_fecha_fin) e
  WHERE e.clasificacion IS NULL;
  RETURN json_build_object('success', true, 'total_count', v_total, 'recepciones_count', 0, 'entregas_count', v_total);
END $$;

-- 6. Permisos ---------------------------------------------------------------------

DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT oid::regprocedure AS fn, proname FROM pg_proc
           WHERE pronamespace = 'public'::regnamespace
             AND (proname LIKE 'fn\_gasto\_%' OR proname LIKE '\_gasto\_%' OR proname = 'fn_count_pending_operations_optimized')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', r.fn);
    IF r.proname NOT LIKE '\_gasto\_%' THEN
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated, service_role', r.fn);
    END IF;
  END LOOP;
END $$;

COMMIT;
