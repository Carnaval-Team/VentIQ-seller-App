# Contrato — Listas de precios por TPV (F1/F2)

Fuente de verdad para SQL y para los clientes. Si algo aquí no cuadra con
`tasks/plan_listas_precios_tpv.md`, manda el plan y se corrige este archivo.

Entornos: `mcp__supabase-debug__*` = **newa/dev** (aquí se aplica y se prueba).
`mcp__supabase__*` = **producción (main)**, solo lectura por MCP. Los scripts de
esta carpeta son la entrega para main.

---

## 1. Tablas (script `01_tablas_listas_precio.sql`)

### `app_dat_lista_precio`
| columna | tipo | nota |
|---|---|---|
| `id` | bigint identity PK | |
| `id_tienda` | bigint NOT NULL → `app_dat_tienda(id)` | |
| `nombre` | text NOT NULL | 1..120, `btrim` no vacío |
| `descripcion` | text | |
| `es_activa` | boolean NOT NULL default true | D19: inactiva = como si no existiera |
| `created_at`/`updated_at` | timestamptz NOT NULL default now() | |
| `created_by`/`updated_by` | uuid | `auth.uid()` |
| `deleted_at` | timestamptz | borrado lógico (D10 del módulo viejo no aplica aquí; las listas sí se borran lógicamente) |

Unique parcial: `(id_tienda, lower(btrim(nombre))) WHERE deleted_at IS NULL`.

RLS: `ENABLE` + `FORCE`. SELECT con `fn_config_tienda_puede_leer(id_tienda)`;
INSERT/UPDATE con `fn_config_tienda_puede_escribir(id_tienda)`. **Sin policy de DELETE.**

### `app_dat_lista_precio_producto`
| columna | tipo |
|---|---|
| `id` | bigint identity PK |
| `id_lista` | bigint NOT NULL → `app_dat_lista_precio(id)` |
| `id_producto` | bigint NOT NULL → `app_dat_producto(id)` |
| `precio_venta_usd` | numeric(18,2) NOT NULL, `> 0` y `<> 'NaN'` |
| `created_at`/`updated_at` | timestamptz NOT NULL default now() |
| `created_by`/`updated_by` | uuid |

Unique `(id_lista, id_producto)`. **Sin columna CUP** (D2: se calcula al leer).
RLS por la tienda de la lista vía `fn_lista_precio_tienda(id_lista)`.

### `app_dat_lista_precio_tpv`
`id_tpv` bigint PK → `app_dat_tpv(id)` (garantiza **una lista por TPV**),
`id_lista` bigint NOT NULL → `app_dat_lista_precio(id)`, `assigned_at` timestamptz
default now(), `assigned_by` uuid. RLS por tienda del TPV.

### `app_dat_lista_precio_evento` (historial, D18)
`id` identity PK, `id_lista` → lista, `id_tienda` → tienda (desnormalizado para RLS),
`id_producto` bigint (sin FK: el historial sobrevive al producto), `id_tpv` bigint,
`accion` text con CHECK en:
`crear_lista, editar_lista, activar, desactivar, eliminar_lista, agregar_producto,
cambiar_precio, quitar_producto, ajuste_masivo, importar, asignar_tpv, desasignar_tpv`.
`valor_anterior`/`valor_nuevo` jsonb, `uuid_usuario` uuid, `origen` text CHECK
(`admin`,`admin_lite`,`sistema`), `client_uuid` uuid, `id_lote` uuid, `created_at`.

Índices: `(id_lista, created_at desc)`, `(id_producto, created_at desc)`, `(id_lote)`.
RLS: ENABLE+FORCE, **solo SELECT** con `fn_config_tienda_puede_escribir(id_tienda)`
(gerente/dueño/superadmin). Sin policies de escritura: escriben solo las RPC.

### Idempotencia
`app_dat_operacion_offline_idempotencia` con `tipo` propio `lista_precio_*`.
Esa tabla **no tiene PK ni índice único** en newa, así que se añade:
`unique index (client_uuid) where tipo ~ '^lista_precio_'`.
La RPC toma `pg_advisory_xact_lock(hashtextextended(client_uuid::text, 7743))`,
busca por `client_uuid`, comprueba `tipo` y `uuid_usuario` (42501 si no cuadra) y
devuelve el `resultado` guardado en `m01_solicitud->'resultado'` con
`idempotent: true`. Si no existe, inserta con `id_operacion = 0` (columna NOT NULL,
sin operación asociada) y continúa.

---

## 2. Helpers (script `02_helpers_listas_precio.sql`)

