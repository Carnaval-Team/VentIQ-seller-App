-- ════════════════════════════════════════════════════════════════════════════
-- PUNTOS GLOBALES — 01 NÚCLEO
-- ════════════════════════════════════════════════════════════════════════════
--
-- QUÉ HACE
--   Crea el esquema `pts`: la billetera de puntos compartida por todas las apps
--   de Inventtia. Libro append-only, configuración global, reglas de
--   otorgamiento por producto, precios de canje, reclamos y canjes.
--
-- QUÉ NO TOCA
--   Nada existente. No se modifica ni una columna de `public`, `flow` ni
--   `muevete`. Es aditivo puro: si se hace `drop schema pts cascade`, la base
--   queda exactamente como estaba.
--
-- POR QUÉ EL SALDO NO ES UNA COLUMNA
--   Es la lección de `flow` (migración 31, líneas 5-10): una columna `saldo` se
--   desincroniza y hay que repararla a mano. Aquí el saldo es la suma del libro,
--   menos los lotes caducados que aún no se han asentado. `pn_saldo` lo deriva.
--
-- POR QUÉ EL VALOR DEL PUNTO SE CONGELA POR LOTE
--   Cada acumulación guarda `valor_punto_usd`. Si el superadmin cambia la tasa,
--   lo ya emitido no se revaloriza. Sin eso, subir la tasa infla el pasivo de
--   todos los usuarios retroactivamente y bajarla se lo come.
--
-- ════════════════════════════════════════════════════════════════════════════

create schema if not exists pts;

grant usage on schema pts to authenticated, service_role;

-- ══ 1. CONFIGURACIÓN GLOBAL (fila única) ═════════════════════════════════════

create table if not exists pts.pts_config (
  id                integer primary key default 1,
  activo            boolean      not null default true,
  valor_punto_usd   numeric(12,6) not null default 0.20,
  vigencia_dias     integer      not null default 365,
  max_puntos_por_venta integer   not null default 5000,
  reclamo_vigencia_horas integer not null default 72,
  canje_token_segundos integer   not null default 120,
  updated_by        uuid,
  updated_at        timestamptz  not null default current_timestamp,
  constraint pts_config_fila_unica   check (id = 1),
  constraint pts_config_valor_pos    check (valor_punto_usd >= 0),
  constraint pts_config_vigencia_pos check (vigencia_dias > 0),
  constraint pts_config_max_pos      check (max_puntos_por_venta >= 0),
  constraint pts_config_reclamo_pos  check (reclamo_vigencia_horas > 0),
  constraint pts_config_canje_pos    check (canje_token_segundos > 0)
);

insert into pts.pts_config (id, activo)
select 1, true
where not exists (select 1 from pts.pts_config where id = 1);

-- ══ 2. REGLAS DE OTORGAMIENTO ════════════════════════════════════════════════
--
-- `puntos_por_unidad` y `puntos_fijos` son excluyentes:
--   · puntos_por_unidad = 0.2  → 1 punto por cada 5 unidades vendidas
--   · puntos_fijos = 10        → 10 puntos por línea, sin importar cantidad
-- La unidad es la MISMA en que la venta registra la cantidad en
-- `app_dat_extraccion_productos.cantidad` (litros en combustible, piezas en el
-- resto). No se hace conversión de presentaciones: lo que el TPV vende es lo
-- que la regla mide.

create table if not exists pts.pts_regla (
  id                bigserial primary key,
  id_tienda         bigint not null,
  id_producto       bigint not null,
  id_presentacion   bigint,
  puntos_por_unidad numeric(12,4),
  puntos_fijos      integer,
  minimo_unidades   numeric(12,4),
  activo            boolean not null default true,
  desde             timestamptz,
  hasta             timestamptz,
  created_by        uuid,
  created_at        timestamptz not null default current_timestamp,
  updated_at        timestamptz not null default current_timestamp,
  constraint pts_regla_valor_excluyente check (
    (puntos_por_unidad is not null) <> (puntos_fijos is not null)
  ),
  constraint pts_regla_valores_pos check (
    (puntos_por_unidad is null or puntos_por_unidad > 0)
    and (puntos_fijos is null or puntos_fijos > 0)
    and (minimo_unidades is null or minimo_unidades >= 0)
  )
);

