# Animaciones de dashboards y login — plan de implementación

## Objetivo

Al terminar, las cinco superficies que son la cara del admin —`dashboard_web_screen.dart`,
`dashboard_screen.dart`, `products_dashboard_screen.dart`, `inventory_dashboard.dart`, el
resumen del Fondo de Inversión (`fondo_inversion/`) y `login_screen.dart`— hablan un mismo
idioma de movimiento: las tarjetas entran **una sola vez** con un escalonado corto
(fade + 8 px de subida), los números de los KPI cuentan desde cero y aterrizan con cifras
tabuladas (sin temblor de ancho), los gráficos se dibujan de izquierda a derecha una vez y
luego retargetean suave cuando cambia el período, los paneles responden al hover y al press,
y la carga se muestra con esqueletos que brillan en vez de un `CircularProgressIndicator`
suelto en el centro de la pantalla. Todo respeta «reducir movimiento» del sistema y **no
agrega dependencias**.

**No objetivos:** no se toca la disposición, la paleta ni la tipografía; no se cambia la
lógica de datos, RPC ni servicios; no se animan pantallas fuera de las nombradas (la única
excepción es `pageTransitionsTheme` global, Fase 5); no se introduce
`flutter_animate`/Lottie/Rive; no se arreglan los hallazgos de datos que aparecen abajo
(van a un plan aparte).

## Progreso

| Fase | Estado |
|---|---|
| 1. Kit de movimiento (`lib/widgets/motion/`) | done |
| 2. Dashboard web + dashboard móvil | done |
| 3. Dashboard de productos | done |
| 4. Dashboard de inventario | done |
| 5. Fondo de inversión + login + transiciones de página | done |

Current phase: — · Recommended next: revisión visual en navegador (§Desviaciones, punto 1)

> Agente que ejecuta: al terminar tu corrida, actualiza esta tabla y anota debajo, en una
> línea por desviación, cualquier cambio respecto al plan.

## Desviaciones y estado final (2026-12-14)

Ejecutado con cinco agentes en paralelo (una ola para el kit, otra para las cuatro pantallas,
más un integrador). Verificado por el agente raíz: `flutter test` sobre
`app_compile_test`, `motion_kit_test`, `motion_contract_test`, `dashboard_motion_test`,
`products_dashboard_motion_test`, `inventory_dashboard_motion_test`, `login_motion_test`,
`fondo_resumen_motion_test`, `no_mock_data_contract_test`, `drawer_menu_test` y
`admin_session_persistence_test` → **78 pruebas, todas verdes**. `pubspec.yaml` sin cambios:
cero dependencias nuevas.

1. **Pendiente: la pasada visual.** Ningún agente puede lanzar `flutter run -d chrome`. Queda
   por mirar en pantalla el ritmo del escalonado, el alto del panel de barras del top de
   productos en móvil, el subrayado de pestaña y el login a 1400 / 390 px. Es lo único que
   falta para dar la fase por cerrada.
2. **Bug corregido en el kit (importante).** `Reveal` usaba `SlideTransition`, que interpreta
   su `Offset` como **fracción del tamaño del hijo**: `Offset(0, 8)` eran ocho alturas de
   tarjeta, no 8 px, y las tarjetas entraban volando desde fuera de la pantalla. Ahora la
   subida se interpola en píxeles con `Transform.translate` dentro de un `AnimatedBuilder`, y
   `motion_kit_test` tiene una prueba que lo ancla (`closeTo(8.0, 1.5)` en el primer frame).
   Afectaba a las cinco superficies.
3. **`fl_chart` 0.68 no es uniforme.** `LineChart`/`BarChart` aceptan `duration:`/`curve:`
   (heredados de `ImplicitlyAnimatedWidget`), pero **`PieChart` los llama
   `swapAnimationDuration:`/`swapAnimationCurve:`**. Pasar `duration:` a `PieChart` es error
   de compilación.
4. **Escalar `value` en una dona no anima nada.** `fl_chart` reparte los ángulos por
   proporción (`value / Σvalue`), así que multiplicar todos los valores por `t` deja el dibujo
   idéntico (y en `t=0` da `0/0`). Lo que sí se ve crecer es el **radio del anillo**
   (`radius: anillo * t`), que es como quedó en las tres donas.
5. **Tokens añadidos al kit** (justificados en el código): `shimmer`, `brand`, `image`,
   `shake`. Y dos parámetros aditivos: `AnimatedSurface.padding` y `CountUp.decimals`.
6. **El press se captura con `Listener`, no con `GestureDetector.onTapDown`.** El plan pedía
   `GestureDetector`, pero con un `InkWell` dentro el hijo gana la arena de gestos y el press
   de la tarjeta no se disparaba nunca.
