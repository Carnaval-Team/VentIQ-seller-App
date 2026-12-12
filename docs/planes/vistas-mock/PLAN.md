# Vistas mock y pantallas muertas del admin — plan de cableado y rediseño

## Goal

Al terminar, ninguna pantalla alcanzable desde el drawer de `ventiq_admin_app` muestra datos
fabricados: Marketing, CRM, Analytics y Costos de Producción leen de Supabase (o muestran vacío
honesto), el módulo Finanzas tiene backend propio construido **reutilizando** las RPC analíticas que
ya existen en la BD, las 6 rutas rotas apuntan a pantallas reales, y los fallbacks hardcodeados de
inventario y almacenes dejan de poder guardar ids inexistentes. Las pantallas rediseñadas usan el
sistema visual de `ventiq-dashboard-ui` validado antes en Stitch. El inventario con veredictos por
pantalla vive en [`INVENTARIO.md`](./INVENTARIO.md).

**Non-goals:** no se reescriben TPV, Cocinas, Servicentro, Compras, Reportes, RRHH ni catálogos ya
`REAL`; **no se toca** `products_web_screen.dart` ni `product_detail_web_screen.dart` (decisión del
2026-12-08: se quedan como están); las impresoras WiFi **siguen persistiendo en local**
(`SharedPreferences`), sin tabla nueva; no se implementa pasarela de pago de suscripción.

## Progress

| Phase | Status |
|---|---|
| 0. Contrato anti-mock y preflight de BD | done |
| 1. Stitch: sistema y diseños de referencia | done |
| 2. Marketing cableado | done |
| 3. CRM cableado | done |
| 4. Backend financiero (RPC fachada + 2 tablas) | done |
| 5. Pantallas financieras y rediseño | done |
| 6. Inventario y almacenes sin fallbacks | done |
| 7. Limpieza y duplicados | done |
| 8. Cierre: re-auditoría y promoción SQL | done |

