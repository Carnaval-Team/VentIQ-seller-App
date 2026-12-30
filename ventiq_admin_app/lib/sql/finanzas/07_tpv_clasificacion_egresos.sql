-- ============================================================================
-- Finanzas · Fase 6: clasificación de egresos desde el TPV
-- ============================================================================
-- Aplicar en newa primero. Depende de las fases 1 a 5 (01..06).
--
--  * El vendedor responde «¿es un gasto?» y, si lo es, elige una subcategoría.
--    El servidor crea el gasto (con las dimensiones de la subcategoría) en la
--    misma transacción del alta del egreso, de forma idempotente.
--  * Las versiones antiguas del TPV siguen usando v2: sus egresos llegan sin
--    clasificar a la bandeja del Admin.
--  * El Admin puede corregir la categoría de un egreso ya clasificado como
--    gasto llamando a fn_gasto_clasificar_egresos; se edita el gasto
--    existente sin anularlo ni duplicarlo.
--  * Los egresos con «Contabilizar en Fondo de Caja» se registran como
--    traslado (no llegan por las RPC v3 de clasificación de gasto).
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. ¿El usuario puede leer las categorías de gasto desde el TPV?
-- ---------------------------------------------------------------------------
create or replace function public._gasto_usuario_tpv_tienda(p_id_tienda bigint)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public
as $function$
  select
    exists (
      select 1 from public.app_dat_dueno d
      where d.uuid = auth.uid() and d.id_tienda = p_id_tienda
    )
    or exists (
      select 1 from public.app_dat_gerente g
      where g.uuid = auth.uid() and g.id_tienda = p_id_tienda
    )
    or exists (
      select 1 from public.app_dat_supervisor s
      where s.uuid = auth.uid() and s.id_tienda = p_id_tienda
    )
    or exists (
      select 1 from public.auditor a
      where a.uuid = auth.uid() and a.id_tienda = p_id_tienda
    )
    or exists (
      select 1
      from public.app_dat_vendedor v
      join public.app_dat_tpv t on t.id = v.id_tpv
      where v.uuid = auth.uid() and t.id_tienda = p_id_tienda
    )
    or exists (
      select 1
      from public.app_dat_almacenero a
      join public.app_dat_almacen al on al.id = a.id_almacen
      where a.uuid = auth.uid() and al.id_tienda = p_id_tienda
    )
    or exists (
      select 1 from public.app_dat_superadmin sa
      where sa.uuid = auth.uid() and sa.activo
    );
$function$;

revoke all on function public._gasto_usuario_tpv_tienda(bigint) from public, anon;
grant execute on function public._gasto_usuario_tpv_tienda(bigint)
  to authenticated, service_role;

-- Las subcategorías globales ya las puede leer cualquier autenticado por la
-- política existente. Se abre solo la lectura de las propias de la tienda
-- para vendedores/almaceneros del TPV (la escritura no cambia).
drop policy if exists subcategoria_gasto_select_tpv
  on public.app_nom_subcategoria_gasto;
create policy subcategoria_gasto_select_tpv
  on public.app_nom_subcategoria_gasto
  for select
  to authenticated
  using (
    id_tienda is not null
    and public._gasto_usuario_tpv_tienda(id_tienda)
  );

drop policy if exists categoria_gasto_select_tpv
  on public.app_nom_categoria_gasto;
create policy categoria_gasto_select_tpv
  on public.app_nom_categoria_gasto
  for select
  to authenticated
  using (
    id_tienda is not null
    and public._gasto_usuario_tpv_tienda(id_tienda)
  );

-- ---------------------------------------------------------------------------
-- 2. Bandeja: devolver también la categoría del gasto ya clasificado.
--    Se cambia el tipo de retorno; por eso se recrea (no CREATE OR REPLACE).
-- ---------------------------------------------------------------------------
drop function if exists public._gasto_egresos(bigint, date, date);