7. **`countQuick` no se implementó.** `CountUp` tiene una duración por instancia y la pantalla
   no distingue «primera carga» de «retarget» sin estado extra: los KPI cuentan con
   `MotionTokens.count` (520 ms) en ambos casos. Se descartó por coste/beneficio, no por
   olvido.
8. **`_panel()` no se convirtió en `AnimatedSurface`.** `AnimatedSurface` no permite apagar el
   press, y cualquier botón dentro de un panel escalaría el panel entero. El hover/press se
   aplica a tarjetas KPI, acciones rápidas y tarjetas del Fondo, no a los paneles contenedores.
9. **Fase 2 (precondición cumplida).** El gate ya no desmonta la pantalla: esqueleto solo si
   `_isLoading && datos.isEmpty`; con datos se superpone una `LinearProgressIndicator` de 2 px.
   Las pastillas del selector de período animan color/borde con `AnimatedContainer` **sin**
   `alignment` (si lo lleva, ocupa todo el ancho dentro del `Wrap` y el selector se vuelve una
   columna).
10. **Fase 3 (añadidos no previstos).** `AutomaticKeepAliveClientMixin` en cada pestaña, sin el
    cual volver a una pestaña visitada repetía su entrada; `_isLoadingResumen` alrededor de
    `_loadDashboardData`; y un `BarChart` real para «Mayor existencia», que en el plan se daba
    por gráfico de barras y en realidad era una lista.
11. **Fase 5 (transiciones).** `FadeForwardsPageTransitionsBuilder` **sí existe** en este SDK
    (`page_transitions_builder.dart:71` define `reverseTransitionDuration`, que por defecto
    devuelve `transitionDuration`), así que se hereda y solo se sobrescribe la duración a
    `MotionTokens.page`. No hizo falta escribir un builder propio.
12. **Fuera de alcance, sigue vivo:** `_loadMockData()` en `dashboard_web_screen.dart:143`
    convierte un error de carga en un dashboard de ceros. El esqueleto no lo tapa, pero el
    problema de fondo (no poder distinguir «error» de «tienda vacía») merece su propio plan.

## Estado actual (lo que hay hoy)

- **Cero lenguaje de movimiento compartido.** Cada pantalla define su propio `_panel()` /
  `_kpiCard()` con `Container` + `BoxDecoration` (`dashboard_web_screen.dart:797` y `:1584`,
  `products_dashboard_screen.dart:589` y `:663`, `inventory_dashboard.dart:1245`,
  `fondo_inversion/resumen_widgets.dart:321`). No hay hover, ni press, ni entrada escalonada.
- **La carga es un spinner que borra la pantalla.** `_isLoading ? _buildLoadingState() :
  _buildWebDashboard()` (`dashboard_web_screen.dart:485`, `dashboard_screen.dart:564`) y
  `if (_isLoading) return Center(CircularProgressIndicator())` (`inventory_dashboard.dart:256`).
  Consecuencia: al cambiar el período se desmonta el dashboard entero, así que **cualquier
  animación de entrada se repetiría en cada filtro**. Esto hay que arreglarlo antes de animar.
- **`fl_chart` 0.68 ya anima, pero mal por defecto.** `LineChart`/`PieChart`/`BarChart` son
  `ImplicitlyAnimatedWidget` con `duration: 150 ms` y `curve: Curves.linear`
  (`fl_chart-0.68.0/lib/src/chart/line_chart/line_chart.dart`). No animan al primer build
  (arrancan en el valor final) y con `linear` se sienten mecánicos.
- **El Fondo ya tiene mejor higiene**: `fondo_resumen_tab.dart` marca carga **por sección**
  (`cargando: _cargando && _caja == null`) y el botón de refrescar muestra su propio spinner.
- **Login** ya es un diseño cuidado de dos columnas con panel de marca
  (`login_screen.dart:137-167`, `_panelMarca()` en `:243`), pero está completamente estático.

## Decisiones y contexto

- **Sin dependencias nuevas.** Todo con animaciones implícitas (`AnimatedOpacity`,
  `AnimatedScale`, `AnimatedContainer`, `AnimatedSwitcher`, `TweenAnimationBuilder`) y un
  `AnimationController` donde haga falta orquestar (revelado escalonado, dibujo de gráfico,
  shimmer). Rechazado `flutter_animate`: añade un paquete para algo que son ~250 líneas
  nuestras y dificulta respetar tokens y modo reducido de forma uniforme.
