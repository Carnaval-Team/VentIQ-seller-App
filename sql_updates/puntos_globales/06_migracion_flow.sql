-- ════════════════════════════════════════════════════════════════════════════
-- PUNTOS GLOBALES — 06 UNIFICAR EL LIBRO DE FLOW
-- ════════════════════════════════════════════════════════════════════════════
--
-- QUÉ HACE
--   1. `flow.fn_saldo_puntos` delega en `pts.fn_saldo`: un solo saldo.
--   2. `flow._acreditar_puntos_agenda` (el trigger de reservas completadas)
--      escribe en `pts.pts_movimiento`, no en el libro viejo. Completa una
--      reserva en Flow = puntos globales.
--   3. `flow.cliente_mi_fidelidad` lee el libro global (saldo y movimientos) y
--      conserva su forma para no romper a los clientes que ya la consumen.
--   4. Publica `public.fn_flow_mi_fidelidad()`: PostgREST no expone `flow`, así
--      que sin esta fachada el cliente de Flow nunca podría llamarla.
--   5. Marca `flow.puntos_movimiento` como DEPRECADO (solo lectura) y deja de
--      escribir en él.
--
-- ESTADO AL APLICAR (main, 2026-12-01)
--   flow.puntos_movimiento = 0 filas · flow.agenda = 0 · flow.regla_fidelidad = 0
--   No hay datos que migrar; si en otro entorno los hubiera, el bloque 1.b los
--   copia conservando puntos, caducidad y fecha.
--
-- DOBLE INTERRUPTOR
--   Se respetan los dos: `flow.fidelidad_config.activa` (el programa de Flow) y
--   `pts.pts_config.activo` (el programa global). Si cualquiera está apagado, no
--   se acredita. Apagar PAUSA, nunca borra.
--
-- REVERSIBILIDAD
--   Los cuerpos originales están en
--   `inventtia_flow/docs/flow_schema/migraciones/31_fidelidad.sql` y
--   `33_config_fidelidad.sql`. Para volver atrás, re-pegar:
--     flow._acreditar_puntos_agenda(integer)
--     flow.fn_saldo_puntos(uuid)
--     flow.cliente_mi_fidelidad()
--   y `drop function public.fn_flow_mi_fidelidad();`.
--   Las filas copiadas a `pts` con origen='migracion_flow' se pueden borrar:
--     delete from pts.pts_movimiento where origen = 'migracion_flow';
-- ════════════════════════════════════════════════════════════════════════════

-- ── Comprobación previa ─────────────────────────────────────────────────────
do $pre$
begin
  if to_regclass('flow.puntos_movimiento') is null
     or to_regclass('pts.pts_movimiento') is null then
    raise exception 'Faltan flow.puntos_movimiento o pts.pts_movimiento. Aplica primero 31_fidelidad y 01_nucleo.';
  end if;

  if to_regprocedure('pts.fn_saldo(uuid)') is null then
    raise exception 'Falta pts.fn_saldo(uuid). Aplica 01_nucleo antes que 06.';
  end if;
end
$pre$;

-- ══ 1. COPIAR LO QUE HAYA (idempotente) ═════════════════════════════════════
--
-- En main está vacío; en otro entorno puede haber historial. Se copia tal cual,
-- conservando el valor del punto que tenía el sistema en ese momento (el del
-- lote original no existe, así que se usa el de la configuración global actual).

insert into pts.pts_movimiento
  (uuid_usuario, puntos, tipo, origen, origen_id, id_tienda, id_entidad,
   moneda, monto, valor_punto_usd, vence_en, liquidado,
   idempotency_key, created_by, created_at)
select m.uuid_usuario,
       m.puntos,
       m.tipo,
       'migracion_flow',
       coalesce(m.id_agenda::text, 'flow:' || m.id::text),
       null,
       m.id_entidad,
       m.moneda,
       m.monto,
       (select valor_punto_usd from pts.pts_config where id = 1),
       m.vence_en,
       m.liquidado,
       'flow:' || m.id::text,
       m.created_by,
       m.created_at
from flow.puntos_movimiento m
where m.puntos <> 0
on conflict (idempotency_key) do nothing;

-- ══ 2. SALDO: UNA SOLA VERDAD ═══════════════════════════════════════════════

create or replace function flow.fn_saldo_puntos(p_uuid_usuario uuid)
returns integer
language sql
stable
security invoker
set search_path to 'flow','pts','public'
as $function$
  select pts.fn_saldo(p_uuid_usuario);
