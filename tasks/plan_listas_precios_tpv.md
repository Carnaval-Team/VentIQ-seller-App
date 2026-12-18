# Plan — Listas de precios por TPV

- Fecha: 2026-12-08 (revisión 4, 2026-12-09: la importación identifica por `id_producto`, no por SKU).
- Entorno objetivo: **main**. newa debe quedar idéntico (se aplica primero en newa con ROLLBACK de prueba y luego en ambos; se comparan md5 normalizados sin `\r`).
- Estudio previo del estado real: `docs/_analisis/PRECIOS_TPV_ESTADO_MAIN_NEWA.md`.
- Estado: **F0–F8 completadas en newa (2026-12-12)**. F8 ejecutada: fuera
  `app_dat_precio_tpv`, sus 4 policies, las 3 funciones del módulo y los helpers
  `fn_m01_tienda_*`. Además: la **venta clásica** ya guarda `snapshot_precio`
  (`14_snapshot_venta_clasica.sql`, aplicado) y el catálogo **refresca la lista al
  abrirse** si tiene más de 2 minutos.
  Scripts en `sql_updates/listas_precio_tpv/` (00 contrato, `APLICAR.md` guía de
  pase, 06 arnés §7.1 con ROLLBACK, 09 retirada, 12 verificación de solo lectura,
  13 barrido de privilegios, 14 snapshot clásico).
  Piloto en newa montado en la tienda 9 «65W»
  (`docs/planes/listas-precios-tpv/PRUEBA_MANUAL_TIENDA_9_65W.md`), ya probado por
  el usuario. **Nada se ha aplicado en main**: main solo se lee por MCP y recibe
  los archivos SQL en el pase.
  Hallazgos: `tasks/hallazgos_pruebas_newa.md`.

---

## 1. Decisiones

### 1.1 Modelo y precio

| # | Tema | Decisión |
|---|---|---|
| D1 | Modelo | **Lista de precios** de la tienda, asignable a uno o varios TPV. **Una sola lista por TPV.** Cambiar la lista repercute en todos sus TPV |
| D2 | Moneda | La lista guarda el **USD** (obligatorio). El **CUP se calcula** en el servidor con la tasa vigente de la tienda (`fn_tasa_cambio('USD','CUP', id_tienda)`) |
| D3 | Alcance | Por producto. Presentaciones: precio de lista × factor, como hoy |
| D3b | Variantes | La lista sustituye el precio **base**. Las variantes con precio propio vigente conservan el general; las variantes sin precio propio heredan la base, y por tanto la lista |
| D4 | Vigencia | Sin fechas. La lista está activa o inactiva |
| D19 | Lista inactiva | **Es como si no existiera**: sus TPV usan el precio general. No se bloquea la venta ni se avisa al vendedor |
| D20 | Redondeo del CUP | Se usa `app_dat_configuracion_tienda.metodo_redondeo_precio_venta`: entero más cercano, entero por exceso, múltiplo de 5 más cercano o múltiplo de 5 por exceso. **Con `NO_REDONDEAR` el CUP de lista se redondea al entero más cercano**, a diferencia del precio general, que en ese modo conserva los decimales. Se aplica también a los combustibles (D24) |
| D15 | Sin tasa | Sin tasa USD→CUP vigente para la tienda, un producto de lista **no se vende en CUP**. El TPV notifica «La tienda no tiene tasa USD→CUP vigente», y el admin avisa lo mismo al editar la lista. No se usa el general como respaldo. En USD se puede vender si la tienda vende en USD |

### 1.2 Propagación y órdenes

| # | Tema | Decisión |
|---|---|---|
| D21 | Propagación | Un TPV ve los cambios de la lista, y del CUP por cambio de tasa, **en su siguiente sincronización**. No hay refresco en tiempo real |
| D7 | Órdenes en curso | Las pendientes y las cuentas de mesa conservan el precio con que se agregó cada línea |
| D22 | Carrito | Los productos ya puestos en el carrito o la preorden **conservan su precio** aunque una sincronización traiga otra lista o tasa. Solo las líneas nuevas toman el precio nuevo |
| D11 | Offline | La lista es parte obligatoria del sync. Un TPV con lista y caché no sincronizada **bloquea la venta** |

### 1.3 Ofertas y ajustes del vendedor

| # | Tema | Decisión |
|---|---|---|
| D6 / D14 | Ofertas | El precio base es el de lista, y las promociones porcentuales y de importe exacto se calculan sobre él. Después se compara con la oferta de **precio fijo** del producto (`precio_descuento` de `app_dat_precio_venta`, que muestra `fn_ofertas_tpv`) y se cobra **la que más ahorra**; la pantalla del vendedor indica cuál se aplicó. Los recargos (tipos 8 y 9, y la diferencia por medio de pago) siempre se aplican sobre la base de lista |
| D23 | Precio personalizado | Con el permiso `permitir_customizar_precio_venta` (por vendedor), el ajuste parte del precio de lista, y «Restablecer» vuelve a él. En «Alteraciones de precio» el precio original registrado es el de lista |
| D5 | Detalle del vendedor | Se muestran **los dos**: el precio de lista, que es el que se cobra, y el general como referencia |

### 1.4 Tipos de producto

| # | Tema | Decisión |
|---|---|---|
| D24 | Combustibles | **No tienen precio propio por TPV**: usan la lista como cualquier producto. `app_dat_servicentro_producto` sigue decidiendo qué combustibles ve cada TPV. Litros ↔ importe usan el precio por litro resuelto y redondeado (D20) |
| D25 | Elaborados y servicios | Se cobra el precio configurado del propio elaborado o servicio, que puede estar en una lista. El costo de los ingredientes no influye en el precio. Los productos que son **solo ingredientes** siguen sin aparecer en las ventas ni en las ganancias de los reportes |
| D26 | Carnaval y marketplace | **No usan listas** por ahora: siguen con el precio general |

