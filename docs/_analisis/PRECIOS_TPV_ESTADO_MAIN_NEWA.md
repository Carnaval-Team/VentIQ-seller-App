# Precios por TPV — estado en main y newa + análisis de clientes

- Fecha de la inspección: 2026-12-08.
- Método: consultas de **solo lectura** vía MCP (`supabase-main`, `supabase-newa`) sobre catálogo (`pg_proc`, `pg_policies`, `pg_constraint`, `information_schema`) y conteos de datos. No se ejecutó DDL ni DML.
- Comparación de funciones: `md5(pg_get_functiondef)` normalizado quitando `\r` (main guarda los cuerpos con CRLF; sin normalizar, todas parecen distintas).
- Entorno objetivo de los cambios: **main**. newa debe quedar idéntico.

---

## 1. Conclusión corta

1. **Backend de precios TPV: main y newa son idénticos.** Tabla, constraints, índices, RLS, policies, grants y las 7 funciones relacionadas coinciden (md5 normalizado). Lo que dicen `tasks/plan_admin_multimoneda.md` y `docs/plan-multimoneda/desincronizacion_newa_main.md` («main sin RLS, sin `precio_venta_usd`, sin `fn_m01_*`») **está desactualizado** para esta tabla: M01 29–31 ya está en main.
2. **El precio por TPV no se aplica en la venta.** Ninguna RPC de catálogo/detalle del TPV lee `app_dat_precio_tpv`, y ningún cliente llama a `fn_m01_resolver_precio_tpv`. Hoy es un dato que se guarda y se lista, pero el vendedor cobra el precio general.
3. **Hueco de seguridad en ambos entornos:** `fn_admin_caja_precio_tpv_offline` es `SECURITY DEFINER` sin ninguna verificación de rol ni de tienda; salta el RLS de la tabla. Cualquier `authenticated` puede crear o sobrescribir precios de cualquier TPV/producto, incluso de otra tienda.
4. Divergencias main↔newa **adyacentes** (no en la tabla de precios TPV): `app_dat_cambio_precio` (RLS/anon), policy de `app_dat_operacion_offline_idempotencia`, y un filtro cosmético en `get_detalle_producto` / `get_detalles_productos_batch`. Ver §4.

---

## 2. Estado de base de datos (main = newa)

### 2.1 `public.app_dat_precio_tpv`

| Columna | Tipo | Null | Default |
|---|---|---|---|
| `id` | bigint | NO | identity BY DEFAULT |
| `id_producto` | bigint | NO | — (FK `app_dat_producto` ON DELETE CASCADE) |
| `id_tpv` | bigint | NO | — (FK `app_dat_tpv` ON DELETE CASCADE) |
| `precio_venta_cup` | numeric | NO | — |
| `fecha_desde` | date | NO | `CURRENT_DATE` |
| `fecha_hasta` | date | SÍ | — |
| `es_activo` | boolean | NO | `true` |
| `deleted_at` | timestamptz | SÍ | — |
| `created_at` / `updated_at` | timestamptz | SÍ | `now()` |
| `precio_venta_usd` | numeric | SÍ | — |

Constraints:

- `check_precio_positivo`: `precio_venta_cup > 0` (legacy).
- `m01_precio_tpv_cup_obligatorio`: CUP no nulo, > 0, ≠ NaN (redundante con la anterior).
- `m01_precio_tpv_usd_opcional`: USD nulo o > 0 y ≠ NaN.
- `check_fechas_validas`: `fecha_hasta IS NULL OR fecha_hasta >= fecha_desde`.
- **`unique_precio_producto_tpv_fecha_activo`: `UNIQUE (id_producto, id_tpv, fecha_desde)`**. A pesar del nombre, **no filtra por `deleted_at` ni `es_activo`**: una fila borrada lógicamente sigue ocupando la fecha.

Índices: pkey, el unique anterior y 4 btree parciales (`deleted_at IS NULL`) por producto, TPV, fechas y `deleted_at`.

Triggers: ninguno (no hay `updated_at` automático ni historial).

### 2.2 Seguridad de la tabla

- RLS **enabled + forced** en ambos.
- `anon`: sin privilegios. `authenticated`: SELECT/INSERT/UPDATE/DELETE (sin TRUNCATE).
- Policies (idénticas):

