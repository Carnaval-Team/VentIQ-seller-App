-- ============================================================================
-- Finanzas · Fase 5: dashboard, reportes y presupuesto por categoría
-- ============================================================================
-- Aplicar en newa primero. Depende de las fases 0 a 4 (01..05).
--
--  * R1: fn_fin_resumen devuelve gastos por naturaleza, función, relación con
--        la operación y comportamiento (fijo/variable), además de la utilidad
--        bruta, operativa y neta con la definición del apartado 5 del plan.
--  * R2: no se inventa rotación de inventario; se conserva el inventario real.
--  * R3: el cliente dibuja el gráfico con costo de ventas, gastos operativos,
--        gastos no operativos y utilidad neta (sin restar dos veces el costo).
--  * R7: fn_fin_tendencias y fn_fin_flujo_caja calculan la utilidad después
--        del costo de ventas y de todos los gastos confirmados.
--  * R9: margen bruto = utilidad bruta / ingresos; margen operativo y neto
--        quedan separados.
--  * R10: fn_fin_guardia acepta dueño, gerente, auditor y superadmin, que es
--        lo que permiten las rutas /financial-dashboard y /financial-reports.
--  * R4: presupuesto por subcategoría de gasto, con guardar/editar/copiar del
--        mes anterior mediante RPC. Se revoca la escritura directa en la tabla.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Guardia de lectura financiera (R10)
-- ---------------------------------------------------------------------------
create or replace function public.fn_fin_guardia(p_id_tienda bigint)
returns void
language plpgsql
stable
security definer
set search_path = pg_catalog, public
as $function$
begin
  if auth.uid() is null then
    raise exception 'Usuario no autenticado' using errcode = '42501';
  end if;
  if not (
    exists (
      select 1 from public.app_dat_dueno d
      where d.uuid = auth.uid() and d.id_tienda = p_id_tienda
    )
    or exists (
      select 1 from public.app_dat_gerente g
      where g.uuid = auth.uid() and g.id_tienda = p_id_tienda
    )
    or exists (
      select 1 from public.auditor a
      where a.uuid = auth.uid() and a.id_tienda = p_id_tienda
    )
    or exists (
      select 1 from public.app_dat_superadmin s
      where s.uuid = auth.uid() and s.activo
    )
  ) then
    raise exception 'Acceso denegado a la tienda: %', p_id_tienda
      using errcode = '42501';
  end if;
end;
$function$;