create function public._gasto_egresos(
  p_id_tienda bigint,
  p_desde date,
  p_hasta date
)
returns table(
  id bigint,
  id_turno bigint,
  tpv text,
  vendedor text,
  monto numeric,
  moneda text,
  motivo text,
  recibe text,
  autoriza text,
  fecha timestamp with time zone,
  a_fondo_caja boolean,
  clasificacion text,
  nota text,
  id_gasto bigint,
  id_subcategoria_gasto bigint
)
language sql
stable
security definer
set search_path = pg_catalog, public
as $function$
  SELECT e.id, e.id_turno, t.denominacion::text, NULLIF(btrim(concat_ws(' ', tr.nombres, tr.apellidos)), ''),
         e.monto_entrega, COALESCE(e.moneda::text, 'CUP'), e.motivo_entrega, e.nombre_recibe::text,
         e.nombre_autoriza::text, e.fecha_entrega, f.hay,
         CASE WHEN f.hay THEN 'traslado' ELSE ep.clasificacion END, ep.nota, g.id, g.id_subcategoria_gasto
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
         m.nota, g.id, g.id_subcategoria_gasto
  FROM public.fdi_dat_movimiento m
  LEFT JOIN public.app_cont_gastos g
    ON g.id_movimiento_fdi = m.id AND g.estado <> 'anulado'
  WHERE m.id_tienda = p_id_tienda AND m.tipo = 'gasto'
    AND NOT EXISTS (
      SELECT 1 FROM public.app_cont_gastos ga
      WHERE ga.id_movimiento_fdi = m.id
        AND ga.estado = 'anulado'
        AND ga.id_movimiento_devolucion IS NOT NULL
    )
    AND (p_desde IS NULL OR m.created_at >= p_desde)
    AND (p_hasta IS NULL OR m.created_at < p_hasta + 1);
$function$;

revoke all on function public._gasto_egresos(bigint, date, date)
  from public, anon, authenticated;
grant execute on function public._gasto_egresos(bigint, date, date)
  to service_role;