- `fn_lista_precio_redondear(p_valor numeric, p_metodo text) returns numeric`
  `IMMUTABLE`. Réplica de `trg_round_precio_venta_cup` con la diferencia de D20:
  `NO_REDONDEAR` → `round(valor,0)`. Casos: `REDONDEAR_POR_DEFECTO` →
  `round(v,0)`; `REDONDEAR_POR_EXCESO` → `ceil(v)`;
  `REDONDEAR_A_MULT_5_POR_DEFECTO` → `round(v/5,0)*5`;
  `REDONDEAR_A_MULT_5_POR_EXCESO` → `ceil(v/5)*5`. Siempre devuelve
  `round(resultado,2)::numeric(18,2)`. El trigger del precio general **no se toca**.
- `fn_lista_precio_metodo(p_id_tienda)` → `metodo_redondeo_precio_venta` o
  `'NO_REDONDEAR'`.
- `fn_lista_precio_tasa(p_id_tienda)` → `fn_tasa_cambio('USD','CUP',p_id_tienda)`
  (puede ser NULL: D15).
- `fn_lista_precio_tienda(p_id_lista)` → `id_tienda` (SECURITY DEFINER, para RLS).
- `fn_lista_precio_tpv_tienda(p_id_tpv)` → `id_tienda` del TPV.
- `fn_lista_precio_version(p_id_tpv)` → text: `md5` de
  `id_lista | es_activa | lista.updated_at | tasa | metodo | count(items) |
  sum(usd) | max(items.updated_at)`. Cambia si cambia la lista, la asignación,
  la tasa o el método (S17).
- `fn_lista_precio_exigir_escritura(p_id_tienda)` / `..._lectura(...)`: 42501.
- `fn_lista_precio_idempotencia_abrir(p_client_uuid, p_tipo, p_payload)` →
  null si es nuevo, o el resultado guardado si es replay.
- `fn_lista_precio_idempotencia_cerrar(p_client_uuid, p_resultado)` → guarda y
  devuelve `p_resultado || {idempotent:false}`.
- `fn_lista_precio_evento(...)`: helper privado de inserción del historial.

---

## 3. RPC de gestión (script `03_rpc_gestion_listas.sql`)

Todas `SECURITY DEFINER`, `SET search_path = pg_catalog`,
`REVOKE ALL FROM public, anon` + `GRANT EXECUTE TO authenticated`.

| RPC | Devuelve |
|---|---|
| `fn_lista_precio_guardar(p_client_uuid uuid, p_id_lista bigint, p_id_tienda bigint, p_nombre text, p_descripcion text, p_es_activa boolean, p_origen text default 'admin')` | `{success, id_lista, idempotent}` |
| `fn_lista_precio_items_guardar(p_client_uuid uuid, p_id_lista bigint, p_items jsonb, p_origen text default 'admin')` | `{success, id_lista, id_lote, altas, cambios, bajas, idempotent}` |
| `fn_lista_precio_agregar_categoria(p_client_uuid uuid, p_id_lista bigint, p_id_categoria bigint, p_id_subcategoria bigint DEFAULT NULL, p_solo_nuevos boolean DEFAULT true, p_origen text default 'admin')` | `{success, id_lote, agregados, sin_precio_usd:[...], ya_presentes, idempotent}` |
| `fn_lista_precio_ajuste_porcentaje(p_client_uuid uuid, p_id_lista bigint, p_porcentaje numeric, p_ids_producto bigint[] DEFAULT NULL, p_origen text default 'admin')` | `{success, id_lote, afectados, idempotent}` |
| `fn_lista_precio_asignar_tpv(p_client_uuid uuid, p_id_lista bigint, p_ids_tpv bigint[], p_origen text default 'admin')` | `{success, asignados, desasignados, idempotent}` |
| `fn_lista_precio_eliminar(p_client_uuid uuid, p_id_lista bigint, p_origen text default 'admin')` | `{success, idempotent}` |
| `fn_lista_precio_historial(p_id_lista bigint, p_id_producto bigint DEFAULT NULL, p_desde timestamptz DEFAULT NULL, p_hasta timestamptz DEFAULT NULL, p_limite integer DEFAULT 50, p_pagina integer DEFAULT 1)` | `{success, total, pagina, limite, eventos:[{...}]}` |
| `fn_lista_precio_por_producto(p_id_producto bigint)` | `{success, listas:[{id_lista, nombre, es_activa, usd, cup, tasa, tpvs:[{id_tpv, denominacion}]}]}` |
| `fn_lista_precio_listar(p_id_tienda bigint)` | `{success, id_tienda, tasa, metodo_redondeo, listas:[{id_lista, nombre, es_activa, productos, tpvs, fechas}]}` |