| Policy | Cmd | Regla |
|---|---|---|
| `m01_precio_tpv_leer` | SELECT | `fn_config_tienda_puede_leer(fn_m01_tienda_de_tpv(id_tpv))` |
| `m01_precio_tpv_insertar` | INSERT | check: producto y TPV de la misma tienda + `fn_config_tienda_puede_escribir` |
| `m01_precio_tpv_actualizar` | UPDATE | using: puede escribir en la tienda del TPV; check: igual que insertar |
| `m01_precio_tpv_borrar` | DELETE | puede escribir en la tienda del TPV |

- `fn_config_tienda_puede_escribir`: dueño, gerente de la tienda o superadmin activo con `nivel_acceso = 1`.
- `fn_config_tienda_puede_leer`: lo anterior + supervisor, auditor, vendedor (vía TPV), almacenero, jefe de cocina, RRHH y trabajador de la tienda.

### 2.3 Funciones (md5 normalizado idéntico en ambos)

| Función | Definer | search_path | anon | auth | Notas |
|---|---|---|---|---|---|
| `fn_m01_tienda_de_tpv(bigint)` | sí | pg_catalog | no | sí | Tienda del TPV |
| `fn_m01_tienda_precio_tpv(bigint,bigint)` | sí | pg_catalog | no | sí | Tienda si TPV y producto (no borrado) coinciden |
| `fn_m01_resolver_precio_tpv(bigint,bigint)` | **no** (invoker) | pg_catalog | no | sí | Vigente de mayor id → general → `no_disponible`, por moneda. Devuelve origen e ids. **Sin consumidores en Dart** |
| `fn_m01_guardar_precio_tpv(bigint,bigint,numeric,numeric)` | sí | pg_catalog | no | sí | Valida y comprueba permiso de escritura; **siempre INSERT** con `fecha_desde = CURRENT_DATE`; idempotente solo si CUP y USD son iguales al vigente |
| `fn_admin_caja_precio_tpv_offline(uuid,bigint,bigint,numeric,date,bigint)` | sí | pg_catalog, public | no | sí | **Sin guardas** (ver §3.1) |
| `fn_config_tienda_puede_leer/escribir(bigint)` | sí | pg_catalog | no | sí | Ver §2.2 |

Ninguna otra función de `public` contiene `precio_tpv` en su cuerpo. En particular **no** lo leen:

- `get_productos_by_categoria_tpv_search_meta_v3` (catálogo del TPV; usa `id_tpv_param` solo para resolver el almacén, y el precio sale de `app_dat_precio_venta`).
- `get_detalle_producto`, `get_detalles_productos_batch` (precio desde `app_v_precio_venta_base_vigente`).
- `fn_productos_cocina_tpv`.
- Las RPC de registro de venta.

### 2.4 Datos

| Métrica | main | newa |
|---|---|---|
| Filas totales | 4 | 0 |
| Vigentes hoy (activas, no borradas) | 4 | 0 |
| Borradas / inactivas / futuras / vencidas | 0 / 0 / 0 / 0 | 0 |
| Con USD | 0 | 0 |
| TPVs / productos / tiendas | 3 / 4 / 3 | 0 |
| Pares producto+TPV con >1 vigente | 0 | 0 |
| Producto y TPV de tiendas distintas | 0 | 0 |
| Precio distinto al general vigente | 2 | 0 |
| Registros de idempotencia `admin_precio_tpv` | 0 | 0 |

Filas de main:

| id | TPV | Tienda | Producto | CUP TPV | CUP general | USD general | Desde |
|---|---|---|---|---|---|---|---|
| 4 | 70 | 60 | 1372 | 27.00 | 27.0 | — | 2025-11-01 |
| 5 | 212 | 216 | 9925 | 30.00 | 30.00 | 0.05 | 2026-05-18 |
| 6 | 239 | 227 | 11151 | **2650.00** | 2550.00 | 3.64 | 2026-09-27 |
| 7 | 239 | 227 | 11152 | **250.00** | 230.00 | 0.33 | 2026-09-27 |

