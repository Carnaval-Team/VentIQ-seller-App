-- =============================================================================
-- Listas de precios por TPV — Verificación §7.1 del plan
-- TODO el script corre dentro de begin/rollback: NO deja datos en la base.
-- Entorno: newa (mcp__supabase-debug__*). Tienda de prueba: 42
--   («Coca&Family Shop», metodo_redondeo_precio_venta = NO_REDONDEAR).
-- Devuelve una tabla: caso, esperado, obtenido, ok.
-- =============================================================================
begin;

-- Dueño/gerente de la tienda de prueba: sin esto auth.uid() es null y las RPC
-- responden 42501.
select set_config('request.jwt.claim.sub', '2fa11920-e35c-4807-bb88-c2a233d16bd6', true);

create temp table _chk (id text primary key, esperado text, obtenido text, ok boolean) on commit drop;
create temp table _ids (k text primary key, v bigint) on commit drop;
create temp table _r (id text primary key, j jsonb) on commit drop;
grant select, insert on _chk to authenticated;
grant select on _ids to authenticated;

-- -----------------------------------------------------------------------------
-- Fixtures
-- -----------------------------------------------------------------------------
update public.tasa_cambio_extraoficial set activo = false where id_tienda = 42;
insert into public.tasa_cambio_extraoficial
    (id_tienda, id_moneda_origen, id_moneda_destino, valor_cambio, activo, created_at)
values (42, 2, 1, 400, true, now());

insert into _ids select 'tpv1', id from public.app_dat_tpv where id_tienda = 42 order by id limit 1;

with ins as (
    insert into public.app_dat_tpv (id_tienda, id_almacen, denominacion, modo_servicentro, servicentro_columnas)
    select 42, t.id_almacen, 'ZZ Test lista', false, 2
      from public.app_dat_tpv t where t.id = (select v from _ids where k='tpv1')
    returning id)
insert into _ids select 'tpv2', id from ins;

with ins as (
    insert into public.app_dat_tpv (id_tienda, id_almacen, denominacion, modo_servicentro, servicentro_columnas)
    select 42, t.id_almacen, 'ZZ Test sin lista', false, 2
      from public.app_dat_tpv t where t.id = (select v from _ids where k='tpv1')
    returning id)
insert into _ids select 'tpv3', id from ins;

with ins as (
    insert into public.app_dat_producto (id_tienda, id_categoria, denominacion, es_vendible)
    values (42, 17, 'ZZ Test P1 lista', true) returning id)
insert into _ids select 'p1', id from ins;

with ins as (
    insert into public.app_dat_producto (id_tienda, id_categoria, denominacion, es_vendible)
    values (42, 17, 'ZZ Test P2 fuera de lista', true) returning id)
insert into _ids select 'p2', id from ins;

with ins as (
    insert into public.app_dat_producto (id_tienda, id_categoria, denominacion, es_vendible)
    values (42, 17, 'ZZ Test P3 con variantes', true) returning id)
insert into _ids select 'p3', id from ins;

insert into public.app_dat_precio_venta (id_producto, id_variante, precio_venta_cup, precio_venta_usd, fecha_desde)
values ((select v from _ids where k='p1'), null, 2000, 5, current_date),
       ((select v from _ids where k='p2'), null, 1200, 3, current_date),
       ((select v from _ids where k='p3'), null, 1600, 4, current_date),
       ((select v from _ids where k='p3'),
        coalesce((select min(id) from public.app_dat_variantes), 1), 2400, 6, current_date);

with ins as (
    insert into public.app_dat_lista_precio (id_tienda, nombre, descripcion)
    values (42, 'ZZ Test Lista L', 'fixture del arnes') returning id)
insert into _ids select 'lista', id from ins;

insert into public.app_dat_lista_precio_producto (id_lista, id_producto, precio_venta_usd)
values ((select v from _ids where k='lista'), (select v from _ids where k='p1'), 4),
       ((select v from _ids where k='lista'), (select v from _ids where k='p3'), 5);

insert into _r select 'asignar', public.fn_lista_precio_asignar_tpv(
    gen_random_uuid(), (select v from _ids where k='lista'),
    array[(select v from _ids where k='tpv1'), (select v from _ids where k='tpv2')]);
insert into _chk select 'S-asignar', '2 asignados',
    coalesce((select j->>'asignados' from _r where id='asignar'), 'null'),
    (select (j->>'asignados')::int = 2 from _r where id='asignar');

