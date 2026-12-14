# Catálogo de la difusión por almacén/ubicación — plan de implementación

Ruta afectada: `/wapi-notifications` → `WapiProductSelectorScreen` → `wapi-send-products`
y `wapi-cron-dispatch`.
Plan hermano: `docs/planes/notificacion-clientes/PLAN.md` (endurecimiento del módulo).
Este plan **no reabre** sus decisiones (seguridad, paginación C9, tutorial, rediseño);
solo sustituye la fuente de datos del catálogo.

## Goal

Hoy el selector llama a `get_productos_marketplace` —una RPC del marketplace que exige
`mostrar_en_catalogo`, filtra por `layout_catalogo` y resuelve el precio por
`created_at`— y `wapi-send-products` vuelve a resolver precio y stock por su cuenta
(histórico de precios y suma cruda de `cantidad_final`). Al terminar este plan existe
**una sola RPC**, `fn_wapi_catalogo_tienda`, que para una tienda y un alcance
(toda la tienda / almacén / ubicación) devuelve los productos vendibles con **precio
vigente**, **promoción resuelta**, **cantidad en el alcance** (texto mixto por
presentación) y `total_count`, paginada. El selector del admin la usa con un selector
de almacén/ubicación y las edge functions usan la misma RPC para el caption y el
resumen, de modo que lo que se ve en pantalla y lo que se envía es el mismo dato.

**Non-goals:** no se toca `get_productos_marketplace*` ni el catálogo del marketplace;
no se toca el TPV, las listas de precios por TPV ni `fn_resolver_precio_tpv`; no se
cambia la lógica de envío, reintentos, idempotencia, chunking ni recuperación de
sesión; no se recalculan ventas, pagos, costos ni liquidaciones; no se implementa
"alcance dinámico" (la programación sigue guardando ids de producto).

## Progress

| Phase | Status |
|---|---|
| 1. RPC + columnas de alcance (SQL, newa) | done |
| 2. Edge functions (`wapi-send-products`, `wapi-cron-dispatch`) | done (código + tests; dry-run real pendiente de despliegue) |
| 3. Admin Flutter (selector, modelos, programación) | done (analyze + tests; prueba visual pendiente) |
| 4. Unificar avisos de agotado con la misma RPC (opcional) | not started |

Current phase: 2/3 verificación · Recommended next: pase a main (§ Pase a main) o fase 4
> Executing agent: update this table at the end of your run and note any
> deviation from the plan in one line each, below this block.

## Estado de ejecución (2026-12-14)

- **Fase 1 — hecha y aplicada en newa.** Las dos migraciones están aplicadas;
  `verificar_catalogo_tienda.sql` da **15/15 OK, 0 FALLA** y los fixtures con
  `ROLLBACK` **7/7**. Paridad medida: precio **0/134** discrepancias contra
  `app_v_precio_venta_base_vigente`; stock **0/134** contra
  `fn_stock_saldos_presentacion`; `total_count` = 134; `solo_disponibles` = 62
  filas y 0 con `tiene_stock=false`; guard 42501 con usuario de otra tienda;
  alcance ajeno 22023.
- **Rendimiento.** La primera versión calculaba precio/promo/stock/presentación
  sobre TODO el catálogo filtrado antes del `LIMIT`; se reestructuró en
  `prods → filtrados (filtros + total_count) → pagina → SELECT final`. En newa
  (tienda 42, página 20) el LATERAL de stock bajó de `loops=134` a `loops=20`,
  y la llamada de ~27 ms a **~22 ms en frío / mediana 7,9 ms en régimen**.
- **Fase 2 — código hecho y probado sin red.** `wapi_caption.ts` +
  `wapi_caption_test.mjs`: **34/34**. La RPC se validó contra newa con filas
  reales. **No desplegado** (no hay Supabase CLI ni Deno en la máquina); el
  dry-run real, el troceo con alcance y la reanudación quedan como puerta
  manual en `DEPLOY_CATALOGO_ALMACEN.md`. newa tiene 0 sesiones WAPI, así que
  el dry-run ni siquiera tendría sesión hasta sembrar un fixture.
