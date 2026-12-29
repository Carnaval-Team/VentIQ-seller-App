-- Finanzas · Gastos (4/4): incluir en «Salidas de caja» los gastos hechos
-- directamente desde el Fondo de Inversión (`fdi_dat_movimiento.tipo = 'gasto'`)
-- que no pasaron por el módulo de Gastos.
--
-- Requiere 01, 02 y 03. Idempotente.
-- IMPORTANTE: 05_aprobaciones.sql reemplaza fn_gasto_clasificar_egresos (y
-- _gasto_anular) para añadir límite y aprobaciones. Si se vuelve a aplicar 04,
-- aplicar 05 después.
--
-- Reglas:
--  * El movimiento ya sacó el dinero del Fondo: clasificarlo como gasto NO
--    vuelve a descontar saldo. Solo crea el registro contable enlazado por
--    `app_cont_gastos.id_movimiento_fdi`.
--  * Reclasificar un gasto del Fondo (por ejemplo a traslado) anula el gasto
--    sin devolver dinero, porque el egreso real sigue existiendo.
--  * Un gasto manual del Fondo (creado con fn_gasto_registrar) sí devuelve el
--    dinero al Fondo al anularse (D7). Un gasto creado al clasificar un
--    movimiento ya existente no devuelve dinero: el egreso real sigue
--    existiendo y el movimiento vuelve a la bandeja (lo aplica 05).
--  * Los movimientos se exponen en `_gasto_egresos` con id negativo para no
--    chocar con los ids de `app_dat_entregas_parciales_caja`.

BEGIN;

ALTER TABLE public.fdi_dat_movimiento
  ADD COLUMN IF NOT EXISTS clasificacion text,
  ADD COLUMN IF NOT EXISTS nota text,
  ADD COLUMN IF NOT EXISTS clasificado_por uuid,
  ADD COLUMN IF NOT EXISTS clasificado_at timestamptz;

ALTER TABLE public.fdi_dat_movimiento
  DROP CONSTRAINT IF EXISTS fdi_dat_movimiento_clasificacion_fin_check;
ALTER TABLE public.fdi_dat_movimiento
  ADD CONSTRAINT fdi_dat_movimiento_clasificacion_fin_check
  CHECK (clasificacion IS NULL OR clasificacion IN
    ('traslado', 'divisa', 'mercancia', 'ajuste_cobro', 'otro'));

-- Un movimiento puede volver a enlazarse a un gasto activo tras anular el
-- gasto anterior; el índice único solo cubre gastos activos.
DROP INDEX IF EXISTS public.uq_gasto_movimiento_fdi;
CREATE UNIQUE INDEX uq_gasto_movimiento_fdi
  ON public.app_cont_gastos (id_movimiento_fdi)
  WHERE id_movimiento_fdi IS NOT NULL AND estado <> 'anulado';

-- Anula sin tocar saldos: se usa al reclasificar un gasto del Fondo.
CREATE OR REPLACE FUNCTION public._gasto_anular_sin_devolucion(p_id_gasto bigint, p_motivo text)
RETURNS public.app_cont_gastos LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_gasto public.app_cont_gastos;
BEGIN
  SELECT * INTO v_gasto FROM public.app_cont_gastos WHERE id = p_id_gasto FOR UPDATE;
  IF v_gasto.estado = 'anulado' THEN
    RETURN v_gasto;
  END IF;
  UPDATE public.app_cont_gastos
  SET estado = 'anulado', anulado_por = auth.uid(), anulado_at = now(),
      motivo_anulacion = p_motivo, updated_at = now()
  WHERE id = p_id_gasto RETURNING * INTO v_gasto;
  PERFORM public._gasto_historial(v_gasto, 'ANULACION', 'Gasto anulado: ' || p_motivo);
  RETURN v_gasto;
END $$;

-- Bandeja: egresos del TPV + movimientos gasto del Fondo de Inversión.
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
    AND (p_hasta IS NULL OR e.fecha_entrega < p_hasta + 1)
  UNION ALL
  SELECT (-m.id)::bigint, NULL::bigint, 'Fondo de Inversión'::text, NULL::text,
         abs(m.monto)::numeric, upper(m.moneda)::text,
         COALESCE(NULLIF(btrim(m.descripcion), ''), NULLIF(btrim(m.observacion), ''),
                  'Gasto del Fondo de Inversión #' || m.id)::text,
         NULL::text, NULL::text, m.created_at, false,
         CASE WHEN g.id IS NOT NULL THEN 'gasto' ELSE m.clasificacion END,
         m.nota, g.id
  FROM public.fdi_dat_movimiento m
  LEFT JOIN public.app_cont_gastos g
    ON g.id_movimiento_fdi = m.id AND g.estado <> 'anulado'
  WHERE m.id_tienda = p_id_tienda AND m.tipo = 'gasto'
    -- Si un gasto enlazado se anuló devolviendo el dinero (D7), el movimiento
    -- ya quedó revertido y no debe volver a ofrecerse como pendiente. Una
    -- anulación por reclasificación no tiene id_movimiento_devolucion y sí
    -- vuelve a estar disponible.
    AND NOT EXISTS (
      SELECT 1 FROM public.app_cont_gastos ga
      WHERE ga.id_movimiento_fdi = m.id
        AND ga.estado = 'anulado'
        AND ga.id_movimiento_devolucion IS NOT NULL
    )
    AND (p_desde IS NULL OR m.created_at >= p_desde)
    AND (p_hasta IS NULL OR m.created_at < p_hasta + 1);
$$;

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

  -- Mismo orden siempre: dos usuarios a la vez esperan, no se bloquean mutuamente.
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
      IF v_egreso.id < 0 THEN
        -- Reclasificar un gasto del Fondo no devuelve dinero: el egreso real
        -- del Fondo sigue existiendo.
        PERFORM public._gasto_anular_sin_devolucion(
          v_egreso.id_gasto, COALESCE(v_nota, 'Salida reclasificada como ' || p_clasificacion));
      ELSE
        PERFORM public._gasto_anular(
          v_egreso.id_gasto, COALESCE(v_nota, 'Salida reclasificada como ' || p_clasificacion));
      END IF;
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
    END IF;

    IF v_egreso.id < 0 THEN
      -- El gasto activo es la fuente de verdad de 'gasto'; en el movimiento
      -- solo se guardan las demás clasificaciones.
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

REVOKE ALL ON FUNCTION public._gasto_anular_sin_devolucion(bigint, text) FROM PUBLIC, anon, authenticated;

COMMIT;