### 1.5 Admin

| # | Tema | Decisión |
|---|---|---|
| D8 | Permisos | Solo **gerente y dueño** (y superadmin full) editan, en Admin y en Admin Lite |
| D27 | Acciones masivas | Agregar por categoría/subcategoría, ajuste % masivo y quitar en lote. **Sin** duplicar lista |
| D28 | Importar y exportar | Excel. Importar **fusiona**: agrega los nuevos y actualiza el USD de los existentes, y lo que no viene en el archivo se queda. El producto se identifica por su **`id_producto`** (el id de la base de datos), no por SKU: el SKU no es identificador. Exportar genera la plantilla con `id_producto`, SKU y nombre (solo para leerla), USD y el CUP calculado como referencia |
| D29 | Consultas en el admin | En la ficha del TPV, la lista asignada; en el detalle del producto, las listas donde está y su precio |
| D18 | Historial | Se guarda el historial de cambios de las listas |
| D12 | Admin Lite | La edición de listas funciona **offline con cola** e idempotencia |

### 1.6 Salidas, reportes y despliegue

| # | Tema | Decisión |
|---|---|---|
| D30 | Ticket y factura | **Solo el precio cobrado**, sin precio general ni ahorro, en: factura PDF (`buildCustomerInvoicePdf` y exportaciones), Bluetooth, WiFi, web y Sunmi (`PrinterManager`). Hoy ya es así; se protege con pruebas |
| D9 / D13 | Reportes | La ganancia y los ingresos se calculan sobre **lo cobrado**. En el IPV, las ventas y el margen pasan a lo cobrado, y el valor del inventario a precio de venta sigue con el general |
| D17 | «Precios actuales» | Las ventas tienen dos modos con sentido propio: `fn_reporte_ventas_con_proveedor_precios_actuales` **no se toca** |
| D31 | Reporte por lista | **No se crea.** Esa información saldrá del reporte del TPV |
| D10 | Módulo viejo | Se **elimina** `app_dat_precio_tpv` y todo su código; no se migra |
| D16 | TPV no actualizado | **Actualización obligatoria**: la versión se publica en `app_versiones` con `actualizacion_obligatoria = true` y `version_minima` igual a ella, y el vendedor no trabaja hasta actualizar. Requiere endurecer el bloqueo actual (§4.5) |
| D32 | Piloto y licencia | El piloto se hace **en la tienda del usuario** (pendiente: `id_tienda` en main). La función queda **disponible en todos los planes**, sin control por licencia |

---

## 2. Regla de resolución del precio (contrato único)

Para el TPV `t`, el producto `p`, la variante `v` y la presentación con factor `f`:

1. `L` = lista asignada a `t` **con `es_activa = true` y sin borrar**. Si no la hay, o es inactiva (D19), el TPV no tiene lista.
2. Si `L` existe, `p` está en `L` y la variante `v` **no** tiene precio propio vigente:
   - `usd = L.usd(p)`
   - `tasa = fn_tasa_cambio('USD','CUP', tienda)`; sin tasa, `cup = null` (D15).
   - `cup = fn_lista_precio_redondear(usd × tasa, metodo_tienda)` (D20).
   - `origen = 'lista'`; se guardan `id_lista`, la tasa y el método de redondeo usados.
3. Si no: el precio general vigente de siempre (`app_v_precio_venta_base_vigente` / `app_v_precio_venta_vigente`), con `origen = 'general'`.
4. Precio de la línea = base × `f`.
5. Promociones sobre esa base. La base se pasa **explícita**: `PromotionRules.resolveBasePrice` hoy prioriza `promotion['precio_base']`, calculado contra el general, y se comería la lista.
6. Precio final = mínimo entre el precio con promoción y la oferta de precio fijo aplicable (D14); se guarda cuál ganó.
7. Un precio personalizado por el vendedor (D23) parte del resultado de 1–4.
8. La línea guarda un snapshot con el precio de referencia (de lista o general), la tasa, el origen y el `id_lista`. Las órdenes en curso y el carrito no se recalculan (D7, D22).

**El CUP siempre lo calcula el servidor** y llega al TPV con la carga o el sync (D21). El TPV no recalcula el CUP con su tasa local: usa el último que recibió. En Dart solo se replican los pasos 4–8, y hay una prueba de paridad con el SQL para promociones y ofertas.

`fn_lista_precio_redondear(valor numeric, metodo text)` es un helper nuevo, `IMMUTABLE`, que replica los casos de `trg_round_precio_venta_cup`, con `NO_REDONDEAR` → `round(valor, 0)`. **El trigger de los precios generales no se modifica.**

---

## 3. Base de datos (newa → main)

Scripts nuevos en `sql_updates/listas_precio_tpv/`, numerados. Cada `CREATE TABLE` lleva en las líneas siguientes `ENABLE` + `FORCE ROW LEVEL SECURITY` y sus policies (regla del repo).

### 3.1 Tablas

**`app_dat_lista_precio`**
- `id` identity, `id_tienda` (FK), `nombre` text not null, `descripcion` text, `es_activa` boolean not null default true.
- `created_at`, `updated_at`, `created_by uuid`, `updated_by uuid`, `deleted_at` (borrado lógico).
- Unique parcial `(id_tienda, lower(nombre)) WHERE deleted_at IS NULL`.
- Policies:
  - SELECT: `fn_config_tienda_puede_leer(id_tienda)`. El vendedor lee las listas de su tienda.
  - Escritura: `fn_config_tienda_puede_escribir(id_tienda)`. Sin DELETE físico desde el cliente.

