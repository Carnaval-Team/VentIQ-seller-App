-- Fase 4 — backend del módulo Finanzas del admin.
--
-- Construye lo que `financial_dashboard_service.dart` y
-- `financial_reports_service.dart` ya invocaban y no existía, **reutilizando**
-- las RPC analíticas que ya calculan el dato:
--   * fn_analisis_ventas_filtrado  → ingresos, ticket, margen, métodos, top
--   * fn_reporte_ventas_gananciasv5 → costo de lo vendido y ganancia
--   * fn_analisis_productos_venta3  → rentabilidad por producto
--   * fn_top_utilidad_productos / fn_productos_utilidad_negativa
--   * get_margenes_comerciales_by_tienda
--   * get_inventario_analisis_tienda_json
--   * fn_fdi_reporte_caja           → caja y liquidez
-- No se modifican esas funciones: las fachadas solo leen.
--
-- Tablas nuevas (únicas del plan):
--   * app_cont_presupuesto
--   * app_cont_aprobacion_gastos
--
-- Seguridad: las fachadas son SECURITY INVOKER y validan tienda; las tablas
-- llevan RLS con `fn_user_can_access_tienda`. El bloque final revoca
-- PUBLIC/anon de las analíticas expuestas de más (dejando authenticated).

-- ============================================================================
-- 1. Tablas
-- ============================================================================

create table if not exists public.app_cont_presupuesto (
    id bigserial primary key,
    id_tienda bigint not null,
    periodo date not null,
    id_centro_costo bigint,
    id_tipo_costo bigint,
    monto numeric(14, 2) not null check (monto >= 0),
    moneda text not null default 'CUP',
    uuid_usuario uuid,
    created_at timestamptz not null default now(),
    constraint app_cont_presupuesto_unico
        unique nulls not distinct (id_tienda, periodo, id_centro_costo, id_tipo_costo)
);

create index if not exists idx_cont_presupuesto_tienda_periodo
    on public.app_cont_presupuesto (id_tienda, periodo);

alter table public.app_cont_presupuesto enable row level security;

drop policy if exists app_cont_presupuesto_all on public.app_cont_presupuesto;
create policy app_cont_presupuesto_all on public.app_cont_presupuesto
    for all to authenticated
    using (fn_user_can_access_tienda(id_tienda))
    with check (fn_user_can_access_tienda(id_tienda));

revoke all on public.app_cont_presupuesto from anon;
grant select, insert, update, delete on public.app_cont_presupuesto to authenticated;
grant usage, select on sequence public.app_cont_presupuesto_id_seq to authenticated;

create table if not exists public.app_cont_aprobacion_gastos (
    id bigserial primary key,
    id_tienda bigint not null,
    id_gasto bigint,
    monto numeric(14, 2) not null default 0,
    descripcion text,
    estado smallint not null default 1 check (estado in (1, 2, 3)),
    solicitado_por uuid default auth.uid(),
    resuelto_por uuid,
    motivo text,
    created_at timestamptz not null default now(),
    resuelto_at timestamptz
);

create index if not exists idx_cont_aprobacion_tienda_estado
    on public.app_cont_aprobacion_gastos (id_tienda, estado);

alter table public.app_cont_aprobacion_gastos enable row level security;

drop policy if exists app_cont_aprobacion_gastos_all on public.app_cont_aprobacion_gastos;
create policy app_cont_aprobacion_gastos_all on public.app_cont_aprobacion_gastos
    for all to authenticated
    using (fn_user_can_access_tienda(id_tienda))
    with check (fn_user_can_access_tienda(id_tienda));

revoke all on public.app_cont_aprobacion_gastos from anon;
grant select, insert, update, delete on public.app_cont_aprobacion_gastos to authenticated;
grant usage, select on sequence public.app_cont_aprobacion_gastos_id_seq to authenticated;

-- ============================================================================
-- 2. Guardia común
-- ============================================================================

create or replace function public.fn_fin_guardia(p_id_tienda bigint)
returns void
language plpgsql
security invoker
as $function$
begin
    if auth.uid() is null then
        raise exception 'Usuario no autenticado';
    end if;
    if not fn_validar_acceso_tienda(p_id_tienda, auth.uid()) then
        raise exception 'Acceso denegado a la tienda: %', p_id_tienda;
    end if;
end;
$function$;

