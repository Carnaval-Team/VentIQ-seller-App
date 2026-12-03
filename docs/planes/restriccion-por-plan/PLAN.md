# Restricción de funcionalidades por plan — plan de implementación

## Goal

Al terminar este plan, `ventiq_admin_app` deja de tratar todos los planes como
iguales. Cada entrada del drawer y cada pantalla con coste de plan conoce su
**plan mínimo** y, cuando la suscripción activa no lo alcanza, el usuario ve la
funcionalidad **con un chip «Plan Pro» / «Plan Avanzado» y un candado**, y al
tocarla se abre una hoja de mejora con CTA a `/subscription-detail` en lugar de
entrar. `NavigationGuard` y un `PlanGate` de ruta cubren los accesos que no
pasaron por el drawer, de modo que la restricción no depende de un solo punto de
la UI. La matriz plan→funcionalidad vive en un catálogo Dart (`PlanCatalog`) y
en `app_suscripciones_plan.funciones_habilitadas` (BD), y las tarjetas de precios
de `ventiq_landing` dicen lo mismo que la app.

**Non-goals:** no se cambian precios, nombres ni ids de los planes; no se
implementa facturación ni upgrade in-app (el CTA lleva al detalle de
suscripción que ya existe); no se toca `ventiq_app` (vendedor) ni
`ventiq_superadmin`; no se añaden overrides por tienda; **no hay aplicación
server-side/RLS** — esto es una restricción de producto en el cliente, no un
control de seguridad (ver Riesgos).

## Progress

| Phase | Status |
|---|---|
| 1. Catálogo de planes y resolución de acceso | not started |
| 2. Drawer con badges, hoja de mejora y guard de ruta | not started |
| 3. Bloqueos dentro de pantallas | not started |
| 4. Matriz en BD, detalle de suscripción, landing y docs | not started |

Current phase: 1 · Recommended next: 1

> Executing agent: update this table at the end of your run and note any
> deviation from the plan in one line each, below this block.

### Desviaciones registradas

_(vacío)_

## Decisions & context

### Decisiones cerradas con el dueño (2026-12-03)

1. **Servicentro = Pro y superiores.** Básico no lo tiene.
2. **Marketing completo (Campañas, Comunicaciones, Segmentos, Fidelización,
   Análisis) = Pro.** Básico entra a Marketing y solo usa Promociones.
3. **Recursos Humanos = Pro** (se mantiene el comportamiento actual).
4. **Plan Gratis = todo durante la prueba.** Se mapea al nivel Avanzado mientras
   `estado = 1` y no esté vencido. Al vencer, la app ya redirige a
   `/subscription-detail` (comportamiento actual, no se toca).
5. **UX del bloqueo:** el ítem **sigue visible** con badge y candado; al tocarlo
   se abre una hoja con CTA. Además se revalida al entrar por cualquier vía.
6. **Fuente de verdad:** catálogo de funcionalidades/etiquetas/rutas en Dart
   (conocimiento de compilación) + **matriz de qué incluye cada plan en BD**
   (cambiar un plan no exige recompilar). La BD manda cuando trae la marca de
   esquema `schema:v2`; si no, se cae a la matriz por defecto del nivel.
7. **Consignaciones = Avanzado con bloqueo total.** Aceptado el coste: una
   tienda Básica no podrá confirmar mercancía consignada por una Avanzada. Se
   retira la idea (comentada en `admin_drawer.dart:132-134`) de «todas las
   tiendas ven Consignaciones para confirmar».
8. **Plan Catálogo** = Dashboard, Productos, Inventario, Almacenes y
   Configuración. Nada de TPV, Ventas, Finanzas, CRM ni Marketing. Hoy hay 1
   tienda en ese plan y `funciones_habilitadas` es `NULL`.

### Estado actual verificado en la BD (main, 2026-12-03)

| id | Plan | Precio | Tiendas activas | `funciones_habilitadas` actual |
|---|---|---|---|---|
| 1 | Gratis | 0 USD/mes (30 días trial) | 30 | `[ventas, inventario, clientes]` |
| 2 | Básico | 10 USD/mes | 9 | `+ marketing` |
| 3 | Pro | 20 USD/mes | 4 | `+ contabilidad, multi-tienda, poracuerdo-admin` |
| 4 | Avanzado | 30 USD/mes | 21 | `+ consignacion` |
| 5 | Catálogo | 6000 CUP/año | 1 | `NULL` |