**`app_dat_lista_precio_producto`**
- `id` identity, `id_lista` (FK), `id_producto` (FK), `precio_venta_usd numeric not null check (> 0 and <> 'NaN')`.
- `created_at`, `updated_at`, `updated_by`.
- Unique `(id_lista, id_producto)`.
- El producto tiene que ser de la tienda de la lista y no estar borrado. Se valida en la RPC y en el `WITH CHECK` con el helper `fn_lista_precio_tienda(id_lista)`, `SECURITY DEFINER` con `search_path = pg_catalog`.
- Policies de lectura y escritura por la tienda de la lista.
- **Sin columna CUP** (D2): se calcula al leer.

**`app_dat_lista_precio_tpv`**
- `id_tpv` (PK, FK `app_dat_tpv`): garantiza **una lista por TPV**.
- `id_lista` (FK), `assigned_at`, `assigned_by`.
- TPV y lista tienen que ser de la misma tienda.
- Policies: SELECT si se puede leer la tienda del TPV; escritura con `fn_config_tienda_puede_escribir`.

**`app_dat_lista_precio_evento`** (historial, D18)
- `id` identity, `id_lista`, `id_tienda` (desnormalizado para RLS y filtros), `id_producto` y `id_tpv` (nulos según la acción).
- `accion` con check:
  - de la lista: `crear_lista`, `editar_lista`, `activar`, `desactivar`, `eliminar_lista`;
  - de productos: `agregar_producto`, `cambiar_precio`, `quitar_producto`, `ajuste_masivo`, `importar`;
  - de TPV: `asignar_tpv`, `desasignar_tpv`.
- `valor_anterior jsonb`, `valor_nuevo jsonb`, `uuid_usuario`, `origen` (`admin` | `admin_lite` | `sistema`), `client_uuid`, `id_lote uuid` (agrupa los eventos de una acción masiva o una importación), `created_at`.
- Lo escriben **solo** las RPC del §3.2, en la misma transacción que el cambio. Un replay idempotente no duplica eventos.
- RLS: SELECT para gerente, dueño y superadmin de la tienda. Sin policies de INSERT, UPDATE ni DELETE para `authenticated`.
- Índices por `(id_lista, created_at desc)`, `(id_producto, created_at desc)` e `(id_lote)`.

### 3.2 RPC

Todas `SECURITY DEFINER`, con `search_path = pg_catalog`, guarda de rol y tienda, y sin ejecución para `anon`.

| RPC | Uso |
|---|---|
| `fn_lista_precio_guardar(p_client_uuid, p_id_lista, p_id_tienda, p_nombre, p_descripcion, p_es_activa)` | Crear o editar la cabecera, y activar o desactivar |
| `fn_lista_precio_items_guardar(p_client_uuid, p_id_lista, p_items jsonb, p_origen text)` | Lote de altas, cambios y bajas (`[{id_producto, usd}]`; `usd = null` quita el producto). Base de la edición manual, del **quitar en lote** y de la **importación** (§4.1.3) |
| `fn_lista_precio_agregar_categoria(p_client_uuid, p_id_lista, p_id_categoria, p_id_subcategoria, p_solo_nuevos boolean default true)` | **Agregar por categoría** (D27). USD inicial = USD general vigente del producto. Los productos sin USD general se devuelven en `sin_precio_usd` y no se agregan. Con `p_solo_nuevos` no toca los que ya están en la lista |
| `fn_lista_precio_ajuste_porcentaje(p_client_uuid, p_id_lista, p_porcentaje numeric, p_ids_producto bigint[] default null)` | **Ajuste % masivo** (D27) sobre toda la lista o la selección. USD nuevo = `round(usd × (1 + p/100), 2)`; rechaza cualquier resultado ≤ 0 |
| `fn_lista_precio_asignar_tpv(p_client_uuid, p_id_lista, p_ids_tpv bigint[])` | Reemplaza el conjunto de TPV asignados. Rechaza un TPV de otra tienda, o uno que ya tenga otra lista sin desasignarla en la misma llamada |
| `fn_lista_precio_eliminar(p_client_uuid, p_id_lista)` | Borrado lógico y desasignación de sus TPV |
| `fn_lista_precio_tpv(p_id_tpv)` | **Lectura para el TPV y el sync**: lista asignada, `es_activa`, ítems con USD, el **CUP ya calculado y redondeado**, la tasa, el método y una `version`, que cambia si cambian la lista, la asignación, la tasa o el método |
| `fn_resolver_precio_tpv(p_id_tpv, p_ids_producto bigint[])` | Resolver en lote con la regla del §2 |
| `fn_lista_precio_historial(p_id_lista, p_id_producto, p_desde, p_hasta, p_limite, p_pagina)` | Historial paginado |
| `fn_lista_precio_por_producto(p_id_producto)` | Listas donde está el producto, con USD, CUP y TPV (D29) |

Idempotencia: `app_dat_operacion_offline_idempotencia` con `tipo` propio (`lista_precio_*`). La búsqueda por `client_uuid` comprueba `tipo` y `uuid_usuario`, lo que corrige el defecto de la RPC vieja.

### 3.3 RPC de catálogo y venta que deben devolver el precio resuelto

En main y newa ninguna lee hoy precios por TPV. Todas devuelven `precio_lista_cup`, `precio_lista_usd`, `origen_precio` e `id_lista`, además del general:

| Función | Cliente |
|---|---|
| `get_productos_by_categoria_tpv_search_meta_v3` | `ProductService` (catálogo) |
| `get_detalle_producto`, `get_detalles_productos_batch` | `ProductDetailService` (reciben el TPV; de paso se unifica el filtro `COALESCE(id_variante,0)=0`, que difiere entre main y newa) |
| `fn_productos_cocina_tpv` | catálogo de cocina |
| `buscar_producto_por_codigo_barras_v3` | `BarcodeService` |
| `fn_ofertas_tpv`, `fn_top_productos_tpv` | `HomeExtrasService` |
| `fn_listar_servicentro_productos`, `fn_get_servicentro_config` | `ServicentroService` (D24) |

No se tocan las funciones de carnaval ni de marketplace (D26). Se crea una versión nueva o se añaden parámetros con DEFAULT, para no romper clientes viejos (expansión → clientes → contrato).

El registro de venta (`fn_registrar_venta_v3`, producto-v1, mesa, pendientes) **no lee el precio general**: acepta el del cliente. Solo hay que admitir los campos nuevos en `snapshot_precio` de producto-v1.

### 3.4 Retiro del módulo viejo (D10)

Es destructivo: cada paso requiere confirmación explícita al ejecutarlo.

1. **F0 (seguridad, ya):** reescribir `fn_admin_caja_precio_tpv_offline` para que lance «módulo retirado», con el mismo `search_path`, en main y newa.
2. Antes del DROP:
   - respaldo de las 4 filas de main en `sql_updates/listas_precio_tpv/backup_app_dat_precio_tpv_main.sql`;
   - comprobación de dependencias (`pg_depend` y cuerpos que usan `fn_m01_tienda_de_tpv` / `fn_m01_tienda_precio_tpv`).
3. DROP de las policies `m01_precio_tpv_*`, la tabla y las funciones `fn_m01_resolver_precio_tpv`, `fn_m01_guardar_precio_tpv` y `fn_admin_caja_precio_tpv_offline`; los helpers `fn_m01_tienda_*`, solo si no tienen otros usos.
4. Avisar a la tienda 227 (TPV 239, productos 11151 y 11152) de que su configuración no se migra.

---

## 4. Clientes

### 4.1 `ventiq_admin_app`

#### 4.1.1 Pantallas

- **Listas de precios** (pestaña dentro de **Productos**, no entrada del `AdminDrawer`;
  `/price-lists` sigue registrada y precargada en `DrawerMenuService` como proxy de
  permiso para los enlaces de la ficha del TPV y del detalle del producto;
  permisos `price_list.view/edit/import` solo para gerente y dueño en `permissions_service.dart`):
  - Listado: nombre, activa, número de productos, TPV asignados, aviso de tienda sin tasa (D15).
  - **Editor de la lista**:
    - buscador paginado de productos (no el desplegable con todos);
    - USD editable por fila, con el CUP calculado (tasa y redondeo de la tienda) como referencia de solo lectura;
    - selección múltiple para **quitar en lote** y para el **ajuste %** sobre la selección;
    - botón **Agregar por categoría**, que muestra al terminar cuántos se agregaron y cuáles no tenían USD general;
    - botón **Ajuste % masivo** (toda la lista o la selección), con vista previa antes de confirmar.
  - **Asignación de TPV**: selector múltiple limitado a la tienda seleccionada. Muestra qué TPV ya tienen otra lista y pide confirmar el cambio.
  - **Historial**: pestaña con filtros por producto, usuario, TPV y fechas, y paginado. Los eventos de una acción masiva o una importación se agrupan por `id_lote`.
- **Ficha del TPV** (gestión de TPV, `tpv.dart`): muestra la lista asignada, con un acceso para abrirla o cambiarla. Sustituye la acción «Precios» del módulo viejo.
- **Detalle del producto** (`product_detail_screen.dart` y `product_detail_web_screen.dart`): bloque «Listas de precios» con cada lista, su USD, su CUP y sus TPV (`fn_lista_precio_por_producto`).
- Diseño de las tarjetas según la skill `ventiq-dashboard-ui` en web (≥ 1100 px) y en móvil.

#### 4.1.2 Eliminar del admin

- `services/tpv_price_service.dart`, `models/tpv_price.dart`, `models/tpv_price_money.dart`.
- `screens/tpv_prices_screen.dart`, `widgets/tpv_managements/add_price_tpv_product.dart`, `widgets/tpv_managements/tpv_price.dart`.
- La ruta `/tpv-prices`, la acción «prices» de `tpv.dart` y los permisos `tpv_price.*`.
- Los tests `tpv_price_money_test.dart` y los contratos de `m01_r08_r11_sql_contract_test.dart` que apuntan a esto.
- `TpvService.deleteTpv` / `validateTpvDeletion` / `getTpvStatistics`: dejar de consultar `app_dat_precio_tpv`; el bloqueo pasa a ser «tiene lista asignada»; corregir que escriben `es_activo` y `deleted_at`, columnas que `app_dat_tpv` no tiene.

#### 4.1.3 Importar y exportar (D28)

Hoy no hay nada reutilizable de precios por TPV: solo un parser sin pantalla y un `toExportRow` sin uso, que se eliminan. Se construye sobre la infraestructura del admin: el paquete `excel`, `FilePickerService` (web y móvil), el patrón de `ExcelImportService` / `ExcelImportScreen` y `ExportService`.

- **Exportar** la lista: columnas `id_producto`, `sku`, `nombre`, `precio_usd`, `precio_cup_referencia`.
  - Solo `id_producto` y `precio_usd` se leen al importar.
  - `sku`, `nombre` y `precio_cup_referencia` son de lectura para quien edita el archivo y se ignoran al importar.
  - Una lista vacía exporta la plantilla.
  - Opción **«Exportar catálogo como plantilla»**: todos los productos vendibles de la tienda con su `id_producto`, SKU, nombre y USD general como punto de partida. Así quien arma el Excel no tiene que buscar los ids.