-- -----------------------------------------------------------------------------
-- S1 — resolver P1 en tpv1 (lista) y tpv3 (general)
-- -----------------------------------------------------------------------------
insert into _r select 's1a', public.fn_resolver_precio_tpv((select v from _ids where k='tpv1'),
    array[(select v from _ids where k='p1')]);
insert into _r select 's1b', public.fn_resolver_precio_tpv((select v from _ids where k='tpv3'),
    array[(select v from _ids where k='p1')]);

insert into _chk select 'S1-lista', '4.00 / 1600.00 / lista',
    concat_ws(' / ', i->>'usd', i->>'cup', i->>'origen'),
    (i->>'usd')::numeric = 4 and (i->>'cup')::numeric = 1600 and i->>'origen' = 'lista'
  from _r, jsonb_array_elements(j->'items') i
 where _r.id = 's1a' and (i->>'id_producto')::bigint = (select v from _ids where k='p1');

insert into _chk select 'S1-general', '5.00 / 2000.00 / general',
    concat_ws(' / ', i->>'usd', i->>'cup', i->>'origen'),
    (i->>'usd')::numeric = 5 and (i->>'cup')::numeric = 2000 and i->>'origen' = 'general'
  from _r, jsonb_array_elements(j->'items') i
 where _r.id = 's1b' and (i->>'id_producto')::bigint = (select v from _ids where k='p1');

-- -----------------------------------------------------------------------------
-- S2 — P2 no está en la lista
-- -----------------------------------------------------------------------------
insert into _r select 's2', public.fn_resolver_precio_tpv((select v from _ids where k='tpv1'),
    array[(select v from _ids where k='p2')]);
insert into _chk select 'S2', '3.00 / general',
    concat_ws(' / ', i->>'usd', i->>'origen'),
    (i->>'usd')::numeric = 3 and i->>'origen' = 'general'
  from _r, jsonb_array_elements(j->'items') i
 where _r.id = 's2' and (i->>'id_producto')::bigint = (select v from _ids where k='p2');

-- -----------------------------------------------------------------------------
-- S3 — lista inactiva: vuelve al general (D19) y no entrega items
-- -----------------------------------------------------------------------------
update public.app_dat_lista_precio set es_activa = false where id = (select v from _ids where k='lista');
insert into _r select 's3', public.fn_resolver_precio_tpv((select v from _ids where k='tpv1'),
    array[(select v from _ids where k='p1')]);
insert into _chk select 'S3-inactiva', '5.00 / 2000.00 / general',
    concat_ws(' / ', i->>'usd', i->>'cup', i->>'origen'),
    (i->>'usd')::numeric = 5 and i->>'origen' = 'general'
  from _r, jsonb_array_elements(j->'items') i
 where _r.id = 's3' and (i->>'id_producto')::bigint = (select v from _ids where k='p1');

insert into _r select 's3b', public.fn_lista_precio_tpv((select v from _ids where k='tpv1'));
insert into _chk select 'S3-sin-items', 'inactiva con items vacios',
    concat_ws(' / ', (j->>'es_activa'), jsonb_array_length(j->'items')::text),
    (j->>'es_activa')::boolean is false and jsonb_array_length(j->'items') = 0
  from _r where id = 's3b';

update public.app_dat_lista_precio set es_activa = true where id = (select v from _ids where k='lista');

-- -----------------------------------------------------------------------------
-- S4 — variante con precio propio conserva general; la base toma la lista (D3b)
-- -----------------------------------------------------------------------------
insert into _r select 's4', public.fn_resolver_precio_tpv((select v from _ids where k='tpv1'),
    array[(select v from _ids where k='p3')]);
insert into _chk select 'S4-base-lista', '5.00 / lista',
    concat_ws(' / ', i->>'usd', i->>'origen'),
    (i->>'usd')::numeric = 5 and i->>'origen' = 'lista'
  from _r, jsonb_array_elements(j->'items') i
 where _r.id = 's4' and i->>'id_variante' is null
   and (i->>'id_producto')::bigint = (select v from _ids where k='p3');

insert into _chk select 'S4-variante-general', '6.00 / general',
    concat_ws(' / ', i->>'usd', i->>'origen'),
    (i->>'usd')::numeric = 6 and i->>'origen' = 'general'
  from _r, jsonb_array_elements(j->'items') i
 where _r.id = 's4' and i->>'id_variante' is not null
   and (i->>'id_producto')::bigint = (select v from _ids where k='p3');

