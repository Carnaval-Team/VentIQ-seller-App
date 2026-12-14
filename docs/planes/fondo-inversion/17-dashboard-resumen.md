# Dashboard «Resumen» de Fondo de Inversión — plan de implementación

## Goal

Al terminar, `Fondo de Inversión` abre en una pestaña **Resumen** que funciona como
centro de mando del ciclo dinero → compra → recepción: cinco acciones rápidas arriba
(Compras, Pendientes de recepción, Facturas, Reportes, Recepción), cuatro tarjetas de
cifras y tres gráficos, todo con RPC que **ya están desplegadas**. Con el resumen
funcionando, las cuatro entradas equivalentes se **ocultan** del drawer para dueño y
gerente (ocultar, no eliminar: rutas, `NavigationGuard` y `PlanGate` intactos) porque
el resumen pasa a ser el punto de entrada.

**Non-goals:** no se rediseña el shell del módulo (sigue el `AppBar` azul con `TabBar`),
no se añade selector de período propio (la ventana es la que devuelve el servidor, 30
días), no se toca el dashboard principal del admin, y **no se escribe SQL nuevo**: las
12 RPC que se consumen existen en newa y en producción con idéntica firma (verificado el
2026-12-10).

## Progress

| Phase | Status |
|---|---|
| 1. Tab Resumen: acciones rápidas + 4 KPI + cálculos | done |
| 2. Gráficos: estado de compras, saldo por cuenta, flujo diario | done |
| 3. Ocultar del drawer por rol + verificación y SQL de chequeo | done |

Current phase: — · Recommended next: revisión visual del dueño

> Desviaciones registradas:
> - El KPI «Gastos» del dashboard web (`dashboard_web_screen.dart`) pasa a ser la
>   puerta al módulo: `onTap` → `/fondo-inversion`. Pedido del dueño en esta sesión.
> - La tabla «Pendientes más antiguos» se adelanta de la fase 2 (era opcional) a la
>   fase 1: da cuerpo al resumen y sale del `PendientesPanel` ya cargado.
> - `fl_chart` 0.68: `LineChart` no acepta `swapAnimationDuration` (sí `duration`),
>   aunque `BarChart` y `PieChart` sí. Corregido en `resumen_graficos.dart`.
> - La ocultación vive en el drawer como `ocultaEnDrawer(ruta, fondoVisible:)` +
>   `const Set rutasEnResumenFondo`, no en `DrawerMenuService`: la caché de
>   visibilidad y `NavigationGuard` quedan intactos y el almacenero conserva sus
>   dos entradas. Falla abierta si la visibilidad aún no cargó.
> - El script `lib/sql/verificar_dashboard_fondo_inversion.sql` se creó y devuelve
>   las 8 RPC con `firma_ok = true` en newa (2026-12-10).
>
> Verificación de la fase 3: `admin_drawer_ocultos_test.dart` (7 casos: las 4 rutas
> se ocultan con fondo visible, el almacenero conserva las suyas, falla abierta,
> el fondo y el resto del menú no se tocan), `app_compile_test`, `fondo_resumen_*`.
> Fallos **ajenos y previos** detectados en la misma corrida, sin tocar:
> `drawer_menu_test` (espera `DrawerMenuService.prepare()` en
> `store_selection_screen.dart`) y `pendientes_contract_test` (espera
> `NavigationGuard.canNavigate(`, que desapareció al pasar a `_cachedCanNavigate`).

> Executing agent: update this table at the end of your run and note any
> deviation from the plan in one line each, below this block.

## Decisions & context

- **Tab «Resumen» dentro de `FondoInversionScreen`**, no pantalla nueva — reutiliza
  permisos, `endDrawer`, carga de saldos y el `RefreshIndicator`; rechazada la pantalla
  separada porque obliga a mover la ruta `/fondo-inversion` y a tocar enlaces y tests.
- **Ocultar del drawer solo a quien ve `/fondo-inversion`** (dueño/gerente) — el
  almacenero entra a `Pendientes de recepción` y `Facturas` por permiso propio
  (`permissions_service.dart:739-753`) y no ve el fondo; ocultarlas a todos lo dejaría
  sin acceso. Rechazado ocultar globalmente.
- **Cero SQL nuevo** — verificado por MCP: `fn_fdi_reporte_caja`, `fn_fdi_reporte_compras`,
  `fn_fdi_reporte_movimientos`, `fn_fdi_reporte_aging`, `fn_fdi_pendientes_panel`,
  `fn_fdi_facturas`, `fn_fdi_saldos`, `fn_fdi_liquidaciones`, `fn_fdi_movimientos`
  existen en dev y en producción con las mismas firmas. El único archivo SQL de este
  plan es un **chequeo de solo lectura** para el pase a producción.
