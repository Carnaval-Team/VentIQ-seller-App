-- ════════════════════════════════════════════════════════════════════════════
-- PUNTOS GLOBALES — 04 CANJE
-- ════════════════════════════════════════════════════════════════════════════
--
-- QUÉ HACE
--   1. `fn_crear_canje` — el cliente elige un producto canjeable y recibe un
--      token de un solo uso (vida corta) para enseñarlo como QR.
--   2. `fn_confirmar_canje` — el vendedor escanea ese QR y, EN UNA SOLA
--      TRANSACCIÓN, descuenta los puntos y registra la venta.
--   3. `fn_anular_canje` — el cliente puede anular su propia intención.
--   4. Cierra un agujero: una venta pagada con puntos NO vuelve a otorgar
--      puntos (el resolutor ahora ignora las líneas con precio 0).
--
-- POR QUÉ REUTILIZA `fn_registrar_venta_v3`
--   Esa función ya crea operación, venta, líneas, movimiento de inventario,
--   pago y estado, y respeta turno, enrutamiento a cocina y entrega física.
--   Reimplementar esa cadena aquí sería la forma más rápida de descuadrar
--   inventario y caja. Se llama con `precio_unitario = 0`: el servidor ya tiene
--   la rama de "venta gratuita/promocional" y deja un pago de importe 0.
--   El coste real del canje queda en `pts.pts_movimiento` y en las
--   observaciones de la venta (`Canje de puntos <token>`), no en la caja.
--
-- ATOMICIDAD
--   El débito y la venta van dentro de un bloque con `exception`: si la venta
--   falla (sin stock, sin turno, producto ajeno), se deshace el débito y se
--   devuelve `{ok:false}`. Nunca quedan puntos cobrados sin producto entregado.
--
-- REVERSIBILIDAD
--   drop function if exists public.fn_pts_crear_canje(bigint, bigint, numeric);
--   drop function if exists public.fn_pts_confirmar_canje(uuid, bigint);
--   drop function if exists public.fn_pts_anular_canje(uuid);
--   drop function if exists pts.fn_anular_canje(uuid);
--   drop function if exists pts.fn_confirmar_canje(uuid, bigint);
--   drop function if exists pts.fn_crear_canje(bigint, bigint, numeric);
--   -- y volver a pegar `_puntos_de_venta` desde 02 si se quiere el
--   -- comportamiento anterior (no recomendado: reabre el bucle puntos→puntos).
-- ════════════════════════════════════════════════════════════════════════════

-- ══ 1. CERRAR EL BUCLE: UNA VENTA CON PRECIO 0 NO DA PUNTOS ══════════════════
--
-- Sin esto, comprar con puntos otorgaría puntos (la regla mira la cantidad, no
-- el precio): se podría canjear y volver a acumular indefinidamente.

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
  v_pagada  boolean;
  v_total   integer := 0;
  v_detalle jsonb := '[]'::jsonb;
  v_linea   record;
  v_regla   pts.pts_regla;
  v_pts     integer;