-- -----------------------------------------------------------------------------
-- S5 — redondeo con tasa 437,5 y cada método (D20)
-- -----------------------------------------------------------------------------
update public.tasa_cambio_extraoficial set activo = false where id_tienda = 42;
insert into public.tasa_cambio_extraoficial
    (id_tienda, id_moneda_origen, id_moneda_destino, valor_cambio, activo, created_at)
values (42, 2, 1, 437.5, true, now());

insert into _r select 's5', public.fn_resolver_precio_tpv((select v from _ids where k='tpv1'),
    array[(select v from _ids where k='p1')]);
insert into _chk select 'S5-1750', '4 x 437.5 => 1750',
    i->>'cup', (i->>'cup')::numeric = 1750
  from _r, jsonb_array_elements(j->'items') i
 where _r.id = 's5' and i->>'id_variante' is null
   and (i->>'id_producto')::bigint = (select v from _ids where k='p1');

insert into _chk
select 'S5-metodos', '481 / 482 / 480 / 485',
    concat_ws(' / ',
        public.fn_lista_precio_redondear(1.1 * 437.5, 'NO_REDONDEAR'),
        public.fn_lista_precio_redondear(1.1 * 437.5, 'REDONDEAR_POR_EXCESO'),
        public.fn_lista_precio_redondear(1.1 * 437.5, 'REDONDEAR_A_MULT_5_POR_DEFECTO'),
        public.fn_lista_precio_redondear(1.1 * 437.5, 'REDONDEAR_A_MULT_5_POR_EXCESO')),
    public.fn_lista_precio_redondear(1.1 * 437.5, 'NO_REDONDEAR') = 481
      and public.fn_lista_precio_redondear(1.1 * 437.5, 'REDONDEAR_POR_EXCESO') = 482
      and public.fn_lista_precio_redondear(1.1 * 437.5, 'REDONDEAR_A_MULT_5_POR_DEFECTO') = 480
      and public.fn_lista_precio_redondear(1.1 * 437.5, 'REDONDEAR_A_MULT_5_POR_EXCESO') = 485;

-- -----------------------------------------------------------------------------
-- S17 — la version cambia al cambiar la tasa
-- -----------------------------------------------------------------------------
insert into _r select 's17a', public.fn_lista_precio_tpv((select v from _ids where k='tpv1'));
update public.tasa_cambio_extraoficial set activo = false where id_tienda = 42;
insert into public.tasa_cambio_extraoficial
    (id_tienda, id_moneda_origen, id_moneda_destino, valor_cambio, activo, created_at)
values (42, 2, 1, 500, true, now());
insert into _r select 's17b', public.fn_lista_precio_tpv((select v from _ids where k='tpv1'));
insert into _chk select 'S17-version', 'dos versiones distintas',
    concat_ws(' -> ', a.j->>'version', b.j->>'version'),
    a.j->>'version' is distinct from b.j->>'version'
  from _r a, _r b where a.id = 's17a' and b.id = 's17b';

update public.tasa_cambio_extraoficial set activo = false where id_tienda = 42;
insert into public.tasa_cambio_extraoficial
    (id_tienda, id_moneda_origen, id_moneda_destino, valor_cambio, activo, created_at)
values (42, 2, 1, 400, true, now());

-- -----------------------------------------------------------------------------
-- S6 — sin tasa: cup null, usd presente (D15)
-- -----------------------------------------------------------------------------
delete from flow.tasa_cambio;  -- el rollback lo restaura
update public.tasa_cambio_extraoficial set activo = false where id_tienda = 42;
insert into _r select 's6', public.fn_resolver_precio_tpv((select v from _ids where k='tpv1'),
    array[(select v from _ids where k='p1')]);
insert into _chk select 'S6-sin-tasa', 'cup null / usd 4',
    concat_ws(' / ', coalesce(i->>'cup', 'json-null'), i->>'usd'),
    i->'cup' = 'null'::jsonb and (i->>'usd')::numeric = 4
  from _r, jsonb_array_elements(j->'items') i
 where _r.id = 's6' and i->>'id_variante' is null
   and (i->>'id_producto')::bigint = (select v from _ids where k='p1');

insert into public.tasa_cambio_extraoficial
    (id_tienda, id_moneda_origen, id_moneda_destino, valor_cambio, activo, created_at)
values (42, 2, 1, 400, true, now());

-- -----------------------------------------------------------------------------
-- S7 — producto de otra tienda en items_guardar: rechazo y lista intacta
-- -----------------------------------------------------------------------------
create temp table _antes (n bigint) on commit drop;
insert into _antes select count(*) from public.app_dat_lista_precio_producto
 where id_lista = (select v from _ids where k='lista');