Current phase: cerrado · Recommended next: ninguno (deuda viva en INVENTARIO.md §7)
> Executing agent: update this table at the end of your run and note any
> deviation from the plan in one line each, below this block.
>
> - 2026-12-08 · fase 0 completada. Allowlist inicial: 13 archivos. `(PRUEBA)` no se prohíbe
>   porque `wapi_notifications_screen.dart` lo usa en un mensaje legítimo de WhatsApp; se prohíben
>   `_createTestData(` y `Datos de prueba`. El script SQL incluye una 5.ª sección (tablas del
>   backend) que no estaba en el plan. Sin otras desviaciones.
> - 2026-12-08 · fase 1 completada y **aprobada por el usuario**. Los 4 mockups se generaron en
>   Stitch (proyecto `102087088115154037`). **No se descargan PNG/HTML al repo**: la única vía es
>   `download_file`, que devuelve los bytes inline y no aporta al implementador más que
>   `DISENO.md`; los ids quedan en `DISENO.md` para re-descargarlos. Criterio de salida ajustado.
> - 2026-12-08 · fase 2 dividida en **2a** (backend SQL + cableado de las 5 pantallas + dashboard de
>   Marketing rediseñado) y **2b** (rediseño del resto de pantallas). Seam real: el usuario revisa
>   el nuevo lenguaje aplicado en una pantalla antes de propagarlo a cuatro más.
> - 2026-12-08 · 2a aplicada en `main` (migración `mkt_fix_listados_metricas`): `fn_listar_campanas`
>   ya no castea `numeric` a `jsonb`, `fn_listar_segmentos` devuelve `total_clientes = NULL` en vez
>   de `RANDOM()`, `fn_analisis_promociones` usa `p.nombre`. Las tres validan tienda. Rollback en
>   `rollback/mkt_fix_listados_metricas_20261208.sql`. Hecho además: `marketing_service` sin mocks
>   ni `?? 1`, dashboard de Marketing rediseñado y Campañas cableada. Pendiente de 2a:
>   comunicaciones, segmentos y análisis (siguen en la allowlist del contrato).
> - 2026-12-08 · errores reportados desde la app. Causa raíz: `fn_validar_acceso_tienda` usaba
>   `app_dat_tienda.activa` (no existe) y solo miraba gerente, así que **toda** RPC de Marketing
>   lanzaba; los `EXCEPTION WHEN OTHERS` lo convertían en frases genéricas. Corregido el validador
>   (dueño/gerente/supervisor/almacenero/superadmin) y seis RPC más: comunicaciones (`text` vs
>   `varchar`), dashboard y métricas (`fecha_evento`, `date - date > interval`), eventos de
>   fidelización (`puntos`/`tipo_evento`), análisis de clientes (agregado anidado, sin filtro de
>   tienda). Verificadas con JWT simulado y ROLLBACK sobre una tienda real con gerente.
> - 2026-12-08 · **fase 2 completada**. Las 5 pantallas leen datos reales y usan `admin_ui`
>   (dashboard, comunicaciones, segmentos y análisis reescritos; campañas con KPIs y estados
>   vacíos nuevos). La allowlist del contrato bajó de 13 a 8 archivos. Desviación: la tarjeta de
>   Campañas conserva `Card` de Material en vez de la tabla densa del mockup; el pulido visual de
>   esa lista pasa a la fase 7 para no reabrir 2. No se creó ninguna tabla.
> - 2026-12-08 · **fase 3 completada**. `getCRMMetrics` sin `loyaltyPoints =
>   clientes×50`, sin `recentInteractions: 45` ni `lead_time 5.0`/`performance 85.0`;
>   `uniqueProducts` y `relationshipScore` quedan en 0 y ya no se pintan. CRM dashboard, análisis y
>   relaciones reescritos con datos reales (`get_ultimas_interacciones_tienda`,
>   `get_estadisticas_tienda_rating`, proveedores). Fuera la pestaña "Oportunidades" (no hay tabla)
>   y las 4 rutas `/crm-*` corregidas. `store_selector_service` ya no inventa tiendas en debug. La
>   allowlist del contrato bajó a 6 archivos (Finanzas e Inventario).
> - 2026-12-08 · **fase 4 completada**. Aplicadas `finanzas_analiticas_v1` (2 tablas con RLS + 8
>   funciones), `fin_fix_utilidad_productos` (la vista expone nombres, no ids) y dos correcciones de
>   `fn_fin_flujo_caja` (agregado anidado). Verificado con JWT simulado: las 7 fachadas responden,
>   una tienda ajena da "Acceso denegado" y la RLS aísla —probado con `set local role authenticated`,
>   porque el MCP conecta como `postgres` y **bypassa RLS**—. Rollback en
>   `rollback/finanzas_analiticas_v1_20261208.sql`. Nota de contrato:
>   `fn_fin_flujo_caja().tendencia.rango` es un objeto `{pesimista, base, optimista}`, no una lista.
> - 2026-12-09 · **fase 5 completada**. Los dos servicios financieros usan las fachadas; `financial_reports_screen`
>   reescrita con las 4 pestañas (Rentabilidad / Proyecciones / Presupuesto / Aprobaciones) y el
>   flujo de caja en tres bloques con chip ESTIMADO. Gastos: editar persiste vía `updateExpense` y
>   la "eliminación" de pendientes ya no borra de una tabla inexistente (usa
>   `skipExpenseFromOperation`). `production_costs` sin datos de prueba: estado vacío con reintento.
>   Desviación: el rediseño visual del dashboard financiero se limita a corregir el mapeo de datos;
>   su reskin completo pasa a la fase 7 junto al de Campañas.
> - 2026-12-09 · **fase 6 completada**. Allowlist del contrato **vacía**: no queda `_getMock`,
>   `// Mock data` ni `_createTestData(` en `lib/`. Fuera los tipos/condiciones hardcodeados de
>   almacén (Guardar se deshabilita sin catálogo), los 9 tipos de operación, las categorías y los
>   métodos de pago inventados. Borrado `transfer_service.dart`. El cierre de recepción ya no cae a
>   `fn_registrar_cambio_estado_operacion`: devuelve `INVENTORY_COST_NOT_UPDATED` y no cierra.
>   `productos_zona_destino` usa `fn_inventario_saldo_por_clave`; la web pasa
>   `assignedWarehouseId`.
> - 2026-12-10 · **fase 7 completada, en modo conservador por indicación del usuario**. Se
>   re-verificó con `grep` que las 6 pantallas sin ruta tienen **0 importadores y 0 usos de su
>   clase** fuera de su propio archivo: `vendor_management`, `store_detail`,
>   `restaurant_cost_management`, `cost_audit`, `internal_operations`, `exchange_rates`.
>   **No se borra ninguna** (decisión explícita del usuario). Único cambio funcional: el alta de
>   vendedor, que solo vivía en la pantalla muerta, se reutiliza en el tab vivo
>   `widgets/tpv_managements/vendor.dart` importando los dos diálogos con `show`; la pantalla
>   `VendedorManagementScreen` sigue sin montarse. `vendor_management_screen.dart` deja de ser
>   "muerta" en sentido estricto (pasa a aportar dos diálogos), lo que se documenta en
>   `INVENTARIO.md`. **No se unificaron** los 6 catálogos duplicados ni se tocó el reskin de
>   Campañas/dashboard financiero: riesgo alto, beneficio puramente cosmético.
> - 2026-12-10 · **fase 8 completada**. Re-auditoría: 0 patrones mock en `lib/`. Se versionaron 5
>   nomencladores (`sql_updates/rpc_catalogos_marketing_layout_v1.sql`, aplicado y ejecutado).
>   Hallazgo: `fn_crear_variante` no existe en la BD y su único consumidor
>   (`VariantService.createVariantRecord`) no tiene llamadores. Deuda viva y stubs restantes
>   listados en `INVENTARIO.md` §7. Dos fallos de test **preexistentes** (no de este plan):
>   `precio_venta_contract_test` usa `publishableKey:` (API de otra versión de
>   `supabase_flutter`) y `drawer_menu_test` espera `DrawerMenuService.prepare()` en
>   `store_selection_screen.dart`, que no está; ambos archivos sin cambios en este trabajo.
> - 2026-12-10 · **suite completa del admin**: 991 tests pasan, 16 fallan y **ninguno de los 16
>   procede de este plan** (verificado con `git status`/`git log` sobre cada archivo implicado):
>   - 6 no compilan por `publishableKey:` (API de otra versión de `supabase_flutter`):
>     `add_product_category_special`, `fdi_liquidacion_dialog`, `fdi_recepcion_rpc`,
>     `precio_venta_contract`, `vendedor_assignment_contract`, `worker_m01_client_contract`.
>   - `compra_model_test` espera el payload sin `isotanque` (cambio de combustibles).
>   - `fdi_recepcion_test` (1) y `fdi_seleccion_ganancia_test` (3) esperan el reparto de ganancia
>     anterior a `monto_inversion`/`depositar_inversion`.
>   - `drawer_menu_test` espera `DrawerMenuService.prepare()` en `store_selection_screen.dart`.
>   - `pendientes_contract_test` espera `NavigationGuard.canNavigate(` en `AdminDrawer`; el drawer
>     usa `_cachedCanNavigate` desde el commit `566eab3f` (2026-11-27).
>   - `widget_test.dart` es la plantilla del contador.
>   Arreglarlos es trabajo aparte: son tests desactualizados, no regresiones de las vistas mock.

## Decisions & context

### Decisiones cerradas por el usuario (2026-12-08)

- **Finanzas: sí se construye el backend.** Pero primero se reutiliza lo que ya existe en la BD
  (ver §"Backend financiero reutilizable"). Las RPC nuevas son **fachadas** que llaman a las
  existentes; no se reimplementan reglas de negocio ni se mueve código de otras pantallas.
  "Copiar, no mover": las RPC/pantallas existentes quedan intactas.
