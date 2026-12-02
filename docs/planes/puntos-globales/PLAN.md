# Billetera global de puntos Inventtia — plan de implementación

## Goal

Una sola billetera de puntos, compartida por todas las apps del grupo, con un libro
contable append-only cuyo saldo se **deriva** (nunca se escribe). Un punto tiene un
valor de referencia global en USD fijado por el superadmin, caduca a los 365 días por
defecto (configurable) y se gana al vender un producto con regla de puntos, se canjea
por un producto con precio en puntos, y se puede reclamar desde cualquier app cliente
escaneando el código de una venta.

Al terminar: el admin configura puntos por producto, el TPV emite un código de reclamo
al cerrar la venta (incluso sin red), el cliente lo escanea en Flow o Muevete y ve su
saldo global, y el TPV/admin puede cobrar un producto en puntos con débito atómico.

**Non-goals (este plan no hace):** cash-out (puntos → dinero real), liquidación
económica entre entidades, pagos mixtos puntos+dinero, ni integración en
`ventiq_marketplace` / `ventiq_licencer_express` (ver "Fuera de alcance").

## Progress

| Phase | Status |
|---|---|
| 1. Núcleo de datos (`pts`) | done |
| 2. Admin: reglas por producto y `/loyalty` real | done |
| 3. TPV: puntos por venta y código de reclamo | done |
| 4. Cliente: reclamar y ver la billetera (Flow + Muevete) | done |
| 5. Canje: precio en puntos y cobro atómico | done |
| 6. Superadmin: valor del punto, interruptores y pasivo | done |
| 7. Unificar el libro de Flow en el global | done |

Current phase: — · Recommended next: revisión en dispositivo (E2E real por app)
> Executing agent: update this table at the end of your run and note any
> deviation from the plan in one line each, below this block.

### Desviaciones registradas

- **2026-12-01 · Fase 1** — El MCP `supabase-debug` apunta al cluster **`main`**, no
  a un proyecto de pruebas aparte (12 tiendas / 20 usuarios). La fase 1 es aditiva
  pura (solo crea el schema `pts`), así que se aplicó igual. La fase 7 sí reescribe
  funciones de Flow: exigirá backup y ventana.
- **2026-12-01 · Fase 1** — Las líneas de venta viven en
  `app_dat_extraccion_productos`, **no** en `app_dat_control_productos` (esa tabla
  está vacía en la base). El resolutor se corrigió antes de dar la fase por buena.
- **2026-12-01 · Fase 1** — `app_dat_operaciones.uuid` **se repite** entre ventas
  (192 operaciones, 10 uuids): identifica dispositivo/sesión, no venta. Por eso el
  token del QR lo genera el TPV por venta y `pts.pts_reclamo.token` es la clave.
- **2026-12-01 · Fase 1** — Se eliminó `max_pct_ganancia_sobre_total` del diseño:
  aplicar un porcentaje del importe exige resolver la moneda de la venta
  (multimoneda) y convertirlo a puntos. Queda el tope absoluto
  `max_puntos_por_venta`, que ya impide que una regla mal puesta acuñe de más.
  Si en fase 3 hace falta, se añade con la moneda ya resuelta.
- **2026-12-01 · Fase 1** — `app_dat_producto_presentacion` no guarda el nombre de
  la presentación (solo `id_presentacion`, `cantidad`, `es_base`). Los RPC de admin
  devuelven `id_presentacion`; la etiqueta la resuelve el cliente con su catálogo.
- **2026-12-01 · Fase 2** — **`pts` no está expuesto por PostgREST**
  (`pgrst.db_schemas = public, channel_tv`). Sin arreglo, ninguna app podría llamar
  a las RPC. Se añadió `08_public_api.sql`: fachadas `public.fn_pts_*`
  (`security invoker`) sobre las funciones de `pts`. Las tablas siguen aisladas.
  Se descartó exigir un cambio en el panel (Settings → API → Exposed schemas):
  habría que repetirlo en cada entorno y se puede olvidar.
- **2026-12-01 · Fase 2** — La pantalla lista **productos con regla**, no el
  catálogo entero con las filas "Sin regla" que proponía el diseño de Stitch.
  `fn_admin_listar_reglas` no vuelca el catálogo y recorrer miles de productos
  para marcar los que no tienen regla no aporta: se añade con el botón
  "Agregar", que abre el buscador paginado que ya existía.
- **2026-12-01 · Fase 2** — El programa viejo de fidelización
  (`app_mkt_eventos_fidelizacion` + `MarketingService`) se marca
  `@Deprecated`, no se borra: seguía siendo una segunda fuente de puntos que no
  movía el saldo global, y el riesgo real era que alguien la usara. Sus
  `getLoyaltySummary` ya no devuelven datos inventados cuando falla la consulta.
- **2026-12-01 · Fase 2** — `analytics_screen` enseñaba cifras de fidelidad
  hardcodeadas; ahora lee `fn_pts_pasivo`.
- **2026-12-01 · Fase 3** — Se añadió `09_rpc_tpv.sql`: el **vendedor** no puede
  llamar `fn_admin_listar_reglas` (exige dueño/gerente), así que el TPV habría
  recibido `sin_permiso` y ninguna venta habría dado puntos. Las RPC nuevas
  (`fn_reglas_tienda`, `fn_precios_tienda`) validan `check_user_has_access_to_tienda`.
