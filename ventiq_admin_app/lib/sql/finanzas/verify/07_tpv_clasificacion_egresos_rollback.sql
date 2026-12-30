-- ============================================================================
-- Fase 6 · Verificación en newa con ROLLBACK
-- ============================================================================
-- Requiere el turno abierto 48 de la tienda 44 (TPV Caja 1) y el vendedor
-- 8b1eed48-1c62-4d95-a74f-dfdc2279d754, que es el fixture usado en newa.
-- Ejecutar como postgres (SQL editor). NO COMMIT: todo se revierte.
-- ============================================================================

begin;

create temp table res6 (
  nombre text primary key,
  valor jsonb
) on commit drop;

-- Vendedor del TPV: alta v3 con clasificación, reintento idempotente,
-- categoría inválida que no bloquea el egreso y egreso antiguo v2.
select set_config(
  'request.jwt.claims',
  '{"sub":"8b1eed48-1c62-4d95-a74f-dfdc2279d754","role":"authenticated"}',
  true
);

insert into res6
select 'v3_primera', fn_registrar_egreso_offline_v3_m01(
  '11111111-1111-4111-8111-111111111111'::uuid, 48, 5,
  'Recibe Prueba', 'Autoriza Prueba', 'Prueba clasificacion TPV',
  (select id from app_nom_medio_pago where es_efectivo = true limit 1),
  '8b1eed48-1c62-4d95-a74f-dfdc2279d754'::uuid, 'CUP', 18
);

insert into res6
select 'v3_reintento', fn_registrar_egreso_offline_v3_m01(
  '11111111-1111-4111-8111-111111111111'::uuid, 48, 5,
  'Recibe Prueba', 'Autoriza Prueba', 'Prueba clasificacion TPV',
  (select id from app_nom_medio_pago where es_efectivo = true limit 1),
  '8b1eed48-1c62-4d95-a74f-dfdc2279d754'::uuid, 'CUP', 18
);

insert into res6
select 'v3_categoria_invalida', fn_registrar_egreso_offline_v3_m01(
  '22222222-2222-4222-8222-222222222222'::uuid, 48, 7,
  'Recibe Prueba', 'Autoriza Prueba', 'Prueba categoria invalida TPV',
  (select id from app_nom_medio_pago where es_efectivo = true limit 1),
  '8b1eed48-1c62-4d95-a74f-dfdc2279d754'::uuid, 'CUP', 999999
);

insert into res6
select 'v2_antiguo', fn_registrar_egreso_offline_v2_m01(
  '33333333-3333-4333-8333-333333333333'::uuid, 48, 6,
  'Recibe Prueba', 'Autoriza Prueba', 'Prueba egreso antiguo sin clasificar',
  (select id from app_nom_medio_pago where es_efectivo = true limit 1),
  '8b1eed48-1c62-4d95-a74f-dfdc2279d754'::uuid, 'CUP'
);

-- Dueño de la tienda: corrige la categoría y repite la corrección.
select set_config(
  'request.jwt.claims',
  '{"sub":"78e9c146-bf58-4e50-829b-9e2706812a81","role":"authenticated"}',
  true
);

insert into res6
select 'correccion_admin', fn_gasto_clasificar_egresos(
  44,
  array[(select (valor ->> 'egreso_id')::bigint from res6 where nombre = 'v3_primera')],
  'gasto', 1, null, null, null
);

insert into res6
select 'correccion_repetida', fn_gasto_clasificar_egresos(
  44,
  array[(select (valor ->> 'egreso_id')::bigint from res6 where nombre = 'v3_primera')],
  'gasto', 1, null, null, null
);

insert into res6
select 'verificacion', jsonb_build_object(
  'gastos_v3',
    (select count(*) from app_cont_gastos
     where client_uuid = '11111111-1111-4111-8111-111111111111'),
  'gastos_categoria_invalida',
    (select count(*) from app_cont_gastos
     where client_uuid = '22222222-2222-4222-8222-222222222222'),
  'gastos_v2',
    (select count(*) from app_cont_gastos
     where client_uuid = '33333333-3333-4333-8333-333333333333'),
  'subcategoria_tras_correccion',
    (select id_subcategoria_gasto from app_cont_gastos
     where client_uuid = '11111111-1111-4111-8111-111111111111'),
  'ep_v3',
    (select clasificacion from app_cont_egresos_procesados ep
     where ep.id_egreso = (select (valor ->> 'egreso_id')::bigint from res6 where nombre = 'v3_primera')),
  'ep_categoria_invalida',
    (select clasificacion from app_cont_egresos_procesados ep
     where ep.id_egreso = (select (valor ->> 'egreso_id')::bigint from res6 where nombre = 'v3_categoria_invalida')),
  'ep_v2',
    (select clasificacion from app_cont_egresos_procesados ep
     where ep.id_egreso = (select (valor ->> 'egreso_id')::bigint from res6 where nombre = 'v2_antiguo')),
  'subcategoria_v2_en_bandeja',
    (select id_subcategoria_gasto from _gasto_egresos(44, null, null) e
     where e.id = (select (valor ->> 'egreso_id')::bigint from res6 where nombre = 'v2_antiguo'))
);

select jsonb_object_agg(nombre, valor order by nombre) as resultados from res6;

rollback;