- **Fase 3 — código hecho.** `analyze_files` sobre los archivos de la fase:
  **No errors**. Tests vía runner MCP: **+51 All tests passed**
  (`wapi_product_selector_paginacion_test`, `wapi_catalogo_service_test`,
  `wapi_envio_tanda_card_test`, `no_mock_data_contract_test`,
  `app_compile_test`). `flutter test` por pwsh no arranca en esta sesión por el
  lockfile del SDK fuera del workspace (bloqueo de entorno, no de código);
  queda pendiente la prueba visual/manual en newa.

### Desviaciones aceptadas en la ejecución

- **D-1 ·** El modo `p_ids` también exige `deleted_at IS NULL`: no se anuncia un
  producto borrado. No filtra `es_vendible` ni imagen (eso lo decide el
  llamador), como pedía el plan.
- **D-2 ·** `promo_requiere_medio_pago` pliega
  `requiere_medio_pago OR id_medio_pago_requerido IS NOT NULL`; es la conjunción
  exacta que exige `promo_incondicional`.
- **D-3 ·** `promo_precio_*` se calcula para cualquier promo de descuento
  (también condicionada); quien decide aplicarlo es `promo_incondicional`. El
  mensaje nunca aplica una promo condicionada.
- **D-4 ·** `stock_desglose` incluye además `sku_codigo` (clave que ya usan los
  helpers vivos de stock).
- **D-5 ·** `p_offset` se sanea a `>= 0` (un offset negativo rompe PostgreSQL).
- **D-6 ·** Las fixtures de "Agotado" fuerzan `cantidad_final = 0` con
  `session_replication_role = replica` para no disparar los triggers de aviso
  de agotado; todo dentro del `ROLLBACK`.
- **D-7 ·** La edge function manda **los 10 argumentos** de la RPC (los
  defaults explícitos), para que PostgREST no confunda "default omitido" con
  "función inexistente" y apague el catálogo nuevo en silencio.
- **D-8 ·** El mapeo fila→`ProdInfo` vive en `_shared/wapi_caption.ts`
  (`mapearCatalogoRpc`), no en `index.ts`, para que el contrato de columnas
  esté cubierto por los tests de Node.
- **D-9 ·** Productos con `deleted_at` ya no se anuncian: la RPC los omite en
  modo ids y el envío los descarta con `PRODUCTO_NO_ENCONTRADO`. Antes se
  enviaban.
- **D-10 ·** `saveProgramacion` reintenta el guardado quitando columnas
  ausentes de una en una (`solo_disponibles`, luego `id_almacen`/
  `id_ubicacion`), igual que el patrón previo.

## Decisions & context

- **D1 · Alcance.** La RPC recibe `p_id_almacen` y `p_id_ubicacion` nullables; ambos
  null = toda la tienda (todas las ubicaciones de todos los almacenes no borrados).
  El selector arranca en "Toda la tienda" (paridad con lo que se anunciaba antes) y
  permite acotar a un almacén y, dentro, a una ubicación.
  *Rechazado:* usar `app_dat_tienda.layout_catalogo` como default (solo 13 de 154
  tiendas en producción lo tienen → dos comportamientos según la tienda) y obligar a
  elegir almacén (rompe las programaciones existentes).
- **D2 · Cantidad.** El caption muestra el texto mixto por presentación
  (`fn_formatear_stock_mixto`: "2 Cajas + 3 Unidades"); el selector muestra además el
  equivalente en unidad base. *Rechazado:* sumar `cantidad_final` cruda (mezcla cajas
  con unidades, es el bug actual) y mostrar solo la base (sugiere unidades sueltas
  que no se venden así).
- **D3 · Promociones.** La RPC resuelve **una** promo (prioridad: producto >
  categoría > subcategoría > global, la más reciente) y el mensaje solo aplica el
  precio promocional si es **incondicional** (sin `min_compra > 1` ni medio de pago
  requerido). Una promo condicionada se muestra como etiqueta, nunca como precio.
  *Rechazado:* aplicar siempre la promo (el catálogo no es una compra) y dejarlo para
  fase 2 (el usuario lo pidió en el alcance).
