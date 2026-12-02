-- ════════════════════════════════════════════════════════════════════════════
-- PUNTOS GLOBALES — 02 RPC DE BILLETERA Y RECLAMO
-- ════════════════════════════════════════════════════════════════════════════
--
-- QUÉ HACE
--   1. `_puntos_de_venta` — el resolutor único: cuántos puntos genera una venta.
--      Lo usan el reclamo, el TPV al sincronizar y la verificación.
--   2. `fn_puntos_de_venta` — el mismo cálculo, pero con control de acceso, para
--      que el TPV pueda consultar los puntos confirmados desde el detalle.
--   3. `fn_reclamar` — el cliente escanea el QR del TPV (`PTS1:<token>`).
--   4. `fn_registrar_reclamo` — el TPV vincula su token a la venta al sincronizar.
--   5. `fn_mi_wallet` — saldo, valor y últimos movimientos en una llamada.
--
-- ORDEN REAL DE LOS ACONTECIMIENTOS (offline)
--   a) El TPV cierra la venta sin red y genera un token local (UUID v4).
--   b) El cliente escanea ANTES de que la venta sincronice → `fn_reclamar`
--      crea la fila en `pts_reclamo` (estado `pendiente_venta`) y la reserva
--      para ese usuario. Devuelve `pendiente`.
--   c) La venta sincroniza → el TPV llama `fn_registrar_reclamo(token, id)`.
--      Si ya había un usuario reservado, se acredita en ese mismo instante.
--   d) El cliente reintenta y ve sus puntos.
--
--   Si el cliente escanea DESPUÉS de que la venta sincronizó, el token ya no
--   existe y `fn_reclamar` devuelve `desconocido`: el TPV tiene que haber
--   registrado el token. Es el caso normal de una venta con red.
--
-- POR QUÉ EL TOKEN NO ES `app_dat_operaciones.uuid`
--   Porque ese uuid se repite entre ventas (192 operaciones, 10 uuids en la
--   base actual): identifica una sesión/dispositivo, no una venta. El token lo
--   genera el TPV por venta y es único por `primary key`.
-- ════════════════════════════════════════════════════════════════════════════

-- ══ 1. RESOLUTOR (interno) ═══════════════════════════════════════════════════

