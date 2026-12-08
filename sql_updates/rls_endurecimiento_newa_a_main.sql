-- ============================================================================
-- RLS: cierre de exposición y rendimiento — probado en newa, listo para main
-- ============================================================================
-- Origen: docs/planes/rls-endurecimiento-y-rendimiento.md
-- Probado en newa (qhprswhhfasrikhawjoz) el 2026-12-04, fases 1–5 completas.
--
-- CÓMO SE APLICÓ EN NEWA (evidencia):
--   * anon sin INSERT/UPDATE/DELETE en ningún public; lectura denegada.
--   * 0 tablas de public sin RLS (261 tablas).
--   * 0 policies con rol PUBLIC.
--   * 6 tablas con id_tienda denormalizado y policy O(1) verificada con
--     EXPLAIN como `authenticated`: InitPlan + Index Only Scan, 7 ms.
--   * 0 índices duplicados.
--
-- ESTE SCRIPT ES PARA `main`, que tiene volúmenes muy distintos:
--   app_dat_inventario_productos 486.862 · app_dat_estado_operacion 336.095
--   app_dat_extraccion_productos 260.269 · app_dat_operacion_venta 140.976
--   app_dat_pago_venta 138.892    · app_dat_clientes 107.195
--
-- ⚠️ EJECUTAR EN VENTANA DE BAJA ACTIVIDAD, BLOQUE POR BLOQUE, en el SQL Editor.
-- ⚠️ Los bloques con BEGIN/COMMIT: si algo falla, ejecutar ROLLBACK antes de
--    seguir (dejar la transacción abierta mantiene triggers desactivados).
-- ⚠️ Los CREATE INDEX CONCURRENTLY van solos, fuera de transacción.
-- ============================================================================


-- ============================================================================
-- BLOQUE 0 — Preflight (solo lectura)
-- ============================================================================
do $preflight$
begin
  if not exists (select 1 from pg_extension where extname='pg_trgm') then
    raise exception 'Falta pg_trgm';
  end if;
  if to_regprocedure('public.fn_config_tiendas_legibles()') is null then
    raise exception 'Falta fn_config_tiendas_legibles(); aplicar fix_rls_operaciones_por_tienda.sql primero';
  end if;
  if to_regprocedure('public.fn_config_tienda_puede_escribir(bigint)') is null then
    raise exception 'Falta fn_config_tienda_puede_escribir(bigint)';
  end if;
end $preflight$;


-- ============================================================================
-- BLOQUE 1 — Cortar escritura a anon (fase 1)
-- ============================================================================
revoke insert, update, delete on all tables in schema public from anon;
revoke create on schema public from anon;
alter default privileges in schema public revoke insert, update, delete on tables from anon;


-- ============================================================================
-- BLOQUE 2 — Denormalizar id_tienda (fase 2)
-- Todo en una transacción: si falla, se revierte el DISABLE TRIGGER.
-- ============================================================================
begin;

alter table public.app_dat_estado_operacion      add column if not exists id_tienda bigint;
alter table public.app_dat_extraccion_productos  add column if not exists id_tienda bigint;
alter table public.app_dat_operacion_venta       add column if not exists id_tienda bigint;
alter table public.app_dat_pago_venta            add column if not exists id_tienda bigint;
alter table public.app_dat_inventario_productos  add column if not exists id_tienda bigint;
alter table public.app_dat_clientes              add column if not exists id_tienda bigint;

-- Desactivar triggers de negocio: solo tocamos la columna nueva, pero los
-- AFTER UPDATE incondicionales podrían disparar efectos (gastos, avisos).
alter table public.app_dat_estado_operacion      disable trigger user;
alter table public.app_dat_extraccion_productos  disable trigger user;
alter table public.app_dat_operacion_venta       disable trigger user;
alter table public.app_dat_pago_venta            disable trigger user;
alter table public.app_dat_inventario_productos  disable trigger user;
alter table public.app_dat_clientes              disable trigger user;

-- Padres antes que hijos. Cada UPDATE es de una sola pasada (segundos).
update public.app_dat_estado_operacion e set id_tienda = o.id_tienda
  from public.app_dat_operaciones o where o.id = e.id_operacion and e.id_tienda is null;

update public.app_dat_extraccion_productos e set id_tienda = o.id_tienda
  from public.app_dat_operaciones o where o.id = e.id_operacion and e.id_tienda is null;

update public.app_dat_operacion_venta v set id_tienda = t.id_tienda
  from public.app_dat_tpv t where t.id = v.id_tpv and v.id_tienda is null;