- **Importar** (fusionar):
  1. Lectura del archivo y vista previa con **altas**, **cambios** (USD anterior → nuevo) y **errores**. Sin bajas, porque fusionar no quita nada. La vista previa muestra el nombre del producto que corresponde a cada `id_producto`, para detectar un id equivocado antes de confirmar.
  2. Identificación por **`id_producto`** exacto. El SKU del archivo no se usa para buscar.
  3. Errores, que no bloquean el resto de filas:
     - `id_producto` vacío o no entero;
     - `id_producto` inexistente;
     - producto de otra tienda;
     - producto borrado (`deleted_at` no nulo);
     - `id_producto` repetido dentro del mismo archivo;
     - USD vacío, no numérico o ≤ 0.
  4. Al confirmar, se envían las filas válidas a `fn_lista_precio_items_guardar` en lotes, con un `client_uuid` por lote y el mismo `id_lote` de historial (`accion = 'importar'`). La RPC vuelve a validar la tienda y el borrado: la vista previa no es la única barrera.
  5. Resultado descargable con los errores para corregirlos y reimportar.

### 4.2 `ventiq_app` — venta

- **Modelo**: `Product` y `ProductVariant` reciben `precioGeneralCup/Usd`, `precioCup/Usd` efectivos, `origenPrecio` (`lista|general`), `idLista` y `tasaLista`. Se respeta el campo existente `origenPrecioUsd`.
- **Fuentes del precio**, todas por el pipeline existente, sin otro catálogo:
  - `ProductService`, `ProductDetailService` (detalle, lote y `_unirPreciosVigentes`), `BarcodeService` y `HomeExtrasService`;
  - `QuickAddService` / `quick_add_sheet.dart`, la ruta de `orders_screen.dart` que arma ítems (~7700) y `package_product_screen.dart`;
  - `ServicentroService`, `servicentro_screen.dart` y `servicentro_cantidad_screen.dart` (D24);
  - después de cada merge de productos se invalidan los detalles en memoria.
- **Detalle (D5)**: `product_details_screen.dart` muestra «Precio TPV» destacado y «General» como referencia. Si gana una oferta (D14), indica cuál y el ahorro. Esto es solo en pantalla; no va al ticket (D30).
- **Promociones**: la base de lista se pasa explícita a `PromotionRules.resolveBasePrice` y `calculatePromotionPrices`. La comparación con la oferta de precio fijo va en un helper puro y testeable.
- **Precio personalizado (D23)**: `_getEffectiveBasePrice` / `_getOriginalBasePrice` devuelven la base de lista. `_applyCustomPrice` y `_clearCustomPrice` registran como original el precio de lista.
- **Sin tasa (D15)**: el detalle y el carrito bloquean la venta en CUP de ese producto con el aviso. En USD sigue permitida.
- **Multimoneda**: en productos de lista, el USD nativo es el de la lista y el CUP el calculado por el servidor. `MonedaVentaService` y el checkout por líneas ya trabajan con el precio nativo de la línea. El snapshot de producto-v1 guarda origen, lista, tasa y método de redondeo.
- **Carrito y órdenes (D7, D22)**: un sync que trae otra lista o tasa no recalcula las líneas ya agregadas en el carrito, la preorden, las pendientes ni las mesas.
- **Ticket y factura (D30)**: sin cambios de formato. Siguen imprimiendo el precio cobrado de la línea.

### 4.3 `ventiq_app` — sync y offline (D11, D21)

- Nuevo `SyncModule.priceList` en `AutoSyncService.syncModules`. Va en el conjunto que se baja siempre (junto a `storeConfig` y `promotions`) y en `device_offline_prep_service`.
- Guarda en SQLite o en la sección de offline data la respuesta de `fn_lista_precio_tpv`: lista, ítems con USD y **CUP del servidor**, tasa, método, `version` y fecha.
- El merge de productos aplica el precio de lista desde esa caché; el TPV no recalcula el CUP.
- Bloqueo de venta:
  - TPV con lista activa y caché vacía, de otra lista o con `version` distinta de la última conocida → no se agregan productos y se muestra «Sincroniza la lista de precios»;
  - sin conexión y sin caché → bloqueado;
  - TPV sin lista, o con la lista inactiva (D19) → sin bloqueo.
- Verificar los tres escenarios: online, offline con caché fresca, offline con caché vacía o caducada.

### 4.4 `ventiq_app` — Admin Lite (D12)

- Pantalla de listas en Admin Lite (sustituye `admin_tpv_prices_screen.dart` y `/admin-tpv-prices`): cabecera, productos con USD, quitar en lote, agregar por categoría, ajuste % y asignación de TPV. La importación y la exportación de Excel quedan solo en el admin.
- Cola con `AdminOpType` nuevos (`priceListSave`, `priceListItemsSave`, `priceListAddCategory`, `priceListAdjustPercent`, `priceListAssignTpv`) y `client_uuid`.
  - Llaman a las RPC del §3.2 **sin fallback a escritura directa**.
  - Un 42501 marca la operación como rechazada y no reintentable.
- Aplicación local optimista con marca `pending_local`.
- Conflictos: «último en llegar gana» por producto, y el historial lo registra.
- **Retirar** `AdminOpType.tpvPriceUpsert`. Las operaciones de ese tipo que queden en cola se marcan como descartadas, con el motivo visible en `admin_pending_ops_screen.dart`.
- Solo gerente y dueño; el servidor lo vuelve a validar.