- **Kit propio en `ventiq_admin_app/lib/widgets/motion/`**, con barrel `motion.dart`. Rechazado
  meterlo en `lib/config/` (no es configuración) y en `widgets_home/` (es específico del home
  del vendedor).
- **Tokens únicos.** Ninguna pantalla declara `Duration(...)` ni `Curves.*` para movimiento:
  importa `MotionTokens`/`MotionCurves`. Un test de contrato lo verifica.
- **Animar transform y opacity.** `AnimatedContainer` solo se usa para *pintar* (color, borde,
  sombra) porque no dispara layout. Nunca `AnimatedContainer` con `width`/`height` para
  feedback, nunca `AnimatedSize` sobre tablas o listas largas.
- **La entrada corre una vez por montaje, no por rebuild.** Un widget con estado
  (`RevealGroup`) conserva su `AnimationController` mientras su posición en el árbol no
  cambie; un `setState` de recarga no la reinicia. Por eso la Fase 2 desmonta el dashboard
  solo cuando **no hay datos todavía**.
- **Accesibilidad obligatoria.** `prefersReducedMotion(context)` lee
  `MediaQuery.disableAnimationsOf(context)`; si es `true`, cada primitiva devuelve el estado
  final sin animar y `ChartReveal` arranca en `t = 1`. Sin excepción.
- **Nada de animar en cada refresco manual.** El icono de refrescar gira mientras carga; los
  gráficos mantienen la forma y retargetean; las tarjetas no vuelven a entrar.
- **Restricción del repo que puede romper tarjetas:** un `Border` no uniforme no admite
  `borderRadius` en `BoxDecoration` (assert en runtime, invisible para `dart analyze`). La
  barra de acento va como hijo, como ya hace `_buildKpiCard`. Cualquier borde que agreguemos
  al hover es `Border.all` uniforme.
- **`ventiq_admin_app` prohíbe datos inventados** (`test/no_mock_data_contract_test.dart`,
  allowlist vacía). Un esqueleto es un marcador estructural: no puede renderizar ceros ni
  cifras de relleno.
- **Hallazgo fuera de alcance (no tocar aquí):** `_loadMockData()`
  (`dashboard_web_screen.dart:143`) convierte un error de carga en un dashboard de ceros tras
  500 ms. Deja al usuario sin poder distinguir «error» de «tienda vacía». Merece su propio
  arreglo (error visible + reintento); este plan no lo cambia, pero el esqueleto **no** debe
  taparlo.
- **Referencias visuales** (patrón, no autoridad de timings): tarjetas KPI con count-up y
  sparkline <https://webdevpuneet.com/ui-snippets/metric-card-grid/>, galería de stats cards
  <https://21st.dev/community/components/explore/modern-dashboard-stats-cards-ui-animation>,
  y el criterio de cuándo parar <https://artofstyleframe.com/blog/animated-stats-cards-ui-dashboard/>.
  Los números concretos salen de la skill `ui-animation` (`references/decision-framework.md`,
  `references/transition-recipes.md`), no de esos artículos.

### Tokens (contrato de la Fase 1)

| Token | Valor | Uso |
|---|---|---|
| `MotionTokens.press` | 120 ms | scale 0.985 al pulsar |
| `MotionTokens.hover` | 180 ms | sombra/borde al pasar el ratón |
| `MotionTokens.reveal` | 280 ms | entrada de una tarjeta o sección |
| `MotionTokens.stagger` | 45 ms | retardo por elemento |
| `MotionTokens.staggerCap` | 180 ms | retardo máximo acumulado |
| `MotionTokens.panel` | 220 ms | crossfades de estado (pill, chip, icono) |
| `MotionTokens.chart` | 700 ms | dibujo inicial del gráfico (una vez) |
| `MotionTokens.chartRetarget` | 300 ms | cambio de datos del gráfico |
| `MotionTokens.count` | 520 ms | count-up en la primera carga |
| `MotionTokens.countQuick` | 300 ms | count-up al cambiar de período |
| `MotionTokens.page` | 220 ms | transición de ruta (Fase 5) |
| `MotionCurves.enter` | `Cubic(0.22, 1, 0.36, 1)` | entradas, hover, transform |
| `MotionCurves.move` | `Cubic(0.25, 1, 0.5, 1)` | desplazamientos |
| `MotionCurves.exit` | `Cubic(0.4, 0, 1, 1)` | salidas (más rápidas) |

Desplazamiento de entrada: `Offset(0, 8)` y opacidad 0 → 1. Nunca `scale(0)`: el mínimo es
0.96.

### Leer antes de empezar