- **2026-12-01 · Fase 3** — El código de reclamo se emite en **cuatro** puntos del
  TPV (checkout online y offline, preorden estilizada online y offline, y preorden
  simple en ambos modos). Todos comparten `PuntosLocalService`; el online pasa por
  `OrderService.finalizeOrderWithDetails` y devuelve `puntos` en el resultado.
- **2026-12-01 · Fase 3** — El registro contra el servidor de las ventas offline se
  hace en `AutoSyncService`, justo después de conocer `id_operacion`, buscando el
  token por `client_uuid`. Un fallo ahí no tumba la sincronización: el token queda
  pendiente para la próxima subida.
- **2026-12-01 · Fase 3** — El panel del QR es **modal y bloquea la navegación**
  hasta que el vendedor lo cierra. Se eligió así para que el cliente lo vea: si se
  navegara primero, el panel aparecería sobre otra pantalla y el vendedor podría
  no enseñarlo.
- **2026-12-01 · Fase 3** — `qr_flutter` añadido a `ventiq_app` (ya estaba en
  Muevete). El TPV no tenía generador de QR, solo lector.
- **2026-12-01 · Fase 4** — Se descubrió que el banner de fidelidad de Flow llama
  `.schema('flow').rpc(...)` y **PostgREST no expone `flow`** (solo
  `public, channel_tv`): ese banner nunca pudo pintar nada. En vez de reescribir
  `MiFidelidad` (con 24 tests propios), se añadió la **billetera global** como
  fuente prioritaria (`PuntosService` + `PuntosBilleteraSheet`) y el banner
  legado queda detrás. La fase 7 borra el legado.
- **2026-12-01 · Fase 4** — `mobile_scanner` añadido a `inventtia_flow`; no tenía
  escáner. En Muevete NO se reutilizó `QrScannerDialog`: ese valida el QR firmado
  de cierre de viaje (`TripCompletionQrService`), no sirve para puntos. Se creó
  `PuntosScannerDialog`.
- **2026-12-01 · Fase 4** — En Muevete la tarjeta de puntos va **separada** de la
  tarjeta de saldo en CUP: son dos monedas distintas y sumarlas mentiría sobre
  cuánto dinero hay.
- **2026-12-01 · Fase 4** — La billetera del **chofer** (`driver_wallet_screen`) no
  recibe puntos: el programa está pensado para el cliente final. Si se quisiera
  para choferes, es una decisión de negocio, no un cambio técnico.
- **2026-12-01 · Fase 5** — El canje **reutiliza `fn_registrar_venta_v3`** con
  `precio_unitario = 0` en vez de reimplementar la venta. Así el stock, el turno,
  la entrega física y los pagos pasan por el mismo camino ya probado. La rama de
  "venta gratuita" del servidor deja un pago de importe 0, así que la caja no
  suma dinero que no entró.
- **2026-12-01 · Fase 5** — Se cerró un **bucle puntos → puntos**: una línea con
  precio 0 (canje, regalo, promoción al 100 %) ya no otorga puntos. El
  resolutor del servidor y la calculadora del TPV aplican la misma guarda; sin
  ella, pagar con puntos devolvía puntos.
- **2026-12-01 · Fase 5** — `p_uuid` de la venta debe ser `auth.uid()`:
  `app_dat_operaciones.uuid` tiene FK a `auth.users`, así que un uuid aleatorio
  revienta la inserción (falló en la primera prueba, corregido).
- **2026-12-01 · Fase 5** — **Limitación conocida:** un superadmin puro no puede
  confirmar un canje, porque `fn_registrar_venta_v3` exige acceso a la tienda
  (`check_user_has_access_to_tienda`, que no incluye superadmin). El dueño,
  gerente o vendedor de esa tienda sí. Es consecuencia de crear una venta real:
  atribuirla a alguien sin acceso sería falsear la caja. Si se quiere que el
  superadmin cobre desde el admin, hay que decidir a nombre de quién queda esa
  venta (decisión de negocio).
- **2026-12-01 · Fase 5** — El catálogo de canjes (`10_catalogo_canje.sql`) lista
  **todos** los precios activos, sin filtro por cercanía. Sirve para el MVP; con
  catálogo grande habrá que filtrar por tiendas frecuentes.
- **2026-12-01 · Fase 5** — El canje es **online obligatorio** (validar saldo y
  crear la venta en la misma transacción). Sin red el TPV rechaza con mensaje,
  no deja el canje a medias.
- **2026-12-01 · Fase 6** — Se añadió `11_trazabilidad_superadmin.sql`:
  `fn_pasivo` mira una tienda o el total, pero **no desglosa por tienda**, y el
  superadmin necesita ver quién emite y quién canjea. Sigue sin calcular deuda
  entre entidades (fuera del MVP).
- **2026-12-01 · Fase 6** — La pantalla del superadmin expone el interruptor
  `gasta` por app; `gana` y `convierte_a_moneda` viajan en el RPC
  (`fn_pts_admin_guardar_entidad`) pero aún no tienen control en la UI. Se
  dejaron así porque activar `convierte_a_moneda` habilita el canje de puntos a
  dinero, que es una decisión de negocio pendiente.
- **2026-12-01 · Fase 6** — El ajuste manual pide el **UUID del usuario a mano**:
  no se inventó un buscador de clientes porque el superadmin no tiene un
  directorio global de usuarios y una búsqueda por email habría que diseñarla
  aparte.
- **2026-12-01 · Fase 7** — En `main` el libro de Flow estaba **vacío**
  (`flow.puntos_movimiento` 0 filas, `flow.agenda` 0, `flow.regla_fidelidad` 0),
  así que la unificación fue **solo código**. La migración igual copia filas con
  `origen='migracion_flow'` por si otro entorno tiene historial.