Hechos que condicionan el diseño:

- `funciones_habilitadas` es un **array JSON**, no un objeto. `Subscription`
  (`lib/models/subscription.dart:149-173`) ya lo convierte a `Map<String,bool>`
  al parsear, por eso `hasFeatureEnabled` funciona. `SubscriptionPlan`
  (`lib/models/subscription_plan.dart:63`) **no** lo convierte: su
  `funcionesLista` revienta si alguien lo llama.
- Los nombres de clave actuales (`contabilidad`, `multi-tienda`,
  `poracuerdo-admin`) **no se usan en ninguna parte** del código. `marketing`
  tampoco. Solo `consignacion` se consulta (en `crear_contrato_consignacion_screen.dart:50`).
- El único gate real hoy es «¿tiene suscripción activa?»
  (`SubscriptionGuardService.hasActiveSubscription`). El plan solo se mira por
  nombre en 4 sitios: `SubscriptionService.hasProPlan` /
  `hasAdvancedPlan` / `hasProPlanInAnyStore`, usados en
  `products_screen.dart`, `sales_screen.dart`, `workers_screen.dart`,
  `hr/hr_dashboard_screen.dart` y `admin_drawer.dart`.
- `AdminDrawer._hasConsignacionFeature` (`admin_drawer.dart:135`) es código
  muerto: la entrada de Consignaciones es incondicional.
- El drawer se monta con decisiones **precargadas** por `DrawerMenuService`;
  `test/drawer_menu_test.dart:48-58` prohíbe consultas remotas dentro de
  `build` y exige que cada `_cachedCanNavigate('ruta')` esté en
  `DrawerMenuService.routes`. **La nueva información de bloqueo debe
  precargarse igual.**
- El dashboard móvil pinta un KPI «Fondo» que navega a `/fondo-inversion` sin
  comprobar plan (`dashboard_screen.dart:786-800`), y `_loadFondo()` corre
  siempre.
- `InventoryReceptionScreen` (Inventario = Básico) contiene el bloque «Financiar
  con fondo de inversión» y el vínculo con inversiones abiertas
  (`inventory_reception_screen.dart:2395-2430`). Es funcionalidad Avanzado
  dentro de una pantalla Básica.
- `MarketingDashboardScreen` empuja `/marketing-analytics`
  (`marketing_dashboard_screen.dart:223`), una ruta **que no existe** en
  `main.dart`: cae en el splash. `MarketingMenuWidget` usa `/analytics`. Se
  corrige al pasar por ahí (fase 3).
- `hasProPlanInAnyStore()` mira **todas** las tiendas del gerente; RRHH hoy se
  desbloquea si *alguna* es Pro. Se cambia a la tienda actual (fase 3).

### Matriz canónica

Niveles: `basico(1) < pro(2) < avanzado(3)`. `catalogo(0)` es un conjunto
explícito, no un nivel. Badge = «Plan Básico» / «Plan Pro» / «Plan Avanzado».