- **D4 · Despliegue.** El SQL es aditivo y va primero. La edge function tolera que la
  RPC no exista (`PGRST202`) y cae al camino actual con un warning alto; así un orden
  de despliegue equivocado no deja la difusión caída. Mismo patrón que
  `solo_disponibles`.
- **D5 · Selección.** Sigue siendo por **ids explícitos** (snapshot en
  `app_wapi_programacion_producto`), con un botón "Seleccionar todo (N)" que trae los
  ids del alcance. El alcance elegido se persiste en `app_wapi_programacion` y en cada
  fila de `app_wapi_envio_log`, para que una reanudación use el mismo alcance aunque
  la app se haya reiniciado. *Rechazado:* alcance dinámico resuelto al enviar (cambia
  el modelo del log y de la reanudación).
- **D6 · Precio vigente.** `app_v_precio_venta_base_vigente` (`CURRENT_DATE` + id
  mayor), no `created_at` ni `fecha_hasta` a mano. Una fila por producto (variante
  base 0); las variantes quedan fuera del alcance de la difusión.
- **D7 · Una fila por producto.** El join de subcategorías puede duplicar filas (hoy
  obliga a deduplicar en Dart y hace que `offset` se salte productos). La RPC elige
  **una** subcategoría determinista (`menor sc.id`) y cae a `p.id_categoria`; así
  `total_count` es exacto y la paginación estable (`ORDER BY denominacion, id`).
- **D8 · Stock desconocido ≠ agotado.** Sin filas de inventario en el alcance,
  `stock_conocido = false` y el caption omite el semáforo (la política del `null`
  actual). "Agotado" solo cuando hay filas y la cantidad es 0.
- **D9 · Tope de selección.** Aviso a partir de 150 productos y bloqueo a partir de
  300 (`kMaxProductosDifusion`), por riesgo de ban y tamaño del resumen. Es una regla
  de cliente; el backend no la impone.
- **D10 · Guard de la RPC.** `SECURITY DEFINER`, `search_path` fijo, `EXECUTE` solo
  para `authenticated` y `service_role` (`anon` revocado). Si `auth.uid()` no es null,
  exige `fn_user_can_access_tienda(p_id_tienda)`; si es null (service_role o SQL
  directo) no exige usuario, porque `anon` no puede ejecutarla. No se usa
  `check_user_has_access_to_tienda` porque lanza para service_role.
- **Contexto de código:** `wapi-send-products/index.ts` → `loadProductInfo` (~637),
  `buildCaption` (~478), `buildSummaryMessages` (~530), `handleSendProducts` (~2648);
  `wapi-cron-dispatch/index.ts` → `cargarProgramacion` y payload (~135-304);
  `wapi_product_selector_screen.dart` (helpers puros `WapiPaginacion`,
  `wapiFusionarSinDuplicados`); `wapi_notification_service.dart`
  (`sendProductsNow`, `resumeTanda`, `saveProgramacion`); `wapi_schedule_config_screen.dart`.
- **Contexto SQL (newa):** `fn_stock_saldos_presentacion(producto, almacen, ubicacion,
  incluir_cero)` (STABLE, sin lotes y con lotes), `fn_formatear_stock_mixto(desglose,
  abreviar, vacio)`, `app_v_precio_venta_base_vigente`, `app_mkt_promociones` +
  `app_mkt_promocion_productos` + `app_mkt_tipo_promocion`, `fn_presentaciones_producto`.
  `app_mkt_tipo_promocion` está vacía en newa: los ids de tipo se mapean por número
  (1,10 = %; 2-7,11 = monto; 8 = recargo monto; 9 = recargo %), igual que
  `ventiq_app/lib/utils/promotion_rules.dart`.
- **Entornos:** newa = 14 tiendas (`supabase-debug`, se puede escribir y probar);
  main ≈ 154 (`supabase`, solo lectura por MCP). Todo DDL y prueba con datos va por
  `supabase-debug`. A main se le entregan **archivos SQL**, no ejecuciones.

## Execution rule

At the start of each phase, verify this plan against the live repo and any deviations
recorded above. Do not reopen settled decisions without new evidence. If an assumption
is invalidated, update this file and say so. No phase deja el repo en rojo.

