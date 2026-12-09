-- Fase 2a (cuarta pasada) — rango de fechas en métricas de marketing.
--
-- `fn_marketing_metricas_rendimiento` comparaba `date - date` (integer de días)
-- con un `interval`: "operator does not exist: integer > interval". Se corrige
-- a 365 días. El resto del cuerpo queda igual que en
-- `mkt_fix_comunicaciones_y_dashboard.sql`.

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

    if v_fecha_hasta - v_fecha_desde > 365 then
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