-- ---------------------------------------------------------------------------
-- 2. Base común del estado de resultados (sin inventario ni rankings)
-- ---------------------------------------------------------------------------
create or replace function public._fin_resumen_base(
  p_id_tienda bigint,
  p_desde date default null,
  p_hasta date default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public
as $function$
declare
  v_desde date := coalesce(p_desde, date_trunc('month', current_date)::date);
  v_hasta date := coalesce(p_hasta, current_date);
  v_ventas record;
  v_costo numeric := 0;
  v_ganancia_ventas numeric := 0;
  v_gastos numeric := 0;
  v_op numeric := 0;
  v_noop numeric := 0;
  v_cv numeric := 0;
  v_dist numeric := 0;
  v_adm numeric := 0;
  v_otros numeric := 0;
  v_fijos numeric := 0;
  v_variables numeric := 0;
  v_por_nat jsonb;
  v_por_fun jsonb;
  v_por_comp jsonb;
  v_por_rel jsonb;
  v_ingresos numeric;
  v_ub numeric;
  v_uo numeric;
  v_un numeric;
  v_mb numeric;
  v_mo numeric;
  v_mn numeric;
begin
  perform public.fn_fin_guardia(p_id_tienda);
  if v_hasta < v_desde then
    raise exception 'Fecha hasta debe ser posterior a fecha desde';
  end if;

  select * into v_ventas
  from public.fn_analisis_ventas_filtrado(
    p_id_tienda, null, null, v_desde, v_hasta, null
  );
  select coalesce(sum(costo_total_vendido), 0), coalesce(sum(ganancia_total), 0)
    into v_costo, v_ganancia_ventas
  from public.fn_reporte_ventas_gananciasv5(p_id_tienda::integer, v_desde, v_hasta);

  -- Los filtros normalizan valores nulos o desconocidos para que las
  -- dimensiones siempre sumen exactamente v_gastos.
  select
    coalesce(sum(monto), 0),
    coalesce(sum(monto) filter (
      where coalesce(relacion_operacion, 'operativo') <> 'no_operativo'
    ), 0),
    coalesce(sum(monto) filter (
      where relacion_operacion = 'no_operativo'
    ), 0),
    coalesce(sum(monto) filter (
      where coalesce(relacion_operacion, 'operativo') <> 'no_operativo'
        and funcion = 'costo_ventas'
    ), 0),
    coalesce(sum(monto) filter (
      where coalesce(relacion_operacion, 'operativo') <> 'no_operativo'
        and funcion = 'venta'
    ), 0),
    coalesce(sum(monto) filter (
      where coalesce(relacion_operacion, 'operativo') <> 'no_operativo'
        and funcion = 'administracion'
    ), 0),
    coalesce(sum(monto) filter (
      where coalesce(relacion_operacion, 'operativo') <> 'no_operativo'
        and coalesce(funcion, 'otros') not in ('costo_ventas', 'venta', 'administracion')
    ), 0),
    coalesce(sum(monto) filter (
      where comportamiento = 'fijo'
    ), 0),
    coalesce(sum(monto) filter (
      where coalesce(comportamiento, 'variable') <> 'fijo'
    ), 0)
  into
    v_gastos, v_op, v_noop, v_cv, v_dist, v_adm, v_otros, v_fijos, v_variables
  from public.app_v_gasto_confirmado
  where id_tienda = p_id_tienda
    and fecha between v_desde and v_hasta;

  select coalesce(jsonb_agg(jsonb_build_object(
           'clave', x.clave,
           'monto', x.monto,
           'porcentaje', case when v_gastos > 0
             then round(x.monto * 100 / v_gastos, 2) else 0 end
         ) order by x.monto desc, x.clave), '[]'::jsonb)
    into v_por_nat
  from (
    select coalesce(nullif(naturaleza, ''), 'otros') as clave, sum(monto) as monto
    from public.app_v_gasto_confirmado
    where id_tienda = p_id_tienda and fecha between v_desde and v_hasta
    group by 1
  ) x;

  select coalesce(jsonb_agg(jsonb_build_object(
           'clave', x.clave,
           'monto', x.monto,
           'porcentaje', case when v_gastos > 0
             then round(x.monto * 100 / v_gastos, 2) else 0 end
         ) order by x.monto desc, x.clave), '[]'::jsonb)
    into v_por_fun
  from (
    select case
             when funcion in ('costo_ventas', 'venta', 'administracion') then funcion
             else 'otros'
           end as clave,
           sum(monto) as monto
    from public.app_v_gasto_confirmado
    where id_tienda = p_id_tienda and fecha between v_desde and v_hasta
    group by 1
  ) x;

  select coalesce(jsonb_agg(jsonb_build_object(
           'clave', x.clave,
           'monto', x.monto,
           'porcentaje', case when v_gastos > 0
             then round(x.monto * 100 / v_gastos, 2) else 0 end
         ) order by x.monto desc, x.clave), '[]'::jsonb)
    into v_por_comp
  from (
    select case when comportamiento = 'fijo' then 'fijo' else 'variable' end as clave,
           sum(monto) as monto
    from public.app_v_gasto_confirmado
    where id_tienda = p_id_tienda and fecha between v_desde and v_hasta
    group by 1
  ) x;

  select coalesce(jsonb_agg(jsonb_build_object(
           'clave', x.clave,
           'monto', x.monto,
           'porcentaje', case when v_gastos > 0
             then round(x.monto * 100 / v_gastos, 2) else 0 end
         ) order by x.monto desc, x.clave), '[]'::jsonb)
    into v_por_rel
  from (
    select case when relacion_operacion = 'no_operativo' then 'no_operativo' else 'operativo' end as clave,
           sum(monto) as monto
    from public.app_v_gasto_confirmado
    where id_tienda = p_id_tienda and fecha between v_desde and v_hasta
    group by 1
  ) x;

  v_ingresos := coalesce(v_ventas.total_ingresos, 0);
  v_ub := v_ingresos - v_costo - v_cv;
  v_uo := v_ub - v_dist - v_adm - v_otros;
  v_un := v_uo - v_noop;
  v_mb := case when v_ingresos = 0 then 0 else round(v_ub / v_ingresos * 100, 2) end;
  v_mo := case when v_ingresos = 0 then 0 else round(v_uo / v_ingresos * 100, 2) end;
  v_mn := case when v_ingresos = 0 then 0 else round(v_un / v_ingresos * 100, 2) end;

  return jsonb_build_object(
    'periodo', jsonb_build_object('desde', v_desde, 'hasta', v_hasta),
    'ingresos', v_ingresos,
    'costo_ventas', v_costo,
    'ganancia_ventas', v_ganancia_ventas,
    'gastos', v_gastos,
    'gastos_operativos', v_op,
    'gastos_no_operativos', v_noop,
    'gastos_costo_ventas', v_cv,
    'gastos_distribucion', v_dist,
    'gastos_administracion', v_adm,
    'gastos_otros_operativos', v_otros,
    'gastos_fijos', v_fijos,
    'gastos_variables', v_variables,
    'utilidad_bruta', v_ub,
    'utilidad_operativa', v_uo,
    'utilidad_neta', v_un,
    'margen_bruto_pct', v_mb,
    'margen_operativo_pct', v_mo,
    'margen_pct', v_mn,
    'gastos_por_naturaleza', v_por_nat,
    'gastos_por_funcion', v_por_fun,
    'gastos_por_comportamiento', v_por_comp,
    'gastos_por_relacion', v_por_rel,
    'ticket_promedio', coalesce(v_ventas.ticket_promedio, 0),
    'total_ventas', coalesce(v_ventas.total_ventas, 0),
    'productos_vendidos', coalesce(v_ventas.productos_vendidos, 0),
    'metodos_pago', coalesce(v_ventas.metodos_pago, '[]'::jsonb),
    'top_productos', coalesce(v_ventas.top_productos, '[]'::jsonb),
    'top_categorias', coalesce(v_ventas.top_categorias, '[]'::jsonb),
    'resumen_diario', coalesce(v_ventas.resumen_diario, '[]'::jsonb)
  );
end;
$function$;

-- ---------------------------------------------------------------------------
-- 3. Resumen financiero (R1, R3, R9)
-- ---------------------------------------------------------------------------
create or replace function public.fn_fin_resumen(
  p_id_tienda bigint,
  p_desde date default null,
  p_hasta date default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public
as $function$
declare
  v_desde date := coalesce(p_desde, date_trunc('month', current_date)::date);
  v_hasta date := coalesce(p_hasta, current_date);
begin
  perform public.fn_fin_guardia(p_id_tienda);
  if v_hasta < v_desde then
    raise exception 'Fecha hasta debe ser posterior a fecha desde';
  end if;
  return public._fin_resumen_base(p_id_tienda, v_desde, v_hasta)
    || jsonb_build_object(
         'inventario',
         coalesce(public.get_inventario_analisis_tienda_json(p_id_tienda), '{}'::jsonb)
       );
end;
$function$;

-- ---------------------------------------------------------------------------
-- 4. Tendencias con costo de ventas (R7)
-- ---------------------------------------------------------------------------
create or replace function public.fn_fin_tendencias(
  p_id_tienda bigint,
  p_meses integer default 6
)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public
as $function$
declare
  v_meses integer := greatest(2, least(coalesce(p_meses, 6), 24));
  v_actual_desde date := date_trunc('month', current_date)::date;
  v_actual_hasta date := current_date;
  v_prev_desde date := (date_trunc('month', current_date) - interval '1 month')::date;
  v_prev_hasta date := (date_trunc('month', current_date) - interval '1 day')::date;
  v_actual jsonb;
  v_previo jsonb;
  v_serie jsonb := '[]'::jsonb;
  v_mes date;
  v_hasta_mes date;
  v_base jsonb;
  i integer;
begin
  perform public.fn_fin_guardia(p_id_tienda);
  v_actual := public.fn_fin_resumen(p_id_tienda, v_actual_desde, v_actual_hasta);
  v_previo := public.fn_fin_resumen(p_id_tienda, v_prev_desde, v_prev_hasta);

  for i in reverse (v_meses - 1)..0 loop
    v_mes := (date_trunc('month', current_date) - make_interval(months => i))::date;
    v_hasta_mes := least((v_mes + interval '1 month - 1 day')::date, current_date);
    v_base := public._fin_resumen_base(p_id_tienda, v_mes, v_hasta_mes);
    v_serie := v_serie || jsonb_build_array(jsonb_build_object(
      'mes', to_char(v_mes, 'YYYY-MM'),
      'ventas', (v_base ->> 'ingresos')::numeric,
      'costo_ventas', (v_base ->> 'costo_ventas')::numeric,
      'gastos', (v_base ->> 'gastos')::numeric,
      'utilidad_bruta', (v_base ->> 'utilidad_bruta')::numeric,
      'utilidad_operativa', (v_base ->> 'utilidad_operativa')::numeric,
      'utilidad', (v_base ->> 'utilidad_neta')::numeric,
      'margen_pct', (v_base ->> 'margen_pct')::numeric
    ));
  end loop;

  return jsonb_build_object(
    'serie', v_serie,
    'actual', v_actual,
    'anterior', v_previo,
    'delta_ingresos', (v_actual ->> 'ingresos')::numeric - (v_previo ->> 'ingresos')::numeric,
    'delta_gastos', (v_actual ->> 'gastos')::numeric - (v_previo ->> 'gastos')::numeric,
    'delta_utilidad', (v_actual ->> 'utilidad_neta')::numeric - (v_previo ->> 'utilidad_neta')::numeric,
    'delta_utilidad_bruta', (v_actual ->> 'utilidad_bruta')::numeric - (v_previo ->> 'utilidad_bruta')::numeric,
    'delta_utilidad_operativa', (v_actual ->> 'utilidad_operativa')::numeric - (v_previo ->> 'utilidad_operativa')::numeric,
    'delta_costo_ventas', (v_actual ->> 'costo_ventas')::numeric - (v_previo ->> 'costo_ventas')::numeric
  );
end;
$function$;

-- ---------------------------------------------------------------------------
-- 5. Flujo de caja: la tendencia también descuenta costo de ventas (R7)
-- ---------------------------------------------------------------------------
create or replace function public.fn_fin_flujo_caja(
  p_id_tienda bigint,
  p_dias integer default 60,
  p_meses_atras integer default 3
)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public
as $function$
declare
  v_dias integer := greatest(7, least(coalesce(p_dias, 60), 365));
  v_meses integer := greatest(2, least(coalesce(p_meses_atras, 3), 12));
  v_compromisos jsonb;
  v_serie jsonb;
begin
  perform public.fn_fin_guardia(p_id_tienda);

  with facturas as (
    select f.fecha_procesamiento as fecha,
           coalesce(p.denominacion, 'Proveedor') as acreedor,
           f.numero_factura as documento,
           f.valor as monto,
           coalesce(f.moneda, 'CUP') as moneda,
           'factura_proveedor'::text as origen
    from public.prv_dat_factura f
    left join public.app_dat_proveedor p on p.id = f.id_proveedor
    join public.prv_nom_estado_factura e on e.id = f.id_estado
    where f.idtienda = p_id_tienda and f.valor > 0
      and lower(e.denominacion) like '%pendiente%'
      and f.fecha_procesamiento <= current_date + v_dias
    union all
    select f.fecha_procesamiento, 'Importadora', f.numero_factura, f.valor,
           coalesce(f.moneda, 'CUP'), 'factura_importadora'
    from public.imp_dat_factura f
    join public.imp_nom_estado_factura e on e.id = f.id_estado
    where f.idtienda = p_id_tienda and f.valor > 0
      and lower(e.denominacion) like '%pendiente%'
      and f.fecha_procesamiento <= current_date + v_dias
    union all
    select c.fecha_factura,
           coalesce(p.denominacion, 'Proveedor'),
           c.numero_factura,
           c.total_financiado - coalesce((
             select sum(pg.monto_eq_total) from public.fdi_dat_compra_pago pg
             where pg.id_compra = c.id
           ), 0),
           c.moneda_total,
           'compra_fdi'
    from public.fdi_dat_compra c
    left join public.app_dat_proveedor p on p.id = c.id_proveedor
    where c.id_tienda = p_id_tienda
      and c.estado not ilike '%anul%'
      and c.estado not ilike '%cancel%'
      and c.total_financiado - coalesce((
        select sum(pg.monto_eq_total) from public.fdi_dat_compra_pago pg
        where pg.id_compra = c.id
      ), 0) > 0
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'fecha', fecha, 'acreedor', acreedor, 'documento', documento,
    'monto', monto, 'moneda', moneda, 'origen', origen, 'es_estimacion', false
  ) order by fecha), '[]'::jsonb)
  into v_compromisos
  from facturas;

  select jsonb_build_object(
    'pesimista', coalesce(min(neto), 0),
    'base', coalesce(round(avg(neto), 2), 0),
    'optimista', coalesce(max(neto), 0)
  )
  into v_serie
  from (
    select (
      public._fin_resumen_base(
        p_id_tienda,
        m.mes,
        least((m.mes + interval '1 month - 1 day')::date, current_date)
      ) ->> 'utilidad_neta'
    )::numeric as neto
    from (
      select generate_series(
        date_trunc('month', current_date) - ((v_meses - 1) || ' months')::interval,
        date_trunc('month', current_date),
        interval '1 month'
      )::date as mes
    ) m
  ) s;

  return jsonb_build_object(
    'disponible', coalesce(public.fn_fdi_reporte_caja(p_id_tienda), '{}'::jsonb),
    'compromisos', v_compromisos,
    'tendencia', jsonb_build_object(
      'metodo', 'rango_historico',
      'meses', v_meses,
      'es_estimacion', true,
      'rango', v_serie
    )
  );