begin
  select * into v_cfg from pts.pts_config c where c.id = 1;
  if v_cfg.id is null then
    return jsonb_build_object('ok', false, 'motivo', 'sin_config', 'puntos', 0, 'detalle', v_detalle);
  end if;
  if not v_cfg.activo then
    return jsonb_build_object('ok', false, 'motivo', 'programa_apagado', 'puntos', 0, 'detalle', v_detalle);
  end if;

  select v.id_tipo_operacion, v.es_pagada into v_tipo, v_pagada
  from pts._venta_info(p_id_operacion) v;
  if not found then
    return jsonb_build_object('ok', false, 'motivo', 'venta_no_existe', 'puntos', 0, 'detalle', v_detalle);
  end if;
  if v_tipo is distinct from 2 then
    return jsonb_build_object('ok', false, 'motivo', 'no_es_venta', 'puntos', 0, 'detalle', v_detalle);
  end if;
  if not coalesce(v_pagada, false) then
    return jsonb_build_object('ok', false, 'motivo', 'no_pagada', 'puntos', 0, 'detalle', v_detalle);
  end if;

  for v_linea in
    select ep.id_producto, ep.id_presentacion, ep.cantidad, ep.precio_unitario
    from public.app_dat_extraccion_productos ep
    where ep.id_operacion = p_id_operacion
    order by ep.id
  loop
    -- Una línea sin precio (canje con puntos, regalo, promoción al 100 %) no
    -- genera puntos: solo se acumula sobre dinero realmente pagado.
    if coalesce(v_linea.precio_unitario, 0) <= 0 then
      continue;
    end if;

    select * into v_regla
    from pts.pts_regla r
    where r.activo
      and (r.desde is null or r.desde <= current_timestamp)
      and (r.hasta is null or current_timestamp < r.hasta)
      and r.id_producto = v_linea.id_producto
      and (r.id_presentacion is null or r.id_presentacion = v_linea.id_presentacion)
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
        'id_producto', v_linea.id_producto,
        'id_presentacion', v_linea.id_presentacion,
        'cantidad', v_linea.cantidad,
        'id_regla', v_regla.id,
        'puntos', v_pts
      );
    end if;
  end loop;

  if v_cfg.max_puntos_por_venta >= 0 and v_total > v_cfg.max_puntos_por_venta then
    v_total := v_cfg.max_puntos_por_venta;
    v_detalle := v_detalle || jsonb_build_object('tope_aplicado', v_cfg.max_puntos_por_venta);
  end if;

  return jsonb_build_object('ok', true, 'puntos', v_total, 'detalle', v_detalle);
end;
$function$;

-- ══ 2. CREAR LA INTENCIÓN DE CANJE (cliente) ═════════════════════════════════

create or replace function pts.fn_crear_canje(
  p_id_producto     bigint,
  p_id_presentacion bigint,
  p_cantidad        numeric default 1
)
returns jsonb
language plpgsql
security definer
set search_path to 'pts','public'
as $function$
declare
  v_uid      uuid := auth.uid();
  v_cfg      pts.pts_config;
  v_producto record;
  v_precio   pts.pts_precio;
  v_puntos   integer;
  v_token    uuid;
  v_expira   timestamptz;
  v_cantidad numeric := coalesce(nullif(p_cantidad, 0), 1);
  v_hoy      integer;
begin
  if v_uid is null then
    return jsonb_build_object('ok', false, 'motivo', 'sin_sesion');
  end if;

  select * into v_cfg from pts.pts_config where id = 1;
  if not coalesce(v_cfg.activo, false) then
    return jsonb_build_object('ok', false, 'motivo', 'programa_apagado');
  end if;

  select id, id_tienda, denominacion
    into v_producto
  from public.app_dat_producto
  where id = p_id_producto and deleted_at is null;

  if not found then
    return jsonb_build_object('ok', false, 'motivo', 'producto_no_existe');
  end if;

  -- Precio vigente: gana el de la presentación, si existe.
  select * into v_precio
  from pts.pts_precio pr
  where pr.activo
    and pr.id_producto = p_id_producto
    and (pr.id_presentacion is null or pr.id_presentacion = p_id_presentacion)
    and (pr.desde is null or pr.desde <= current_timestamp)
    and (pr.hasta is null or current_timestamp < pr.hasta)
  order by (pr.id_presentacion is not null) desc, pr.id desc
  limit 1;

  if v_precio.id is null then
    return jsonb_build_object('ok', false, 'motivo', 'sin_precio');
  end if;

  v_puntos := ceil(v_precio.puntos_requeridos * v_cantidad)::integer;

  -- Tope diario por cliente y producto, si está configurado.
  if v_precio.max_por_cliente_dia is not null then
    select count(*) into v_hoy
    from pts.pts_canje c
    where c.uuid_usuario = v_uid
      and c.id_producto = p_id_producto
      and c.estado in ('creado', 'confirmado')
      and c.created_at >= date_trunc('day', current_timestamp);

    if v_hoy >= v_precio.max_por_cliente_dia then
      return jsonb_build_object('ok', false, 'motivo', 'tope_diario',
                                'maximo', v_precio.max_por_cliente_dia);
    end if;
  end if;

  -- Se comprueba el saldo ANTES de dar el código: el cliente no debe llegar al
  -- mostrador con un QR que el servidor va a rechazar.
  if pts.fn_saldo(v_uid) < v_puntos then
    return jsonb_build_object('ok', false, 'motivo', 'saldo_insuficiente',
                              'saldo', pts.fn_saldo(v_uid), 'puntos', v_puntos);
  end if;

  v_expira := current_timestamp + make_interval(secs => v_cfg.canje_token_segundos);

  insert into pts.pts_canje
    (uuid_usuario, id_tienda, id_producto, id_presentacion, cantidad, puntos,
     estado, expira_en)
  values
    (v_uid, v_producto.id_tienda, p_id_producto, p_id_presentacion, v_cantidad,
     v_puntos, 'creado', v_expira)
  returning token into v_token;

  return jsonb_build_object(
    'ok', true,
    'token', v_token,
    'puntos', v_puntos,
    'cantidad', v_cantidad,
    'producto', v_producto.denominacion,
    'expira_en', v_expira
  );