### 4.5 `ventiq_app` — actualización obligatoria (D16)

Estado actual (`splash_screen.dart`, `categories_screen.dart`, `settings_screen.dart`, `update_service.dart`; RPC `fn_check_update`): **hoy no impide trabajar**.

| # | Hueco | Dónde |
|---|---|---|
| U1 | La comprobación del splash corre 3 s después de navegar al home. El splash ya está desmontado y la comprobación se cancela | `splash_screen.dart:67-75, 303-318` |
| U2 | Se omite con el dispositivo preparado full offline y en el selector de usuario offline | `splash_screen.dart:71, 81-83` |
| U3 | Categorías limita el diálogo a uno cada 3 h, también cuando la actualización es obligatoria | `categories_screen.dart:1211`, `user_preferences_service.dart:4865` |
| U4 | Solo se comprueba en Categorías; otros home (restaurante, servicentro) no lo comprueban | `splash_screen.dart:67` |
| U5 | El diálogo del splash se cierra con el botón atrás aunque sea obligatorio | `splash_screen.dart:352-356` |
| U6 | Un error de red se ignora y se sigue trabajando | `splash_screen.dart:329-333` |

Cambios:

- **Un único guardián** (`MandatoryUpdateGate`: servicio + pantalla completa) en lugar de tres diálogos duplicados.
  - Se ejecuta **antes** de navegar al home: en el splash, tras el login, el auto-login y el auto-login offline, y al volver online (`SmartOfflineManager`).
  - Si es obligatoria, muestra una pantalla sin «Más tarde» que no se cierra con atrás y solo ofrece «Descargar».
  - El intervalo de 3 h queda solo para las actualizaciones opcionales.
- **Caché del veredicto**: un dispositivo que supo que debía actualizar sigue bloqueado aunque quede offline.
- **Auto-sync**: las ventas pendientes de antes del bloqueo se siguen subiendo.
- Publicación: fila en `app_versiones` para `ventiq_app` con `actualizacion_obligatoria = true` y `version_minima` = la versión con listas. Hoy main tiene 2.9.5, mínima 2.8.0, no obligatoria.

---

## 5. Reportes (D9, D13, D17, D25, D31)

| Función | Cliente | Hoy | Cambio |
|---|---|---|---|
| `obtener_ipv` | `InventoryService` (IPV) | `valor_total_ventas` = cantidad × precio general | Ventas y margen sobre el importe cobrado; valor del inventario a precio general |
| `fn_reporte_ventas_ganancias` | `SalesService` | `COALESCE(precio general, promedio vendido)` | Ingreso = importe real; ganancia = importe − costo |
| `fn_reporte_ventas_con_proveedor_por_turno_v2`, `fn_reporte_cronologico_producto` | `SalesService` | Leen el precio general en parte del cálculo | Auditar; cambiar solo donde el ingreso o la ganancia usan el general |
| `fn_reporte_ventas_producto_por_moneda` | `SalesService` / Tiempo real | Agrupaba producto×moneda y **promediaba** el precio unitario | **Filas separadas** por precio cobrado × lista/general × costo USD (como `por_turno_v2`). Ingresos = Σ cobrado; `es_precio_lista` desde `snapshot_precio`. Script: `sql_updates/fn_reporte_ventas_producto_por_moneda.sql` |
| `fn_reporte_ventas_con_proveedor_precios_actuales` | `SalesService` | Precio vigente × cantidad | **Sin cambio** (D17) |
| `fn_reporte_ventas_con_proveedor5` | `SalesService` | No lee el precio general (comprobado en main) | Solo verificar que su ingreso sale de lo vendido |
| `fn_vista_precios_productos3`, `get_margenes_comerciales_by_tienda` | Precios / márgenes | Catálogo a precio general | Sin cambio |

- En todos se mantiene la exclusión de los productos que son solo ingredientes (D25), y se comprueba antes y después que siga funcionando.
- No se crea un reporte por lista (D31): el Tiempo real ya distingue lista vs general en filas del mismo producto.
- No se recalculan ventas, pagos ni liquidaciones históricas.
- Cada función modificada lleva su script, una prueba de contrato SQL y la comparación antes y después en newa.
- **Regla de fila (producto×moneda):** no promediar precios distintos. Misma gasolina a 400 CUP (general) y a 176 CUP (lista) → dos filas; qty × precio de cada fila cuadra con su total. Si además cambió el costo unitario USD, otra fila (igual que el reporte por turno).

---

## 6. Fases y despliegue

| Fase | Entregable | Puerta para pasar |
|---|---|---|
| **F0 — Seguridad** | Neutralizar `fn_admin_caja_precio_tpv_offline` en main y newa | md5 igual en ambos; la llamada falla para cualquier rol |
| **F1 — Esquema** | Tablas con RLS, `fn_lista_precio_redondear`, helpers, RPC del §3.2, historial | Casos SQL del §7.1 en newa con ROLLBACK; contratos en Dart |
| **F2 — Resolver y catálogo** | `fn_resolver_precio_tpv` y las funciones del §3.3, incluido el servicentro | Casos SQL del §7.1 |
| **F3 — Admin** | §4.1 completo (listas, masivas, importar/exportar, historial, ficha del TPV, detalle del producto) | Casos del §7.2 |
| **F4 — TPV** | §4.2 y §4.3 | Casos del §7.3 y venta online y offline en newa |
| **F5a — Guardián de actualización** | §4.5. **Se publica en una versión previa, sin listas** | Casos del §7.4; en dispositivo, el vendedor no pasa del bloqueo ni con atrás ni reiniciando |
| **F5b — Piloto** | Publicar la versión con listas como obligatoria. Piloto **en la tienda del usuario** (D32): una lista asignada a parte de sus TPV, con otros sin lista para comparar | Casos manuales del §7.5. **Vuelta atrás**: desactivar la lista (D19) devuelve el precio general en el siguiente sync, sin tocar datos |
| **F6 — Admin Lite** | §4.4 | Casos del §7.3 (cola) |
| **F7 — Reportes** | §5, más la consulta de revisión «ventas en TPV con lista sin snapshot de lista» | Comparación antes y después en newa; sin listas, idéntico |
| **F8 — Contrato** | DROP del módulo viejo (§3.4) | Confirmación explícita; respaldo; sin dependencias |