- Las filas 4 y 5 coinciden con el general. Sus ventas en ese TPV se hicieron a ese mismo precio, así que no prueban nada.
- Las filas 6 y 7 (tienda 227) **difieren del general**, pero esos productos **no tienen ventas registradas** en ningún TPV. No hay evidencia de un cobro equivocado. Sí hay riesgo: el gerente de la tienda 227 configuró un precio que el TPV no aplicará.
- El uso es mínimo (4 filas en todo main). Cambiar el contrato tiene poco impacto sobre los datos existentes.

---

## 3. Hallazgos por capa

### 3.1 Backend

**B1 — `fn_admin_caja_precio_tpv_offline` salta el RLS (crítico; main y newa).**

- No comprueba `auth.uid()`, ni el rol, ni que el TPV y el producto sean de la misma tienda, ni que `p_id_precio` pertenezca a ese par producto+TPV.
- Al ser `SECURITY DEFINER`, se ejecuta como propietario y el RLS no se aplica.
- Efecto: un vendedor de cualquier tienda puede llamarla con un `p_id_precio` arbitrario y sobrescribir el precio de otra tienda, reactivar filas borradas (`deleted_at = NULL`) o crear precios en TPVs ajenos.
- La búsqueda de idempotencia por `client_uuid` tampoco comprueba `tipo` ni `uuid_usuario`.

**B2 — Dos semánticas de escritura incompatibles.**

- `fn_m01_guardar_precio_tpv` inserta una vigencia nueva y conserva el historial.
- `fn_admin_caja_precio_tpv_offline` sobrescribe en el sitio el CUP y el `fecha_desde` de la fila vigente. Además deja intacto el USD de esa fila, de modo que puede convivir un USD antiguo con un CUP nuevo.

**B3 — Colisión con la restricción única por fecha.**

- `fn_m01_guardar_precio_tpv` inserta con `fecha_desde = CURRENT_DATE`.
- Si ya existe una fila del mismo par producto+TPV con fecha de hoy, el INSERT falla con 23505. Eso pasa al editar dos veces el mismo día con valores distintos, o al borrar y volver a crear el mismo día, porque las filas borradas también cuentan.
- La RPC offline tiene el mismo riesgo al reescribir `fecha_desde`.

**B4 — El resolver existe pero no se usa.** El TPV no lo consume en catálogo, detalle, sync ni venta.

**B5 — Constraints redundantes.** `check_precio_positivo` duplica parte de `m01_precio_tpv_cup_obligatorio`. Hay que eliminar ambos cuando se habilite «solo USD» (MC-017, cerrada).

### 3.2 `ventiq_admin_app`

Archivos: `services/tpv_price_service.dart`, `models/tpv_price.dart`, `models/tpv_price_money.dart`, `screens/tpv_prices_screen.dart`, `widgets/tpv_managements/add_price_tpv_product.dart`. Permisos `tpv_price.*`: solo gerente (`permissions_service.dart:872`).

- **A1 — Campos que se ignoran.** Como la RPC existe en main y newa, `createTpvPrice` y `updateTpvPrice` siempre pasan por `fn_m01_guardar_precio_tpv`. Con eso:
  - «Desde», «Hasta» y «Precio activo» no tienen efecto. Desactivar un precio desde «Editar» no hace nada.
  - «Descuento (%)» y «Observaciones» no se envían nunca.
  - Las ramas de escritura directa (cuando falta la RPC) son código muerto en ambos entornos.
- **A2 — La edición no es una edición.** Cada «Actualizar» crea una fila nueva y deja la anterior activa. El resolver elige la de mayor id, así que funciona, pero la lista muestra varias filas «Activo» para el mismo par. Y está B3: una segunda edición el mismo día falla con un error genérico.
- **A3 — `getAvailableTpvs(null)`** se llama sin tienda. Con el RLS de `app_dat_tpv`, el usuario ve los TPV de todas las tiendas donde puede leer, no solo los de la tienda seleccionada.
- **A4 — Funciones a medio hacer:**
  - La pantalla sin `tpvId` ni `productId` muestra una lista vacía.
  - Duplicar, Ver detalles e Importar solo muestran un SnackBar.
  - `importTpvPrices`, `TpvPriceImportData.fromExcel`, `toExportRow`, `getDeletedPrices`, `existsPriceForProductTpv` y `resolvePrice` no tienen consumidores.