-- Una sola regla activa por producto/presentación. `id_presentacion` nulo = la
-- regla del producto, que aplica cuando no hay una específica de la presentación.
create unique index if not exists pts_regla_unica_activa_uidx
  on pts.pts_regla (id_producto, coalesce(id_presentacion, 0))
  where activo;

create index if not exists pts_regla_tienda_idx on pts.pts_regla (id_tienda) where activo;
create index if not exists pts_regla_producto_idx on pts.pts_regla (id_producto);

-- ══ 3. PRECIOS DE CANJE ══════════════════════════════════════════════════════
--
-- Todo-o-nada (decisión de negocio): un producto se paga entero con puntos.
-- No hay pago mixto, así que no hay tope porcentual que calcular.

create table if not exists pts.pts_precio (
  id                bigserial primary key,
  id_tienda         bigint not null,
  id_producto       bigint not null,
  id_presentacion   bigint,
  puntos_requeridos integer not null,
  max_por_cliente_dia integer,
  activo            boolean not null default true,
  desde             timestamptz,
  hasta             timestamptz,
  created_by        uuid,
  created_at        timestamptz not null default current_timestamp,
  updated_at        timestamptz not null default current_timestamp,
  constraint pts_precio_puntos_pos check (puntos_requeridos > 0),
  constraint pts_precio_max_pos    check (max_por_cliente_dia is null or max_por_cliente_dia > 0)
);

create unique index if not exists pts_precio_unico_activo_uidx
  on pts.pts_precio (id_producto, coalesce(id_presentacion, 0))
  where activo;

create index if not exists pts_precio_tienda_idx on pts.pts_precio (id_tienda) where activo;

-- ══ 4. LIBRO DE MOVIMIENTOS (append-only) ════════════════════════════════════
--
-- `puntos` positivo = acumulación; negativo = canje, vencimiento o ajuste a la
-- baja. `liquidado` marca una acumulación ya caducada y ya asentada con su
-- movimiento de vencimiento, para no descontarla dos veces.

create table if not exists pts.pts_movimiento (
  id                bigserial primary key,
  uuid_usuario      uuid not null,
  puntos            integer not null,
  tipo              text not null,
  origen            text not null,
  origen_id         text,
  id_tienda         bigint,
  id_entidad        bigint,
  moneda            varchar(3),
  monto             numeric(14,2),
  valor_punto_usd   numeric(12,6),
  vence_en          timestamptz,
  liquidado         boolean not null default false,
  id_padre          bigint references pts.pts_movimiento(id) on delete restrict,
  idempotency_key   text not null,
  created_by        uuid,
  created_at        timestamptz not null default current_timestamp,
  constraint pts_movimiento_puntos_no_cero check (puntos <> 0),
  constraint pts_movimiento_tipo_chk check (
    tipo in ('acumulacion','canje','vencimiento','ajuste')
  ),
  constraint pts_movimiento_origen_chk check (
    origen in ('ventiq_venta','flow_reserva','muevete_viaje','admin','migracion_flow')
  )
);

-- Reintentar la misma operación no duplica: la clave es determinista
-- (`venta:<id_operacion>`, `canje:<token>`, `venc:<id_lote>`).
create unique index if not exists pts_movimiento_idem_uidx
  on pts.pts_movimiento (idempotency_key);

-- Red de seguridad extra: una venta acredita puntos como máximo una vez.
create unique index if not exists pts_movimiento_origen_uidx
  on pts.pts_movimiento (origen, origen_id)
  where tipo = 'acumulacion' and origen_id is not null;

create index if not exists pts_movimiento_usuario_idx
  on pts.pts_movimiento (uuid_usuario, created_at desc);

create index if not exists pts_movimiento_vigentes_idx
  on pts.pts_movimiento (uuid_usuario, vence_en)
  where tipo = 'acumulacion' and liquidado = false;

