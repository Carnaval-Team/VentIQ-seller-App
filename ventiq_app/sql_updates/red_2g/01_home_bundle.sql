-- ============================================================================
-- Red 2G · Fase 2b — bundle del Home en UNA sola llamada, paginado y ligero
--
-- Problema medido (linea-base.md):
--   * Abrir el Home hace 1 RPC de categorías + 1 de subcategorías + 1 por cada
--     categoría del grupo (hasta 8) = hasta 10 viajes.
--   * La RPC del catálogo NO tiene LIMIT: en producción, la categoría mayor de
--     la tienda 196 (825 productos vendibles) devuelve ~236 KB de JSON de una
--     vez. A 5 KB/s eso no termina.
--   * Cada fila trae `descripcion` y un `metadata` jsonb que la tarjeta no usa.
--
-- Esta migración es ADITIVA: no toca ni reemplaza las funciones existentes.
-- El cliente llama primero a `get_home_bundle_tpv_v1` y, si no existe
-- (`esRpcNoDisponible`), sigue usando las RPC actuales.
--
-- Rollback: 01_home_bundle_rollback.sql
-- ============================================================================

-- Cambiar la firma exige drop previo (create or replace no añade parámetros).
drop function if exists public.get_home_bundle_tpv_v1(
    bigint, bigint, bigint, text, boolean, integer, bigint
);

create or replace function public.get_home_bundle_tpv_v1(
    p_tienda_id bigint,
    p_tpv_id bigint,
    p_id_categoria bigint default null,
    p_ids_categorias bigint[] default null,
    p_text_search text default null,
    p_solo_disponibles boolean default false,
    p_limit integer default 50,
    p_after_id bigint default null
)
returns jsonb
language plpgsql
stable
security invoker
as $$
declare
    v_limite        integer := greatest(1, least(coalesce(p_limit, 50), 200));
    v_categorias    jsonb;
    v_ids           bigint[];
    v_subcategorias jsonb;
    v_productos     jsonb;
    v_hay_mas       boolean := false;
    v_siguiente     bigint;
begin
    -- 1) Categorías del Home (una consulta, igual que hoy).
    select coalesce(jsonb_agg(to_jsonb(c)), '[]'::jsonb),
           coalesce(array_agg(c.id), '{}'::bigint[])
      into v_categorias, v_ids
      from public.get_home_catalogo_tpv(p_tienda_id, p_tpv_id) c;

    -- 2) Subcategorías de todas esas categorías, en la misma llamada.
    select coalesce(jsonb_agg(to_jsonb(s)), '[]'::jsonb)
      into v_subcategorias
      from public.get_subcategorias_by_categoria_tpv(v_ids, p_tienda_id, p_tpv_id) s;

    -- 3) Productos: paginación keyset por id (nunca OFFSET) y proyección
    --    mínima para la tarjeta. Se pide uno de más para saber si hay más.
    with crudos as (
        select *
          from public.get_productos_by_categoria_tpv_search_meta_v4(
                   p_id_categoria,
                   p_tienda_id,
                   p_tpv_id,
                   p_text_search,
                   p_solo_disponibles)
    ),
    filtrados as (
        -- El grupo colapsado del Home puede tener varias categorías reales:
        -- se filtran aquí para no disparar una RPC por cada una.
        select *
          from crudos
         where p_ids_categorias is null
            or id_categoria = any(p_ids_categorias)
    ),
    pagina as (
        select *
          from filtrados
          where p_after_id is null
            or id_producto > p_after_id
         order by id_producto
         limit v_limite + 1
    ),
    numerada as (
        select p.*, row_number() over (order by p.id_producto) as rn
          from pagina p
    )
    select coalesce(
               jsonb_agg(
                   jsonb_build_object(
                       'id_producto',       id_producto,
                       'sku',               sku,
                       'denominacion',      denominacion,
                       'um',                um,
                       'id_categoria',      id_categoria,
                       'categoria_nombre',  categoria_nombre,
                       'id_subcategoria',   id_subcategoria,
                       'subcategoria_nombre', subcategoria_nombre,
                       'precio_venta',      precio_venta,
                       'precio_lista_cup',  precio_lista_cup,
                       'precio_usd',        precio_lista_usd,
                       'origen_precio',     origen_precio,
                       'id_lista',          id_lista,
                       'stock_disponible',  stock_disponible,
                       'tiene_stock',       tiene_stock,
                       'imagen',            imagen,
                       'codigo_barras',     codigo_barras,
                       'es_vendible',       es_vendible,
                       'es_refrigerado',    es_refrigerado,
                       'es_fragil',         es_fragil,
                       -- Las tres únicas claves del metadata que usa la
                       -- tarjeta; el jsonb original pesa y trae más cosas.
                       'metadata',          jsonb_build_object(
                                                'es_elaborado', coalesce((metadata ->> 'es_elaborado')::boolean, false),
                                                'es_servicio',  coalesce((metadata ->> 'es_servicio')::boolean, false),
                                                'es_paquete',   coalesce((metadata ->> 'es_paquete')::boolean, false)
                                            )
                   )
                   order by id_producto
                ) filter (where rn <= v_limite),
                '[]'::jsonb
           ),
           coalesce(bool_or(rn > v_limite), false),
           max(id_producto) filter (where rn <= v_limite)
      into v_productos, v_hay_mas, v_siguiente
      from numerada;

    -- Si no vino nada, no hay "siguiente".
    if v_productos = '[]'::jsonb then
        v_siguiente := null;
        v_hay_mas := false;
    end if;

    return jsonb_build_object(
        'generado_en',   now(),
        'categorias',    v_categorias,
        'subcategorias', v_subcategorias,
        'productos',     v_productos,
        'hay_mas',       v_hay_mas,
        'siguiente_id',  v_siguiente,
        'limite',        v_limite
    );
end;
$$;

comment on function public.get_home_bundle_tpv_v1(
    bigint, bigint, bigint, bigint[], text, boolean, integer, bigint
) is
'Home del TPV en una sola llamada: categorias + subcategorias + pagina de '
'productos (keyset por id, proyeccion minima). Aditiva: el cliente cae a las '
'RPC get_home_catalogo_tpv / get_subcategorias_by_categoria_tpv / '
'get_productos_by_categoria_tpv_search_meta_v4 si esta no existe.';