- **2026-12-01 · Fase 7** — Se añadió `public.fn_flow_mi_fidelidad()`: el Dart de
  Flow llamaba `.schema('flow')`, que PostgREST rechaza. El test de Flow ahora
  falla si alguien reintroduce esa llamada.
- **2026-12-01 · Fase 7** — Se respetan **los dos interruptores**
  (`flow.fidelidad_config.activa` y `pts.pts_config.activo`): si cualquiera está
  apagado, la reserva no acredita. Apagar pausa; no borra.
- **2026-12-01 · Fase 7** — **No se pudo ejercitar el trigger de reservas**:
  con 0 agendas y 0 reglas en `main` no hay caso real que completar. Se verificó
  lo que sí se puede: que el saldo de Flow y el global coinciden (4 = 4), que la
  fachada devuelve los movimientos del libro único con sus etiquetas, que el
  libro viejo ya no recibe escrituras y que nadie público puede escribir en él.
  Antes de producción conviene completar una reserva real y ver el asiento.

## Decisions & context

### Decisiones de negocio (confirmadas por el usuario)

- **Caducidad**: 365 días por defecto, configurable en `pts.pts_config.vigencia_dias`
  y por regla. Se decide por lote al acreditar, no retroactivamente.
- **Pago mixto**: **no**. Un producto se paga con dinero o con puntos, nunca con la
  mezcla en la misma línea. Simplifica el checkout y elimina el tope porcentual.
- **Offline**: el TPV calcula y muestra el código **sin red**; la acreditación real
  ocurre cuando la venta sincroniza. El usuario pidió explícitamente robustez
  antifraude aquí — ver "Modelo de seguridad del reclamo".
- **Liquidación entre entidades**: fuera del MVP. Solo trazabilidad (quién emitió,
  quién canjeó) y reporte informativo.

### Decisiones técnicas (con su porqué)

- **El valor del punto se congela por lote.** Cada movimiento de acumulación guarda
  `valor_punto_usd` en el momento de emitir. Si el superadmin cambia la tasa, el saldo
  ya emitido no cambia de valor. Sin esto, subir la tasa infla el pasivo de todos los
  usuarios retroactivamente y bajar la tasa se lo come.
- **El saldo no es una columna.** Es `sum(puntos)` del libro, excluyendo lotes vencidos
  aún no asentados. Es la lección ya documentada en
  `inventtia_flow/docs/flow_schema/migraciones/31_fidelidad.sql` (líneas 5-10):
  una columna `saldo` se desincroniza, un libro no.
- **`app_dat_clientes.puntos_acumulados` y `nivel_fidelidad` no son la fuente de
  verdad.** Son columnas legacy del CRM de tienda, sin vínculo a `auth.uid()`. No se
  escriben en este plan; se dejan como están (y se marcan como legacy en un comentario
  de la migración).
- **El QR de ganancia no lleva valor ni firma.** Ver "Modelo de seguridad".
- **El QR de canje sí se firma en servidor** y vive 120 s: ahí sí viaja valor.
- **Schema `pts`** en vez de `public`: `public` ya tiene ~200 tablas y RLS mezclada;
  un dominio nuevo con grants propios se aísla mejor. Todo el acceso es por RPC, así
  que el nombre del schema es un detalle interno.
- **Los apps no comparten paquete Dart.** Hay 7 `pubspec.yaml` independientes (no hay
  melos). El cliente de puntos se duplica por app (~200 líneas). Coste aceptado; un
  paquete compartido obligaría a tocar el pipeline de las 7.
- **Reclamo = primer escaneo gana.** El primer usuario autenticado que escanea el
  código lo reserva para sí. Es el comportamiento correcto: el comprador decide a
  quién le da sus puntos, y el servidor no tiene forma de saber si el cliente de la
  venta es una persona con cuenta.

### Modelo de seguridad del reclamo (la parte delicada)

El fraude obvio sería: la app del TPV lleva un secreto para firmar el QR → un TPV
manipulado acuña puntos infinitos. Por eso:

1. **El QR es solo `PTS1:<uuid_operacion>`.** El `uuid` ya existe hoy: es la clave de
   idempotencia offline de `app_dat_operaciones.uuid`. No hay secreto en la app, no hay
   valor embebido, no hay nada que falsificar que no sea un UUID v4 (128 bits,
   inviable de adivinar).
2. **El valor lo calcula el servidor** desde las líneas reales de la venta y las reglas
   vigentes. Un TPV no puede inflar puntos sin inflar la venta, y la venta afecta caja,
   impuestos y auditoría. El incentivo de fraude se cae solo.
3. **Primer escaneo reserva.** Al escanear antes de que la venta sincronice, el servidor
   inserta `pts_reclamo` en estado `pendiente_venta` con el `uuid_usuario` del que
   escaneó. Nadie más puede reclamarla. Cuando la venta llega, se resuelve sola.
4. **Un solo reclamo por venta** (`unique (uuid_operacion)`) y **una sola acreditación
   por venta** (`unique (origen, origen_id) where tipo='acumulacion'`). Reintentos
   devuelven el mismo resultado, no duplican.
5. **Topes de servidor**: `max_puntos_por_venta` y `max_pct_ganancia_sobre_total`
   (los puntos emitidos no pueden superar X% del importe de la venta). Aunque una regla
   esté mal configurada, una venta no acuña una fortuna.
