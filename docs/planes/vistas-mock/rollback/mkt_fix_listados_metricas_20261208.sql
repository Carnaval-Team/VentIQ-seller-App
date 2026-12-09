-- Rollback de sql_updates/mkt_fix_listados_metricas.sql (2026-12-08).
-- Restaura los cuerpos que estaban en produccion antes de la fase 2. Los tres
-- vuelven a fallar en tiempo de ejecucion: este archivo existe para poder
-- volver al estado anterior, no porque sea correcto.

-- 1. Campañas: cuerpo original
create or replace function public.fn_listar_campanas(
    p_id_tienda bigint,
    p_limite integer default 50,
    p_offset integer default 0
)
returns table(
    id bigint,
    nombre character varying,
    descripcion text,
    tipo_campana character varying,
    estado character varying,
    fecha_inicio date,
    fecha_fin date,
    presupuesto numeric,
    metricas jsonb,
    created_at timestamp without time zone
)
language plpgsql
as $function$
declare
    v_usuario_uuid uuid := auth.uid();
    v_limite_maximo integer;
begin
    if v_usuario_uuid is null then
        raise exception 'Usuario no autenticado';
    end if;
    perform fn_validar_parametros_entrada(p_id_tienda);
    if not fn_validar_acceso_tienda(p_id_tienda, v_usuario_uuid) then
        raise exception 'Acceso denegado a la tienda: %', p_id_tienda;
    end if;
    select max_registros_lista into v_limite_maximo from fn_obtener_limites_seguros();
    p_limite := least(coalesce(p_limite, 50), v_limite_maximo);
    p_offset := greatest(coalesce(p_offset, 0), 0);
    return query
    select c.id, c.nombre, c.descripcion,
           case when tc.denominacion is not null then tc.denominacion else 'General' end::varchar as tipo_campana,
           case when c.estado = 1 then 'activa' else 'inactiva' end::varchar as estado,
           c.fecha_inicio, c.fecha_fin, c.presupuesto, c.metricas, c.created_at
    from app_mkt_campanas c
    left join app_mkt_tipo_campana tc on c.id_tipo_campana = tc.id
    where c.id_tienda = p_id_tienda
    order by c.created_at desc
    limit p_limite offset p_offset;
exception
    when others then
        raise exception 'Error listando campañas';
end;
$function$;

create or replace function public.fn_listar_segmentos(p_id_tienda bigint)
returns table(
    id bigint,
    nombre character varying,
    descripcion text,
    criterios jsonb,
    total_clientes integer,
    created_at timestamp with time zone
)
language plpgsql
as $function$
begin
    return query
    select s.id, s.nombre, s.descripcion, s.criterios,
           (random() * 100 + 10)::integer as total_clientes,
           s.created_at
    from app_mkt_segmentos s
    where s.id_tienda = p_id_tienda
    order by s.created_at desc;
end;
$function$;

create or replace function public.fn_analisis_promociones(
    p_id_tienda bigint,
    p_fecha_desde date default null,
    p_fecha_hasta date default null
)
returns json
language plpgsql
as $function$
declare
    v_fecha_desde date := coalesce(p_fecha_desde, current_date - interval '30 days');
    v_fecha_hasta date := coalesce(p_fecha_hasta, current_date);
    v_result json;
begin
    select json_build_object(
        'promociones_mas_usadas', (
            select json_agg(json_build_object(
                'promocion', p.denominacion,
                'usos', count(cp.id),
                'descuento_total', sum(cp.descuento_aplicado)))
            from app_mkt_cliente_promociones cp
            join app_mkt_promociones p on cp.id_promocion = p.id
            where p.id_tienda = p_id_tienda
              and cp.fecha_uso::date between v_fecha_desde and v_fecha_hasta
            group by p.id, p.denominacion
            order by count(cp.id) desc
            limit 5
        ),
        'ventas_por_promocion', (
            select json_agg(json_build_object(
                'promocion', p.denominacion,
                'ventas_totales', count(ov.id_operacion),
                'importe_total', sum(ov.importe_total)))
            from app_dat_operacion_venta ov
            join app_dat_operaciones o on ov.id_operacion = o.id
            join app_mkt_promociones p on ov.id_promocion = p.id
            where o.id_tienda = p_id_tienda
              and o.created_at::date between v_fecha_desde and v_fecha_hasta
            group by p.id, p.denominacion
            order by sum(ov.importe_total) desc
        )
    ) into v_result;
    return v_result;
end;
$function$;