$function$;

revoke all on function flow.fn_saldo_puntos(uuid) from public, anon;
grant execute on function flow.fn_saldo_puntos(uuid) to authenticated, service_role;

-- ══ 3. ACREDITACIÓN DE RESERVAS → LIBRO GLOBAL ══════════════════════════════
--
-- Se conserva la lógica de reglas de Flow (regla por entidad/moneda) porque es
-- lo que el administrador de la entidad configura en `flow.regla_fidelidad`.
-- Lo que cambia es DÓNDE se asienta: `pts`.

create or replace function flow._acreditar_puntos_agenda(p_id_agenda integer)
returns jsonb
language plpgsql
security definer
set search_path to 'flow','pts','public'
as $function$
declare
  v_id_agenda integer;
  v_uuid      uuid;
  v_precio    numeric;
  v_moneda    varchar;
  v_entidad   integer;
  v_regla     record;
  v_cfg_pts   pts.pts_config;
  v_puntos    integer;
  v_vence     timestamptz;
  v_filas     integer;
begin
  -- Interruptores: el de Flow y el global. Cualquiera apagado = no se acredita.
  if not coalesce((select activa from flow.fidelidad_config where id = 1), true) then
    return jsonb_build_object('ok', true, 'ya_acreditado', false, 'puntos', 0,
                              'motivo', 'La fidelidad de Flow esta desactivada');
  end if;

  select * into v_cfg_pts from pts.pts_config where id = 1;
  if v_cfg_pts.id is null or not v_cfg_pts.activo then
    return jsonb_build_object('ok', true, 'ya_acreditado', false, 'puntos', 0,
                              'motivo', 'El programa global de puntos esta desactivado');
  end if;

  select a.id, a.uuid_usuario, a.precio_total, a.moneda, l.id_entidad
    into v_id_agenda, v_uuid, v_precio, v_moneda, v_entidad
  from flow.agenda a
  join flow.local_servicio ls on ls.id = a.id_local_servicio
  join flow.app_dat_locales l on l.id = ls.id_local
  where a.id = p_id_agenda;

  if v_id_agenda is null then
    return jsonb_build_object('ok', false, 'error', 'La reserva no existe');
  end if;

  -- Ya acreditada: el índice único de `pts` también lo impediría.
  if exists (
    select 1 from pts.pts_movimiento m
    where m.origen = 'flow_reserva'
      and m.origen_id = p_id_agenda::text
      and m.tipo = 'acumulacion'
  ) then
    return jsonb_build_object('ok', true, 'ya_acreditado', true, 'puntos', 0);
  end if;

  if coalesce(v_precio, 0) <= 0 then
    return jsonb_build_object('ok', true, 'ya_acreditado', false, 'puntos', 0,
                              'motivo', 'La reserva no tiene importe');
  end if;

  select * into v_regla
  from flow._resolver_regla_fidelidad(v_entidad, v_moneda);

  if v_regla.id_regla is null then
    return jsonb_build_object('ok', true, 'ya_acreditado', false, 'puntos', 0,
                              'motivo', 'No hay regla de fidelidad vigente');
  end if;

  v_puntos := floor(v_precio / v_regla.monto_base * v_regla.puntos_por_monto)::integer;

  if v_puntos <= 0 then
    return jsonb_build_object('ok', true, 'ya_acreditado', false, 'puntos', 0,
                              'motivo', 'El importe no alcanza el minimo de la regla');
  end if;

  -- Caducidad: la de la regla de Flow; si no la fija, la del programa global.
  v_vence := case
    when v_regla.vigencia_dias is not null
      then current_timestamp + make_interval(days => v_regla.vigencia_dias)
    when v_cfg_pts.vigencia_dias is not null
      then current_timestamp + make_interval(days => v_cfg_pts.vigencia_dias)
    else null
  end;

  insert into pts.pts_movimiento
    (uuid_usuario, puntos, tipo, origen, origen_id, id_entidad,
     moneda, monto, valor_punto_usd, vence_en, idempotency_key, created_by)
  values
    (v_uuid, v_puntos, 'acumulacion', 'flow_reserva', p_id_agenda::text, v_entidad,
     v_moneda, v_precio, v_cfg_pts.valor_punto_usd, v_vence,
     'agenda:' || p_id_agenda::text, v_uuid)
  on conflict (idempotency_key) do nothing;

  get diagnostics v_filas = row_count;

  return jsonb_build_object(
    'ok', true,
    'ya_acreditado', v_filas = 0,
    'puntos', case when v_filas = 0 then 0 else v_puntos end,
    'saldo', pts.fn_saldo(v_uuid),
    'vence_en', v_vence
  );