- **A5 — `resolvePrice` (cliente) no coincide con el resolver SQL:** usa la fecha del dispositivo, cae a `app_dat_producto.precio_venta` y devuelve `0.0` si hay error. Conviene eliminarlo o reemplazarlo por la RPC.
- **A6 — La tarjeta solo muestra CUP**, aunque la fila tenga USD.
- **A7 — `TpvService.deleteTpv`** escribe `es_activo` y `deleted_at` en `app_dat_tpv`, columnas que **no existen** en main ni en newa (la tabla tiene `id, id_tienda, id_almacen, denominacion, created_at, modo_servicentro, servicentro_columnas`). Ese borrado siempre falla. No es de precios, pero la misma comprobación de «precios asociados» lo bloquea antes.
- **A8 — «Alteraciones de precio»** (`price_alterations.dart`) no trata de precios por TPV: es el historial de `app_dat_cambio_precio`, es decir, los cambios que el vendedor hace en la venta.

### 3.3 `ventiq_app`

**Admin Lite (Caja)**: `screens/admin/admin_tpv_prices_screen.dart`, `services/admin_inventory_service.dart` (`syncTpvsAndPricesFromServer`, `upsertTpvPrice`, `_applyTpvPriceLocally`, `_syncTpvPriceUpsert`), cola `AdminOpType.tpvPriceUpsert`.

- **L1** — Solo maneja CUP. Ni descarga ni envía `precio_venta_usd`.
- **L2** — La validación acepta precio 0 (`< 0`); el servidor exige > 0, así que la operación encolada fallaría al sincronizar.
- **L3** — Ante **cualquier** error de la RPC cae a escritura directa en la tabla, también ante un error de permisos. Con RLS esa escritura falla para un vendedor, pero el intento no debería existir.
- **L4** — La vigencia del caché se filtra con la fecha del dispositivo y no elige la fila de mayor id por par. Con varias vigentes (lo normal tras A2) el editor local toma una cualquiera.
- **L5** — Usa la RPC de B1, que sobrescribe en lugar de versionar.

**Venta (vendedor)**:

- **V1 — El precio por TPV nunca se aplica.**
  - Catálogo: `ProductService` → `get_productos_by_categoria_tpv_search_meta_v3`.
  - Detalle: `ProductDetailService` → `get_detalle_producto`, `get_detalles_productos_batch` y `app_v_precio_venta_vigente`.
  - Venta: el payload envía `item.displayPrice`.
  - En ningún punto interviene `app_dat_precio_tpv`. `Product` no tiene ningún campo de origen del precio TPV, y `device_offline_prep_service` y `AutoSyncService` no descargan precios TPV para la venta.
- **V2** — Lo único «por TPV» en la venta es el registro de precios personalizados y descuentos (`PriceChangeService` → `fn_m01_registrar_cambio_precio`), que Admin muestra en «Alteraciones».

---

## 4. Divergencias main ↔ newa a igualar

Todo lo de §2 coincide. Estas diferencias aparecieron en objetos que se tocarán, o que están junto a lo que se tocará:

| Objeto | main | newa | Acción sugerida |
|---|---|---|---|
| `app_dat_cambio_precio` RLS | **Desactivado**; `anon` puede SELECT e INSERT; 2 filas | Activado, policy `p5_auth_all` (ALL, `true`/`true`, authenticated); `anon` revocado; 0 filas | Decidir una policy acotada por tienda y aplicarla igual en ambos. Ninguno de los dos estados cumple la regla de RLS por tienda |
| `app_dat_operacion_offline_idempotencia` policy `m01_idempotencia_leer` | `uuid_usuario = auth.uid()` | Además exige `m01_id_tienda` nulo, 0 o legible por el usuario | Llevar a main la versión de newa (más estricta), si no rompe lecturas legacy |
| `get_detalle_producto`, `get_detalles_productos_batch` | `precio_actual` lee la vista base sin `AND COALESCE(id_variante,0)=0` | Con ese filtro | Funcionalmente equivalentes, porque la vista base ya es solo la variante base. Unificar al tocarlas para que el md5 coincida |
| Cuerpos de funciones | CRLF | LF | Cosmético. Al comparar md5, normalizar `\r` |