- **`products_web` / `product_detail_web`: no tocar.** Siguen muertas y sin ruta. El test de
  contrato no las incluye.
- **Impresoras WiFi: se quedan locales.** Es persistencia por equipo, aceptada; no se crea
  `app_dat_impresoras_tpv`.

### Contexto técnico

- **El MCP `supabase-debug` apunta al cluster `main`.** Confirmado:
  `select current_setting('cluster_name',true)` → `main`. Todo DDL/DML por ese MCP va a producción.
  Regla: primero el `.sql` versionado, después ejecución con preflight de cluster, backup y ventana
  explícita. Si se consigue el connection string de `newa`, se usa ese.
- **La mayoría de las pantallas no son mock.** El dato falso está en 6 pantallas de Marketing/CRM,
  1 de Finanzas, 4 fallbacks dentro de pantallas de inventario y 4 servicios. El resto es backend
  ausente o código muerto.
- **Los `_getMock*` se borran, no se "mejoran".** Patrón correcto: try → datos; catch → error
  visible; sin datos → estado vacío explícito.
- **Contrato ejecutable (ratchet).** `test/no_mock_data_contract_test.dart` recorre `lib/` y falla
  si aparece `_getMock`, `_createTestData(`, `// Mock data`, `// Fallback to hardcoded`,
  `Datos de prueba` fuera de una allowlist. La allowlist empieza con los ofensores actuales y cada
  fase elimina las suyas; nunca se añaden entradas nuevas.
- **Diseño:** tokens de `.dsh/skills/ventiq-dashboard-ui.md` — `#194B8C` primario, canvas
  `#F8F9FA`, tarjeta blanca radio 12 con barra de acento de 2 px como hijo (nunca `Border` no
  uniforme + `borderRadius`), texto `#1F2937/#6B7280`, cifras con `FontFeature.tabularFigures()`.
  Stitch genera a 1280–1440 px, densidad de escritorio.
- Leer primero: `docs/planes/vistas-mock/INVENTARIO.md`, `lib/widgets/admin_drawer.dart`,
  `lib/main.dart` (tabla de rutas), `lib/services/marketing_service.dart`,
  `lib/services/dashboard_service.dart`, `lib/services/financial_dashboard_service.dart`,
  `lib/services/financial_reports_service.dart`, `.dsh/skills/ventiq-dashboard-ui.md`.

### Backend financiero reutilizable (revisión previa pedida)

Ninguna de las 15 RPC que invocan los servicios financieros existe (`fn_profit_and_loss`,
`fn_sales_metrics`, `fn_inventory_metrics`, `fn_product_profitability`,
`fn_category_profitability`, `fn_cash_flow_projections`, `fn_historical_trends`,
`fn_profitability_report`, `fn_category_profitability_analysis`, `fn_low_profitability_products`,
`fn_historical_cash_flow`, `fn_historical_comparison`, `fn_trend_analysis`,
`fn_budget_variance_analysis`, `fn_fdi_reporte_caja` sí existe). Pero **el cálculo ya está hecho**
en RPC existentes que hoy no consume ninguna app del repo:

| Necesidad de la vista | RPC existente que ya lo calcula | Notas |
|---|---|---|
| Ventas del periodo, ticket, margen, métodos de pago, top productos/categorías, resumen diario, vendedores | `fn_analisis_ventas_filtrado(bigint,bigint,bigint,date,date,bigint)` → `total_ventas, total_ingresos, ticket_promedio, rentabilidad_total, margen_promedio, productos_vendidos, metodos_pago jsonb, top_productos jsonb, top_categorias jsonb, resumen_diario jsonb, detalle_vendedores jsonb` | **0 referencias** en todo el repo |
| Costo de lo vendido y ganancia por producto | `fn_reporte_ventas_gananciasv5(bigint,date,date)` → `total_vendido, ingresos_totales, costo_total_vendido, ganancia_unitaria, ganancia_total` | 0 referencias |
| Rentabilidad por producto (precio vs costo, % ganancia) | `fn_analisis_productos_venta3(bigint,timestamp,timestamp)` | 0 referencias |
| Top utilidad / productos con utilidad negativa | `fn_top_utilidad_productos(int,bigint,bigint)`, `fn_productos_utilidad_negativa(int,bigint,bigint)` | 0 referencias; ya traen `margen_bruto_porcentual` y `perdida_total` |
| Margen configurado por producto | `get_margenes_comerciales_by_tienda(bigint)` | usado por `margin_service.dart:15` |
| Valor/estado del inventario | `get_inventario_analisis_tienda_json(bigint)`, `fn_dashboard_analisis_tienda(bigint,text)` | usados por `analytics_service.dart:146`, `dashboard_service.dart:80` |
| Caja/liquidez | `fn_fdi_reporte_caja(bigint)` | existe y se usa en Reportes |
| Utilidad unitaria de un producto | `fn_obtener_utilidad_producto(bigint,bigint,bigint)` | 0 referencias |

Conclusión: el backend financiero no se escribe desde cero. Se crean **6 RPC fachada** que validan
acceso y recomponen esas salidas, más las 3 RPC de presupuesto/aprobaciones y **2 tablas** que sí
son nuevas (`app_cont_presupuesto`, `app_cont_aprobacion_gastos`).

### Hallazgo de seguridad que la fase 4 debe cerrar

`get_inventario_analisis_tienda_json`, `fn_dashboard_analisis_tienda` y
`fn_fdi_reporte_caja` son `SECURITY DEFINER`, y las dos primeras **no validan que la tienda pedida
pertenezca al usuario**. Además, 7 de estas RPC tienen `EXECUTE` para `PUBLIC`/`anon`
(`proacl = "=X/postgres | anon=X/postgres | authenticated=X/postgres"`). Cualquier llamada anónima
a `get_inventario_analisis_tienda_json(<cualquier tienda>)` devuelve datos de otra tienda. La
fachada nueva **debe** llamar `fn_validar_acceso_tienda(p_id_tienda, auth.uid())` antes de delegar
y ser `SECURITY INVOKER`; el mismo `.sql` revoca `PUBLIC`/`anon` de esas 7 funciones (dejando
`authenticated`), tras confirmar con `pg_stat_statements` o prueba que ningún cliente anónimo las usa
—en el repo, 0 referencias—.