- **Moneda nativa, nunca suma cruzada** — cada KPI y cada eje muestra por moneda
  (`totales_por_moneda`); si hay varias, se listan. Regla del módulo.
- **Prohibido inventar datos** — `test/no_mock_data_contract_test.dart` rompe el build
  con `_getMock*`/fallbacks plausibles. Patrón obligatorio: `try` → datos, `catch` →
  tarjeta con error y reintento, sin filas → `—` (nunca un `0` que parezca medida).
- **Ventana**: `fn_fdi_reporte_caja(id)` fija 30 días y devuelve `desde`/`hasta`; el
  resumen pinta **esas** fechas, no una calculada en cliente. `comprasPorEstado` y
  `movimientos` se llaman sin fechas para que el servidor aplique la misma ventana.
- Diseño de referencia generado con Stitch («Fondo de Inversión · Resumen», proyecto
  `4232822798385486487`): header sin app bar pesada, 5 tiles de acción, 4 KPI con barra
  de acento, barras + dona, área de flujo. Traducir a Flutter respetando `AppColors`
  (no copiar el HTML).

### Trampas del repo que esta pantalla puede pisar

- `BoxDecoration` con `Border` no uniforme **+ `borderRadius` revienta** en runtime y la
  tarjeta sale en blanco: el acento va como hijo (`Border.all` + `Container` superior de
  2px con `clipBehavior: Clip.antiAlias`).
- `fl_chart` 0.68: el diámetro de la dona es `2 * (centerSpaceRadius + section.radius)`.
- `_fab()` de `fondo_inversion_screen.dart:197` compara `_tabs.index == 3`
  (Transferencias). Al meter «Resumen» al inicio pasa a **4**: si no se corrige, la FAB
  «Transferir» aparece en la pestaña equivocada.
- `admin_drawer.dart` usa `SynchronousFuture(DrawerMenuService.visible(route))`: la
  visibilidad puede llegar vacía al primer build. La ocultación debe **fallar abierta**
  (si `visible('/fondo-inversion')` es false, se muestran las entradas).

### Cómo arrancar

- MCP Dart: registrar el root antes de analizar —
  `mcp__dart__roots {command:"add", uris:["file:///C:/Users/cesar/Documents/VentIQ-seller-App/ventiq_admin_app"]}`.
- Shell (obligatorio redirigir `APPDATA` o el CLI muere por telemetría):
  `$env:APPDATA = 'C:\Users\cesar\Documents\VentIQ-seller-App\.dsh\dart-tool'`
- Entorno: `mcp__supabase-debug__*` = **newa/dev** (14 tiendas); `mcp__supabase__*` =
  **producción, solo lectura** (154 tiendas). No distinguir por `cluster_name`.

## Execution rule

At the start of each phase, verify this plan against the live repo and any deviations
recorded above. Do not reopen settled decisions without new evidence. If an assumption
is invalidated, update this file and say so.

---

## Phase 1 — Tab «Resumen»: acciones rápidas + 4 KPI + cálculos

**Goal:** entrar a Fondo de Inversión muestra «Resumen» con las 5 acciones navegables y
4 tarjetas alimentadas por datos reales, con estados de carga/error/vacío honestos.

**Build:**

- (nuevo) `lib/screens/fondo_inversion/resumen_calculos.dart` — funciones puras, sin
  Flutter ni Supabase, para poder testearlas:
  - `disponiblePorMoneda(caja)` → lista de `(moneda, disponible, reservado)` desde
    `totales_por_moneda` de `fn_fdi_reporte_caja`.
  - `pendientePorMoneda(panel)` desde `PendientesPanel.totalesPorMoneda`.
  - `conteoFacturas(vista)` → `(total, sinRecibir, parciales, completas)`.
  - `gananciaPeriodo(liquidaciones)` → mapa `moneda → ganancia` (suma de
    `FdiLiquidacion.gananciaReporte`, **0 filas = mapa vacío**, no `0.0`).
  - `topPendientes(panel, n)` → las `n` compras por `diasSinMovimiento` desc.
- (nuevo) `lib/screens/fondo_inversion/resumen_widgets.dart` — `ResumenKpiCard`,
  `ResumenQuickAction`, `ResumenSeccion`. Reutilizar tipografía y colores de
  `AppColors`; acento como hijo, nunca borde asimétrico con radius.