exception when others then
  return jsonb_build_object('ok', false, 'motivo', sqlerrm, 'sqlstate', sqlstate);
end;
$function$;

revoke all on function pts.fn_crear_canje(bigint, bigint, numeric) from public, anon;
grant execute on function pts.fn_crear_canje(bigint, bigint, numeric) to authenticated, service_role;

-- ══ 3. CONFIRMAR EL CANJE (vendedor) ═════════════════════════════════════════

create or replace function pts.fn_confirmar_canje(
  p_token  uuid,
  p_id_tpv bigint
)
returns jsonb
language plpgsql
security definer
set search_path to 'pts','public'
as $function$
declare
  v_canje    pts.pts_canje;
  v_cfg      pts.pts_config;
  v_venta    jsonb;
  v_saldo    integer;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'motivo', 'sin_sesion');
  end if;

  select * into v_canje from pts.pts_canje where token = p_token for update;

  if v_canje.token is null then
    return jsonb_build_object('ok', false, 'motivo', 'canje_no_existe');
  end if;

  -- Reintento tras una respuesta perdida: se devuelve lo ya hecho.
  if v_canje.estado = 'confirmado' then
    return jsonb_build_object(
      'ok', true, 'ya_confirmado', true,
      'id_operacion', v_canje.id_operacion_resultado,
      'puntos', v_canje.puntos
    );
  end if;

  if v_canje.estado <> 'creado' then
    return jsonb_build_object('ok', false, 'motivo', 'canje_' || v_canje.estado);
  end if;

  if v_canje.expira_en <= current_timestamp then
    update pts.pts_canje set estado = 'expirado' where token = p_token;
    return jsonb_build_object('ok', false, 'motivo', 'canje_expirado');
  end if;

  if p_id_tpv is null then
    return jsonb_build_object('ok', false, 'motivo', 'falta_tpv');
  end if;

  -- El vendedor solo puede canjear en su tienda; el superadmin, en cualquiera.
  if not public.fn_is_superadmin_full_access() then
    perform public.check_user_has_access_to_tienda(v_canje.id_tienda);
  end if;

  select * into v_cfg from pts.pts_config where id = 1;

  v_saldo := pts.fn_saldo(v_canje.uuid_usuario);
  if v_saldo < v_canje.puntos then
    return jsonb_build_object('ok', false, 'motivo', 'saldo_insuficiente',
                              'saldo', v_saldo, 'puntos', v_canje.puntos);
  end if;

  begin
    -- 1) Débito de puntos. La clave de idempotencia es el token: reintentar no
    --    puede cobrar dos veces.
    insert into pts.pts_movimiento
      (uuid_usuario, puntos, tipo, origen, origen_id, id_tienda,
       valor_punto_usd, idempotency_key, created_by)
    values
      (v_canje.uuid_usuario, -v_canje.puntos, 'canje', 'ventiq_venta',
       p_token::text, v_canje.id_tienda,
       v_cfg.valor_punto_usd, 'canje:' || p_token::text, auth.uid())
    on conflict (idempotency_key) do nothing;

    -- 2) Venta real con precio 0: descuenta stock y queda en el turno del TPV.
    --    `p_uuid` debe ser un usuario REAL: `app_dat_operaciones.uuid` tiene FK
    --    a `auth.users`. Se usa quien confirma (el vendedor), igual que hace la
    --    venta normal del TPV.
    --    Los demás casts son obligatorios: con literales `null` o `2` pelados,
    --    PostgreSQL no resuelve la firma (`unknown` / `integer` no encajan con
    --    `text` / `smallint`) y la llamada falla en runtime.
    v_venta := public.fn_registrar_venta_v3(
      p_id_tpv        := p_id_tpv,
      p_uuid          := auth.uid(),
      p_productos     := jsonb_build_array(jsonb_build_object(
                           'id_producto', v_canje.id_producto,
                           'id_presentacion', v_canje.id_presentacion,
                           'cantidad', v_canje.cantidad,
                           'precio_unitario', 0
                         )),
      p_codigo_promocion := null::text,
      p_denominacion  := 'Canje de puntos'::text,
      p_observaciones := ('Canje de puntos ' || p_token::text ||
                          ' (' || v_canje.puntos || ' puntos)')::text,
      p_estado_inicial := 2::smallint,   -- Completada: se cobró y se entregó aquí
      p_id_cliente    := null::bigint
    );

    if coalesce(v_venta->>'status', '') <> 'success' then
      -- Fuerza el rollback del débito y devuelve un motivo legible.
      raise exception 'VENTA_FALLIDA: %', coalesce(v_venta->>'message', 'sin detalle');
    end if;

    update pts.pts_canje
       set estado = 'confirmado',
           id_operacion_resultado = (v_venta->>'id_operacion')::bigint
     where token = p_token;
  exception when others then
    -- El bloque se deshace entero: ni puntos cobrados ni venta a medias.
    return jsonb_build_object('ok', false, 'motivo', sqlerrm);
  end;

  return jsonb_build_object(
    'ok', true,
    'id_operacion', (v_venta->>'id_operacion')::bigint,
    'puntos', v_canje.puntos,
    'saldo', pts.fn_saldo(v_canje.uuid_usuario),
    'producto', (select denominacion from public.app_dat_producto where id = v_canje.id_producto)
  );