end;
$function$;

-- ---------------------------------------------------------------------------
-- 6. Presupuesto por categoría (R4)
-- ---------------------------------------------------------------------------
alter table public.app_cont_presupuesto
  add column if not exists id_subcategoria_gasto bigint;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'app_cont_presupuesto_subcategoria_fk'
      and conrelid = 'public.app_cont_presupuesto'::regclass
  ) then
    alter table public.app_cont_presupuesto
      add constraint app_cont_presupuesto_subcategoria_fk
      foreign key (id_subcategoria_gasto)
      references public.app_nom_subcategoria_gasto(id)
      on delete restrict;
  end if;
end $$;

-- La unicidad anterior (centro, tipo) impedía más de una fila con centro y
-- tipo nulos por tienda y periodo. Se separa en dos índices parciales.
alter table public.app_cont_presupuesto
  drop constraint if exists app_cont_presupuesto_unico;

create unique index if not exists app_cont_presupuesto_centro_tipo_unico
  on public.app_cont_presupuesto (id_tienda, periodo, id_centro_costo, id_tipo_costo)
  nulls not distinct
  where id_subcategoria_gasto is null;

create unique index if not exists app_cont_presupuesto_categoria_unico
  on public.app_cont_presupuesto (id_tienda, periodo, id_subcategoria_gasto)
  where id_subcategoria_gasto is not null;

