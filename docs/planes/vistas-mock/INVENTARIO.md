# Inventario de vistas mock / muertas — `ventiq_admin_app`

Auditoría de solo lectura hecha el 2026-12-08 contra el árbol `lib/` y **la BD del proyecto
Supabase de debug** (`mcp__supabase-debug`, tablas `information_schema` + `pg_proc`).

Veredictos:

| Veredicto | Significado |
|---|---|
| `MOCK` | La fuente principal de la vista es una lista/mapa literal o un método `_getMock*`. |
| `PARCIAL` | Datos reales + una parte fabricada (métricas, feed, fallback hardcodeado). |
| `REAL` | Lee y escribe en Supabase por service/RPC. Aunque la RPC no esté versionada. |
| `MUERTA` | Cero importadores/instanciaciones: ni ruta, ni `Navigator`, ni test. |
| `SIN BACKEND` | Cableada, honesta (muestra vacío), pero las RPC que invoca no existen. |

> Corrección a la premisa inicial: la mayoría de las pantallas **no** son mock. El dato falso
> está concentrado: 6 pantallas de Marketing/CRM, 1 de Finanzas, 4 fallbacks dentro de pantallas
> de inventario y 4 servicios con `_getMock*`. El resto del problema es **backend ausente o no
> versionado** y **código muerto**.

---

## 1. Marketing y CRM

> **Fase 2 completada (2026-12-08).** Las cinco pantallas de Marketing ya leen de Supabase, la
> allowlist del contrato anti-mock se quedó sin ellas y las RPC rotas están corregidas (§6.1). La
> columna "Veredicto" refleja el estado **inicial** de la auditoría; el estado actual está en el
> tracker de [`PLAN.md`](./PLAN.md).

Entradas del drawer: `admin_drawer.dart:494-505` (Marketing) y `:588-601` (CRM). Ambas abren un
dashboard. Submódulos vía `widgets/marketing_menu_widget.dart:97-116`.

| Pantalla | Veredicto | Evidencia clave | Fuente correcta | Esfuerzo |
|---|---|---|---|---|
| `marketing_dashboard_screen.dart` | **MOCK** | sin imports de service (`:1-5`); KPIs `'12'/'3'/'1,245'` (`:106-129`); actividad inventada (`:282-304`) | `MarketingService.getDashboardSummary` → `fn_marketing_dashboard_resumen` (ambos existen, 0 llamadores) | M |
| `campaigns_screen.dart` | **PARCIAL** | intenta `listCampaigns` (`:33`); en `catch` cae a `_getMockCampaigns` (`:52-111`); KPI de `_getMockDashboardData` (`:155-156`); castea `presupuesto_usado/alcance/conversiones/roi` que no existen en la tabla (`:249-255`) | `fn_listar_campanas` (falla, ver §6) + `app_mkt_campanas` | M |
| `communications_screen.dart` | **MOCK** | lista literal `:16-82`; KPIs sobre ella `:113-118`; crear solo snackbar `:477-492`; editar TODO `:543-550` | `fn_listar_comunicaciones` + `fn_insertar_comunicacion` (existen) | M |
| `segments_screen.dart` | **MOCK** | lista literal `:16-89`; editar TODO `:507-513`; toggle/borrado mutan memoria `:516-549` | `fn_listar_segmentos` (devuelve `RANDOM()`, §6) + `fn_insertar_segmento` | L |
| `analytics_screen.dart` | **PARCIAL** | único real: pasivo de puntos `:31-51`; 4 mapas literales `:54-87`; gráfico placeholder `:453-472` | `fn_marketing_metricas_rendimiento`, `fn_analisis_promociones`, `fn_analisis_clientes` | L |
| `crm_dashboard_screen.dart` | **PARCIAL** | KPIs reales (`:33`); "Actividad Reciente" literal `:313-339`; servicio inventa `loyaltyPoints = totalCustomers*50` (`dashboard_service.dart:471`) y `recentInteractions: 45` (`:481`) | `CustomerService.getCustomerMetrics` + `SupplierService` | S |
| `crm_analytics_screen.dart` | **PARCIAL** | tendencia con `FlSpot` fijos `:315-337`; deltas `'+12%'...` literales `:363-373`; barras sobre `uniqueProducts=0` `:232` | no hay RPC de series CRM | M |
| `crm_relationships_screen.dart` | **PARCIAL** | resumen real `:50`; 3 tabs literales `:241-287`, `:399-424`, `:496-529` (`itemCount: 5/8/4`); "Agregar" diálogo vacío `:681`; "Detalle" TODO `:664` | `InteraccionesService`, `SupplierService`; "Oportunidades" **no tiene tabla** | L |
| `loyalty_screen.dart` | **REAL** | lee/escribe `pts.*` (`:100-116`, `:223-338`); estados vacíos `:615-626` | `PuntosAdminService` | — |
| `promotions_screen.dart` | **REAL** | `Future.wait` lista/tipos/stats `:78-89` | `fn_listar_promociones2`, `fn_estadisticas_promociones` | S* |
| `promotion_detail_screen.dart` | **REAL** | `getPromotionById` `:88`; productos `:43-86` | `listar_productos_promocion` **no existe** → lista vacía | S |
| `promotion_form_screen.dart` | **REAL** | alta/edición reales `:526-685` | `fn_insertar_promocion`, `fn_actualizar_promocion` | S* |