-- ---------------------------------------------------------------------------
-- 3. Clasificar un egreso del TPV como gasto (idempotente)
-- ---------------------------------------------------------------------------
create or replace function public._gasto_clasificar_egreso_tpv(
  p_client_uuid uuid,
  p_id_egreso bigint,
  p_id_subcategoria bigint
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $function$
declare
  v_egreso public.app_dat_entregas_parciales_caja%rowtype;
  v_store bigint;
  v_proc public.app_cont_egresos_procesados%rowtype;
  v_existente public.app_cont_gastos%rowtype;
  v_gasto public.app_cont_gastos%rowtype;
  v_limite numeric;
begin
  if p_id_egreso is null or p_id_subcategoria is null then
    return jsonb_build_object('clasificado', false);
  end if;

  select * into v_egreso
  from public.app_dat_entregas_parciales_caja
  where id = p_id_egreso;
  if not found then
    raise exception 'El egreso no existe'
      using errcode = '22023', hint = 'GASTO_EGRESO_INVALIDO';
  end if;

  select t.id_tienda into v_store
  from public.app_dat_caja_turno ct
  join public.app_dat_tpv t on t.id = ct.id_tpv
  where ct.id = v_egreso.id_turno;
  if v_store is null then
    raise exception 'No se encontró la tienda del egreso'
      using errcode = '22023', hint = 'GASTO_EGRESO_INVALIDO';
  end if;

  -- Si ya hay una clasificación (de esta RPC o de una corrección del Admin),
  -- se devuelve la existente y no se toca nada.
  select * into v_proc
  from public.app_cont_egresos_procesados
  where id_egreso = p_id_egreso;
  if found then
    select * into v_existente
    from public.app_cont_gastos
    where id_egreso = p_id_egreso and estado <> 'anulado'
    order by id desc limit 1;
    return jsonb_build_object(
      'clasificado', true,
      'ya_clasificado', true,
      'id_gasto', v_existente.id,
      'id_subcategoria_gasto', v_existente.id_subcategoria_gasto,
      'estado_gasto', v_existente.estado
    );
  end if;

  -- Idempotencia por la clave del cliente: si el gasto se creó y luego se
  -- anuló, un reintento tardío no lo vuelve a crear.
  select * into v_existente
  from public.app_cont_gastos
  where client_uuid = p_client_uuid
     or (id_egreso = p_id_egreso and estado <> 'anulado')
  order by id desc limit 1;
  if found then
    return jsonb_build_object(
      'clasificado', true,
      'ya_clasificado', true,
      'id_gasto', v_existente.id,
      'id_subcategoria_gasto', v_existente.id_subcategoria_gasto,
      'estado_gasto', v_existente.estado
    );
  end if;

  v_gasto := public._gasto_insertar(
    p_id_tienda := v_store,
    p_id_subcategoria := p_id_subcategoria,
    p_monto := v_egreso.monto_entrega,
    p_moneda := v_egreso.moneda,
    p_momento := v_egreso.fecha_entrega,
    p_descripcion := COALESCE(
      NULLIF(btrim(v_egreso.motivo_entrega), ''),
      'Salida de caja #' || p_id_egreso
    ),
    p_origen := 'egreso_tpv',
    p_id_egreso := p_id_egreso,
    p_id_banco := null,
    p_id_cuenta_fdi := null,
    p_id_medio_pago := v_egreso.id_medio_pago,
    p_beneficiario := v_egreso.nombre_recibe,
    p_comprobante := null,
    p_id_centro_costo := null,
    p_dimensiones := null,
    p_client_uuid := p_client_uuid
  );

  v_limite := public._gasto_limite_cup(v_store);
  if v_limite is not null and v_gasto.monto_cup > v_limite then
    update public.app_cont_gastos
    set estado = 'pendiente_aprobacion', updated_at = now()
    where id = v_gasto.id
    returning * into v_gasto;
    insert into public.app_cont_aprobacion_gastos
      (id_tienda, id_gasto, monto, descripcion, estado, solicitado_por)
    values (v_store, v_gasto.id, v_gasto.monto_cup, v_gasto.descripcion, 1, auth.uid());
  end if;

  insert into public.app_cont_egresos_procesados
    (id_egreso, id_tienda, estado, clasificacion, nota, procesado_por, fecha_procesado)
  values (p_id_egreso, v_store, 'aceptado', 'gasto', 'Clasificado en TPV', auth.uid(), now())
  on conflict (id_egreso) do update set
    id_tienda = excluded.id_tienda,
    estado = excluded.estado,
    clasificacion = excluded.clasificacion,
    nota = excluded.nota,
    procesado_por = excluded.procesado_por,
    fecha_procesado = excluded.fecha_procesado;

  insert into public.app_cont_historial_actividades
    (tipo_actividad, descripcion, entidad_tipo, entidad_id, monto, usuario_id, id_tienda, metadata)
  values (
    'egreso_clasificado',
    format('Salida de caja #%s: de pendiente a gasto (TPV)', p_id_egreso),
    'operacion', p_id_egreso, v_egreso.monto_entrega, auth.uid(), v_store,
    jsonb_build_object(
      'moneda', v_egreso.moneda, 'anterior', 'pendiente', 'nueva', 'gasto',
      'id_gasto', v_gasto.id, 'id_subcategoria_gasto', v_gasto.id_subcategoria_gasto,
      'fuente', 'tpv'
    )
  );

  return jsonb_build_object(
    'clasificado', true,
    'ya_clasificado', false,
    'id_gasto', v_gasto.id,
    'id_subcategoria_gasto', v_gasto.id_subcategoria_gasto,
    'estado_gasto', v_gasto.estado
  );
end;
$function$;

revoke all on function public._gasto_clasificar_egreso_tpv(uuid, bigint, bigint)
  from public, anon, authenticated;
grant execute on function public._gasto_clasificar_egreso_tpv(uuid, bigint, bigint)
  to service_role;

-- ---------------------------------------------------------------------------
-- 4. Altas v3: egreso + clasificación en la misma transacción
-- ---------------------------------------------------------------------------
create or replace function public.fn_registrar_egreso_offline_v3_m01(
  p_client_uuid uuid,
  p_id_turno bigint,
  p_monto_entrega numeric,
  p_nombre_recibe character varying,
  p_nombre_autoriza character varying,
  p_motivo_entrega text,
  p_id_medio_pago smallint default null,
  p_uuid_usuario uuid default null,
  p_moneda text default 'CUP',
  p_id_subcategoria bigint default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $function$
declare
  v_res jsonb;
  v_id bigint;
  v_store bigint;
begin
  if auth.uid() is null or p_client_uuid is null or p_id_turno is null then
    raise exception 'Solicitud no autorizada' using errcode = '42501';
  end if;

  select t.id_tienda into v_store
  from public.app_dat_caja_turno ct
  join public.app_dat_tpv t on t.id = ct.id_tpv
  where ct.id = p_id_turno;
  if v_store is null or not public._gasto_usuario_tpv_tienda(v_store) then
    raise exception 'Solicitud no autorizada' using errcode = '42501';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_client_uuid::text, 0));
  v_res := public.fn_registrar_egreso_offline_v2_m01(
    p_client_uuid := p_client_uuid,
    p_id_turno := p_id_turno,
    p_monto_entrega := p_monto_entrega,
    p_nombre_recibe := p_nombre_recibe,
    p_nombre_autoriza := p_nombre_autoriza,
    p_motivo_entrega := p_motivo_entrega,
    p_id_medio_pago := p_id_medio_pago,
    p_uuid_usuario := p_uuid_usuario,
    p_moneda := p_moneda
  );

  if coalesce((v_res ->> 'success')::boolean, false) then
    v_id := nullif(v_res ->> 'egreso_id', '')::bigint;
    if v_id is not null and p_id_subcategoria is not null then
      begin
        v_res := v_res || public._gasto_clasificar_egreso_tpv(
          p_client_uuid, v_id, p_id_subcategoria
        );
      exception when others then
        -- El egreso ya quedó registrado: si la clasificación falla (por
        -- ejemplo, una subcategoría que ya no existe o falta la tasa), no se
        -- pierde el egreso ni se deja la cola del TPV bloqueada. Llega sin
        -- clasificar a la bandeja del Admin.
        v_res := v_res || jsonb_build_object(
          'clasificado', false,
          'clasificacion_error', SQLERRM
        );
      end;
    end if;
  end if;

  return v_res;