- `ventiq_admin_app/lib/widgets/motion/` (no existe; lo crea la Fase 1)
- `ventiq_admin_app/lib/config/app_colors.dart` (paleta; no se toca)
- `ventiq_admin_app/lib/screens/dashboard_web_screen.dart` — `_buildPageHeader` (558),
  `_buildPeriodSelector` (627), `_buildWebKPISection` (710), `_buildKpiCard` (797),
  `_buildChartsRow` (981), `_buildSalesChart` (1005), `_buildCategoryChart` (1196),
  `_buildInventorySection` (1381), `_panel` (1584), `_buildLoadingState` (512),
  `_SparklinePainter` (2070)
- `ventiq_admin_app/lib/screens/dashboard_screen.dart` — `_buildLoadingState` (584),
  `_buildTimeFilterSection` (654), `_buildKPISection` (727), `_buildKPICard` (809),
  `_buildSalesSection` (881), `_buildCategorySection` (1017), `_buildQuickActionsSection` (1200)
- `ventiq_admin_app/lib/screens/products_dashboard_screen.dart` — `_buildTabs` (539),
  `_panel` (589), `_kpiCard` (663), `_buildResumenTab` (825), `_buildCategoryPanel` (915),
  `_buildTopProductsPanel` (1076), `_buildBcgMatrix` (1446), `_burbuja` (1542),
  `_buildAlertsTable` (1970), `_buildAlertsSeverityPanel` (2117), `_buildEstrategiaTab` (2262)
- `ventiq_admin_app/lib/screens/inventory_dashboard.dart` — `_buildContent` (255),
  `_buildQuickActions` (396), `_buildKpis` (445), `_QuickActionTile` (1188), `_KpiCard` (1245)
- `ventiq_admin_app/lib/screens/fondo_inversion/` — `fondo_resumen_tab.dart`,
  `resumen_widgets.dart` (`ResumenKpiCard` 27, `ResumenSeccion` 321,
  `ResumenTablaPendientes` 444), `resumen_graficos.dart` (31, 163, 296)
- `ventiq_admin_app/lib/screens/login_screen.dart` — layout (137), `_panelMarca` (243),
  `_formulario` (362), banner de error (534), botón (572)
- `ventiq_admin_app/lib/main.dart:130` — el `ThemeData` donde entra `pageTransitionsTheme`
- Skill `ui-animation` (`references/decision-framework.md`, `references/transition-recipes.md`,
  `references/component-patterns.md`)

## Regla de ejecución

Al empezar cada fase, verifica este plan contra el repo vivo y contra las desviaciones
anotadas arriba. No reabras decisiones cerradas sin evidencia nueva. Si una suposición se cae
(por ejemplo, `fl_chart` cambió de API), actualiza este archivo y dilo; no improvises un
camino distinto.

Comandos, desde `ventiq_admin_app` (la shell de DSH necesita el redirect de `APPDATA`):

```powershell
$env:APPDATA = 'C:\Users\cesar\Documents\VentIQ-seller-App\.dsh\dart-tool'
flutter test --no-pub test/motion_kit_test.dart test/app_compile_test.dart
```

Análisis estático: `mcp__dart__analyze_files` con
`roots: [{root: "file:///C:/Users/cesar/Documents/VentIQ-seller-App/ventiq_admin_app"}]` —
**no** `flutter analyze` en la shell (se cuelga con el lockfile del SDK fuera del sandbox).

## Fase 1 — Kit de movimiento

**Goal:** existe `lib/widgets/motion/` completo, probado y sin usar todavía en ninguna
pantalla; a partir de aquí, cualquier pantalla puede animarse con tres imports.

**Build:**

- (nuevo) `lib/widgets/motion/motion_tokens.dart` — `MotionTokens` y `MotionCurves` con la
  tabla de arriba, más `bool prefersReducedMotion(BuildContext)` que devuelve
  `MediaQuery.maybeOf(context)?.disableAnimations ?? false`.
- (nuevo) `lib/widgets/motion/reveal.dart`
  - `RevealGroup({required int count, required Widget child})`: un único
    `AnimationController` (`SingleTickerProviderStateMixin`, duración
    `reveal + staggerCap`, curva `Curves.linear` sobre el que se componen intervalos) que
    arranca en `initState`. Si `prefersReducedMotion`, salta a `value = 1` sin animar. Expone
    el controller por `InheritedWidget` privado.
  - `Reveal({required int index, Offset offset = const Offset(0, 8), Widget? child})`:
    `delay_i = min(index * stagger, staggerCap)`;
    `CurvedAnimation(parent, curve: Interval(delay_i/total, (delay_i+reveal)/total, curve:
    MotionCurves.enter))`; renderiza `FadeTransition` + `SlideTransition` (nunca
    `AnimatedOpacity` con altura, para no relayout).
