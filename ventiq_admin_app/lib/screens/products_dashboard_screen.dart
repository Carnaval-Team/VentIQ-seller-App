import 'dart:async';

import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';
import '../config/app_colors.dart';
import '../services/products_analytics_service.dart';
import '../services/permissions_service.dart';
import '../services/ai_strategic_recommendations_service.dart';
import '../widgets/admin_bottom_navigation.dart';
import '../widgets/admin_drawer.dart';
import '../widgets/motion/motion.dart';
import '../utils/number_formatter.dart';
import '../utils/navigation_guard.dart';
import 'productos_con_existencia_screen.dart';

class ProductsDashboardScreen extends StatefulWidget {
  const ProductsDashboardScreen({super.key});

  @override
  State<ProductsDashboardScreen> createState() =>
      _ProductsDashboardScreenState();
}

class _ProductsDashboardScreenState extends State<ProductsDashboardScreen>
    with TickerProviderStateMixin {
  late TabController _tabController;

  // Estados de carga
  bool _isLoadingKPIs = true;
  bool _isLoadingCharts = true;
  bool _isLoadingAlerts = true;

  /// Carga del resumen completo (KPIs + gráficos + alertas).
  ///
  /// Antes no existía: el resumen se pintaba con ceros de relleno mientras las
  /// tres cargas estaban en vuelo, y un cero se lee como un dato medido. Se
  /// mantiene aparte de `_isLoadingKPIs`/`_isLoadingCharts` porque esos dos se
  /// apagan por partes y aquí lo que importa es "¿ya hay algo que enseñar?".
  bool _isLoadingResumen = true;

  // Permisos
  final PermissionsService _permissionsService = PermissionsService();
  bool _canCreateProduct = false;
  bool _canViewGanancias = false;

  // Datos del dashboard
  Map<String, dynamic> _kpis = {};
  List<Map<String, dynamic>> _categoryDistribution = [];
  List<Map<String, dynamic>> _stockTrends = [];
  Map<String, dynamic> _abcAnalysis = {};
  List<Map<String, dynamic>> _topProducts = [];
  List<Map<String, dynamic>> _alerts = [];
  Map<String, dynamic> _bcgAnalysis = {};

  // Filtros de la pestaña Alertas
  String _alertFilter = 'todas';
  String _alertQuery = '';

  // IA - Recomendaciones estratégicas
  final AiStrategicRecommendationsService _strategicAi =
      AiStrategicRecommendationsService();
  bool _isLoadingStrategicAi = false;
  String? _strategicAiError;
  StrategicAnalysisResult? _strategicResult;
  bool _hasTriggeredStrategicAi = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
    _tabController.addListener(_onTabChanged);
    _checkPermissions();
    _loadDashboardData();
  }

  void _onTabChanged() {
    if (!mounted) return;
    // La IA de estrategia solo arranca con la pestaña ya asentada: durante el
    // arrastre el índice pasa por valores intermedios.
    if (!_tabController.indexIsChanging &&
        _tabController.index == 3 &&
        !_hasTriggeredStrategicAi) {
      _hasTriggeredStrategicAi = true;
      _runStrategicAnalysis();
    }
    // El indicador de la pestaña activa es un `AnimatedContainer` propio, así
    // que hay que repintar en cuanto cambia el índice y no al terminar la
    // animación del `TabBar`.
    setState(() {});
  }

  Future<void> _runStrategicAnalysis({bool force = false}) async {
    if (_isLoadingStrategicAi) return;
    if (_isLoadingResumen || _isLoadingKPIs || _isLoadingCharts || _isLoadingAlerts) {
      // Esperar a que terminen las cargas base si aún están en curso
      await _loadDashboardData();
    }
    setState(() {
      _isLoadingStrategicAi = true;
      _strategicAiError = null;
      if (force) _strategicResult = null;
    });
    try {
      final result = await _strategicAi.analyze(
        kpis: _kpis,
        categoryDistribution: _categoryDistribution,
        abcAnalysis: _abcAnalysis,
        topProducts: _topProducts,
        alerts: _alerts,
        bcgAnalysis: _bcgAnalysis,
      );
      if (!mounted) return;
      setState(() {
        _strategicResult = result;
        _isLoadingStrategicAi = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _strategicAiError = e.toString();
        _isLoadingStrategicAi = false;
      });
    }
  }

  void _checkPermissions() async {
    print('🔐 Verificando permisos en dashboard de productos...');
    final canCreate = await _permissionsService.canPerformAction(
      'product.create',
    );
    final canViewGanancias = await _permissionsService.canViewGanancias();
    if (!mounted) return;
    setState(() {
      _canCreateProduct = canCreate;
      _canViewGanancias = canViewGanancias;
    });
  }

  @override
  void dispose() {
    _tabController.removeListener(_onTabChanged);
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadDashboardData() async {
    print('📊 Iniciando carga de datos del dashboard de productos...');

    if (mounted) setState(() => _isLoadingResumen = true);

    try {
      await Future.wait([_loadKPIs(), _loadChartsData(), _loadAlertsData()]);
    } finally {
      // `finally` y no el final del `try`: un fallo en cualquiera de las tres
      // cargas no puede dejar el resumen en esqueleto para siempre.
      if (mounted) setState(() => _isLoadingResumen = false);
    }

    print('✅ Datos del dashboard cargados completamente');
  }

  Future<void> _loadKPIs() async {
    try {
      setState(() => _isLoadingKPIs = true);
      print('🔄 Iniciando carga de KPIs...');

      final kpis = await ProductsAnalyticsService.getProductsKPIs();
      print('📊 KPIs obtenidos: $kpis');

      if (mounted) {
        setState(() {
          _kpis = kpis;
          _isLoadingKPIs = false;
        });
        print('✅ KPIs actualizados en UI');
      }
    } catch (e) {
      print('❌ Error cargando KPIs: $e');
      if (mounted) setState(() => _isLoadingKPIs = false);
    }
  }

  Future<void> _loadChartsData() async {
    setState(() => _isLoadingCharts = true);

    try {
      // Cargar cada dato de forma independiente para que un error no afecte a los demás
      final categoryFuture = ProductsAnalyticsService.getCategoryDistribution()
          .catchError((e) {
            print('❌ Error cargando distribución de categorías: $e');
            return <Map<String, dynamic>>[];
          });

      final trendsFuture = ProductsAnalyticsService.getStockTrends(
        days: 7,
      ).catchError((e) {
        print('❌ Error cargando tendencias de stock: $e');
        return <Map<String, dynamic>>[];
      });

      final abcFuture = ProductsAnalyticsService.getABCAnalysis().catchError((
        e,
      ) {
        print('❌ Error cargando análisis ABC: $e');
        return <String, dynamic>{};
      });

      final topProductsFuture =
          ProductsAnalyticsService.getTopPerformingProducts(
            limit: 10,
          ).catchError((e) {
            print('❌ Error cargando productos top: $e');
            return <Map<String, dynamic>>[];
          });

      final bcgFuture = ProductsAnalyticsService.getBCGAnalysis().catchError((
        e,
      ) {
        print('❌ Error cargando análisis BCG: $e');
        return <String, dynamic>{
          'productos': [],
          'resumen': {
            'total_productos': 0,
            'estrellas': 0,
            'vacas_lecheras': 0,
            'interrogantes': 0,
            'perros': 0,
          },
          'umbrales': {},
          'disponible': false,
        };
      });

      // Esperar a que todas terminen (incluso si algunas fallan)
      final results = await Future.wait([
        categoryFuture,
        trendsFuture,
        abcFuture,
        topProductsFuture,
        bcgFuture,
      ]);

      if (mounted) {
        setState(() {
          _categoryDistribution = results[0] as List<Map<String, dynamic>>;
          _stockTrends = results[1] as List<Map<String, dynamic>>;
          _abcAnalysis = results[2] as Map<String, dynamic>;
          _topProducts = results[3] as List<Map<String, dynamic>>;
          _bcgAnalysis = results[4] as Map<String, dynamic>;
          _isLoadingCharts = false;
        });
        print(
          '✅ Datos de gráficos cargados (algunos pueden tener valores por defecto)',
        );
      }
    } catch (e) {
      print('❌ Error crítico cargando datos de gráficos: $e');
      if (mounted) {
        setState(() {
          _isLoadingCharts = false;
          // Asegurar que todas las variables tengan valores por defecto
          _categoryDistribution =
              _categoryDistribution.isEmpty ? [] : _categoryDistribution;
          _stockTrends = _stockTrends.isEmpty ? [] : _stockTrends;
          _abcAnalysis = _abcAnalysis.isEmpty ? {} : _abcAnalysis;
          _topProducts = _topProducts.isEmpty ? [] : _topProducts;
          _bcgAnalysis =
              _bcgAnalysis.isEmpty
                  ? {
                    'productos': [],
                    'resumen': {},
                    'umbrales': {},
                    'disponible': false,
                  }
                  : _bcgAnalysis;
        });
      }
    }
  }

  Future<void> _loadAlertsData() async {
    try {
      setState(() => _isLoadingAlerts = true);
      final alerts = await ProductsAnalyticsService.getProductsAlerts();
      if (mounted) {
        setState(() {
          _alerts = alerts;
          _isLoadingAlerts = false;
        });
      }
    } catch (e) {
      print('❌ Error cargando alertas: $e');
      if (mounted) setState(() => _isLoadingAlerts = false);
    }
  }

  Future<void> _refreshData() async {
    await _loadDashboardData();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Dashboard actualizado'),
          backgroundColor: AppColors.success,
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
title: const Text(
          'Dashboard de Productos',
          style: TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w600,
            fontSize: 18,
          ),
        ),
        centerTitle: false,
        backgroundColor: AppColors.primary,
        elevation: 0,
        scrolledUnderElevation: 0,
        iconTheme: const IconThemeData(color: Colors.white),
        actions: [
          const EndDrawerButton(),
          IconButton(
            icon: const Icon(Icons.refresh, color: Colors.white),
            onPressed: _refreshData,
            tooltip: 'Actualizar datos',
          ),
          Builder(
            builder:
                (context) => IconButton(
                  icon: const Icon(Icons.menu, color: Colors.white),
                  onPressed: () => Scaffold.of(context).openEndDrawer(),
                  tooltip: 'Menú',
                ),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              _esAncho ? 24 : 16,
              16,
              _esAncho ? 24 : 16,
              0,
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1800),
                child: _buildPageHeader(),
              ),
            ),
          ),
          const SizedBox(height: 8),
          _buildTabs(),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                // `TabBarView` desmonta lo que sale de pantalla: sin el
                // keep-alive, volver a una pestaña ya visitada repetiría su
                // entrada como si fuera la primera vez.
                _MantenerPestanaViva(child: _buildResumenTab()),
                _MantenerPestanaViva(child: _buildBCGTab()),
                _MantenerPestanaViva(child: _buildAlertasTab()),
                _MantenerPestanaViva(child: _buildEstrategiaTab()),
              ],
            ),
          ),
        ],
      ),
      endDrawer: const AdminDrawer(),
      bottomNavigationBar: AdminBottomNavigation(
        currentRoute: '/products-dashboard',
        onTap: _onBottomNavTap,
      ),
    );
  }

  // ══════════════════════════════════════════════════════════════════════════
  // Rediseño web: cabecera, pestañas y las cuatro vistas
  // ══════════════════════════════════════════════════════════════════════════

  static const List<Color> _paletaCategorias = [
    Color(0xFF194B8C),
    Color(0xFF3B82F6),
    Color(0xFF60A5FA),
    Color(0xFF10B981),
    Color(0xFFF59E0B),
    Color(0xFF9CA3AF),
  ];

  /// Etiquetas de las cuatro pestañas, en el orden de `_tabController`.
  static const List<String> _pestanas = [
    'Resumen',
    'Análisis',
    'Alertas',
    'Estrategia',
  ];

  bool get _esAncho => MediaQuery.of(context).size.width >= 1200;

  String get _crumbActual {
    switch (_tabController.index) {
      case 0:
        return 'Resumen';
      case 1:
        return 'Análisis';
      case 2:
        return 'Alertas';
      default:
        return 'Estrategia';
    }
  }

  String get _tituloActual {
    switch (_tabController.index) {
      case 0:
        return 'Rendimiento de productos';
      case 1:
        return 'Análisis de portafolio';
      case 2:
        return 'Alertas de inventario';
      default:
        return 'Estrategia de producto';
    }
  }

  Widget _buildPageHeader() {
    return LayoutBuilder(
      builder: (context, constraints) {
        // En móvil el encabezado se queda solo con el título: sin migas ni
        // subtítulo, título más pequeño y todo en una sola fila. Gana altura
        // útil para las tarjetas y acciones.
        final compacto = constraints.maxWidth < 720;

        final titulo = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!compacto) ...[
              Text(
                'Productos / $_crumbActual',
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  letterSpacing: 0.2,
                  color: AppColors.textLight,
                ),
              ),
              const SizedBox(height: 4),
            ],
            Text(
              _tituloActual,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compacto ? 17 : (_esAncho ? 22 : 19),
                fontWeight: FontWeight.w600,
                letterSpacing: -0.4,
                color: AppColors.textPrimary,
              ),
            ),
            if (!compacto) ...[
              const SizedBox(height: 2),
              Text(
                _tabController.index == 2
                    ? '${_alerts.length} alertas detectadas en el catálogo'
                    : 'Catálogo de la tienda · actualizado con los últimos movimientos',
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ],
        );

        final acciones = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _iconAction(
              icon: Icons.refresh_rounded,
              tooltip: 'Actualizar datos',
              onPressed: _refreshData,
            ),
            if (_canCreateProduct) ...[
              SizedBox(width: compacto ? 8 : 10),
              if (compacto)
                SizedBox(
                  width: 36,
                  height: 36,
                  child: FilledButton(
                    onPressed: () => NavigationGuard.navigateWithPermission(
                      context,
                      '/add-product',
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      padding: EdgeInsets.zero,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(9),
                      ),
                    ),
                    child: const Icon(
                      Icons.add_rounded,
                      size: 18,
                      color: Colors.white,
                    ),
                  ),
                )
              else
                FilledButton.icon(
                  onPressed: () => NavigationGuard.navigateWithPermission(
                    context,
                    '/add-product',
                  ),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Nuevo producto'),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    textStyle: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(9),
                    ),
                  ),
                ),
            ],
          ],
        );

        return Row(
          children: [
            Expanded(child: titulo),
            SizedBox(width: compacto ? 8 : 16),
            acciones,
          ],
        );
      },
    );
  }

  Widget _iconAction({
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(9),
        child: InkWell(
          borderRadius: BorderRadius.circular(9),
          onTap: onPressed,
          child: Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: AppColors.border),
            ),
            child: Icon(icon, size: 18, color: AppColors.textSecondary),
          ),
        ),
      ),
    );
  }

  Widget _buildTabs() {
    // El indicador por defecto del `TabBar` se apaga (transparente) y cada
    // etiqueta lleva el suyo debajo: así el subrayado es un `AnimatedContainer`
    // que crece desde 0 en vez de saltar de una pastilla a otra.
    return Container(
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      child: TabBar(
        controller: _tabController,
        isScrollable: true,
        tabAlignment: TabAlignment.start,
        indicatorColor: Colors.transparent,
        labelColor: AppColors.primary,
        unselectedLabelColor: AppColors.textSecondary,
        labelStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        unselectedLabelStyle: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w500,
        ),
        tabs: [
          for (var i = 0; i < _pestanas.length; i++)
            _tabConIndicador(i, _pestanas[i]),
        ],
      ),
    );
  }

  Widget _tabConIndicador(int indice, String etiqueta) {
    final activa = _tabController.index == indice;
    return Tab(
      height: 52,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(etiqueta, maxLines: 1),
          const SizedBox(height: 8),
          // El `SizedBox` reserva el hueco y el subrayado crece por escala
          // anclada a la izquierda: animar `width` sería una propiedad de
          // layout y, aunque aquí no empujaría a las pestañas vecinas, obliga a
          // recalcular en cada frame.
          SizedBox(
            width: 22,
            height: 2,
            child: AnimatedOpacity(
              duration: MotionTokens.panel,
              curve: MotionCurves.enter,
              opacity: activa ? 1 : 0,
              child: AnimatedScale(
                duration: MotionTokens.panel,
                curve: MotionCurves.enter,
                alignment: Alignment.centerLeft,
                scale: activa ? 1 : 0.4,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: AppColors.primary,
                    borderRadius: BorderRadius.circular(1),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _tabScroll({required Widget child}) {
    final padding = _esAncho ? 24.0 : 16.0;
    return RefreshIndicator(
      onRefresh: _refreshData,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(padding, 16, padding, 24),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1800),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [child, const SizedBox(height: 72)],
            ),
          ),
        ),
      ),
    );
  }

  // ── Piezas compartidas ───────────────────────────────────────────────────

  Widget _panel({required Widget child, EdgeInsetsGeometry? padding}) {
    return Container(
      padding: padding ?? const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF1F2937).withOpacity(0.06),
            blurRadius: 3,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: child,
    );
  }

  Widget _hairline() => Container(height: 1, color: AppColors.border);

  Widget _panelHeader(String title, {String? subtitle, Widget? trailing}) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.2,
                  color: AppColors.textPrimary,
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (trailing != null) trailing,
      ],
    );
  }

  Widget _pill(String label, {required Color color, Color? background}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: background ?? color.withOpacity(0.10),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withOpacity(0.25)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }

  /// Estilo de la cifra grande de un KPI. Vive aquí y no en cada `_kpiCard`
  /// para que el `CountUp` pinte exactamente el mismo texto que el `Text`.
  static const TextStyle _estiloValorKpi = TextStyle(
    fontSize: 22,
    height: 1.15,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.5,
    color: AppColors.textPrimary,
    fontFeatures: [FontFeature.tabularFigures()],
  );

  Widget _kpiCard({
    required String label,
    required String value,
    required IconData icon,
    required Color accent,
    String? note,
    Color? noteColor,
    Widget? trailing,
    /// Valor numérico de la cifra. Si viene junto a [formatValue], la cifra se
    /// cuenta con `CountUp` en vez de pintarse de golpe.
    double? numericValue,
    String Function(double)? formatValue,
    int decimals = 0,
  }) {
    final cifra = numericValue != null && formatValue != null
        ? CountUp(
            value: numericValue,
            format: formatValue,
            style: _estiloValorKpi,
            decimals: decimals,
          )
        : Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: _estiloValorKpi,
          );

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF1F2937).withOpacity(0.06),
            blurRadius: 3,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(height: 2, color: accent),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        label.toUpperCase(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.6,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                    Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: accent.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Icon(icon, size: 15, color: accent),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _hairline(),
                const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Flexible(child: cifra),
                    if (trailing != null) ...[
                      const SizedBox(width: 8),
                      trailing,
                    ],
                  ],
                ),
                if (note != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    note,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      color: noteColor ?? AppColors.textLight,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _kpiGrid(List<Widget> cards) {
    // Un `Reveal` por tarjeta y **un** controlador para las cuatro: el
    // escalonado es una sola línea de tiempo, no cuatro tickers arrancando.
    final reveladas = <Widget>[
      for (var i = 0; i < cards.length; i++) Reveal(index: i, child: cards[i]),
    ];

    final rejilla = _esAncho
        ? Row(children: _spacedRow(reveladas, 16))
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: _spacedRow(reveladas.sublist(0, 2), 12)),
              const SizedBox(height: 12),
              Row(children: _spacedRow(reveladas.sublist(2), 12)),
            ],
          );

    return RevealGroup(count: cards.length, child: rejilla);
  }

  List<Widget> _spacedRow(List<Widget> children, double gap) {
    final result = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      result.add(Expanded(child: children[i]));
      if (i != children.length - 1) result.add(SizedBox(width: gap));
    }
    return result;
  }

  Widget _twoColumns({required Widget left, required Widget right}) {
    if (_esAncho) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(flex: 7, child: left),
          const SizedBox(width: 16),
          Expanded(flex: 5, child: right),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [left, const SizedBox(height: 16), right],
    );
  }

  Widget _emptyState(String mensaje) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Center(
        child: Text(
          mensaje,
          style: const TextStyle(fontSize: 12.5, color: AppColors.textLight),
        ),
      ),
    );
  }

  // ── 1. Resumen ───────────────────────────────────────────────────────────

  Widget _buildResumenTab() {
    // Mientras no haya ni un KPI cargado solo se pintan formas: un cero de
    // relleno se lee como una cifra medida y el admin no inventa datos.
    if (_isLoadingResumen && _kpis.isEmpty) return _buildResumenSkeleton();

    final total = _kpis['totalProductos'] ?? 0;
    final activos = _kpis['productosActivos'] ?? 0;
    final conStock = _kpis['productosConStock'] ?? 0;
    final pctConStock = (_kpis['porcentajeConStock'] as num?)?.toDouble() ?? 0;
    final valor = (_kpis['valorTotalInventario'] as num?)?.toDouble() ?? 0;
    final unidades = _kpis['stockTotalUnidades'] ?? 0;
    final sinMovimiento = _kpis['productosSinMovimiento'] ?? 0;
    final stockBajo = _kpis['productosStockBajo'] ?? 0;
    final sinStock = _kpis['productosSinStock'] ?? 0;

    final totalNum = (_kpis['totalProductos'] as num?)?.toDouble() ?? 0;
    final sinMovimientoNum =
        (_kpis['productosSinMovimiento'] as num?)?.toDouble() ?? 0;

    final cards = [
      _kpiCard(
        label: 'Total productos',
        value: '$total',
        numericValue: totalNum,
        formatValue: NumberFormatter.formatNumber,
        icon: Icons.inventory_2_outlined,
        accent: AppColors.primary,
        note: '$activos activos',
      ),
      _kpiCard(
        label: 'Con stock',
        value: '${pctConStock.toStringAsFixed(1)} %',
        numericValue: pctConStock,
        formatValue: (v) => '${v.toStringAsFixed(1)} %',
        decimals: 1,
        icon: Icons.check_circle_outline,
        accent: AppColors.success,
        note: '$conStock productos disponibles',
      ),
      _kpiCard(
        label: 'Valor del inventario',
        value: '${NumberFormatter.formatCurrency(valor)} CUP',
        numericValue: valor,
        formatValue: (v) => '${NumberFormatter.formatCurrency(v)} CUP',
        icon: Icons.savings_outlined,
        accent: AppColors.info,
        note: '$unidades unidades en total',
      ),
      _kpiCard(
        label: 'Sin movimiento',
        value: '$sinMovimiento',
        numericValue: sinMovimientoNum,
        formatValue: NumberFormatter.formatNumber,
        icon: Icons.hourglass_empty_rounded,
        accent: AppColors.warning,
        note: '$sinStock sin stock · $stockBajo bajo mínimo',
        noteColor: (sinStock > 0 || stockBajo > 0)
            ? AppColors.warning
            : AppColors.textLight,
      ),
    ];

    return _tabScroll(
      child: RevealGroup(
        count: 3,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Las acciones rápidas van arriba, en una sola fila, como antes.
            Reveal(index: 0, child: _buildQuickActions()),
            const SizedBox(height: 16),
            // La rejilla trae su propio `RevealGroup`: aquí entra como bloque,
            // no tarjeta a tarjeta, para no encadenar dos cascadas.
            _kpiGrid(cards),
            const SizedBox(height: 16),
            Reveal(
              index: 1,
              child: _twoColumns(
                left: _buildCategoryPanel(),
                right: _buildTopProductsPanel(),
              ),
            ),
            // El estudio de inversión se mantiene accesible, pero fuera de la
            // fila de acciones rápidas para que las cuatro quepan en móvil.
            if (_canViewGanancias) ...[
              const SizedBox(height: 8),
              Reveal(
                index: 2,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const ProductosConExistenciaScreen(),
                      ),
                    ),
                    icon: const Icon(Icons.savings_outlined, size: 16),
                    label: const Text('Estudio de inversión'),
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.primary,
                      minimumSize: const Size(0, 32),
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      textStyle: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Esqueleto del resumen: mismas piezas y misma altura que el contenido real
  /// (acciones, cuatro KPI, dos paneles) para que al llegar los datos nada
  /// salte de sitio; lo único que cambia es lo de dentro.
  Widget _buildResumenSkeleton() {
    Widget cajaKpi() => const SkeletonPanel(
      height: 132,
      padding: EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          SkeletonBox(width: 90, height: 10),
          SkeletonBox(width: 64, height: 22),
          SkeletonBox(width: 110, height: 10),
        ],
      ),
    );

    final acciones = <Widget>[
      for (var i = 0; i < 4; i++)
        const SkeletonPanel(
          height: 78,
          padding: EdgeInsets.all(12),
          child: Center(child: SkeletonBox(width: 28, height: 28)),
        ),
    ];

    return _tabScroll(
      child: SkeletonScope(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: _spacedRow(acciones, 8)),
            const SizedBox(height: 16),
            if (_esAncho)
              Row(
                children: _spacedRow([
                  cajaKpi(),
                  cajaKpi(),
                  cajaKpi(),
                  cajaKpi(),
                ], 16),
              )
            else ...[
              Row(children: _spacedRow([cajaKpi(), cajaKpi()], 12)),
              const SizedBox(height: 12),
              Row(children: _spacedRow([cajaKpi(), cajaKpi()], 12)),
            ],
            const SizedBox(height: 16),
            _twoColumns(
              left: const SkeletonPanel(height: 288),
              right: const SkeletonPanel(height: 288),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCategoryPanel() {
    final data = _categoryDistribution;
    final total = data.fold<double>(
      0,
      (sum, item) => sum + ((item['cantidad'] as num?)?.toDouble() ?? 0),
    );

    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _panelHeader(
            'Distribución por categoría',
            subtitle: '${data.length} categorías con producto',
          ),
          const SizedBox(height: 10),
          _hairline(),
          const SizedBox(height: 14),
          if (data.isEmpty)
            _emptyState('Sin categorías para mostrar')
          else
            Row(
              children: [
                SizedBox(
                  width: 156,
                  height: 156,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      // La dona se abre al entrar en vez de aparecer entera.
                      ChartReveal(
                        animate: false,
                        builder:
                            (context, t) => PieChart(
                              PieChartData(
                                sections: _pieSections(data, t),
                                borderData: FlBorderData(show: false),
                                sectionsSpace: 3,
                                centerSpaceRadius: 30,
                                startDegreeOffset: -90,
                              ),
                              // El tween implícito de `fl_chart` retrasaría
                              // cada frame 150 ms y el dibujo seguiría
                              // creciendo después de `t = 1`.
                              swapAnimationDuration: Duration.zero,
                            ),
                      ),
                      CountUp(
                        value: data.length.toDouble(),
                        format: (valor) => valor.round().toString(),
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children:
                        data.take(6).map((item) {
                          final cantidad =
                              (item['cantidad'] as num?)?.toDouble() ?? 0;
                          final pct = total <= 0 ? 0.0 : cantidad / total * 100;
                          final index = data.indexOf(item);
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              children: [
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    color: _paletaCategorias[index %
                                        _paletaCategorias.length],
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    item['categoria'] ?? 'Sin categoría',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                      color: AppColors.textSecondary,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  '${cantidad.toStringAsFixed(0)} prod.',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: AppColors.textLight,
                                    fontFeatures: [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 10),
                                SizedBox(
                                  width: 38,
                                  child: Text(
                                    '${pct.toStringAsFixed(0)} %',
                                    textAlign: TextAlign.right,
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.textPrimary,
                                      fontFeatures: [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        }).toList(),
                  ),
                ),
              ],
            ),
          const SizedBox(height: 10),
          _hairline(),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => Navigator.pushNamed(context, '/categories'),
              style: TextButton.styleFrom(
                foregroundColor: AppColors.primary,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              child: const Text('Ver todas las categorías'),
            ),
          ),
        ],
      ),
    );
  }

  List<PieChartSectionData> _pieSections(
    List<Map<String, dynamic>> data,
    double t,
  ) {
    return data.asMap().entries.map((entry) {
      final item = entry.value;
      final cantidad = (item['cantidad'] as num?)?.toDouble() ?? 0;
      final base = cantidad <= 0 ? 0.0001 : cantidad;
      return PieChartSectionData(
        color: _paletaCategorias[entry.key % _paletaCategorias.length],
        // `fl_chart` reparte los ángulos por proporción, así que multiplicar
        // todos los valores por `t` no mueve ni un grado: el suelo en `t = 0`
        // evita la suma cero y lo que abre la dona es el radio.
        value: base * (t <= 0 ? 0.0001 : t),
        radius: 46 * t,
        showTitle: false,
      );
    }).toList();
  }

  Widget _buildTopProductsPanel() {
    final productos = _topProducts.take(5).toList();

    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _panelHeader(
            'Mayor existencia',
            subtitle: 'Ordenado por stock actual, no por ventas',
          ),
          const SizedBox(height: 10),
          _hairline(),
          if (productos.isEmpty)
            _emptyState('Sin productos para mostrar')
          else ...[
            const SizedBox(height: 12),
            SizedBox(
              height: 124,
              child: ChartReveal(
                animate: false,
                builder:
                    (context, t) => BarChart(
                      _barrasTopProductos(productos, t),
                      // La entrada la lleva `ChartReveal`; el tween implícito
                      // de `fl_chart` retrasaría cada frame 150 ms y la barra
                      // seguiría creciendo después de `t = 1`.
                      swapAnimationDuration: Duration.zero,
                    ),
              ),
            ),
            const SizedBox(height: 4),
            ...productos.asMap().entries.map(
              (entry) => _filaTopProducto(
                entry.value,
                entry.key,
                esUltima: entry.key == productos.length - 1,
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Barras del top de productos. `toY` es el stock real multiplicado por
  /// `t`: las barras nacen en 0 y crecen hasta su altura definitiva.
  BarChartData _barrasTopProductos(
    List<Map<String, dynamic>> productos,
    double t,
  ) {
    var maximo = 0.0;
    for (final producto in productos) {
      final stock = (producto['stockActual'] as num?)?.toDouble() ?? 0;
      if (stock > maximo) maximo = stock;
    }
    // El techo sale de los valores reales, no de los ya escalados: si no, las
    // barras nacerían a su altura final.
    final techo = maximo <= 0 ? 1.0 : maximo * 1.15;

    return BarChartData(
      minY: 0,
      maxY: techo,
      alignment: BarChartAlignment.spaceAround,
      groupsSpace: 10,
      borderData: FlBorderData(show: false),
      gridData: FlGridData(
        horizontalInterval: techo / 4,
        drawVerticalLine: false,
        getDrawingHorizontalLine:
            (value) => const FlLine(color: AppColors.border, strokeWidth: 1),
      ),
      titlesData: FlTitlesData(
        topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        rightTitles: const AxisTitles(
          sideTitles: SideTitles(showTitles: false),
        ),
        leftTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        bottomTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 20,
            getTitlesWidget: (value, meta) {
              final indice = value.round();
              if (indice < 1 || indice > productos.length) {
                return const SizedBox.shrink();
              }
              return Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '$indice',
                  style: const TextStyle(
                    fontSize: 10.5,
                    color: AppColors.textLight,
                  ),
                ),
              );
            },
          ),
        ),
      ),
      barTouchData: BarTouchData(enabled: false),
      barGroups: [
        for (var i = 0; i < productos.length; i++)
          BarChartGroupData(
            x: i + 1,
            barRods: [
              BarChartRodData(
                toY: ((productos[i]['stockActual'] as num?)?.toDouble() ?? 0) * t,
                color: AppColors.primary,
                width: 16,
                borderRadius: BorderRadius.circular(3),
                backDrawRodData: BackgroundBarChartRodData(
                  show: true,
                  toY: techo,
                  color: AppColors.surfaceVariant,
                ),
              ),
            ],
          ),
      ],
    );
  }

  Widget _filaTopProducto(
    Map<String, dynamic> p,
    int indice, {
    required bool esUltima,
  }) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 9),
          child: Row(
            children: [
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: AppColors.primary.withOpacity(0.10),
                  borderRadius: BorderRadius.circular(7),
                ),
                child: Center(
                  child: Text(
                    '${indice + 1}',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: AppColors.primary,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p['denominacion'] ?? 'Producto',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    if ((p['categoria'] ?? '').toString().isNotEmpty)
                      Text(
                        p['categoria'].toString(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppColors.textLight,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${p['stockActual'] ?? 0} u.',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
        if (!esUltima)
          Container(height: 1, color: const Color(0xFFF3F4F6)),
      ],
    );
  }

  Widget _buildQuickActions() {
    final acciones = <Widget>[
      _quickAction(
        'Agregar',
        Icons.add_rounded,
        AppColors.primary,
        () => NavigationGuard.navigateWithPermission(context, '/add-product'),
      ),
      _quickAction(
        'Ver Todos',
        Icons.list_alt_rounded,
        const Color(0xFF4A90E2),
        () => NavigationGuard.navigateWithPermission(context, '/products'),
      ),
      _quickAction(
        'Alertas',
        Icons.warning_amber_rounded,
        AppColors.warning,
        () => _tabController.animateTo(2),
      ),
      _quickAction(
        'Reportes',
        Icons.bar_chart_rounded,
        AppColors.success,
        () => _tabController.animateTo(1),
      ),
    ];

    // Sin tarjeta contenedora: la fila respira sobre el fondo de la página y
    // las cuatro acciones caben en móvil sin scroll ni segunda línea.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Row(
          children: [
            Icon(Icons.bolt_rounded, size: 18, color: AppColors.primary),
            SizedBox(width: 6),
            Text(
              'Acciones Rápidas',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(children: _spacedRow(acciones, 8)),
      ],
    );
  }

  Widget _quickAction(
    String label,
    IconData icon,
    Color color,
    VoidCallback onTap,
  ) {
    // Mismo lenguaje que el resto de la vista: superficie blanca, borde
    // hairline, sombra mínima e icono en cuadro tintado. El color vive en el
    // icono, no en toda la tarjeta.
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF1F2937).withOpacity(0.06),
            blurRadius: 3,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Container(
            height: 78,
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: color.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Icon(icon, size: 15, color: color),
                ),
                const SizedBox(height: 6),
                Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    height: 1.15,
                    color: AppColors.textPrimary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── 2. Análisis ──────────────────────────────────────────────────────────

  Map<String, dynamic> get _bcgResumen =>
      (_bcgAnalysis['resumen'] as Map<String, dynamic>?) ?? const {};

  List<Map<String, dynamic>> get _bcgProductos =>
      ((_bcgAnalysis['productos'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();

  static const _minProductosBcg = 4;

  Map<String, dynamic> get _bcgUmbrales =>
      (_bcgAnalysis['umbrales'] as Map<String, dynamic>?) ?? const {};

  Widget _buildBCGTab() {
    if (_isLoadingCharts && _bcgAnalysis.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_bcgAnalysis['disponible'] == false) {
      return _tabScroll(
        child: _panel(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Column(
              children: [
                const Icon(
                  Icons.cloud_off_outlined,
                  color: AppColors.textSecondary,
                ),
                const SizedBox(height: 8),
                const Text(
                  'No se pudo cargar el análisis de portafolio.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.textSecondary),
                ),
                const SizedBox(height: 8),
                TextButton.icon(
                  onPressed: _isLoadingCharts ? null : _loadChartsData,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('Reintentar'),
                ),
              ],
            ),
          ),
        ),
      );
    }
    final estrellas = (_bcgResumen['estrellas'] as num?)?.toInt() ?? 0;
    final vacas = (_bcgResumen['vacas_lecheras'] as num?)?.toInt() ?? 0;
    final interrogantes = (_bcgResumen['interrogantes'] as num?)?.toInt() ?? 0;
    final perros = (_bcgResumen['perros'] as num?)?.toInt() ?? 0;
    final total =
        (_bcgResumen['total_productos'] as num?)?.toInt() ??
        (estrellas + vacas + interrogantes + perros);

    // Cada producto se compara con el promedio de la tienda: con pocos
    // productos ese promedio es casi el propio producto y la clasificación
    // sale arbitraria (1 SKU siempre es «Perro»).
    if (total < _minProductosBcg) {
      return _tabScroll(
        child: _panel(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 8),
            child: Column(
              children: [
                const Icon(
                  Icons.insights_outlined,
                  color: AppColors.textSecondary,
                ),
                const SizedBox(height: 8),
                const Text(
                  'Datos insuficientes para clasificar',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'La matriz necesita al menos $_minProductosBcg productos '
                  'con ventas completadas en los últimos 30 días '
                  '(hay $total).',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: AppColors.textSecondary),
                ),
              ],
            ),
          ),
        ),
      );
    }

    String pct(int value) =>
        total <= 0 ? '0 %' : '${(value / total * 100).toStringAsFixed(0)} %';

    final cards = [
      _kpiCard(
        label: 'Estrellas',
        value: '$estrellas',
        numericValue: estrellas.toDouble(),
        formatValue: NumberFormatter.formatNumber,
        icon: Icons.star_outline_rounded,
        accent: AppColors.success,
        note: 'Alto crecimiento · alta cuota',
        trailing: _pill(pct(estrellas), color: AppColors.success),
      ),
      _kpiCard(
        label: 'Vacas lecheras',
        value: '$vacas',
        numericValue: vacas.toDouble(),
        formatValue: NumberFormatter.formatNumber,
        icon: Icons.water_drop_outlined,
        accent: AppColors.primary,
        note: 'Bajo crecimiento · alta cuota',
        trailing: _pill(pct(vacas), color: AppColors.primary),
      ),
      _kpiCard(
        label: 'Interrogantes',
        value: '$interrogantes',
        numericValue: interrogantes.toDouble(),
        formatValue: NumberFormatter.formatNumber,
        icon: Icons.help_outline_rounded,
        accent: AppColors.warning,
        note: 'Alto crecimiento · baja cuota',
        trailing: _pill(pct(interrogantes), color: AppColors.warning),
      ),
      _kpiCard(
        label: 'Perros',
        value: '$perros',
        numericValue: perros.toDouble(),
        formatValue: NumberFormatter.formatNumber,
        icon: Icons.trending_down_rounded,
        accent: AppColors.error,
        note: 'Bajo crecimiento · baja cuota',
        trailing: _pill(pct(perros), color: AppColors.error),
      ),
    ];

    return _tabScroll(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _kpiGrid(cards),
          const SizedBox(height: 16),
          _twoColumns(
            left: _buildBcgMatrixPanel(),
            right: _buildBcgDiagnosisPanel(
              estrellas: estrellas,
              vacas: vacas,
              interrogantes: interrogantes,
              perros: perros,
              total: total,
            ),
          ),
          const SizedBox(height: 16),
          _buildBcgDetailTable(
            estrellas: estrellas,
            vacas: vacas,
            interrogantes: interrogantes,
            perros: perros,
            total: total,
          ),
        ],
      ),
    );
  }

  Widget _buildBcgMatrixPanel() {
    final productos = _bcgProductos;

    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _panelHeader(
            'Matriz BCG',
            subtitle:
                '${productos.isEmpty ? 0 : productos.length} SKU evaluados · crecimiento vs. cuota',
          ),
          const SizedBox(height: 10),
          _hairline(),
          const SizedBox(height: 14),
          SizedBox(
            height: 320,
            child: productos.isEmpty
                ? _emptyState('Sin datos BCG para el período')
                : _buildBcgMatrix(productos),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 16,
            runSpacing: 6,
            children: [
              _legendDot('Estrellas', AppColors.success),
              _legendDot('Vacas lecheras', AppColors.primary),
              _legendDot('Interrogantes', AppColors.warning),
              _legendDot('Perros', AppColors.error),
            ],
          ),
        ],
      ),
    );
  }

  Widget _legendDot(String label, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w500,
            color: AppColors.textSecondary,
          ),
        ),
      ],
    );
  }

  Color _colorClasificacion(String? clasificacion) {
    switch ((clasificacion ?? '').toLowerCase()) {
      case 'estrella':
        return AppColors.success;
      case 'vaca lechera':
        return AppColors.primary;
      case 'interrogante':
        return AppColors.warning;
      case 'perro':
        return AppColors.error;
      default:
        return AppColors.textLight;
    }
  }

  Widget _buildBcgMatrix(List<Map<String, dynamic>> productos) {
    const alto = 320.0;

    return LayoutBuilder(
      builder: (context, constraints) {
        final ancho = constraints.maxWidth;
        final umbralCuota =
            (_bcgUmbrales['umbral_cuota'] as num?)?.toDouble() ?? 50;
        final umbralCrec =
            (_bcgUmbrales['umbral_crecimiento'] as num?)?.toDouble() ?? 0;
        var minCrecimiento = umbralCrec;
        var maxCrecimiento = umbralCrec;
        for (final p in productos) {
          final crec = (p['tasa_crecimiento'] as num?)?.toDouble() ?? 0;
          if (crec > maxCrecimiento) maxCrecimiento = crec;
          if (crec < minCrecimiento) minCrecimiento = crec;
        }

        Widget fondo(Color color) => Container(color: color.withOpacity(0.05));

        // El escalonado va por **importancia** (mayor volumen de ventas
        // primero), no por el orden en que llegan los productos: la burbuja
        // que más pesa en el negocio es la que se ve entrar antes.
        final ordenEntrada = _ordenPorImportancia(productos);

        return Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned.fill(
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      children: [
                        Expanded(child: fondo(AppColors.success)),
                        Expanded(child: fondo(AppColors.primary)),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Column(
                      children: [
                        Expanded(child: fondo(AppColors.warning)),
                        Expanded(child: fondo(AppColors.error)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              left: ancho / 2 - 0.5,
              top: 0,
              bottom: 0,
              child: Container(width: 1, color: AppColors.border),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: alto / 2 - 0.5,
              child: Container(height: 1, color: AppColors.border),
            ),
            Positioned(
              left: 8,
              top: 8,
              child: _etiquetaCuadrante('Estrellas', AppColors.success),
            ),
            Positioned(
              right: 8,
              top: 8,
              child: _etiquetaCuadrante('Interrogantes', AppColors.warning),
            ),
            Positioned(
              left: 8,
              bottom: 8,
              child: _etiquetaCuadrante('Vacas lecheras', AppColors.primary),
            ),
            Positioned(
              right: 8,
              bottom: 8,
              child: _etiquetaCuadrante('Perros', AppColors.error),
            ),
            for (var i = 0; i < productos.length; i++)
              _burbuja(
                productos[i],
                ancho: ancho,
                alto: alto,
                umbralCuota: umbralCuota,
                umbralCrecimiento: umbralCrec,
                minCrecimiento: minCrecimiento,
                maxCrecimiento: maxCrecimiento,
                orden: ordenEntrada[i],
              ),
          ],
        );
      },
    );
  }

  Widget _etiquetaCuadrante(String label, Color color) {
    return Text(
      label,
      style: TextStyle(
        fontSize: 10.5,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.3,
        color: color.withOpacity(0.85),
      ),
    );
  }

  /// Orden de entrada de cada burbuja (0 = la primera) por **importancia**:
  /// mayor volumen de ventas del período. `List.sort` no es estable, así que
  /// se ordenan índices y se rellena la posición de cada producto original.
  List<int> _ordenPorImportancia(List<Map<String, dynamic>> productos) {
    final indices = List<int>.generate(productos.length, (i) => i);
    indices.sort((a, b) {
      final volumenB = _volumenBcg(productos[b]);
      final volumenA = _volumenBcg(productos[a]);
      return volumenB.compareTo(volumenA);
    });
    final orden = List<int>.filled(productos.length, 0);
    for (var posicion = 0; posicion < indices.length; posicion++) {
      orden[indices[posicion]] = posicion;
    }
    return orden;
  }

  /// Volumen de ventas del producto en CUP: la medida de importancia de la
  /// matriz. Los umbrales son de respaldo, no equivalencias: `valor_ventas` es
  /// lo que devuelve `get_bcg_productos_sin_log`.
  double _volumenBcg(Map<String, dynamic> producto) {
    return (producto['valor_ventas'] as num?)?.toDouble() ??
        (producto['tamanio_relativo'] as num?)?.toDouble() ??
        (producto['cuota_mercado'] as num?)?.toDouble() ??
        0;
  }

  Widget _burbuja(
    Map<String, dynamic> producto, {
    required double ancho,
    required double alto,
    required double umbralCuota,
    required double umbralCrecimiento,
    required double minCrecimiento,
    required double maxCrecimiento,
    required int orden,
  }) {
    final cuota = ((producto['cuota_mercado'] as num?)?.toDouble() ?? 0).clamp(
      0.0,
      100.0,
    );
    final crecimiento =
        (producto['tasa_crecimiento'] as num?)?.toDouble() ?? 0;
    final tamano = 18.0 + 16.0 * (cuota / 100);
    final color = _colorClasificacion(
      producto['clasificacion_tradicional']?.toString(),
    );

    // Cuota alta a la izquierda, crecimiento alto arriba (convención BCG).
    // Las líneas centrales son los umbrales del servidor (promedios de la
    // tienda) y "alto" es estrictamente mayor que el umbral, igual que en
    // `get_bcg_productos_sin_log`: así la burbuja cae en el cuadrante de su
    // clasificación. La posición **no se anima**: lo que entra es el `scale`
    // y la opacidad de dentro.
    final fCuota = _fraccionEje(cuota, umbralCuota, 0, 100);
    final fCrec = _fraccionEje(
      crecimiento,
      umbralCrecimiento,
      minCrecimiento,
      maxCrecimiento,
    );
    final x = (1 - fCuota) * ancho - tamano / 2;
    final y = (1 - fCrec) * alto - tamano / 2;

    return Positioned(
      left: x.clamp(0.0, ancho - tamano),
      top: y.clamp(0.0, alto - tamano),
      child: _BurbujaBcg(
        orden: orden,
        child: Tooltip(
          message:
              '${producto['denominacion'] ?? 'Producto'}\n'
              '${producto['clasificacion_tradicional'] ?? ''} · '
              'Cuota ${cuota.toStringAsFixed(1)} % '
              '(prom. ${umbralCuota.toStringAsFixed(1)} %) · '
              'Crecimiento ${crecimiento.toStringAsFixed(0)} % '
              '(prom. ${umbralCrecimiento.toStringAsFixed(0)} %)',
          child: Container(
            width: tamano,
            height: tamano,
            decoration: BoxDecoration(
              color: color.withOpacity(0.55),
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 1.5),
            ),
          ),
        ),
      ),
    );
  }

  /// Posición 0–1 en un eje donde el umbral queda en 0,5. Por encima del
  /// umbral (estricto) ocupa la mitad alta; igual o por debajo, la baja. El
  /// mínimo de 0,08 evita que un punto quede pegado a la línea divisoria.
  double _fraccionEje(double valor, double umbral, double min, double max) {
    if (valor > umbral) {
      final rango = max - umbral;
      final f = rango <= 0 ? 1.0 : ((valor - umbral) / rango).clamp(0.0, 1.0);
      return 0.5 + 0.5 * (f < 0.08 ? 0.08 : f);
    }
    final rango = umbral - min;
    final f = rango <= 0 ? 1.0 : ((umbral - valor) / rango).clamp(0.0, 1.0);
    return 0.5 - 0.5 * (f < 0.08 ? 0.08 : f);
  }

  Widget _buildBcgDiagnosisPanel({
    required int estrellas,
    required int vacas,
    required int interrogantes,
    required int perros,
    required int total,
  }) {
    String pct(int value) =>
        total <= 0 ? '0 %' : '${(value / total * 100).toStringAsFixed(0)} %';

    final items = [
      (
        AppColors.success,
        'El ${pct(estrellas)} del catálogo son Estrellas ($estrellas SKU): sostener su disponibilidad y defender el margen.',
      ),
      (
        AppColors.primary,
        'Las Vacas lecheras (${pct(vacas)}, $vacas SKU) sostienen la caja; priorizar su reposición y negociar costo.',
      ),
      (
        AppColors.warning,
        'Interrogantes (${pct(interrogantes)}, $interrogantes SKU): revisar precio y rotación antes del próximo ciclo de compras.',
      ),
      (
        AppColors.error,
        'Perros (${pct(perros)}, $perros SKU): evaluar descontinuación o liquidación para liberar capital.',
      ),
    ];

    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _panelHeader(
            'Diagnóstico del portafolio',
            subtitle: 'Lectura automática de los cuadrantes',
          ),
          const SizedBox(height: 10),
          _hairline(),
          const SizedBox(height: 12),
          ...items.map(
            (item) => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: item.$1,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      item.$2,
                      style: const TextStyle(
                        fontSize: 12,
                        height: 1.45,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 4),
          _hairline(),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => _tabController.animateTo(3),
              style: TextButton.styleFrom(
                foregroundColor: AppColors.primary,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              child: const Text('Ver recomendaciones'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBcgDetailTable({
    required int estrellas,
    required int vacas,
    required int interrogantes,
    required int perros,
    required int total,
  }) {
    String pct(int value) =>
        total <= 0 ? '0 %' : '${(value / total * 100).toStringAsFixed(0)} %';

    final filas = [
      ('Estrellas', estrellas, AppColors.success, 'Impulsar'),
      ('Vacas lecheras', vacas, AppColors.primary, 'Proteger'),
      ('Interrogantes', interrogantes, AppColors.warning, 'Revisar'),
      ('Perros', perros, AppColors.error, 'Descontinuar'),
    ];

    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _panelHeader(
            'Detalle por cuadrante',
            subtitle: 'Distribución del catálogo y acción sugerida',
          ),
          const SizedBox(height: 10),
          _hairline(),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(flex: 4, child: _th('Cuadrante')),
              Expanded(flex: 2, child: _th('Productos', right: true)),
              Expanded(flex: 2, child: _th('% catálogo', right: true)),
              Expanded(flex: 3, child: _th('Acción sugerida', right: true)),
            ],
          ),
          _hairline(),
          ...filas.map(
            (fila) => Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 4,
                        child: Row(
                          children: [
                            Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                color: fila.$3,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              fila.$1,
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                                color: AppColors.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        flex: 2,
                        child: Text(
                          '${fila.$2}',
                          textAlign: TextAlign.right,
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textPrimary,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      Expanded(
                        flex: 2,
                        child: Text(
                          pct(fila.$2),
                          textAlign: TextAlign.right,
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: AppColors.textSecondary,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      Expanded(
                        flex: 3,
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: _pill(fila.$4, color: fila.$3),
                        ),
                      ),
                    ],
                  ),
                ),
                if (fila != filas.last)
                  Container(height: 1, color: const Color(0xFFF3F4F6)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _th(String label, {bool right = false}) {
    return Text(
      label.toUpperCase(),
      textAlign: right ? TextAlign.right : TextAlign.left,
      style: const TextStyle(
        fontSize: 10,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.5,
        color: AppColors.textSecondary,
      ),
    );
  }

  // ── 3. Alertas ───────────────────────────────────────────────────────────

  Widget _buildAlertasTab() {
    final sinStock = _alerts
        .where((a) => a['tipoAlerta'] == 'sin_stock')
        .length;
    final stockBajo = _alerts
        .where((a) => a['tipoAlerta'] == 'stock_bajo')
        .length;
    final sinMovimiento = _kpis['productosSinMovimiento'] ?? 0;
    final sinMovimientoNum =
        (_kpis['productosSinMovimiento'] as num?)?.toDouble() ?? 0;

    final cards = [
      _kpiCard(
        label: 'Sin stock',
        value: '$sinStock',
        numericValue: sinStock.toDouble(),
        formatValue: NumberFormatter.formatNumber,
        icon: Icons.remove_shopping_cart_outlined,
        accent: AppColors.error,
        note: 'Rotura total',
      ),
      _kpiCard(
        label: 'Stock bajo',
        value: '$stockBajo',
        numericValue: stockBajo.toDouble(),
        formatValue: NumberFormatter.formatNumber,
        icon: Icons.warning_amber_rounded,
        accent: AppColors.warning,
        note: 'Bajo el mínimo',
      ),
      _kpiCard(
        label: 'Sin movimiento',
        value: '$sinMovimiento',
        numericValue: sinMovimientoNum,
        formatValue: NumberFormatter.formatNumber,
        icon: Icons.hourglass_empty_rounded,
        accent: AppColors.textSecondary,
        note: 'Sin ventas recientes',
      ),
      _kpiCard(
        label: 'Total alertas',
        value: '${_alerts.length}',
        numericValue: _alerts.length.toDouble(),
        formatValue: NumberFormatter.formatNumber,
        icon: Icons.notifications_none_rounded,
        accent: AppColors.info,
        note: 'Detectadas automáticamente',
      ),
    ];

    return _tabScroll(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _kpiGrid(cards),
          const SizedBox(height: 16),
          _buildAlertsFilters(),
          const SizedBox(height: 12),
          _twoColumns(
            left: _buildAlertsTable(),
            right: _buildAlertsSeverityPanel(sinStock, stockBajo),
          ),
        ],
      ),
    );
  }

  Widget _buildAlertsFilters() {
    final filtros = [
      ('todas', 'Todas', _alerts.length, AppColors.primary),
      (
        'criticas',
        'Críticas',
        _alerts.where((a) => a['tipoAlerta'] == 'sin_stock').length,
        AppColors.error,
      ),
      (
        'advertencias',
        'Advertencias',
        _alerts.where((a) => a['tipoAlerta'] == 'stock_bajo').length,
        AppColors.warning,
      ),
    ];

    return _panel(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              onChanged: (value) => setState(() => _alertQuery = value),
              style: const TextStyle(fontSize: 12.5),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Buscar producto o SKU…',
                hintStyle: const TextStyle(
                  fontSize: 12.5,
                  color: AppColors.textLight,
                ),
                prefixIcon: const Icon(
                  Icons.search_rounded,
                  size: 18,
                  color: AppColors.textLight,
                ),
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: const BorderSide(color: AppColors.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: const BorderSide(color: AppColors.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: const BorderSide(color: AppColors.primary),
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Wrap(
            spacing: 6,
            children: filtros.map((filtro) {
              final activo = _alertFilter == filtro.$1;
              return ChoiceChip(
                label: Text('${filtro.$2} (${filtro.$3})'),
                selected: activo,
                onSelected: (_) => setState(() => _alertFilter = filtro.$1),
                labelStyle: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: activo ? filtro.$4 : AppColors.textSecondary,
                ),
                backgroundColor: Colors.white,
                selectedColor: filtro.$4.withOpacity(0.12),
                side: BorderSide(
                  color: activo ? filtro.$4.withOpacity(0.4) : AppColors.border,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                showCheckmark: false,
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  List<Map<String, dynamic>> get _alertasFiltradas {
    return _alerts.where((alerta) {
      final prioridad = alerta['tipoAlerta']?.toString() ?? '';
      final coincideFiltro = switch (_alertFilter) {
        'criticas' => prioridad == 'sin_stock',
        'advertencias' => prioridad == 'stock_bajo',
        _ => true,
      };
      if (!coincideFiltro) return false;

      final query = _alertQuery.trim().toLowerCase();
      if (query.isEmpty) return true;
      final nombre = (alerta['denominacion'] ?? '').toString().toLowerCase();
      final sku = (alerta['sku'] ?? '').toString().toLowerCase();
      return nombre.contains(query) || sku.contains(query);
    }).toList();
  }

  /// Filas que la tabla de alertas pinta como máximo.
  static const int _filasAlertaVisibles = 12;

  /// Filas que entran escalonadas. El resto se ve desde el primer frame: una
  /// cascada de doce filas se siente como una pausa, no como un acabado.
  static const int _filasEscalonadasAlerta = 8;

  Widget _buildAlertsTable() {
    final alertas = _alertasFiltradas;
    final visibles = alertas.length < _filasAlertaVisibles
        ? alertas.length
        : _filasAlertaVisibles;

    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _panelHeader(
            'Alertas activas',
            subtitle: '${alertas.length} resultados con los filtros actuales',
          ),
          const SizedBox(height: 10),
          _hairline(),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(flex: 3, child: _th('Severidad')),
              Expanded(flex: 5, child: _th('Producto')),
              Expanded(flex: 2, child: _th('Ahora', right: true)),
              Expanded(flex: 2, child: _th('Mínimo', right: true)),
              Expanded(flex: 2, child: _th('Acción', right: true)),
            ],
          ),
          _hairline(),
          if (alertas.isEmpty)
            _emptyState('No hay alertas que coincidan con el filtro')
          else
            RevealGroup(
              count: _filasEscalonadasAlerta,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < visibles; i++)
                    _filaAlerta(
                      alertas[i],
                      indice: i,
                      esUltima: i == visibles - 1,
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// Una fila de la tabla de alertas. Solo las primeras
  /// `_filasEscalonadasAlerta` entran con `Reveal`; el resto se pinta desde el
  /// primer frame.
  Widget _filaAlerta(
    Map<String, dynamic> alerta, {
    required int indice,
    required bool esUltima,
  }) {
    final esCritica = alerta['tipoAlerta'] == 'sin_stock';
    final color = esCritica ? AppColors.error : AppColors.warning;
    final fila = Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 9),
          child: Row(
            children: [
              Expanded(
                flex: 3,
                child: Row(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: _pill(
                        esCritica ? 'Crítica' : 'Advertencia',
                        color: color,
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                flex: 5,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      alerta['denominacion'] ?? 'Producto',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    Text(
                      alerta['sku']?.toString() ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 10.5,
                        color: AppColors.textLight,
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                flex: 2,
                child: Text(
                  '${alerta['stockActual'] ?? 0}',
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: color,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              Expanded(
                flex: 2,
                child: Text(
                  '${alerta['stockMinimo'] ?? 0}',
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppColors.textSecondary,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              Expanded(
                flex: 2,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () => NavigationGuard.navigateWithPermission(
                      context,
                      '/products',
                    ),
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.primary,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      minimumSize: const Size(0, 26),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      textStyle: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    child: const Text('Ver'),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (!esUltima)
          Container(height: 1, color: const Color(0xFFF3F4F6)),
      ],
    );

    if (indice < _filasEscalonadasAlerta) {
      return Reveal(index: indice, child: fila);
    }
    return fila;
  }

  Widget _buildAlertsSeverityPanel(int sinStock, int stockBajo) {
    final info =
        _alerts.length - sinStock - stockBajo; // informativas/no clasificadas
    final total = _alerts.isEmpty ? 1 : _alerts.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _panelHeader('Resumen de severidad', subtitle: 'Por tipo de alerta'),
              const SizedBox(height: 10),
              _hairline(),
              const SizedBox(height: 14),
              // La barra crece desde 0; el `Transform` escala el eje X, no el
              // ancho, así que no hay layout por frame.
              ChartReveal(
                animate: false,
                builder:
                    (context, t) => Transform.scale(
                      scaleX: t,
                      alignment: Alignment.centerLeft,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: Row(
                          children: [
                            Expanded(
                              flex: sinStock == 0 ? 1 : sinStock,
                              child: Container(
                                height: 8,
                                color: AppColors.error,
                              ),
                            ),
                            Expanded(
                              flex: stockBajo == 0 ? 1 : stockBajo,
                              child: Container(
                                height: 8,
                                color: AppColors.warning,
                              ),
                            ),
                            Expanded(
                              flex: info <= 0 ? 1 : info,
                              child: Container(
                                height: 8,
                                color: AppColors.textLight.withOpacity(0.5),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
              ),
              const SizedBox(height: 14),
              _severidadFila('Críticas', sinStock, AppColors.error, total),
              _severidadFila('Advertencias', stockBajo, AppColors.warning, total),
              _severidadFila('Otras', info, AppColors.textSecondary, total),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Acciones recomendadas',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 10),
              _outlineAction(
                'Ver productos sin stock',
                () => _tabController.animateTo(0),
              ),
              const SizedBox(height: 8),
              _outlineAction(
                'Ir a la lista de productos',
                () => NavigationGuard.navigateWithPermission(context, '/products'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _severidadFila(String label, int valor, Color color, int total) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
          ),
          Text(
            '$valor',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: 6),
          Text(
            '${(valor / total * 100).toStringAsFixed(0)} %',
            style: const TextStyle(
              fontSize: 11,
              color: AppColors.textLight,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  Widget _outlineAction(String label, VoidCallback onTap) {
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton(
        onPressed: onTap,
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.textPrimary,
          backgroundColor: Colors.white,
          side: const BorderSide(color: AppColors.border),
          minimumSize: const Size(0, 36),
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          textStyle: const TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(9),
          ),
        ),
        child: Text(label),
      ),
    );
  }

  // ── 4. Estrategia ────────────────────────────────────────────────────────

  Widget _buildEstrategiaTab() {
    final tieneInsights =
        _strategicResult != null && _strategicResult!.insights.isNotEmpty;

    return _tabScroll(
      child: RevealGroup(
        count: tieneInsights ? 3 : 2,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Reveal(index: 0, child: _buildAiSummaryCard()),
            if (tieneInsights) ...[
              const SizedBox(height: 16),
              Reveal(index: 1, child: _buildInsightsCards()),
            ],
            const SizedBox(height: 16),
            Reveal(
              index: tieneInsights ? 2 : 1,
              child: _buildRecommendationsSection(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAiSummaryCard() {
    final result = _strategicResult;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            AppColors.primary.withOpacity(0.08),
            AppColors.primary.withOpacity(0.02),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.primary.withOpacity(0.20)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: AppColors.primary.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(
                  Icons.auto_awesome,
                  size: 17,
                  color: AppColors.primary,
                ),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  'Resumen ejecutivo',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              _pill('Generado por IA', color: AppColors.primary),
              IconButton(
                tooltip: 'Regenerar análisis',
                icon: const Icon(Icons.refresh_rounded, size: 18),
                color: AppColors.primary,
                onPressed: _isLoadingStrategicAi
                    ? null
                    : () => _runStrategicAnalysis(force: true),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_isLoadingStrategicAi)
            Row(
              children: [
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppColors.primary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'La IA está analizando tu inventario, ventas y alertas…',
                    style: TextStyle(fontSize: 13, color: Colors.grey[700]),
                  ),
                ),
              ],
            )
          else if (_strategicAiError != null)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.error_outline, color: AppColors.error, size: 18),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'No se pudo generar el análisis',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: AppColors.error,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  _strategicAiError!,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('Reintentar'),
                    onPressed: () => _runStrategicAnalysis(force: true),
                  ),
                ),
              ],
            )
          else if (result != null && result.resumenEjecutivo.isNotEmpty)
            Text(
              result.resumenEjecutivo,
              style: const TextStyle(
                fontSize: 13.5,
                height: 1.5,
                color: AppColors.textPrimary,
              ),
            )
          else
            Text(
              'Genera el análisis para obtener un resumen ejecutivo del catálogo.',
              style: TextStyle(fontSize: 13, color: Colors.grey[700]),
            ),
        ],
      ),
    );
  }

  Widget _buildInsightsCards() {
    final insights = _strategicResult!.insights.take(3).toList();
    final colores = [
      AppColors.error,
      AppColors.warning,
      AppColors.success,
    ];

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: _spacedRow(
        insights.asMap().entries.map((entry) {
          final color = colores[entry.key % colores.length];
          return _panel(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    color: color.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Icon(Icons.insights_rounded, size: 14, color: color),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'INSIGHT ${entry.key + 1}',
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.5,
                          color: AppColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        entry.value,
                        style: const TextStyle(
                          fontSize: 12,
                          height: 1.4,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }).toList(),
        12,
      ),
    );
  }

  Widget _buildRecommendationsSection() {
    return _twoColumns(
      left: _buildRecommendationsList(),
      right: _buildStrategicSidebar(),
    );
  }

  Widget _buildRecommendationsList() {
    final recomendaciones = _strategicResult?.recomendaciones ?? const [];

    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _panelHeader(
            'Recomendaciones',
            subtitle: recomendaciones.isEmpty
                ? 'Sin recomendaciones todavía'
                : '${recomendaciones.length} acciones detectadas por el modelo',
          ),
          const SizedBox(height: 10),
          _hairline(),
          if (recomendaciones.isEmpty)
            _emptyState(
              'Genera el análisis de IA para ver recomendaciones accionables',
            )
          else
            ...recomendaciones.asMap().entries.map((entry) {
              final rec = entry.value;
              final color = switch (rec.prioridad) {
                'alta' => AppColors.error,
                'media' => AppColors.warning,
                _ => AppColors.textSecondary,
              };
              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: 30,
                          height: 30,
                          decoration: BoxDecoration(
                            color: color.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(
                            Icons.lightbulb_outline_rounded,
                            size: 16,
                            color: color,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                rec.titulo,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                rec.descripcion,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  height: 1.4,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                children: [
                                  _pill(
                                    'Prioridad ${rec.prioridad}',
                                    color: color,
                                  ),
                                  _pill('Impacto ${rec.impacto}',
                                      color: AppColors.info),
                                  if (rec.categoria.isNotEmpty)
                                    _pill(rec.categoria,
                                        color: AppColors.textSecondary),
                                ],
                              ),
                              if (rec.acciones.isNotEmpty) ...[
                                const SizedBox(height: 6),
                                ...rec.acciones.take(2).map(
                                  (accion) => Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        const Text(
                                          '· ',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: AppColors.textLight,
                                          ),
                                        ),
                                        Expanded(
                                          child: Text(
                                            accion,
                                            style: const TextStyle(
                                              fontSize: 11.5,
                                              color: AppColors.textSecondary,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (entry.key != recomendaciones.length - 1)
                    Container(height: 1, color: const Color(0xFFF3F4F6)),
                ],
              );
            }),
        ],
      ),
    );
  }

  Widget _buildStrategicSidebar() {
    final generado = _strategicResult?.generatedAt;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Acciones estratégicas',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 10),
              _outlineAction(
                'Ver productos del catálogo',
                () => NavigationGuard.navigateWithPermission(context, '/products'),
              ),
              const SizedBox(height: 8),
              _outlineAction('Revisar alertas', () => _tabController.animateTo(2)),
              const SizedBox(height: 8),
              _outlineAction(
                'Ver inventario',
                () => NavigationGuard.navigateWithPermission(context, '/inventory'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _panel(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              const Icon(
                Icons.history_rounded,
                size: 16,
                color: AppColors.textLight,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  generado == null
                      ? 'Análisis sin generar'
                      : 'Generado ${_formatFecha(generado)}',
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
              TextButton(
                onPressed: _isLoadingStrategicAi
                    ? null
                    : () => _runStrategicAnalysis(force: true),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.primary,
                  minimumSize: const Size(0, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                child: const Text('Regenerar'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _formatFecha(DateTime fecha) {
    final local = fecha.toLocal();
    String dos(int value) => value.toString().padLeft(2, '0');
    return '${dos(local.day)}/${dos(local.month)} ${dos(local.hour)}:${dos(local.minute)}';
  }

  void _onBottomNavTap(int index) {
    // El AdminBottomNavigation ya maneja la navegación automáticamente
    // Esta función se mantiene por compatibilidad pero no es necesaria
    // ya que AdminBottomNavigation usa _handleTap internamente
  }
}

/// Burbuja de la matriz BCG: entra con `scale` de 0.9 a 1 y un fade, con un
/// retardo que depende de su **importancia** (0 = mayor volumen de ventas).
///
/// La posición la fija el `Positioned` de fuera y no se anima nunca: animar
/// `left`/`top` movería la burbuja de su cuadrante y recalcularía el layout en
/// cada frame, además de solaparse con las vecinas a mitad de vuelo.
class _BurbujaBcg extends StatefulWidget {
  const _BurbujaBcg({required this.orden, required this.child});

  /// 0 = la primera en entrar.
  final int orden;

  final Widget child;

  @override
  State<_BurbujaBcg> createState() => _BurbujaBcgState();
}

class _BurbujaBcgState extends State<_BurbujaBcg> {
  Timer? _temporizador;
  bool _visible = false;
  bool _arrancado = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // `MediaQuery` no se puede leer en `initState`; aquí sigue siendo antes del
    // primer build, así que con movimiento reducido el primer frame ya está en
    // su estado final.
    if (_arrancado) return;
    _arrancado = true;

    if (prefersReducedMotion(context)) {
      _visible = true;
      return;
    }

    // El retardo se acumula por importancia pero con el tope del kit: una
    // matriz de cuarenta SKU no puede esperar cuarenta escalones.
    final cascada = MotionTokens.stagger * widget.orden;
    final retardo = cascada > MotionTokens.staggerCap
        ? MotionTokens.staggerCap
        : cascada;
    _temporizador = Timer(retardo, () {
      if (mounted) setState(() => _visible = true);
    });
  }

  @override
  void dispose() {
    _temporizador?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (prefersReducedMotion(context)) return widget.child;

    return AnimatedOpacity(
      opacity: _visible ? 1 : 0,
      duration: MotionTokens.panel,
      curve: MotionCurves.enter,
      child: AnimatedScale(
        scale: _visible ? 1 : 0.9,
        duration: MotionTokens.panel,
        curve: MotionCurves.enter,
        child: widget.child,
      ),
    );
  }
}

/// Mantiene viva una pestaña ya visitada.
///
/// `TabBarView` vive sobre un `PageView`: lo que sale de pantalla se desmonta y
/// al volver a la pestaña su `RevealGroup` arrancaría de cero. Con el keep-alive
/// la entrada ocurre una sola vez por pestaña, que es lo que pide el plan.
class _MantenerPestanaViva extends StatefulWidget {
  const _MantenerPestanaViva({required this.child});

  final Widget child;

  @override
  State<_MantenerPestanaViva> createState() => _MantenerPestanaVivaState();
}

class _MantenerPestanaVivaState extends State<_MantenerPestanaViva>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