\* `S` = limpiar mocks muertos y un fallback, no recablear.

---

## 2. Finanzas

> **Fases 4 y 5 completadas (2026-12-09).** El backend existe (`fn_fin_*` sobre las analíticas
> previas, más `app_cont_presupuesto` y `app_cont_aprobacion_gastos`), los dos servicios usan las
> fachadas y `financial_reports_screen` está reescrita. Sin datos de prueba en costos de
> producción. La columna "Veredicto" refleja el estado **inicial** de la auditoría.

Única entrada de drawer: `admin_drawer.dart:558-570` → `/financial`; submenú
`financial_menu_widget.dart:128-172`.

| Pantalla | Veredicto | Evidencia clave | Fuente correcta | Esfuerzo |
|---|---|---|---|---|
| `financial_screen.dart` | REAL | carga `:54-97` | `app_cont_historial_actividades` | S |
| `financial_dashboard_screen.dart` | **SIN BACKEND** (fase 4 lo construye) | consume `:55-66`; no inventa, muestra vacío `:164-233` | `fn_sales_metrics`, `fn_inventory_metrics` **no existen**; se construyen como fachada sobre §2.b | L |
| `financial_reports_screen.dart` | **SIN BACKEND** (fase 4 lo construye) | consume `:52-69`; mocks **comentados** `financial_reports_service.dart:31-42` y ss. | 6 `fn_fin_*` no existen; se construyen sobre §2.b + 2 tablas nuevas | L |
| `financial_expenses_screen.dart` | REAL con acciones rotas | cargas `:68-166`; editar TODO `:1903/:1968`; borrar contra tabla inexistente `:1930` (`app_cont_operaciones_pendientes`) | `financial_service.deleteExpense` `:778`, `updateExpense` `:791` | M |
| `financial_setup_screen.dart` | REAL | `:41-48` | `app_nom_categoria_gasto`, `app_cont_centro_costo`, `app_cont_tipo_costo` | S |
| `financial_configuration_screen.dart` | REAL | `:30` | ídem | S |
| `financial_activity_history_screen.dart` | REAL | `:59/:85` | `app_cont_historial_actividades` | — |
| `cost_assignments_screen.dart` | REAL (duplica management) | `:70-75` | `app_cont_asignacion_costos` | S |
| `cost_assignments_management_screen.dart` | REAL | `:29-32` | ídem | — |
| `cost_centers_management_screen.dart` | REAL | `:25` | `app_cont_centro_costo` | — |
| `cost_types_management_screen.dart` | REAL | `:79` | `app_cont_tipo_costo` | — |
| `expense_categories_management_screen.dart` | REAL | `:26-27` | `app_nom_categoria_gasto` | — |
| `cost_audit_screen.dart` | MUERTA | cero imports | — | S |
| `exchange_rates_screen.dart` | MUERTA | cero imports | ya cubierto por Settings | S |
| `units_management_screen.dart` | MUERTA | cero imports; **única UI** de conversiones (`:42-43`) | `restaurant_service` | M |
| `internal_operations_screen.dart` | MUERTA + a medias | cero imports; handlers no-op `:469-483` | no es finanzas: transferencias | S |
| `production_costs_screen.dart` | **PARCIAL** | `_createTestData` con "Pizza Margherita (PRUEBA) 15.99" `:1869-1907`, invocado en vacío `:98-99` y en error `:144-145` | `RestaurantService.getPlatosElaborados` `:402` | S |
| `restaurant_cost_management_screen.dart` | MUERTA | cero imports | misma fuente que production_costs | S |
| `profit_margins_management_screen.dart` | REAL | `:26`; comentarios obsoletos `:426/:446` | `app_cont_margen_comercial` | S |