- (nuevo) `lib/widgets/motion/count_up.dart` — `CountUp({required double value, required
  String Function(double) format, TextStyle? style, Duration? duration, int decimals = 0})`
  con `TweenAnimationBuilder<double>(tween: Tween(begin: 0, end: value))`. Al cambiar `value`
  reanima hacia el nuevo destino; con `prefersReducedMotion` pinta el valor final.
  `RepaintBoundary` alrededor y `FontFeature.tabularFigures()` obligatorio en el `Text` para
  que el ancho no tiemble.
- (nuevo) `lib/widgets/motion/animated_surface.dart` — `AnimatedSurface({Widget child,
  VoidCallback? onTap, double borderRadius = 12, bool hover = true, bool dimWhenDisabled})`
  que compone, en este orden: `MouseRegion` → `GestureDetector(behavior: opaque)` →
  `AnimatedScale` (0.985 al press) → `AnimatedContainer` (sombra `blur 3→10`, `offset y 1→4`,
  borde `AppColors.border → primary@0.25`, 180 ms `MotionCurves.enter`). Conserva el
  `Border.all` uniforme. El `InkWell` con su ripple lo pone la pantalla **por dentro**, no
  este widget.
- (nuevo) `lib/widgets/motion/chart_reveal.dart` — `ChartReveal({required bool animate,
  required Widget Function(BuildContext, double t) builder})`: controller de
  `MotionTokens.chart` con `MotionCurves.enter`; `builder` recibe `t ∈ [0,1]` por
  `AnimatedBuilder`. Arranca en `initState` y, si `animate` pasa de `false` a `true`, en
  `didUpdateWidget`. Con `prefersReducedMotion`, `t = 1` desde el primer frame.
- (nuevo) `lib/widgets/motion/skeleton.dart` — `SkeletonBox({double? width, double? height,
  double radius = 8})` (barrido `LinearGradient` de `surfaceVariant` a `border` y vuelta
  movido por un controller en `repeat`, `AnimatedBuilder`, **un** controller por árbol vía
  `SkeletonScope` para no crear N tickers) y `SkeletonPanel` (caja blanca con el mismo
  `BoxDecoration` de los paneles reales, conteniendo `SkeletonBox` con la forma del contenido).
  Sin texto, sin cifras: solo formas.
- (nuevo) `lib/widgets/motion/motion.dart` — barrel.
- (nuevo) `test/motion_kit_test.dart`:
  - `Reveal` con `disableAnimations` pinta el hijo opaco en el primer frame.
  - `RevealGroup(count: 5)` no supera `reveal + staggerCap` de duración total.
  - `CountUp` muestra `format(0)` en `pump(Duration.zero)` y `format(value)` tras asentar.
  - `SkeletonBox` desmontado a mitad de animación no deja ticker activo (test con
    `tester.pumpWidget(SizedBox())` y sin excepción de `TickerProvider`).
  - `AnimatedSurface` con ratón (`PointerDeviceKind.mouse`) cambia la sombra; sin ratón, no.
- (nuevo) `test/motion_contract_test.dart` — lee el texto de `lib/widgets/motion/*.dart` y de
  las cinco pantallas: (a) `pubspec.yaml` no contiene `flutter_animate|lottie|rive`;
  (b) cada primitiva del kit referencia `prefersReducedMotion`; (c) ninguna de las pantallas
  declara `Duration(milliseconds:` para movimiento salvo a través de un token (se permite
  `CountUp`/`ChartReveal` recibiendo el token).

**Checklist:**

- [ ] Los seis archivos del kit existen y el barrel exporta el contrato completo.
- [ ] Ninguna primitiva anima una propiedad de layout.
- [ ] Con `disableAnimations: true` cualquier primitiva pinta su estado final sin un solo frame intermedio.
- [ ] `test/motion_kit_test.dart` y `test/motion_contract_test.dart` verdes.

**Exit criteria:**

- `flutter test --no-pub test/motion_kit_test.dart test/motion_contract_test.dart test/app_compile_test.dart` pasa.
- `analyze_files` sin errores nuevos en `lib/widgets/motion/`.
- Ninguna pantalla importa todavía el kit (`git diff --stat lib/screens/` vacío).

## Fase 2 — Dashboard web + dashboard móvil

**Goal:** el dashboard de escritorio y el móvil entran una vez con escalonado, los KPI cuentan,
los gráficos se dibujan y los paneles responden; cambiar el período ya no borra la pantalla.

**Build:**