| # | Clave | Etiqueta | Mínimo | Rutas nombradas que cubre |
|---|---|---|---|---|
| 1 | `dashboard` | Dashboard | basico | `/dashboard`, `/dashboard-mobile`, `/dashboard-web` |
| 2 | `productos` | Productos | basico | `/products`, `/products-dashboard`, `/add-product`, `/categories`, `/precios-productos`, `/excel-import` |
| 3 | `inventario` | Inventario | basico | `/inventory`, `/sale-by-agreement` (+ extracciones, caducidades y movimientos por push) |
| 4 | `almacenes` | Almacenes | basico | `/warehouse`, `/add-warehouse` |
| 5 | `tpv` | TPVs | basico | `/tpv-management`, `/tpv-prices`, `/wifi-printers` |
| 6 | `ventas` | Ventas | basico | `/sales` |
| 7 | `finanzas` | Finanzas | basico | `/financial`, `/financial-dashboard`, `/financial-setup`, `/financial-reports`, `/financial-expenses`, `/restaurant-costs` |
| 8 | `crm` | CRM Empresarial | basico | `/crm-dashboard`, `/crm-analytics`, `/relationships`, `/customers`, `/interacciones-clientes`, `/suppliers`, `/add-supplier`, `/edit-supplier`, `/supplier-alerts`, `/supplier-reports` |
| 9 | `trabajadores` | Trabajadores | basico | `/workers` |
| 10 | `configuracion` | Configuración | basico | `/settings` |
| 11 | `promociones` | Marketing · Promociones | basico | `/marketing-dashboard`, `/promotions` (+ form/detalle por push) |
| 12 | `marketing` | Marketing completo | pro | `/campaigns`, `/communications`, `/segments`, `/loyalty`, `/analytics` |
| 13 | `servicentro` | Servicentro | pro | `/servicentro-management` + ítem del menú por TPV |
| 14 | `notificaciones_clientes` | Notificación a Clientes | pro | `/wapi-notifications` (+ agotado, programación y selector por push) |
| 15 | `pago_proveedores` | Pago a proveedores | pro | `/pago-proveedores`, `/pago-proveedores-estados`, `/pago-proveedores-monedas` |
| 16 | `rrhh` | Recursos Humanos | pro | `/hr-dashboard`, `/hr-checkin`, `/hr-checkout`, `/hr-salary-report`, `/hr-worker-config`, `/hr-attendance-history` |
| 17 | `consignaciones` | Consignaciones | avanzado | `/consignacion` |
| 18 | `cuentas_por_cobrar` | Cuentas por Cobrar | avanzado | `/cuentas-por-cobrar` |
| 19 | `fondo_inversion` | Fondo de Inversión | avanzado | `/fondo-inversion` + bloque FDI de la recepción + KPI Fondo del dashboard |
| 20 | `compras` | Compras | avanzado | `/compras` |
| 21 | `compras_pendientes` | Pendientes de recepción | avanzado | `/compras/pendientes`, `/compras/pendientes/detalle` |
| 22 | `compras_facturas` | Facturas | avanzado | `/compras/facturas` |
| 23 | `reportes` | Reportes | avanzado | `/reportes` |
| 24 | `fondo_caja` | Fondo de Caja | avanzado | `/depositos-bancarios`, `/depositos-estados`, `/depositos-monedas`, `/depositos-bancos`, `/depositos-tipos-extraccion` |

Módulos que **no** se restringen por plan (no estaban en la lista del dueño y no
tienen coste asociado): Cocinas (`/cocinas-management`, sigue dependiendo del
modo restaurante), Órdenes Carnaval (`/carnaval-*`, depende de
`admin_carnaval`), Widgets de inicio, Pon en marcha tu tienda y las pantallas de
importadora (`/importadora-*`, hoy sin entrada en el drawer).

Conjuntos resultantes (los repite el SQL de la fase 4):

- **Catálogo (5):** `dashboard, productos, inventario, almacenes, configuracion`
- **Básico (11):** Catálogo + `tpv, ventas, finanzas, crm, trabajadores, promociones`
- **Pro (16):** Básico + `marketing, servicentro, notificaciones_clientes, pago_proveedores, rrhh`
- **Avanzado (24):** Pro + `consignaciones, cuentas_por_cobrar, fondo_inversion, compras, compras_pendientes, compras_facturas, reportes, fondo_caja`
- **Gratis = Avanzado** (trial completo), por la decisión 4.

`configuracion` no estaba en la lista del dueño: sin ella la tienda no puede
editar sus datos, así que se incluye desde Básico (y en Catálogo). Los planes
son conjuntos **monótonos**: Avanzado ⊇ Pro ⊇ Básico ⊇ Catálogo. Un test lo
verifica.

### Reglas de resolución (implementación)

1. `PlanTier` se deduce del `id_plan` (1→avanzado por trial, 2→basico, 3→pro,
   4→avanzado, 5→catalogo) y, si el id no está, del nombre normalizado
   (`avanzado`/`advanced` → avanzado, `pro` → pro, `básico`/`basico`/`basic` →
   basico, `gratis`/`trial` → avanzado, `catálogo`/`catalogo` → catalogo).
   Desconocido ⇒ `basico` (fail-closed en lo caro, fail-open en lo básico).
2. `features` efectivo = array de BD si trae la marca de esquema; si no
   (formato viejo, `NULL`, o sin red) = `PlanCatalog.defaultFeaturesForTier(tier)`.
   **La marca es el token `"schema:v2"` como un elemento más del array**, no un
   par clave/valor: `Subscription._extractValueFromMap`
   (`lib/models/subscription.dart:159-169`) solo convierte cadenas sueltas a
   `Map<String,bool>` e ignoraría un objeto. La resolución es
   `features.containsKey('schema:v2')`, y ese token **no** es una feature: se
   filtra al pintar chips (ver fase 4).