-- ============================================================================
-- 3. Resumen / estado de resultados
-- ============================================================================

create or replace function public.fn_fin_resumen(
    p_id_tienda bigint,
    p_desde date default null,
    p_hasta date default null
)
returns jsonb
language plpgsql
security invoker
as $function$
declare
    v_desde date := coalesce(p_desde, date_trunc('month', current_date)::date);
    v_hasta date := coalesce(p_hasta, current_date);
    v_ventas record;
    v_costo numeric := 0;
    v_ganancia numeric := 0;
    v_gastos numeric := 0;
    v_utilidad_bruta numeric;
    v_utilidad_neta numeric;
    v_margen numeric;
begin
    perform fn_fin_guardia(p_id_tienda);
    if v_hasta < v_desde then
        raise exception 'Fecha hasta debe ser posterior a fecha desde';
    end if;

    select * into v_ventas
    from fn_analisis_ventas_filtrado(p_id_tienda, null, null, v_desde, v_hasta, null);

    select coalesce(sum(costo_total_vendido), 0), coalesce(sum(ganancia_total), 0)
      into v_costo, v_ganancia
    from fn_reporte_ventas_gananciasv5(p_id_tienda::integer, v_desde, v_hasta);

    select coalesce(sum(monto), 0) into v_gastos
    from app_cont_gastos
    where id_tienda = p_id_tienda and fecha between v_desde and v_hasta;

    v_utilidad_bruta := coalesce(v_ventas.total_ingresos, 0) - v_costo;
    v_utilidad_neta := v_utilidad_bruta - v_gastos;
    v_margen := case when coalesce(v_ventas.total_ingresos, 0) = 0 then 0
                     else (v_utilidad_neta / v_ventas.total_ingresos) * 100 end;

    return jsonb_build_object(
        'periodo', jsonb_build_object('desde', v_desde, 'hasta', v_hasta),
        'ingresos', coalesce(v_ventas.total_ingresos, 0),
        'costo_ventas', v_costo,
        'gastos', v_gastos,
        'utilidad_bruta', v_utilidad_bruta,
        'utilidad_neta', v_utilidad_neta,
        'margen_pct', round(v_margen, 2),
        'ticket_promedio', coalesce(v_ventas.ticket_promedio, 0),
        'total_ventas', coalesce(v_ventas.total_ventas, 0),
        'productos_vendidos', coalesce(v_ventas.productos_vendidos, 0),
        'metodos_pago', coalesce(v_ventas.metodos_pago, '[]'::jsonb),
        'top_productos', coalesce(v_ventas.top_productos, '[]'::jsonb),
        'top_categorias', coalesce(v_ventas.top_categorias, '[]'::jsonb),
        'resumen_diario', coalesce(v_ventas.resumen_diario, '[]'::jsonb),
        'inventario', coalesce(get_inventario_analisis_tienda_json(p_id_tienda), '{}'::jsonb)
    );
end;
$function$;

-- ============================================================================
-- 4. Rentabilidad por producto y categoría
-- ============================================================================

create or replace function public.fn_fin_rentabilidad_productos(
    p_id_tienda bigint,
    p_desde date default null,
    p_hasta date default null,
    p_limit integer default 50
)
returns jsonb
language plpgsql
security invoker
as $function$
declare
    v_desde date := coalesce(p_desde, date_trunc('month', current_date)::date);
    v_hasta date := coalesce(p_hasta, current_date);
    v_limit integer := greatest(1, least(coalesce(p_limit, 50), 200));
begin
    perform fn_fin_guardia(p_id_tienda);
    if v_hasta < v_desde then
        raise exception 'Fecha hasta debe ser posterior a fecha desde';
    end if;

    return jsonb_build_object(
        'productos', coalesce((
            select jsonb_agg(to_jsonb(t))
            from (
                select *
                from fn_analisis_productos_venta3(
                    p_id_tienda, v_desde::timestamp, v_hasta::timestamp
                )
                order by ganancia_cup desc nulls last
                limit v_limit
            ) t
        ), '[]'::jsonb),
        'top_utilidad', coalesce((
            select jsonb_agg(to_jsonb(t))
            from fn_top_utilidad_productos(v_limit, p_id_tienda, null) t
        ), '[]'::jsonb),
        'utilidad_negativa', coalesce((
            select jsonb_agg(to_jsonb(t))
            from fn_productos_utilidad_negativa(v_limit, p_id_tienda, null) t
        ), '[]'::jsonb),
        'margen_configurado', (
            select jsonb_build_object(
                'productos_con_margen', count(*),
                'margen_promedio', coalesce(round(avg(margen_deseado), 2), 0)
            )
            from get_margenes_comerciales_by_tienda(p_id_tienda)
            where margen_deseado is not null
        )
    );