create or replace function pts._puntos_de_venta(p_id_operacion bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'pts','public'
as $function$
declare
  v_cfg     pts.pts_config;
  v_tipo    bigint;
  v_tienda  bigint;
  v_pagada  boolean;
  v_total   integer := 0;
  v_detalle jsonb := '[]'::jsonb;
  v_linea   record;
  v_regla   pts.pts_regla;
  v_pts     integer;
begin
  select * into v_cfg from pts.pts_config c where c.id = 1;

  if v_cfg.id is null then
    return jsonb_build_object('ok', false, 'motivo', 'sin_config',
                              'puntos', 0, 'detalle', v_detalle);
  end if;

  if not v_cfg.activo then
    return jsonb_build_object('ok', false, 'motivo', 'programa_apagado',
                              'puntos', 0, 'detalle', v_detalle);
  end if;

  select v.id_tipo_operacion, v.id_tienda, v.es_pagada
    into v_tipo, v_tienda, v_pagada
  from pts._venta_info(p_id_operacion) v;

  if not found then
    return jsonb_build_object('ok', false, 'motivo', 'venta_no_existe',
                              'puntos', 0, 'detalle', v_detalle);
  end if;

  -- Tipo 2 = venta (ver `idx_operaciones_venta_tipo`).
  if v_tipo is distinct from 2 then
    return jsonb_build_object('ok', false, 'motivo', 'no_es_venta',
                              'puntos', 0, 'detalle', v_detalle);
  end if;

  if not coalesce(v_pagada, false) then
    return jsonb_build_object('ok', false, 'motivo', 'no_pagada',
                              'puntos', 0, 'detalle', v_detalle);
  end if;

  for v_linea in
    select ep.id_producto, ep.id_presentacion, ep.cantidad
    from public.app_dat_extraccion_productos ep
    where ep.id_operacion = p_id_operacion
    order by ep.id
  loop
    -- Precedencia: regla de la presentación exacta > regla del producto.
    select * into v_regla
    from pts.pts_regla r
    where r.activo
      and (r.desde is null or r.desde <= current_timestamp)
      and (r.hasta is null or current_timestamp < r.hasta)
      and r.id_producto = v_linea.id_producto
      and (r.id_presentacion is null
           or r.id_presentacion = v_linea.id_presentacion)
    order by (r.id_presentacion is not null) desc, r.id desc
    limit 1;

    if v_regla.id is null then
      continue;
    end if;

    if v_regla.minimo_unidades is not null
       and coalesce(v_linea.cantidad, 0) < v_regla.minimo_unidades then
      continue;
    end if;

    v_pts := case
      when v_regla.puntos_fijos is not null then v_regla.puntos_fijos
      else floor(coalesce(v_linea.cantidad, 0) * v_regla.puntos_por_unidad)::integer
    end;

    if coalesce(v_pts, 0) > 0 then
      v_total := v_total + v_pts;
      v_detalle := v_detalle || jsonb_build_object(
        'id_producto',     v_linea.id_producto,
        'id_presentacion', v_linea.id_presentacion,
        'cantidad',        v_linea.cantidad,
        'id_regla',        v_regla.id,
        'puntos',          v_pts
      );
    end if;
  end loop;

  -- Tope absoluto por venta: aunque una regla esté mal, una venta no acuña
  -- una fortuna. Sustituye al tope porcentual del plan, que exigía resolver
  -- la moneda de la venta (multimoneda) y se pospuso.
  if v_cfg.max_puntos_por_venta >= 0 and v_total > v_cfg.max_puntos_por_venta then
    v_total := v_cfg.max_puntos_por_venta;
    v_detalle := v_detalle || jsonb_build_object('tope_aplicado', v_cfg.max_puntos_por_venta);
  end if;

  return jsonb_build_object('ok', true, 'puntos', v_total, 'detalle', v_detalle);
end;
$function$;

revoke all on function pts._puntos_de_venta(bigint) from public, anon, authenticated;
grant execute on function pts._puntos_de_venta(bigint) to service_role;

-- ══ 2. RESOLUTOR CON ACCESO (para el TPV) ════════════════════════════════════

create or replace function pts.fn_puntos_de_venta(p_id_operacion bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'pts','public'
as $function$
declare
  v_tienda bigint;
begin
  select v.id_tienda into v_tienda from pts._venta_info(p_id_operacion) v;

  if not found then
    return jsonb_build_object('ok', false, 'motivo', 'venta_no_existe', 'puntos', 0);
  end if;

  if not public.fn_is_superadmin_full_access() then
    perform public.check_user_has_access_to_tienda(v_tienda);
  end if;

  return pts._puntos_de_venta(p_id_operacion);
end;
$function$;

revoke all on function pts.fn_puntos_de_venta(bigint) from public, anon;
grant execute on function pts.fn_puntos_de_venta(bigint) to authenticated, service_role;

-- ══ 3. ACREDITACIÓN (interno) ════════════════════════════════════════════════
--
-- Se llama cuando el reclamo ya tiene venta y usuario. Idempotente por
-- `idempotency_key = 'venta:<id_operacion>'`: reintentar devuelve lo mismo.

create or replace function pts._acreditar_reclamo(p_token uuid)
returns jsonb
language plpgsql
security definer
set search_path to 'pts','public'
as $function$
declare
  v_rec    pts.pts_reclamo;
  v_cfg    pts.pts_config;
  v_calc   jsonb;
  v_puntos integer;
  v_vence  timestamptz;
begin
  select * into v_rec from pts.pts_reclamo where token = p_token for update;

  if v_rec.token is null then
    return jsonb_build_object('estado', 'desconocido');
  end if;

  if v_rec.estado = 'acreditado' then
    return jsonb_build_object(
      'estado', 'acreditado',
      'puntos', v_rec.puntos_acreditados,
      'saldo', pts.fn_saldo(v_rec.uuid_usuario_que_reclama),
      'ya_estaba', true
    );
  end if;

  -- Sin usuario o sin venta todavía: nada que acreditar.
  if v_rec.uuid_usuario_que_reclama is null or v_rec.id_operacion is null then
    return jsonb_build_object('estado', 'pendiente');
  end if;

  select * into v_cfg from pts.pts_config where id = 1;

  v_calc   := pts._puntos_de_venta(v_rec.id_operacion);
  v_puntos := coalesce((v_calc->>'puntos')::integer, 0);

  if v_puntos <= 0 then
    update pts.pts_reclamo
       set estado = 'anulado', puntos_acreditados = 0
     where token = p_token;
    return jsonb_build_object(
      'estado', 'sin_puntos',
      'motivo', coalesce(v_calc->>'motivo', 'la venta no otorga puntos')
    );
  end if;

  v_vence := case
    when v_cfg.vigencia_dias is null then null
    else current_timestamp + make_interval(days => v_cfg.vigencia_dias)
  end;

  insert into pts.pts_movimiento
    (uuid_usuario, puntos, tipo, origen, origen_id, id_tienda,
     valor_punto_usd, vence_en, idempotency_key, created_by)
  values
    (v_rec.uuid_usuario_que_reclama, v_puntos, 'acumulacion', 'ventiq_venta',
     v_rec.id_operacion::text, v_rec.id_tienda,
     v_cfg.valor_punto_usd, v_vence,
     'venta:' || v_rec.id_operacion, v_rec.uuid_usuario_que_reclama)
  on conflict (idempotency_key) do nothing;

  update pts.pts_reclamo
     set estado = 'acreditado',
         puntos_acreditados = v_puntos,
         reclamado_at = coalesce(reclamado_at, current_timestamp)
   where token = p_token;

  return jsonb_build_object(
    'estado', 'acreditado',
    'puntos', v_puntos,
    'saldo',  pts.fn_saldo(v_rec.uuid_usuario_que_reclama)
  );
end;
$function$;

revoke all on function pts._acreditar_reclamo(uuid) from public, anon, authenticated;
grant execute on function pts._acreditar_reclamo(uuid) to service_role;

-- ══ 4. RECLAMAR (app cliente) ════════════════════════════════════════════════

create or replace function pts.fn_reclamar(p_codigo text)
returns jsonb
language plpgsql
security definer
set search_path to 'pts','public'
as $function$
declare
  v_uid   uuid := auth.uid();
  v_token uuid;
  v_cfg   pts.pts_config;
  v_rec   pts.pts_reclamo;
begin
  if v_uid is null then
    return jsonb_build_object('estado', 'sin_sesion');
  end if;

  begin
    v_token := regexp_replace(trim(coalesce(p_codigo, '')), '^PTS1:', '')::uuid;
  exception when others then
    return jsonb_build_object('estado', 'codigo_invalido');
  end;

  select * into v_cfg from pts.pts_config where id = 1;

  if not coalesce(v_cfg.activo, false) then
    return jsonb_build_object('estado', 'programa_apagado');
  end if;

  select * into v_rec from pts.pts_reclamo where token = v_token;

  -- El token está reservado a otro usuario.
  if v_rec.token is not null
     and v_rec.uuid_usuario_que_reclama is not null
     and v_rec.uuid_usuario_que_reclama <> v_uid then
    return jsonb_build_object('estado', 'ya_reclamado');
  end if;

  -- El TPV todavía no sincronizó: el primer escaneo RESERVA el token para este
  -- usuario. Cuando la venta llegue, el reclamo se resuelve solo.
  if v_rec.token is null then
    insert into pts.pts_reclamo
      (token, estado, expira_en, uuid_usuario_que_reclama, reclamado_at)
    values
      (v_token, 'pendiente_venta',
       current_timestamp + make_interval(hours => v_cfg.reclamo_vigencia_horas),
       v_uid, current_timestamp)
    on conflict (token) do nothing;

    select * into v_rec from pts.pts_reclamo where token = v_token;
  end if;

  if v_rec.estado = 'acreditado' then
    return jsonb_build_object(
      'estado', 'acreditado',
      'puntos', v_rec.puntos_acreditados,
      'saldo',  pts.fn_saldo(v_uid),
      'ya_estaba', true
    );
  end if;

  if v_rec.estado in ('anulado', 'expirado') then
    return jsonb_build_object('estado', v_rec.estado);
  end if;

  if v_rec.expira_en <= current_timestamp then
    update pts.pts_reclamo set estado = 'expirado' where token = v_token;
    return jsonb_build_object('estado', 'expirado');
  end if;

  -- Primer escaneo: se reserva para este usuario. `where ... is null` hace la
  -- operación atómica frente a dos escaneos simultáneos.
  if v_rec.uuid_usuario_que_reclama is null then
    update pts.pts_reclamo
       set uuid_usuario_que_reclama = v_uid,
           reclamado_at = current_timestamp
     where token = v_token
       and uuid_usuario_que_reclama is null;

    select * into v_rec from pts.pts_reclamo where token = v_token;

    if v_rec.uuid_usuario_que_reclama <> v_uid then
      return jsonb_build_object('estado', 'ya_reclamado');
    end if;
  end if;

  -- La venta aún no sincronizó.
  if v_rec.id_operacion is null then
    return jsonb_build_object('estado', 'pendiente');
  end if;

  return pts._acreditar_reclamo(v_token);
end;
$function$;

revoke all on function pts.fn_reclamar(text) from public, anon;
grant execute on function pts.fn_reclamar(text) to authenticated, service_role;

-- ══ 5. REGISTRAR EL RECLAMO DESDE EL TPV (al sincronizar) ════════════════════

create or replace function pts.fn_registrar_reclamo(
  p_token         uuid,
  p_id_operacion  bigint
)
returns jsonb
language plpgsql
security definer
set search_path to 'pts','public'
as $function$
declare
  v_uid   uuid := auth.uid();
  v_cfg   pts.pts_config;
  v_info  record;
  v_calc  jsonb;
  v_rec   pts.pts_reclamo;
begin
  if v_uid is null then
    return jsonb_build_object('ok', false, 'motivo', 'sin_sesion');
  end if;

  select * into v_cfg from pts.pts_config where id = 1;

  if not coalesce(v_cfg.activo, false) then
    return jsonb_build_object('ok', false, 'motivo', 'programa_apagado');
  end if;

  select * into v_info from pts._venta_info(p_id_operacion);

  if not found then
    return jsonb_build_object('ok', false, 'motivo', 'venta_no_existe');
  end if;

  if v_info.id_tipo_operacion is distinct from 2 then
    return jsonb_build_object('ok', false, 'motivo', 'no_es_venta');
  end if;

  if not public.fn_is_superadmin_full_access() then
    perform public.check_user_has_access_to_tienda(v_info.id_tienda);
  end if;

  begin
    insert into pts.pts_reclamo
      (token, id_operacion, id_tienda, estado, expira_en)
    values
      (p_token, p_id_operacion, v_info.id_tienda, 'pendiente_reclamo',
       current_timestamp + make_interval(hours => v_cfg.reclamo_vigencia_horas))
    on conflict (token) do update
      set id_operacion = excluded.id_operacion,
          id_tienda    = excluded.id_tienda,
          estado       = case
                           when pts.pts_reclamo.estado = 'pendiente_venta'
                             then 'pendiente_reclamo'
                           else pts.pts_reclamo.estado
                         end
      where pts.pts_reclamo.id_operacion is null;
  exception when unique_violation then
    -- La venta ya tiene otro token registrado: no se duplica el premio.
    return jsonb_build_object('ok', false, 'motivo', 'venta_ya_registrada');
  end;

  v_calc := pts._puntos_de_venta(p_id_operacion);

  update pts.pts_reclamo
     set puntos_estimados = coalesce((v_calc->>'puntos')::integer, 0)
   where token = p_token;

  select * into v_rec from pts.pts_reclamo where token = p_token;

  if v_rec.token is null then
    return jsonb_build_object('ok', false, 'motivo', 'token_no_registrado');
  end if;

  if v_rec.uuid_usuario_que_reclama is not null then
    return pts._acreditar_reclamo(p_token);
  end if;

  return jsonb_build_object(
    'ok', true,
    'estado', v_rec.estado,
    'puntos', v_rec.puntos_estimados,
    'detalle', v_calc->'detalle'
  );
end;
$function$;

revoke all on function pts.fn_registrar_reclamo(uuid, bigint) from public, anon;
grant execute on function pts.fn_registrar_reclamo(uuid, bigint) to authenticated, service_role;

-- ══ 6. MI BILLETERA ══════════════════════════════════════════════════════════
--
-- `security invoker`: respeta RLS, así que los movimientos que devuelve son
-- siempre los de quien llama. Sin sesión devuelve un objeto coherente en vez
-- de reventar.
--
-- `saldo_usd` no es `saldo × valor actual`: suma el valor CONGELADO de cada
-- lote vivo. Es el valor real de lo que el usuario tiene, no lo que valdría si
-- lo comprara hoy.

create or replace function pts.fn_mi_wallet()
returns jsonb
language sql
stable
security invoker
set search_path to 'pts','public'
as $function$
  with yo as (select auth.uid() as u),
  cfg as (select * from pts.pts_config where id = 1)
  select jsonb_build_object(
    'con_sesion', (select u from yo) is not null,
    'saldo', pts.fn_saldo((select u from yo)),
    'saldo_usd', coalesce((
      select sum(m.puntos * coalesce(m.valor_punto_usd, 0))
      from pts.pts_movimiento m
      where m.uuid_usuario = (select u from yo)
        and not (m.tipo = 'acumulacion'
                 and m.liquidado = false
                 and m.vence_en is not null
                 and m.vence_en <= current_timestamp)
    ), 0),
    'valor_punto_usd', coalesce((select valor_punto_usd from cfg), 0),
    'vigencia_dias',   coalesce((select vigencia_dias from cfg), 0),
    'activo',          coalesce((select activo from cfg), false),
    'movimientos', coalesce((
      select jsonb_agg(x order by x.created_at desc)
      from (
        select m.id, m.puntos, m.tipo, m.origen, m.moneda, m.monto,
               m.valor_punto_usd, m.vence_en, m.created_at,
               (m.tipo = 'acumulacion'
                and m.liquidado = false
                and m.vence_en is not null
                and m.vence_en <= current_timestamp) as vencido
        from pts.pts_movimiento m
        where m.uuid_usuario = (select u from yo)
        order by m.created_at desc
        limit 50
      ) x
    ), '[]'::jsonb)
  );
$function$;

revoke all on function pts.fn_mi_wallet() from public, anon;
grant execute on function pts.fn_mi_wallet() to authenticated, service_role;

notify pgrst, 'reload schema';