do $$
declare
    v_otro bigint;
    v_antes bigint;
    v_despues bigint;
begin
    select id into v_otro from public.app_dat_producto
     where id_tienda <> 42 and deleted_at is null order by id limit 1;
    select n into v_antes from _antes;
    begin
        perform public.fn_lista_precio_items_guardar(
            gen_random_uuid(), (select v from _ids where k='lista'),
            jsonb_build_array(jsonb_build_object('id_producto', v_otro, 'usd', 1)), 'admin');
        insert into _chk values ('S7-otra-tienda', 'excepcion', 'sin error', false);
    exception when others then
        select count(*) into v_despues from public.app_dat_lista_precio_producto
         where id_lista = (select v from _ids where k='lista');
        insert into _chk values ('S7-otra-tienda', 'excepcion y lista intacta',
            sqlstate || ' / ' || v_antes || '=' || v_despues, v_antes = v_despues);
    end;
end $$;

-- -----------------------------------------------------------------------------
-- S8 y S9 — TPV de otra tienda y TPV ya ocupado por otra lista
-- -----------------------------------------------------------------------------
do $$
declare
    v_otro_tpv bigint;
    v_lista2 bigint;
begin
    select id into v_otro_tpv from public.app_dat_tpv where id_tienda <> 42 order by id limit 1;
    begin
        perform public.fn_lista_precio_asignar_tpv(gen_random_uuid(),
            (select v from _ids where k='lista'), array[v_otro_tpv]);
        insert into _chk values ('S8-otra-tienda', 'excepcion', 'sin error', false);
    exception when others then
        insert into _chk values ('S8-otra-tienda', 'excepcion', sqlstate, true);
    end;

    insert into public.app_dat_lista_precio (id_tienda, nombre)
    values (42, 'ZZ Test Lista L2') returning id into v_lista2;
    begin
        perform public.fn_lista_precio_asignar_tpv(gen_random_uuid(), v_lista2,
            array[(select v from _ids where k='tpv1')]);
        insert into _chk values ('S9-tpv-ocupado', 'excepcion', 'sin error', false);
    exception when others then
        insert into _chk values ('S9-tpv-ocupado', 'excepcion', sqlstate, true);
    end;
end $$;

-- -----------------------------------------------------------------------------
-- S12 — replay del mismo client_uuid: un solo evento y mismo precio
-- -----------------------------------------------------------------------------
do $$
declare
    v_uuid uuid := gen_random_uuid();
    v_ev_antes bigint;
    v_ev_despues bigint;
    v_usd_despues numeric;
    v_res2 jsonb;
begin
    select count(*) into v_ev_antes from public.app_dat_lista_precio_evento
     where id_lista = (select v from _ids where k='lista');

    perform public.fn_lista_precio_items_guardar(v_uuid,
        (select v from _ids where k='lista'),
        jsonb_build_array(jsonb_build_object('id_producto', (select v from _ids where k='p2'), 'usd', 2.5)),
        'admin');
    v_res2 := public.fn_lista_precio_items_guardar(v_uuid,
        (select v from _ids where k='lista'),
        jsonb_build_array(jsonb_build_object('id_producto', (select v from _ids where k='p2'), 'usd', 2.5)),
        'admin');

    select count(*) into v_ev_despues from public.app_dat_lista_precio_evento
     where id_lista = (select v from _ids where k='lista');
    select precio_venta_usd into v_usd_despues from public.app_dat_lista_precio_producto
     where id_lista = (select v from _ids where k='lista')
       and id_producto = (select v from _ids where k='p2');

    insert into _chk values ('S12-replay',
        'idempotent true / 1 evento / usd 2.5',
        concat_ws(' / ', (v_res2->>'idempotent'), (v_ev_despues - v_ev_antes)::text, v_usd_despues::text),
        coalesce((v_res2->>'idempotent')::boolean, false)
          and (v_ev_despues - v_ev_antes) = 1
          and v_usd_despues = 2.5);
end $$;

-- -----------------------------------------------------------------------------
-- S14 — ajuste +10 %: p1 4 -> 4.40, 2 eventos con el mismo id_lote
-- -----------------------------------------------------------------------------
do $$
declare
    v_usd numeric;
    v_eventos bigint;
    v_lotes bigint;
