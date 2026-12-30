import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../config/app_colors.dart';
import '../services/financial_reports_service.dart';
import '../services/gastos_service.dart';
import '../services/permissions_service.dart';
import '../services/user_preferences_service.dart';
import '../utils/gastos_utils.dart';
import '../utils/navigation_guard.dart';
import '../widgets/admin_drawer.dart';
import '../widgets/admin_navigation_chrome.dart';
import '../widgets/financial_menu_widget.dart';
import '../widgets/profit_gate.dart';
import '../widgets/store_selector_widget.dart';
import 'finanzas/finance_ui.dart';

/// Reportes financieros (fase 5).
///
/// - Selector de mes para rentabilidad y presupuesto.
/// - Rentabilidad con márgenes bruto, operativo y neto separados (R9).
/// - Presupuesto por categoría editable y copiable del mes anterior (R4).
/// - Proyecciones con tendencia que descuenta costo de ventas (R7).
/// - Aprobaciones: solo dueño o superadmin pueden resolver (R5).
class FinancialReportsScreen extends StatefulWidget {
  final int initialTab;

  const FinancialReportsScreen({super.key, this.initialTab = 0});

  @override
  State<FinancialReportsScreen> createState() => _FinancialReportsScreenState();
}

class _FinancialReportsScreenState extends State<FinancialReportsScreen>
    with SingleTickerProviderStateMixin {
  final FinancialReportsService _service = FinancialReportsService();
  final UserPreferencesService _prefs = UserPreferencesService();
  late final TabController _tabs;

  late DateTime _mes;
  bool _cargando = true;
  bool _recargando = false;
  String? _error;
  Map<String, dynamic> _rentabilidad = const {};
  Map<String, dynamic> _flujo = const {};
  Map<String, dynamic> _presupuesto = const {};
  List<Map<String, dynamic>> _aprobaciones = const [];
  bool _puedeAprobar = false;
  bool _puedeEditar = false;
  bool _copiando = false;
  int? _resolviendoId;
  int _generacion = 0;

  static const List<String> _meses = [
    'enero',
    'febrero',
    'marzo',
    'abril',
    'mayo',
    'junio',
    'julio',
    'agosto',
    'septiembre',
    'octubre',
    'noviembre',
    'diciembre',
  ];

  @override
  void initState() {
    super.initState();
    final ahora = DateTime.now();
    _mes = DateTime(ahora.year, ahora.month, 1);
    final inicial = widget.initialTab < 0
        ? 0
        : (widget.initialTab > 3 ? 3 : widget.initialTab);
    _tabs = TabController(length: 4, vsync: this, initialIndex: inicial);
    _tabs.addListener(_alCambiarTab);
    _cargarPermisos();
    _cargar();
  }

  @override
  void dispose() {
    _tabs.removeListener(_alCambiarTab);
    _tabs.dispose();
    super.dispose();
  }

  void _alCambiarTab() {
    if (mounted) setState(() {});
  }

  Future<void> _cargarPermisos() async {
    final resultados = await Future.wait([
      NavigationGuard.canPerformAction('financial.edit'),
      NavigationGuard.canPerformAction('financial.approve'),
      PermissionsService().isSuperAdmin(),
    ]);
    if (!mounted) return;
    setState(() {
      _puedeEditar = resultados[0] || resultados[2];
      _puedeAprobar = resultados[1] || resultados[2];
    });
  }

  Future<void> _cargar() async {
    final gen = ++_generacion;
    if (mounted) {
      setState(() {
        _recargando = true;
        _error = null;
      });
    }
    try {
      final storeId = await _prefs.getIdTienda();
      if (storeId == null) {
        throw const GastosException(
          'No hay una tienda seleccionada. Elija una tienda para ver los reportes.',
        );
      }
      final ahora = DateTime.now();
      final inicio = DateTime(_mes.year, _mes.month, 1);
      final esMesActual =
          inicio.year == ahora.year && inicio.month == ahora.month;
      final fin = esMesActual
          ? DateTime(ahora.year, ahora.month, ahora.day)
          : DateTime(_mes.year, _mes.month + 1, 0);
      final periodo = '${_mes.year}-${_mes.month.toString().padLeft(2, '0')}';

      final resultados = await Future.wait<dynamic>([
        _service.generateProfitabilityReport(
          storeId: storeId,
          startDate: _iso(inicio),
          endDate: _iso(fin),
        ),
        _service.generateCashFlowProjections(storeId: storeId, monthsAhead: 6),
        _service.getBudgetVarianceAnalysis(storeId: storeId, period: periodo),
        _service.getPendingApprovals(storeId: storeId),
      ]);
      if (!mounted || gen != _generacion) return;
      setState(() {
        _rentabilidad = resultados[0] as Map<String, dynamic>;
        _flujo = resultados[1] as Map<String, dynamic>;
        _presupuesto = resultados[2] as Map<String, dynamic>;
        _aprobaciones = resultados[3] as List<Map<String, dynamic>>;
        _cargando = false;
        _recargando = false;
      });
    } catch (e) {
      if (!mounted || gen != _generacion) return;
      setState(() {
        _error = errorGastos(e).mensaje;
        _cargando = false;
        _recargando = false;
      });
    }
  }

  String _iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  bool get _esMesActual {
    final ahora = DateTime.now();
    return _mes.year == ahora.year && _mes.month == ahora.month;
  }

  void _cambiarMes(int delta) {
    final ahora = DateTime.now();
    final nuevo = DateTime(_mes.year, _mes.month + delta, 1);
    if (nuevo.isAfter(DateTime(ahora.year, ahora.month, 1))) return;
    setState(() => _mes = nuevo);
    _cargar();
  }

  void _irMesActual() {
    if (_esMesActual) return;
    final ahora = DateTime.now();
    setState(() => _mes = DateTime(ahora.year, ahora.month, 1));
    _cargar();
  }

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 720;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        leading: const AdminBackButton(color: Colors.white),
        titleSpacing: 0,
        title: Text(
          compact ? 'Reportes' : 'Reportes financieros',
          style: TextStyle(
            fontSize: compact ? 19 : 20,
            fontWeight: FontWeight.w700,
            color: Colors.white,
          ),
        ),
        actions: [
          if (compact)
            const AppBarStoreSelectorWidget()
          else
            const AppBarStoreSelectorWidget(
              showStoreName: true,
              foregroundColor: Colors.white,
              backgroundColor: Color(0x33FFFFFF),
              borderColor: Color(0x55FFFFFF),
            ),
          const FinancialMenuWidget(),
          const EndDrawerButton(),
          const SizedBox(width: 2),
        ],
      ),
      endDrawer: const AdminDrawer(),
      body: ProfitGate(
        action: 'financial.view',
        title: 'Reportes financieros restringidos',
        child: _cargando
            ? _buildCargando()
            : _error != null
            ? _buildError()
            : Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1520),
                  child: Column(
                    children: [
                      _buildCabecera(compact),
                      if (_recargando)
                        const LinearProgressIndicator(
                          minHeight: 2,
                          color: AppColors.primary,
                        ),
                      Expanded(
                        child: TabBarView(
                          controller: _tabs,
                          children: [
                            _tabRentabilidad(compact),
                            _tabProyecciones(compact),
                            _tabPresupuesto(compact),
                            _tabAprobaciones(compact),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  Widget _buildCargando() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const FinanceIconTile(
              icon: Icons.analytics_outlined,
              accent: AppColors.primary,
              size: 64,
            ),
            const SizedBox(height: 18),
            const SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(strokeWidth: 3),
            ),
            const SizedBox(height: 14),
            const Text(
              'Cargando reportes financieros',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Reuniendo rentabilidad, caja, presupuesto y aprobaciones…',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildError() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        FinanceCard(
          accent: AppColors.error,
          padding: const EdgeInsets.all(24),
          child: Column(
            children: [
              const FinanceIconTile(
                icon: Icons.cloud_off_outlined,
                accent: AppColors.error,
                size: 56,
              ),
              const SizedBox(height: 14),
              const Text(
                'No se pudieron cargar los reportes',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _error ?? '',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 13,
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: _cargar,
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('Reintentar'),
                style: _primaryButtonStyle(),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ==================== CABECERA ====================

  Widget _buildCabecera(bool compact) {
    final etiquetaMes = '${_meses[_mes.month - 1]} ${_mes.year}';
    return Padding(
      padding: EdgeInsets.fromLTRB(
        compact ? 16 : 24,
        compact ? 14 : 18,
        compact ? 16 : 24,
        8,
      ),
      child: Column(
        children: [
          FinanceCard(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Mes anterior',
                  onPressed: () => _cambiarMes(-1),
                  icon: const Icon(Icons.chevron_left, size: 22),
                  style: _iconButtonStyle(),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      const Text(
                        'PERIODO DEL REPORTE',
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 1.0,
                          color: AppColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        etiquetaMes,
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!_esMesActual && !compact)
                  TextButton(
                    onPressed: _irMesActual,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      textStyle: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    child: const Text('Mes actual'),
                  ),
                IconButton(
                  tooltip: 'Mes siguiente',
                  onPressed: _esMesActual ? null : () => _cambiarMes(1),
                  icon: const Icon(Icons.chevron_right, size: 22),
                  style: _iconButtonStyle(),
                ),
                IconButton(
                  tooltip: 'Actualizar',
                  onPressed: _recargando ? null : _cargar,
                  icon: const Icon(Icons.refresh, size: 20),
                  style: _iconButtonStyle(),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          _buildTabs(),
        ],
      ),
    );
  }

  Widget _buildTabs() {
    const etiquetas = [
      'Rentabilidad',
      'Proyecciones',
      'Presupuesto',
      'Aprobaciones',
    ];
    return Container(
      height: 44,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: const Color(0xFFF1F3F6),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          for (var i = 0; i < etiquetas.length; i++)
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(
                  right: i < etiquetas.length - 1 ? 2 : 0,
                ),
                child: Material(
                  color: _tabs.index == i ? Colors.white : Colors.transparent,
                  borderRadius: BorderRadius.circular(9),
                  elevation: _tabs.index == i ? 0.5 : 0,
                  shadowColor: const Color(0xFF1F2937).withValues(alpha: 0.12),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(9),
                    onTap: () {
                      if (_tabs.index != i) _tabs.animateTo(i);
                    },
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            etiquetas[i],
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 12.2,
                              fontWeight: _tabs.index == i
                                  ? FontWeight.w700
                                  : FontWeight.w600,
                              color: _tabs.index == i
                                  ? AppColors.primary
                                  : AppColors.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ==================== RENTABILIDAD ====================

  Widget _tabRentabilidad(bool compact) {
    if (_rentabilidad['disponible'] == false) {
      return _vacio(
        'Sin datos de rentabilidad',
        (_rentabilidad['motivo'] ?? 'La tienda no tiene ventas en el periodo')
            .toString(),
      );
    }
    final resumen = _mapa(_rentabilidad['resumen']);
    final productos = _mapa(_rentabilidad['productos']);
    final lista = _lista(productos['productos']);
    final negativos = _lista(productos['utilidad_negativa']);
    final top = _lista(productos['top_utilidad']);
    final margen = _mapa(productos['margen_configurado']);
    final valorSize = compact ? 18.0 : 22.0;

    final tarjetas = [
      FinanceKpiCard(
        label: 'Ingresos',
        value: formatoNumero(_num(resumen['ingresos'])),
        icon: Icons.trending_up,
        accent: AppColors.primary,
        valueColor: AppColors.primary,
        caption: 'CUP · Ventas del periodo',
        valueSize: valorSize,
      ),
      FinanceKpiCard(
        label: 'Costo de ventas',
        value: formatoNumero(_num(resumen['costo_ventas'])),
        icon: Icons.inventory_2_outlined,
        accent: AppColors.warning,
        valueColor: AppColors.textPrimary,
        caption: 'CUP · Inventario vendido',
        valueSize: valorSize,
      ),
      FinanceKpiCard(
        label: 'Gastos',
        value: formatoNumero(_num(resumen['gastos'])),
        icon: Icons.receipt_long_outlined,
        accent: AppColors.info,
        valueColor: AppColors.textPrimary,
        caption: 'CUP · Registrados en el periodo',
        valueSize: valorSize,
      ),
      FinanceKpiCard(
        label: 'Utilidad bruta',
        value: formatoNumero(_num(resumen['utilidad_bruta'])),
        icon: Icons.account_balance_outlined,
        accent: _colorResultado(_num(resumen['utilidad_bruta'])),
        valueColor: _colorResultado(_num(resumen['utilidad_bruta'])),
        caption:
            'CUP · Margen bruto ${_pct(_num(resumen['margen_bruto_pct']))}',
        valueSize: valorSize,
      ),
      FinanceKpiCard(
        label: 'Utilidad operativa',
        value: formatoNumero(_num(resumen['utilidad_operativa'])),
        icon: Icons.show_chart,
        accent: _colorResultado(_num(resumen['utilidad_operativa'])),
        valueColor: _colorResultado(_num(resumen['utilidad_operativa'])),
        caption:
            'CUP · Margen operativo ${_pct(_num(resumen['margen_operativo_pct']))}',
        valueSize: valorSize,
      ),
      FinanceKpiCard(
        label: 'Utilidad neta',
        value: formatoNumero(_num(resumen['utilidad_neta'])),
        icon: Icons.account_balance_wallet_outlined,
        accent: _colorResultado(_num(resumen['utilidad_neta'])),
        valueColor: _colorResultado(_num(resumen['utilidad_neta'])),
        caption: 'CUP · Margen neto ${_pct(_num(resumen['margen_pct']))}',
        valueSize: valorSize,
      ),
    ];

    return ListView(
      padding: EdgeInsets.fromLTRB(compact ? 16 : 24, 4, compact ? 16 : 24, 24),
      children: [
        _grid(tarjetas, wideColumns: 3),
        const SizedBox(height: 16),
        _panelProductos(
          'Productos más rentables',
          '${top.length} con utilidad positiva',
          top,
          color: AppColors.success,
          vacioTitulo: 'Sin productos con utilidad',
          vacioMensaje: 'Registre ventas y costos para ver el ranking.',
        ),
        const SizedBox(height: 16),
        _panelProductos(
          'Productos con pérdida',
          '${negativos.length} en negativo',
          negativos,
          color: AppColors.error,
          vacioTitulo: 'Ningún producto en pérdida',
          vacioMensaje: 'Todos los productos vendidos cubren su costo.',
        ),
        const SizedBox(height: 16),
        _panelProductos(
          'Rentabilidad por producto vendido',
          '${lista.length} en el periodo',
          lista,
          color: AppColors.primary,
          conCosto: true,
          vacioTitulo: 'Sin ventas en el periodo',
          vacioMensaje: 'Cuando haya ventas aparecerá el detalle por producto.',
        ),
        const SizedBox(height: 12),
        Text(
          'Margen configurado: ${_num(margen['productos_con_margen']).toInt()} '
          'productos · promedio ${_num(margen['margen_promedio']).toStringAsFixed(1)}%',
          style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
        ),
      ],
    );
  }

  Widget _panelProductos(
    String titulo,
    String subtitulo,
    List<Map<String, dynamic>> items, {
    required Color color,
    bool conCosto = false,
    required String vacioTitulo,
    required String vacioMensaje,
  }) {
    return FinanceCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  titulo,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitulo,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          if (items.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 22),
              child: Column(
                children: [
                  FinanceIconTile(
                    icon: conCosto
                        ? Icons.inventory_2_outlined
                        : Icons.check_circle_outline,
                    accent: color,
                    size: 42,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    vacioTitulo,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    vacioMensaje,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            )
          else
            for (var i = 0; i < items.length; i++) ...[
              if (i > 0)
                const Divider(height: 1, thickness: 1, color: AppColors.border),
              _filaProducto(items[i], i + 1, color, conCosto),
            ],
        ],
      ),
    );
  }

  Widget _filaProducto(
    Map<String, dynamic> p,
    int posicion,
    Color color,
    bool conCosto,
  ) {
    final nombre =
        (p['nombre_producto'] ?? p['producto_nombre'] ?? 'Producto $posicion')
            .toString();
    final monto = _num(
      p['utilidad_bruta_cup'] ??
          p['ganancia_cup'] ??
          p['perdida_total'] ??
          p['ganancia_total'],
    );
    final porcentaje = _num(p['porcentaje_ganancia_cup']);
    final venta = _num(p['precio_venta_cup']);
    final costo = _num(p['precio_costo_cup']);
    final colorMonto = monto < 0 ? AppColors.error : color;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              '$posicion',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  nombre,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                Text(
                  conCosto
                      ? 'Venta ${_moneda(venta)} · costo ${_moneda(costo)}'
                      : 'Margen ${_pct(porcentaje)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 135),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(
                _moneda(monto),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: colorMonto,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ==================== PROYECCIONES ====================

  Widget _tabProyecciones(bool compact) {
    if (_flujo['disponible'] == false) {
      return _vacio(
        'Sin datos de caja',
        (_flujo['motivo'] ?? 'La tienda no tiene caja ni compromisos')
            .toString(),
      );
    }
    final disponible = _lista(
      _mapa(_flujo['disponible'])['totales_por_moneda'],
    );
    final compromisos = _lista(_flujo['compromisos']);
    final tendencia = _mapa(_flujo['tendencia']);
    final rango = _mapa(tendencia['rango']);

    final disponiblePorMoneda = <String, double>{};
    for (final d in disponible) {
      final moneda = (d['moneda'] ?? 'CUP').toString();
      disponiblePorMoneda[moneda] =
          (disponiblePorMoneda[moneda] ?? 0) +
          _num(d['disponible'] ?? d['saldo']).toDouble();
    }

    return ListView(
      padding: EdgeInsets.fromLTRB(compact ? 16 : 24, 4, compact ? 16 : 24, 24),
      children: [
        _panel(
          'Disponible hoy',
          'Dato real de caja, por moneda',
          disponible.isEmpty
              ? const _EstadoVacioFin(
                  icon: Icons.account_balance_outlined,
                  title: 'Sin saldo registrado',
                  message:
                      'El Fondo de Caja no tiene movimientos para esta tienda.',
                )
              : Column(
                  children: [
                    for (var i = 0; i < disponible.length; i++) ...[
                      if (i > 0) const Divider(height: 1),
                      _filaMoneda(disponible[i]),
                    ],
                  ],
                ),
        ),
        const SizedBox(height: 16),
        _panel(
          'Compromisos próximos',
          '${compromisos.length} con fecha y acreedor · dato exacto',
          compromisos.isEmpty
              ? const _EstadoVacioFin(
                  icon: Icons.event_available_outlined,
                  title: 'Sin compromisos pendientes',
                  message:
                      'No hay facturas pendientes ni compras sin financiar.',
                )
              : Column(
                  children: [
                    for (var i = 0; i < compromisos.length; i++) ...[
                      if (i > 0) const Divider(height: 1),
                      _filaCompromiso(
                        compromisos[i],
                        disponible: disponiblePorMoneda,
                      ),
                    ],
                  ],
                ),
        ),
        const SizedBox(height: 16),
        FinanceCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Tendencia',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'Utilidad neta estimada · incluye costo de ventas y gastos',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  FinanceStatusPill(
                    label: 'ESTIMADO',
                    color: AppColors.warning,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              LayoutBuilder(
                builder: (context, constraints) {
                  final tres = constraints.maxWidth >= 520;
                  final ancho = tres
                      ? (constraints.maxWidth - 20) / 3
                      : constraints.maxWidth;
                  return Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      SizedBox(
                        width: ancho,
                        child: _bloqueRango(
                          'Pesimista',
                          _num(rango['pesimista']),
                          AppColors.error,
                          compact: !tres,
                        ),
                      ),
                      SizedBox(
                        width: ancho,
                        child: _bloqueRango(
                          'Base',
                          _num(rango['base']),
                          AppColors.primary,
                          compact: !tres,
                        ),
                      ),
                      SizedBox(
                        width: ancho,
                        child: _bloqueRango(
                          'Optimista',
                          _num(rango['optimista']),
                          AppColors.success,
                          compact: !tres,
                        ),
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 12),
              Text(
                'Método: ${tendencia['metodo'] ?? 'histórico'} · '
                '${tendencia['meses'] ?? 3} meses. No es una promesa: es el '
                'rango observado. Los compromisos de arriba son el dato que '
                'evita un impago.',
                style: const TextStyle(
                  fontSize: 11,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _panel(
    String titulo,
    String subtitulo,
    Widget child, {
    EdgeInsetsGeometry padding = EdgeInsets.zero,
  }) {
    return FinanceCard(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  titulo,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitulo,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
            child: child,
          ),
        ],
      ),
    );
  }

  Widget _filaMoneda(Map<String, dynamic> d) {
    final moneda = (d['moneda'] ?? 'CUP').toString();
    final disponibleMoneda = _num(d['disponible'] ?? d['saldo']);
    final saldo = _num(d['saldo']);
    final reservado = _num(d['reservado']);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  moneda,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                Text(
                  'Saldo ${formatoMonto(saldo, moneda)} · reservado ${formatoMonto(reservado, moneda)}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              formatoMonto(disponibleMoneda, moneda),
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _filaCompromiso(
    Map<String, dynamic> c, {
    required Map<String, double> disponible,
  }) {
    final moneda = (c['moneda'] ?? 'CUP').toString();
    final monto = _num(c['monto']);
    final saldo = disponible[moneda];
    final alcanza = saldo == null || saldo >= monto;
    final fecha = DateTime.tryParse('${c['fecha'] ?? ''}');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        children: [
          Icon(
            alcanza ? Icons.check_circle_outline : Icons.error_outline,
            size: 18,
            color: alcanza ? AppColors.success : AppColors.error,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (c['acreedor'] ?? 'Acreedor').toString(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    color: AppColors.textPrimary,
                  ),
                ),
                Text(
                  [
                    if (fecha != null)
                      DateFormat('dd/MM/yyyy').format(fecha.toLocal()),
                    if ((c['documento'] ?? '').toString().isNotEmpty)
                      c['documento'].toString(),
                    (c['origen'] ?? '').toString(),
                  ].where((e) => e.isNotEmpty).join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              formatoMonto(monto, moneda),
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: alcanza ? AppColors.textPrimary : AppColors.error,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _bloqueRango(
    String etiqueta,
    num valor,
    Color color, {
    bool compact = false,
  }) {
    if (compact) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                etiqueta.toUpperCase(),
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: color,
                  letterSpacing: 0.4,
                ),
              ),
            ),
            const SizedBox(width: 8),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                _moneda(valor),
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: color,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        children: [
          Text(
            etiqueta.toUpperCase(),
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: color,
              letterSpacing: 0.4,
            ),
          ),
          const SizedBox(height: 3),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              _moneda(valor),
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ==================== PRESUPUESTO ====================

  Widget _tabPresupuesto(bool compact) {
    if (_presupuesto['disponible'] == false) {
      return _vacio(
        'Sin presupuesto definido',
        (_presupuesto['motivo'] ??
                'Crea una línea de presupuesto para comparar con el gasto real')
            .toString(),
      );
    }
    final filas = _lista(_presupuesto['filas']);
    final sinPresupuesto = _lista(_presupuesto['sin_presupuesto']);
    final totalPresupuesto = _num(_presupuesto['total_presupuesto']);
    final totalReal = _num(_presupuesto['total_real']);
    final totalRealPresupuestado = _num(
      _presupuesto['total_real_presupuestado'],
    );
    final totalSinPresupuesto = _num(_presupuesto['total_sin_presupuesto']);
    final desviacion = _num(_presupuesto['desviacion']);
    final uso = _presupuesto['porcentaje_uso'];
    final valorSize = compact ? 18.0 : 22.0;

    final tarjetas = [
      FinanceKpiCard(
        label: 'Presupuesto',
        value: formatoNumero(totalPresupuesto),
        icon: Icons.savings_outlined,
        accent: AppColors.primary,
        valueColor: AppColors.primary,
        caption: 'CUP · Definido para el periodo',
        valueSize: valorSize,
      ),
      FinanceKpiCard(
        label: 'Gasto real',
        value: formatoNumero(totalReal),
        icon: Icons.receipt_long_outlined,
        accent: AppColors.warning,
        valueColor: AppColors.textPrimary,
        caption: 'CUP · Confirmado en el periodo',
        valueSize: valorSize,
      ),
      FinanceKpiCard(
        label: 'Desviación',
        value: formatoNumero(desviacion),
        icon: Icons.compare_arrows,
        accent: desviacion > 0 ? AppColors.error : AppColors.success,
        valueColor: desviacion > 0 ? AppColors.error : AppColors.success,
        caption: 'CUP · Real con presupuesto − presupuesto',
        valueSize: valorSize,
      ),
      FinanceKpiCard(
        label: 'Uso del presupuesto',
        value: uso == null ? '—' : '${_num(uso).toStringAsFixed(1)}%',
        icon: Icons.speed_outlined,
        accent: uso != null && _num(uso) > 100
            ? AppColors.error
            : AppColors.info,
        valueColor: uso != null && _num(uso) > 100
            ? AppColors.error
            : AppColors.info,
        caption: 'Real con presupuesto / presupuestado',
        valueSize: valorSize,
      ),
    ];

    return ListView(
      padding: EdgeInsets.fromLTRB(compact ? 16 : 24, 4, compact ? 16 : 24, 24),
      children: [
        _grid(tarjetas, wideColumns: 4),
        const SizedBox(height: 12),
        FinanceCard(
          padding: const EdgeInsets.all(12),
          child: Wrap(
            spacing: 14,
            runSpacing: 6,
            children: [
              _datoResumen(
                'Con presupuesto',
                _moneda(totalRealPresupuestado),
                AppColors.primary,
              ),
              _datoResumen(
                'Sin presupuesto',
                _moneda(totalSinPresupuesto),
                AppColors.textSecondary,
              ),
              _datoResumen(
                'Gastos del periodo',
                _moneda(totalReal),
                AppColors.textPrimary,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            if (_puedeEditar)
              ElevatedButton.icon(
                onPressed: _copiando ? null : _abrirAgregarCategoria,
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Agregar categoría'),
                style: _primaryButtonStyle(),
              ),
            if (_puedeEditar)
              OutlinedButton.icon(
                onPressed: _copiando ? null : _copiarPresupuesto,
                icon: _copiando
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.copy_all_outlined, size: 18),
                label: Text(_copiando ? 'Copiando…' : 'Copiar mes anterior'),
                style: _filterButtonStyle(),
              ),
            if (!_puedeEditar)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  'Solo el dueño o un gerente puede modificar presupuestos.',
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 16),
        FinanceCard(
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Presupuesto por categoría',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${filas.length} categorías con presupuesto',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (filas.isEmpty)
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 8, 16, 22),
                  child: _EstadoVacioFin(
                    icon: Icons.savings_outlined,
                    title: 'Sin presupuesto para este mes',
                    message:
                        'Copie el mes anterior o agregue una categoría para empezar a comparar.',
                  ),
                )
              else
                for (var i = 0; i < filas.length; i++) ...[
                  if (i > 0)
                    const Divider(
                      height: 1,
                      thickness: 1,
                      color: AppColors.border,
                    ),
                  _filaPresupuesto(filas[i], compact),
                ],
            ],
          ),
        ),
        if (sinPresupuesto.isNotEmpty) ...[
          const SizedBox(height: 16),
          FinanceCard(
            padding: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Categorías con gasto sin presupuesto',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${sinPresupuesto.length} categorías · ${_moneda(totalSinPresupuesto)}',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                for (var i = 0; i < sinPresupuesto.length; i++) ...[
                  if (i > 0)
                    const Divider(
                      height: 1,
                      thickness: 1,
                      color: AppColors.border,
                    ),
                  _filaSinPresupuesto(sinPresupuesto[i], compact),
                ],
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        const Text(
          'El gasto real es el total confirmado del mes; coincide con el listado de Gastos y el dashboard.',
          style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
        ),
      ],
    );
  }

  Widget _datoResumen(String etiqueta, String valor, Color color) {
    return RichText(
      text: TextSpan(
        style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
        children: [
          TextSpan(text: '$etiqueta: '),
          TextSpan(
            text: valor,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  Widget _filaPresupuesto(Map<String, dynamic> f, bool compact) {
    final esCategoria =
        f['id_subcategoria_gasto'] != null ||
        f['origen_presupuesto'] == 'categoria';
    final categoria = (f['categoria'] ?? '').toString();
    final subcategoria = (f['subcategoria'] ?? '').toString();
    final centro = (f['centro'] ?? '').toString();
    final tipo = (f['tipo'] ?? '').toString();
    final titulo = esCategoria
        ? [categoria, subcategoria].where((e) => e.isNotEmpty).join(' · ')
        : [centro, tipo].where((e) => e.isNotEmpty).join(' · ');
    final presupuesto = _num(f['presupuesto']);
    final real = _num(f['real']);
    final desviacion = _num(f['desviacion']);
    final excedido =
        f['excedido'] == true || (presupuesto > 0 && real > presupuesto);
    final uso = presupuesto > 0
        ? (real / presupuesto).toDouble().clamp(0.0, 1.0)
        : (real > 0 ? 1.0 : 0.0);
    final color = excedido
        ? AppColors.error
        : (real == 0 ? AppColors.textSecondary : AppColors.success);
    final estado = excedido ? 'Excedido' : (real == 0 ? 'Sin gasto' : 'Dentro');
    final puedeEditar = _puedeEditar && esCategoria;

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 12 : 16,
        vertical: 12,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  titulo.isEmpty ? 'Sin categoría' : titulo,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FinanceStatusPill(label: estado, color: color),
              if (puedeEditar)
                PopupMenuButton<String>(
                  tooltip: 'Opciones',
                  padding: EdgeInsets.zero,
                  icon: const Icon(
                    Icons.more_vert,
                    size: 19,
                    color: AppColors.textSecondary,
                  ),
                  onSelected: (accion) {
                    if (accion == 'editar') _abrirEditarPresupuesto(f);
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: 'editar',
                      child: Text('Editar presupuesto'),
                    ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 3,
            children: [
              Text(
                'Real ${_moneda(real)}',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textPrimary,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              Text(
                'Presupuesto ${_moneda(presupuesto)}',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              Text(
                'Desviación ${_moneda(desviacion)}',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: excedido ? AppColors.error : AppColors.success,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: Container(
              height: 6,
              color: const Color(0xFFF1F3F6),
              child: FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: uso,
                child: Container(color: color),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _filaSinPresupuesto(Map<String, dynamic> f, bool compact) {
    final categoria = (f['categoria'] ?? '').toString();
    final subcategoria = (f['subcategoria'] ?? '').toString();
    final titulo = [
      categoria,
      subcategoria,
    ].where((e) => e.isNotEmpty).join(' · ');
    final real = _num(f['real']);
    final id = (f['id_subcategoria_gasto'] as num?)?.toInt();
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 12 : 16,
        vertical: 10,
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  titulo.isEmpty ? 'Sin categoría' : titulo,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                Text(
                  'Gasto real ${_moneda(real)}',
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textSecondary,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          if (_puedeEditar && id != null) ...[
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: () => _abrirEditarPresupuesto({
                'id_subcategoria_gasto': id,
                'subcategoria': subcategoria,
                'categoria': categoria,
                'presupuesto': null,
                'real': real,
              }),
              style: _filterButtonStyle(),
              child: const Text('Presupuestar'),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _abrirEditarPresupuesto(Map<String, dynamic> fila) async {
    final id = (fila['id_subcategoria_gasto'] as num?)?.toInt();
    if (id == null) return;
    final titulo = [
      (fila['categoria'] ?? '').toString(),
      (fila['subcategoria'] ?? '').toString(),
    ].where((e) => e.isNotEmpty).join(' · ');
    final monto = fila['presupuesto'];
    final existente = monto != null;
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _PresupuestoMontoDialog(
        titulo: existente ? 'Editar presupuesto' : 'Presupuestar categoría',
        subtitulo: titulo.isEmpty ? 'Categoría de gasto' : titulo,
        montoActual: existente ? _num(monto) : null,
        puedeEliminar: existente,
        onGuardar: (valor) async {
          final storeId = await _prefs.getIdTienda();
          if (storeId == null) {
            throw const GastosException('No hay una tienda seleccionada.');
          }
          await _service.saveBudgetLine(
            storeId: storeId,
            period: _mes,
            idSubcategoria: id,
            amount: valor,
          );
          await _cargar();
        },
      ),
    );
    if (ok == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            monto == null ? 'Presupuesto guardado' : 'Presupuesto actualizado',
          ),
          backgroundColor: AppColors.success,
        ),
      );
    }
  }

  Future<void> _abrirAgregarCategoria() async {
    final filas = _lista(_presupuesto['filas']);
    final sin = _lista(_presupuesto['sin_presupuesto']);
    final excluir = <int>{
      for (final f in filas)
        if (f['id_subcategoria_gasto'] is num)
          (f['id_subcategoria_gasto'] as num).toInt(),
      for (final f in sin)
        if (f['id_subcategoria_gasto'] is num)
          (f['id_subcategoria_gasto'] as num).toInt(),
    };
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _PresupuestoCategoriaDialog(
        excluir: excluir,
        onGuardar: (idSubcategoria, valor) async {
          final storeId = await _prefs.getIdTienda();
          if (storeId == null) {
            throw const GastosException('No hay una tienda seleccionada.');
          }
          await _service.saveBudgetLine(
            storeId: storeId,
            period: _mes,
            idSubcategoria: idSubcategoria,
            amount: valor,
          );
          await _cargar();
        },
      ),
    );
    if (ok == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Categoría agregada al presupuesto'),
          backgroundColor: AppColors.success,
        ),
      );
    }
  }

  Future<void> _copiarPresupuesto() async {
    if (_copiando) return;
    final storeId = await _prefs.getIdTienda();
    if (storeId == null || !mounted) return;
    setState(() => _copiando = true);
    try {
      final r = await _service.copyBudgetFromPreviousMonth(
        storeId: storeId,
        period: _mes,
      );
      if (!mounted) return;
      final copiadas = _num(r['copiadas']).toInt();
      final lineasOrigen = _num(r['lineas_origen']).toInt();
      final existentes = _num(r['existentes']).toInt();
      final mensaje = copiadas > 0
          ? 'Se copiaron $copiadas líneas del mes anterior'
          : (lineasOrigen == 0
                ? 'El mes anterior no tiene presupuesto para copiar'
                : 'Las $existentes líneas del mes anterior ya existían');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(mensaje),
          backgroundColor: copiadas > 0
              ? AppColors.success
              : AppColors.textSecondary,
        ),
      );
      await _cargar();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('No se pudo copiar: ${errorGastos(e).mensaje}'),
          backgroundColor: AppColors.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _copiando = false);
    }
  }

  // ==================== APROBACIONES ====================

  Widget _tabAprobaciones(bool compact) {
    return ListView(
      padding: EdgeInsets.fromLTRB(compact ? 16 : 24, 4, compact ? 16 : 24, 24),
      children: [
        if (_aprobaciones.isNotEmpty && !_puedeAprobar)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: FinanceCard(
              padding: const EdgeInsets.all(12),
              accent: AppColors.info,
              child: const Row(
                children: [
                  Icon(Icons.lock_outline, size: 18, color: AppColors.info),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Solo el dueño o un superadmin puede aprobar o rechazar estos gastos.',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        FinanceCard(
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Pendientes de aprobación',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${_aprobaciones.length} solicitudes',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (_aprobaciones.isEmpty)
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 8, 16, 22),
                  child: _EstadoVacioFin(
                    icon: Icons.task_alt,
                    title: 'Sin solicitudes pendientes',
                    message:
                        'Los gastos excepcionales que requieran aprobación aparecerán aquí.',
                  ),
                )
              else
                for (var i = 0; i < _aprobaciones.length; i++) ...[
                  if (i > 0)
                    const Divider(
                      height: 1,
                      thickness: 1,
                      color: AppColors.border,
                    ),
                  _filaAprobacion(_aprobaciones[i]),
                ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _filaAprobacion(Map<String, dynamic> a) {
    final fecha = DateTime.tryParse('${a['created_at'] ?? ''}');
    final id = (a['id'] as num?)?.toInt();
    final ocupado = _resolviendoId != null;
    final monto = _num(a['monto']);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const FinanceIconTile(
                icon: Icons.pending_actions,
                accent: AppColors.warning,
                size: 36,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      (a['descripcion'] ?? 'Gasto sin descripción').toString(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        if (fecha != null)
                          DateFormat('dd/MM/yyyy').format(fecha.toLocal()),
                        if ((a['motivo'] ?? '').toString().isNotEmpty)
                          a['motivo'].toString(),
                      ].join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 120),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    _moneda(monto),
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (_puedeAprobar && id != null) ...[
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                OutlinedButton(
                  onPressed: ocupado ? null : () => _resolver(a, 3),
                  style: _filterButtonStyle(),
                  child: const Text('Rechazar'),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: ocupado ? null : () => _resolver(a, 2),
                  style: _primaryButtonStyle(),
                  child: const Text('Aprobar'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _resolver(Map<String, dynamic> a, int estado) async {
    if (_resolviendoId != null) return;
    final id = (a['id'] as num?)?.toInt();
    if (id == null) return;
    setState(() => _resolviendoId = id);
    try {
      await _service.resolveApproval(
        approvalId: id,
        estado: estado,
        motivo: estado == 2
            ? 'Aprobado desde reportes'
            : 'Rechazado desde reportes',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            estado == 2 ? 'Aprobación aceptada' : 'Aprobación rechazada',
          ),
          backgroundColor: AppColors.success,
        ),
      );
      await _cargar();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('No se pudo resolver: ${errorGastos(e).mensaje}'),
          backgroundColor: AppColors.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _resolviendoId = null);
    }
  }

  // ==================== UTILIDADES DE UI ====================

  Widget _vacio(String titulo, String mensaje) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        FinanceCard(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
          child: Column(
            children: [
              const FinanceIconTile(
                icon: Icons.info_outline,
                accent: AppColors.primary,
                size: 52,
              ),
              const SizedBox(height: 12),
              Text(
                titulo,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                mensaje,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 12.5,
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: _cargar,
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('Reintentar'),
                style: _filterButtonStyle(),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _grid(List<Widget> items, {int wideColumns = 3}) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final ancho = constraints.maxWidth;
        final columnas = ancho >= 1000 ? wideColumns : (ancho < 300 ? 1 : 2);
        final filas = <Widget>[];
        for (var i = 0; i < items.length; i += columnas) {
          final fin = i + columnas > items.length ? items.length : i + columnas;
          final tramo = items.sublist(i, fin);
          filas.add(
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var j = 0; j < tramo.length; j++) ...[
                    if (j > 0) const SizedBox(width: 12),
                    Expanded(child: tramo[j]),
                  ],
                ],
              ),
            ),
          );
        }
        return Column(
          children: [
            for (var i = 0; i < filas.length; i++) ...[
              if (i > 0) const SizedBox(height: 12),
              filas[i],
            ],
          ],
        );
      },
    );
  }

  ButtonStyle _primaryButtonStyle() => ElevatedButton.styleFrom(
    backgroundColor: AppColors.primary,
    foregroundColor: Colors.white,
    elevation: 0,
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
    minimumSize: const Size(0, 40),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
  );

  ButtonStyle _filterButtonStyle() => OutlinedButton.styleFrom(
    foregroundColor: AppColors.textPrimary,
    backgroundColor: Colors.white,
    side: const BorderSide(color: AppColors.border),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    minimumSize: const Size(0, 38),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
  );

  ButtonStyle _iconButtonStyle() => IconButton.styleFrom(
    foregroundColor: AppColors.textSecondary,
    backgroundColor: Colors.white,
    side: const BorderSide(color: AppColors.border),
    minimumSize: const Size(40, 40),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
  );

  Color _colorResultado(num valor) =>
      valor >= 0 ? AppColors.success : AppColors.error;

  String _moneda(num valor) => 'CUP ${formatoNumero(valor)}';

  String _pct(num valor) => '${valor.toStringAsFixed(1)}%';

  num _num(dynamic valor) {
    if (valor is num) return valor;
    return num.tryParse('${valor ?? ''}') ?? 0;
  }

  Map<String, dynamic> _mapa(dynamic valor) {
    if (valor is Map<String, dynamic>) return valor;
    if (valor is Map) return Map<String, dynamic>.from(valor);
    return const {};
  }

  List<Map<String, dynamic>> _lista(dynamic valor) {
    if (valor is List) {
      return valor
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(growable: false);
    }
    return const [];
  }
}

class _EstadoVacioFin extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;

  const _EstadoVacioFin({
    required this.icon,
    required this.title,
    required this.message,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
      child: Column(
        children: [
          FinanceIconTile(icon: icon, accent: AppColors.primary, size: 44),
          const SizedBox(height: 9),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

/// Diálogo para fijar o editar el monto de una categoría. Devuelve `true` si
/// guardó; `onGuardar(null)` elimina la línea.
class _PresupuestoMontoDialog extends StatefulWidget {
  final String titulo;
  final String subtitulo;
  final num? montoActual;
  final bool puedeEliminar;
  final Future<void> Function(num? monto) onGuardar;

  const _PresupuestoMontoDialog({
    required this.titulo,
    required this.subtitulo,
    required this.montoActual,
    required this.puedeEliminar,
    required this.onGuardar,
  });

  @override
  State<_PresupuestoMontoDialog> createState() =>
      _PresupuestoMontoDialogState();
}

class _PresupuestoMontoDialogState extends State<_PresupuestoMontoDialog> {
  late final TextEditingController _monto;
  bool _guardando = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _monto = TextEditingController(
      text: widget.montoActual == null
          ? ''
          : widget.montoActual!.toStringAsFixed(2),
    );
  }

  @override
  void dispose() {
    _monto.dispose();
    super.dispose();
  }

  Future<void> _guardar({required bool eliminar}) async {
    if (_guardando) return;
    num? valor;
    if (!eliminar) {
      final parsed = parsearImporte(_monto.text);
      if (parsed.error != null) {
        setState(() => _error = parsed.error);
        return;
      }
      valor = parsed.valor;
    }
    setState(() {
      _guardando = true;
      _error = null;
    });
    try {
      await widget.onGuardar(eliminar ? null : valor);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = errorGastos(e).mensaje;
        _guardando = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.border),
      ),
      titleTextStyle: const TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w700,
        color: AppColors.textPrimary,
      ),
      title: Text(widget.titulo),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.subtitulo,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _monto,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: 'Presupuesto mensual (CUP)',
                border: const OutlineInputBorder(),
                isDense: true,
                errorText: _error,
              ),
              onSubmitted: (_) => _guardar(eliminar: false),
            ),
            const SizedBox(height: 8),
            const Text(
              'Monto en CUP que se compara con el gasto real del mes.',
              style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
            ),
          ],
        ),
      ),
      actions: [
        if (widget.puedeEliminar)
          TextButton(
            onPressed: _guardando ? null : () => _guardar(eliminar: true),
            style: TextButton.styleFrom(foregroundColor: AppColors.error),
            child: const Text('Quitar'),
          ),
        TextButton(
          onPressed: _guardando ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancelar'),
        ),
        ElevatedButton(
          onPressed: _guardando ? null : () => _guardar(eliminar: false),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primary,
            foregroundColor: Colors.white,
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          child: _guardando
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text('Guardar'),
        ),
      ],
    );
  }
}

/// Diálogo para agregar una categoría nueva al presupuesto del mes.
class _PresupuestoCategoriaDialog extends StatefulWidget {
  final Set<int> excluir;
  final Future<void> Function(int idSubcategoria, num monto) onGuardar;

  const _PresupuestoCategoriaDialog({
    required this.excluir,
    required this.onGuardar,
  });

  @override
  State<_PresupuestoCategoriaDialog> createState() =>
      _PresupuestoCategoriaDialogState();
}

class _PresupuestoCategoriaDialogState
    extends State<_PresupuestoCategoriaDialog> {
  final _monto = TextEditingController();
  List<Map<String, dynamic>> _categorias = const [];
  int? _seleccionada;
  bool _cargando = true;
  bool _guardando = false;
  String? _error;
  String? _errorCarga;

  @override
  void initState() {
    super.initState();
    _cargarCategorias();
  }

  @override
  void dispose() {
    _monto.dispose();
    super.dispose();
  }

  Future<void> _cargarCategorias() async {
    setState(() {
      _cargando = true;
      _errorCarga = null;
    });
    try {
      final storeId = await UserPreferencesService().getIdTienda();
      if (storeId == null) {
        throw const GastosException('No hay una tienda seleccionada.');
      }
      final todas = await GastosService().subcategorias(storeId);
      if (!mounted) return;
      setState(() {
        _categorias = todas
            .where((c) => !widget.excluir.contains((c['id'] as num?)?.toInt()))
            .toList(growable: false);
        _cargando = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorCarga = errorGastos(e).mensaje;
        _cargando = false;
      });
    }
  }

  Future<void> _guardar() async {
    if (_guardando) return;
    final id = _seleccionada;
    if (id == null) {
      setState(() => _error = 'Seleccione una categoría');
      return;
    }
    final parsed = parsearImporte(_monto.text);
    if (parsed.error != null) {
      setState(() => _error = parsed.error);
      return;
    }
    setState(() {
      _guardando = true;
      _error = null;
    });
    try {
      await widget.onGuardar(id, parsed.valor!);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = errorGastos(e).mensaje;
        _guardando = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _categorias
        .map(
          (c) => DropdownMenuItem<int>(
            value: (c['id'] as num).toInt(),
            child: Text(
              '${(c['app_nom_categoria_gasto'] as Map?)?['denominacion'] ?? 'Sin categoría'} · ${c['denominacion']}',
              overflow: TextOverflow.ellipsis,
            ),
          ),
        )
        .toList();
    return AlertDialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.border),
      ),
      titleTextStyle: const TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w700,
        color: AppColors.textPrimary,
      ),
      title: const Text('Agregar categoría'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_cargando)
              const Center(child: CircularProgressIndicator())
            else if (_errorCarga != null) ...[
              Text(
                _errorCarga!,
                style: const TextStyle(fontSize: 13, color: AppColors.error),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: _cargarCategorias,
                child: const Text('Reintentar'),
              ),
            ] else if (_categorias.isEmpty)
              const Text(
                'Todas las categorías ya tienen presupuesto en este mes.',
                style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
              )
            else ...[
              DropdownButtonFormField<int>(
                value: _seleccionada,
                isExpanded: true,
                decoration: _inputDecoration('Categoría de gasto'),
                items: items,
                onChanged: (value) => setState(() => _seleccionada = value),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _monto,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: 'Presupuesto mensual (CUP)',
                  border: const OutlineInputBorder(),
                  isDense: true,
                  errorText: _error,
                ),
                onSubmitted: (_) => _guardar(),
              ),
              const SizedBox(height: 8),
              const Text(
                'Monto en CUP que se compara con el gasto real del mes.',
                style: TextStyle(
                  fontSize: 11.5,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _guardando ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancelar'),
        ),
        ElevatedButton(
          onPressed: _guardando || _cargando || _categorias.isEmpty
              ? null
              : _guardar,
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primary,
            foregroundColor: Colors.white,
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          child: _guardando
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text('Guardar'),
        ),
      ],
    );
  }

  InputDecoration _inputDecoration(String label) {
    return InputDecoration(
      labelText: label,
      isDense: true,
      filled: true,
      fillColor: Colors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.primary, width: 1.5),
      ),
    );
  }
}