**Desviación respecto al plan (justificada):** todas las RPC de escritura llevan un
último parámetro `p_origen text DEFAULT 'admin'` (`admin` | `admin_lite` | `importar`
| `sistema`). El plan exigía registrar `origen` en el historial para Admin Lite y
la importación, pero no lo incluía en la firma; añadirlo al final con DEFAULT no
rompe a ningún llamador y evita abrir una segunda RPC. Se añade además
`fn_lista_precio_listar`, que el listado del admin necesita (conteos y aviso de
tienda sin tasa) y el plan no detallaba.

### `p_items`
`[{"id_producto": 11151, "usd": 4.00}, {"id_producto": 11152, "usd": null}]`
`usd = null` **quita** el producto. Lote atómico: si un producto no es de la
tienda, está borrado o no existe → excepción 22023 y **la lista no cambia** (S7).
Alta → evento `agregar_producto`; cambio → `cambiar_precio` con
`valor_anterior = {"usd": x}` y `valor_nuevo = {"usd": y}`; baja → `quitar_producto`.
Todos los eventos del lote comparten `id_lote`.

`p_origen`: `admin` | `admin_lite` | `importar` | `sistema`. Con `importar` el
evento guarda `accion = 'importar'` y `origen = 'admin'` (la columna `origen`
solo admite admin/admin_lite/sistema).

### Reglas duras
- `ajuste_porcentaje`: `nuevo = round(usd * (1 + p/100), 2)`; rechaza el lote
  completo si `p <= -100` o si algún resultado queda `<= 0` (S15).
- `asignar_tpv`: un TPV de otra tienda → 22023/42501; un TPV que ya tiene
  **otra** lista → 22023 y no se toca nada (S9). Reemplaza el conjunto: los TPV
  de esta lista que no vienen se desasignan (`desasignar_tpv`).
- `agregar_categoria`: USD inicial = `precio_venta_usd` de
  `app_v_precio_venta_base_vigente`; quien no lo tenga va a `sin_precio_usd` y no
  se agrega (S13). Con `p_solo_nuevos` no toca los que ya están.
- `eliminar`: borrado lógico (`deleted_at`, `es_activa=false`) + desasignación.

---

## 4. RPC de lectura (script `04_rpc_lectura_tpv.sql`)

### `fn_lista_precio_tpv(p_id_tpv bigint) returns jsonb`
Lectura permitida a **vendedor** (`fn_config_tienda_puede_leer`).
```json
{
  "success": true,
  "version": "md5...",
  "id_tpv": 2,
  "id_tienda": 42,
  "id_lista": 7,
  "nombre": "TPV mostrador",
  "es_activa": true,
  "tasa": 400,
  "metodo_redondeo": "NO_REDONDEAR",
  "items": [{"id_producto": 11151, "usd": 4.00, "cup": 1600.00}]
}
```
Sin lista asignada o lista borrada → `id_lista: null`, `items: []`, `version: null`.
Lista **inactiva** → se devuelve la cabecera con `es_activa: false`, `items: []`
(el TPV no bloquea, D19). Sin tasa → `tasa: null` y `cup: null` en cada ítem (D15).

### `fn_resolver_precio_tpv(p_id_tpv bigint, p_ids_producto bigint[]) returns jsonb`
```json
{
  "success": true,
  "id_tpv": 2,
  "id_tienda": 42,
  "id_lista": 7,
  "tasa": 400,
  "metodo_redondeo": "NO_REDONDEAR",
  "items": [{
    "id_producto": 11151, "id_variante": null,
    "usd": 4.00, "cup": 1600.00,
    "usd_general": 5.00, "cup_general": 2000.00,
    "origen": "lista", "id_lista": 7
  }]
}
```
Regla (§2 del plan), por producto:
1. Fila base (`id_variante` NULL): si la lista está activa y el producto está en
   ella → `usd = lista.usd`, `origen = 'lista'`; si no → general.
2. Fila de variante **con precio propio vigente** (`app_v_precio_venta_vigente`
   con `id_variante <> 0`): siempre general, `origen = 'general'` (D3b).
3. Variante sin precio propio: no se emite fila; el cliente hereda la base.
4. `cup` = `fn_lista_precio_redondear(usd * tasa, metodo)`; sin tasa → null.
5. Se emiten solo productos de la tienda del TPV y no borrados.
6. **Un producto puede estar en la lista sin tener precio general vigente**
   (`fn_lista_precio_items_guardar` lo admite: la lista vale por sí sola). En ese
   caso se emite fila con `usd = usd de la lista`, `usd_general = null`,
   `cup_general = null`, `origen = 'lista'`. Sin esta rama el precio de lista se
   perdía y el producto quedaba sin precio. (`fn_lista_precio_agregar_categoria`
   sí los omite y los devuelve en `sin_precio_usd`, por decisión del plan S13.)