- (nuevo) `lib/screens/fondo_inversion/fondo_resumen_tab.dart` —
  `StatefulWidget` con: `idTienda`, `saldos` (`FdiSaldosResult`), `liquidaciones`,
  `onIrA(String ruta)` opcional para testear sin `Navigator`.
  - Carga propia y **independiente** de la pantalla: `ReportesService().caja(id)`,
    `comprasPorEstado(id)`, `PendientesService().panel(id)`, `facturas(id)` en
    `Future.wait`, cada una con su `catch` para no tumbar el tab entero.
  - Layout responsive: `LayoutBuilder`; ≥ 1100px fila de 5 tiles + fila de 4 KPI,
    si no, `Wrap`.
  - Acciones: `Compras → /compras`, `Pendientes → /compras/pendientes`,
    `Facturas → /compras/facturas`, `Reportes → /reportes`,
    `Recepción → InventoryReceptionScreen` (misma pantalla que
    `inventory_screen.dart:338`, import `../inventory_reception_screen.dart`).
    Todas por `NavigationGuard.navigateWithPermission` salvo Recepción, que es `push`.
  - Badges de conteo en Pendientes y Facturas (de los datos ya cargados; sin dato → sin
    badge, no un `0`).
  - Botón de refrescar propio; `RefreshIndicator` de la pantalla sigue funcionando.
- (editar) `lib/screens/fondo_inversion_screen.dart`:
  - `TabController(length: 8)`, primer `Tab(text: 'Resumen')`, primer hijo del
    `TabBarView` con `FondoResumenTab(...)` pasando `_saldos`, `_liquidaciones`,
    `_idTienda`.
  - Corregir `_fab()`: `i == 4`.
  - El tab no debe romper cuando `_saldos` es null: mostrar esqueleto/vacío.
- (nuevo) `test/fondo_resumen_calculos_test.dart` — payloads fijos (json verificado en
  newa, ver «Datos») → esperados: 2 monedas no se suman, panel vacío da `—`,
  liquidaciones vacías dan mapa vacío, `topPendientes` ordena por antigüedad.

**Checklist:**

- [ ] Tab «Resumen» primero y seleccionada al abrir
- [ ] 5 acciones navegan a las rutas correctas; Recepción abre `InventoryReceptionScreen`
- [ ] 4 KPI con dato real, `—` cuando no hay filas, tarjeta con reintento cuando falla
- [ ] Multimoneda: jamás un total que sume USD + CUP
- [ ] FAB «Transferir» solo en Transferencias (índice 4)
- [ ] Sin `_getMock*` ni fallbacks plausibles

**Exit criteria:**

- `$env:APPDATA='C:\Users\cesar\Documents\VentIQ-seller-App\.dsh\dart-tool'; cd ventiq_admin_app; flutter test --no-pub test/fondo_resumen_calculos_test.dart test/app_compile_test.dart` pasa
- `mcp__dart__analyze_files` sobre el root del admin: sin errores nuevos
- En `flutter run -d chrome` (o web build) la pestaña se ve, refresca y no lanza assert

**Datos (shapes verificados en newa, tienda 44):**

```
fn_fdi_reporte_caja(id)
{ desde, hasta, id_tienda, ventana_dias,
  claves:[{cuenta, medio_pago, moneda, saldo, reservado, disponible, ejecutado_periodo, n_movimientos, id_cuenta, id_medio_pago}],
  totales_por_moneda:[{moneda, saldo, reservado, disponible, ejecutado_periodo}] }

fn_fdi_reporte_compras(id)
{ id_tienda, desde, hasta,
  por_estado:[{estado, moneda, compras, facturado, aterrizado, pagado, diferencia, reservado_activo}],
  totales_por_moneda:[{moneda, compras, facturado, aterrizado, pagado, diferencia, reservado_activo}] }
```

---

## Phase 2 — Gráficos: estado de compras, saldo por cuenta, flujo diario

**Goal:** el resumen explica tendencia y composición, no solo cifras.

**Build:**

- En `fondo_resumen_tab.dart`, tres tarjetas `ResumenSeccion` con `fl_chart`:
  1. **Facturado vs pagado por estado** (`BarChart` agrupado o apilado) desde
     `comprasPorEstado['por_estado']`; eje Y por moneda, leyenda de estados con
     etiqueta capitalizada; `estado` llega en minúsculas (`completada`, `cancelada`).
  2. **Saldo por cuenta y medio** (`PieChart` dona) desde `caja['claves']`; centro con
     la suma **de la moneda dominante** y leyenda `cuenta · medio`; diámetro
     `2*(centerSpaceRadius+radius)`; sin claves → `—`.
  3. **Flujo neto por día** (`LineChart` con área) desde
     `fn_fdi_reporte_movimientos['por_dia_usuario']`: agrupar por `dia`, `neto` =
     entradas − salidas. Si el payload trae una sola moneda mezclada, mostrar solo la
     moneda con más movimientos y rotularlo en el subtítulo.
