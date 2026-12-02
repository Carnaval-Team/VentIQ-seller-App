-- ════════════════════════════════════════════════════════════════════════════
-- PUNTOS GLOBALES — 09 LECTURA PARA EL TPV
-- ════════════════════════════════════════════════════════════════════════════
--
-- QUÉ HACE
--   Da al TPV lo que necesita para calcular y mostrar los puntos de una venta
--   sin red: las reglas de otorgamiento y los precios de canje de su tienda,
--   más la configuración global.
--
-- POR QUÉ NO REUTILIZA `fn_admin_listar_reglas`
--   Esa exige dueño/gerente (`_puede_administrar_tienda`). El vendedor del TPV
--   no lo es: solo tiene acceso a la tienda. Con la RPC de admin, el TPV de
--   cualquier vendedor recibiría `sin_permiso` y ninguna venta daría puntos.
--
-- QUIÉN PUEDE LLAMARLAS
--   Cualquiera con acceso a la tienda (`check_user_has_access_to_tienda`:
--   vendedor, almacenero, supervisor, auditor, gerente, dueño) y el superadmin.
--   Es información del programa, no datos personales: no hay nada que ocultar.
--
-- REVERSIBILIDAD
--   drop function if exists public.fn_pts_reglas_tienda(bigint);
--   drop function if exists public.fn_pts_precios_tienda(bigint);
--   drop function if exists pts.fn_reglas_tienda(bigint);
--   drop function if exists pts.fn_precios_tienda(bigint);
-- ════════════════════════════════════════════════════════════════════════════

-- ══ 1. REGLAS DE LA TIENDA ═══════════════════════════════════════════════════

create or replace function pts.fn_reglas_tienda(p_id_tienda bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'pts','public'
as $function$
begin
  if p_id_tienda is null then
    return '[]'::jsonb;
  end if;

  if not public.fn_is_superadmin_full_access() then
    perform public.check_user_has_access_to_tienda(p_id_tienda);
  end if;

  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', r.id,
             'id_producto', r.id_producto,
             'id_presentacion', r.id_presentacion,
             'puntos_por_unidad', r.puntos_por_unidad,
             'puntos_fijos', r.puntos_fijos,
             'minimo_unidades', r.minimo_unidades
           ) order by r.id desc)
    from pts.pts_regla r
    where r.id_tienda = p_id_tienda
      and r.activo
      and (r.desde is null or r.desde <= current_timestamp)
      and (r.hasta is null or current_timestamp < r.hasta)
  ), '[]'::jsonb);
end;
$function$;

revoke all on function pts.fn_reglas_tienda(bigint) from public, anon;
grant execute on function pts.fn_reglas_tienda(bigint) to authenticated, service_role;

-- ══ 2. PRECIOS DE CANJE DE LA TIENDA ═════════════════════════════════════════

create or replace function pts.fn_precios_tienda(p_id_tienda bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'pts','public'
as $function$
begin
  if p_id_tienda is null then
    return '[]'::jsonb;
  end if;

  if not public.fn_is_superadmin_full_access() then
    perform public.check_user_has_access_to_tienda(p_id_tienda);
  end if;

  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', pr.id,
             'id_producto', pr.id_producto,
             'id_presentacion', pr.id_presentacion,
             'puntos_requeridos', pr.puntos_requeridos,
             'max_por_cliente_dia', pr.max_por_cliente_dia
           ) order by pr.id desc)
    from pts.pts_precio pr
    where pr.id_tienda = p_id_tienda
      and pr.activo
  ), '[]'::jsonb);
end;
$function$;

revoke all on function pts.fn_precios_tienda(bigint) from public, anon;
grant execute on function pts.fn_precios_tienda(bigint) to authenticated, service_role;

-- ══ 3. FACHADAS PÚBLICAS (PostgREST no expone `pts`) ═════════════════════════

create or replace function public.fn_pts_reglas_tienda(p_id_tienda bigint)
returns jsonb
language sql
stable
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_reglas_tienda(p_id_tienda);
$function$;

create or replace function public.fn_pts_precios_tienda(p_id_tienda bigint)
returns jsonb
language sql
stable
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_precios_tienda(p_id_tienda);
$function$;

do $grants$
declare
  v_fn text;
begin
  foreach v_fn in array array[
    'public.fn_pts_reglas_tienda(bigint)',
    'public.fn_pts_precios_tienda(bigint)'
  ]
  loop
    execute format('revoke all on function %s from public, anon', v_fn);
    execute format('grant execute on function %s to authenticated, service_role', v_fn);
  end loop;
end
$grants$;

notify pgrst, 'reload schema';