Fuera de esto no se inspeccionó el resto del esquema (el pase completo newa→main está en `tasks/plan_sync_newa_main.md`).

---

## 5. Implicaciones para los cambios (contra main)

Puntos que cualquier plan debe cubrir. Este documento no autoriza ninguno:

1. **Seguridad primero (B1):** reescribir `fn_admin_caja_precio_tpv_offline`:
   - Comprobar `auth.uid()`, usar `fn_m01_tienda_precio_tpv` y `fn_config_tienda_puede_escribir`, y verificar que `p_id_precio` pertenezca al par producto+TPV.
   - Fijar `search_path = pg_catalog`.
   - Que su escritura delegue en la misma semántica que `fn_m01_guardar_precio_tpv`, aceptando también el USD.
   - Hacer la idempotencia por `client_uuid` + `tipo` + `uuid_usuario`.
   - Aplicarlo igual en main y newa.
2. **Definir la semántica de vigencia (B2/B3/A2):** una sola regla de escritura. Dos opciones:
   - Versionar (insertar) y, si ya existe una fila de hoy para el par, actualizarla en lugar de chocar con la restricción única.
   - Cambiar la restricción única a parcial (`WHERE deleted_at IS NULL`).

   En ambos casos, cerrar (`fecha_hasta`) o desactivar la vigencia anterior para que la lista no acumule filas «Activo».
3. **Decidir si el precio por TPV debe aplicarse en la venta (V1).** Si sí:
   - Integrar el resolver en las RPC de catálogo y detalle, o en un lote equivalente.
   - Llevarlo por el pipeline de productos existente (sin un segundo catálogo offline) e invalidar los detalles en memoria tras el merge.
   - Verificar online, offline con caché fresca y offline con caché vacía o caducada (regla del repo).
   - Interacción con variantes y presentaciones: el resolver solo trata la base. Hay que definir qué pasa con las variantes.
4. **Clientes Admin y Admin Lite:**
   - Quitar o implementar los campos ignorados (A1).
   - Filtrar los TPV por tienda (A3).
   - Mostrar el USD (A6).
   - Admin Lite con CUP y USD, rechazo de precio 0 y sin escritura directa de respaldo (L1–L3).
   - Leer la vigencia con la regla del servidor (L4).
5. **Datos de main:** 4 filas, sin duplicados ni cruces entre tiendas. Una migración no necesita backfill. Las filas 6 y 7 de la tienda 227 se empezarán a cobrar en cuanto se active V1: avisar a la tienda antes.
6. **Orden de despliegue:** primero el backend tolerante (B1, B3 y el resolver integrado), luego los clientes. Aplicar en newa, probar con ROLLBACK y comparar md5 normalizados con main después de aplicar en main.

---

## 6. Consultas usadas (reproducibles, solo lectura)

```sql
-- Estructura, RLS, policies, triggers
select column_name, data_type, is_nullable, column_default
from information_schema.columns
where table_schema='public' and table_name='app_dat_precio_tpv';
select conname, pg_get_constraintdef(oid) from pg_constraint
where conrelid='public.app_dat_precio_tpv'::regclass;
select relrowsecurity, relforcerowsecurity from pg_class
where oid='public.app_dat_precio_tpv'::regclass;
select policyname, cmd, roles, qual, with_check from pg_policies
where schemaname='public' and tablename='app_dat_precio_tpv';

-- Funciones que referencian precio_tpv + huella normalizada
select p.oid::regprocedure, p.prosecdef, p.proconfig,
       md5(replace(pg_get_functiondef(p.oid), chr(13), '')) as md5_norm,
       has_function_privilege('anon', p.oid, 'execute') as anon_exec
from pg_proc p
where p.pronamespace='public'::regnamespace and p.prokind='f'
  and pg_get_functiondef(p.oid) ilike '%precio_tpv%';

-- Vigentes duplicados por par
select id_producto, id_tpv, count(*) from app_dat_precio_tpv
where deleted_at is null and es_activo and fecha_desde <= current_date
  and (fecha_hasta is null or fecha_hasta >= current_date)
group by 1,2 having count(*) > 1;
```