3. `canUse(feature)` = `features.contains(feature.key)`. `tier` solo es el piso
   de respaldo y alimenta `hasProPlan` / `hasAdvancedPlan`.
4. El estado se precarga una vez por sesión/tienda y se invalida en logout,
   cambio de tienda y cambio de plan (mismos ganchos que
   `DrawerMenuService.invalidate()` y `SubscriptionGuardService.clearCache()`).
5. Offline: `subscription_plan_id`, `subscription_plan_name` y
   `subscription_features` ya se guardan en `UserPreferencesService`
   (`saveSubscriptionData`), así que el nivel se resuelve sin red.

### Archivos que hay que leer antes de empezar

`lib/services/subscription_guard_service.dart` ·
`lib/services/subscription_service.dart` ·
`lib/services/drawer_menu_service.dart` ·
`lib/widgets/admin_drawer.dart` ·
`lib/utils/navigation_guard.dart` ·
`lib/services/user_preferences_service.dart` (bloque de suscripción, ~L340-500) ·
`lib/models/subscription.dart` · `lib/main.dart` (tabla de rutas, L160-340) ·
`test/drawer_menu_test.dart` · `docs/mapa_funcionalidades.md`.

## Execution rule

At the start of each phase, verify this plan against the live repo and any
deviations recorded above. Do not reopen settled decisions without new evidence.
If an assumption is invalidated, update this file and say so.

Verificación base en cada fase (desde `ventiq_admin_app`): análisis con el MCP
de Dart (`analyze_files` sobre `lib`) y

`flutter test --no-pub test/app_compile_test.dart` más los tests que añada la
fase. Un cambio que no compila no está hecho.

## Phase 1 — Catálogo de planes y resolución de acceso

**Goal:** existe una única fuente en Dart que dice qué funcionalidad existe, a
qué plan mínimo pertenece y qué rutas cubre, y un servicio que resuelve el
acceso de la tienda actual de forma síncrona. Cero cambios visibles.

**Build:**

- (nuevo) `lib/config/plan_catalog.dart`
  - `enum PlanTier { catalogo, basico, pro, avanzado }` con `index` monótono.
  - `class PlanFeature { String key; String label; PlanTier minTier; IconData icon; }`.
  - `abstract final class AppFeatures` con las 24 constantes de la matriz.
  - `PlanCatalog`: `featureForRoute(String route)` (incluye prefijos como
    `/compras/pendientes/detalle` y `/depositos-*`; devuelve la coincidencia más
    larga), `defaultFeaturesForTier(PlanTier)`, `tierForPlan(int? id, String? nombre)`,
    `labelFor(String key)` (sustituye los `_getFuncionNombre` / `_getFeatureName`
    duplicados), `badgeLabelFor(PlanTier)`.
- (nuevo) `lib/services/plan_access_service.dart`
  - singleton con `prepare({bool forceRefresh = false})`, `isReady`,
    `PlanTier get tier`, `Set<String> get features`,
    `bool canUse(PlanFeature f)`, `PlanTier requiredTierFor(PlanFeature f)`,
    `void invalidate()`.
  - Lee de `UserPreferencesService` (`subscription_plan_id`,
    `subscription_plan_name`, `subscription_features`) y, si `forceRefresh`,
    de `SubscriptionService().getActiveSubscription(idTienda)`.
- `lib/services/subscription_guard_service.dart` — en el camino de éxito,
  alimenta `PlanAccessService` antes de `saveSubscriptionData`; en
  `clearCache()` invalida el acceso.
- `lib/services/drawer_menu_service.dart` — `prepare()` espera también
  `PlanAccessService.prepare()`; añade `static bool canUse(PlanFeature)` y
  `static PlanTier? lockFor(String entry)` (síncronos, para el `build`), con un
  mapa `entry → PlanFeature` para las entradas que no están en `routes`.
  **`visible()` no cambia**: el plan no decide si el ítem existe, solo si está
  bloqueado, porque el ítem bloqueado debe seguir viéndose.
- `lib/services/subscription_service.dart` — `hasProPlan` / `hasAdvancedPlan`
  delegados a `PlanAccessService` (misma firma, sin cambiar llamadores).