begin
    perform public.fn_lista_precio_ajuste_porcentaje(gen_random_uuid(),
        (select v from _ids where k='lista'), 10);
    select precio_venta_usd into v_usd from public.app_dat_lista_precio_producto
     where id_lista = (select v from _ids where k='lista')
       and id_producto = (select v from _ids where k='p1');
    select count(*), count(distinct id_lote) into v_eventos, v_lotes
      from public.app_dat_lista_precio_evento
     where id_lista = (select v from _ids where k='lista') and accion = 'ajuste_masivo';
    insert into _chk values ('S14-ajuste', '4.40 y un evento por producto, 1 lote',
        concat_ws(' / ', v_usd::text, v_eventos::text, v_lotes::text),
        round(v_usd, 2) = 4.40
          and v_lotes = 1
          and v_eventos = (select count(*) from public.app_dat_lista_precio_producto
                            where id_lista = (select v from _ids where k='lista')));
end $$;

-- -----------------------------------------------------------------------------
-- S15 — ajuste -100 %: rechazo completo
-- -----------------------------------------------------------------------------
do $$
declare
    v_antes numeric;
    v_despues numeric;
begin
    select precio_venta_usd into v_antes from public.app_dat_lista_precio_producto
     where id_lista = (select v from _ids where k='lista')
       and id_producto = (select v from _ids where k='p1');
    begin
        perform public.fn_lista_precio_ajuste_porcentaje(gen_random_uuid(),
            (select v from _ids where k='lista'), -100);
        insert into _chk values ('S15-ajuste-100', 'excepcion', 'sin error', false);
    exception when others then
        select precio_venta_usd into v_despues from public.app_dat_lista_precio_producto
         where id_lista = (select v from _ids where k='lista')
           and id_producto = (select v from _ids where k='p1');
        insert into _chk values ('S15-ajuste-100', 'excepcion y precios intactos',
            sqlstate || ' / ' || v_antes || '=' || v_despues, v_antes = v_despues);
    end;
end $$;

-- -----------------------------------------------------------------------------
-- S13 — agregar_categoria: producto sin USD general -> sin_precio_usd
-- -----------------------------------------------------------------------------
do $$
declare
    v_p_sin bigint;
    v_res jsonb;
    v_en_sin boolean;
begin
    insert into public.app_dat_producto (id_tienda, id_categoria, denominacion, es_vendible)
    values (42, 18, 'ZZ Test sin precio general', true) returning id into v_p_sin;
    v_res := public.fn_lista_precio_agregar_categoria(gen_random_uuid(),
        (select v from _ids where k='lista'), 18, null, true);
    select exists (select 1 from jsonb_array_elements(v_res->'sin_precio_usd') e
                    where (e #>> '{}')::bigint = v_p_sin) into v_en_sin;
    insert into _chk values ('S13-sin-usd', 'en sin_precio_usd y no agregado',
        concat_ws(' / ', left((v_res->'sin_precio_usd')::text, 40),
                  (select count(*) from public.app_dat_lista_precio_producto
                    where id_lista = (select v from _ids where k='lista')
                      and id_producto = v_p_sin)::text),
        v_en_sin and not exists (select 1 from public.app_dat_lista_precio_producto
                                  where id_lista = (select v from _ids where k='lista')
                                    and id_producto = v_p_sin));
end $$;

-- -----------------------------------------------------------------------------
-- S16 — RLS: el cliente no puede escribir ni borrar el historial
-- -----------------------------------------------------------------------------
set local role authenticated;

do $$
begin
    begin
        insert into public.app_dat_lista_precio_evento (id_lista, id_tienda, accion)
        values ((select v from _ids where k='lista'), 42, 'crear_lista');
        insert into _chk values ('S16-insert-evento', 'denegado', 'permitido', false);
    exception when others then
        insert into _chk values ('S16-insert-evento', 'denegado', sqlstate, true);
    end;

    begin
        delete from public.app_dat_lista_precio_evento where id_tienda = 42;
        insert into _chk values ('S16-delete-evento', 'denegado', 'permitido', false);
    exception when others then
        insert into _chk values ('S16-delete-evento', 'denegado', sqlstate, true);
    end;
end $$;

reset role;

-- -----------------------------------------------------------------------------
-- Resultado
-- -----------------------------------------------------------------------------
select jsonb_pretty(jsonb_agg(jsonb_build_object(
           'caso', id, 'esperado', esperado, 'obtenido', obtenido, 'ok', ok)
       order by id)) as resultado,
       count(*) filter (where ok) as ok_total,
       count(*) as total
  from _chk;

rollback;