exception when others then
  -- Un fallo de puntos nunca puede tumbar la reserva.
  return jsonb_build_object('ok', false, 'error', sqlerrm, 'sqlstate', sqlstate);
end;
$function$;

revoke all on function flow._acreditar_puntos_agenda(integer) from public, anon, authenticated;
grant execute on function flow._acreditar_puntos_agenda(integer) to service_role;

-- ══ 4. LECTURA PARA EL CLIENTE (misma forma, libro global) ══════════════════

create or replace function flow.cliente_mi_fidelidad()
returns jsonb
language sql
stable
security invoker
set search_path to 'flow','pts','public'
as $function$
  with yo as (select auth.uid() as u)
  select jsonb_build_object(
    'con_sesion', (select u from yo) is not null,
    'saldo', pts.fn_saldo((select u from yo)),
    'activa', coalesce((select activa from flow.fidelidad_config where id = 1), true)
              and coalesce((select activo from pts.pts_config where id = 1), true),
    'regla', (
      select jsonb_build_object(
               'puntos_por_monto', r.puntos_por_monto,
               'monto_base',       r.monto_base,
               'vigencia_dias',    r.vigencia_dias,
               'moneda',           r.moneda
             )
      from flow.regla_fidelidad r
      where r.activo
        and r.id_entidad is null
        and (r.desde is null or r.desde <= current_timestamp)
        and (r.hasta is null or current_timestamp < r.hasta)
      order by r.id
      limit 1
    ),
    'beneficio', (
      select jsonb_build_object(
               'id',           b.id,
               'titulo',       b.titulo,
               'descripcion',  b.descripcion,
               'tipo',         b.tipo,
               'valor',        b.valor,
               'moneda',       b.moneda,
               'monto_minimo', b.monto_minimo
             )
      from flow.beneficio_bienvenida b
      where b.activo
        and b.id_entidad is null
        and (b.desde is null or b.desde <= current_timestamp)
        and (b.hasta is null or current_timestamp < b.hasta)
        and not exists (
          select 1 from flow.beneficio_canje c
          where c.uuid_usuario = (select u from yo)
        )
      order by b.id
      limit 1
    ),
    'ya_canjeo', exists (
      select 1 from flow.beneficio_canje c where c.uuid_usuario = (select u from yo)
    ),
    'movimientos', coalesce((
      select jsonb_agg(x order by x.created_at desc)
      from (
        select m.id, m.puntos, m.tipo,
               case m.origen
                 when 'ventiq_venta'   then 'Compra en tienda'
                 when 'flow_reserva'   then 'Reserva completada'
                 when 'muevete_viaje'  then 'Viaje'
                 when 'migracion_flow' then 'Puntos anteriores'
                 when 'admin'          then 'Ajuste'
                 else m.origen
               end as motivo,
               m.moneda, m.monto, m.vence_en, m.created_at,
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

revoke all on function flow.cliente_mi_fidelidad() from public, anon;
grant execute on function flow.cliente_mi_fidelidad() to authenticated, service_role;

-- ══ 5. FACHADA PÚBLICA (PostgREST no expone `flow`) ═════════════════════════

create or replace function public.fn_flow_mi_fidelidad()
returns jsonb
language sql
stable
security invoker
set search_path to 'flow','pts','public'
as $function$
  select flow.cliente_mi_fidelidad();
$function$;

revoke all on function public.fn_flow_mi_fidelidad() from public, anon;
grant execute on function public.fn_flow_mi_fidelidad() to authenticated, service_role;

-- ══ 6. DEPRECAR EL LIBRO VIEJO ══════════════════════════════════════════════
--
-- Ya nadie escribe aquí: la acreditación va a `pts`. Se deja en solo lectura
-- para auditoría y para que un cliente viejo no pueda insertar a mano.

revoke insert, update, delete on flow.puntos_movimiento from authenticated, anon;
grant select on flow.puntos_movimiento to authenticated;

comment on table flow.puntos_movimiento is
  'DEPRECADO 2026-12: el libro vivo es pts.pts_movimiento. Solo lectura, conservado para auditoría.';
comment on table flow.regla_fidelidad is
  'Reglas de acumulación de Flow (por entidad/moneda). Se resuelven para escribir en pts.pts_movimiento.';

notify pgrst, 'reload schema';