end;
$function$;

create or replace function public.fn_registrar_egreso_offline_v3(
  p_client_uuid uuid,
  p_id_turno bigint,
  p_monto_entrega numeric,
  p_nombre_recibe character varying,
  p_nombre_autoriza character varying,
  p_motivo_entrega text,
  p_id_medio_pago smallint default null,
  p_uuid_usuario uuid default null,
  p_moneda text default 'CUP',
  p_id_subcategoria bigint default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $function$
declare
  v_res jsonb;
  v_id bigint;
  v_store bigint;
begin
  if auth.uid() is null or p_client_uuid is null or p_id_turno is null then
    raise exception 'Solicitud no autorizada' using errcode = '42501';
  end if;

  select t.id_tienda into v_store
  from public.app_dat_caja_turno ct
  join public.app_dat_tpv t on t.id = ct.id_tpv
  where ct.id = p_id_turno;
  if v_store is null or not public._gasto_usuario_tpv_tienda(v_store) then
    raise exception 'Solicitud no autorizada' using errcode = '42501';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_client_uuid::text, 0));
  v_res := public.fn_registrar_egreso_offline_v2(
    p_client_uuid := p_client_uuid,
    p_id_turno := p_id_turno,
    p_monto_entrega := p_monto_entrega,
    p_nombre_recibe := p_nombre_recibe,
    p_nombre_autoriza := p_nombre_autoriza,
    p_motivo_entrega := p_motivo_entrega,
    p_id_medio_pago := p_id_medio_pago,
    p_uuid_usuario := p_uuid_usuario,
    p_moneda := p_moneda
  );

  if coalesce((v_res ->> 'success')::boolean, false) then
    v_id := nullif(v_res ->> 'egreso_id', '')::bigint;
    if v_id is not null and p_id_subcategoria is not null then
      begin
        v_res := v_res || public._gasto_clasificar_egreso_tpv(
          p_client_uuid, v_id, p_id_subcategoria
        );
      exception when others then
        v_res := v_res || jsonb_build_object(
          'clasificado', false,
          'clasificacion_error', SQLERRM
        );
      end;
    end if;
  end if;

  return v_res;