## Phase 1 — RPC + columnas de alcance (SQL, newa)

**Goal:** `fn_wapi_catalogo_tienda` existe en newa, devuelve el contrato acordado con
precio/stock/promo correctos en los tres alcances, y el SQL queda listo para main.

**Build:**

- `ventiq_admin_app/supabase/migrations/20261214_wapi_catalogo_tienda.sql`
  - `create or replace function public.fn_wapi_catalogo_tienda(...)` exactamente con
    la firma y columnas del contrato de abajo, `SECURITY DEFINER`,
    `set search_path = public, pg_catalog`, comentario de cabecera con la semántica.
  - `revoke all on function ... from public, anon;`
  - `grant execute on function ... to authenticated, service_role;`
- `ventiq_admin_app/supabase/migrations/20261214_wapi_alcance_difusion.sql`
  - `alter table public.app_wapi_programacion add column if not exists id_almacen bigint references app_dat_almacen(id), add column if not exists id_ubicacion bigint references app_dat_layout_almacen(id);`
  - lo mismo en `app_wapi_envio_log` (para reanudar con el mismo alcance).
  - índices `(id_almacen)`, `(id_ubicacion)` solo si el plan de ejecución los pide.
- `ventiq_admin_app/lib/sql/wapi/verificar_catalogo_tienda.sql` — solo lectura:
  existencia/firma, privilegios, paridad de precio con la vista, paridad de stock con
  `fn_stock_saldos_presentacion`, coherencia almacén ≥ ubicación, `total_count` exacto,
  guard que deniega otra tienda (transacción con `request.jwt.claims` + rollback),
  y `anon` sin `EXECUTE`.
- `ventiq_admin_app/lib/sql/wapi/probar_catalogo_tienda_rollback.sql` — fixtures de
  promo (porcentaje, monto, condicionada, global) y de dos almacenes/ubicaciones,
  todo dentro de `begin; ... rollback;`.
- `ventiq_admin_app/lib/sql/wapi/rollback/20261214_wapi_catalogo_tienda_rollback.sql`
  (`drop function`; las columnas no se sueltan: son aditivas y nullable).

**Contrato de la RPC (fijado; no improvisar en la fase):**

```sql
fn_wapi_catalogo_tienda(
  p_id_tienda       bigint,
  p_id_almacen      bigint   default null,
  p_id_ubicacion    bigint   default null,
  p_ids             bigint[] default null,
  p_busqueda        text     default null,
  p_id_categoria    bigint   default null,
  p_solo_disponibles boolean  default false,
  p_solo_con_imagen  boolean  default false,
  p_limite          integer  default 50,
  p_offset          integer  default 0
)
returns table (
  id_producto bigint, sku text, denominacion text, descripcion text, imagen text,
  id_categoria bigint, categoria_nombre text,
  id_subcategoria bigint, subcategoria_nombre text,
  presentacion_base text,
  precio_cup numeric, precio_usd numeric,
  promo_id bigint, promo_nombre text, promo_codigo text, promo_tipo text,
  promo_valor numeric, promo_min_compra numeric, promo_requiere_medio_pago boolean,
  promo_precio_cup numeric, promo_precio_usd numeric, promo_incondicional boolean,
  cantidad numeric, cantidad_base numeric, stock_texto text, stock_desglose jsonb,
  stock_conocido boolean, tiene_stock boolean,
  total_count bigint
)
```

Semántica obligatoria:

1. **Guard (D10).** Si `auth.uid() is not null and not fn_user_can_access_tienda(...)`
   → `raise exception ... using errcode='42501'`.
2. **Validación de alcance.** `p_id_almacen` debe pertenecer a la tienda;
   `p_id_ubicacion` debe pertenecer al almacén indicado (o a la tienda si no hay
   almacén). Si no, `22023` con mensaje explícito. Esto evita leer stock de otra tienda.
3. **Modo ids (`p_ids is not null`).** Ignora búsqueda, categoría, filtros y
   paginación; devuelve las filas de esos ids, en el orden del array
   (`array_position`), omitiendo ids de otra tienda; `total_count` = filas devueltas;
   tope de seguridad 500.
