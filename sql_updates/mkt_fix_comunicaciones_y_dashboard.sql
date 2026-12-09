-- Fase 2a (segunda pasada) — bugs de ejecución reportados desde la app.
--
--   1. fn_listar_comunicaciones: la CASE devolvía `text` y la firma declara
--      `character varying` (error 42804 en la columna estado_nombre).
--   2. fn_marketing_dashboard_resumen: la subconsulta de fidelización usaba
--      `fecha_evento`, columna inexistente en app_mkt_eventos_fidelizacion
--      (es `created_at`). El `EXCEPTION WHEN OTHERS` lo ocultaba tras
--      "Error obteniendo resumen de marketing".
--   3. fn_marketing_metricas_rendimiento: mismo `fecha_evento` inexistente.
--   4. fn_listar_eventos_fidelizacion: declaraba `tipo_evento varchar` sobre
--      una columna smallint y `puntos_otorgados integer` sobre `puntos numeric`.
--
-- Sin cambios de tabla ni DML. Los tres manejadores de error ahora propagan
-- SQLERRM para que el próximo fallo diga la causa y no una frase genérica.
-- No hay rollback: los cuerpos anteriores fallaban en ejecución.

create or replace function public.fn_listar_comunicaciones(p_id_tienda bigint)
returns table(
    id bigint,
    asunto character varying,
    contenido text,
    tipo_campana character varying,
    fecha_programada timestamp with time zone,
    fecha_envio timestamp with time zone,
    estado smallint,
    estado_nombre character varying,
    destinatarios_total integer,
    destinatarios_enviados integer,
    created_at timestamp with time zone
)
language plpgsql
as $function$
declare
    v_usuario_uuid uuid := auth.uid();
begin
    if v_usuario_uuid is null then
        raise exception 'Usuario no autenticado';
    end if;

    if not fn_validar_acceso_tienda(p_id_tienda, v_usuario_uuid) then
        raise exception 'Acceso denegado a la tienda: %', p_id_tienda;
    end if;

    return query
    select c.id,
           c.asunto,
           c.contenido,
           tc.denominacion as tipo_campana,
           c.fecha_programada,
           c.fecha_envio,
           c.estado,
           (case c.estado
                when 1 then 'Borrador'
                when 2 then 'Enviado'
                when 3 then 'Programado'
                when 4 then 'Cancelado'
                else 'Desconocido'
            end)::character varying as estado_nombre,
           coalesce((c.metricas->>'destinatarios_total')::integer, 0) as destinatarios_total,
           coalesce((c.metricas->>'destinatarios_enviados')::integer, 0) as destinatarios_enviados,
           c.created_at
    from app_mkt_comunicaciones c
    left join app_mkt_tipo_campana tc on c.id_tipo_campana = tc.id
    where c.id_tienda = p_id_tienda
    order by c.created_at desc;
exception
    when others then
        raise exception 'Error listando comunicaciones: %', sqlerrm;
end;
$function$;

create or replace function public.fn_marketing_dashboard_resumen(p_id_tienda bigint)
returns json
language plpgsql
as $function$
declare
    v_result json;
    v_usuario_uuid uuid := auth.uid();
begin
    if v_usuario_uuid is null then
        raise exception 'Usuario no autenticado';
    end if;

    perform fn_validar_parametros_entrada(p_id_tienda);

    if not fn_validar_acceso_tienda(p_id_tienda, v_usuario_uuid) then
        raise exception 'Acceso denegado a la tienda: %', p_id_tienda;
    end if;

    select json_build_object(
        'total_promociones', (
            select count(*) from app_mkt_promociones
            where id_tienda = p_id_tienda and estado = true
        ),
        'promociones_activas', (
            select count(*) from app_mkt_promociones
            where id_tienda = p_id_tienda
              and estado = true
              and fecha_inicio <= current_timestamp
              and (fecha_fin is null or fecha_fin >= current_timestamp)
        ),
        'total_campanas', (
            select count(*) from app_mkt_campanas
            where id_tienda = p_id_tienda
        ),
        'campanas_activas', (
            select count(*) from app_mkt_campanas
            where id_tienda = p_id_tienda
              and estado = 1
              and fecha_inicio <= current_date
              and (fecha_fin is null or fecha_fin >= current_date)
        ),
        'total_segmentos', (
            select count(*) from app_mkt_segmentos
            where id_tienda = p_id_tienda
        ),
        'comunicaciones_enviadas', (
            select count(*) from app_mkt_comunicaciones
            where id_tienda = p_id_tienda and estado = 1
        ),
        'eventos_fidelizacion', (
            select count(*) from app_mkt_eventos_fidelizacion
            where id_tienda = p_id_tienda
              and created_at >= current_date - interval '30 days'
        )
    ) into v_result;

    return v_result;
exception
    when others then
        raise exception 'Error obteniendo resumen de marketing: %', sqlerrm;
end;
$function$;

create or replace function public.fn_marketing_metricas_rendimiento(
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
    v_usuario_uuid uuid := auth.uid();
begin
    if v_usuario_uuid is null then
        raise exception 'Usuario no autenticado';
    end if;

    perform fn_validar_parametros_entrada(p_id_tienda);

    if not fn_validar_acceso_tienda(p_id_tienda, v_usuario_uuid) then
        raise exception 'Acceso denegado a la tienda: %', p_id_tienda;
    end if;

    if v_fecha_hasta < v_fecha_desde then
        raise exception 'Fecha hasta debe ser posterior a fecha desde';
    end if;

    if v_fecha_hasta - v_fecha_desde > interval '1 year' then
        raise exception 'Rango de fechas no puede exceder 1 año';
    end if;

    select json_build_object(
        'periodo', json_build_object('desde', v_fecha_desde, 'hasta', v_fecha_hasta),
        'promociones_creadas', (
            select count(*) from app_mkt_promociones
            where id_tienda = p_id_tienda
              and created_at::date between v_fecha_desde and v_fecha_hasta
        ),
        'campanas_ejecutadas', (
            select count(*) from app_mkt_campanas
            where id_tienda = p_id_tienda
              and fecha_inicio between v_fecha_desde and v_fecha_hasta
        ),
        'comunicaciones_enviadas', (
            select count(*) from app_mkt_comunicaciones
            where id_tienda = p_id_tienda
              and fecha_envio between v_fecha_desde and v_fecha_hasta
        ),
        'eventos_fidelizacion', (
            select count(*) from app_mkt_eventos_fidelizacion
            where id_tienda = p_id_tienda
              and created_at between v_fecha_desde and v_fecha_hasta
        )
    ) into v_result;

    return v_result;
exception
    when others then
        raise exception 'Error obteniendo métricas de rendimiento: %', sqlerrm;
end;
$function$;

create or replace function public.fn_listar_eventos_fidelizacion(
    p_id_tienda bigint,
    p_limite integer default 50
)
returns table(
    id bigint,
    cliente_nombre character varying,
    tipo_evento character varying,
    puntos_otorgados integer,
    descripcion text,
    fecha_evento timestamp with time zone
)
language plpgsql
as $function$
begin
    return query
    select ef.id,
           c.nombre_completo as cliente_nombre,
           ef.tipo_evento::character varying as tipo_evento,
           round(ef.puntos)::integer as puntos_otorgados,
           ef.descripcion,
           ef.created_at as fecha_evento
    from app_mkt_eventos_fidelizacion ef
    join app_dat_clientes c on ef.id_cliente = c.id
    where ef.id_tienda = p_id_tienda
    order by ef.created_at desc
    limit p_limite;
end;
$function$;