### 2.b Backend financiero: lo que ya existe (revisión previa al plan)

Las 15 RPC que invocan `financial_dashboard_service.dart` y `financial_reports_service.dart` **no
existen** en la BD, salvo `fn_fdi_reporte_caja`. Pero el cálculo sí está hecho en funciones que hoy
no consume ninguna app del repo:

| Necesidad | RPC existente | Consumidores actuales |
|---|---|---|
| Ventas, ticket, margen, métodos de pago, top productos/categorías, resumen diario | `fn_analisis_ventas_filtrado(...)` | 0 en el repo |
| Costo de lo vendido y ganancia por producto | `fn_reporte_ventas_gananciasv5(...)` | 0 |
| Rentabilidad por producto en periodo | `fn_analisis_productos_venta3(...)` | 0 |
| Top utilidad / utilidad negativa | `fn_top_utilidad_productos`, `fn_productos_utilidad_negativa` | 0 |
| Margen configurado por producto | `get_margenes_comerciales_by_tienda` | `margin_service.dart:15` |
| Valor/estado de inventario | `get_inventario_analisis_tienda_json`, `fn_dashboard_analisis_tienda` | `analytics_service.dart:146`, `dashboard_service.dart:80` |
| Caja/liquidez | `fn_fdi_reporte_caja` | `reportes_service` |
| Utilidad unitaria | `fn_obtener_utilidad_producto` | 0 |

**Riesgo de seguridad detectado en esas funciones**: `get_inventario_analisis_tienda_json` y
`fn_dashboard_analisis_tienda` son `SECURITY DEFINER`, no validan que la tienda pertenezca al
usuario, y 7 de ellas tienen `EXECUTE` para `PUBLIC`/`anon`. Cualquier llamada anónima con un
`id_tienda` ajeno devuelve sus datos. La fase 4 lo cierra: fachada `SECURITY INVOKER` con
`fn_validar_acceso_tienda` y `revoke ... from public, anon` en el mismo `.sql`.

---

## 3. Inventario, productos y almacenes