## Execution rule

Al empezar cada fase, contrasta este plan con el repo y con las desviaciones anotadas. No reabras
decisiones cerradas sin evidencia nueva. Si una suposición se cae (p. ej. una RPC no existe en el
proyecto destino), actualiza este archivo y dilo; no improvises en silencio.

Verificación común desde `ventiq_admin_app` (usar el MCP de Dart; el shell de Windows se cuelga con
el lockfile del SDK):

- `mcp__dart__analyze_files` con root `file:///C:/Users/cesar/Documents/VentIQ-seller-App/ventiq_admin_app`
  y los paths tocados.
- `mcp__dart__run_tests` con root idem y `paths: ["test/no_mock_data_contract_test.dart",
  "test/app_compile_test.dart"]`, `arguments: {"reporter": "failures-only"}`.
- Alternativa shell: `flutter.bat test --no-pub test/...` desde PowerShell.

## Phase 0 — Contrato anti-mock y preflight de BD

**Goal:** congelar el estado actual para que ninguna fase pueda añadir datos falsos nuevos, y dejar
un preflight que impida escribir en el cluster equivocado.

**Build:**
- (nuevo) `test/no_mock_data_contract_test.dart` — recorre `lib/**/*.dart`, prohíbe los patrones de
  arriba y mantiene una allowlist de 13 archivos con la fase que debe limpiarlos. Falla en tres
  casos: mock fuera de la allowlist, entrada de la allowlist ya limpia (hay que borrarla) y entrada
  que apunta a un archivo inexistente.
- (nuevo) `lib/sql/verificar_rpc_finanzas.sql` — **solo lectura**: existencia/firma de las 15 RPC
  que invocan los servicios financieros, de las 10 RPC fuente a reutilizar, columnas de `app_mkt_*`
  y de los compromisos de caja, `proacl`/`prosecdef` y estado de las 2 tablas nuevas.
- (nuevo) `docs/planes/vistas-mock/PREFLIGHT_BD.md` — verificación de `cluster_name`, backup y
  ventana antes de DDL; recordar que el MCP `supabase-debug` = `main`.
- Enlazar `INVENTARIO.md` desde el plan y desde `docs/` si hay índice (no hay índice en `docs/`).

**Checklist:**
- [x] El test falla si se añade un `_getMock` nuevo y pasa con el estado actual.
- [x] El script SQL no contiene DDL.
- [x] El preflight documenta comando exacto y resultado esperado.

**Exit criteria:**
- `flutter test --no-pub test/no_mock_data_contract_test.dart` pasa.
- `flutter test --no-pub test/app_compile_test.dart` pasa.
- `git diff --stat` no toca `lib/screens/**` en esta fase.

## Phase 1 — Stitch: sistema y diseños de referencia

**Goal:** 4 pantallas de referencia aprobadas antes de tocar UI, para que las fases 2–5 implementen
un diseño decidido y no inventen uno por archivo.

**Build:**
- Crear proyecto Stitch `Inventtia Gestión — Vistas` (DESKTOP). Design system con los tokens de
  `ventiq-dashboard-ui`: primario `#194B8C`, secundario `#123A6B`, canvas `#F8F9FA`, neutro
  `#1F2937`, Roboto Flex/Inter, `ROUND_EIGHT`, spacing 4/8/12/16/24.
- `generate_screen_from_text`, una llamada por pantalla, sin reintentar a ciegas si tarda:
  1. Marketing dashboard: 3 KPI (promociones activas, campañas en curso, clientes activos) + grid
     de 6 módulos + feed de actividad real; sin cifras de ejemplo.
  2. Campañas: tabla con nombre, tipo, fechas, presupuesto, estado; barra de filtros; estado vacío.
  3. CRM dashboard: 4 KPI, feed de últimas interacciones, accesos a clientes/proveedores.
  4. Dashboard financiero: P&L (ingresos, costo de ventas, gastos, utilidad), alertas y estados
     "sin datos" honestos.
- No se descargan los PNG/HTML al repo (ver desviación en el tracker). Se registran en `DISENO.md`
  el `screen id`, los ids de screenshot/HTML y el enlace al proyecto, para re-descargarlos con
  `download_file` cuando se implemente cada pantalla.
- Documentar en `docs/planes/vistas-mock/DISENO.md` qué se acepta, qué se descarta y los widgets
  Flutter que se crean/reutilizan (`AdminPageHeader`, `PanelSeccion`, `KpiCard`, `EstadoVacio`,
  `TablaDensa`, `ChipEstado`).

**Checklist:**
- [x] 4 pantallas generadas y referenciadas (Marketing, Campañas, CRM, Finanzas).
- [x] `DISENO.md` con tokens, estructura por pantalla y componentes.
- [ ] El usuario aprueba (o pide cambios) antes de la fase 2.

**Exit criteria:**
- `DISENO.md` lista los 4 `screen id` y no deja ninguna decisión visual abierta para la fase 2.
- El proyecto de Stitch abre y muestra las 4 pantallas con el design system aplicado.
- El usuario aprueba el lenguaje visual.

**Decisión (antes bloqueo):** el rediseño de Marketing se implementa primero (fase 2) y CRM/Finanzas
reutilizan el mismo lenguaje. No se rediseñan las 4 a la vez: se duplicaría trabajo si la revisión
cambia el lenguaje.

## Phase 2 — Marketing cableado

**Goal:** los 5 submódulos de Marketing leen de `app_mkt_*` por las RPC existentes y las RPC rotas se
arreglan.