- `dashboard_web_screen.dart`
  - Reemplaza el gate de `:485` por: esqueleto (`_DashboardSkeleton`, hecho con `SkeletonPanel`)
    **solo** si `_isLoading && _dashboardData.isEmpty`; si hay datos, sigue mostrando
    `_buildWebDashboard()` y superpone una barra de 2 px (`LinearProgressIndicator(minHeight: 2)`)
    arriba del body. Así el `RevealGroup` no se remonta al cambiar de período.
  - Icono de refrescar (`_iconAction`, 600): `RotationTransition` con controller en `repeat`
    mientras `_isLoading`; parado, icono quieto.
  - `_buildPeriodSelector` (627): sustituye cada `TextButton` por
    `InkWell > AnimatedContainer(padding constante, color/borde animados 220 ms
    MotionCurves.enter)`, con `minimumSize` equivalente para no romper el `Wrap` (ojo: un
    `Container` con `alignment` ocupa todo el ancho dentro de un `Wrap`).
  - `_buildPageHeader` (558): envuelto en `RevealGroup(count: 2)` con el título en `Reveal(0)`
    y los controles en `Reveal(1)`.
  - `_buildWebKPISection` (710): `RevealGroup(count: cards.length)` y cada tarjeta en
    `Reveal(index: i)`. `_buildKpiCard` (797) pasa a `AnimatedSurface` + `InkWell`, y la cifra
    se pinta con `CountUp`: se añaden parámetros `double? numericValue` y
    `String Function(double)? formatValue`, de modo que el texto actual (`'\$${_formatCurrency(...)}'`)
    se reproduce en el `format`. Sin `numericValue`, se mantiene el `Text` actual (los
    contadores de «Productos» y «Órdenes» lo usan).
  - `_SparklinePainter` (2070) se dibuja con `ChartReveal` recortando el ancho visible por
    `t` (el painter recibe `progress` y dibuja solo los primeros `n * t` puntos, con lápiz
    redondo). Nada de `ClipRect` animado por layout.
  - `_buildSalesChart` (1005): `ChartReveal` que multiplica cada `FlSpot.y` por `t`, con
    `duration: Duration.zero` en el `LineChart` durante la entrada y `duration:
    MotionTokens.chartRetarget`, `curve: MotionCurves.enter` después.
  - `_buildCategoryChart` (1196): igual, con `PieChartSectionData(value: realValue * t)` y el
    total del centro también contado con `CountUp`.
  - `_buildInventorySection` (1381): `RevealGroup` para las cuatro estadísticas.
- `dashboard_screen.dart` (móvil): misma estructura — gate `:564`, `_buildTimeFilterSection`
  (654), `_buildKPISection` (727), `_buildKPICard` (809), `_buildSalesSection` (881),
  `_buildCategorySection` (1017), `_buildQuickActionsSection` (1200). En móvil el hover se
  desactiva (`hover: false`) y el press se queda.
- (nuevo) `test/dashboard_motion_test.dart`: con datos de mentira **en el propio test**
  (no en `lib/`), monta un `_buildKpiCard` equivalente y verifica que la entrada termina en
  opacidad 1 y desplazamiento 0, y que `CountUp` llega al valor.

**Checklist:**

- [ ] Cambiar el período no desmonta el dashboard ni repite la entrada.
- [ ] Con `MediaQuery(disableAnimations: true)` el dashboard se pinta completo y quieto.
- [ ] Las tarjetas no animan `width`/`height` en ningún punto.
- [ ] `_SparklinePainter` no crea `Path` de más de `spots.length` puntos.

**Exit criteria:**

- `flutter test --no-pub test/motion_kit_test.dart test/dashboard_motion_test.dart test/app_compile_test.dart test/no_mock_data_contract_test.dart` pasa.
- `analyze_files` sin errores nuevos en las dos pantallas.
- Verificación visual: `flutter run -d chrome` → el dashboard entra escalonado, los cuatro KPI
  cuentan a la vez, la curva de ventas se dibuja de izquierda a derecha, la dona se abre, y
  al pasar el ratón por una tarjeta sube la sombra sin mover el layout (comparar la posición
  de la tarjeta vecina antes/después).

## Fase 3 — Dashboard de productos

**Goal:** las cuatro pestañas de productos animan su contenido al entrar, y las visualizaciones
propias (matriz BCG, barras por categoría, severidad de alertas) se construyen en vez de
aparecer de golpe.

**Build:**

