import 'package:flutter/material.dart';

import '../config/app_colors.dart';
import '../models/analytics/inventory_metrics.dart';
import '../models/analytics/product_rotation.dart';
import '../services/analytics_service.dart';
import '../services/dashboard_service.dart';
import '../services/permissions_service.dart';
import '../services/sales_service.dart';
import '../utils/number_formatter.dart';
import '../widgets/motion/motion.dart';
import 'analytics/rotation_detail_screen.dart';
import 'productos_con_existencia_screen.dart';
import 'analytics/stock_alerts_detail_screen.dart';
import 'analytics/stock_health_detail_screen.dart';
import 'caducidades_screen.dart';

/// Resumen de inventario.
///
/// Es el mismo widget en móvil y en web (`InventoryWebScreen`), así que los
/// valores y el diseño no divergen entre plataformas. El layout se adapta:
/// 2 columnas de KPI en móvil y 4 + rail lateral en escritorio.
class InventoryDashboard extends StatefulWidget {
  const InventoryDashboard({
    super.key,
    this.onQuickAction,
    this.showHeader = true,
  });

  /// Acciones rápidas (recepción, transferencia, ajuste, extracción). Las
  /// resuelve el host porque depende de permisos y de recargar la pestaña de
  /// movimientos.
  final void Function(String action)? onQuickAction;

  /// En la vista web la cabecera la pinta `InventoryWebScreen`; aquí se omite
  /// para no duplicar "Resumen de inventario".
  final bool showHeader;

  @override
  State<InventoryDashboard> createState() => _InventoryDashboardState();
}

class _InventoryDashboardState extends State<InventoryDashboard> {
  Map<String, dynamic>? _dashboardData;
  bool _isLoading = true;
  String _errorMessage = '';

  bool _isLoadingSalesMetrics = true;
  double _ventasDelMes = 0;
  double _ventasDelMesUsd = 0;
  double _gananciaDelMes = 0;
  double _gananciaDelMesUsd = 0;
  double _costoDelMes = 0;
  double _costoDelMesUsd = 0;
  bool _canViewGanancias = false;

  /// Productos más vendidos del mes, calculados con las ventas reales (no con
  /// el listado de "más movimiento" del RPC, que ordenaba por stock actual).
  List<_Vendido> _topVendidos = [];

  /// Resumen de rotación (30 días) para la tarjeta del Resumen. Si la RPC
  /// falla queda en null y la tarjeta lo dice, sin inventar cifras.
  RotationReport? _rotationSummary;
  bool _isLoadingRotation = true;

  @override
  void initState() {
    super.initState();
    _loadDashboard();
    _loadProfitPermission();
    _loadMonthlySalesMetrics();
    _loadRotationSummary();
  }

  // ── Carga ───────────────────────────────────────────────────────────────

  Future<void> _loadProfitPermission() async {
    final allowed = await PermissionsService().canViewGanancias();
    if (!mounted) return;
    setState(() => _canViewGanancias = allowed);
  }

  Future<void> _loadDashboard() async {
    setState(() {
      _isLoading = true;
      _errorMessage = '';
    });
    try {
      final data = await DashboardService.getCompleteStoreAnalysis(
        periodo: 'mes',
      );
      if (!mounted) return;
      setState(() {
        _dashboardData = data;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'Error al cargar el resumen: $e';
      });
    }
  }