update public.app_dat_pago_venta p set id_tienda = v.id_tienda
  from public.app_dat_operacion_venta v
 where v.id_operacion = p.id_operacion_venta and p.id_tienda is null;

update public.app_dat_inventario_productos ip set id_tienda = al.id_tienda
  from public.app_dat_layout_almacen la
  join public.app_dat_almacen al on al.id = la.id_almacen
 where la.id = ip.id_ubicacion and ip.id_tienda is null;

-- Clientes: SOLO por la venta única. Prohibido usar
-- app_dat_cliente_cxc.codigo_cliente: casa 215 clientes con una sola fila.
update public.app_dat_clientes c set id_tienda = s.id_tienda
  from (
    select ov.id_cliente, min(t.id_tienda) as id_tienda
      from public.app_dat_operacion_venta ov
      join public.app_dat_tpv t on t.id = ov.id_tpv
     where ov.id_cliente is not null
     group by ov.id_cliente
    having count(distinct t.id_tienda) = 1
  ) s
 where s.id_cliente = c.id and c.id_tienda is null;

alter table public.app_dat_estado_operacion      enable trigger user;
alter table public.app_dat_extraccion_productos  enable trigger user;
alter table public.app_dat_operacion_venta       enable trigger user;
alter table public.app_dat_pago_venta            enable trigger user;
alter table public.app_dat_inventario_productos  enable trigger user;
alter table public.app_dat_clientes              enable trigger user;

-- Residuo esperado (main): inventario 5.731 · clientes 6.681. Cualquier otro
-- número indica un join mal hecho.
commit;

-- Verificación del backfill
select 'estado_operacion' t, count(*) filter (where id_tienda is null) sin_tienda, count(*) total from public.app_dat_estado_operacion
union all select 'extraccion', count(*) filter (where id_tienda is null), count(*) from public.app_dat_extraccion_productos
union all select 'operacion_venta', count(*) filter (where id_tienda is null), count(*) from public.app_dat_operacion_venta
union all select 'pago_venta', count(*) filter (where id_tienda is null), count(*) from public.app_dat_pago_venta
union all select 'inventario', count(*) filter (where id_tienda is null), count(*) from public.app_dat_inventario_productos
union all select 'clientes', count(*) filter (where id_tienda is null), count(*) from public.app_dat_clientes;


-- ============================================================================
-- BLOQUE 3 — Índices (CONCURRENTLY: una sentencia por ejecución)
-- ============================================================================
create index concurrently if not exists idx_estado_operacion_tienda on public.app_dat_estado_operacion (id_tienda);
create index concurrently if not exists idx_extraccion_tienda       on public.app_dat_extraccion_productos (id_tienda);
create index concurrently if not exists idx_operacion_venta_tienda  on public.app_dat_operacion_venta (id_tienda);
create index concurrently if not exists idx_pago_venta_tienda       on public.app_dat_pago_venta (id_tienda);
create index concurrently if not exists idx_inventario_tienda       on public.app_dat_inventario_productos (id_tienda);
create index concurrently if not exists idx_clientes_tienda         on public.app_dat_clientes (id_tienda);


-- ============================================================================
-- BLOQUE 4 — Claves foráneas NOT VALID (no bloquean)
-- ============================================================================
do $$
declare p record;
begin
  for p in
    select * from (values
      ('app_dat_estado_operacion','fk_estado_operacion_tienda'),
      ('app_dat_extraccion_productos','fk_extraccion_tienda'),
      ('app_dat_operacion_venta','fk_operacion_venta_tienda'),
      ('app_dat_pago_venta','fk_pago_venta_tienda'),
      ('app_dat_inventario_productos','fk_inventario_tienda'),
      ('app_dat_clientes','fk_clientes_tienda')
    ) v(tabla, conname)
  loop
    if not exists (select 1 from pg_constraint where conname = p.conname) then
      execute format('alter table public.%I add constraint %I foreign key (id_tienda) references public.app_dat_tienda(id) not valid',
                     p.tabla, p.conname);
    end if;
  end loop;
end $$;