**Build (SQL, primero versionado):**
- (nuevo) `sql_updates/mkt_fix_listados_metricas.sql`:
  - `fn_listar_campanas(bigint,int,int)`: `metricas` es `numeric` en la tabla y la firma la declara
    `jsonb`. Opción A (preferida, con backup): `alter table app_mkt_campanas alter column metricas
    type jsonb using metricas::text::jsonb`. Opción B: `c.metricas::text::jsonb` en el `select`.
  - `fn_listar_segmentos(bigint)`: sustituir `(RANDOM()*100+10)` por conteo real desde `criterios`
    o `0` documentado; nunca aleatorio.
  - `fn_analisis_promociones(...)`: `p.denominacion` → `p.nombre`.
  - `fn_registrar_evento_fidelizacion`: alinear `p_tipo_evento varchar` con `tipo_evento smallint`.
- (nuevo) `lib/sql/verificar_rpc_marketing.sql` amplía el de la fase 0 con asserts de las 4 firmas.

**Build (Dart):**
- `lib/services/marketing_service.dart`: borrar `_getMockDashboardData`, `_getMockMetricsData`,
  `_getMockPromotionAnalysis`, `_getMockClientAnalysis` y los `_getMock*` de fidelización
  (`:591-635`, `:404-499`); quitar `?? _getMock*` de `:27/:38/:41/:66/:69/:526/:529/:546/:549`;
  sustituir `getSelectedStoreId() ?? 1` por error si no hay tienda.
- `lib/screens/marketing_dashboard_screen.dart`: `initState` → `getDashboardSummary()`; KPIs y feed
  desde la respuesta; estado vacío; `'/marketing-analytics'` → `'/analytics'` (`:223`).
- `lib/screens/campaigns_screen.dart`: borrar `_getMockCampaigns/_getMockStats` (`:51-118`);
  `DateTime.tryParse`; quitar `presupuesto_usado/alcance/conversiones/roi` o leerlos de `metricas`;
  KPI de activas por conteo local; `storeId: 1` hardcodeado → tienda seleccionada.
- `lib/screens/communications_screen.dart`: borrar lista `:16-82`; `_loadCommunications()`; mapear
  `estado smallint` y métricas desde `metricas jsonb`; el FAB llama `createCommunication`.
- `lib/screens/segments_screen.dart`: borrar lista `:16-89`; `listSegments` + CRUD real; sin toggle
  "activo" (no hay columna); criterios desde `fn_listar_criterios_segmentacion`.
- `lib/screens/analytics_screen.dart`: borrar `_promotionStats/_campaignStats/_communicationStats/
  _segmentStats`; llamar `getPerformanceMetrics(desde,hasta)`, `getPromotionAnalysis`,
  `getClientAnalysis`; el selector de periodo recalcula y recarga; quitar el gráfico placeholder.
- Implementar el diseño aprobado en fase 1 para esas 5 pantallas (solo capa visual).
- Allowlist del test: quitar estas 5 entradas.

**Checklist:**
- [ ] Las 4 RPC arregladas y verificadas con el script de solo lectura.
- [ ] Ningún `_getMock` en `marketing_service.dart`.
- [ ] Las 5 pantallas muestran vacío honesto con la tienda sin filas.
- [ ] Tarjeta "Análisis" navega a `/analytics`.

**Exit criteria:**
- `flutter test --no-pub test/no_mock_data_contract_test.dart test/app_compile_test.dart` pasa.
- Con la tienda sin campañas: dashboard en 0 y campañas con estado vacío (no "Black Friday 2024").
- El listado de la RPC y `select count(*) from app_mkt_campanas` coinciden con la pantalla.

## Phase 3 — CRM cableado

**Goal:** el CRM deja de inventar feed, tendencias y oportunidades; conserva lo que ya era real.

**Build:**
- `lib/services/dashboard_service.dart`: quitar `loyaltyPoints = totalCustomers*50` (`:471`),
  `recentInteractions: 45` (`:481`), `lead_time_promedio: 5.0`/`performance_promedio: 85.0`
  (`:442-444`); `uniqueProducts` real o `null` explícito.
- `lib/screens/crm_dashboard_screen.dart`: feed desde los últimos `created_at` de clientes y
  `app_mkt_promociones` (o `InteraccionesService`); sin textos fijos `:313-339`.
- `lib/widgets/crm/crm_menu_widget.dart`: `/crm-interactions` → `/interacciones-clientes`,
  `/crm-reports` → `/reportes`, `/crm-settings` → `/settings`; **eliminar "Oportunidades"**
  (`/crm-opportunities`) mientras no exista tabla.
- `lib/screens/crm_analytics_screen.dart`: quitar `FlSpot` fijos y deltas `'+12%'`; el gráfico de
  barras deja de multiplicar por 10 un campo en 0; sin serie → estado vacío; el selector de periodo
  filtra de verdad o se elimina.
- `lib/screens/crm_relationships_screen.dart`: borrar las 3 listas literales (`:241-287`,
  `:399-424`, `:496-529`); "Relaciones" desde `SupplierService` + clientes VIP; "Interacciones"
  desde `InteraccionesService`; "Oportunidades" fuera; el FAB abre formulario real o se quita.
- `lib/services/store_selector_service.dart`: quitar `_getMockStores` (`:395-419`) y la rama debug
  (`:149-154`); dejar `[]` + error.
- Implementar el diseño de fase 1 en el dashboard CRM.

**Checklist:**
- [ ] Ningún `itemCount:` fijo en el CRM.
- [ ] Las 5 rutas del CRM resuelven a pantalla real.
- [ ] El feed muestra datos de la tienda o vacío, nunca "Nuevo cliente VIP registrado".

**Exit criteria:**
- `flutter test --no-pub test/no_mock_data_contract_test.dart test/app_compile_test.dart` pasa.
- Tocar las 5 tarjetas del menú CRM no devuelve al splash.

## Phase 4 — Backend financiero (RPC fachada + 2 tablas)

**Goal:** existen las RPC y tablas que el módulo Finanzas ya invoca, construidas **sobre las RPC
existentes** de §"Backend financiero reutilizable", con aislamiento por tienda y sin tocar a sus
consumidores actuales.