---

## 5. F2 — funciones de catálogo/venta (`05_catalogo_precio_tpv.sql`)

Todas deben **añadir** estos campos al resultado, además de los actuales:
`precio_lista_cup numeric`, `precio_lista_usd numeric`, `origen_precio text`
(`'lista'|'general'`), `id_lista bigint`.

Como las firmas actuales no reciben el TPV (unas sí), se crea **versión nueva**
con sufijo `_v2` (o `_v4` donde ya exista) sin tocar la original, salvo las que
ya reciben `p_id_tpv` (esas se recrean con `CREATE OR REPLACE` manteniendo
`DEFAULT`s exactos).

| Función actual | Acción |
|---|---|
| `get_productos_by_categoria_tpv_search_meta_v3` | `_v4` con precio de lista |
| `get_detalle_producto` | `_v2` añadiendo `p_id_tpv bigint DEFAULT NULL` |
| `get_detalles_productos_batch` | `_v2` añadiendo `p_id_tpv bigint DEFAULT NULL` |
| `fn_productos_cocina_tpv` | recrear: ya recibe `id_tpv_param` |
| `buscar_producto_por_codigo_barras_v3` | `_v4` añadiendo `p_id_tpv bigint DEFAULT NULL` |
| `fn_ofertas_tpv`, `fn_top_productos_tpv` | recrear (ya reciben `p_id_tpv`) |
| `fn_listar_servicentro_productos`, `fn_get_servicentro_config` | recrear (ya reciben `p_id_tpv`) |

Carnaval y marketplace **no se tocan** (D26). El registro de venta no se toca:
acepta el precio del cliente (§3.3 del plan).

**Decisiones tomadas al aplicar F2 en newa (2026-12-10):**
- `precio_lista_cup/usd` llevan el precio **efectivo** (el de la lista si
  `origen_precio = 'lista'`). En la rama `general` se copia el precio general de
  la propia función, **no** `items[].cup` del resolvedor: el resolvedor calcula
  `cup = usd_general × tasa_actual`, que no tiene por qué coincidir con el CUP
  guardado del general. Así, **sin lista el resultado es idéntico a la versión
  anterior** (verificado producto a producto en newa).
- `fn_ofertas_tpv` conserva `precio_venta`, `precio_descuento` y `porcentaje`
  calculados sobre el **general**, y añade `precio_lista_cup/usd` +
  `origen_precio` + `id_lista`. **El cliente TPV debe calcular el porcentaje de
  ahorro y la promoción sobre `precio_lista_*`** (D6/D14), no sobre `porcentaje`.
  Está así a propósito: la columna histórica no cambia de significado y el dato
  del precio que se cobra viaja en la misma fila.
- `fn_ofertas_tpv` y `fn_top_productos_tpv` devuelven vacío si el TPV no existe
  (antes podían devolver ofertas de cualquier tienda al quedarse sin almacén).
- `get_detalle_producto_v2`, `get_detalles_productos_batch_v2` y
  `buscar_producto_por_codigo_barras_v4` llaman al resolvedor dentro de un
  bloque `EXCEPTION` y degradan a precio general: un fallo de precio no puede
  tumbar el detalle de un producto.
- Se retiró el `set_config(..., is_local => false)` de cuatro cuerpos (dejaba
  `public` al frente del `search_path` de la sesión); ahora va en la definición
  de la función.

---

## 6. Clientes

### Admin (`ventiq_admin_app`)
- `PriceListService` + modelos (`PriceList`, `PriceListItem`, `PriceListEvent`).
- Pantallas: listado, editor (buscador paginado, USD editable, CUP de referencia,
  selección múltiple, quitar en lote, agregar por categoría, ajuste % con
  vista previa), asignación de TPV, historial paginado.
- Import/Export Excel: columnas `id_producto, sku, nombre, precio_usd,
  precio_cup_referencia`; se lee **solo** `id_producto` y `precio_usd`; idéntico
  por `id_producto` exacto; errores por fila sin bloquear el resto; importación
  **fusiona** y llama a `fn_lista_precio_items_guardar` con `p_origen='importar'`.
- Permisos `price_list.view/edit/import` solo gerente y dueño.
- Ficha del TPV y detalle del producto muestran la lista.
- Se elimina el módulo viejo (`tpv_price_service`, modelos, pantalla, widgets,
  ruta, permisos `tpv_price.*`) y `TpvService` deja de consultar
  `app_dat_precio_tpv`.
