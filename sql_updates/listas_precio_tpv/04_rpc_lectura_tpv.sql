-- =============================================================================
-- Listas de precios por TPV — F1.4 RPC de lectura (TPV, sync y resolvedor)
-- Plan: tasks/plan_listas_precios_tpv.md §2, §3.2 · Contrato: 00_contrato.md §4
-- Requiere: 01, 02 y 03.
-- Entorno: newa (mcp__supabase-debug__*) y entrega para main. Idempotente.
-- =============================================================================
begin;

-- -----------------------------------------------------------------------------
-- 1. Carga completa para el TPV y el sync (D21)
--    Incluye el CUP YA calculado y redondeado por el servidor y la `version`.
--    Si la lista está inactiva (D19) se devuelve la cabecera con items vacíos:
--    el TPV no bloquea y usa el precio general.
-- -----------------------------------------------------------------------------
create or replace function public.fn_lista_precio_tpv(p_id_tpv bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'pg_catalog'
as $fn$
declare
    v_tienda  bigint;
    v_lista   bigint;
    v_tasa    numeric;
    v_metodo  text;
    v_nombre  text;
    v_activa  boolean;
    v_version text;
    v_items   jsonb := '[]'::jsonb;
begin
    v_tienda := public.fn_lista_precio_tpv_tienda(p_id_tpv);
    if v_tienda is null then
        raise exception 'TPV inexistente' using errcode = '22023';
    end if;
    perform public.fn_lista_precio_exigir_lectura(v_tienda);

    v_tasa   := public.fn_lista_precio_tasa(v_tienda);
    v_metodo := public.fn_lista_precio_metodo(v_tienda);
    v_lista  := public.fn_lista_precio_asignada_de_tpv(p_id_tpv);

    if v_lista is null then
        return jsonb_build_object(
            'success', true, 'version', null,
            'id_tpv', p_id_tpv, 'id_tienda', v_tienda,
            'id_lista', null, 'nombre', null, 'es_activa', false,
            'tasa', v_tasa, 'metodo_redondeo', v_metodo, 'items', '[]'::jsonb);
    end if;

    select lp.nombre, lp.es_activa
      into v_nombre, v_activa
      from public.app_dat_lista_precio lp
     where lp.id = v_lista;

    v_version := public.fn_lista_precio_version(p_id_tpv);

    if coalesce(v_activa, false) then
        select coalesce(jsonb_agg(
                   jsonb_build_object(
                       'id_producto', p.id_producto,
                       'usd', p.precio_venta_usd,
                       'cup', case when v_tasa is null then null
                                   else public.fn_lista_precio_redondear(
                                            p.precio_venta_usd * v_tasa, v_metodo) end)
                   order by p.id_producto), '[]'::jsonb)
          into v_items
          from public.app_dat_lista_precio_producto p
         where p.id_lista = v_lista;
    end if;

    return jsonb_build_object(
        'success', true, 'version', v_version,
        'id_tpv', p_id_tpv, 'id_tienda', v_tienda,
        'id_lista', v_lista, 'nombre', v_nombre,
        'es_activa', coalesce(v_activa, false),
        'tasa', v_tasa, 'metodo_redondeo', v_metodo,
        'items', v_items);
end
$fn$;

comment on function public.fn_lista_precio_tpv(bigint) is
    'D21: carga de la lista del TPV con el CUP del servidor y la version para el sync.';

-- -----------------------------------------------------------------------------
-- 2. Resolvedor en lote (§2): precio de cada producto y variante en un TPV.
--    - variante con precio propio vigente  -> general (D3b)
--    - variante sin precio propio          -> no se emite (hereda la base)
--    - producto en lista activa            -> precio de lista
--    - sin lista / lista inactiva          -> general (D19)
--    - sin tasa USD->CUP                   -> cup null (D15)
-- -----------------------------------------------------------------------------
create or replace function public.fn_resolver_precio_tpv(
    p_id_tpv       bigint,
    p_ids_producto bigint[] default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'pg_catalog'
as $fn$
declare
    v_tienda bigint;
    v_lista  bigint;
    v_tasa   numeric;
    v_metodo text;
    v_items  jsonb;
begin
    v_tienda := public.fn_lista_precio_tpv_tienda(p_id_tpv);
    if v_tienda is null then
        raise exception 'TPV inexistente' using errcode = '22023';
    end if;
    perform public.fn_lista_precio_exigir_lectura(v_tienda);

    v_lista  := public.fn_lista_precio_activa_de_tpv(p_id_tpv);
    v_tasa   := public.fn_lista_precio_tasa(v_tienda);
    v_metodo := public.fn_lista_precio_metodo(v_tienda);

    with prods as (
        select pr.id
          from public.app_dat_producto pr
         where pr.id_tienda = v_tienda
           and pr.deleted_at is null
           and (p_ids_producto is null or pr.id = any(p_ids_producto))
    ),
    base as (
        select pb.id_producto, pb.precio_venta_usd as usd_gen, pb.precio_venta_cup as cup_gen
          from public.app_v_precio_venta_base_vigente pb
          join prods on prods.id = pb.id_producto
    ),
    variantes as (
        select pv.id_producto, pv.id_variante,
               pv.precio_venta_usd as usd_gen, pv.precio_venta_cup as cup_gen
          from public.app_v_precio_venta_vigente pv
          join prods on prods.id = pv.id_producto
         where coalesce(pv.id_variante, 0) <> 0
    ),
    en_lista as (
        select lp.id_producto, lp.precio_venta_usd
          from public.app_dat_lista_precio_producto lp
         where v_lista is not null
           and lp.id_lista = v_lista
    ),
    -- Productos que están en la lista pero NO tienen precio general vigente.
    -- fn_lista_precio_items_guardar los admite (la lista vale por sí sola), así
    -- que el resolvedor no puede perderlos: sin esta rama el precio de lista no
    -- se aplicaría y el producto caería a «sin precio».
    solo_lista as (
        select el.id_producto, el.precio_venta_usd
          from en_lista el
         where not exists (select 1 from base b where b.id_producto = el.id_producto)
           and exists (select 1 from public.app_dat_producto pr
                        where pr.id = el.id_producto
                          and pr.deleted_at is null)
           and (p_ids_producto is null or el.id_producto = any(p_ids_producto))
    ),
    filas as (
        select 0 as ord, b.id_producto, null::bigint as id_variante,
               coalesce(el.precio_venta_usd, b.usd_gen) as usd,
               b.usd_gen, b.cup_gen,
               case when el.id_producto is not null then 'lista' else 'general' end as origen,
               case when el.id_producto is not null then v_lista else null end as id_lista
          from base b
          left join en_lista el on el.id_producto = b.id_producto
        union all
        select 1, vv.id_producto, vv.id_variante,
               vv.usd_gen, vv.usd_gen, vv.cup_gen,
               'general', null
          from variantes vv
        union all
        select 2, sl.id_producto, null::bigint,
               sl.precio_venta_usd, null::numeric, null::numeric,
               'lista', v_lista
          from solo_lista sl
    )
    select coalesce(jsonb_agg(
               jsonb_build_object(
                   'id_producto', f.id_producto,
                   'id_variante', f.id_variante,
                   'usd', f.usd,
                   'cup', case when f.usd is null or v_tasa is null then null
                               else public.fn_lista_precio_redondear(f.usd * v_tasa, v_metodo) end,
                   'usd_general', f.usd_gen,
                   'cup_general', f.cup_gen,
                   'origen', f.origen,
                   'id_lista', f.id_lista)
               order by f.id_producto, f.ord, f.id_variante), '[]'::jsonb)
      into v_items
      from filas f;

    return jsonb_build_object(
        'success', true, 'id_tpv', p_id_tpv, 'id_tienda', v_tienda,
        'id_lista', v_lista, 'tasa', v_tasa, 'metodo_redondeo', v_metodo,
        'items', v_items);
end
$fn$;

comment on function public.fn_resolver_precio_tpv(bigint, bigint[]) is
    'Contrato unico de resolucion del precio por TPV (§2 del plan). Resuelve en lote.';

-- -----------------------------------------------------------------------------
-- 3. Privilegios
-- -----------------------------------------------------------------------------
revoke all on function public.fn_lista_precio_tpv(bigint) from public, anon;
revoke all on function public.fn_resolver_precio_tpv(bigint, bigint[]) from public, anon;

grant execute on function public.fn_lista_precio_tpv(bigint) to authenticated;
grant execute on function public.fn_resolver_precio_tpv(bigint, bigint[]) to authenticated;

commit;