-- ══ 5. RECLAMOS (el QR de ganancia) ══════════════════════════════════════════
--
-- El `token` lo genera el TPV en local (UUID v4) y va en el QR. NO lleva valor
-- ni firma: el premio lo calcula el servidor desde la venta real. Un TPV
-- manipulado no puede acuñar puntos sin inflar una venta, y la venta afecta
-- caja, impuestos y auditoría.
--
-- `id_operacion` empieza nulo: el cliente puede escanear ANTES de que el TPV
-- sincronice. El primer escaneo reserva el token para ese usuario; cuando la
-- venta llega, el reclamo se resuelve solo.

create table if not exists pts.pts_reclamo (
  token                     uuid primary key,
  id_operacion              bigint,
  id_tienda                 bigint,
  puntos_estimados          integer,
  puntos_acreditados        integer,
  estado                    text not null default 'pendiente_venta',
  expira_en                 timestamptz not null,
  uuid_usuario_que_reclama  uuid,
  reclamado_at              timestamptz,
  created_at                timestamptz not null default current_timestamp,
  constraint pts_reclamo_estado_chk check (
    estado in ('pendiente_venta','pendiente_reclamo','acreditado','anulado','expirado')
  )
);

-- Una venta tiene como máximo un reclamo (y por tanto una sola acreditación).
create unique index if not exists pts_reclamo_operacion_uidx
  on pts.pts_reclamo (id_operacion)
  where id_operacion is not null;

create index if not exists pts_reclamo_estado_idx
  on pts.pts_reclamo (estado, expira_en);

-- ══ 6. CANJES ════════════════════════════════════════════════════════════════
--
-- El cliente crea una intención (online, porque hay que validar saldo) y recibe
-- un token de un solo uso y vida corta. El vendedor lo escanea y confirma en una
-- sola transacción: débito de puntos + venta.

create table if not exists pts.pts_canje (
  token               uuid primary key default gen_random_uuid(),
  uuid_usuario        uuid not null,
  id_tienda           bigint,
  id_producto         bigint not null,
  id_presentacion     bigint,
  cantidad            numeric(12,3) not null default 1,
  puntos              integer not null,
  estado              text not null default 'creado',
  expira_en           timestamptz not null,
  id_operacion_resultado bigint,
  created_at          timestamptz not null default current_timestamp,
  constraint pts_canje_estado_chk check (
    estado in ('creado','confirmado','expirado','anulado')
  ),
  constraint pts_canje_puntos_pos check (puntos > 0),
  constraint pts_canje_cantidad_pos check (cantidad > 0)
);

create index if not exists pts_canje_usuario_idx
  on pts.pts_canje (uuid_usuario, created_at desc);

-- ══ 7. INTERRUPTORES POR APP / ENTIDAD ═══════════════════════════════════════
--
-- "Si el administrador de la entidad lo tiene activo": qué app puede ganar,
-- gastar o convertir puntos a su moneda interna.

create table if not exists pts.pts_entidad_config (
  id                bigserial primary key,
  app               text not null,
  id_entidad        bigint,
  id_tienda         bigint,
  gana              boolean not null default true,
  gasta             boolean not null default true,
  convierte_a_moneda boolean not null default false,
  updated_by        uuid,
  updated_at        timestamptz not null default current_timestamp,
  constraint pts_entidad_app_chk check (
    app in ('ventiq','flow','muevete','marketplace','licencer')
  )
);

create unique index if not exists pts_entidad_config_uidx
  on pts.pts_entidad_config (app, coalesce(id_entidad, 0), coalesce(id_tienda, 0));

-- ══ 8. SALDO ═════════════════════════════════════════════════════════════════
--
-- `security invoker`: respeta RLS. Con la política de "solo lo mío", pedir el
-- uuid de otro devuelve 0 filas → saldo 0, nunca el suyo. El superadmin, que sí
-- tiene política de lectura total, ve el real.