  Future<void> _loadMonthlySalesMetrics() async {
    if (mounted) setState(() => _isLoadingSalesMetrics = true);
    try {
      final now = DateTime.now();
      final startOfMonth = DateTime(now.year, now.month, 1);
      final endOfMonth = DateTime(now.year, now.month + 1, 0);

      final detailedSales = await SalesService.getProductSalesWithSupplier(
        fechaDesde: startOfMonth,
        fechaHasta: endOfMonth,
      );

      var ventas = 0.0;
      var costo = 0.0;
      var ganancia = 0.0;
      var ventasUsd = 0.0;
      var costoUsd = 0.0;
      var gananciaUsd = 0.0;
      final acumulado = <String, _Vendido>{};
      for (final venta in detailedSales) {
        ventas += venta.ingresosTotales;
        costo += venta.costoTotalVendido;
        ganancia += venta.gananciaTotal;
        final tasa = venta.valorUsd;
        if (tasa > 0) {
          ventasUsd += venta.ingresosTotales / tasa;
          costoUsd += venta.costoTotalVendido / tasa;
          gananciaUsd += venta.gananciaTotal / tasa;
        }
        final previo = acumulado[venta.nombreProducto];
        acumulado[venta.nombreProducto] = _Vendido(
          nombre: venta.nombreProducto,
          ingresos: (previo?.ingresos ?? 0) + venta.ingresosTotales,
          unidades: (previo?.unidades ?? 0) + venta.totalVendido,
        );
      }
      final top = acumulado.values.toList()
        ..sort((a, b) => b.ingresos.compareTo(a.ingresos));

      if (!mounted) return;
      setState(() {
        _ventasDelMes = ventas;
        _costoDelMes = costo;
        _gananciaDelMes = ganancia;
        _ventasDelMesUsd = ventasUsd;
        _costoDelMesUsd = costoUsd;
        _gananciaDelMesUsd = gananciaUsd;
        _topVendidos = top.take(5).toList();
        _isLoadingSalesMetrics = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _isLoadingSalesMetrics = false);
    }
  }

  /// Resumen de rotación de los últimos 30 días (unidades) para la tarjeta
  /// del Resumen. El detalle permite 30/90/180 días y exportar.
  Future<void> _loadRotationSummary() async {
    if (mounted) setState(() => _isLoadingRotation = true);
    try {
      final report = await AnalyticsService.getRotationByProduct(dias: 30);
      if (!mounted) return;
      setState(() {
        _rotationSummary = report;
        _isLoadingRotation = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _isLoadingRotation = false);
    }
  }

  // ── Datos derivados (valores corregidos) ────────────────────────────────

  InventoryMetrics get _metrics =>
      _dashboardData!['inventory_metrics'] as InventoryMetrics;

  List<StockAlert> get _alerts =>
      (_dashboardData!['stock_alerts'] as List).cast<StockAlert>();

  Map<String, dynamic> get _suppliers =>
      (_dashboardData!['supplier_dashboard'] as Map<String, dynamic>?) ?? {};

  /// Valoración canónica (CUP y USD) del saldo vigente por almacén.
  Map<String, dynamic> get _valuationTotals {
    final valuation = _dashboardData!['valuation'];
    if (valuation is Map<String, dynamic>) {
      final totales = valuation['totales'];
      if (totales is Map<String, dynamic>) return totales;
    }
    return const {};
  }

  double get _valorCup =>
      (_valuationTotals['valor_costo_cup'] as num?)?.toDouble() ??
      _metrics.totalValue;

  double get _valorUsd =>
      (_valuationTotals['valor_costo_usd'] as num?)?.toDouble() ?? 0;

  /// Compras reales del mes (recepciones), no el costo de lo vendido.
  double get _comprasMes =>
      (_suppliers['valor_compras_mes'] as num?)?.toDouble() ?? 0;

  /// Mismo total de compras del mes en USD (detalle de la RPC de proveedores).
  double get _comprasMesUsd {
    final detalle = _suppliers['compras_detalle'] as Map<String, dynamic>?;
    return (detalle?['total_usd'] as num?)?.toDouble() ?? 0;
  }

  /// Alertas de stock reales. Los conteos de stock salen de las métricas del
  /// RPC (una alerta por producto); las de caducidad, de las alertas, porque
  /// son las únicas que distinguen lote y vencimiento. Antes se contaba por
  /// `severity`, y un lote vencido ("critical") engordaba el "sin stock".
  int get _sinStock => _metrics.outOfStockProducts;

  int get _stockBajo => _metrics.lowStockProducts;

  int get _porVencer => _alerts.where((a) => a.alertType == 'expiring').length;

  int get _vencidos => _alerts.where((a) => a.alertType == 'expired').length;

  /// Productos que sí llevan inventario (los servicios no cuentan).
  int get _productosConStock =>
      (_metrics.totalProducts - _metrics.outOfStockProducts).clamp(
        0,
        _metrics.totalProducts,
      );

  /// Rotación anualizada: costo de ventas del mes / valor del inventario a
  /// costo, ambos en CUP, anualizado por los días transcurridos del mes. Antes
  /// se multiplicaba por 12 fijo (mes parcial) y se dividía CUP entre USD.
  double? get _rotacionAnual {
    if (_valorCup <= 0 || _costoDelMes <= 0) return null;
    final dias = DateTime.now().day.clamp(1, 31);
    return (_costoDelMes / _valorCup) * (365 / dias);
  }

  /// Margen del mes. Con costo de ventas en 0 no hay margen calculable: la
  /// venta sin costo no es 100 % de ganancia.
  double? get _margenPct {
    if (_ventasDelMes <= 0 || _costoDelMes <= 0) return null;
    return (_gananciaDelMes / _ventasDelMes) * 100;
  }

  // ── Navegación ──────────────────────────────────────────────────────────

  void _openStockHealth() => Navigator.of(
    context,
  ).push(MaterialPageRoute(builder: (_) => const StockHealthDetailScreen()));

  void _openRotation() => Navigator.of(
    context,
  ).push(MaterialPageRoute(builder: (_) => const RotationDetailScreen()));

  void _openEstudioInversion() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => const ProductosConExistenciaScreen(),
    ),
  );