- (nuevo) `test/plan_catalog_test.dart`
  - claves únicas; toda ruta con plan > catálogo mapea a exactamente una feature;
  - `defaultFeaturesForTier` monótono (avanzado ⊇ pro ⊇ basico ⊇ catalogo);
  - mapeo de ids 1..5 y de nombres con acentos/mayúsculas;
  - array `v2` de BD manda sobre el tier; array viejo (`["ventas",...]`) cae al
    default del tier en vez de dejar la app vacía;
  - toda feature tiene `label` no vacío y todo `minTier > catalogo` tiene badge.

**Checklist:**

- [ ] `PlanCatalog` cubre las 24 claves y las rutas reales de `main.dart`
- [ ] `PlanAccessService` resuelve el nivel sin red con prefs ya escritas
- [ ] `hasProPlan` / `hasAdvancedPlan` responden igual que antes para los ids 2-4
- [ ] Test de catálogo en verde y `app_compile_test` sigue compilando

**Exit criteria:**

- `flutter test --no-pub test/plan_catalog_test.dart test/drawer_menu_test.dart test/app_compile_test.dart` pasa
- `analyze_files` sin errores nuevos en `lib`
- Login con cualquier tienda: el menú se ve exactamente igual que antes (fase sin UI)

## Phase 2 — Drawer con badges, hoja de mejora y guard de ruta

**Goal:** un usuario de Básico ve las funcionalidades de Pro/Avanzado en el
drawer con su chip y candado, y al tocarlas se le explica qué falta con un CTA a
la suscripción. Ninguna ruta premium es alcanzable aunque el ítem esté visible.

**Build:**

- (nuevo) `lib/widgets/plan_badge.dart`
  - `PlanBadge({required PlanTier tier, bool compact = false})`: pastilla
    redondeada con `Icons.lock_outline` (14 px) + «Plan Pro» / «Plan Avanzado» /
    «Plan Básico», en ámbar suave (`AppColors.warning.withOpacity(.12)`, borde
    uniforme `Border.all`, radio 999). **Sin `Container(alignment:)`** y sin
    `Border` no uniforme (dos asserts ya documentados en `AGENTS.md`).
  - `PlanLockIcon`: `Icons.lock_outline` 16 px en `textSecondary`, para el
    `trailing` del `ListTile`.
- (nuevo) `lib/widgets/plan_upgrade_sheet.dart`
  - `PlanUpgradeSheet.show(BuildContext, PlanFeature)`: bottom sheet con
    drag handle, icono en círculo, «`<Etiqueta>` requiere Plan `<X>`», una línea
    de valor, hasta 3 viñetas de lo que desbloquea, `FilledButton`
    «Ver planes y precios» → `/subscription-detail`, `TextButton` «Ahora no».
    Es la evolución del `_showAdvancedPlanRequiredSheet` que ya existe en
    `products_screen.dart:378`; mismo lenguaje visual, reutilizable.
- `lib/widgets/admin_drawer.dart`
  - `_buildDrawerItem(..., PlanFeature? feature)`: si `PlanAccessService`
    no permite `feature`, pinta `PlanBadge` junto al título, `PlanLockIcon` al
    final y `onTap: () => PlanUpgradeSheet.show(context, feature)`; si permite,
    comportamiento actual. Sin `await` ni consultas en `build`.
  - Pasar la feature en **todas** las entradas gated, incluidas las cuatro
    incondicionales (Consignaciones, Notificación a Clientes, Pago a
    proveedores, Fondo de Caja) que usan `DrawerMenuService.lockFor`.
  - Borrar `_hasConsignacionFeature` (muerto) y el comentario que dice que
    todas las tiendas ven Consignaciones.
  - Opcional si el drawer queda pesado: una línea tenue bajo el header
    («Tu plan: Básico · 11 funciones bloqueadas») con CTA. Solo si el dueño lo
    pide al revisar la fase.
- (nuevo) `lib/widgets/plan_gate.dart`
  - `PlanGate({required PlanFeature feature, required Widget child})`. Si
    `PlanAccessService.isReady`, decide en el primer frame; si no, dispara
    `ensurePrepared()` en `initState`, pinta un esqueleto neutro (nunca el
    contenido) y reconstruye al resolver.
    Al bloquear: `PlanLockedPanel`, que reutiliza el aspecto de
    `buildNoSubscriptionWidget` (`subscription_protection_mixin.dart:68`) pero
    con el texto del plan.
