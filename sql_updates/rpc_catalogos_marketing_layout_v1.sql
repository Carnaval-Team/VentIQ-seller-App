-- Fase 8 — versionado de RPC de catálogo que el admin ya consume y que solo
-- existían en la base de datos.
--
-- Estos cuerpos son copia literal de `pg_get_functiondef` en main el
-- 2026-12-10. Son `create or replace` idempotentes y no cambian firmas ni
-- comportamiento.
--
-- Alcance deliberado: solo las funciones pequeñas de nomenclador que usan
-- pantallas vivas. Las dos grandes (`reporte_ordenes_json_v2`,
-- `get_bcg_productos_sin_log`, ~32 KB entre ambas) y el grupo de atributos
-- siguen como deuda declarada en docs/planes/vistas-mock/INVENTARIO.md §6.2,
-- con la consulta exacta para volcarlas.

create or replace function public.fn_listar_tipos_campana()
returns table(id smallint, denominacion character varying, descripcion text)
language plpgsql
as $function$
begin
    return query
    select tc.id, tc.denominacion, tc.descripcion
    from app_mkt_tipo_campana tc
    order by tc.denominacion;
end;
$function$;

create or replace function public.fn_listar_criterios_segmentacion()
returns table(
    id smallint,
    denominacion character varying,
    campo_db character varying,
    tipo_dato character varying,
    descripcion text
)
language plpgsql
as $function$
begin
    return query
    select cs.id, cs.denominacion, cs.campo_db, cs.tipo_dato, cs.descripcion
    from app_mkt_criterios_segmentacion cs
    order by cs.denominacion;
end;
$function$;

create or replace function public.fn_listar_tipos_layout_almacen()
returns table(
    id bigint,
    denominacion character varying,
    sku_codigo character varying,
    created_at timestamp with time zone
)
language plpgsql
as $function$
begin
  return query
  select t.id, t.denominacion, t.sku_codigo, t.created_at
  from public.app_nom_tipo_layout_almacen t
  order by t.denominacion;
end;
$function$;

create or replace function public.fn_listar_todos_tipos_condiciones()
returns table(
    id bigint,
    denominacion character varying,
    descripcion character varying,
    es_refrigerado boolean,
    es_fragil boolean,
    es_peligroso boolean,
    created_at timestamp with time zone
)
language plpgsql
as $function$
begin
    return query
    select tc.id, tc.denominacion, tc.descripcion,
           tc.es_refrigerado, tc.es_fragil, tc.es_peligroso, tc.created_at
    from public.app_nom_tipo_condicion tc
    order by tc.denominacion;
end;
$function$;

-- SECURITY DEFINER + validación de sesión: se conserva tal cual estaba.
create or replace function public.fn_listar_tipos_promocion()
returns table(
    id smallint,
    denominacion character varying,
    descripcion text,
    created_at timestamp with time zone
)
language plpgsql
security definer
as $function$
begin
    -- Establecer contexto seguro
    set search_path = public;

    -- Validar que el usuario esté autenticado
    if auth.uid() is null then
        raise exception 'Usuario no autenticado';
    end if;

    return query
    select tp.id,
           tp.denominacion::varchar,
           tp.descripcion,
           tp.created_at
    from public.app_mkt_tipo_promocion tp
    order by tp.denominacion;
end;
$function$;