-- ════════════════════════════════════════════════════════════════════════════
-- PUNTOS GLOBALES — 10 CATÁLOGO DE CANJES
-- ════════════════════════════════════════════════════════════════════════════
--
-- QUÉ HACE
--   Lista los productos canjeables (`pts.pts_precio` activos) con su nombre,
--   SKU, tienda y precio en puntos, para que el cliente elija qué pagar.
--
-- POR QUÉ NO REUTILIZA `fn_precios_tienda`
--   Esa exige saber la tienda, y el cliente no la conoce: ve el catálogo global.
--   `p_id_tienda` es opcional para cuando la app sí la sepa (por ejemplo, el
--   mapa de Flow en una tienda concreta).
--
-- NOTA DE PRODUCTO
--   Hoy se listan TODOS los precios activos. Si el catálogo crece, conviene
--   filtrar por cercanía o por las tiendas que el cliente frecuenta. Es una
--   decisión de producto, no un límite técnico.
--
-- REVERSIBILIDAD
--   drop function if exists public.fn_pts_catalogo_canje(bigint);
--   drop function if exists pts.fn_catalogo_canje(bigint);
-- ════════════════════════════════════════════════════════════════════════════

create or replace function pts.fn_catalogo_canje(p_id_tienda bigint default null)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'pts','public'
as $function$
begin
  if not coalesce((select activo from pts.pts_config where id = 1), false) then
    return '[]'::jsonb;
  end if;

  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id_precio', pr.id,
             'id_tienda', pr.id_tienda,
             'id_producto', pr.id_producto,
             'id_presentacion', pr.id_presentacion,
             'puntos_requeridos', pr.puntos_requeridos,
             'max_por_cliente_dia', pr.max_por_cliente_dia,
             'producto', p.denominacion,
             'sku', p.sku,
             'tienda', t.denominacion
           ) order by p.denominacion)
    from pts.pts_precio pr
    join public.app_dat_producto p on p.id = pr.id_producto and p.deleted_at is null
    join public.app_dat_tienda t on t.id = pr.id_tienda
    where pr.activo
      and (p_id_tienda is null or pr.id_tienda = p_id_tienda)
      and (pr.desde is null or pr.desde <= current_timestamp)
      and (pr.hasta is null or current_timestamp < pr.hasta)
  ), '[]'::jsonb);
end;
$function$;

revoke all on function pts.fn_catalogo_canje(bigint) from public, anon;
grant execute on function pts.fn_catalogo_canje(bigint) to authenticated, service_role;

create or replace function public.fn_pts_catalogo_canje(p_id_tienda bigint default null)
returns jsonb
language sql
stable
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_catalogo_canje(p_id_tienda);
$function$;

revoke all on function public.fn_pts_catalogo_canje(bigint) from public, anon;
grant execute on function public.fn_pts_catalogo_canje(bigint) to authenticated, service_role;

notify pgrst, 'reload schema';