Cada fase se aplica primero en newa y luego en main con la misma huella. Los defectos se anotan en `tasks/hallazgos_pruebas_newa.md`.

---

## 7. Verificación: casos concretos

Datos base de todos los casos: tienda T con tasa USD→CUP 400 y método `NO_REDONDEAR`; tpv1 y tpv2 con la lista L activa; tpv3 sin lista. Productos:
- P1: general 5 USD / 2000 CUP; en L a 4 USD.
- P2: general 3 USD; no está en L.
- P3: con variantes, «S» con precio propio 6 USD y «M» sin precio propio; en L a 5 USD.
- P4: presentación caja ×12; en L a 1 USD.
- F1 (combustible): general 1,25 USD/litro; en L a 1,1 USD/litro.

### 7.1 SQL (newa, con ROLLBACK)

| # | Caso | Esperado |
|---|---|---|
| S1 | Resolver P1 en tpv1 / tpv3 | 4 USD, 1600 CUP, `lista` / 5 USD, 2000 CUP, `general` |
| S2 | P2 en tpv1 | General, `origen = general` |
| S3 | L inactiva; P1 en tpv1 | General (D19) |
| S4 | P3 «S» / «M» en tpv1 | 6 USD general / 5 USD de lista (D3b) |
| S5 | Tasa 437,5, P1 en L; cada método | `NO_REDONDEAR` → 1750; por exceso 1750; múltiplo de 5 → 1750; con 1,1 USD → 481,25: `NO_REDONDEAR` → 481, por exceso → 482, múltiplo de 5 → 480, múltiplo de 5 por exceso → 485 |
| S6 | Sin tasa | `cup = null`, USD presente |
| S7 | Producto de otra tienda en `items_guardar` | Rechazo; la lista no cambia |
| S8 | Asignar un TPV de otra tienda | Rechazo |
| S9 | Asignar tpv1 a una segunda lista sin desasignarlo | Rechazo |
| S10 | Vendedor de T: leer L / escribir L | Permitido / 42501 |
| S11 | Gerente de otra tienda / anon | 42501 / sin ejecución |
| S12 | Replay del mismo `client_uuid` | Sin cambios ni eventos duplicados |
| S13 | `agregar_categoria` con un producto sin USD general | Se omite y aparece en `sin_precio_usd` |
| S14 | Ajuste +10 % sobre L | P1 4,4 USD; un evento por producto con el mismo `id_lote` |
| S15 | Ajuste −100 % | Rechazo completo |
| S16 | Cada cambio | Un evento con valor anterior y nuevo; el cliente no puede escribir ni borrar el historial |
| S17 | `fn_lista_precio_tpv` tras cambiar la tasa | `version` distinta |
| S18 | Servicentro en tpv1 | F1 a 1,1 USD → 440 CUP |
| S19 | `fn_admin_caja_precio_tpv_offline` tras F0 | Error «módulo retirado» |

### 7.2 Admin (`flutter test` desde `ventiq_admin_app`)

| # | Caso | Esperado |
|---|---|---|
| A1 | Importar un Excel con alta, cambio, `id_producto` inexistente, producto de otra tienda, producto borrado, `id_producto` repetido en el archivo, id no entero y USD 0 | Vista previa: 1 alta, 1 cambio, 6 errores con su motivo; lo no incluido no se quita |
| A1b | Fila con un SKU que no coincide con su `id_producto` | Se importa por el id; el SKU se ignora; la vista previa muestra el nombre real del producto |
| A1c | Exportar catálogo como plantilla, llenar USD e importar | Todas las filas con USD entran como altas |
| A2 | Exportar e importar el mismo archivo | Sin cambios |
| A3 | Editor con tienda sin tasa | Aviso visible; el CUP de referencia aparece vacío |
| A4 | Permisos | El supervisor no ve la pantalla de listas |
| A5 | Ficha del TPV y detalle del producto | Muestran la lista y el precio |
| A6 | Compilación | `test/app_compile_test.dart`, `test/drawer_menu_test.dart` |

### 7.3 TPV (`flutter test` desde `ventiq_app`)

