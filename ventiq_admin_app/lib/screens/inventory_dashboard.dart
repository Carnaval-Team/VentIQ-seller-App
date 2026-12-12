import 'package:flutter/material.dart';

import '../config/app_colors.dart';
import '../models/analytics/inventory_metrics.dart';
import '../services/dashboard_service.dart';
import '../services/permissions_service.dart';
import '../services/sales_service.dart';
import '../utils/number_formatter.dart';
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

  @override
  void initState() {
    super.initState();
    _loadDashboard();
    _loadProfitPermission();
    _loadMonthlySalesMetrics();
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

  /// Alertas de stock reales. Los conteos de stock salen de las métricas del
  /// RPC (una alerta por producto); las de caducidad, de las alertas, porque
  /// son las únicas que distinguen lote y vencimiento. Antes se contaba por
  /// `severity`, y un lote vencido ("critical") engordaba el "sin stock".
  int get _sinStock => _metrics.outOfStockProducts;

  int get _stockBajo => _metrics.lowStockProducts;

  int get _porVencer =>
      _alerts.where((a) => a.alertType == 'expiring').length;

  int get _vencidos => _alerts.where((a) => a.alertType == 'expired').length;

  /// Productos que sí llevan inventario (los servicios no cuentan).
  int get _productosConStock =>
      (_metrics.totalProducts - _metrics.outOfStockProducts)
          .clamp(0, _metrics.totalProducts);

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

  void _openStockHealth() => Navigator.of(context).push(
    MaterialPageRoute(builder: (_) => const StockHealthDetailScreen()),
  );

  void _openRotation() => Navigator.of(context).push(
    MaterialPageRoute(builder: (_) => const RotationDetailScreen()),
  );

  void _openEstudioInversion() => Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => const ProductosConExistenciaScreen()),
  );

  void _openAlerts(String filter) => Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => StockAlertsDetailScreen(initialFilter: filter),
    ),
  );

  void _openCaducidades(String tab) => Navigator.of(context).push(
    MaterialPageRoute(builder: (_) => CaducidadesScreen(initialTab: tab)),
  );

  // ── Build ───────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: () async {
        await Future.wait([_loadDashboard(), _loadMonthlySalesMetrics()]);
      },
      child: _buildContent(),
    );
  }

  Widget _buildContent() {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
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

        final left = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildKpis(isWeb),
            const SizedBox(height: 16),
            _buildAlertsCard(),
            if (isWeb) ...[
              const SizedBox(height: 16),
              _buildTopProductsCard(),
            ],
          ],
        );

        final right = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildCommercialCard(),
            const SizedBox(height: 16),
            _buildSuppliersCard(),
            const SizedBox(height: 16),
            _buildCaducidadesCard(),
            if (!isWeb) ...[
              const SizedBox(height: 16),
              _buildTopProductsCard(),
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
                  if (isWeb)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(flex: 8, child: left),
                        const SizedBox(width: 16),
                        Expanded(flex: 4, child: right),
                      ],
                    )
                  else
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [left, const SizedBox(height: 16), right],
                    ),
                  if (_vencidos > 0 || _sinStock > 0) ...[
                    const SizedBox(height: 16),
                    _buildActionHint(),
                  ],
                ],
              ),
            ),
          ),
        );
      },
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

    final cards = <Widget>[
      _KpiCard(
        label: 'Valor del inventario',
        value: 'CUP ${NumberFormatter.formatCurrency(_valorCup)}',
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
        subtitle: '$_productosConStock con stock · '
            '${_metrics.outOfStockProducts} sin stock',
        icon: Icons.inventory_2_outlined,
        accent: AppColors.primary,
      ),
      _KpiCard(
        label: 'Estado del stock',
        value: '${_metrics.outOfStockProducts}',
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
              subtitle: rotacion == null
                  ? 'sin costo de ventas del mes'
                  : 'veces al año (costo/stock)',
              icon: Icons.rotate_right_rounded,
              accent: (rotacion ?? 0) >= 4 ? AppColors.success : AppColors.warning,
              onTap: _openRotation,
            ),
    ];

    if (isWeb) {
      return IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < cards.length; i++) ...[
              if (i > 0) const SizedBox(width: 12),
              Expanded(child: cards[i]),
            ],
          ],
        ),
      );
    }

    return Column(
      children: [
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: cards[0]),
              const SizedBox(width: 10),
              Expanded(child: cards[1]),
            ],
          ),
        ),
        const SizedBox(height: 10),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: cards[2]),
              const SizedBox(width: 10),
              Expanded(child: cards[3]),
            ],
          ),
        ),
      ],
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
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: Center(
                child: Text(
                  'Sin alertas de stock',
                  style: TextStyle(fontSize: 12.5, color: AppColors.textLight),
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
              secondary: '≈ ${NumberFormatter.formatCurrency(_ventasDelMesUsd)} USD',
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
    final total =
        (_suppliers['total_proveedores'] as num?)?.toInt() ?? 0;
    final activos =
        (_suppliers['proveedores_activos'] as num?)?.toInt() ?? 0;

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
              child: const Text('Ver todos', style: TextStyle(fontSize: 11.5)),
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

  Widget _buildActionHint() {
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
          Icon(Icons.inventory_2_outlined, size: 44, color: AppColors.textLight),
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

class _QuickActionTile extends StatelessWidget {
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
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        height: 68,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.border),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: color.withOpacity(0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(icon, size: 16, color: color),
            ),
            const SizedBox(height: 6),
            Text(
              label,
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
  });

  final String label;
  final String value;
  final String subtitle;
  final IconData icon;
  final Color accent;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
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
                  Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.4,
                      color: accent == AppColors.error
                          ? AppColors.error
                          : AppColors.textPrimary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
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