| Pantalla / servicio | Veredicto | Evidencia clave | Acción |
|---|---|---|---|
| `services/transfer_service.dart` | **MUERTA (mock puro)** | devuelve mock sin condición `:99-100`, `:178-183`, `:202-203`; `create` no escribe (insert comentado `:68-71`); único rastro: import sin uso en `inventory_service.dart:9` | **borrar** (la pantalla real usa `InventoryService.transferBetweenLayouts` → `fn_transferir_inventario_entre_layouts`) |
| `services/category_service.dart` | PARCIAL | catch devuelve `_getMockCategories()` con 3 categorías y `productCount 45/23/18` (`:103-109`, `:243-279`) | quitar mock; error visible. Afecta Ajustes › Categorías |
| `services/store_selector_service.dart` | PARCIAL | `_getMockStores()` "Tienda Principal/Sucursal Norte/Sur" ids 1/2/3 (`:395-419`), solo `kDebugMode` (`:149-154`) | quitar; deja `[]` + error |
| `services/warehouse_service.dart` | REAL con log falso | `print('usando datos mock')` `:57/:137` seguido de `throw` | corregir log, unificar 2 métodos |
| `services/promotion_service.dart` | PARCIAL | 3 `_getMock*` **muertos** `:716/:768/:801`; `_getMockPaymentMethods` `:675` inalcanzable | borrar 4 métodos |
| `inventory_operations_screen.dart` | PARCIAL | 9 tipos de operación hardcodeados `:757-784` | error visible; `app_nom_tipo_operacion` |
| `warehouse_detail_screen.dart` | PARCIAL | 4 tipos de layout hardcodeados `:1338-1360`; 3 condiciones `:1411-1430` | borrar; no guardar sin catálogo |
| `inventory_reception_screen.dart` | PARCIAL (riesgo de integridad) | `inventory_service.dart:4613-4623` completa la recepción por `fn_registrar_cambio_estado_operacion`, que **no actualiza `precio_promedio`** | bloquear fallback o marcarlo |
| `productos_zona_destino_screen.dart` | PARCIAL | agrega "última fila por clave" en cliente `:50-63` sobre `order by id desc` | usar `fn_inventario_saldo_por_clave` |
| `inventory_web_screen.dart` | REAL, alcance incompleto | pasa `assignedWarehouseId: null` `:313-316` | pasar rol/almacén como móvil |
| `products_web_screen.dart` | **MUERTA** | 0 instanciaciones; `/products` monta `ProductsScreen` también en web | **no tocar** (decisión 2026-12-08) |
| `product_detail_web_screen.dart` | **MUERTA (transitiva)** | único origen `products_web_screen.dart:1110` | **no tocar** (decisión 2026-12-08) |
| `inventory_screen.dart` | REAL | botón "filtro avanzado" muerto `:474-476` | quitar o implementar |
| `inventory_warehouse_screen.dart` | REAL | `IconButton` sin acción `:1240-1243` | enlazar o quitar |
| `inventory_stock_screen`, `inventory_transfer_screen`, `inventory_adjustment_screen`, `inventory_extraction_screen`, `inventory_extractionbysale_screen`, `inventory_ipv_report_screen`, `inventory_dashboard`, `add_warehouse_screen`, `warehouse_screen`, `product_movements_screen`, `products_screen`, `products_dashboard_screen`, `product_detail_screen`, `precios_productos_screen`, `catalogo_productos_screen`, `caducidades_screen`, `productos_con_existencia_screen`, `elaborated_products_extraction_screen` | REAL | sin literales de datos | sin cableado; versionar RPC (§6) |

---

## 4. TPV, RRHH, catálogos, reportes y compras

> **Muerte verificada el 2026-12-10** (fase 7): `vendor_management`, `store_detail`,
> `restaurant_cost_management`, `cost_audit`, `internal_operations` y `exchange_rates` tienen 0
> importadores y 0 usos de su clase fuera de su propio archivo. **No se borran** por decisión del
> usuario; quedan como código sin ruta. La excepción es `vendor_management_screen.dart`, del que
> ahora se importan dos diálogos (ver fila).