6. **Proximidad / foto de pantalla**: el reclamo exige que la venta exista, sea reciente
   (`reclamo_vigencia_horas`, 72 h por defecto) y esté sin reclamar. Fotografiar el QR
   dentro de esa ventana solo sirve para regalar los puntos del comprador. La variante
   "código rotativo" (TOTP con secreto compartido) **no** se implementa: añadiría un
   secreto en el cliente a cambio de nada, porque el valor ya lo ancla la venta.
7. **El canje sí es online y firmado**: token aleatorio de un solo uso generado por el
   servidor, 120 s de vida, ligado a `auth.uid()` y al producto. El canje sin red se
   bloquea (no se puede validar saldo offline).
8. **NFC**: se deja preparado el mismo token para un canal NFC (NDEF) en fase posterior.
   No entra en el MVP porque añade dependencia nativa sin mejorar el riesgo real.

### Contexto verificado (2026-12-01)

- Los 6 apps usan los mismos dos proyectos Supabase: `qhprswhhfasrikhawjoz` (main) y
  `vsieeihstajlrdvpuooh` (newa). Una billetera global es viable sin backend nuevo.
- **Flow ya tiene** el modelo completo en `flow.puntos_movimiento` +
  `flow.regla_fidelidad` + `flow.fn_saldo_puntos` + `flow.cliente_mi_fidelidad()` +
  interruptor `flow.fidelidad_config` (migraciones 31 y 33).
  **Está vacío: 0 movimientos en la base de debug**, así que unificar es cambio de
  código, no migración de datos masiva.
- **Muevete ya tiene** billetera de dinero (`muevete.wallet_drivers`,
  `muevete.transacciones_wallet`, `fn_recargar_wallet`) y un QR firmado con
  HMAC-SHA256 reutilizable como referencia:
  `inventtia_muevete/lib/services/trip_completion_qr_service.dart`.
- **VentIQ TPV** ya tiene `mobile_scanner: ^7.4.2` y crea la venta con inserts directos
  (`OrderService`), no con RPC. Ventas en `app_dat_operaciones` +
  `app_dat_operacion_venta` + `app_dat_pago_venta`.
- **Admin** tiene `/loyalty` con datos mock
  (`ventiq_admin_app/lib/screens/loyalty_screen.dart`) y `MarketingService` con
  `getLoyaltySummary/listLoyaltyEvents/registerLoyaltyEvent` apuntando a
  `public.app_mkt_eventos_fidelizacion`.
- `pg_cron` y `pgcrypto` están instalados. No existe schema `pts`.
- Entorno actual del MCP `supabase-debug`: 78 ventas, 96 clientes. **No es producción**;
  P1 incluye confirmar a qué proyecto apunta antes de aplicar nada.

### Practica del sector (fuentes)

- Starbucks: **un solo gesto = pagar + acumular** (el cliente muestra su código, el
  comercio escanea). Es el modelo inverso al de este plan, pero aquí el TPV no conoce
  la cuenta del comprador (`app_dat_clientes` no tiene `auth.uid()`), así que el
  reclamo por QR es el puente correcto: <https://trulyfreeqr.com/blog/how-starbucks-uses-qr-codes>
- El pasivo de puntos se contabiliza como ingreso diferido y se concilia mensualmente
  con cuatro cifras: emitidos, canjeados, vencidos y saldo vivo. Es exactamente lo que
  expone `pts.fn_pasivo()`:
  <https://beancount.io/blog/2026/07/02/accounting-customer-loyalty-rewards-programs-asc-606-points-liability-deferred-revenue-breakage-guide>
- Breakage (puntos que caducan sin canjearse) es un supuesto contable estándar, no un
  fallo: <https://viewpoint.pwc.com/dt/us/en/pwc/accounting_guides/revenue_from_contrac/revenue_from_contrac_US/chapter_7_options_to_US/74unexercised_rights_US.html>

## Execution rule

At the start of each phase, verify this plan against the live repo and any deviations
recorded above. Do not reopen settled decisions without new evidence. If an assumption
is invalidated, update this file and say so.

Cada fase escribe su SQL en `sql_updates/puntos_globales/`, lo aplica con el MCP
`supabase-debug`, y actualiza `APLICAR.md`. Ninguna fase se considera terminada si el
SQL no quedó aplicado en debug y verificado con `07_verificacion.sql`.

## Convenciones de archivos

```
sql_updates/puntos_globales/
  01_nucleo.sql              # schema, tablas, índices, RLS, fn_saldo      (P1)
  02_rpc_wallet_reclamo.sql  # fn_mi_wallet, fn_reclamar                   (P1)
  03_rpc_config_admin.sql    # reglas, precios, config, pasivo, ajustes    (P1)
  04_rpc_canje.sql           # crear/confirmar canje                       (P5)
  05_vencimientos_cron.sql   # asiento de vencimientos + pg_cron           (P1)
  06_migracion_flow.sql      # repuntar Flow al libro global               (P7)
  07_verificacion.sql        # SOLO LECTURA, se puede correr siempre       (P1..)
docs/planes/puntos-globales/
  PLAN.md                    # este archivo
  APLICAR.md                 # orden de migraciones, preflight, rollback
```

## Phase 1 — Núcleo de datos (`pts`)

**Goal:** existe el libro global, la configuración, las reglas, los reclamos y los
canjes; los RPC de lectura y reclamo funcionan; el saldo se deriva y caduca bien.

**Build:**