- **Prohibido** mock o fallback a escritura directa (`test/no_mock_data_contract_test.dart`).

### TPV (`ventiq_app`)
- `Product`/`ProductVariant`: `precioGeneralCup/Usd`, `precioCup/Usd`,
  `origenPrecio` (`lista|general`), `idLista`, `tasaLista`. Respetar el
  `origenPrecioUsd` existente.
- Sync: `SyncModule.priceList`, caché de `fn_lista_precio_tpv` (lista, ítems con
  CUP del servidor, tasa, método, `version`, fecha). El TPV **nunca** recalcula
  el CUP.
- Bloqueo (D11): lista activa y caché vacía/ajena/caducada → no se agregan
  productos y se muestra «Sincroniza la lista de precios». Sin lista o lista
  inactiva → sin bloqueo.
- Promociones: base de lista explícita a `PromotionRules.resolveBasePrice` y
  `calculatePromotionPrices`; comparación con la oferta de precio fijo en un
  helper puro (D14: se cobra la que más ahorra).
- Ticket y factura: solo el precio cobrado (D30).

---

## 7. Reportes (F7, script `11_reportes_cobrado.sql`)

### Snapshot de precio en la línea de venta
`public.app_dat_extraccion_productos.snapshot_precio` (jsonb) es **el único
contrato** entre el TPV y los reportes para saber si una línea se cobró con una
lista. El cliente F4 debe escribir, al menos:

```json
{"origen_precio": "lista", "id_lista": 7, "tasa_lista": 950,
 "metodo_redondeo": "NO_REDONDEAR", "valor_publicado": "1600.00"}
```

- `origen_precio` ∈ `lista` | `general`. Cualquier otro valor, o su ausencia,
  cuenta como `general` (comportamiento histórico).
- Se aceptan los alias `origen` y `origenPrecio` para el mismo dato.
- `id_lista` y `tasa_lista` son informativos para los reportes; no se usan para
  recalcular nada.
- La lectura está centralizada en
  `fn_lista_precio_linea_es_lista(p_snapshot jsonb) -> boolean`
  (`IMMUTABLE`, `search_path = pg_catalog`). Si cambia el nombre de la clave, se
  cambia ahí y no en cada reporte.

### Regla de cálculo
| Columna | Sin lista (histórico) | Línea con `origen_precio = 'lista'` |
|---|---|---|
| `obtener_ipv.valor_total_ventas` | cantidad × precio general | importe cobrado de esa porción |
| `obtener_ipv.margen_porcentaje` | precio general vs costo | precio cobrado medio vs costo |
| `obtener_ipv.valor_inventario_venta` | stock × precio general | **igual** (no cambia) |
| `fn_reporte_ventas_ganancias.ingresos_totales` | Σ `importe` (ya era lo cobrado) | igual |
| `fn_reporte_ventas_ganancias.precio_venta_cup` | COALESCE(general, promedio) | Σ importe de lista ÷ Σ cantidad de lista |
| `fn_reporte_ventas_ganancias.ganancia_unitaria` | precio − costo | precio cobrado − costo |

El ajuste se aplica **solo** a las líneas que declaran lista. Sin listas
asignadas la salida es idéntica a la anterior (verificado en newa fila a fila).
Pasar a lo cobrado el histórico de las ventas a precio general es una decisión
de negocio pendiente: en newa, tienda 4, la media cobrada de «Agua Pura» es
6946.6 CUP frente a un general vigente de 8000.00.

### Funciones sin cambio
`fn_reporte_ventas_con_proveedor5` (y su base `_v4`),
`fn_reporte_ventas_con_proveedor_por_turno_v2` y
`fn_reporte_cronologico_producto` ya calculan ingreso y ganancia desde
`importe`/`importe_neto_*`; el precio general solo aparece como último recurso
cuando la línea no trae precio.
`fn_reporte_ventas_producto_por_moneda` (Tiempo real) además **no promedia**
precios distintos: agrupa por producto × moneda × precio cobrado ×
lista/general (`fn_lista_precio_linea_es_lista(snapshot_precio)`) × costo USD,
igual que `por_turno_v2` separa por precio/costo. Devuelve `es_precio_lista`
para etiquetar la fila en Admin. Sin listas / sin snapshot la salida sigue
siendo una fila por producto×moneda (origen = general).
`fn_reporte_ventas_con_proveedor_precios_actuales` no se toca (D17) y
`fn_vista_precios_productos3` / `get_margenes_comerciales_by_tienda` siguen a
precio general por diseño (catálogo).