  void _openAlerts(String filter) => Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => StockAlertsDetailScreen(initialFilter: filter),
    ),
  );

  void _openCaducidades(String tab) => Navigator.of(
    context,
  ).push(MaterialPageRoute(builder: (_) => CaducidadesScreen(initialTab: tab)));

  // ── Build ───────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: () async {
        await Future.wait([
          _loadDashboard(),
          _loadMonthlySalesMetrics(),
          _loadRotationSummary(),
        ]);
      },
      child: _buildContent(),
    );
  }

  Widget _buildContent() {
    if (_isLoading) {
      // Esqueleto con la forma real (cabecera, acciones, KPIs, dos columnas):
      // al llegar los datos lo único que cambia es lo de dentro de cada caja.
      return _buildSkeleton();
    }
    if (_errorMessage.isNotEmpty) {
      return _buildErrorState();
    }
    if (_dashboardData == null) {
      return _buildEmptyState();
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWeb = constraints.maxWidth >= 900;
        final compact = constraints.maxWidth < 640;

        // Orden de lectura de las cinco tarjetas: en escritorio se lee la
        // columna izquierda y luego la derecha; en móvil, una detrás de otra.
        final orden = isWeb
            ? (alertas: 0, top: 1, comercial: 2, proveedores: 3, caducidades: 4)
            : (
                alertas: 0,
                top: 4,
                comercial: 1,
                proveedores: 2,
                caducidades: 3,
              );

        final left = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildKpis(isWeb),
            const SizedBox(height: 16),
            Reveal(index: orden.alertas, child: _buildAlertsCard()),
            if (isWeb) ...[
              const SizedBox(height: 16),
              Reveal(index: orden.top, child: _buildTopProductsCard()),
            ],
            const SizedBox(height: 16),
            Reveal(index: 5, child: _buildRotationCard()),
          ],
        );

        final right = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Reveal(index: orden.comercial, child: _buildCommercialCard()),
            const SizedBox(height: 16),
            Reveal(index: orden.proveedores, child: _buildSuppliersCard()),
            const SizedBox(height: 16),
            Reveal(index: orden.caducidades, child: _buildCaducidadesCard()),
            if (!isWeb) ...[
              const SizedBox(height: 16),
              Reveal(index: orden.top, child: _buildTopProductsCard()),
            ],
          ],
        );

        return SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(
            compact ? 12 : 24,
            compact ? 12 : 20,
            compact ? 12 : 24,
            24,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1800),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.showHeader) ...[
                    _buildHeader(compact),
                    const SizedBox(height: 12),
                  ],
                  _buildQuickActions(),
                  const SizedBox(height: 16),
                  // Un solo grupo para las cinco tarjetas: una línea de tiempo
                  // y un controller, no cinco entradas desfasadas.
                  RevealGroup(
                    count: 5,
                    child: isWeb
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(flex: 8, child: left),
                              const SizedBox(width: 16),
                              Expanded(flex: 4, child: right),
                            ],
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [left, const SizedBox(height: 16), right],
                          ),
                  ),
                  // El aviso vive siempre en el árbol (cerrado mide cero) para
                  // poder animar su entrada y su salida.
                  _buildActionHint(),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  // ── Esqueleto de carga ──────────────────────────────────────────────────

  /// Misma silueta que el contenido real: cabecera, cuatro acciones rápidas,
  /// fila de KPIs y las dos columnas. Ni una cifra de relleno: un cero se lee
  /// como un dato medido.
  Widget _buildSkeleton() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isWeb = constraints.maxWidth >= 900;
        final compact = constraints.maxWidth < 640;
        final hueco = SizedBox(height: isWeb ? 16 : 12);

        final izquierda = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (isWeb)
              _skeletonKpiRow(4)
            else
              Column(
                children: [
                  _skeletonKpiRow(2),
                  const SizedBox(height: 10),
                  _skeletonKpiRow(2),
                ],
              ),
            hueco,
            _skeletonCard(height: 210, lineas: 3),
            if (isWeb) ...[hueco, _skeletonCard(height: 220, lineas: 5)],
          ],
        );

        final derecha = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _skeletonCard(height: 190, lineas: 3),
            hueco,
            _skeletonCard(height: 120, lineas: 1),
            hueco,
            _skeletonCard(height: 110, lineas: 1),
            if (!isWeb) ...[hueco, _skeletonCard(height: 200, lineas: 4)],
          ],
        );

        return SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(
            compact ? 12 : 24,
            compact ? 12 : 20,
            compact ? 12 : 24,
            24,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1800),
              child: SkeletonScope(
                // Un solo controller para todo el barrido: con uno por caja
                // serían una docena de tickers repitiéndose desincronizados.
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (widget.showHeader) ...[
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SkeletonBox(
                                  width: compact ? 160 : 210,
                                  height: compact ? 17 : 22,
                                ),
                                const SizedBox(height: 6),
                                SkeletonBox(
                                  width: compact ? 70 : 130,
                                  height: 10,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          const SkeletonBox(width: 18, height: 18, radius: 9),
                        ],
                      ),
                      const SizedBox(height: 12),
                    ],
                    Row(
                      children: [
                        for (var i = 0; i < 4; i++) ...[
                          if (i > 0) const SizedBox(width: 10),
                          const Expanded(
                            child: SkeletonPanel(
                              height: 68,
                              padding: EdgeInsets.symmetric(vertical: 10),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  SkeletonBox(width: 28, height: 28, radius: 8),
                                  SizedBox(height: 6),
                                  SkeletonBox(width: 52, height: 9),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 16),
                    if (isWeb)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(flex: 8, child: izquierda),
                          const SizedBox(width: 16),
                          Expanded(flex: 4, child: derecha),
                        ],
                      )
                    else
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          izquierda,
                          const SizedBox(height: 16),
                          derecha,
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Fila de tarjetas de KPI en gris, con el mismo reparto que las reales.
  Widget _skeletonKpiRow(int columnas) {
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < columnas; i++) ...[
            if (i > 0) SizedBox(width: columnas > 2 ? 12 : 10),
            const Expanded(
              child: SkeletonPanel(
                padding: EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SkeletonBox(width: 78, height: 9),
                    SizedBox(height: 10),
                    SkeletonBox(width: 96, height: 19),
                    SizedBox(height: 8),
                    SkeletonBox(width: double.infinity, height: 9),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Panel gris con la altura aproximada de su tarjeta real.
  Widget _skeletonCard({required double height, required int lineas}) {
    return SkeletonPanel(
      height: height,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SkeletonBox(width: 120, height: 12),
          const SizedBox(height: 12),
          for (var i = 0; i < lineas; i++) ...[
            const SkeletonBox(width: double.infinity, height: 9),
            const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }

  Widget _buildHeader(bool compact) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Resumen de inventario',
                style: TextStyle(
                  fontSize: compact ? 17 : 22,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.4,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                compact
                    ? 'Mes actual'
                    : 'Mes actual · Actualizado '
                          '${TimeOfDay.now().format(context)}',
                style: TextStyle(
                  fontSize: compact ? 11 : 11.5,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
        IconButton(
          tooltip: 'Actualizar',
          onPressed: () => Future.wait([
            _loadDashboard(),
            _loadMonthlySalesMetrics(),
            _loadRotationSummary(),
          ]),
          icon: const Icon(
            Icons.refresh_rounded,
            size: 18,
            color: AppColors.textSecondary,
          ),
        ),
      ],
    );
  }

  // ── Acciones rápidas ────────────────────────────────────────────────────

  Widget _buildQuickActions() {
    final actions = <({String key, String label, IconData icon, Color color})>[
      (
        key: 'reception',
        label: 'Recepción',
        icon: Icons.input_rounded,
        color: AppColors.success,
      ),
      (
        key: 'transfer',
        label: 'Transferencia',
        icon: Icons.swap_horiz_rounded,
        color: AppColors.info,
      ),
      (
        key: 'adjustment',
        label: 'Ajuste',
        icon: Icons.tune_rounded,
        color: AppColors.warning,
      ),
      (
        key: 'extraction',
        label: 'Extracción',
        icon: Icons.output_rounded,
        color: AppColors.error,
      ),
    ];

    return Row(
      children: [
        for (var i = 0; i < actions.length; i++) ...[
          if (i > 0) const SizedBox(width: 10),
          Expanded(
            child: _QuickActionTile(
              label: actions[i].label,
              icon: actions[i].icon,
              color: actions[i].color,
              onTap: widget.onQuickAction == null
                  ? null
                  : () => widget.onQuickAction!(actions[i].key),
            ),
          ),
        ],
      ],
    );
  }

  // ── KPIs ────────────────────────────────────────────────────────────────

  Widget _buildKpis(bool isWeb) {
    final rotacion = _rotacionAnual;

    // La cifra que cuenta es el número; el texto que se pinta al final es
    // exactamente el mismo que antes (`formatValue(countValue)`).
    final cards = <Widget>[
      _KpiCard(
        label: 'Valor del inventario',
        value: 'CUP ${NumberFormatter.formatCurrency(_valorCup)}',
        countValue: _valorCup,
        formatValue: (v) => 'CUP ${NumberFormatter.formatCurrency(v)}',
        subtitle: _valorUsd > 0
            ? '≈ ${NumberFormatter.formatCurrency(_valorUsd)} USD · costo del stock'
            : 'costo del stock',
        icon: Icons.savings_outlined,
        accent: AppColors.success,
        onTap: null,
      ),
      _KpiCard(
        label: 'Productos',
        value: '${_metrics.totalProducts}',
        countValue: _metrics.totalProducts.toDouble(),
        formatValue: (v) => '${v.round()}',
        subtitle:
            '$_productosConStock con stock · '
            '${_metrics.outOfStockProducts} sin stock',
        icon: Icons.inventory_2_outlined,
        accent: AppColors.primary,
      ),
      _KpiCard(
        label: 'Estado del stock',
        value: '${_metrics.outOfStockProducts}',
        countValue: _metrics.outOfStockProducts.toDouble(),
        formatValue: (v) => '${v.round()}',
        subtitle: _metrics.outOfStockProducts > 0
            ? 'sin stock · $_stockBajo con stock bajo'
            : 'sin faltantes',
        icon: Icons.error_outline_rounded,
        accent: _metrics.outOfStockProducts > 0
            ? AppColors.error
            : AppColors.success,
        onTap: _openStockHealth,
      ),
      _canViewGanancias
          ? _KpiCard(
              label: 'Estudio de inversión',
              value: 'Ver',
              subtitle: 'Inventario general',
              icon: Icons.savings_outlined,
              accent: AppColors.primary,
              onTap: _openEstudioInversion,
            )
          : _KpiCard(
              label: 'Rotación anual',
              value: rotacion == null ? '—' : rotacion.toStringAsFixed(1),
              // Sin costo de ventas no hay rotación: `null` se pinta «—», no un
              // cero que parezca una medición.
              countValue: rotacion,
              formatValue: (v) => v.toStringAsFixed(1),
              decimals: 1,
              subtitle: rotacion == null
                  ? 'sin costo de ventas del mes'
                  : 'veces al año (costo/stock)',
              icon: Icons.rotate_right_rounded,
              accent: (rotacion ?? 0) >= 4
                  ? AppColors.success
                  : AppColors.warning,
              onTap: _openRotation,
            ),
    ];

    if (isWeb) {
      return RevealGroup(
        count: cards.length,
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < cards.length; i++) ...[
                if (i > 0) const SizedBox(width: 12),
                Expanded(
                  child: Reveal(index: i, child: cards[i]),
                ),
              ],
            ],
          ),
        ),
      );
    }

    // En móvil el grupo es uno solo para las dos filas: la entrada sigue el
    // orden de lectura (0-1 arriba, 2-3 abajo).
    return RevealGroup(
      count: cards.length,
      child: Column(
        children: [
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: Reveal(index: 0, child: cards[0])),
                const SizedBox(width: 10),
                Expanded(child: Reveal(index: 1, child: cards[1])),
              ],
            ),
          ),
          const SizedBox(height: 10),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: Reveal(index: 2, child: cards[2])),
                const SizedBox(width: 10),
                Expanded(child: Reveal(index: 3, child: cards[3])),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Alertas ─────────────────────────────────────────────────────────────

  Widget _buildAlertsCard() {
    final alerts = _alerts;

    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _panelHeader(
            'Alertas de stock',
            trailing: TextButton(
              onPressed: () => _openAlerts('all'),
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 28),
                padding: const EdgeInsets.symmetric(horizontal: 6),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('Ver todas', style: TextStyle(fontSize: 11.5)),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _alertCounter('Sin stock', _sinStock, AppColors.error),
              _verticalHairline(),
              _alertCounter('Stock bajo', _stockBajo, AppColors.warning),
              _verticalHairline(),
              _alertCounter('Por vencer', _porVencer, const Color(0xFFF59E0B)),
              _verticalHairline(),
              _alertCounter('Vencidos', _vencidos, const Color(0xFFB91C1C)),
            ],
          ),
          const SizedBox(height: 10),
          _hairline(),
          if (alerts.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 18),
              child: Center(
                // Los contadores salen de las métricas (cuentan también los
                // productos sin fila de inventario); la lista solo trae
                // detalle de caducidad/stock bajo con fila. Si hay contadores
                // pero no detalle, se dice eso en vez de «sin alertas».
                child: Text(
                  (_sinStock > 0 || _stockBajo > 0)
                      ? 'Sin detalle en esta lista: $_sinStock sin stock · '
                            '$_stockBajo con stock bajo'
                      : 'Sin alertas de stock',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppColors.textLight,
                  ),
                ),
              ),
            )
          else
            ...alerts.take(4).map(_alertRow),
        ],
      ),
    );
  }

  Widget _alertCounter(String label, int value, Color color) {
    return Expanded(
      child: Column(
        children: [
          Text(
            '$value',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: value > 0 ? color : AppColors.textLight,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 1),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w500,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _alertRow(StockAlert alert) {
    final color = switch (alert.alertType) {
      'out_of_stock' => AppColors.error,
      'low_stock' => AppColors.warning,
      'expiring' => const Color(0xFFF59E0B),
      'expired' => const Color(0xFFB91C1C),
      _ => AppColors.textSecondary,
    };
    final label = switch (alert.alertType) {
      'out_of_stock' => 'Sin stock',
      'low_stock' => 'Stock bajo',
      'expiring' => 'Por vencer',
      'expired' => 'Vencido',
      _ => 'Alerta',
    };

    return InkWell(
      onTap: () => _openAlerts('all'),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    alert.productName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  Text(
                    'Stock ${NumberFormatter.formatCurrency(alert.currentStock)}'
                    '${alert.minStock != null ? ' · mín ${NumberFormatter.formatCurrency(alert.minStock!)}' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 10.5,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            _chip(label, color),
          ],
        ),
      ),
    );
  }

  // ── Comercial del mes ───────────────────────────────────────────────────

  Widget _buildCommercialCard() {
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _panelHeader(
            'Comercial del mes',
            subtitle: 'Sobre ventas registradas',
          ),
          const SizedBox(height: 10),
          _hairline(),
          const SizedBox(height: 8),
          if (_isLoadingSalesMetrics)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(child: CircularProgressIndicator()),
            )
          else ...[
            _labelValue(
              'Ventas',
              'CUP ${NumberFormatter.formatCurrency(_ventasDelMes)}',
              secondary:
                  '≈ ${NumberFormatter.formatCurrency(_ventasDelMesUsd)} USD',
            ),
            _labelValue(
              'Costo de ventas',
              'CUP ${NumberFormatter.formatCurrency(_costoDelMes)}',
              secondary:
                  '≈ ${NumberFormatter.formatCurrency(_costoDelMesUsd)} USD',
            ),
            if (_canViewGanancias) ...[
              _labelValue(
                'Ganancia',
                _costoDelMes > 0
                    ? 'CUP ${NumberFormatter.formatCurrency(_gananciaDelMes)}'
                    : '—',
                secondary: _costoDelMes > 0
                    ? '≈ ${NumberFormatter.formatCurrency(_gananciaDelMesUsd)} USD'
                    : 'sin costo cargado',
                color: _costoDelMes <= 0
                    ? AppColors.textLight
                    : (_gananciaDelMes < 0
                          ? AppColors.error
                          : AppColors.success),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  const Text(
                    'Margen',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const Spacer(),
                  if (_margenPct == null)
                    _chip('sin costo', AppColors.textLight)
                  else
                    _chip(
                      '${_margenPct!.toStringAsFixed(1)} %',
                      _margenPct! < 0 ? AppColors.error : AppColors.success,
                    ),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }

  // ── Proveedores ─────────────────────────────────────────────────────────

  Widget _buildSuppliersCard() {
    final total = (_suppliers['total_proveedores'] as num?)?.toInt() ?? 0;
    final activos = (_suppliers['proveedores_activos'] as num?)?.toInt() ?? 0;

    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _panelHeader('Proveedores'),
          const SizedBox(height: 10),
          _hairline(),
          const SizedBox(height: 10),
          Row(
            children: [
              Text(
                '$total',
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '$activos activos',
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _labelValue(
            'Compras del mes',
            'CUP ${NumberFormatter.formatCurrency(_comprasMes)}',
            secondary: _comprasMesUsd > 0
                ? '≈ ${NumberFormatter.formatCurrency(_comprasMesUsd)} USD'
                : null,
          ),
        ],
      ),
    );
  }

  // ── Caducidades ─────────────────────────────────────────────────────────

  Widget _buildCaducidadesCard() {
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _panelHeader(
            'Caducidades',
            trailing: TextButton(
              onPressed: () => _openCaducidades('expiring'),
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 28),
                padding: const EdgeInsets.symmetric(horizontal: 6),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('Ver', style: TextStyle(fontSize: 11.5)),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _caducidadTile(
                  'Por vencer',
                  _porVencer,
                  const Color(0xFFF59E0B),
                  () => _openCaducidades('expiring'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _caducidadTile(
                  'Vencidos',
                  _vencidos,
                  AppColors.error,
                  () => _openCaducidades('expired'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _caducidadTile(
    String label,
    int value,
    Color color,
    VoidCallback onTap,
  ) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        decoration: BoxDecoration(
          color: color.withOpacity(0.06),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withOpacity(0.22)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$value',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            Text(
              label,
              style: const TextStyle(
                fontSize: 10.5,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Rotación de productos ───────────────────────────────────────────────

  /// Tarjeta de rotación siempre visible (también para quien puede ver
  /// ganancias, que es justo quien no veía el KPI de rotación). Resume los
  /// últimos 30 días; el detalle cambia el período y exporta a Excel/PDF.
  Widget _buildRotationCard() {
    final report = _rotationSummary;
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _panelHeader(
            'Rotación de productos',
            trailing: TextButton(
              onPressed: _openRotation,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 28),
                padding: const EdgeInsets.symmetric(horizontal: 6),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text(
                'Ver detalle',
                style: TextStyle(fontSize: 11.5),
              ),
            ),
          ),
          const SizedBox(height: 10),
          _hairline(),
          const SizedBox(height: 8),
          if (_isLoadingRotation && report == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (report == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: Center(
                child: Text(
                  'Sin datos de rotación',
                  style: TextStyle(fontSize: 12.5, color: AppColors.textLight),
                ),
              ),
            )
          else ...[
            _labelValue(
              'Sin movimiento',
              '${report.sinMovimiento} productos',
              color: report.sinMovimiento > 0
                  ? AppColors.error
                  : AppColors.textSecondary,
            ),
            _labelValue(
              'Rotación lenta',
              '${report.lenta} productos',
              color: report.lenta > 0
                  ? AppColors.warning
                  : AppColors.textSecondary,
            ),
            _labelValue(
              'Rotación promedio',
              report.rotacionPromedio == null
                  ? '—'
                  : '${report.rotacionPromedio!.toStringAsFixed(2)}/año',
            ),
            const SizedBox(height: 6),
            const Text(
              'Últimos 30 días · unidades vendidas ÷ stock actual. '
              'En el detalle puedes cambiar el período (30/90/180 días) '
              'y exportar a Excel o PDF.',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.4,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ── Productos destacados ────────────────────────────────────────────────

  Widget _buildTopProductsCard() {
    final top = _topVendidos;

    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _panelHeader(
            'Más vendidos del mes',
            trailing: TextButton(
              onPressed: _openRotation,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 28),
                padding: const EdgeInsets.symmetric(horizontal: 6),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text(
                'Ver rotación',
                style: TextStyle(fontSize: 11.5),
              ),
            ),
          ),
          const SizedBox(height: 10),
          _hairline(),
          if (_isLoadingSalesMetrics)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (top.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: Center(
                child: Text(
                  'Sin ventas registradas este mes',
                  style: TextStyle(fontSize: 12.5, color: AppColors.textLight),
                ),
              ),
            )
          else
            ...top.map(
              (vendido) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 7),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        vendido.nombre,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    Text(
                      '${NumberFormatter.formatCurrency(vendido.unidades)} uds',
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.textSecondary,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(width: 10),
                    SizedBox(
                      width: 96,
                      child: Text(
                        'CUP ${NumberFormatter.formatCurrency(vendido.ingresos)}',
                        textAlign: TextAlign.right,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Aviso de alertas del pie.
  ///
  /// Vive siempre en el árbol para poder animar su salida; cerrado mide cero y
  /// no pinta marco. `AnimatedSize` mide **el aviso**, nunca la columna: las
  /// tarjetas de arriba no se reordenan cuando aparece.
  Widget _buildActionHint() {
    final aviso = _vencidos > 0 || _sinStock > 0;

    // Con movimiento reducido aparece y desaparece sin animar.
    if (prefersReducedMotion(context)) {
      return aviso
          ? Padding(padding: const EdgeInsets.only(top: 16), child: _hintBox())
          : const SizedBox(width: double.infinity, height: 0);
    }

    final contenido = aviso
        ? Padding(padding: const EdgeInsets.only(top: 16), child: _hintBox())
        : const SizedBox(width: double.infinity, height: 0);

    return AnimatedSize(
      duration: MotionTokens.panel,
      curve: MotionCurves.move,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: MotionTokens.panel,
        switchInCurve: MotionCurves.enter,
        switchOutCurve: MotionCurves.exit,
        // Fade solo del aviso: el resto de la pantalla ni se entera.
        transitionBuilder: (child, animacion) =>
            FadeTransition(opacity: animacion, child: child),
        child: contenido,
      ),
    );
  }

  Widget _hintBox() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.warning.withOpacity(0.07),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.warning.withOpacity(0.25)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.info_outline_rounded,
            size: 16,
            color: AppColors.warning,
          ),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'Hay productos sin stock o lotes vencidos: revisa las alertas y '
              'registra la operación correspondiente.',
              style: TextStyle(fontSize: 11.5, color: AppColors.textPrimary),
            ),
          ),
          TextButton(
            onPressed: () => _openAlerts('all'),
            child: const Text('Revisar', style: TextStyle(fontSize: 11.5)),
          ),
        ],
      ),
    );
  }

  // ── Primitivas visuales ─────────────────────────────────────────────────

  Widget _panel({required Widget child}) {
    return Container(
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
      child: Padding(padding: const EdgeInsets.all(14), child: child),
    );
  }

  Widget _hairline() => Container(height: 1, color: AppColors.border);

  Widget _verticalHairline() => Container(
    width: 1,
    height: 26,
    color: AppColors.border,
    margin: const EdgeInsets.symmetric(horizontal: 4),
  );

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
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                  letterSpacing: -0.2,
                ),
              ),
              if (subtitle != null)
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 10.5,
                    color: AppColors.textLight,
                  ),
                ),
            ],
          ),
        ),
        if (trailing != null) trailing,
      ],
    );
  }

  Widget _chip(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withOpacity(0.10),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: color.withOpacity(0.28)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }

  Widget _labelValue(
    String label,
    String value, {
    String? secondary,
    Color? color,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: AppColors.textSecondary,
              ),
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                value,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: color ?? AppColors.textPrimary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              if (secondary != null)
                Text(
                  secondary,
                  style: const TextStyle(
                    fontSize: 10.5,
                    color: AppColors.textLight,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  // ── Estados ─────────────────────────────────────────────────────────────

  Widget _buildErrorState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.cloud_off_rounded,
              size: 44,
              color: AppColors.textLight,
            ),
            const SizedBox(height: 12),
            Text(
              _errorMessage,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12.5, color: AppColors.error),
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: _loadDashboard,
              child: const Text('Reintentar'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return const Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.inventory_2_outlined,
            size: 44,
            color: AppColors.textLight,
          ),
          SizedBox(height: 12),
          Text(
            'Sin datos de inventario',
            style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
          ),
        ],
      ),
    );
  }
}

