-- ════════════════════════════════════════════════════════════════════════════
-- PUNTOS GLOBALES — 05 VENCIMIENTOS Y CRON
-- ════════════════════════════════════════════════════════════════════════════
--
-- QUÉ HACE
--   Asienta la caducidad de los lotes vencidos: por cada acumulación que pasó
--   su `vence_en` y aún no está liquidada, inserta un movimiento negativo de
--   tipo 'vencimiento' y marca el lote.
--
-- POR QUÉ NO BASTA CON `fn_saldo`
--   `fn_saldo` YA excluye los lotes vencidos sin asentar, así que el saldo del
--   cliente es correcto sin ejecutar esto nunca. Pero el pasivo contable
--   (`fn_pasivo` → `vencidos`) necesita la fila del asiento. Sin asiento, no
--   hay cifra que cuadrar en el cierre.
--
-- IDEMPOTENCIA
--   `idempotency_key = 'venc:<id_lote>'` es único. Ejecutar la función dos
--   veces, o dos veces en paralelo, no duplica el vencimiento.
--
-- REVERSIBILIDAD
--   drop function if exists pts.fn_procesar_vencimientos();
--   select cron.unschedule('pts_vencimientos');
--   -- y borrar los movimientos con tipo='vencimiento' si se quiere deshacer
--   -- el asiento (no hace falta: el saldo ya los excluía antes).
-- ════════════════════════════════════════════════════════════════════════════

create or replace function pts.fn_procesar_vencimientos()
returns jsonb
language plpgsql
security definer
set search_path to 'pts','public'
as $function$
declare
  v_lote   record;
  v_lotes  integer := 0;
  v_puntos integer := 0;
begin
  if not public.fn_is_superadmin_full_access() then
    return jsonb_build_object('ok', false, 'motivo', 'solo_superadmin');
  end if;

  for v_lote in
    select m.id, m.uuid_usuario, m.puntos, m.id_tienda, m.valor_punto_usd,
           m.moneda, m.monto
    from pts.pts_movimiento m
    where m.tipo = 'acumulacion'
      and m.liquidado = false
      and m.vence_en is not null
      and m.vence_en <= current_timestamp
    order by m.vence_en
    for update skip locked
  loop
    -- El asiento de vencimiento copia el valor CONGELADO del lote. Si se
    -- dejara nulo, el pasivo en USD restaría 0 y el vencimiento aparecería
    -- como valor perdido en vez de valor que ya no se debe.
    insert into pts.pts_movimiento
      (uuid_usuario, puntos, tipo, origen, origen_id, id_tienda,
       valor_punto_usd, moneda, monto,
       id_padre, idempotency_key, created_by)
    values
      (v_lote.uuid_usuario, -v_lote.puntos, 'vencimiento', 'admin',
       'venc:' || v_lote.id, v_lote.id_tienda,
       v_lote.valor_punto_usd, v_lote.moneda, v_lote.monto,
       v_lote.id, 'venc:' || v_lote.id, auth.uid())
    on conflict (idempotency_key) do nothing;

    update pts.pts_movimiento
       set liquidado = true
     where id = v_lote.id;

    v_lotes  := v_lotes + 1;
    v_puntos := v_puntos + v_lote.puntos;
  end loop;

  return jsonb_build_object('ok', true, 'lotes', v_lotes, 'puntos_vencidos', v_puntos);
exception when others then
  return jsonb_build_object('ok', false, 'motivo', sqlerrm, 'sqlstate', sqlstate);
end;
$function$;

revoke all on function pts.fn_procesar_vencimientos() from public, anon;
grant execute on function pts.fn_procesar_vencimientos() to authenticated, service_role;

-- ── Cron diario ────────────────────────────────────────────────────────────
-- 03:00 hora del servidor. Se re-programa si ya existía, para no acumular
-- jobs duplicados al re-aplicar la migración. Si `pg_cron` no está, avisa y
-- sigue: el programa funciona sin cron (el saldo ya excluye lo vencido).

do $cron$
declare
  v_job bigint;
begin
  if not exists (select 1 from pg_extension where extname = 'pg_cron') then
    raise notice 'pg_cron no instalado: los vencimientos se asentarán solo al ejecutar fn_procesar_vencimientos a mano.';
    return;
  end if;

  begin
    select jobid into v_job from cron.job where jobname = 'pts_vencimientos';
    if v_job is not null then
      perform cron.unschedule(v_job);
    end if;

    perform cron.schedule(
      'pts_vencimientos',
      '0 3 * * *',
      'select pts.fn_procesar_vencimientos();'
    );
  exception when others then
    raise notice 'No se pudo programar pts_vencimientos: %', sqlerrm;
  end;
end
$cron$;

notify pgrst, 'reload schema';