**Build (un solo archivo versionado, `sql_updates/finanzas_analiticas_v1.sql`, idempotente):**

1. Tablas nuevas (las únicas de todo el plan):
   - `app_cont_presupuesto`: `id bigserial pk`, `id_tienda bigint not null`, `periodo date not null`
     (primer día del mes), `id_centro_costo bigint null`, `id_tipo_costo bigint null`,
     `monto numeric(14,2) not null`, `moneda text not null default 'CUP'`, `uuid_usuario uuid`,
     `created_at timestamptz default now()`; `unique nulls not distinct (id_tienda, periodo,
     id_centro_costo, id_tipo_costo)`; índice por `(id_tienda, periodo)`; RLS por tienda; grants
     `select/insert/update` a `authenticated`.
   - `app_cont_aprobacion_gastos`: `id bigserial pk`, `id_tienda`, `id_gasto bigint null`, `monto
     numeric(14,2)`, `descripcion text`, `estado smallint default 1` (1 pendiente, 2 aprobado,
     3 rechazado), `solicitado_por uuid`, `resuelto_por uuid`, `motivo text`, `created_at`,
     `resuelto_at`; índice `(id_tienda, estado)`; RLS; grants.
2. RPC fachada, todas `SECURITY INVOKER`, primera línea
   `if not fn_validar_acceso_tienda(p_id_tienda, auth.uid()) then raise exception 'Acceso denegado'; end if;`:
   - `fn_fin_resumen(p_id_tienda bigint, p_desde date, p_hasta date) returns jsonb` — ingresos y
     métricas de `fn_analisis_ventas_filtrado`; `costo_total_vendido` y `ganancia_total` de
     `fn_reporte_ventas_gananciasv5`; gastos del rango desde `app_cont_gastos`; inventario desde
     `get_inventario_analisis_tienda_json`; devuelve `ingresos, costo_ventas, gastos,
     utilidad_bruta, utilidad_neta, margen_pct, ticket_promedio, productos_vendidos,
     metodos_pago, top_productos, top_categorias, resumen_diario, inventario`.
   - `fn_fin_rentabilidad_productos(p_id_tienda, p_desde, p_hasta, p_limit int default 50)
     returns jsonb` — `fn_analisis_productos_venta3` + `fn_top_utilidad_productos` +
     `fn_productos_utilidad_negativa` + `get_margenes_comerciales_by_tienda` (margen configurado
     vs real).
   - `fn_fin_tendencias(p_id_tienda, p_meses int default 6) returns jsonb` — serie mensual de
     ventas y gastos, más comparación del periodo actual contra el anterior (dos llamadas internas
     a `fn_fin_resumen`).
   - `fn_fin_flujo_caja(p_id_tienda, p_dias int default 60, p_meses_atras int default 3)
     returns jsonb` — tres bloques separados y etiquetados:
     `disponible` (por moneda, de `fn_fdi_reporte_caja`),
     `compromisos` (lista con `fecha`, `acreedor`, `documento`, `monto`, `moneda`, `origen` ∈
     `factura_proveedor | factura_importadora | compra_fdi`, calculados de las tablas y estados
     citados en Decisiones; `es_estimacion: false`),
     `tendencia` (rango pesimista/base/optimista por moneda sobre los últimos `p_meses_atras`,
     `es_estimacion: true`, `metodo: "rango_historico_3m"`). Prohibido devolver un único importe
     proyectado o sumar monedas distintas.
   - `fn_fin_presupuesto_vs_real(p_id_tienda, p_periodo date) returns jsonb` — presupuesto por
     centro/tipo contra `app_cont_gastos` del periodo.
   - `fn_fin_reporte_rentabilidad(p_id_tienda, p_desde, p_hasta) returns jsonb` — composición de
     `fn_fin_resumen` + `fn_fin_rentabilidad_productos` para la pestaña Rentabilidad.
3. Aprobaciones: `fn_fin_listar_aprobaciones(p_id_tienda, p_estado smallint default null)`,
   `fn_fin_resolver_aprobacion(p_id_aprobacion, p_estado, p_motivo)` (valida tienda y rol
   dueño/gerente).
4. Endurecimiento: `revoke execute on function ... from public, anon` para
   `get_inventario_analisis_tienda_json`, `fn_dashboard_analisis_tienda`,
   `fn_analisis_ventas_filtrado`, `fn_top_utilidad_productos`, `fn_productos_utilidad_negativa`,
   `fn_analisis_productos_venta3`, `fn_reporte_ventas_gananciasv5`; `grant execute ... to
   authenticated`. No se tocan `fn_fdi_reporte_caja` (ya sin anon) ni las que usan pantallas vivas
   más allá del `revoke` a anon.
5. `lib/sql/verificar_rpc_finanzas.sql` (fase 0) se amplía: firmas nuevas, `prosecdef=false`,
   `proacl` sin `anon`, y una consulta de humo por tienda.

**Checklist:**
- [ ] El `.sql` es idempotente (`create table if not exists`, `create or replace function`).
- [ ] Ninguna RPC preexistente cambia de cuerpo; solo se le revoca `EXECUTE` a `anon`.
- [ ] Cada fachada valida tienda y rol antes de leer.
- [ ] Las 2 tablas tienen RLS y política por `id_tienda`.

**Exit criteria:**
- `psql`/MCP de solo lectura: las 9 RPC existen, son invoker, y `proacl` no incluye `anon`.
- `select fn_fin_resumen(<tienda>, current_date-30, current_date)` devuelve las claves acordadas.
- `fn_fin_flujo_caja(<tienda>)` devuelve `disponible` con `es_estimacion:false`, `compromisos` con
  `es_estimacion:false`, y `tendencia` con `es_estimacion:true`; ninguna moneda suma con otra.
- Ejecutar la fachada con una tienda ajena devuelve `Acceso denegado`.
- Rollback documentado al final del `.sql` (drop de RPC y tablas) y backup previo.