4. **Modo listado.** Filtros: `p.id_tienda = p_id_tienda`, `p.deleted_at is null`,
   `p.es_vendible`, categoría, `p_solo_con_imagen`, búsqueda `unaccent` sobre
   denominación/descripción/sku/código/categoría/subcategoría, y
   `p_solo_disponibles` con el **pre-filtro barato**: `EXISTS` de la última fila por
   `(producto, variante, opción, presentación, ubicación, lote)` con
   `cantidad_final > 0` dentro del alcance. Orden `denominacion, id`;
   `total_count = count(*) over()`; `p_limite` saneado a `[1..200]`.
5. **Precio.** `left join app_v_precio_venta_base_vigente`, `coalesce(precio_venta_cup,0)`
   y `precio_venta_usd`. Sin fila vigente → 0 / null (el selector oculta, el caption
   omite el precio).
6. **Stock exacto por fila.** `fn_stock_saldos_presentacion(p.id, p_id_almacen,
   p_id_ubicacion, true)` en LATERAL: `cantidad = sum(saldo)`,
   `cantidad_base = sum(equivalente_base)`, `stock_conocido = count(*) > 0`,
   `stock_desglose` = filas con `saldo <> 0` (id_presentacion, nombre, cantidad,
   factor_rel, es_base, nivel, equivalente_base),
   `stock_texto = fn_formatear_stock_mixto(desglose,false,null)` si hay filas,
   `'Agotado'` si conoce y no hay, `null` si desconoce. `tiene_stock = cantidad_base > 0`.
   La garantía final de "solo disponibles" la da el envío, que vuelve a filtrar con
   este mismo dato.
7. **Promo.** `distinct on (id_producto)` sobre promos activas de la tienda
   (`estado`, `fecha_inicio <= now()`, `fecha_fin is null or >= now()`) que casen por
   `pp.id_producto`, `pp.id_categoria = p.id_categoria`, `pp.id_subcategoria` del
   producto o `pr.aplica_todo`, ordenando por prioridad 1..4, `fecha_inicio desc nulls
   last`, `id desc`. `promo_tipo` por id (1,10='porcentaje'; 2-7,11='monto'; 8/9 =
   'recargo_*'); `promo_precio_*` solo para tipos de descuento
   (`round(base*(1-v/100))` o `greatest(round(base-v),0)`, también en USD);
   `promo_incondicional = descuento and coalesce(min_compra,0) <= 1 and not
   requiere_medio_pago and id_medio_pago_requerido is null`.
8. **Presentación base** con `app_dat_producto_presentacion` + `app_nom_presentacion`
   (`order by es_base desc nulls last, id`), sin recursión.
9. **Una fila por producto (D7).** Subcategoría/categoría por LATERAL
   `order by sc.id limit 1`, con fallback a `p.id_categoria` y su denominación.

**Checklist:**

- [ ] Migración de la RPC escrita y aplicada en newa por `supabase-debug`.
- [ ] Migración de columnas aplicada (idempotente, se puede re-ejecutar).
- [ ] Scripts de verificación y de fixtures con rollback escritos y ejecutados.
- [ ] `EXPLAIN (ANALYZE, BUFFERS)` de una página de 20 con y sin
  `solo_disponibles` en la tienda 42 (134 productos) y en la tienda 4 (2 almacenes,
  `layout_catalogo=3`); anotar tiempos en este plan.
- [ ] Sin `auth.uid()`, la RPC responde (service_role); con un uuid de otra tienda,
  deniega.

**Exit criteria:**

- `select * from fn_wapi_catalogo_tienda(42, null, null, null, null, null, false, false, 5, 0)`
  devuelve 5 filas con `total_count` = productos vendibles de la tienda 42 y
  `stock_texto` no nulo cuando hay inventario.
- Para un producto con stock, `cantidad_base` coincide con
  `sum(equivalente_base)` de `fn_stock_saldos_presentacion`.
- `precio_cup` coincide con `app_v_precio_venta_base_vigente` en una muestra de 5.
- Alcance: `almacén` ≤ `toda la tienda`; `ubicación` ≤ `almacén`.
- El script `verificar_catalogo_tienda.sql` termina sin filas `FALLA`.
- Los dos `.sql` de `migrations/` son idempotentes (aplicar dos veces no falla).

