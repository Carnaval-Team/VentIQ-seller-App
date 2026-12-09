-- Fase 2 del plan docs/planes/vistas-mock/PLAN.md.
--
-- Arregla tres RPC que el módulo Marketing ya invoca y que fallaban en tiempo de
-- ejecución. Sin cambios de tabla y sin DML: tres `create or replace function`.
--
--   1. fn_listar_campanas(bigint,int,int): `app_mkt_campanas.metricas` es
--      `numeric` y la firma la declara `jsonb`; Postgres no castea implicitamente.
--      Se usa `to_jsonb()` y se deja de tragar el error real con SQLERRM.
--   2. fn_listar_segmentos(bigint): devolvia `(RANDOM()*100+10)` como
--      `total_clientes`. Ahora devuelve NULL = "sin evaluar", porque el
--      evaluador de criterios JSONB no existe (fn_clientes_por_segmento ignora
--      los criterios). Es preferible "—" en la UI a un numero inventado.
--   3. fn_analisis_promociones(...): usaba `p.denominacion`; la columna es
--      `p.nombre`. Ademas el bloque de ventas se simplifica usando
--      `app_dat_operacion_venta.id_tienda` en vez de un join extra.
--
-- Rollback: docs/planes/vistas-mock/rollback/mkt_fix_listados_metricas_20261208.sql
-- Preflight: docs/planes/vistas-mock/PREFLIGHT_BD.md (el MCP supabase-debug = main).
-- Verificacion: ventiq_admin_app/lib/sql/verificar_rpc_finanzas.sql

-- 1. Campañas ---------------------------------------------------------------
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
    select c.id,
           c.nombre,
           c.descripcion,
           coalesce(tc.denominacion, 'General')::varchar as tipo_campana,
           (case when c.estado = 1 then 'activa' else 'inactiva' end)::varchar as estado,
           c.fecha_inicio::date,
           c.fecha_fin::date,
           c.presupuesto,
           to_jsonb(c.metricas) as metricas,
           c.created_at::timestamp without time zone
    from app_mkt_campanas c
    left join app_mkt_tipo_campana tc on c.id_tipo_campana = tc.id
    where c.id_tienda = p_id_tienda
    order by c.created_at desc
    limit p_limite offset p_offset;
exception
    when others then
        -- No ocultar la causa: el cliente necesita distinguir un error real de
        -- "sin datos" (ver docs/planes/vistas-mock/INVENTARIO.md §1).
        raise exception 'Error listando campañas: %', sqlerrm;
end;
$function$;

-- 2. Segmentos --------------------------------------------------------------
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
    select s.id,
           s.nombre,
           s.descripcion,
           s.criterios,
           -- NULL = "no evaluado". El conteo real exige evaluar los criterios
           -- JSONB; hasta entonces no se inventa una cifra (antes era RANDOM()).
           null::integer as total_clientes,
           s.created_at
    from app_mkt_segmentos s
    where s.id_tienda = p_id_tienda
    order by s.created_at desc;
end;
$function$;

-- 3. Análisis de promociones ------------------------------------------------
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
    v_usuario_uuid uuid := auth.uid();
    v_result json;
begin
    if v_usuario_uuid is null then
        raise exception 'Usuario no autenticado';
    end if;

    if not fn_validar_acceso_tienda(p_id_tienda, v_usuario_uuid) then
        raise exception 'Acceso denegado a la tienda: %', p_id_tienda;
    end if;

    select json_build_object(
        'promociones_mas_usadas', (
            select json_agg(t)
            from (
                select p.nombre as promocion,
                       count(cp.id) as usos,
                       coalesce(sum(cp.descuento_aplicado), 0) as descuento_total
                from app_mkt_cliente_promociones cp
                join app_mkt_promociones p on cp.id_promocion = p.id
                where p.id_tienda = p_id_tienda
                  and cp.fecha_uso::date between v_fecha_desde and v_fecha_hasta
                group by p.id, p.nombre
                order by count(cp.id) desc
                limit 5
            ) t
        ),
        'ventas_por_promocion', (
            select json_agg(t)
            from (
                select p.nombre as promocion,
                       count(ov.id_operacion) as ventas_totales,
                       coalesce(sum(ov.importe_total), 0) as importe_total
                from app_dat_operacion_venta ov
                join app_mkt_promociones p on ov.id_promocion = p.id
                where ov.id_tienda = p_id_tienda
                  and ov.created_at::date between v_fecha_desde and v_fecha_hasta
                group by p.id, p.nombre
                order by coalesce(sum(ov.importe_total), 0) desc
            ) t
        )
    ) into v_result;

    return v_result;
end;
$function$;