end;
$function$;

revoke all on function pts.fn_confirmar_canje(uuid, bigint) from public, anon;
grant execute on function pts.fn_confirmar_canje(uuid, bigint) to authenticated, service_role;

-- ══ 4. ANULAR (el propio cliente) ════════════════════════════════════════════

create or replace function pts.fn_anular_canje(p_token uuid)
returns jsonb
language plpgsql
security definer
set search_path to 'pts','public'
as $function$
declare
  v_canje pts.pts_canje;
begin
  select * into v_canje from pts.pts_canje where token = p_token for update;

  if v_canje.token is null then
    return jsonb_build_object('ok', false, 'motivo', 'canje_no_existe');
  end if;

  if v_canje.uuid_usuario <> auth.uid() then
    return jsonb_build_object('ok', false, 'motivo', 'no_es_tuyo');
  end if;

  if v_canje.estado <> 'creado' then
    return jsonb_build_object('ok', false, 'motivo', 'canje_' || v_canje.estado);
  end if;

  update pts.pts_canje set estado = 'anulado' where token = p_token;
  return jsonb_build_object('ok', true);
end;
$function$;

revoke all on function pts.fn_anular_canje(uuid) from public, anon;
grant execute on function pts.fn_anular_canje(uuid) to authenticated, service_role;

-- ══ 5. FACHADAS PÚBLICAS (PostgREST no expone `pts`) ═════════════════════════

create or replace function public.fn_pts_crear_canje(
  p_id_producto bigint,
  p_id_presentacion bigint,
  p_cantidad numeric
)
returns jsonb
language sql
volatile
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_crear_canje(p_id_producto, p_id_presentacion, p_cantidad);
$function$;

create or replace function public.fn_pts_confirmar_canje(p_token uuid, p_id_tpv bigint)
returns jsonb
language sql
volatile
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_confirmar_canje(p_token, p_id_tpv);
$function$;

create or replace function public.fn_pts_anular_canje(p_token uuid)
returns jsonb
language sql
volatile
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_anular_canje(p_token);
$function$;

do $grants$
declare
  v_fn text;
begin
  foreach v_fn in array array[
    'public.fn_pts_crear_canje(bigint, bigint, numeric)',
    'public.fn_pts_confirmar_canje(uuid, bigint)',
    'public.fn_pts_anular_canje(uuid)'
  ]
  loop
    execute format('revoke all on function %s from public, anon', v_fn);
    execute format('grant execute on function %s to authenticated, service_role', v_fn);
  end loop;
end
$grants$;

notify pgrst, 'reload schema';