| Pantalla | Veredicto | Detalle |
|---|---|---|
| `tpv_management_screen.dart`, `tpv_prices_screen.dart`, `cocinas_management_screen.dart`, `servicentro_management_screen.dart` | REAL | delegan en widgets/servicios; RPC `fn_*servicentro*`, `fn_cocinas_*` existen |
| `subscription_detail_screen.dart` | REAL | sin pasarela de pago **por diseño** (renovación manual) |
| `store_data_management_screen.dart` | REAL | único editor de datos de tienda |
| `settings_screen.dart` | REAL | `/settings` y `/categories` montan el mismo widget (`main.dart:228,270`) |
| `wifi_printers_screen.dart` | PARCIAL aceptado | persistencia solo en `SharedPreferences` (`wifi_printer_service.dart:35-98`); **se queda local** por decisión 2026-12-08 |
| `workers_screen.dart`, `edit_worker_multi_role_screen.dart`, `hr/*` (7) | REAL | duplicidad: `edit_worker_multi_role` y `hr_worker_config` editan lo mismo |
| `vendor_management_screen.dart` | ~~MUERTA~~ **fuente de diálogos** | Re-verificado el 2026-12-10: `VendedorManagementScreen` no se monta (0 importadores de la clase). Sus dos diálogos de alta (`CreateVendedorFromWorkerDialog`, `CreateVendedorFromScratchDialog`) se importan desde `widgets/tpv_managements/vendor.dart`; la pantalla en sí sigue sin ruta. |
| `store_detail_screen.dart` | **MUERTA** | duplica `store_data_management_screen` |
| `importadora/estados_factura_screen.dart` | REAL (duplicado exacto) | 535 líneas idénticas a `pago_proveedores/estados_factura_proveedores_screen.dart` |
| `pago_proveedores/estados_factura_proveedores_screen.dart` | REAL (duplicado) | ídem |
| `pago_proveedores/monedas_proveedores_screen.dart` ↔ `depositos_bancarios/monedas_depositos_screen.dart` | REAL (duplicado) | 303/303 líneas |
| `depositos_bancarios/tipos_extraccion_screen.dart` ↔ `estados_deposito_screen.dart` | REAL (duplicado) | 536/535 |
| `depositos_bancarios/bancos_screen.dart` | REAL | patrón a seguir del CRUD |
| `reportes/reportes_screen.dart` + secciones | REAL | orquesta 9 bloques con caché |
| `compras/*` (7 pantallas + widgets) | REAL | `fn_fdi_compra_*`, `fn_fdi_reporte_*` existen |

---

## 5. Rutas que no existen (la entrada lleva al splash)

`main.dart` resuelve ruta desconocida con `SplashScreen` (`:206-213`), así que estos `pushNamed`
no fallan con error: **devuelven al splash**.

> **Estado 2026-12-08:** las cinco rutas de Marketing/CRM ya están corregidas (fases 2 y 3).
> Pendiente: `/warehouses` (`location_selector_widget.dart:173` → `/warehouse`).

| Ruta usada | Desde | Ruta real |
|---|---|---|
| `/marketing-analytics` | `marketing_dashboard_screen.dart:223` (tarjeta "Análisis") | `/analytics` — corregida |
| `/crm-interactions` | `widgets/crm/crm_menu_widget.dart:131` | `/interacciones-clientes` — corregida |
| `/crm-opportunities` | `crm_menu_widget.dart:134` | eliminada (sin tabla) |
| `/crm-reports` | `crm_menu_widget.dart:140` | `/reportes` — corregida |
| `/crm-settings` | `crm_menu_widget.dart:143` | `/settings` — corregida |
| `/warehouses` | `widgets/location_selector_widget.dart:173` | `/warehouse` — **pendiente** |

Entradas del drawer que abren un dashboard: **Marketing** (`/marketing-dashboard`) y **CRM
Empresarial** (`/crm-dashboard`); ambos ya leen datos reales.

---

## 6. Backend: RPC rotas, no versionadas o inexistentes

Verificado en el proyecto de **debug**. "No versionada" = existe en remoto pero no en
`ventiq_admin_app/lib/sql`, `supabase/migrations` ni `sql_updates`.

### 6.1 Rotas (fallan al ejecutarse)

| Objeto | Problema | Consecuencia |
|---|---|---|
| `fn_listar_campanas(bigint,int,int)` | devuelve `c.metricas` (columna **numeric**) como `jsonb`; no hay cast numeric→jsonb | la RPC lanza; `MarketingService.listCampaigns` lo traga (`marketing_service.dart:98-99`) y devuelve `[]`; `CampaignsScreen` cae al mock |
| `fn_listar_segmentos(bigint)` | `total_clientes` = `(RANDOM()*100+10)::INTEGER` | cifra aleatoria en cada carga |
| `fn_analisis_promociones(...)` | usa `p.denominacion`; la columna de `app_mkt_promociones` es `nombre` | lanza |
| `fn_registrar_evento_fidelizacion` | `p_tipo_evento varchar` vs columna `tipo_evento smallint` | revisar al cablear fidelización vieja |
| `fn_listar_campanas(bigint,boolean)` | firma válida pero sin `metricas`; no sirve a las tarjetas actuales | — |