## Phase 2 — Edge functions

**Goal:** `wapi-send-products` resuelve nombre, precio, promo y stock desde
`fn_wapi_catalogo_tienda`, con el alcance del envío, y `wapi-cron-dispatch` transporta
ese alcance desde la programación. Si la RPC no existe, sigue funcionando con el
camino actual y lo dice.

**Build (`ventiq_admin_app/supabase/functions/`):**

- `wapi-send-products/index.ts`
  - `SendBody`: `id_almacen?: number|null`, `id_ubicacion?: number|null`. Validados
    contra `ses.id_tienda` en `handleSendProducts` (400 con mensaje claro si no).
  - `dispatchProducts`/`dispatchArgs`: `idAlmacen`, `idUbicacion`; se propagan a
    `reinvokeRemaining` y `encolarResumen` (si no, el chunk siguiente perdería el
    alcance).
  - `loadProductInfo(admin, idTienda, ids, alcance)`:
    1. `admin.rpc("fn_wapi_catalogo_tienda", { p_id_tienda, p_id_almacen, p_id_ubicacion,
       p_ids: ids, p_solo_disponibles: false })`.
    2. Si el error es "función inexistente" (`PGRST202` o mensaje
       `Could not find the function` / `does not exist`), `console.warn` **una vez por
       worker** y llamar a `loadProductInfoLegacy` (el cuerpo actual, movido tal cual).
    3. Mapear a `ProdInfo`: `precio` (CUP), `precioUsd`, `stock` (cantidad_base),
       `stockTexto`, `stockConocido`, `promo` (descriptor + precios), `presentacion`,
       `categoria`.
  - `ProdInfo`: añadir `precioUsd`, `stockTexto`, `stockConocido`, `promo`.
  - `buildCaption`:
    - Semáforo sobre `cantidad_base`/`tiene_stock`; si `stockConocido = false`, sin
      semáforo (política D8).
    - Cantidad: `stockTexto` si viene; si no, el `formatQty(stock)` actual (fallback).
    - Precio: `💰 $<precio> CUP`; con promo incondicional,
      `💰 $<promo> CUP` y línea `🏷️ <promo_nombre o -N%> · antes $<precio>`.
      Con promo condicionada, solo `🏷️ <nombre> (mín. <min_compra>)`, sin cambiar precio.
    - Placeholders nuevos **aditivos** (los templates viejos no cambian):
      `{precio_promocional}`, `{promocion}`, `{stock_texto}`, `{stock_base}`.
  - `buildSummaryMessages`: línea
    `🟢 *Nombre* · <stock_texto recortado a 30> · 💰 $<precio>` y
    `(antes $<regular>)` si hay promo incondicional. Mantener `SUMMARY_MAX_CHARS`.
  - `app_wapi_envio_log`: insertar `id_almacen`/`id_ubicacion` en
    `prepararProducto` y `registrarPendientesPares`; al reanudar sin alcance en el
    body, leerlo de la primera fila de log (`resume_log_ids`).
  - `dry_run`: añadir `catalogo_fuente: "rpc"|"legacy"` y
    `alcance: { id_almacen, id_ubicacion }`; `productos_stock_desconocido` pasa a
    contarse con `stockConocido`.
- `wapi-cron-dispatch/index.ts`
  - `COLS_PROG_BASE` + `id_almacen, id_ubicacion` con el mismo blindaje que
    `solo_disponibles` (dos selects + warning si faltan).
  - Validar que el alcance guardado sigue perteneciendo a la tienda; si no, enviar con
    alcance null y `console.warn` (no se salta la difusión).
  - Pasar `id_almacen`/`id_ubicacion` al payload de `wapi-send-products`.

**Checklist:**

- [ ] Función desplegada en newa con el alcance y el fallback.
- [ ] `dry_run` con la RPC presente: captions con cantidad mixta y promo.
- [ ] Fallback probado de verdad: `drop function fn_wapi_catalogo_tienda(...)` en
      newa, repetir `dry_run` (`catalogo_fuente = "legacy"`), y volver a crear la
      función desde el `.sql`; repetir `dry_run` (`"rpc"`).
