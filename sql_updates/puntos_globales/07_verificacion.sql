-- ════════════════════════════════════════════════════════════════════════════
-- PUNTOS GLOBALES — 07 VERIFICACIÓN (SOLO LECTURA)
-- ════════════════════════════════════════════════════════════════════════════
--
-- Se puede ejecutar las veces que haga falta: no escribe nada.
-- Cada bloque lleva en un comentario el resultado esperado.
-- ════════════════════════════════════════════════════════════════════════════

-- ── 1. Objetos creados ─────────────────────────────────────────────────────
-- Esperado: 7 tablas, 7 políticas, todas con RLS activo.
select c.relname as tabla, c.relrowsecurity as rls_activo,
       (select count(*) from pg_policy p where p.polrelid = c.oid) as politicas
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'pts' and c.relkind = 'r'
order by c.relname;

-- Esperado: 1 sola fila, con los valores por defecto del programa.
select id, activo, valor_punto_usd, vigencia_dias, max_puntos_por_venta,
       reclamo_vigencia_horas, canje_token_segundos
from pts.pts_config;

-- ── 2. Índices de idempotencia ─────────────────────────────────────────────
-- Esperado: los 5. Los tres `uidx` son los que impiden duplicar premios.
select indexname from pg_indexes
where schemaname = 'pts'
  and indexname in (
    'pts_movimiento_idem_uidx',
    'pts_movimiento_origen_uidx',
    'pts_reclamo_operacion_uidx',
    'pts_regla_unica_activa_uidx',
    'pts_precio_unico_activo_uidx'
  )
order by indexname;

-- ── 3. Permisos (la trampa de Supabase) ────────────────────────────────────
-- Esperado: leer = true, insertar/actualizar/borrar = false.
-- Si insertar sale true, hay un GRANT por privilegios por defecto que se coló:
-- cualquier cliente podría escribir puntos a mano.
select has_table_privilege('authenticated', 'pts.pts_movimiento', 'SELECT') as puede_leer,
       has_table_privilege('authenticated', 'pts.pts_movimiento', 'INSERT') as puede_insertar,
       has_table_privilege('authenticated', 'pts.pts_movimiento', 'UPDATE') as puede_actualizar,
       has_table_privilege('authenticated', 'pts.pts_movimiento', 'DELETE') as puede_borrar,
       has_table_privilege('anon', 'pts.pts_movimiento', 'SELECT') as anon_puede_leer;

-- Esperado: las de usuario true; las internas (`_acreditar_reclamo`,
-- `_puntos_de_venta`, `_venta_info`) false. Si `_acreditar_reclamo` saliera
-- true, un cliente podría acreditarse puntos de una venta sin reclamarla.
select p.proname,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') as authenticated_puede,
       has_function_privilege('anon', p.oid, 'EXECUTE') as anon_puede
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'pts'
order by p.proname;

-- ── 4. Cron de vencimientos ────────────────────────────────────────────────
-- Esperado: 1 fila, activa, `0 3 * * *`.
select jobname, schedule, active from cron.job where jobname = 'pts_vencimientos';

-- ── 5. Coherencia del libro ────────────────────────────────────────────────
-- Esperado (con la base recién migrada): todo a 0 y `{}`.
select pts.fn_pasivo(null);

-- Esperado: ninguna fila. Un asiento de vencimiento cuyo lote no existe, o dos
-- movimientos con la misma clave de idempotencia, serían corrupción.
select count(*) as vencimientos_huerfanos
from pts.pts_movimiento v
where v.tipo = 'vencimiento'
  and not exists (select 1 from pts.pts_movimiento l where l.id = v.id_padre);

select idempotency_key, count(*) as repes
from pts.pts_movimiento
group by idempotency_key
having count(*) > 1;

-- ── 7. Paridad Flow ↔ libro global (fase 7) ────────────────────────────────
-- Esperado: las tres columnas en `true`. Si `coinciden` es false, Flow y la
-- billetera están contando cosas distintas: hay que revisar 06_migracion_flow.
select pts.fn_saldo('00000000-0000-0000-0000-000000000000') =
       flow.fn_saldo_puntos('00000000-0000-0000-0000-000000000000') as coinciden,
       (to_regprocedure('public.fn_flow_mi_fidelidad()') is not null) as fachada_existe,
       not exists (
         select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'flow' and p.proname = '_acreditar_puntos_agenda'
           and pg_get_functiondef(p.oid) like '%insert into flow.puntos_movimiento%'
       ) as flow_ya_no_escribe_en_su_libro;

-- Esperado: 0 filas. Nadie debería tener permiso de INSERT en el libro viejo
-- (solo el dueño, que es quien ejecuta las funciones definer).
select grantee, privilege_type
from information_schema.role_table_grants
where table_schema = 'flow' and table_name = 'puntos_movimiento'
  and privilege_type in ('INSERT', 'UPDATE', 'DELETE')
  and grantee in ('authenticated', 'anon');

--
-- 6.a Reclamo completo con el flujo offline: escaneo → registro → acreditado.
--     Sustituye <ID_VENTA> por una operación de tipo venta, pagada y con líneas
--     en `app_dat_extraccion_productos`.
--
-- begin;
-- create temp table t (paso int, r jsonb) on commit drop;
--
-- insert into pts.pts_regla (id_tienda, id_producto, puntos_por_unidad)
-- select o.id_tienda, ep.id_producto, 0.2
-- from public.app_dat_extraccion_productos ep
-- join public.app_dat_operaciones o on o.id = ep.id_operacion
-- where ep.id_operacion = <ID_VENTA> limit 1;
--
-- select set_config('request.jwt.claims', '{"sub":"<UUID_CLIENTE>"}', true);
-- insert into t select 1, pts.fn_reclamar('PTS1:<TOKEN>');            -- pendiente
--
-- select set_config('request.jwt.claims', '{"sub":"<UUID_SUPERADMIN>"}', true);
-- insert into t select 2, pts.fn_registrar_reclamo('<TOKEN>', <ID_VENTA>); -- acreditado
--
-- select set_config('request.jwt.claims', '{"sub":"<UUID_CLIENTE>"}', true);
-- insert into t select 3, pts.fn_reclamar('PTS1:<TOKEN>');            -- ya_estaba
-- insert into t select 4, pts.fn_reclamar('PTS1:<TOKEN>');            -- saldo igual
--
-- select jsonb_agg(jsonb_build_object('paso', paso, 'r', r)) from t;
-- select count(*) as movimientos_creados from pts.pts_movimiento;      -- 1
-- rollback;
--
-- 6.b Un cambio de tasa no revaloriza lo emitido.
--
-- begin;
-- insert into pts.pts_movimiento (uuid_usuario, puntos, tipo, origen, origen_id,
--   valor_punto_usd, idempotency_key)
-- values ('<UUID_CLIENTE>', 100, 'acumulacion', 'admin', 'x', 0.2, 'prueba-tasa');
-- update pts.pts_config set valor_punto_usd = 5 where id = 1;
-- select valor_punto_usd from pts.pts_movimiento where idempotency_key = 'prueba-tasa'; -- 0.20
-- select pts.fn_mi_wallet();  -- saldo_usd sigue a 20, no a 500
-- rollback;