**Corregidas en la fase 2a** (migraciones `mkt_fix_*` y `fn_validar_acceso_tienda_fix`):
`fn_validar_acceso_tienda` (usaba `app_dat_tienda.activa`, inexistente → **toda** RPC de
Marketing fallaba), `fn_listar_campanas` (numeric→jsonb), `fn_listar_segmentos` (`RANDOM()`),
`fn_analisis_promociones` (`p.denominacion`), `fn_listar_comunicaciones` (`text` vs
`character varying`), `fn_marketing_dashboard_resumen` y `fn_marketing_metricas_rendimiento`
(`fecha_evento` inexistente; `date - date > interval`), `fn_listar_eventos_fidelizacion`
(`puntos`/`tipo_evento`), `fn_analisis_clientes` (agregado anidado y sin filtro de tienda).

### 6.2 Invocadas y ausentes

> **Cierre 2026-12-10.** De las 38 RPC que invoca el admin, 20 no estaban en ningún `.sql` del
> repo. Se versionaron 5 nomencladores pequeños y estables en
> `sql_updates/rpc_catalogos_marketing_layout_v1.sql` (aplicado y verificado ejecutándolos).
> El resto queda como deuda declarada abajo.
>
> **Hallazgo nuevo:** `fn_crear_variante` **no existe en la BD**. Solo la llama
> `VariantService.createVariantRecord` (`variant_service.dart:666`), que a su vez **no tiene
> llamadores**: es código muerto que fallaría en runtime si alguien lo conectara. No se tocó
> porque no está en ninguna ruta viva.

- `fn_count_pending_operations_optimized`
- Las 15 RPC `fn_*_metrics`/`fn_profit*`/`fn_trend*`/`fn_budget*` **ya no se invocan**: los dos
  servicios financieros usan las fachadas `fn_fin_*` de la fase 4.
- `listar_productos_promocion`
- **Deuda de versionado restante** (existen en main, no en el repo): grupo de atributos/variantes
  (`fn_crear_atributo`, `fn_actualizar_atributo`, `fn_eliminar_atributo`,
  `fn_crear_opcion_atributo`, `fn_actualizar_opcion_atributo`, `fn_eliminar_opcion_atributo`,
  `fn_listar_atributos_con_opciones`, `fn_listar_subcategorias_por_atributo`,
  `fn_listar_productos_por_atributo`, `fn_eliminar_variante_subcategoria`), notificaciones
  (`fn_limpiar_notificaciones_expiradas`, `fn_marcar_todas_notificaciones_leidas`) y dos grandes:
  `reporte_ordenes_json_v2` (~17 KB) y `get_bcg_productos_sin_log` (~15 KB).
  Volcarlas con:
  ```sql
  select pg_get_functiondef(p.oid)
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.proname in ('<nombre1>', '<nombre2>');
  ```
- `app_crm_*` / `fn_crm_*`: **no existe nada** (ni tablas ni RPC) → "Oportunidades" y las series
  CRM no tienen fuente.
- Tablas ausentes usadas por el cliente: `app_cont_presupuesto` y `app_cont_aprobacion_gastos`
  **creadas en la fase 4**; siguen ausentes `app_cont_operacion_gasto` y
  `app_cont_operaciones_pendientes` (esta última se usa en el borrado de gastos y se corrige en la
  fase 5).

### 6.3 Columnas que las pantallas pintan y no existen

- `app_mkt_campanas`: `presupuesto_usado`, `alcance`, `conversiones`, `roi` (solo `presupuesto` y
  `metricas numeric`).
- `app_mkt_segmentos`: `activo`/`estado`, `cantidad_clientes`, `conversion_rate`,
  `valor_promedio_compra` (solo `criterios jsonb`).
