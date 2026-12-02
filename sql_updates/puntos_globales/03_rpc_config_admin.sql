-- ════════════════════════════════════════════════════════════════════════════
-- PUNTOS GLOBALES — 03 RPC DE ADMINISTRACIÓN
-- ════════════════════════════════════════════════════════════════════════════
--
-- QUÉ HACE
--   1. Reglas de otorgamiento por producto (dueño/gerente/superadmin).
--   2. Precios de canje por producto (mismo permiso).
--   3. Configuración global del programa (solo superadmin).
--   4. Ajuste manual de puntos con auditoría (solo superadmin).
--   5. Interruptores por app/entidad (solo superadmin).
--   6. Pasivo del programa: emitidos, canjeados, vencidos, saldo vivo y su
--      valor en USD — el número que se mira en un cierre contable.
--
-- CRITERIO DE ERRORES
--   Estas RPC devuelven `{ok:false, motivo}` en vez de lanzar excepción: la
--   pantalla de admin tiene que poder enseñar el fallo, no romperse. Las que
--   sí lanzan (`check_user_has_access_to_tienda`) son las del camino de la
--   venta, donde el llamador es de confianza.
-- ════════════════════════════════════════════════════════════════════════════

-- ══ 1. PERMISO DE TIENDA ═════════════════════════════════════════════════════
--
-- Se consultan dueño Y gerente: hay tiendas creadas antes del parche que
-- registra al dueño (`fn_m01_crear_estructura_tienda_dueno`), así que fiarse
-- solo de `app_dat_dueno` dejaría fuera a dueños legítimos.

create or replace function pts._puede_administrar_tienda(p_id_tienda bigint)
returns boolean
language sql
stable
security definer
set search_path to 'pts','public'
as $function$
  select public.fn_is_superadmin_full_access()
      or exists (select 1 from public.app_dat_dueno    d where d.uuid = auth.uid() and d.id_tienda = p_id_tienda)
      or exists (select 1 from public.app_dat_gerente  g where g.uuid = auth.uid() and g.id_tienda = p_id_tienda);
$function$;

revoke all on function pts._puede_administrar_tienda(bigint) from public, anon, authenticated;
grant execute on function pts._puede_administrar_tienda(bigint) to service_role;

-- ══ 2. REGLAS DE OTORGAMIENTO ════════════════════════════════════════════════

create or replace function pts.fn_admin_listar_reglas(p_id_tienda bigint)
returns jsonb
language sql
stable
security definer
set search_path to 'pts','public'
as $function$
  select coalesce(jsonb_agg(x order by x.denominacion), '[]'::jsonb)
  from (
    select r.id, r.id_tienda, r.id_producto, r.id_presentacion,
           r.puntos_por_unidad, r.puntos_fijos, r.minimo_unidades,
           r.activo, r.desde, r.hasta, r.created_at,
           p.denominacion, p.sku, p.es_combustible
    from pts.pts_regla r
    left join public.app_dat_producto p on p.id = r.id_producto
    where r.id_tienda = p_id_tienda
      and r.activo
  ) x;
$function$;

revoke all on function pts.fn_admin_listar_reglas(bigint) from public, anon;
grant execute on function pts.fn_admin_listar_reglas(bigint) to authenticated, service_role;