class _QuickActionTile extends StatefulWidget {
  const _QuickActionTile({
    required this.label,
    required this.icon,
    required this.color,
    this.onTap,
  });

  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback? onTap;

  @override
  State<_QuickActionTile> createState() => _QuickActionTileState();
}

/// La caja, el hover y el press los pone `AnimatedSurface`; el `InkWell` de
/// dentro conserva el ripple. El `MouseRegion` propio hace falta para el
/// icono: la superficie no expone su hover, y el icono crece **dentro de su
/// hueco** (`AnimatedScale` es un transform, no cambia la fila).
class _QuickActionTileState extends State<_QuickActionTile> {
  bool _hovered = false;

  void _cambiarHover(bool valor) {
    if (_hovered == valor || !mounted) return;
    setState(() => _hovered = valor);
  }

  @override
  Widget build(BuildContext context) {
    final reducido = prefersReducedMotion(context);
    final activo = widget.onTap != null;

    Widget icono = Container(
      width: 28,
      height: 28,
      decoration: BoxDecoration(
        color: widget.color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Icon(widget.icon, size: 16, color: widget.color),
    );

    if (!reducido) {
      icono = AnimatedScale(
        // 1.06 y no 1.2: en un icono de 16 px, más se lee como un rebote.
        scale: _hovered && activo ? 1.06 : 1,
        duration: MotionTokens.hover,
        curve: MotionCurves.enter,
        child: icono,
      );
    }

    return MouseRegion(
      onEnter: (_) => _cambiarHover(true),
      onExit: (_) => _cambiarHover(false),
      child: AnimatedSurface(
        borderRadius: 12,
        // Sin acción no hay hover: resaltar una caja que no hace nada engaña.
        hover: activo,
        child: InkWell(
          onTap: widget.onTap,
          borderRadius: BorderRadius.circular(12),
          child: SizedBox(
            height: 68,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  icono,
                  const SizedBox(height: 6),
                  Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _KpiCard extends StatelessWidget {
  const _KpiCard({
    required this.label,
    required this.value,
    required this.subtitle,
    required this.icon,
    required this.accent,
    this.onTap,
    this.countValue,
    this.formatValue,
    this.decimals = 0,
  });

  final String label;

  /// Texto final de la cifra. Se pinta tal cual cuando no hay nada que contar
  /// («Ver», «—»).
  final String value;

  final String subtitle;
  final IconData icon;
  final Color accent;
  final VoidCallback? onTap;

  /// Cifra que cuenta desde cero hasta [countValue]. `null` deja [value]: un
  /// cero de relleno se leería como un dato medido.
  final double? countValue;

  /// Cómo se pinta cada frame. El último frame usa [countValue] exacto, así
  /// que el resultado final es idéntico al texto de antes.
  final String Function(double valor)? formatValue;

  /// Decimales de los frames intermedios.
  final int decimals;

  @override
  Widget build(BuildContext context) {
    final estiloValor = TextStyle(
      fontSize: 19,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.4,
      color: accent == AppColors.error
          ? AppColors.error
          : AppColors.textPrimary,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    final cifra = countValue;
    final formato = formatValue;

    final valor = cifra != null && formato != null
        // `CountUp` es contrato cerrado y no acepta `maxLines`/`overflow`: el
        // ancho lo absorbe un `scaleDown` en vez de desbordar la tarjeta.
        ? FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: CountUp(
              value: cifra,
              format: formato,
              decimals: decimals,
              style: estiloValor,
            ),
          )
        : Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: estiloValor,
          );

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(height: 2, color: accent),
          InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(icon, size: 14, color: accent),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          label.toUpperCase(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.3,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  valor,
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 10.5,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Vendido {
  const _Vendido({
    required this.nombre,
    required this.ingresos,
    required this.unidades,
  });

  final String nombre;
  final double ingresos;
  final double unidades;
}