- `lib/utils/navigation_guard.dart`
  - `canNavigate`: tras la suscripción y **antes** del rol, comprueba
    `PlanCatalog.featureForRoute(route)`; si no se permite, muestra
    `PlanUpgradeSheet` (o un diálogo equivalente sin `BuildContext` de sheet:
    `showPlanRequiredDialog`) y devuelve `false`.
- `lib/main.dart`
  - Envolver con `PlanGate` las rutas de la matriz que no quedan dentro de otra
    ya envuelta:
    `/consignacion`, `/cuentas-por-cobrar`, `/fondo-inversion`, `/compras`,
    `/compras/pendientes`, `/compras/pendientes/detalle`, `/compras/facturas`,
    `/reportes`, `/wapi-notifications`, `/pago-proveedores`,
    `/pago-proveedores-estados`, `/pago-proveedores-monedas`,
    `/depositos-bancarios`, `/depositos-estados`, `/depositos-monedas`,
    `/depositos-bancos`, `/depositos-tipos-extraccion`, `/campaigns`,
    `/communications`, `/segments`, `/loyalty`, `/analytics`,
    `/servicentro-management` y las seis `/hr-*`.
  - Los hijos de una familia ya envuelta (por ejemplo el detalle de una compra
    abierto con `pushNamed`) heredan el gate del padre; solo se envuelven las
    rutas de entrada.
- `test/drawer_menu_test.dart` (extender)
  - `DrawerMenuService.lockFor` es síncrono; dentro del `build` de
    `AdminDrawer` no hay `await` ni `PlanAccessService.prepare`.
  - Cada entrada gated del drawer referencia una clave de `AppFeatures`.
- (nuevo) `test/plan_routes_contract_test.dart`
  - Lee `lib/main.dart` y comprueba que **toda** ruta de
    `PlanCatalog.gatedRoutes` está envuelta en `PlanGate`.
  - Lee `admin_drawer.dart` y comprueba que las entradas de la matriz aparecen
    con su `PlanFeature`.

**Checklist:**

- [ ] El drawer no hace trabajo asíncrono nuevo en `build` (test en verde)
- [ ] Básico: chip + candado en Consignaciones, CxC, Fondo, Compras,
      Pendientes, Facturas, Reportes, Notificación a Clientes, Pago a
      proveedores y Fondo de Caja
- [ ] Básico: Servicentro bloqueado con «Plan Pro»
- [ ] Pro: solo Consignaciones, CxC, Fondo, Compras, Pendientes, Facturas,
      Reportes y Fondo de Caja bloqueados
- [ ] Avanzado y Gratis: ningún candado
- [ ] Tocar un candado abre la hoja y «Ver planes y precios» lleva a
      `/subscription-detail`
- [ ] Navegar por URL/atajo a una ruta premium queda bloqueado por
      `NavigationGuard`/`PlanGate`

**Exit criteria:**

- `flutter test --no-pub test/plan_catalog_test.dart test/plan_routes_contract_test.dart test/drawer_menu_test.dart test/app_compile_test.dart`
- `analyze_files` limpio
- Revisión visual del dueño: el chip se lee bien en móvil y escritorio, y el
  drawer no se rompe con títulos largos («Pendientes de recepción»)
- **Punto de revisión:** esta fase se aprueba mirando el drawer antes de seguir

## Phase 3 — Bloqueos dentro de pantallas

**Goal:** las funcionalidades premium que viven **dentro** de pantallas básicas
también respetan el plan, y los atajos fuera del drawer no son una puerta
trasera.

**Build:**

- `lib/screens/marketing_dashboard_screen.dart` — `_buildModuleCard` recibe
  `PlanFeature?`; las 5 tarjetas no-promo muestran badge y abren la hoja.
  Corregir `'/marketing-analytics'` → `'/analytics'`.
- `lib/widgets/marketing_menu_widget.dart` — los ítems del popup de la AppBar
  llevan el mismo tratamiento (icono atenuado + «Plan Pro»); Promociones y
  Dashboard Marketing siguen activos.
- `lib/widgets/tpv_managements/tpv.dart` — el ítem «Servicentro» del menú por
  TPV exige `servicentro` (Pro); si no, badge y hoja.
- `lib/screens/dashboard_screen.dart` — el KPI «Fondo» solo se pinta si
  `canUse(fondo_inversion)`; `_loadFondo()` no se llama si no aplica
  (evita un error de permisos y una consulta inútil).