end;
$function$;

revoke all on function public.fn_registrar_egreso_offline_v3_m01(
  uuid, bigint, numeric, character varying, character varying, text, smallint, uuid, text, bigint
) from public, anon;
grant execute on function public.fn_registrar_egreso_offline_v3_m01(
  uuid, bigint, numeric, character varying, character varying, text, smallint, uuid, text, bigint
) to authenticated, service_role;

revoke all on function public.fn_registrar_egreso_offline_v3(
  uuid, bigint, numeric, character varying, character varying, text, smallint, uuid, text, bigint
) from public, anon;
grant execute on function public.fn_registrar_egreso_offline_v3(
  uuid, bigint, numeric, character varying, character varying, text, smallint, uuid, text, bigint
) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 5. Admin: corregir la categoría de un egreso ya clasificado como gasto
-- ---------------------------------------------------------------------------
create or replace function public.fn_gasto_clasificar_egresos(
  p_id_tienda bigint,
  p_ids bigint[],
  p_clasificacion text,
  p_id_subcategoria bigint default null,
  p_nota text default null,
  p_id_centro_costo bigint default null,
  p_dimensiones jsonb default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $function$
declare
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
begin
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

    -- Corrección de una clasificación existente: mismo gasto, otra categoría.
    IF v_anterior = 'gasto' AND p_clasificacion = 'gasto' AND v_egreso.id_gasto IS NOT NULL THEN
      IF (SELECT id_subcategoria_gasto FROM public.app_cont_gastos WHERE id = v_egreso.id_gasto)
         IS NOT DISTINCT FROM p_id_subcategoria THEN
        CONTINUE;
      END IF;
      PERFORM public.fn_gasto_editar(
        v_egreso.id_gasto,
        jsonb_build_object('id_subcategoria_gasto', p_id_subcategoria)
          || COALESCE(p_dimensiones, '{}'::jsonb)
      );
      INSERT INTO public.app_cont_historial_actividades
        (tipo_actividad, descripcion, entidad_tipo, entidad_id, monto, usuario_id, id_tienda, metadata)
      VALUES (
        'egreso_clasificado',
        format('Salida de caja #%s: categoría de gasto corregida a #%s', v_egreso.id, p_id_subcategoria),
        'operacion', v_egreso.id, v_egreso.monto, auth.uid(), p_id_tienda,
        jsonb_build_object(
          'moneda', v_egreso.moneda, 'anterior', 'gasto', 'nueva', 'gasto',
          'id_gasto', v_egreso.id_gasto, 'id_subcategoria_gasto', p_id_subcategoria,
          'fuente', CASE WHEN v_egreso.id < 0 THEN 'fondo_inversion' ELSE 'egreso_tpv' END
        )
      );
      v_cambiados := v_cambiados + 1;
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
END $function$;