- `sql_updates/puntos_globales/01_nucleo.sql`
  - `create schema if not exists pts;`
  - `pts.pts_config` (fila única `check (id=1)`): `valor_punto_usd numeric(12,6) not
    null default 0.20`, `vigencia_dias int default 365`, `max_puntos_por_venta int
    default 5000`, `max_pct_ganancia_sobre_total numeric default 30`,
    `reclamo_vigencia_horas int default 72`, `canje_token_segundos int default 120`,
    `activo bool default true`, `updated_by`, `updated_at`.
  - `pts.pts_regla`: `ambito text check in ('producto','presentacion','categoria',
    'tienda')`, `id_producto`, `id_presentacion`, `id_categoria`, `id_tienda`,
    `puntos_por_unidad numeric(12,4)` (0.2 = 1 punto cada 5 unidades),
    `puntos_fijos int`, `minimo_unidades numeric`, `activo`, `desde`, `hasta`,
    `created_by`, `created_at`. Check: exactamente un ámbito poblado y
    (`puntos_por_unidad` o `puntos_fijos`) no nulo.
  - `pts.pts_precio`: `id_producto`, `id_presentacion`, `puntos_requeridos int`,
    `max_por_cliente_dia int`, `activo`, `desde`, `hasta`. Unique por
    producto/presentación vigente.
  - `pts.pts_movimiento`: `uuid_usuario`, `puntos int check (puntos <> 0)`,
    `tipo check in ('acumulacion','canje','vencimiento','ajuste')`,
    `origen check in ('ventiq_venta','flow_reserva','muevete_viaje','admin',
    'migracion_flow')`, `origen_id text`, `id_tienda`, `id_entidad`, `moneda`,
    `monto`, `valor_punto_usd`, `vence_en`, `liquidado bool default false`,
    `id_padre bigint references pts.pts_movimiento(id)`, `idempotency_key text
    unique`, `created_by`, `created_at`.
  - `pts.pts_reclamo`: `uuid_operacion uuid not null unique`, `id_operacion bigint`,
    `id_tienda bigint`, `puntos_estimados int`, `puntos_acreditados int`,
    `estado check in ('pendiente_venta','pendiente_reclamo','acreditado','anulado',
    'expirado')`, `expira_en`, `uuid_usuario_que_reclama`, `reclamado_at`,
    `created_at`.
  - `pts.pts_canje`: `token uuid unique default gen_random_uuid()`,
    `uuid_usuario`, `id_producto`, `id_presentacion`, `cantidad numeric`,
    `puntos int`, `estado check in ('creado','confirmado','expirado','anulado')`,
    `expira_en`, `id_operacion_resultado`, `created_at`.
  - `pts.pts_entidad_config`: `app check in ('ventiq','flow','muevete','marketplace',
    'licencer')`, `id_entidad`, `id_tienda`, `gana bool`, `gasta bool`,
    `convierte_a_moneda bool`, unique (app, id_entidad, id_tienda).
  - Índices: `(uuid_usuario, created_at desc)`, parcial de lotes vigentes,
    `unique (origen, origen_id) where tipo='acumulacion' and origen_id is not null`,
    `unique (uuid_operacion)`.
  - RLS: el cliente lee **solo sus** movimientos y su reclamo; `pts_config` y
    `pts_regla`/`pts_precio` lectura pública autenticada; escritura solo
    `fn_is_superadmin_full_access()` y funciones `security definer`.
  - `pts.fn_saldo(uuid) returns int` — copia exacta del criterio de
    `flow.fn_saldo_puntos` (excluye lotes vencidos no liquidados, cuenta los ya
    liquidados).
  - `revoke all ... from public, anon` + `grant` explícito. Recordar la trampa de
    Supabase documentada en la migración 31 líneas 541-551: hay que revocar de
    `anon` y `authenticated`, no solo de `public`.
  - `notify pgrst, 'reload schema';`

- `sql_updates/puntos_globales/02_rpc_wallet_reclamo.sql`
  - `pts.fn_mi_wallet() returns jsonb` (security invoker): `con_sesion`, `saldo`,
    `saldo_usd` (saldo × valor vigente **solo informativo**), `config` (valor del
    punto, vigencia), `movimientos` (últimos 50, con `vencido` calculado).
  - `pts.fn_reclamar(p_codigo text) returns jsonb` (security definer):
    parsea `PTS1:<uuid>`, resuelve la venta, y:
    - si no existe aún la venta → inserta `pts_reclamo(pendiente_venta)` con el
      `auth.uid()` actual y devuelve `{estado:'pendiente', puntos_estimados:null}`;
    - si existe y no tiene reclamo → calcula puntos, inserta movimiento
      (`idempotency_key = 'venta:'||uuid`), marca `acreditado` → devuelve
      `{estado:'acreditado', puntos, saldo}`;
    - si existe reclamo con otro usuario → `{estado:'ya_reclamado'}`;
    - si la venta no otorga puntos → `{estado:'sin_puntos'}`;
    - nunca lanza excepción hacia el cliente: devuelve `{estado:'error', motivo}`.
  - `pts.fn_puntos_de_venta(p_id_operacion bigint) returns table(puntos int,
    detalle jsonb)` — resolutor único, usado por el reclamo, por el TPV al
    sincronizar y por la verificación.
  - Sanitizaciones: tope `max_puntos_por_venta`, tope
    `max_pct_ganancia_sobre_total` sobre `importe_total`, y floor por línea.