end;
$function$;

-- ============================================================================
-- 5. Tendencias y comparación de periodos
-- ============================================================================

create or replace function public.fn_fin_tendencias(
    p_id_tienda bigint,
    p_meses integer default 6
)
returns jsonb
language plpgsql
security invoker
as $function$
declare
    v_meses integer := greatest(2, least(coalesce(p_meses, 6), 24));
    v_actual_desde date := date_trunc('month', current_date)::date;
    v_actual_hasta date := current_date;
    v_prev_desde date := (date_trunc('month', current_date) - interval '1 month')::date;
    v_prev_hasta date := (date_trunc('month', current_date) - interval '1 day')::date;
    v_actual jsonb;
    v_previo jsonb;
begin
    perform fn_fin_guardia(p_id_tienda);

    v_actual := fn_fin_resumen(p_id_tienda, v_actual_desde, v_actual_hasta);
    v_previo := fn_fin_resumen(p_id_tienda, v_prev_desde, v_prev_hasta);

    return jsonb_build_object(
        'serie', coalesce((
            select jsonb_agg(jsonb_build_object(
                'mes', to_char(m.mes, 'YYYY-MM'),
                'ventas', coalesce(v.ventas, 0),
                'gastos', coalesce(g.gastos, 0),
                'utilidad', coalesce(v.ventas, 0) - coalesce(g.gastos, 0)
            ) order by m.mes)
            from generate_series(
                date_trunc('month', current_date) - ((v_meses - 1) || ' months')::interval,
                date_trunc('month', current_date),
                interval '1 month'
            ) as m(mes)
            left join (
                select date_trunc('month', ov.created_at) as mes,
                       sum(ov.importe_total) as ventas
                from app_dat_operacion_venta ov
                where ov.id_tienda = p_id_tienda
                group by 1
            ) v on v.mes = m.mes
            left join (
                select date_trunc('month', g.fecha) as mes,
                       sum(g.monto) as gastos
                from app_cont_gastos g
                where g.id_tienda = p_id_tienda
                group by 1
            ) g on g.mes = m.mes
        ), '[]'::jsonb),
        'actual', v_actual,
        'anterior', v_previo,
        'delta_ingresos', (v_actual->>'ingresos')::numeric - (v_previo->>'ingresos')::numeric,
        'delta_gastos', (v_actual->>'gastos')::numeric - (v_previo->>'gastos')::numeric,
        'delta_utilidad', (v_actual->>'utilidad_neta')::numeric - (v_previo->>'utilidad_neta')::numeric
    );
end;
$function$;

-- ============================================================================
-- 6. Flujo de caja: disponible (hecho), compromisos (hecho), tendencia (estimado)
-- ============================================================================

create or replace function public.fn_fin_flujo_caja(
    p_id_tienda bigint,
    p_dias integer default 60,
    p_meses_atras integer default 3
)
returns jsonb
language plpgsql
security invoker
as $function$
declare
    v_dias integer := greatest(7, least(coalesce(p_dias, 60), 365));
    v_meses integer := greatest(2, least(coalesce(p_meses_atras, 3), 12));
    v_compromisos jsonb;
    v_serie jsonb;