| # | Caso | Esperado |
|---|---|---|
| T1 | Detalle de P1 en tpv1 | Muestra 4 USD (cobra) y 5 USD (general) |
| T2 | Promoción del 10 % sobre P1 | 3,60 USD |
| T3 | La misma promoción con oferta fija de 3,50 | Cobra 3,50 e indica la oferta |
| T4 | Recargo del 5 % | 4,20 USD |
| T5 | Promoción con `precio_base` 5 guardado | Se calcula sobre 4, no sobre 5 |
| T6 | Precio personalizado −10 % y luego Restablecer | 3,60 y vuelta a 4; el registro guarda 4 como original |
| T7 | P4 caja ×12 | 12 USD |
| T8 | Combustible: 10 litros / 880 CUP | 4400 CUP / 2 litros |
| T9 | Sync con otra tasa y P1 ya en el carrito | La línea del carrito conserva su precio y una línea nueva toma el nuevo (D22) |
| T10 | Offline con caché fresca | Cobra el precio de lista |
| T11 | Offline sin caché, o con la `version` caducada | Bloqueado con el aviso |
| T12 | Lista inactiva | Sin bloqueo, precio general |
| T13 | Sin tasa | P1 bloqueado en CUP con el aviso; permitido en USD |
| T14 | Ticket (Bluetooth, WiFi, web, Sunmi) y factura PDF de una venta de P1 | Solo el precio cobrado (4 / 1600), sin general ni ahorro |
| T15 | Snapshot producto-v1 | Origen `lista`, `id_lista`, tasa y método |
| T16 | Paridad Dart↔SQL de los pasos 4–8 del §2 | Mismo resultado |
| T17 | Cola de Admin Lite: replay, 42501 y `tpvPriceUpsert` viejo | Idempotente; rechazada sin reintentos; descartada y visible |
| T18 | Regresión | `test/home/product_detail_price_cache_test.dart`, `test/home/product_detail_phase5_test.dart`, `test/checkout_payment_lines_test.dart`, `test/multimoneda_core_test.dart`, `test/descuento_multimoneda_test.dart`, `test/sync_unificado_test.dart`, `test/customer_invoice_offline_test.dart`, `test/home/app_compile_test.dart` |

### 7.4 Guardián de actualización

| # | Caso | Esperado |
|---|---|---|
| G1 | Obligatoria | No entra al home desde el splash, el login, el auto-login ni el offline; atrás no cierra |
| G2 | Opcional | Entra; el diálogo respeta el intervalo de 3 h |
| G3 | Sin red con el veredicto obligatorio en caché | Bloqueado |
| G4 | Sin red y sin veredicto | Entra |
| G5 | Home restaurante o servicentro | También bloquea |

### 7.5 Manual en el piloto (tienda del usuario)

**Guía lista para ejecutar: `docs/planes/listas-precios-tpv/PRUEBA_MANUAL_TIENDA_9_65W.md`**
(tienda 9 «65W» de newa, con los datos ya creados y verificados el 2026-12-12: lista
con tres productos, TPV 7 con lista y TPV 34 sin lista, tasa fija 440, vendedor,
stock, categorías y subcategorías). Cubre las dos apps paso a paso, los casos de
error (producto sin precio en USD, ajuste −100 %, importación con ids inválidos),
el bloqueo offline, la lista inactiva y la ausencia de tasa, más las consultas de
verificación y la vuelta atrás. Los datos de prueba montados primero en la tienda
45 se borraron y esa tienda quedó como estaba.

- Venta en tpv1 (con lista) y en tpv3 (sin lista), online y offline, en CUP y USD.
- Ticket impreso en la impresora real de la tienda.
- Cambio de tasa y su efecto en el CUP tras el sync.
- Combustible si la tienda lo tiene.
- Desactivar la lista y comprobar la vuelta al general.

Las pruebas locales y los contratos no sustituyen la ejecución en PostgreSQL ni la venta real.

---

## 8. Riesgos

| Riesgo | Mitigación |
|---|---|
| Un TPV viejo cobra el general en un TPV con lista | F5a/F5b. **Riesgo residual**: un dispositivo que no se conecta desde la publicación vende con la versión vieja hasta que se conecta. Se detecta con la consulta de revisión de F7, sin reprocesar |
| El guardián bloquea a un vendedor a mitad de turno | Publicar fuera de horario y avisar; las ventas pendientes se suben tras actualizar |
| Precio online distinto del offline tras un cambio de tasa | Esperado (D21): el TPV usa el CUP del último sync. La `version` lo marca como caducado al sincronizar |
| Redondeo a entero con `NO_REDONDEAR` distinto del general | Decisión explícita (D20); se muestra en el editor y en el historial |
| Un `id_producto` mal escrito en el Excel cambia el precio de otro producto de la tienda | La vista previa muestra el nombre real de cada id antes de confirmar; la plantilla exportada ya trae los ids; el historial agrupa la importación por `id_lote`, con el USD anterior de cada producto, para ver qué cambió y corregirlo |
| La promoción usa su `precio_base` y se come la lista | Base explícita; caso T5 |
| Una pantalla de venta queda sin el precio de lista | Inventario de fuentes del §4.2 y casos T1–T8 |
| DROP prematuro del módulo viejo | F0 lo neutraliza ya; el DROP va al final, con confirmación |
| Conflictos de edición offline en Admin Lite | Último en llegar gana por producto, con historial |

---

## 9. Pendiente

1. **Piloto en newa: montado el 2026-12-10 en la tienda 44 «Yoe Store»** (dev, a
   petición del usuario). Lista «Piloto listas (dev)» (la 11) con Gasolina
   (producto 167) a 2,50 USD, asignada al TPV 24 «Caja 1»; TPV 32 «Piloto sin
   lista» queda sin lista para comparar. Verificado con `fn_resolver_precio_tpv`:
   TPV 24 → 2,50 USD / 2 125 CUP (`origen = lista`); TPV 32 → 3 USD / 2 550 CUP
   (`origen = general`). Método de la tienda: `REDONDEAR_A_MULT_5_POR_EXCESO`
   (2 125 ya es múltiplo de 5). **Vuelta atrás:** desactivar la lista (D19) deja
   los dos TPV con el precio general en el siguiente sync, sin tocar datos.
   Falta el piloto en **main**, que necesita el `id_tienda` y el pase de scripts.
2. **Arranque aprobado el 2026-12-10.** F0, F1, F2, F3, F5a, F4, F7 y F6 están
   implementadas y aplicadas en newa. **F8 (DROP) quedó expresamente en script,
   sin ejecutar**, por decisión del usuario en esa fecha.