-- RLS: lectura para quien puede leer finanzas de la tienda; la escritura solo
-- ocurre por las RPC (SECURITY DEFINER) con fn_gasto_puede_escribir.
alter table public.app_cont_presupuesto enable row level security;

drop policy if exists app_cont_presupuesto_all on public.app_cont_presupuesto;
drop policy if exists app_cont_presupuesto_select on public.app_cont_presupuesto;
create policy app_cont_presupuesto_select
  on public.app_cont_presupuesto
  for select
  to authenticated
  using (public.fn_gasto_puede_leer(id_tienda));

revoke all on public.app_cont_presupuesto from public, anon;
revoke insert, update, delete, truncate on public.app_cont_presupuesto from authenticated;
grant select on public.app_cont_presupuesto to authenticated, service_role;

create or replace function public.fn_fin_presupuesto_guardar(
  p_id_tienda bigint,
  p_periodo date,
  p_id_subcategoria bigint,
  p_monto numeric
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $function$
declare
  v_periodo date;
  v_id bigint;
  v_eliminado integer := 0;
begin
  if not public.fn_gasto_puede_escribir(p_id_tienda) then
    raise exception 'Solo el dueño o un gerente puede modificar presupuestos'
      using errcode = '42501', hint = 'PRESUPUESTO_SIN_PERMISO';
  end if;
  if p_periodo is null then
    raise exception 'Indique el periodo del presupuesto'
      using errcode = '22023', hint = 'PRESUPUESTO_PERIODO_INVALIDO';
  end if;
  if p_id_subcategoria is null then
    raise exception 'Indique la categoría del presupuesto'
      using errcode = '22023', hint = 'PRESUPUESTO_CATEGORIA_REQUERIDA';
  end if;
  if p_monto is not null and p_monto < 0 then
    raise exception 'El presupuesto no puede ser negativo'
      using errcode = '22023', hint = 'PRESUPUESTO_MONTO_INVALIDO';
  end if;
  if not exists (
    select 1 from public.app_nom_subcategoria_gasto s
    where s.id = p_id_subcategoria
      and (s.id_tienda is null or s.id_tienda = p_id_tienda)
  ) then
    raise exception 'La categoría no existe para esta tienda'
      using errcode = '22023', hint = 'PRESUPUESTO_CATEGORIA_INVALIDA';
  end if;

  v_periodo := date_trunc('month', p_periodo)::date;

  if p_monto is null then
    delete from public.app_cont_presupuesto
    where id_tienda = p_id_tienda
      and periodo = v_periodo
      and id_subcategoria_gasto = p_id_subcategoria;
    get diagnostics v_eliminado = row_count;
    return jsonb_build_object(
      'eliminado', v_eliminado > 0,
      'periodo', v_periodo,
      'id_subcategoria_gasto', p_id_subcategoria
    );
  end if;

  insert into public.app_cont_presupuesto (
    id_tienda, periodo, id_subcategoria_gasto, monto, moneda, uuid_usuario
  )
  values (
    p_id_tienda, v_periodo, p_id_subcategoria, round(p_monto, 2), 'CUP', auth.uid()
  )
  on conflict (id_tienda, periodo, id_subcategoria_gasto)
    where id_subcategoria_gasto is not null
  do update set
    monto = excluded.monto,
    moneda = 'CUP',
    uuid_usuario = auth.uid()
  returning id into v_id;

  return jsonb_build_object(
    'id', v_id,
    'periodo', v_periodo,
    'id_subcategoria_gasto', p_id_subcategoria,
    'monto', round(p_monto, 2),
    'moneda', 'CUP'
  );
end;
$function$;

create or replace function public.fn_fin_presupuesto_copiar(
  p_id_tienda bigint,
  p_periodo date default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $function$
declare
  v_destino date := date_trunc('month', coalesce(p_periodo, current_date))::date;
  v_origen date := (date_trunc('month', coalesce(p_periodo, current_date)) - interval '1 month')::date;
  v_copiadas integer := 0;
  v_existentes integer := 0;
  v_origen_lineas integer := 0;
begin
  if not public.fn_gasto_puede_escribir(p_id_tienda) then
    raise exception 'Solo el dueño o un gerente puede modificar presupuestos'
      using errcode = '42501', hint = 'PRESUPUESTO_SIN_PERMISO';
  end if;

  select count(*) into v_origen_lineas
  from public.app_cont_presupuesto
  where id_tienda = p_id_tienda
    and periodo = v_origen
    and id_subcategoria_gasto is not null;

  with origen as (
    select id_subcategoria_gasto, monto
    from public.app_cont_presupuesto
    where id_tienda = p_id_tienda
      and periodo = v_origen
      and id_subcategoria_gasto is not null
  ), insertadas as (
    insert into public.app_cont_presupuesto (
      id_tienda, periodo, id_subcategoria_gasto, monto, moneda, uuid_usuario
    )
    select p_id_tienda, v_destino, o.id_subcategoria_gasto, o.monto, 'CUP', auth.uid()
    from origen o
    where not exists (
      select 1 from public.app_cont_presupuesto d
      where d.id_tienda = p_id_tienda
        and d.periodo = v_destino
        and d.id_subcategoria_gasto = o.id_subcategoria_gasto
    )
    returning id_subcategoria_gasto
  )
  select count(*) into v_copiadas from insertadas;

  select count(*) into v_existentes
  from public.app_cont_presupuesto
  where id_tienda = p_id_tienda
    and periodo = v_destino
    and id_subcategoria_gasto is not null;

  return jsonb_build_object(
    'origen', v_origen,
    'destino', v_destino,
    'lineas_origen', v_origen_lineas,
    'copiadas', v_copiadas,
    'existentes', greatest(v_existentes - v_copiadas, 0)
  );
end;
$function$;

create or replace function public.fn_fin_presupuesto_vs_real(
  p_id_tienda bigint,
  p_periodo date default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public
as $function$
declare
  v_periodo date := date_trunc('month', coalesce(p_periodo, current_date))::date;
  v_fin date := (date_trunc('month', coalesce(p_periodo, current_date)) + interval '1 month')::date;
  v_total_real numeric := 0;
  v_total_presupuesto numeric := 0;
  v_total_real_presupuestado numeric := 0;
  v_desviacion numeric := 0;
  v_filas jsonb := '[]'::jsonb;
  v_sin jsonb := '[]'::jsonb;
  v_porcentaje numeric;
begin
  perform public.fn_fin_guardia(p_id_tienda);

  select coalesce(sum(monto), 0) into v_total_real
  from public.app_v_gasto_confirmado
  where id_tienda = p_id_tienda
    and fecha >= v_periodo and fecha < v_fin;

  with real_cat as (
    select id_subcategoria_gasto, sum(monto) as real
    from public.app_v_gasto_confirmado
    where id_tienda = p_id_tienda
      and fecha >= v_periodo and fecha < v_fin
      and id_subcategoria_gasto is not null
    group by 1
  ), filas_cat as (
    select b.id,
           b.id_subcategoria_gasto,
           s.denominacion::text as subcategoria,
           c.denominacion::text as categoria,
           null::bigint as id_centro_costo,
           null::text as centro,
           null::bigint as id_tipo_costo,
           null::text as tipo,
           b.moneda,
           b.monto as presupuesto,
           coalesce(r.real, 0) as real
    from public.app_cont_presupuesto b
    join public.app_nom_subcategoria_gasto s on s.id = b.id_subcategoria_gasto
    left join public.app_nom_categoria_gasto c on c.id = s.id_categoria_gasto
    left join real_cat r on r.id_subcategoria_gasto = b.id_subcategoria_gasto
    where b.id_tienda = p_id_tienda
      and b.periodo = v_periodo
      and b.id_subcategoria_gasto is not null
  ), filas_legacy as (
    select b.id,
           null::bigint as id_subcategoria_gasto,
           null::text as subcategoria,
           null::text as categoria,
           b.id_centro_costo,
           cc.denominacion::text as centro,
           b.id_tipo_costo,
           tc.denominacion::text as tipo,
           b.moneda,
           b.monto as presupuesto,
           coalesce((
             select sum(g.monto)
             from public.app_v_gasto_confirmado g
             where g.id_tienda = p_id_tienda
               and g.fecha >= v_periodo and g.fecha < v_fin
               and g.id_centro_costo is not distinct from b.id_centro_costo
               and g.id_tipo_costo is not distinct from b.id_tipo_costo
           ), 0) as real
    from public.app_cont_presupuesto b
    left join public.app_cont_centro_costo cc on cc.id = b.id_centro_costo
    left join public.app_cont_tipo_costo tc on tc.id = b.id_tipo_costo
    where b.id_tienda = p_id_tienda
      and b.periodo = v_periodo
      and b.id_subcategoria_gasto is null
  ), todas as (
    select * from filas_cat
    union all
    select * from filas_legacy
  )
  select
    coalesce(jsonb_agg(jsonb_build_object(
      'id', id,
      'id_subcategoria_gasto', id_subcategoria_gasto,
      'subcategoria', subcategoria,
      'categoria', categoria,
      'id_centro_costo', id_centro_costo,
      'centro', centro,
      'id_tipo_costo', id_tipo_costo,
      'tipo', tipo,
      'moneda', moneda,
      'presupuesto', presupuesto,
      'real', real,
      'desviacion', real - presupuesto,
      'porcentaje', case when presupuesto > 0
        then round(real * 100 / presupuesto, 2) else null end,
      'excedido', real > presupuesto,
      'origen_presupuesto', case when id_subcategoria_gasto is not null
        then 'categoria' else 'centro_tipo' end
    ) order by
      case when id_subcategoria_gasto is not null then categoria else centro end nulls last,
      subcategoria nulls last,
      centro nulls last), '[]'::jsonb),
    coalesce(sum(presupuesto), 0),
    coalesce(sum(real), 0),
    coalesce(sum(real - presupuesto), 0)
  into v_filas, v_total_presupuesto, v_total_real_presupuestado, v_desviacion
  from todas;

  select coalesce(jsonb_agg(jsonb_build_object(
      'id_subcategoria_gasto', r.id_subcategoria_gasto,
      'subcategoria', s.denominacion,
      'categoria', c.denominacion,
      'real', r.real
    ) order by r.real desc), '[]'::jsonb)
    into v_sin
  from (
    select g.id_subcategoria_gasto, sum(g.monto) as real
    from public.app_v_gasto_confirmado g
    where g.id_tienda = p_id_tienda
      and g.fecha >= v_periodo and g.fecha < v_fin
      and g.id_subcategoria_gasto is not null
      and not exists (
        select 1 from public.app_cont_presupuesto b
        where b.id_tienda = p_id_tienda
          and b.periodo = v_periodo
          and b.id_subcategoria_gasto = g.id_subcategoria_gasto
      )
    group by g.id_subcategoria_gasto
  ) r
  left join public.app_nom_subcategoria_gasto s on s.id = r.id_subcategoria_gasto
  left join public.app_nom_categoria_gasto c on c.id = s.id_categoria_gasto;

  v_porcentaje := case when v_total_presupuesto > 0
    then round(v_total_real_presupuestado * 100 / v_total_presupuesto, 2)
    else null end;

  return jsonb_build_object(
    'periodo', v_periodo,
    'filas', v_filas,
    'sin_presupuesto', v_sin,
    'total_presupuesto', v_total_presupuesto,
    'total_real', v_total_real,
    'total_real_presupuestado', v_total_real_presupuestado,
    'total_sin_presupuesto', greatest(v_total_real - v_total_real_presupuestado, 0),
    'desviacion', v_desviacion,
    'porcentaje_uso', v_porcentaje
  );
end;
$function$;

-- ---------------------------------------------------------------------------
-- 7. Seguridad de funciones existentes y permisos de ejecución
-- ---------------------------------------------------------------------------
alter function public.fn_fin_reporte_rentabilidad(bigint, date, date) security definer;
alter function public.fn_fin_reporte_rentabilidad(bigint, date, date) set search_path = pg_catalog, public;
alter function public.fn_fin_rentabilidad_productos(bigint, date, date, integer) security definer;
alter function public.fn_fin_rentabilidad_productos(bigint, date, date, integer) set search_path = pg_catalog, public;

revoke all on function public.fn_fin_guardia(bigint) from public, anon, authenticated;
grant execute on function public.fn_fin_guardia(bigint) to service_role;

revoke all on function public._fin_resumen_base(bigint, date, date) from public, anon, authenticated;
grant execute on function public._fin_resumen_base(bigint, date, date) to service_role;

revoke all on function public.fn_fin_resumen(bigint, date, date) from public, anon;
grant execute on function public.fn_fin_resumen(bigint, date, date) to authenticated, service_role;

revoke all on function public.fn_fin_tendencias(bigint, integer) from public, anon;
grant execute on function public.fn_fin_tendencias(bigint, integer) to authenticated, service_role;

revoke all on function public.fn_fin_flujo_caja(bigint, integer, integer) from public, anon;
grant execute on function public.fn_fin_flujo_caja(bigint, integer, integer) to authenticated, service_role;

revoke all on function public.fn_fin_reporte_rentabilidad(bigint, date, date) from public, anon;
grant execute on function public.fn_fin_reporte_rentabilidad(bigint, date, date) to authenticated, service_role;

revoke all on function public.fn_fin_rentabilidad_productos(bigint, date, date, integer) from public, anon;
grant execute on function public.fn_fin_rentabilidad_productos(bigint, date, date, integer) to authenticated, service_role;

revoke all on function public.fn_fin_listar_aprobaciones(bigint, smallint) from public, anon;
grant execute on function public.fn_fin_listar_aprobaciones(bigint, smallint) to authenticated, service_role;

revoke all on function public.fn_fin_resolver_aprobacion(bigint, smallint, text) from public, anon;
grant execute on function public.fn_fin_resolver_aprobacion(bigint, smallint, text) to authenticated, service_role;

revoke all on function public.fn_fin_presupuesto_vs_real(bigint, date) from public, anon;
grant execute on function public.fn_fin_presupuesto_vs_real(bigint, date) to authenticated, service_role;

revoke all on function public.fn_fin_presupuesto_guardar(bigint, date, bigint, numeric) from public, anon;
grant execute on function public.fn_fin_presupuesto_guardar(bigint, date, bigint, numeric) to authenticated, service_role;

revoke all on function public.fn_fin_presupuesto_copiar(bigint, date) from public, anon;
grant execute on function public.fn_fin_presupuesto_copiar(bigint, date) to authenticated, service_role;