- `lib/screens/inventory_reception_screen.dart` — el bloque «Financiar con fondo
  de inversión», el `FdiRecepcionFuentes` y el `DropdownButtonFormField` de
  inversiones abiertas solo se construyen con `fondo_inversion`; si no,
  `_loadSaldosFondo()` y `listInversiones()` no se ejecutan. La recepción
  normal sigue funcionando igual.
- `lib/screens/catalogo_productos_screen.dart` — el botón que lleva a
  `/wapi-notifications` exige `notificaciones_clientes` (Pro).
- `lib/screens/hr/hr_dashboard_screen.dart` y
  `lib/screens/workers_screen.dart` — sustituir `hasProPlanInAnyStore()` por
  `PlanAccessService().canUse(AppFeatures.rrhh)` (tienda actual); el snackbar de
  rechazo pasa a `PlanUpgradeSheet`.
- `lib/screens/crear_contrato_consignacion_screen.dart` — sustituir
  `hasFeatureEnabled('consignacion')` por `canUse(AppFeatures.consignaciones)`;
  unificar el banner rojo manual con el `PlanLockedPanel` si no cuesta más de lo
  que ahorra.
- `lib/screens/subscription_detail_screen.dart` — solo si algún texto afirma un
  plan que ya no es cierto; se remite a la fase 4.
- `test/plan_ui_contract_test.dart` (nuevo o extensión del de rutas) — asserts de
  fuente para: Servicentro gated en `tpv.dart`, KPI Fondo condicionado en
  `dashboard_screen.dart`, bloque FDI condicionado en
  `inventory_reception_screen.dart`, RRHH usa la tienda actual.

**Checklist:**

- [ ] Marketing en Básico: Promociones entra, las otras 5 muestran chip
- [ ] Servicentro en Básico: chip en el menú del TPV y en el drawer
- [ ] Dashboard Básico sin tarjeta «Fondo»
- [ ] Recepción de inventario en Básico sin «Financiar con fondo»
- [ ] Notificación a Clientes desde el catálogo bloqueada en Básico
- [ ] RRHH en Pro entra; en Básico muestra la hoja

**Exit criteria:**

- `flutter test --no-pub test/plan_catalog_test.dart test/plan_routes_contract_test.dart test/plan_ui_contract_test.dart test/drawer_menu_test.dart test/app_compile_test.dart test/fdi_recepcion_test.dart test/service_inventory_test.dart test/dashboard_owner_role_test.dart`
- `analyze_files` limpio
- Recorrido manual con una tienda Básico y una Avanzado: nada premium entra, y
  lo básico (recepción, TPV, promociones, ventas, finanzas) funciona

## Phase 4 — Matriz en BD, detalle de suscripción, landing y docs

**Goal:** los datos que muestran el plan (BD, pantalla de suscripción, landing)
dicen lo mismo que la app, y queda documentado dónde vive la matriz.

**Build:**

- (nuevo) `lib/sql/plan_funciones_matriz.sql`
  - `update public.app_suscripciones_plan set funciones_habilitadas = '[...]'::jsonb
    where id = N` para ids 1-5, con el token `"schema:v2"` como **primer elemento
    del array** (no un objeto: `Subscription` convierte cadenas sueltas a un mapa
    y perdería un par clave/valor), comentario de por qué existe la marca y
    `select` de verificación al final.
  - Idempotente; no toca precio, nombre, límites ni suscripciones.
  - **No se aplica desde el plan**: se entrega el archivo y se pega a mano en
    newa → main, como el resto del repo.
- `lib/models/subscription_plan.dart` — `funcionesLista` acepta array y mapa
  (`SubscriptionPlan` no convertía y hoy reventaría), filtra `schema:v2` y usa
  `PlanCatalog.labelFor`.
- `lib/screens/subscription_detail_screen.dart` — `_getFeatureName` →
  `PlanCatalog.labelFor`; los chips se pintan recorriendo `AppFeatures.all`
  filtrado por `features.containsKey(clave)`, **no** iterando el mapa crudo (si
  no, aparece un chip «SCHEMA:V2»); sin duplicar el mapa de nombres.