create or replace function pts.fn_admin_guardar_regla(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'pts','public'
as $function$
declare
  v_tienda      bigint := (p_payload->>'id_tienda')::bigint;
  v_producto    bigint := (p_payload->>'id_producto')::bigint;
  v_presentacion bigint := nullif(p_payload->>'id_presentacion', '')::bigint;
  v_unidad      numeric := nullif(p_payload->>'puntos_por_unidad', '')::numeric;
  v_fijos       integer := nullif(p_payload->>'puntos_fijos', '')::integer;
  v_minimo      numeric := nullif(p_payload->>'minimo_unidades', '')::numeric;
  v_desde       timestamptz := nullif(p_payload->>'desde', '')::timestamptz;
  v_hasta       timestamptz := nullif(p_payload->>'hasta', '')::timestamptz;
  v_id          bigint;
begin
  if v_tienda is null or v_producto is null then
    return jsonb_build_object('ok', false, 'motivo', 'faltan_datos');
  end if;

  if not pts._puede_administrar_tienda(v_tienda) then
    return jsonb_build_object('ok', false, 'motivo', 'sin_permiso');
  end if;

  if not exists (
    select 1 from public.app_dat_producto
    where id = v_producto and id_tienda = v_tienda and deleted_at is null
  ) then
    return jsonb_build_object('ok', false, 'motivo', 'producto_ajeno_a_la_tienda');
  end if;

  if (v_unidad is not null) = (v_fijos is not null) then
    return jsonb_build_object('ok', false, 'motivo',
      'indica puntos_por_unidad O puntos_fijos, no ambos');
  end if;

  if coalesce(v_unidad, v_fijos::numeric, 0) <= 0 then
    return jsonb_build_object('ok', false, 'motivo', 'los_puntos_deben_ser_positivos');
  end if;

  -- Baja lógica de la regla vigente: así queda histórico y la UI siempre lee
  -- una sola activa por producto/presentación.
  update pts.pts_regla
     set activo = false, updated_at = current_timestamp
   where id_tienda = v_tienda
     and id_producto = v_producto
     and coalesce(id_presentacion, 0) = coalesce(v_presentacion, 0)
     and activo;

  insert into pts.pts_regla
    (id_tienda, id_producto, id_presentacion, puntos_por_unidad, puntos_fijos,
     minimo_unidades, activo, desde, hasta, created_by)
  values
    (v_tienda, v_producto, v_presentacion, v_unidad, v_fijos,
     v_minimo, true, v_desde, v_hasta, auth.uid())
  returning id into v_id;

  return jsonb_build_object('ok', true, 'id', v_id);
exception when others then
  return jsonb_build_object('ok', false, 'motivo', sqlerrm, 'sqlstate', sqlstate);
end;
$function$;

revoke all on function pts.fn_admin_guardar_regla(jsonb) from public, anon;
grant execute on function pts.fn_admin_guardar_regla(jsonb) to authenticated, service_role;

create or replace function pts.fn_admin_eliminar_regla(p_id bigint)
returns jsonb
language plpgsql
security definer
set search_path to 'pts','public'
as $function$
declare
  v_tienda bigint;
begin
  select id_tienda into v_tienda from pts.pts_regla where id = p_id;

  if not found then
    return jsonb_build_object('ok', false, 'motivo', 'no_existe');
  end if;

  if not pts._puede_administrar_tienda(v_tienda) then
    return jsonb_build_object('ok', false, 'motivo', 'sin_permiso');
  end if;

  update pts.pts_regla
     set activo = false, updated_at = current_timestamp
   where id = p_id;

  return jsonb_build_object('ok', true);
end;
$function$;

revoke all on function pts.fn_admin_eliminar_regla(bigint) from public, anon;
grant execute on function pts.fn_admin_eliminar_regla(bigint) to authenticated, service_role;

-- ══ 3. PRECIOS DE CANJE ══════════════════════════════════════════════════════

create or replace function pts.fn_admin_listar_precios(p_id_tienda bigint)
returns jsonb
language sql
stable
security definer
set search_path to 'pts','public'
as $function$
  select coalesce(jsonb_agg(x order by x.denominacion), '[]'::jsonb)
  from (
    select pr.id, pr.id_tienda, pr.id_producto, pr.id_presentacion,
           pr.puntos_requeridos, pr.max_por_cliente_dia, pr.activo,
           pr.desde, pr.hasta, pr.created_at,
           p.denominacion, p.sku
    from pts.pts_precio pr
    left join public.app_dat_producto p on p.id = pr.id_producto
    where pr.id_tienda = p_id_tienda
      and pr.activo
  ) x;
$function$;

revoke all on function pts.fn_admin_listar_precios(bigint) from public, anon;
grant execute on function pts.fn_admin_listar_precios(bigint) to authenticated, service_role;

create or replace function pts.fn_admin_guardar_precio(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'pts','public'
as $function$
declare
  v_tienda      bigint := (p_payload->>'id_tienda')::bigint;
  v_producto    bigint := (p_payload->>'id_producto')::bigint;
  v_presentacion bigint := nullif(p_payload->>'id_presentacion', '')::bigint;
  v_puntos      integer := (p_payload->>'puntos_requeridos')::integer;
  v_max         integer := nullif(p_payload->>'max_por_cliente_dia', '')::integer;
  v_id          bigint;
begin
  if v_tienda is null or v_producto is null or coalesce(v_puntos, 0) <= 0 then
    return jsonb_build_object('ok', false, 'motivo', 'faltan_datos');
  end if;

  if not pts._puede_administrar_tienda(v_tienda) then
    return jsonb_build_object('ok', false, 'motivo', 'sin_permiso');
  end if;

  if not exists (
    select 1 from public.app_dat_producto
    where id = v_producto and id_tienda = v_tienda and deleted_at is null
  ) then
    return jsonb_build_object('ok', false, 'motivo', 'producto_ajeno_a_la_tienda');
  end if;

  update pts.pts_precio
     set activo = false, updated_at = current_timestamp
   where id_tienda = v_tienda
     and id_producto = v_producto
     and coalesce(id_presentacion, 0) = coalesce(v_presentacion, 0)
     and activo;

  insert into pts.pts_precio
    (id_tienda, id_producto, id_presentacion, puntos_requeridos,
     max_por_cliente_dia, activo, created_by)
  values
    (v_tienda, v_producto, v_presentacion, v_puntos, v_max, true, auth.uid())
  returning id into v_id;

  return jsonb_build_object('ok', true, 'id', v_id);
exception when others then
  return jsonb_build_object('ok', false, 'motivo', sqlerrm, 'sqlstate', sqlstate);
end;
$function$;

revoke all on function pts.fn_admin_guardar_precio(jsonb) from public, anon;
grant execute on function pts.fn_admin_guardar_precio(jsonb) to authenticated, service_role;

create or replace function pts.fn_admin_eliminar_precio(p_id bigint)
returns jsonb
language plpgsql
security definer
set search_path to 'pts','public'
as $function$
declare
  v_tienda bigint;
begin
  select id_tienda into v_tienda from pts.pts_precio where id = p_id;

  if not found then
    return jsonb_build_object('ok', false, 'motivo', 'no_existe');
  end if;

  if not pts._puede_administrar_tienda(v_tienda) then
    return jsonb_build_object('ok', false, 'motivo', 'sin_permiso');
  end if;

  update pts.pts_precio
     set activo = false, updated_at = current_timestamp
   where id = p_id;

  return jsonb_build_object('ok', true);
end;
$function$;

revoke all on function pts.fn_admin_eliminar_precio(bigint) from public, anon;
grant execute on function pts.fn_admin_eliminar_precio(bigint) to authenticated, service_role;

-- ══ 4. CONFIGURACIÓN GLOBAL ══════════════════════════════════════════════════

create or replace function pts.fn_admin_obtener_config()
returns jsonb
language sql
stable
security definer
set search_path to 'pts','public'
as $function$
  select to_jsonb(c) from pts.pts_config c where c.id = 1;
$function$;

revoke all on function pts.fn_admin_obtener_config() from public, anon;
grant execute on function pts.fn_admin_obtener_config() to authenticated, service_role;

create or replace function pts.fn_admin_guardar_config(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'pts','public'
as $function$
declare
  v_valor   numeric := coalesce(nullif(p_payload->>'valor_punto_usd', '')::numeric, 0.20);
  v_vig     integer := coalesce(nullif(p_payload->>'vigencia_dias', '')::integer, 365);
  v_max     integer := coalesce(nullif(p_payload->>'max_puntos_por_venta', '')::integer, 5000);
  v_reclamo integer := coalesce(nullif(p_payload->>'reclamo_vigencia_horas', '')::integer, 72);
  v_canje   integer := coalesce(nullif(p_payload->>'canje_token_segundos', '')::integer, 120);
  v_activo  boolean := coalesce((p_payload->>'activo')::boolean, true);
begin
  if not public.fn_is_superadmin_full_access() then
    return jsonb_build_object('ok', false, 'motivo', 'solo_superadmin');
  end if;

  if v_valor < 0 or v_vig <= 0 or v_max < 0 or v_reclamo <= 0 or v_canje <= 0 then
    return jsonb_build_object('ok', false, 'motivo', 'valores_fuera_de_rango');
  end if;

  update pts.pts_config
     set valor_punto_usd        = v_valor,
         vigencia_dias          = v_vig,
         max_puntos_por_venta   = v_max,
         reclamo_vigencia_horas = v_reclamo,
         canje_token_segundos   = v_canje,
         activo                 = v_activo,
         updated_by             = auth.uid(),
         updated_at             = current_timestamp
   where id = 1;

  -- Aviso explícito: cambiar la tasa NO revaloriza lo ya emitido.
  return jsonb_build_object('ok', true, 'config', (select to_jsonb(c) from pts.pts_config c where c.id = 1));
exception when others then
  return jsonb_build_object('ok', false, 'motivo', sqlerrm, 'sqlstate', sqlstate);
end;
$function$;

revoke all on function pts.fn_admin_guardar_config(jsonb) from public, anon;
grant execute on function pts.fn_admin_guardar_config(jsonb) to authenticated, service_role;

-- ══ 5. AJUSTE MANUAL ═════════════════════════════════════════════════════════
--
-- Un ajuste es un movimiento más del libro: no reescribe nada. La corrección de
-- un error siempre suma una fila nueva con su motivo y su autor.

create or replace function pts.fn_admin_ajustar_puntos(
  p_uuid_usuario uuid,
  p_puntos       integer,
  p_motivo       text
)
returns jsonb
language plpgsql
security definer
set search_path to 'pts','public'
as $function$
declare
  v_cfg   pts.pts_config;
  v_id    bigint;
  v_vence timestamptz;
begin
  if not public.fn_is_superadmin_full_access() then
    return jsonb_build_object('ok', false, 'motivo', 'solo_superadmin');
  end if;

  if p_uuid_usuario is null or coalesce(p_puntos, 0) = 0 then
    return jsonb_build_object('ok', false, 'motivo', 'faltan_datos');
  end if;

  if coalesce(trim(p_motivo), '') = '' then
    return jsonb_build_object('ok', false, 'motivo', 'motivo_obligatorio');
  end if;

  select * into v_cfg from pts.pts_config where id = 1;

  -- Un ajuste negativo no puede dejar el saldo en negativo.
  if p_puntos < 0 and pts.fn_saldo(p_uuid_usuario) + p_puntos < 0 then
    return jsonb_build_object('ok', false, 'motivo', 'saldo_insuficiente',
                              'saldo', pts.fn_saldo(p_uuid_usuario));
  end if;

  -- Un ajuste positivo entra como lote con la vigencia vigente, para que
  -- caduque igual que el resto (si no, sería puntos eternos por la puerta de atrás).
  if p_puntos > 0 then
    v_vence := case
      when v_cfg.vigencia_dias is null then null
      else current_timestamp + make_interval(days => v_cfg.vigencia_dias)
    end;
  end if;

  insert into pts.pts_movimiento
    (uuid_usuario, puntos, tipo, origen, origen_id, valor_punto_usd,
     vence_en, idempotency_key, created_by)
  values
    (p_uuid_usuario, p_puntos, 'ajuste', 'admin',
     'ajuste:' || extract(epoch from clock_timestamp())::text || ':' || gen_random_uuid()::text,
     v_cfg.valor_punto_usd, v_vence,
     'ajuste:' || gen_random_uuid()::text, auth.uid())
  returning id into v_id;

  return jsonb_build_object('ok', true, 'id', v_id, 'saldo', pts.fn_saldo(p_uuid_usuario));
exception when others then
  return jsonb_build_object('ok', false, 'motivo', sqlerrm, 'sqlstate', sqlstate);
end;
$function$;

revoke all on function pts.fn_admin_ajustar_puntos(uuid, integer, text) from public, anon;
grant execute on function pts.fn_admin_ajustar_puntos(uuid, integer, text) to authenticated, service_role;

-- ══ 6. INTERRUPTORES POR APP / ENTIDAD ═══════════════════════════════════════

create or replace function pts.fn_admin_listar_entidades()
returns jsonb
language sql
stable
security definer
set search_path to 'pts','public'
as $function$
  select coalesce(jsonb_agg(to_jsonb(e) order by e.app, e.id), '[]'::jsonb)
  from pts.pts_entidad_config e;
$function$;

revoke all on function pts.fn_admin_listar_entidades() from public, anon;
grant execute on function pts.fn_admin_listar_entidades() to authenticated, service_role;

create or replace function pts.fn_admin_guardar_entidad(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'pts','public'
as $function$
declare
  v_app     text := p_payload->>'app';
  v_entidad bigint := nullif(p_payload->>'id_entidad', '')::bigint;
  v_tienda  bigint := nullif(p_payload->>'id_tienda', '')::bigint;
  v_id      bigint;
begin
  if not public.fn_is_superadmin_full_access() then
    return jsonb_build_object('ok', false, 'motivo', 'solo_superadmin');
  end if;

  if v_app is null then
    return jsonb_build_object('ok', false, 'motivo', 'falta_app');
  end if;

  -- No se usa `on conflict (expr)` porque Postgres exige paréntesis por
  -- expresión en el target del conflicto; un select previo es más legible.
  select id into v_id
  from pts.pts_entidad_config
  where app = v_app
    and coalesce(id_entidad, 0) = coalesce(v_entidad, 0)
    and coalesce(id_tienda, 0) = coalesce(v_tienda, 0);

  if v_id is null then
    insert into pts.pts_entidad_config
      (app, id_entidad, id_tienda, gana, gasta, convierte_a_moneda, updated_by)
    values
      (v_app, v_entidad, v_tienda,
       coalesce((p_payload->>'gana')::boolean, true),
       coalesce((p_payload->>'gasta')::boolean, true),
       coalesce((p_payload->>'convierte_a_moneda')::boolean, false),
       auth.uid())
    returning id into v_id;
  end if;

  update pts.pts_entidad_config
     set gana = coalesce((p_payload->>'gana')::boolean, gana),
         gasta = coalesce((p_payload->>'gasta')::boolean, gasta),
         convierte_a_moneda = coalesce((p_payload->>'convierte_a_moneda')::boolean, convierte_a_moneda),
         updated_by = auth.uid(),
         updated_at = current_timestamp
   where id = v_id;

  return jsonb_build_object('ok', true, 'id', v_id);
exception when others then
  return jsonb_build_object('ok', false, 'motivo', sqlerrm, 'sqlstate', sqlstate);
end;
$function$;

revoke all on function pts.fn_admin_guardar_entidad(jsonb) from public, anon;
grant execute on function pts.fn_admin_guardar_entidad(jsonb) to authenticated, service_role;

-- ══ 7. PASIVO DEL PROGRAMA ═══════════════════════════════════════════════════
--
-- Las cuatro cifras de un cierre contable: emitidos, canjeados, vencidos y
-- saldo vivo. `saldo_vivo` aplica el mismo criterio que `fn_saldo` (no cuenta
-- lotes caducados sin asentar), así que cuadra con lo que ve el cliente.

create or replace function pts.fn_pasivo(p_id_tienda bigint default null)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'pts','public'
as $function$
declare
  v_result jsonb;
begin
  if p_id_tienda is null then
    if not public.fn_is_superadmin_full_access() then
      return jsonb_build_object('ok', false, 'motivo', 'solo_superadmin_para_el_global');
    end if;
  else
    if not pts._puede_administrar_tienda(p_id_tienda) then
      return jsonb_build_object('ok', false, 'motivo', 'sin_permiso');
    end if;
  end if;

  with base as (
    select m.*
    from pts.pts_movimiento m
    where p_id_tienda is null or m.id_tienda = p_id_tienda
  ),
  vivos as (
    select *
    from base
    where not (tipo = 'acumulacion'
               and liquidado = false
               and vence_en is not null
               and vence_en <= current_timestamp)
  )
  select jsonb_build_object(
    'ok', true,
    'id_tienda', p_id_tienda,
    'emitidos',  coalesce((select sum(puntos) from base where tipo = 'acumulacion' and puntos > 0), 0),
    'canjeados', coalesce((select -sum(puntos) from base where tipo = 'canje'), 0),
    'vencidos',  coalesce((select -sum(puntos) from base where tipo = 'vencimiento'), 0),
    'ajustes',   coalesce((select sum(puntos) from base where tipo = 'ajuste'), 0),
    'saldo_vivo', coalesce((select sum(puntos) from vivos), 0),
    'valor_usd_vivo', coalesce((
      select round(sum(puntos * coalesce(valor_punto_usd, 0)), 4) from vivos
    ), 0),
    'valor_punto_usd', (select valor_punto_usd from pts.pts_config where id = 1),
    'usuarios_con_saldo', coalesce((
      select count(distinct uuid_usuario) from vivos where puntos > 0 and uuid_usuario is not null
    ), 0),
    'por_origen', coalesce((
      select jsonb_object_agg(origen, puntos)
      from (
        select origen, sum(puntos) as puntos
        from base
        where tipo = 'acumulacion'
        group by origen
      ) o
    ), '{}'::jsonb),
    'por_tipo', coalesce((
      select jsonb_object_agg(tipo, puntos)
      from (
        select tipo, sum(puntos) as puntos
        from base
        group by tipo
      ) t
    ), '{}'::jsonb)
  ) into v_result
  from (select 1) d;

  return v_result;
exception when others then
  return jsonb_build_object('ok', false, 'motivo', sqlerrm, 'sqlstate', sqlstate);
end;
$function$;

revoke all on function pts.fn_pasivo(bigint) from public, anon;
grant execute on function pts.fn_pasivo(bigint) to authenticated, service_role;

notify pgrst, 'reload schema';