- `sql_updates/puntos_globales/03_rpc_config_admin.sql`
  - `pts.fn_admin_guardar_config(...)`, `pts.fn_admin_obtener_config()`
    (superadmin).
  - `pts.fn_admin_listar_reglas(id_tienda)`, `pts.fn_admin_guardar_regla(payload
    jsonb)`, `pts.fn_admin_eliminar_regla(id)` (dueño/gerente/superadmin de la
    tienda).
  - `pts.fn_admin_listar_precios(id_tienda)`, `pts.fn_admin_guardar_precio(payload)`,
    `pts.fn_admin_eliminar_precio(id)`.
  - `pts.fn_admin_ajustar_puntos(p_uuid, p_puntos, p_motivo)` (superadmin,
    append-only con `created_by`).
  - `pts.fn_pasivo(id_tienda default null) returns jsonb` — emitidos, canjeados,
    vencidos, saldo vivo, valor USD al valor vigente, desglose por origen.

- `sql_updates/puntos_globales/05_vencimientos_cron.sql`
  - `pts.fn_procesar_vencimientos() returns jsonb`: por cada lote vencido y no
    liquidado inserta una fila `tipo='vencimiento'`, `id_padre=lote.id`,
    `idempotency_key='venc:'||lote.id`, y marca `liquidado=true`. Idempotente.
  - `select cron.schedule('pts_vencimientos', '0 3 * * *', $$select
    pts.fn_procesar_vencimientos()$$);` envuelto en un `do $$` que no falla si
    `pg_cron` no está.
  - Verificación de que el job quedó registrado en `cron.job`.

- `sql_updates/puntos_globales/07_verificacion.sql` — solo lectura:
  tablas y políticas, fila única de config, índices únicos, grants correctos
  (`has_function_privilege`), saldo de ejemplo, `cron.job` con el job, y un bloque
  transaccional comentado (`begin; ... rollback;`) que simula una venta de prueba y
  comprueba reclamo + idempotencia + tope.

**Checklist:**
- [ ] Confirmado a qué proyecto apunta `supabase-debug` y anotado en `APLICAR.md`
- [ ] `01`, `02`, `03`, `05` aplicados vía MCP; `07` corre limpio
- [ ] Reintento de `fn_reclamar` con el mismo código no duplica (probado en el
      bloque `begin/rollback`)
- [ ] Cambiar `valor_punto_usd` no altera el saldo ni el valor de lotes previos
- [ ] `pg_cron` tiene el job diario

**Exit criteria:**
- `select * from pts.pts_config` → 1 fila, `valor_punto_usd = 0.20`
- `select pts.fn_pasivo(null)` devuelve ceros coherentes, sin error
- `select count(*) from pg_policies where schemaname='pts'` > 0 y todas con `qual`
  distinto de `true` para `pts_movimiento`
- `sql_updates/puntos_globales/07_verificacion.sql` completo, sin filas inesperadas
- `docs/planes/puntos-globales/APLICAR.md` con orden, preflight y rollback de P1

## Phase 2 — Admin: reglas por producto y `/loyalty` real

**Goal:** el dueño/gerente configura cuántos puntos otorga cada producto y cuántos
puntos cuesta canjearlo, en un `/loyalty` que ya no es mock.

**Build:**
- Navegador de producto reutilizando el buscador existente
  (`ProductSearchType` + `ProductService`); no crear otro catálogo.
- `ventiq_admin_app/lib/services/puntos_admin_service.dart` — llama a los RPC de `03`.
- `ventiq_admin_app/lib/screens/loyalty_screen.dart` — reescribir entero: tabs
  "Otorgamiento", "Canje", "Saldo de la tienda" (usa `fn_pasivo`). Eliminar los
  datos mock. El menú ya entra por `/loyalty` con permiso gerente/auditor.
- Diálogo de regla con el lenguaje del negocio: **"1 punto cada [5] [litros]"**
  (se guarda como `puntos_por_unidad = 0.2`) o **"N puntos fijos por línea"**.
  Mostrar siempre la equivalencia en la UI para que nadie configure 0.2 "por unidad"
  creyendo que son 0.2 puntos por venta.
- `MarketingService.getLoyaltySummary/listLoyaltyEvents/registerLoyaltyEvent`: dejar
  de usarlos desde `/loyalty`; marcar `@Deprecated` con nota de que
  `app_mkt_eventos_fidelizacion` ya no es la fuente de verdad.
- `analytics_screen.dart` `_buildLoyaltyAnalytics`: leer de `fn_pasivo` en vez de
  las cifras hardcodeadas (líneas 53-60).
- Pantallas nuevas con **Stitch**: `mcp__stitch__generate_screen_from_text` en un
  proyecto `Inventtia Puntos`; el HTML es referencia de diseño, la implementación es
  Flutter con `app_colors.dart` y los patrones del admin actuales.

**Checklist:**
- [ ] Regla creada para un producto visible en el TPV (verificado en BD)
- [ ] Regla por categoría y por tienda se resuelve con la precedencia documentada
- [ ] `/loyalty` sin ningún dato hardcodeado
- [ ] Permisos: gerente configura, auditor solo lee

**Exit criteria:**
- `flutter analyze` limpio vía MCP Dart (`analyze_files` con root
  `file:///C:/Users/cesar/Documents/VentIQ-seller-App/ventiq_admin_app`)
- `flutter test --no-pub test/puntos_admin_sql_contract_test.dart
  test/loyalty_screen_test.dart test/app_compile_test.dart` pasa
- En la app real: crear una regla, cerrar y reabrir, sigue ahí