- `ventiq_landing/apps/admin.html` y `ventiq_landing/apps/caja.html` — reescribir
  las cuatro listas `<li>` de precios con la matriz real (mismos nombres y
  precios; las dos páginas deben coincidir):
  - Gratis: «Todo el plan Avanzado durante 30 días», 1 tienda, 5 usuarios.
  - Básico: TPV, inventario y almacenes, ventas, finanzas y CRM, promociones,
    trabajadores.
  - Pro: todo lo de Básico + marketing completo, servicentro, notificación a
    clientes, pago a proveedores, RRHH.
  - Avanzado: todo + consignaciones, cuentas por cobrar, fondo de inversión,
    compras, reportes, fondo de caja, hasta 5 tiendas.
  Mantener la nota de «precios de referencia» y no inventar precios nuevos.
- `ventiq_admin_app/docs/mapa_funcionalidades.md` — añadir la fila
  **`Plan mínimo`** a cada módulo y un anexo con la tabla de la matriz.
- `AGENTS.md` (raíz) — sección corta: la matriz vive en `PlanCatalog`; la BD
  manda si trae `schema:v2`; el drawer nunca consulta en `build`; para añadir una
  funcionalidad se toca catálogo + SQL + landing + tests.
- (nuevo) `test/plan_sql_contract_test.dart` — lee el SQL y verifica, por id de
  plan, que el conjunto de claves (sin el token) es exactamente
  `PlanCatalog.defaultFeaturesForTier(...)` (Gratis = Avanzado, Catálogo = su
  conjunto) y que el primer elemento del array es `schema:v2`.

**Checklist:**

- [ ] El SQL no cambia precios, nombres ni suscripciones
- [ ] Ids 1-5 con su array `v2` y verificación de solo lectura
- [ ] Detalle de suscripción lista las funciones con nombre legible
- [ ] Las dos páginas de la landing dicen lo mismo entre sí y que la app
- [ ] `mapa_funcionalidades.md` y `AGENTS.md` actualizados

**Exit criteria:**

- `flutter test --no-pub test/plan_sql_contract_test.dart test/plan_catalog_test.dart test/plan_routes_contract_test.dart test/plan_ui_contract_test.dart test/drawer_menu_test.dart test/app_compile_test.dart`
- `select id, funciones_habilitadas from app_suscripciones_plan order by id;`
  en newa devuelve lo esperado (lo ejecuta el dueño)
- Las tarjetas de precios de `apps/admin.html` y `apps/caja.html` se ven
  correctas en el navegador

## Riesgos y hallazgos

- **La restricción es de cliente.** Quien llame directamente a las RPC de
  Supabase sigue pudiendo escribir. Si el objetivo es cobrar, el siguiente paso
  es autorización server-side por plan; este plan **no** lo hace.
- **Tiendas activas que pierden funciones al publicar.** Antes del despliegue,
  correr este preflight para ver a quién se le va a caer algo:

  ```sql
  select p.denominacion, count(*) as tiendas
  from public.app_suscripciones s
  join public.app_suscripciones_plan p on p.id = s.id_plan
  where s.estado = 1 and (s.fecha_fin is null or s.fecha_fin > now())
  group by p.denominacion order by tiendas desc;
  ```

  y contrastarlo con uso real de `compras`, `fondo_inversion` y
  `consignaciones` por plan. Una tienda Básico que hoy compra deja de poder
  comprar: es consecuencia directa de la matriz, pero el dueño debe verlo antes.
- **`/marketing-analytics` no existe** (bug preexistente): la tarjeta «Análisis»
  del dashboard de Marketing cae al splash. Se corrige en la fase 3.
- **Generador IA de productos**: `products_screen.dart:334` tiene la comprobación
  de plan **comentada**, aunque la UI anuncia «solo en Plan Avanzado». Queda
  fuera de alcance; se anota para una decisión aparte (o se restringe, o se
  cambia el texto).
- **`hasProPlanInAnyStore`** deja de usarse para RRHH; el método se conserva
  mientras no haya otro llamador (fase 3 lo deja sin uso: borrarlo o anotarlo).
- `ventiq_app` (vendedor) comparte `Subscription`/`SubscriptionPlan` y tiene sus
  propios gates por nombre de plan. No se toca aquí; si el dueño quiere que el
  vendedor también respete la matriz, es un plan aparte.

## Open questions

Ninguna bloqueante. Queda una decisión de producto menor que se resuelve al
revisar la fase 2: si el drawer con hasta 11 candados se ve cargado, ¿añadimos la
línea «Tu plan: Básico» bajo el header, agrupamos las bloqueadas al final o lo
dejamos tal cual?