- [ ] Chunking: con 2 destinos y 30 productos, el chunk 2 conserva alcance y resumen.
- [ ] `resume_log_ids`: reanudar sin `id_almacen` en el body usa el de los logs.

**Exit criteria:**

- `dry_run` por la tienda 42 devuelve `productos_resueltos = productos`, sin
  `productos_sin_info`, y al menos un caption con "Cajas"/"Unidades" y otro con
  promo (fixture de newa, luego rollback).
- Un envío real corto (1 producto × 1 grupo de prueba, delay 5-6 s) sale con el
  caption nuevo y su fila de log lleva el alcance.
- Sin la RPC, el envío sigue saliendo (fallback) y el log de la edge function avisa.

## Phase 3 — Admin Flutter

**Goal:** el selector lista por tienda/almacén/ubicación desde la RPC nueva, muestra
promo y cantidad, permite "Seleccionar todo (N)" con tope, y el alcance viaja y se
persiste en la programación.

**Build (`ventiq_admin_app/lib/`):**

- (nuevo) `models/wapi_catalogo_producto.dart` — parseo tolerante de la fila de la RPC
  (`num?` en todos los importes), `promo` como objeto, `stockDesglose` opcional.
- (nuevo) `services/wapi_catalogo_service.dart` — `listar({idTienda, idAlmacen,
  idUbicacion, busqueda, soloDisponibles, soloConImagen, limit, offset})` y
  `resolverIds(...)` para "seleccionar todo"; devuelve `items` + `totalCount`.
- `screens/wapi_product_selector_screen.dart` — retirar
  `marketplace_product_service.dart`; cabecera con "Alcance: [Toda la tienda ▾]
  [Almacén ▾] [Ubicación ▾]"; `WapiPaginacion` pasa a usar `totalCount`
  (`hayMas = items.length < totalCount`), conservando los helpers puros y su test;
  tarjeta con precio tachado + precio promo + chip de promo + cantidad mixta +
  equivalente base; cambiar de alcance **limpia la selección** con aviso;
  "Seleccionar todo (N)" llama `resolverIds` con `p_limite = min(N, tope+1)` y aplica
  D9 (aviso 150, bloqueo 300).
- `WapiProductSelection`: añadir `idAlmacen`, `idUbicacion`.
- `models/wapi_programacion.dart` — `idAlmacen`, `idUbicacion` en el modelo y en
  `toDbMap()`; `fromJson` tolerante (columnas ausentes = null).
- `services/wapi_notification_service.dart`
  - `saveProgramacion`/`getProgramacion`: persistir/leer el alcance con el mismo
    patrón tolerante que `solo_disponibles` (si falta la columna, guardar sin ella y
    avisar una vez).
  - `sendProductsNow`/`resumeTanda`: parámetros opcionales `idAlmacen`, `idUbicacion`.
- `screens/wapi_schedule_config_screen.dart` — pasar el alcance al selector y a
  `saveProgramacion`; mostrar el alcance en la tarjeta "Productos".
- `screens/wapi_notifications_screen.dart` — pasar el alcance del selector a
  `sendProductsNow`; el texto de confirmación menciona el alcance.
- `models/wapi_envio_log.dart` — leer `id_almacen`/`id_ubicacion` si vienen (la
  consulta ya es `select()`); mostrarlo en la tarjeta de tanda es opcional.
- `test/wapi_product_selector_paginacion_test.dart` — adaptar al modelo nuevo y a
  `totalCount`; añadir tests de selección total/tope y de limpieza al cambiar alcance.
- (nuevo) `test/wapi_catalogo_service_test.dart` — params, parseo de promo/stock y
  `totalCount`.

**Checklist:**

- [ ] Selector con alcance y datos de la RPC nueva.
- [ ] Programación guarda y recupera alcance (con fallback si la migración no está).
- [ ] Envío manual y reanudación mandan alcance.
- [ ] Tests nuevos y existentes en verde; `analyze_files` sin errores.

**Exit criteria:**