begin
    perform fn_fin_guardia(p_id_tienda);

    -- Compromisos deterministas: facturas con estado pendiente y compras FDI
    -- con financiación no cubierta por sus pagos.
    with facturas as (
        select f.fecha_procesamiento as fecha,
               coalesce(p.denominacion, 'Proveedor') as acreedor,
               f.numero_factura as documento,
               f.valor as monto,
               coalesce(f.moneda, 'CUP') as moneda,
               'factura_proveedor'::text as origen
        from prv_dat_factura f
        left join app_dat_proveedor p on p.id = f.id_proveedor
        join prv_nom_estado_factura e on e.id = f.id_estado
        where f.idtienda = p_id_tienda
          and f.valor > 0
          and lower(e.denominacion) like '%pendiente%'
          and f.fecha_procesamiento <= current_date + v_dias
        union all
        select f.fecha_procesamiento,
               'Importadora',
               f.numero_factura,
               f.valor,
               coalesce(f.moneda, 'CUP'),
               'factura_importadora'
        from imp_dat_factura f
        join imp_nom_estado_factura e on e.id = f.id_estado
        where f.idtienda = p_id_tienda
          and f.valor > 0
          and lower(e.denominacion) like '%pendiente%'
          and f.fecha_procesamiento <= current_date + v_dias
        union all
        select c.fecha_factura,
               coalesce(p.denominacion, 'Proveedor'),
               c.numero_factura,
               c.total_financiado - coalesce((
                   select sum(pg.monto_eq_total) from fdi_dat_compra_pago pg
                   where pg.id_compra = c.id
               ), 0),
               c.moneda_total,
               'compra_fdi'
        from fdi_dat_compra c
        left join app_dat_proveedor p on p.id = c.id_proveedor
        where c.id_tienda = p_id_tienda
          and c.estado not ilike '%anul%'
          and c.estado not ilike '%cancel%'
          and c.total_financiado - coalesce((
              select sum(pg.monto_eq_total) from fdi_dat_compra_pago pg
              where pg.id_compra = c.id
          ), 0) > 0
    )
    select coalesce(jsonb_agg(jsonb_build_object(
        'fecha', fecha,
        'acreedor', acreedor,
        'documento', documento,
        'monto', monto,
        'moneda', moneda,
        'origen', origen,
        'es_estimacion', false
    ) order by fecha), '[]'::jsonb)
    into v_compromisos
    from facturas;

    -- Tendencia: rango de los últimos N meses (no un número único).
    select jsonb_build_object(
        'pesimista', coalesce(min(neto), 0),
        'base', coalesce(round(avg(neto), 2), 0),
        'optimista', coalesce(max(neto), 0)
    )
    into v_serie
    from (
        select (m.ventas - coalesce(g.gastos, 0)) as neto
        from (
            select date_trunc('month', ov.created_at)::date as mes,
                   sum(ov.importe_total) as ventas
            from app_dat_operacion_venta ov
            where ov.id_tienda = p_id_tienda
              and ov.created_at >= date_trunc('month', current_date) - ((v_meses - 1) || ' months')::interval
            group by 1
        ) m
        left join (
            select date_trunc('month', g.fecha)::date as mes, sum(g.monto) as gastos
            from app_cont_gastos g
            where g.id_tienda = p_id_tienda
            group by 1
        ) g on g.mes = m.mes
    ) s;

    return jsonb_build_object(
        'disponible', coalesce(fn_fdi_reporte_caja(p_id_tienda), '{}'::jsonb),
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

-- ============================================================================
-- 7. Presupuesto vs real
-- ============================================================================

create or replace function public.fn_fin_presupuesto_vs_real(
    p_id_tienda bigint,
    p_periodo date default null
)
returns jsonb
language plpgsql
security invoker
as $function$
declare
    v_periodo date := date_trunc('month', coalesce(p_periodo, current_date))::date;
begin
    perform fn_fin_guardia(p_id_tienda);

    return (
        with gastos as (
            select id_centro_costo, id_tipo_costo, sum(monto) as real
            from app_cont_gastos
            where id_tienda = p_id_tienda
              and fecha >= v_periodo
              and fecha < (v_periodo + interval '1 month')
            group by 1, 2
        ),
        filas as (
            select b.id,
                   b.id_centro_costo,
                   cc.denominacion as centro,
                   b.id_tipo_costo,
                   tc.denominacion as tipo,
                   b.moneda,
                   b.monto as presupuesto,
                   coalesce(g.real, 0) as real
            from app_cont_presupuesto b
            left join app_cont_centro_costo cc on cc.id = b.id_centro_costo
            left join app_cont_tipo_costo tc on tc.id = b.id_tipo_costo
            left join gastos g
                   on g.id_centro_costo is not distinct from b.id_centro_costo
                  and g.id_tipo_costo is not distinct from b.id_tipo_costo
            where b.id_tienda = p_id_tienda and b.periodo = v_periodo
        )
        select jsonb_build_object(
            'periodo', v_periodo,
            'filas', coalesce((select jsonb_agg(to_jsonb(f) order by f.centro) from filas f), '[]'::jsonb),
            'total_presupuesto', coalesce((select sum(presupuesto) from filas), 0),
            'total_real', coalesce((select sum(real) from filas), 0),
            'desviacion', coalesce((select sum(real) - sum(presupuesto) from filas), 0)
        )
    );
end;
$function$;

-- ============================================================================
-- 8. Reporte de rentabilidad (pestaña Rentabilidad)
-- ============================================================================

create or replace function public.fn_fin_reporte_rentabilidad(
    p_id_tienda bigint,
    p_desde date default null,
    p_hasta date default null
)
returns jsonb
language plpgsql
security invoker
as $function$
declare
    v_desde date := coalesce(p_desde, date_trunc('month', current_date)::date);
    v_hasta date := coalesce(p_hasta, current_date);
begin
    perform fn_fin_guardia(p_id_tienda);
    return jsonb_build_object(
        'resumen', fn_fin_resumen(p_id_tienda, v_desde, v_hasta),
        'productos', fn_fin_rentabilidad_productos(p_id_tienda, v_desde, v_hasta, 50)
    );
end;
$function$;

-- ============================================================================
-- 9. Aprobaciones de gasto
-- ============================================================================

create or replace function public.fn_fin_listar_aprobaciones(
    p_id_tienda bigint,
    p_estado smallint default null
)
returns jsonb
language plpgsql
security invoker
as $function$
begin
    perform fn_fin_guardia(p_id_tienda);
    return coalesce((
        select jsonb_agg(to_jsonb(a) order by a.created_at desc)
        from app_cont_aprobacion_gastos a
        where a.id_tienda = p_id_tienda
          and (p_estado is null or a.estado = p_estado)
    ), '[]'::jsonb);
end;
$function$;

create or replace function public.fn_fin_resolver_aprobacion(
    p_id_aprobacion bigint,
    p_estado smallint,
    p_motivo text default null
)
returns boolean
language plpgsql
security invoker
as $function$
declare
    v_tienda bigint;
begin
    if p_estado not in (2, 3) then
        raise exception 'Estado inválido: %', p_estado;
    end if;

    select id_tienda into v_tienda
    from app_cont_aprobacion_gastos
    where id = p_id_aprobacion;

    if v_tienda is null then
        raise exception 'Aprobación no encontrada: %', p_id_aprobacion;
    end if;

    perform fn_fin_guardia(v_tienda);

    update app_cont_aprobacion_gastos
    set estado = p_estado,
        motivo = p_motivo,
        resuelto_por = auth.uid(),
        resuelto_at = now()
    where id = p_id_aprobacion;

    return true;
end;
$function$;

-- ============================================================================
-- 10. Endurecimiento: estas analíticas estaban ejecutables por anon
-- ============================================================================

revoke execute on function public.get_inventario_analisis_tienda_json(bigint) from public, anon;
revoke execute on function public.fn_dashboard_analisis_tienda(bigint, text) from public, anon;
revoke execute on function public.fn_analisis_ventas_filtrado(bigint, bigint, bigint, date, date, bigint) from public, anon;
revoke execute on function public.fn_top_utilidad_productos(integer, bigint, bigint) from public, anon;
revoke execute on function public.fn_productos_utilidad_negativa(integer, bigint, bigint) from public, anon;
revoke execute on function public.fn_analisis_productos_venta3(bigint, timestamp without time zone, timestamp without time zone) from public, anon;
revoke execute on function public.fn_reporte_ventas_gananciasv5(integer, date, date) from public, anon;

grant execute on function public.get_inventario_analisis_tienda_json(bigint) to authenticated;
grant execute on function public.fn_dashboard_analisis_tienda(bigint, text) to authenticated;
grant execute on function public.fn_analisis_ventas_filtrado(bigint, bigint, bigint, date, date, bigint) to authenticated;
grant execute on function public.fn_top_utilidad_productos(integer, bigint, bigint) to authenticated;
grant execute on function public.fn_productos_utilidad_negativa(integer, bigint, bigint) to authenticated;
grant execute on function public.fn_analisis_productos_venta3(bigint, timestamp without time zone, timestamp without time zone) to authenticated;
grant execute on function public.fn_reporte_ventas_gananciasv5(integer, date, date) to authenticated;