- `app_mkt_comunicaciones`: `tipo_comunicacion`, `destinatarios`, `aperturas`, `clicks`
  (estado es `smallint`; métricas viven en `metricas jsonb` + `app_mkt_comunicacion_clientes`).

### 6.4 Seguridad: funciones expuestas de más

`get_inventario_analisis_tienda_json`, `fn_dashboard_analisis_tienda`, `fn_fdi_reporte_caja` son
`SECURITY DEFINER`. Las dos primeras no validan que `p_id_tienda` pertenezca a `auth.uid()`, y 7
funciones analíticas tienen `EXECUTE` para `PUBLIC`/`anon`
(`proacl = "=X/postgres | anon=X/postgres | authenticated=X/postgres"`). Una llamada anónima con un
`id_tienda` ajeno devuelve datos de otra tienda. La fase 4 crea la fachada `SECURITY INVOKER` con
`fn_validar_acceso_tienda` y revoca `PUBLIC`/`anon` de esas funciones.

---

## 7. Resumen accionable

> **Estado final al 2026-12-10: todas las fases 0–8 cerradas.** Los puntos P1 y P2 de esta lista
> están resueltos (verificado con `grep` y con la suite del admin). Lo que sigue se conserva como
> registro de la auditoría inicial, no como trabajo pendiente.
>
> **Deuda viva, fuera del alcance de este plan:**
> - `suppliers/supplier_reports_screen.dart:563` todavía muestra "Performance Tab - En desarrollo".
> - `inventory_screen.dart:475` (filtro avanzado) e `inventory_web_screen.dart:252` siguen siendo
>   avisos de "próximamente"; el botón del filtro avanzado no hace nada.
> - `inventory_warehouse_screen.dart:1242` tiene un `IconButton` sin acción.
> - `login_screen.dart:1136` y `crm_menu_widget.dart:137` muestran "próximamente" en rutas que no
>   existen; el menú CRM ya no ofrece entradas sin pantalla, el aviso queda como red de seguridad.
> - 6 catálogos duplicados sin unificar y `products_web`/`product_detail_web` sin ruta, ambos por
>   decisión explícita.
> - RPC sin versionar listadas en §6.2.

**P1 — datos falsos visibles al usuario**
1. `marketing_dashboard_screen` (MOCK total, entrada del drawer).
2. `communications_screen` y `segments_screen` (MOCK; creación falsa).
3. `campaigns_screen` (mock por RPC rota).
4. `production_costs_screen` ("PRUEBA" con precios inventados).
5. `crm_*` (feed, oportunidades y tendencias inventadas).
6. `analytics_screen` (4 de 5 bloques).

**P2 — riesgo de integridad / navegación**
7. Recepción que completa sin costo (`inventory_service.dart:4613`).
8. Fallbacks hardcodeados que permiten guardar ids inexistentes (`warehouse_detail_screen`).
9. 6 rutas que llevan al splash (§5).
10. `store_selector_service` en debug devuelve tiendas 1/2/3.

**P3 — limpieza y duplicidad**
11. 10 pantallas muertas, 1 servicio muerto, 6 catálogos duplicados.
12. Alta de vendedor solo existe en el fichero muerto.
13. Parte de las RPC que el cliente ya invoca no está versionada en el repo (lista de ejemplos en
    §6.2 y en la fase 8 del plan); un despliegue a un proyecto limpio convierte "REAL" en vacío.

### Decisiones aplicadas (2026-12-08)

- **Finanzas**: se construye el backend (fase 4) reutilizando las RPC de §2.b; las 2 tablas nuevas
  son `app_cont_presupuesto` y `app_cont_aprobacion_gastos`.
- **`products_web` / `product_detail_web`**: se quedan como están, sin ruta. No se borran.
- **Impresoras WiFi**: se quedan en `SharedPreferences`; no hay tabla nueva ni trabajo pendiente.
- El punto 14 anterior deja de ser deuda: es diseño aceptado.