- `products_dashboard_screen.dart`
  - `_buildResumenTab` (825): `RevealGroup` sobre la rejilla de KPI (`_kpiGrid`, 771) y
    `CountUp` en `_kpiCard` (663); `_buildCategoryPanel` (915) con la dona dibujándose;
    `_buildTopProductsPanel` (1076) con las barras creciendo desde `toY: 0`
    (`BarChartRodData(toY: valor * t)`).
  - `_buildBCGTab` (1296) → `_buildBcgMatrix` (1446) con `_burbuja` (1542) entrando con
    `AnimatedScale` 0.9→1 + fade, escalonado **por importancia** (mayor volumen primero), no
    por orden de lista.
  - `_buildAlertsTab` (1811): `_buildAlertsSeverityPanel` (2117) con las barras de severidad
    creciendo; `_buildAlertsTable` (1970) con filas escalonadas **máximo 8** y el resto
    visible desde el primer frame (una cascada de 40 filas es una pausa, no un acabado).
  - `_buildEstrategiaTab` (2262): `_buildAiSummaryCard` (2280) e `_buildInsightsCards` (2418)
    con `RevealGroup`.
  - `_buildTabs` (539): indicador animado de pestaña activa (`AnimatedContainer` bajo la
    etiqueta) y `_tabScroll` mantiene su comportamiento.
  - Estado de carga: **no existe** un flag de carga para el resumen (solo `_isLoadingAlerts`).
    Añade `bool _isLoadingResumen` alrededor de `_loadDashboardData` y muestra `SkeletonPanel`
    solo cuando no hay datos; no inventes cifras mientras carga. Si el flag ya existe, úsalo y
    anota la desviación.
- (nuevo) `test/products_dashboard_motion_test.dart` — entrada de la rejilla y del panel de
  barras; tope de filas escalonadas en la tabla de alertas (`<= 8`).

**Checklist:**

- [ ] Cambiar de pestaña no reinicia la entrada de la pestaña ya visitada.
- [ ] La cascada de la tabla de alertas nunca supera `8 * stagger`.
- [ ] La matriz BCG conserva sus posiciones: animar `scale`/`opacity`, no `left`/`top`.

**Exit criteria:**

- `flutter test --no-pub test/motion_kit_test.dart test/products_dashboard_motion_test.dart test/app_compile_test.dart test/no_mock_data_contract_test.dart` pasa.
- `analyze_files` sin errores nuevos.
- Visual: `flutter run -d chrome`, entrar a `/products-dashboard`, recorrer las cuatro
  pestañas; las burbujas BCG entran sin solaparse y la tabla de alertas no se siente lenta.

## Fase 4 — Dashboard de inventario

**Goal:** el resumen de inventario deja de ser un salto seco: acciones rápidas con press,
KPIs que cuentan y tarjetas que entran, y la carga con esqueleto.

**Build:**

- `inventory_dashboard.dart`
  - `_buildContent` (255): `if (_isLoading) return Center(CircularProgressIndicator())` pasa a
    esqueleto con la forma real (cabecera + 4 acciones + fila de KPIs + dos columnas);
    `_buildErrorState` (1142) se deja igual (un error no se anima).
  - `_buildQuickActions` (396) + `_QuickActionTile` (1188): `AnimatedSurface` con press y
    hover, icono con `AnimatedScale` 1→1.06 al hover.
  - `_buildKpis` (445) + `_KpiCard` (1245): `CountUp` en el valor y `RevealGroup` sobre la
    fila.
  - `_buildAlertsCard` (543), `_buildCommercialCard` (687), `_buildSuppliersCard` (761),
    `_buildCaducidadesCard` (808), `_buildTopProductsCard` (895): `RevealGroup(count: 5)` en
    el orden en que se leen.
  - `_buildActionHint` (980): `AnimatedSize` + fade únicamente cuando aparece/desaparece el
    aviso (contenido corto y de una línea; está permitido aquí porque el hijo es un texto
    fijo, no una tabla).
- (nuevo) `test/inventory_dashboard_motion_test.dart` — esqueleto visible sin datos, entrada
  de KPIs, y press en `_QuickActionTile`.

**Checklist:**

- [ ] El esqueleto dura exactamente lo que dura `_isLoading`; al llegar datos no queda ticker.
- [ ] Ningún texto de relleno: mientras carga solo hay formas grises.
- [ ] La animación de `_buildActionHint` no reordena las tarjetas de abajo (usa
    `AnimatedSize` sobre el hijo, no sobre la columna).

**Exit criteria:**

- `flutter test --no-pub test/motion_kit_test.dart test/inventory_dashboard_motion_test.dart test/app_compile_test.dart test/no_mock_data_contract_test.dart` pasa.
- `analyze_files` sin errores nuevos.
- Visual: entrar a `/inventory`, ver el esqueleto, y al cargar contar los KPIs.

## Fase 5 — Fondo de inversión + login + transiciones de página