-- ============================================================================
-- BLOQUE 5 — Trigger de relleno en INSERT
-- ============================================================================
create or replace function public.fn_rls_rellenar_tienda_hija()
returns trigger language plpgsql security definer set search_path to 'pg_catalog' as $fn$
declare v bigint;
begin
  if new.id_tienda is null then
    if tg_table_name in ('app_dat_estado_operacion','app_dat_extraccion_productos') then
      select o.id_tienda into v from public.app_dat_operaciones o where o.id = new.id_operacion;
    elsif tg_table_name = 'app_dat_operacion_venta' then
      select t.id_tienda into v from public.app_dat_tpv t where t.id = new.id_tpv;
    elsif tg_table_name = 'app_dat_pago_venta' then
      select x.id_tienda into v from public.app_dat_operacion_venta x
       where x.id_operacion = new.id_operacion_venta;
    elsif tg_table_name = 'app_dat_inventario_productos' then
      select al.id_tienda into v
        from public.app_dat_layout_almacen la
        join public.app_dat_almacen al on al.id = la.id_almacen
       where la.id = new.id_ubicacion;
    end if;
    new.id_tienda := v;
  end if;
  return new;
end $fn$;

do $$
declare t text;
begin
  foreach t in array array['app_dat_estado_operacion','app_dat_extraccion_productos',
                           'app_dat_operacion_venta','app_dat_pago_venta',
                           'app_dat_inventario_productos'] loop
    execute format('drop trigger if exists trg_rls_tienda on public.%I', t);
    execute format('create trigger trg_rls_tienda before insert on public.%I
                      for each row execute function public.fn_rls_rellenar_tienda_hija()', t);
  end loop;
end $$;

-- La primera venta asigna tienda al cliente que aún no la tiene
create or replace function public.fn_rls_asignar_tienda_cliente()
returns trigger language plpgsql security definer set search_path to 'pg_catalog' as $fn$
begin
  if new.id_cliente is not null and new.id_tienda is not null then
    update public.app_dat_clientes set id_tienda = new.id_tienda
     where id = new.id_cliente and id_tienda is null;
  end if;
  return new;
end $fn$;

drop trigger if exists trg_rls_cliente_tienda on public.app_dat_operacion_venta;
create trigger trg_rls_cliente_tienda after insert on public.app_dat_operacion_venta
  for each row execute function public.fn_rls_asignar_tienda_cliente();


-- ============================================================================
-- BLOQUE 6 — Policies O(1) en las 6 tablas grandes (fases 3 y 4)
-- ============================================================================
begin;
drop policy if exists "estado operacion"              on public.app_dat_estado_operacion;
drop policy if exists "operacion prodcuto"            on public.app_dat_extraccion_productos;
drop policy if exists "operacion venta"               on public.app_dat_operacion_venta;
drop policy if exists "Open access to operacion_venta" on public.app_dat_operacion_venta;
drop policy if exists "pago venta all"                on public.app_dat_pago_venta;
drop policy if exists "Open access to pago_venta"     on public.app_dat_pago_venta;
drop policy if exists pago_venta_admin_select         on public.app_dat_pago_venta;
drop policy if exists pago_venta_admin_update         on public.app_dat_pago_venta;
drop policy if exists pago_venta_admin_delete         on public.app_dat_pago_venta;
drop policy if exists pago_venta_admin_insert         on public.app_dat_pago_venta;
drop policy if exists "inventario productos"          on public.app_dat_inventario_productos;
drop policy if exists "cliente policy"                on public.app_dat_clientes;

create policy f6_estado_operacion on public.app_dat_estado_operacion for all to authenticated
  using (id_tienda = ANY (ARRAY(SELECT public.fn_config_tiendas_legibles())))
  with check (id_tienda = ANY (ARRAY(SELECT public.fn_config_tiendas_legibles())));

create policy f6_extraccion_productos on public.app_dat_extraccion_productos for all to authenticated
  using (id_tienda = ANY (ARRAY(SELECT public.fn_config_tiendas_legibles())))
  with check (id_tienda = ANY (ARRAY(SELECT public.fn_config_tiendas_legibles())));

create policy f6_operacion_venta on public.app_dat_operacion_venta for all to authenticated
  using (id_tienda = ANY (ARRAY(SELECT public.fn_config_tiendas_legibles())))
  with check (id_tienda = ANY (ARRAY(SELECT public.fn_config_tiendas_legibles())));

create policy f6_pago_venta on public.app_dat_pago_venta for all to authenticated
  using (id_tienda = ANY (ARRAY(SELECT public.fn_config_tiendas_legibles())))
  with check (id_tienda = ANY (ARRAY(SELECT public.fn_config_tiendas_legibles())));

create policy f6_inventario on public.app_dat_inventario_productos for all to authenticated
  using (id_tienda = ANY (ARRAY(SELECT public.fn_config_tiendas_legibles())))
  with check (id_tienda is null or id_tienda = ANY (ARRAY(SELECT public.fn_config_tiendas_legibles())));

create policy f6_clientes on public.app_dat_clientes for all to authenticated
  using (id_tienda = ANY (ARRAY(SELECT public.fn_config_tiendas_legibles())))
  with check (id_tienda is null or id_tienda = ANY (ARRAY(SELECT public.fn_config_tiendas_legibles())));
commit;


-- ============================================================================
-- BLOQUE 7 — Policies con rol PUBLIC -> authenticated (cierra el paso a anon)
-- ============================================================================
do $$
declare r record;
begin
  for r in
    select c.relname as tabla, pol.polname as pol
    from pg_policy pol
    join pg_class c on c.oid = pol.polrelid
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname='public' and pol.polroles = '{0}'
      and c.relname not in ('provincias','municipios')
  loop
    execute format('alter policy %I on public.%I to authenticated', r.pol, r.tabla);
  end loop;
end $$;


-- ============================================================================
-- BLOQUE 8 — RLS en las tablas que no lo tenían (fase 5)
-- ============================================================================
do $$
declare r record;
begin
  for r in
    select c.relname
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname='public' and c.relkind='r' and not c.relrowsecurity
      and c.relname not in ('provincias','municipios')
  loop
    execute format('alter table public.%I enable row level security', r.relname);
    execute format('drop policy if exists p5_auth_all on public.%I', r.relname);
    execute format('create policy p5_auth_all on public.%I for all to authenticated using (true) with check (true)', r.relname);
    execute format('revoke select on public.%I from anon', r.relname);
  end loop;
end $$;


-- ============================================================================
-- BLOQUE 9 — Índices duplicados / muertos
-- Verificado en main: idx_operaciones_compuestas 0 scans, idx_estado_op_op_created
-- duplicado exacto, idx_venta_tpv duplicado exacto de idx_operacion_venta_tpv.
-- NO tocar idx_estado_operacion_operacion: tiene 79.144 scans y es útil.
-- ============================================================================
drop index concurrently if exists public.idx_operaciones_compuestas;
drop index concurrently if exists public.idx_estado_op_op_created;
drop index concurrently if exists public.idx_venta_tpv;


-- ============================================================================
-- VERIFICACIÓN FINAL (solo lectura) — todos deben dar 0 salvo lo indicado
-- ============================================================================
select 'tablas_public_sin_rls'      as chequeo, count(*)::text as esperado_0
from pg_class c join pg_namespace n on n.oid=c.relnamespace
where n.nspname='public' and c.relkind='r' and not c.relrowsecurity
union all
select 'policies_rol_public', count(*)::text
from pg_policy pol join pg_class c on c.oid=pol.polrelid join pg_namespace n on n.oid=c.relnamespace
where n.nspname='public' and pol.polroles='{0}'
union all
select 'tablas_anon_insert', count(*)::text
from pg_class c join pg_namespace n on n.oid=c.relnamespace
where n.nspname='public' and c.relkind='r'
  and has_table_privilege('anon','public.'||c.relname,'INSERT')
union all
select 'indices_duplicados', count(*)::text
from pg_indexes where schemaname='public'
  and indexname in ('idx_operaciones_compuestas','idx_estado_op_op_created','idx_venta_tpv');

-- Prueba real como usuario autenticado (sustituir el uuid). Debe mostrar
-- InitPlan + Index Cond y un tiempo bajo.
-- begin;
-- select set_config('request.jwt.claims','{"sub":"<uuid>","role":"authenticated"}', true);
-- set local role authenticated;
-- explain (analyze, costs off) select count(*) from public.app_dat_pago_venta;
-- rollback;

-- ============================================================================
-- PENDIENTE / FUERA DE ALCANCE (no lo resuelve este script)
-- ============================================================================
-- * 23 policies en tablas pequeñas (<=614 filas) siguen usando
--   fn_config_tienda_puede_leer(<fila>) por fila. Coste < 1 ms; convertirlas
--   requiere revisar cada predicado (varias usan funciones anidadas).
-- * Schema `carnavalapp`: 16 tablas sin RLS. NO está expuesto a PostgREST
--   (pgrst.db_schemas = public, channel_tv), pero sigue accesible por conexión
--   directa. Fuera del alcance de este plan.
-- * 531 funciones SECURITY DEFINER ejecutables por anon; 596 con search_path
--   mutable. Requiere su propio análisis.
-- * app_dat_clientes en main deja 6.681 clientes sin tienda (invisibles hasta
--   que compren). Decisión registrada en el plan.
-- ============================================================================
