-- ════════════════════════════════════════════════════════════════════════════
-- PUNTOS GLOBALES — 11 TRAZABILIDAD PARA EL SUPERADMIN
-- ════════════════════════════════════════════════════════════════════════════
--
-- QUÉ HACE
--   Devuelve, en UNA llamada, la foto del programa para el panel del superadmin:
--     · totales (emitidos, canjeados, vencidos, saldo vivo y su valor en USD)
--     · desglose por tienda (quién emite y quién canjea)
--     · desglose por origen/app (VentIQ, Flow, Muevete, ajustes)
--     · puntos sin tienda (ajustes globales) para que los totales cuadren
--
-- POR QUÉ NO BASTA `fn_pasivo`
--   `fn_pasivo` mira una tienda o el total, pero no desglosa por tienda. El
--   superadmin necesita ver quién acumula y quién canjea para detectar
--   desequilibrios (una tienda que emite mucho y otra que canjea todo).
--
-- SIN LIQUIDACIÓN
--   Este reporte es informativo: no calcula deuda entre entidades. Esa es una
--   decisión de negocio que quedó fuera del MVP (ver PLAN).
--
-- REVERSIBILIDAD
--   drop function if exists public.fn_pts_trazabilidad();
--   drop function if exists pts.fn_trazabilidad();
-- ════════════════════════════════════════════════════════════════════════════

create or replace function pts.fn_trazabilidad()
returns jsonb
language plpgsql
stable
security definer
set search_path to 'pts','public'
as $function$
declare
  v_result jsonb;
begin
  if not public.fn_is_superadmin_full_access() then
    return jsonb_build_object('ok', false, 'motivo', 'solo_superadmin');
  end if;

  with base as (
    select m.*
    from pts.pts_movimiento m
  ),
  vivos as (
    select *
    from base
    where not (tipo = 'acumulacion'
               and liquidado = false
               and vence_en is not null
               and vence_en <= current_timestamp)
  ),
  por_tienda as (
    select id_tienda,
           coalesce(sum(puntos) filter (where tipo = 'acumulacion' and puntos > 0), 0) as emitidos,
           coalesce(-sum(puntos) filter (where tipo = 'canje'), 0) as canjeados,
           coalesce(sum(puntos), 0) as saldo
    from vivos
    group by id_tienda
  )
  select jsonb_build_object(
    'ok', true,
    'totales', jsonb_build_object(
      'emitidos',   coalesce((select sum(puntos) from base where tipo = 'acumulacion' and puntos > 0), 0),
      'canjeados',  coalesce((select -sum(puntos) from base where tipo = 'canje'), 0),
      'vencidos',   coalesce((select -sum(puntos) from base where tipo = 'vencimiento'), 0),
      'ajustes',    coalesce((select sum(puntos) from base where tipo = 'ajuste'), 0),
      'saldo_vivo', coalesce((select sum(puntos) from vivos), 0),
      'valor_usd_vivo', coalesce((
        select round(sum(puntos * coalesce(valor_punto_usd, 0)), 4) from vivos
      ), 0),
      'valor_punto_usd', (select valor_punto_usd from pts.pts_config where id = 1),
      'activo', coalesce((select activo from pts.pts_config where id = 1), false)
    ),
    'por_tienda', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id_tienda', pt.id_tienda,
               'tienda', coalesce(t.denominacion, 'Sin tienda'),
               'emitidos', pt.emitidos,
               'canjeados', pt.canjeados,
               'saldo', pt.saldo
             ) order by pt.emitidos desc)
      from por_tienda pt
      left join public.app_dat_tienda t on t.id = pt.id_tienda
    ), '[]'::jsonb),
    'por_origen', coalesce((
      select jsonb_agg(jsonb_build_object('origen', origen, 'puntos', puntos)
                       order by puntos desc)
      from (
        select origen, sum(puntos) as puntos
        from base
        where tipo = 'acumulacion' and puntos > 0
        group by origen
      ) o
    ), '[]'::jsonb),
    'interruptores', coalesce((
      select jsonb_agg(to_jsonb(e) order by e.app, e.id)
      from pts.pts_entidad_config e
    ), '[]'::jsonb)
  ) into v_result
  from (select 1) d;

  return v_result;
end;
$function$;

revoke all on function pts.fn_trazabilidad() from public, anon;
grant execute on function pts.fn_trazabilidad() to authenticated, service_role;

create or replace function public.fn_pts_trazabilidad()
returns jsonb
language sql
stable
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_trazabilidad();
$function$;

revoke all on function public.fn_pts_trazabilidad() from public, anon;
grant execute on function public.fn_pts_trazabilidad() to authenticated, service_role;

notify pgrst, 'reload schema';