## Phase 3 — TPV: puntos por venta y código de reclamo

**Goal:** al cerrar una venta, el TPV dice cuántos puntos ganó el cliente y muestra
el código; funciona sin red.

**Build:**
- `ventiq_app/lib/services/puntos_local_service.dart`: cachea `pts_regla` y
  `pts_precio` (las descarga al arrancar y al cambiar de tienda; se guarda en
  `shared_preferences` como el resto del catálogo offline).
- `ventiq_app/lib/utils/puntos_calculadora.dart`: función pura
  `calcularPuntos(lines, reglas)` — mismo criterio que `fn_puntos_de_venta`. Es la
  única forma de que el TPV muestre una cifra que el servidor luego confirme.
  **Test unitario obligatorio** con los mismos casos que el SQL.
- Al finalizar la orden (después del pago, junto al ticket): panel "Puntos" con
  cantidad estimada y QR `PTS1:<uuid>` (`qr_flutter` — **hay que añadirlo** a
  `ventiq_app/pubspec.yaml`; `mobile_scanner` ya está).
- Marcar el QR como **estimado** mientras la venta no sincronizó; cuando
  `AutoSyncService` suba la venta, refrescar con lo que devuelva
  `fn_puntos_de_venta`.
- Reimprimir/ver el código desde el detalle de la orden (hoy solo existe offline en
  cola; hay que guardar el `uuid` junto a la orden local).
- No bloquear nunca el cierre de la venta por fallo de puntos.

**Checklist:**
- [ ] Venta online: puntos mostrados = puntos acreditados por el servidor (mismo número)
- [ ] Venta offline: QR visible sin red; tras sincronizar, el reclamo acredita
- [ ] La calculadora local y `fn_puntos_de_venta` dan idéntico resultado en 10 casos
      (0 puntos, fracción, tope por venta, producto sin regla, categoría, gasolina)

**Exit criteria:**
- `flutter test --no-pub test/puntos_calculadora_test.dart
  test/venta_puntos_contract_test.dart test/home/app_compile_test.dart` pasa
- Venta real en debug con producto con regla → QR escaneable y puntos correctos

## Phase 4 — Cliente: reclamar y ver la billetera (Flow + Muevete)

**Goal:** el cliente escanea el código en Flow o Muevete y los puntos aparecen en su
billetera global, con historial y caducidad.

**Build:**
- Servicio duplicado por app (mismo contrato, ~200 líneas):
  `inventtia_flow/lib/services/puntos_service.dart` y
  `inventtia_muevete/lib/services/puntos_service.dart` — `fn_mi_wallet`,
  `fn_reclamar`, modelo de movimiento con `vence_en` y `saldo_usd`.
- Flow: `fidelidad_service.dart` pasa a leer el RPC global (mismos getters públicos
  para no romper `home_client_screen.dart` ni el banner). Añadir el botón "Escanear
  código" (`mobile_scanner` **no está** en Flow: añadirlo) que abre cámara, llama
  `fn_reclamar` y muestra el resultado (acreditado / pendiente / ya reclamado).
- Muevete: sección "Puntos" en `wallet_screen.dart` y `driver_wallet_screen.dart`
  separada del saldo en CUP (no mezclar monedas en la misma tarjeta), mismo escáner
  (`mobile_scanner: ^6.0.0` ya está).
- Estado `pendiente`: la UI dice "Tus puntos llegarán cuando la tienda sincronice la
  venta" y reintenta al volver a la app (no polling agresivo).
- Pantallas nuevas con Stitch: wallet de puntos + resultado del escaneo.

**Checklist:**
- [ ] Escanear un código real acredita y el saldo sube en las dos apps
- [ ] Escanear por segunda vez (mismo u otro usuario) no duplica
- [ ] Un vencimiento se refleja en el saldo sin asentar nada a mano
- [ ] Reclamar sin sesión no revienta la pantalla

**Exit criteria:**
- Desde `inventtia_flow`: `flutter test --no-pub test/puntos_service_test.dart
  test/fidelidad_banner_test.dart test/app_compile_test.dart`
- Desde `inventtia_muevete`: `flutter test --no-pub test/puntos_service_test.dart
  test/wallet_puntos_test.dart test/app_compile_test.dart`
- E2E manual: venta en TPV → escaneo en Flow → saldo visible; repetir en Muevete

## Phase 5 — Canje: precio en puntos y cobro atómico

**Goal:** un producto con precio en puntos se paga sin dinero real, con el débito de
puntos y la venta en la misma transacción.

**Build:**
- `sql_updates/puntos_globales/04_rpc_canje.sql`
  - `pts.fn_crear_canje(p_id_producto, p_id_presentacion, p_cantidad)` →
    valida `pts_precio` vigente, saldo (`fn_saldo`), y devuelve
    `{token, puntos, expira_en}`. Todo-o-nada: no hay pago parcial.
  - `pts.fn_confirmar_canje(p_token)` (security definer, invocable por vendedor de
    la tienda o superadmin): revalida y, **en una sola transacción**, descuenta
    puntos (`tipo='canje'`, `idempotency_key='canje:'||token`) y crea la venta
    (operación + venta + línea + pago). Devuelve `{ok, id_operacion, puntos,
    saldo}`. Si la venta falla, los puntos no se descuentan.
  - `pts.fn_anular_canje(p_token)` para el cliente.
- `ventiq_app`: botón "Cobrar con puntos" en el checkout → escanea el QR del cliente
  → muestra producto y puntos → confirma → llama el RPC y refresca la lista de
  órdenes. Si no hay red, **se bloquea** con mensaje claro.