- `dart analyze` (vía `mcp__dart__analyze_files` en `ventiq_admin_app`) sin errores.
- `flutter test --no-pub test/wapi_product_selector_paginacion_test.dart
  test/wapi_catalogo_service_test.dart test/wapi_envio_tanda_card_test.dart
  test/app_compile_test.dart` pasa.
- Manual en newa (tienda 42): cambiar de "Toda la tienda" a un almacén cambia la
  cantidad mostrada, "Seleccionar todo" respeta el tope y la programación reabre con
  el mismo alcance.

## Phase 4 — Unificar avisos de agotado (opcional, recomendado)

**Goal:** `wapi-notify-agotado` deja de resolver precio por `max(id)` y stock con
`fn_wapi_agotado_stock_total`; usa `fn_wapi_catalogo_tienda` en modo ids con alcance
null. El mensaje gana la cantidad mixta y el precio vigente.

**Build:** `wapi-notify-agotado/index.ts` → sustituir las dos consultas (~525-548) por
la RPC; fallback al camino actual si la RPC no existe. No cambiar plantilla por
defecto ni la lógica del trigger.

**Exit criteria:** un aviso de agotado de prueba en newa muestra el precio vigente y
la cantidad del alcance de tienda; sin la RPC, sigue funcionando.

## Riesgos y mitigaciones

- **Rendimiento del stock por fila.** `fn_stock_saldos_presentacion` es por producto;
  con páginas de 20-50 es aceptable. Si `EXPLAIN` muestra un problema, la salida es un
  índice `(id_producto, id_ubicacion, id desc)` o materializar la última fila por
  combo, no reescribir la semántica. Medir en la fase 1 antes de optimizar.
- **Promos vacías en newa.** Los fixtures con rollback son obligatorios; no dar por
  buena una promo sin probarla.
- **Duplicados de subcategoría.** Resuelto por D7; el test de `total_count` lo cubre.
- **Alcance perdido al reanudar.** Resuelto con columnas en `app_wapi_envio_log`; si
  no se aplican, la reanudación cae a tienda completa (documentado en el log).
- **Orden de despliegue.** SQL aditivo + fallback en la función: cualquier orden
  funciona. La app va al final; sin ella nadie llama a la RPC.
- **Seguridad.** La RPC no abre una vía nueva: `anon` revocado, guard por tienda,
  `search_path` fijo. S5/S8 del plan hermano siguen pendientes y fuera de alcance.

## Pase a main

Receta completa (archivos, orden, comandos, verificación y puertas manuales):
`docs/planes/notificacion-clientes/DEPLOY_CATALOGO_ALMACEN.md`.

Orden (todo aditivo; si algo falla, se detiene y se reporta):

1. `ventiq_admin_app/supabase/migrations/20261214_wapi_catalogo_tienda.sql`
2. `ventiq_admin_app/supabase/migrations/20261214_wapi_alcance_difusion.sql`
3. Desplegar `wapi-send-products` y `wapi-cron-dispatch` en el proyecto de main.
4. Publicar `ventiq_admin_app`.
5. Verificación de solo lectura en main:
   - `select p.proname, pg_get_function_identity_arguments(p.oid) from pg_proc p where p.proname='fn_wapi_catalogo_tienda';`
   - `select column_name from information_schema.columns where table_name in ('app_wapi_programacion','app_wapi_envio_log') and column_name in ('id_almacen','id_ubicacion');`
   - `select has_function_privilege('anon','public.fn_wapi_catalogo_tienda(bigint,bigint,bigint,bigint[],text,bigint,boolean,boolean,integer,integer)','execute') as anon_puede;` → `false`.
   - smoke con una tienda real y `p_limite = 3`, revisando `precio_cup`, `stock_texto`
     y `total_count`.

No ejecutar los `.sql` por el MCP de producción: se entregan como archivos y se
aplican en el pase.

## Open questions

Ninguna: D1-D10 cerradas con el usuario. Los topes de D9 (150/300) y el tamaño de
página (20) son constantes ajustables sin cambiar el contrato.

## Kickoff

```
Read docs/planes/notificacion-clientes/PLAN_CATALOGO_ALMACEN.md and build phase 1.
```