- **Flujo de caja: no se muestra un número proyectado único.** Decisión (2026-12-08, "lo que mejor
  ayude al negocio"): la pestaña separa **hecho** de **estimado**:
  1. *Disponible hoy* por moneda, desde `fn_fdi_reporte_caja`.
  2. *Compromisos conocidos* a 30/60 días: facturas de proveedor e importadora en estado pendiente
     (`prv_dat_factura`, `imp_dat_factura` con `prv_nom_estado_factura`/`imp_nom_estado_factura`) y
     compras `fdi_dat_compra` con `total_financiado` no cubierto por `fdi_dat_compra_pago`. Esto es
     dato exacto, no estimación, y es lo que evita un impago.
  3. *Tendencia* con rango pesimista/base/optimista de los últimos 3 meses, chip "estimado" y
     metodología a la vista. Nunca un solo número con falsa precisión, nunca sumando monedas.
  Razón: la pregunta útil es "¿puedo pagar lo que viene?", no "cuánto tendré en 90 días". Rechazado:
  media móvil única sin desglose de compromisos.

## Phase 5 — Pantallas financieras y rediseño

**Goal:** `financial_dashboard` y `financial_reports` muestran datos reales con las fachadas de la
fase 4; gastos edita y borra de verdad.

**Build:**
- `lib/services/financial_dashboard_service.dart`: sustituir las 7 llamadas inexistentes por
  `fn_fin_resumen`, `fn_fin_rentabilidad_productos` y `fn_fin_tendencias`; conservar
  `_getExpensesMetrics` (ya es real sobre `app_cont_gastos`); borrar `_checkBudgetAlerts`
  placeholder y `getFinancialAlerts` deja de devolver lista vacía fija.
- `lib/services/financial_reports_service.dart`: `fn_fin_reporte_rentabilidad`,
  `fn_fin_tendencias`, `fn_fin_flujo_caja`, `fn_fin_presupuesto_vs_real`; borrar los 5 bloques
  comentados `/* ... */` (`:31-42`, `:64-72`, `:287-296`, `:318-326`, `:371-378`).
- `lib/screens/financial_dashboard_screen.dart`: quitar el gate `:60-69` del servicio; pintar P&L,
  alertas y series con lo que exista; estado vacío honesto.
- `lib/screens/financial_reports_screen.dart`: pestañas Rentabilidad / Proyecciones / Presupuestos /
  Aprobaciones cableadas. En **Proyecciones**, tres bloques visualmente distintos: "Disponible hoy"
  (dato, por moneda), "Compromisos próximos" (dato, tabla con fecha/acreedor/documento/monto y
  semáforo si el compromiso supera el disponible de esa moneda) y "Tendencia" (rango
  pesimista/base/optimista con chip `ESTIMADO` y la metodología en un `Tooltip`). No mostrar un
  importe proyectado único; no sumar CUP y USD.
- `lib/screens/financial_expenses_screen.dart`: borrar contra `app_cont_operaciones_pendientes`
  (`:1930`) → `deleteExpense`/`skipExpenseFromOperation`; conectar edición a `updateExpense`
  (`:1903`, `:1968`).
- `lib/screens/production_costs_screen.dart`: borrar `_createTestData` (`:1869-1907`) y sus dos
  llamadas (`:99`, `:145`); estado vacío.
- Implementar el diseño de fase 1 en dashboard y reportes.
- Allowlist: quitar `production_costs_screen`.

**Checklist:**
- [ ] Ninguna cadena `(PRUEBA)` en `lib/`.
- [ ] Ninguna RPC inexistente invocada desde el módulo financiero.
- [ ] Gastos: editar y borrar persisten y refrescan.
- [ ] `fn_fin_*` es lo único que llaman los dos servicios.
- [ ] Proyecciones separa hecho/estimado y no muestra un importe proyectado único.

**Exit criteria:**
- `flutter test --no-pub test/no_mock_data_contract_test.dart test/app_compile_test.dart` pasa.
- `select count(*) from app_cont_gastos` del periodo coincide con lo que pinta el dashboard.
- Rentabilidad por producto suma los mismos ingresos que `fn_analisis_ventas_filtrado`.

## Phase 6 — Inventario y almacenes sin fallbacks

**Goal:** ningún fallback hardcodeado puede guardar un id que no existe; la recepción no puede
cerrar en silencio sin costo.

**Build:**
- `lib/screens/warehouse_detail_screen.dart`: borrar tipos de layout `:1338-1360` y condiciones
  `:1411-1430`; si el catálogo no carga, deshabilitar guardado y mostrar reintento.
- `lib/screens/inventory_operations_screen.dart`: borrar los 9 tipos `:757-784`; error visible.
- `lib/services/category_service.dart`: borrar `_getMockCategories` (`:243-279`) y su uso (`:103-109`).
- `lib/services/inventory_service.dart`: el fallback `_completeReceptionOperationClientFallback`
  (`:4627`) no debe completar por `fn_registrar_cambio_estado_operacion` (`:4662-4669`); lanzar
  `INVENTORY_COST_NOT_UPDATED` y no cerrar.
- `lib/services/inventory_service.dart:9`: quitar el import muerto de `transfer_service`.
- (borrar) `lib/services/transfer_service.dart` — mock puro sin consumidores.
- `lib/services/promotion_service.dart`: borrar `_getMockPromotions/_getMockPromotionTypes/
  _getMockStats/_getMockPaymentMethods` (`:675-821`) y las ramas que los usan.
- `lib/screens/productos_zona_destino_screen.dart`: sustituir la agregación cliente `:50-63` por
  `fn_inventario_saldo_por_clave`.
- `lib/screens/inventory_web_screen.dart`: pasar `assignedWarehouseId` como el móvil (`:313-316`).
- `lib/services/warehouse_service.dart`: corregir los `print('usando datos mock')` (`:57`, `:137`).
- Allowlist: quitar `warehouse_detail`, `inventory_operations`, `category_service`,
  `store_selector_service`, `promotion_service`.

**Checklist:**
- [ ] `grep -R "_getMock" lib/` vacío.
- [ ] No se puede guardar una zona con catálogo vacío.
- [ ] Completar una recepción sin la RPC nueva falla con mensaje, no con éxito.

**Exit criteria:**
- `flutter test --no-pub test/no_mock_data_contract_test.dart test/app_compile_test.dart` pasa.
- Tests focalizados de recepción/costo siguen verdes.

## Phase 7 — Limpieza y duplicados

**Goal:** quitar lo que no se monta y mover la única funcionalidad viva atrapada en un archivo muerto.
**No** se toca `products_web`/`product_detail_web` ni la persistencia de impresoras.

**Build:**
- Mover los 3 diálogos de `vendor_management_screen.dart` (`:435`, `:456`, `:963`) al tab vivo
  `lib/widgets/tpv_managements/vendor.dart`; después borrar el archivo muerto.
- Borrar: `store_detail_screen.dart`, `restaurant_cost_management_screen.dart`,
  `cost_audit_screen.dart`, `internal_operations_screen.dart`, `exchange_rates_screen.dart`.
- `units_management_screen.dart`: única UI de conversiones. Enlazarla como tab de Ajustes
  (recomendado) o borrarla renunciando a gestionar conversiones.
- Catálogos duplicados: extractar `CatalogoNomScreen<T>` para los 6 pares (`estados_factura*`,
  `monedas_*`, `estados_deposito`/`tipos_extraccion`). Opcional para cerrar el objetivo; si se hace,
  una pantalla por tabla y test de humo.
- `wifi_printers_screen.dart`: sin cambios; añadir en el código un comentario de una línea que diga
  que la persistencia es local por decisión (2026-12-08) para que nadie la "arregle".
- Allowlist del test: vaciarla.

**Checklist:**
- [ ] Ningún archivo en `lib/screens` con 0 importadores.
- [ ] Alta y reasignación de vendedor accesibles desde TPV › Vendedores.
- [ ] Allowlist vacía; el test prohíbe cualquier mock nuevo.

**Exit criteria:**
- `flutter test --no-pub test/no_mock_data_contract_test.dart test/app_compile_test.dart` pasa.
- `flutter analyze` sin warnings nuevos.
- Cada entrada del drawer y cada tarjeta de Marketing/CRM abre una pantalla (sin splash).

## Phase 8 — Cierre: re-auditoría y promoción SQL

**Goal:** inventario actualizado y SQL listo para `main` sin sorpresas.

**Build:**
- Re-ejecutar la auditoría mecánica (`grep` de `_getMock`, `_createTestData`, `Mock data`,
  `Próximamente`) y actualizar `INVENTARIO.md` con el estado final.
- Listar en `INVENTARIO.md` las RPC que el cliente ya usa y siguen sin versionar
  (`listar_almacenes_acceso_usuario`, `fn_listar_almacenes_paginado`, `fn_listar_tiendas_gerente`,
  `obtener_ipv`, `fn_analytics_stock_alerts`, `fn_completar_recepcion_operacion`).
- Actualizar `AGENTS.md` solo si cambia una regla permanente (p. ej. "prohibido `_getMock`").
- Añadir el plan al índice de `docs/planes/` si existe.

**Checklist:**
- [ ] `INVENTARIO.md` sin filas `MOCK`/`PARCIAL` en Marketing/CRM/Finanzas.
- [ ] Cada RPC que el cliente invoca tiene `.sql` en el repo o está listada como deuda.
- [ ] Suite completa del admin verde.

**Exit criteria:**
- `flutter test --no-pub` sin fallos nuevos respecto a la línea base de la fase 0.
- `git diff --stat` revisado: no hay borrados fuera de la lista aprobada.

---

## Reutilización obligatoria (paso 2 del encargo)

| Vista mock | Ya existe y se copia/llama |
|---|---|
| `marketing_dashboard_screen` | `MarketingService.getDashboardSummary` → `fn_marketing_dashboard_resumen` |
| `campaigns_screen` | `MarketingService.list/create/update/deleteCampaign`; `fn_insertar_campana` |
| `communications_screen` | `MarketingService.list/createCommunication`; `fn_insertar_comunicacion` |
| `segments_screen` | `MarketingService.list/create/update/deleteSegment`, `getSegmentClients`, `getSegmentationCriteria` |
| `analytics_screen` | `getPerformanceMetrics`, `getPromotionAnalysis`, `getClientAnalysis`, `PuntosAdminService.pasivo` |
| `crm_dashboard` / `crm_relationships` | `CustomerService.getCustomerMetrics`, `SupplierService.getAllSuppliers`, `InteraccionesService` |
| `financial_dashboard_screen` | `fn_analisis_ventas_filtrado`, `fn_reporte_ventas_gananciasv5`, `app_cont_gastos`, `get_inventario_analisis_tienda_json` |
| `financial_reports_screen` | `fn_analisis_productos_venta3`, `fn_top_utilidad_productos`, `fn_productos_utilidad_negativa`, `get_margenes_comerciales_by_tienda`, `fn_fdi_reporte_caja` |
| `production_costs_screen` | `RestaurantService.getPlatosElaborados/getCostosProduccion` |
| `warehouse_detail` catálogos | `WarehouseService.getTiposLayout/getCondiciones` (ya usados sin fallback en `add_warehouse_screen.dart:101-103`) |
| `inventory_operations` tipos | `app_nom_tipo_operacion` + `InventoryService.getOperationStatuses` |
| `productos_zona_destino` | `InventoryService` → `fn_inventario_saldo_por_clave` |
| transferencias | `InventoryService.transferBetweenLayouts` → `fn_transferir_inventario_entre_layouts` |
| alta/reasignación vendedor | `VendedorService` (`getVendedoresByStore`, `asignarVendedorATpv`) |
| gastos financieros | `FinancialService.updateExpense/deleteExpense/skipExpenseFromOperation` |