- Tramos de antigüedad con `topPendientes` en chips, no como cuarto gráfico.
- (opcional, no bloquea) tabla compacta «Pendientes más antiguos» con
  Compra · Proveedor · Antigüedad · Pedido · Recibido · Pendiente.

**Checklist:**

- [ ] Los tres gráficos pintan con payload real y con payload vacío sin excepción
- [ ] Números alineados a la derecha y con formato de `NumberFormatter`
- [ ] La dona no desborda en 390px de ancho

**Exit criteria:**

- `flutter test --no-pub test/fondo_resumen_calculos_test.dart test/app_compile_test.dart`
- `analyze_files` limpio
- Revisión visual en web a 1440 y a 390 px: sin overflow ni texto cortado

---

## Phase 3 — Ocultar del drawer por rol + verificación

**Goal:** dueño y gerente dejan de ver Compras, Pendientes de recepción, Facturas y
Reportes en el menú porque el resumen los ofrece; el almacenero conserva los suyos.

**Build:**

- (editar) `lib/widgets/admin_drawer.dart`:
  ```dart
  /// Rutas que el resumen de Fondo de Inversión ya ofrece como acción rápida.
  /// Ocultar, no eliminar: rutas, NavigationGuard y PlanGate siguen vivos.
  static const _rutasEnResumenFondo = {
    '/compras', '/compras/pendientes', '/compras/facturas', '/reportes',
  };

  static bool _ocultaEnDrawer(String route) =>
      _rutasEnResumenFondo.contains(route) &&
      DrawerMenuService.visible('/fondo-inversion');
  ```
  Envolver los **cuatro** bloques (`FutureBuilder` + `Divider`) con
  `if (!_ocultaEnDrawer('<ruta>'))`. No tocar `DrawerMenuService.routes`: la visibilidad
  sigue cacheada y `NavigationGuard` no cambia.
- (nuevo) `test/admin_drawer_ocultos_test.dart` — contrato estático: el archivo
  contiene `_rutasEnResumenFondo` con las 4 rutas y `_ocultaEnDrawer` se evalúa con
  `DrawerMenuService.visible('/fondo-inversion')`. Si el test puede montar el widget con
  `DrawerMenuService` stub, mejor; si no, inspección de fuente como los demás tests de
  contrato del repo.
- (nuevo) `lib/sql/verificar_dashboard_fondo_inversion.sql` — solo lectura, para el pase
  a producción: lista las 9 RPC con su firma y falla si alguna falta o cambió:
  ```sql
  -- Verificación del dashboard «Resumen» de Fondo de Inversión.
  -- Solo lectura: no crea ni modifica nada. Ejecutar antes de publicar el cliente.
  with esperado(proname, args) as (values
    ('fn_fdi_reporte_caja','p_id_tienda bigint'),
    ('fn_fdi_reporte_compras','p_id_tienda bigint, p_desde date, p_hasta date'),
    ('fn_fdi_reporte_movimientos','p_id_tienda bigint, p_desde date, p_hasta date'),
    ('fn_fdi_pendientes_panel','p_id_tienda bigint, p_orden text'),
    ('fn_fdi_facturas','p_id_tienda bigint, p_desde date, p_hasta date'),
    ('fn_fdi_saldos','p_id_tienda bigint'),
    ('fn_fdi_liquidaciones','p_id_tienda bigint, p_desde date, p_hasta date'),
    ('fn_fdi_reporte_aging','p_id_tienda bigint')
  )
  select e.proname, e.args,
         (pg_get_function_identity_arguments(p.oid) = e.args) as firma_ok
  from esperado e
  left join pg_proc p on p.proname = e.proname
    and p.pronamespace = 'public'::regnamespace
  order by e.proname;
  ```
- Actualizar este plan con el resultado y el enlace del proyecto Stitch.

**Checklist:**

- [ ] Gerente: no ve las 4 entradas; sí ve «Fondo de Inversión»
- [ ] Almacenero: sigue viendo «Pendientes de recepción» y «Facturas»
- [ ] Las 4 rutas siguen navegables por URL/deep link con `NavigationGuard`
- [ ] `drawer_menu_test.dart` sigue verde o se ajusta con evidencia

**Exit criteria:**

- `flutter test --no-pub test/admin_drawer_ocultos_test.dart test/drawer_menu_test.dart test/app_compile_test.dart`
- `flutter test --no-pub test/no_mock_data_contract_test.dart`
- `analyze_files` limpio
- El script SQL de verificación devuelve 8 filas con `firma_ok = true` en newa

## Open questions

None. Las tres decisiones estructurales (ubicación, alcance del almacenero, set de
gráficos) están cerradas. Queda como deuda explícita, fuera de alcance: selector de
período propio y tabla de pendientes más antiguos.