**Goal:** el resumen del Fondo y el login tienen el mismo acabado que los dashboards, y toda la
app navega con una transición de ruta corta y consistente.

**Build:**

- `fondo_inversion/resumen_widgets.dart`
  - `ResumenKpiCard` (27): `CountUp` en `_valor` (141) y `AnimatedSurface`.
  - `ResumenSeccion` (321): recibe `revealIndex` opcional y se envuelve en `Reveal`; sigue
    siendo un `StatelessWidget` para no romper a sus llamadores.
  - `ResumenQuickAction` (215): press/hover.
  - `ResumenTablaPendientes` (444): filas escalonadas máximo 6.
- `fondo_inversion/resumen_graficos.dart`
  - `ResumenGraficoEstados` (31), `ResumenGraficoSaldo` (163), `ResumenGraficoFlujo` (296):
    `ChartReveal` con `value * t`; comprobar el `duration: Duration.zero` que ya aparece en
    `:419` y confirmar en cada gráfico que no haya doble animación.
- `fondo_inversion/fondo_resumen_tab.dart`: `RevealGroup` sobre las secciones cuando llegan
  los datos (solo la primera vez; las recargas por sección no reaniman).
- `login_screen.dart`
  - Dos columnas (137): `_panelMarca` (243) entra con fade + 12 px desde la izquierda
    (320 ms); el formulario entra escalonado en 3 grupos (título, campos, botón).
  - La imagen `login_bg.jpg` aparece con `frameBuilder` + `AnimatedOpacity` (240 ms) en vez de
    aparecer de golpe; si falla el asset, no pasa nada (ya hay `errorBuilder`).
  - Botón (572): `AnimatedSwitcher` (120 ms) entre etiqueta y spinner, con ancho estable
    (`SizedBox` o `AnimatedSize` de 120 ms sobre un ancho conocido).
  - Banner de error (534): `AnimatedSize` + fade (180 ms) y **una** sacudida de 320 ms
    (4 ciclos de 6 px) solo cuando llega un mensaje nuevo; nunca en cada rebuild.
  - Icono de ver/ocultar contraseña: `AnimatedSwitcher` con `ScaleTransition` 120 ms.
- `main.dart:130`: añade `pageTransitionsTheme` con un builder propio de 220 ms
  (fade 0→1 + 8 px desde abajo, `MotionCurves.move`) para `TargetPlatform.windows`,
  `macOS`, `linux` y `android`/`iOS` si ya usan el mismo. Si `FadeForwardsPageTransitionsBuilder`
  existe en Flutter 3.44, úsalo con `MotionTokens.page` en lugar de escribirlo; verifícalo con
  `mcp__dart__lsp` `resolveWorkspaceSymbol` antes de decidir.
- (nuevo) `test/login_motion_test.dart` y `test/fondo_resumen_motion_test.dart`.

**Checklist:**

- [ ] El login, con «reducir movimiento», se pinta completo sin sacudida ni fade.
- [ ] La sacudida de error no se repite al reconstruir el formulario.
- [ ] Las transiciones de ruta no rompen el `endDrawer` ni `AdminBottomNavigation`.
- [ ] El Fondo no anima la tabla de pendientes entera (tope 6 filas).

**Exit criteria:**

- `flutter test --no-pub test/motion_kit_test.dart test/login_motion_test.dart test/fondo_resumen_motion_test.dart test/app_compile_test.dart test/no_mock_data_contract_test.dart test/admin_session_persistence_test.dart test/drawer_menu_test.dart` pasa.
- `analyze_files` sin errores nuevos en `lib/`.
- Visual: login a 1400 px y a 390 px; entrar al Fondo, pestaña Resumen, ver los tres gráficos
  dibujarse y los cuatro KPIs contar. Repetir con la preferencia del sistema de movimiento
  reducido activada y comprobar que no hay ni una animación.
- Cierre: anotar en `docs/planes/animaciones-dashboards/PLAN.md` lo aprendido (tokens
  ajustados, primitivas que sobraron) y marcar la última fila como `done`.

## Preguntas abiertas

Ninguna bloqueante. Las dos que podrían discutirse, con recomendación ya tomada:

- ¿Cuenta también el contador de KPI cuando cambia el período, o solo en la primera carga?
  **Recomendación del plan:** también al cambiar (300 ms, `countQuick`): es feedback de que el
  dato se recalculó, no adorno.
- ¿Transiciones de ruta globales o solo en las cinco pantallas? **Recomendación del plan:**
  globales y cortas (220 ms): una transición distinta por pantalla es justo lo que hace que un
  producto se sienta ensamblado con piezas de sitios distintos.