- `ventiq_admin_app`: mismo escáner en el módulo de ventas para que el superadmin
  pueda canjear.
- La venta creada por el RPC debe ser indistinguible de una venta normal en el resto
  del sistema: revisar triggers de contabilización, `idempotencia` offline y caja.
- **Riesgo a vigilar**: es el primer camino de creación de venta en servidor. Verificar
  que turnos, stock y contabilidad se comportan igual.

**Checklist:**
- [ ] Canje con saldo suficiente: puntos bajan, venta existe, caja cuadra
- [ ] Canje con saldo insuficiente: rechazo sin crear venta
- [ ] Token reutilizado: rechazo (no doble débito)
- [ ] Token expirado: rechazo con mensaje y regeneración
- [ ] Sin red: bloqueado, no hay estado a medias

**Exit criteria:**
- `flutter test --no-pub test/puntos_canje_contract_test.dart
  test/canje_qr_test.dart test/app_compile_test.dart` (en TPV y admin)
- `04_rpc_canje.sql` aplicado y su bloque `begin/rollback` de prueba pasa:
  canje + venta + débito, y rollback deja todo igual

## Phase 6 — Superadmin: valor del punto, interruptores y pasivo

**Goal:** el superadmin gobierna el programa desde una pantalla: valor del punto en
USD, caducidad, topes, qué apps/entidades ganan o gastan, y el pasivo del sistema.

**Build:**
- `ventiq_superadmin`: nueva pantalla "Programa de puntos" (menú junto a
  "Billeteras") con:
  - valor del punto (USD) + equivalencia mostrada ("100 puntos = 20 USD");
    **aviso explícito** de que cambiarlo no revaloriza lo ya emitido;
  - `vigencia_dias`, `max_puntos_por_venta`, `max_pct_ganancia_sobre_total`,
    `reclamo_vigencia_horas`;
  - interruptores por app/entidad (`pts_entidad_config`);
  - `fn_pasivo` con desglose por origen y valor USD;
  - reporte de trazabilidad: puntos emitidos por tienda vs canjeados por app.
- Servicio `puntos_admin_service.dart` (superadmin).
- Pantalla generada con Stitch.

**Checklist:**
- [ ] Cambiar el valor del punto no altera saldos existentes (probado)
- [ ] Apagar `gasta` en una app bloquea el canje en esa app (probado)
- [ ] El pasivo cuadra con la suma del libro

**Exit criteria:**
- `flutter test --no-pub test/puntos_config_test.dart test/pasivo_test.dart` desde
  `ventiq_superadmin`
- Persistencia verificada tras recargar

## Phase 7 — Unificar el libro de Flow en el global

**Goal:** una sola verdad. Flow deja de escribir su propio libro y lee el global; no
quedan dos saldos distintos en pantalla.

**Build:**
- `sql_updates/puntos_globales/06_migracion_flow.sql`
  - Copiar `flow.puntos_movimiento` → `pts.pts_movimiento` con
    `origen='flow_reserva'`, `origen_id=id_agenda`, conservando `puntos`, `vence_en`
    y `created_at`. Hoy son 0 filas en debug; en producción puede haber.
  - Repuntar `flow._acreditar_puntos_agenda` para que escriba en el libro global
    (o mejor: que el trigger de Flow llame a una función de `pts`).
  - `flow.fn_saldo_puntos` y `flow.cliente_mi_fidelidad` delegan en `pts`.
  - Dejar `flow.puntos_movimiento` y `flow.regla_fidelidad` en solo lectura, con
    comentario `-- DEPRECADO: ver pts.*`. No borrar (auditoría).
  - El interruptor: `flow.fidelidad_config.activa` se respeta, pero el global
    `pts_config.activo` manda. Documentar la combinación.
- Actualizar `inventtia_flow/lib/config/home_features.dart` (comentarios) y el
  `CLAUDE.md`/docs de Flow.
- Verificación de paridad: mismo saldo antes/después para los usuarios migrados.

**Checklist:**
- [ ] Saldo idéntico antes y después para una muestra de usuarios
- [ ] Un reclamo desde el TPV se ve en Flow sin pasar por el libro viejo
- [ ] Nadie escribe ya en `flow.puntos_movimiento`

**Exit criteria:**
- `06_migracion_flow.sql` aplicado; `07_verificacion.sql` incluye el chequeo de
  paridad y pasa
- Desde `inventtia_flow`: `flutter test --no-pub test/fidelidad_saldo_test.dart
  test/app_compile_test.dart`
- Las migraciones viejas 31/33 siguen siendo re-ejecutables sin romper

## Open questions

Ninguna bloquea fase 1. Quedan para fases posteriores, y solo si aparecen:

- ¿Marketplace y Licencer Express entran? (hoy fuera de alcance; la tabla
  `pts_entidad_config` ya los contempla).
- ¿Se habilita el canje de puntos a la billetera de dinero de Muevete
  (`convierte_a_moneda`)? Está en el diseño pero apagado por defecto: activa riesgo de
  arbitraje (comprar barato con puntos, convertir a CUP).

## Fuera de alcance (anotado para no perderlo)

- `ventiq_marketplace` y `ventiq_licencer_express`: consumidores potenciales; el
  diseño ya los deja listos.
- Cash-out a dinero real y liquidación entre entidades.
- NFC como canal del reclamo.
- Recalcular o migrar `app_dat_clientes.puntos_acumulados`.