create or replace function pts.fn_saldo(p_uuid_usuario uuid)
returns integer
language sql
stable
security invoker
set search_path to 'pts','public'
as $function$
  select coalesce(sum(m.puntos), 0)::integer
  from pts.pts_movimiento m
  where m.uuid_usuario = p_uuid_usuario
    and not (
      m.tipo = 'acumulacion'
      and m.liquidado = false
      and m.vence_en is not null
      and m.vence_en <= current_timestamp
    );
$function$;

-- Datos auxiliares de una venta, para no repetir el join en cada función.
create or replace function pts._venta_info(p_id_operacion bigint)
returns table (
  id_tienda        bigint,
  id_tipo_operacion bigint,
  importe_total    numeric,
  es_pagada        boolean
)
language sql
stable
security definer
set search_path to 'pts','public'
as $function$
  select o.id_tienda, o.id_tipo_operacion,
         v.importe_total, coalesce(v.es_pagada, false)
  from public.app_dat_operaciones o
  left join public.app_dat_operacion_venta v on v.id_operacion = o.id
  where o.id = p_id_operacion;
$function$;

-- ══ 9. RLS Y PERMISOS ════════════════════════════════════════════════════════

alter table pts.pts_config          enable row level security;
alter table pts.pts_regla           enable row level security;
alter table pts.pts_precio          enable row level security;
alter table pts.pts_movimiento      enable row level security;
alter table pts.pts_reclamo         enable row level security;
alter table pts.pts_canje           enable row level security;
alter table pts.pts_entidad_config  enable row level security;

-- Configuración y catálogo: información pública del programa. El cliente
-- necesita saber "1 punto = 0.20 USD" y qué productos se canjean.
drop policy if exists pts_config_select on pts.pts_config;
create policy pts_config_select on pts.pts_config
  for select to authenticated using (true);

drop policy if exists pts_regla_select on pts.pts_regla;
create policy pts_regla_select on pts.pts_regla
  for select to authenticated using (true);

drop policy if exists pts_precio_select on pts.pts_precio;
create policy pts_precio_select on pts.pts_precio
  for select to authenticated using (true);

drop policy if exists pts_entidad_config_select on pts.pts_entidad_config;
create policy pts_entidad_config_select on pts.pts_entidad_config
  for select to authenticated using (true);

-- Movimientos: cada uno ve SOLO los suyos. Nada de `using (true)` aquí.
drop policy if exists pts_movimiento_select on pts.pts_movimiento;
create policy pts_movimiento_select on pts.pts_movimiento
  for select to authenticated
  using (uuid_usuario = auth.uid() or public.fn_is_superadmin_full_access());

drop policy if exists pts_reclamo_select on pts.pts_reclamo;
create policy pts_reclamo_select on pts.pts_reclamo
  for select to authenticated
  using (
    uuid_usuario_que_reclama = auth.uid()
    or public.fn_is_superadmin_full_access()
  );

drop policy if exists pts_canje_select on pts.pts_canje;
create policy pts_canje_select on pts.pts_canje
  for select to authenticated
  using (uuid_usuario = auth.uid() or public.fn_is_superadmin_full_access());

-- Sin GRANT de escritura a `authenticated`: todo pasa por funciones
-- `security definer`. Así ninguna app puede insertar un movimiento a mano.
revoke all on all tables in schema pts from anon;
grant select on pts.pts_config, pts.pts_regla, pts.pts_precio,
                pts.pts_entidad_config, pts.pts_movimiento, pts.pts_reclamo,
                pts.pts_canje
  to authenticated;
grant all on all tables in schema pts to service_role;
grant usage, select on all sequences in schema pts to service_role;

-- Secuencias: el cliente no las necesita (inserta por función definer).
revoke all on all sequences in schema pts from anon, authenticated;

-- Helpers internos: nadie los llama desde la app.
revoke all on function pts._venta_info(bigint) from public, anon, authenticated;
grant execute on function pts._venta_info(bigint) to service_role;

-- `fn_saldo` sí es ejecutable por el cliente (lo usa `fn_mi_wallet`, que es
-- invoker). Se quita solo de public y anon.
revoke all on function pts.fn_saldo(uuid) from public, anon;
grant execute on function pts.fn_saldo(uuid) to authenticated, service_role;

notify pgrst, 'reload schema';
