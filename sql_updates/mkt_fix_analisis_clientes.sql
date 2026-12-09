-- Fase 2a (quinta pasada) — `fn_analisis_clientes` no se podía ejecutar.
--
-- Error 42803: `json_agg(json_build_object(..., COUNT(*)))` anida agregados.
-- Además contaba clientes de TODAS las tiendas: no filtraba por p_id_tienda.
--
-- Se reescribe con subconsultas agrupadas, filtro por tienda, validación de
-- acceso y SQLERRM en el manejador. Se añaden `total_clientes` y
-- `clientes_activos` (agregados inequívocos) para que la vista de análisis
-- tenga cifras reales; no se inventan ticket ni frecuencia.

create or replace function public.fn_analisis_clientes(p_id_tienda bigint)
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

    if not fn_validar_acceso_tienda(p_id_tienda, v_usuario_uuid) then
        raise exception 'Acceso denegado a la tienda: %', p_id_tienda;
    end if;

    select json_build_object(
        'total_clientes', (
            select count(*) from app_dat_clientes
            where id_tienda = p_id_tienda and activo = true
        ),
        'clientes_activos', (
            select count(*) from app_dat_clientes
            where id_tienda = p_id_tienda
              and activo = true
              and (ultima_compra is null or ultima_compra >= current_date - interval '90 days')
        ),
        'distribucion_por_nivel', (
            select json_agg(json_build_object('nivel', nivel, 'cantidad', cantidad) order by nivel_orden)
            from (
                select case nivel_fidelidad
                           when 1 then 'Bronce'
                           when 2 then 'Plata'
                           when 3 then 'Oro'
                           else 'Sin nivel'
                       end as nivel,
                       nivel_fidelidad as nivel_orden,
                       count(*) as cantidad
                from app_dat_clientes
                where id_tienda = p_id_tienda and activo = true
                group by nivel_fidelidad
            ) s
        ),
        'clientes_top_compras', (
            select json_agg(t)
            from (
                select nombre_completo as nombre,
                       total_compras,
                       puntos_acumulados as puntos
                from app_dat_clientes
                where id_tienda = p_id_tienda and activo = true
                order by total_compras desc
                limit 10
            ) t
        ),
        'nuevos_clientes_mes', (
            select count(*)
            from app_dat_clientes
            where id_tienda = p_id_tienda
              and extract(month from fecha_registro) = extract(month from current_date)
              and extract(year from fecha_registro) = extract(year from current_date)
        )
    ) into v_result;

    return v_result;
exception
    when others then
        raise exception 'Error obteniendo análisis de clientes: %', sqlerrm;
end;
$function$;
