import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import '../config/app_colors.dart';
import '../services/financial_dashboard_service.dart';
import '../services/gastos_service.dart';
import '../services/user_preferences_service.dart';
import '../utils/gastos_utils.dart';
import '../widgets/admin_drawer.dart';
import '../widgets/admin_navigation_chrome.dart';
import '../widgets/financial_menu_widget.dart';
import '../widgets/profit_gate.dart';
import '../widgets/store_selector_widget.dart';
import 'finanzas/finance_ui.dart';

/// Dashboard financiero (fase 5).
///
/// Todo sale de `fn_fin_resumen`, `fn_fin_tendencias` y las analíticas que
/// esas fachadas reutilizan. Las cifras se leen con conversión segura a `num`
/// (R8) y el margen bruto usa `margen_bruto_pct` (R9). No se muestra rotación
/// de inventario porque no existe un cálculo real (R2).
class FinancialDashboardScreen extends StatefulWidget {
  const FinancialDashboardScreen({super.key});

  @override
  State<FinancialDashboardScreen> createState() =>
      _FinancialDashboardScreenState();
}

class _FinancialDashboardScreenState extends State<FinancialDashboardScreen> {
  final FinancialDashboardService _service = FinancialDashboardService();
  final UserPreferencesService _prefs = UserPreferencesService();

  static const List<String> _periodos = [
    'today',
    'week',
    'month',
    'quarter',
    'year',
  ];
  static const Map<String, String> _etiquetasPeriodo = {
    'today': 'Hoy',
    'week': 'Esta semana',
    'month': 'Este mes',
    'quarter': 'Este trimestre',
    'year': 'Este año',
  };
  static const List<String> _meses = [
    'ene',
    'feb',
    'mar',
    'abr',
    'may',
    'jun',
    'jul',
    'ago',
    'sep',
    'oct',
    'nov',
    'dic',
  ];

  String _periodo = 'month';
  bool _cargando = true;
  String? _error;
  Map<String, dynamic> _resumen = const {};
  Map<String, dynamic> _tendencias = const {};
  List<Map<String, dynamic>> _productos = const [];
  List<Map<String, dynamic>> _alertas = const [];

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  Future<void> _cargar() async {
    if (mounted) {
      setState(() {
        _cargando = true;
        _error = null;
      });
    }
    try {
      final storeId = await _prefs.getIdTienda();
      if (storeId == null) {
        throw const GastosException(
          'No hay una tienda seleccionada. Elija una tienda para ver el dashboard.',
        );
      }
      final rango = _rangoPeriodo(_periodo);
      final resultados = await Future.wait<dynamic>([
        _service.getProfitAndLoss(
          storeId: storeId,
          startDate: rango['start']!,
          endDate: rango['end']!,
        ),
        _service.getHistoricalTrends(
          storeId: storeId,
          metric: 'utilidad',
          monthsBack: 6,
        ),
        _service.getProductProfitability(
          storeId: storeId,
          period: _periodo,
          limit: 10,
        ),
        _service.getFinancialAlerts(storeId: storeId),
      ]);
      if (!mounted) return;
      final pl = resultados[0] as Map<String, dynamic>;
      if (pl['disponible'] == false) {
        setState(() {
          _error =
              (pl['motivo'] ?? 'No se pudo obtener el estado de resultados')
                  .toString();
          _resumen = const {};
          _tendencias = const {};
          _productos = const [];
          _alertas = const [];
          _cargando = false;
        });
        return;
      }
      setState(() {
        _resumen = pl;
        _tendencias = resultados[1] as Map<String, dynamic>;
        _productos = resultados[2] as List<Map<String, dynamic>>;
        _alertas = resultados[3] as List<Map<String, dynamic>>;
        _cargando = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = errorGastos(e).mensaje;
        _resumen = const {};
        _tendencias = const {};
        _productos = const [];
        _alertas = const [];
        _cargando = false;
      });
    }
  }

  Map<String, String> _rangoPeriodo(String period) {
    final now = DateTime.now();
    late DateTime inicio;
    switch (period) {
      case 'today':
        inicio = DateTime(now.year, now.month, now.day);
        break;
      case 'week':
        inicio = DateTime(
          now.year,
          now.month,
          now.day,
        ).subtract(Duration(days: now.weekday - 1));
        break;
      case 'quarter':
        inicio = DateTime(now.year, ((now.month - 1) ~/ 3) * 3 + 1, 1);
        break;
      case 'year':
        inicio = DateTime(now.year, 1, 1);
        break;
      case 'month':
      default:
        inicio = DateTime(now.year, now.month, 1);
    }
    return {
      'start': _iso(inicio),
      'end': _iso(DateTime(now.year, now.month, now.day)),
    };
  }

  String _iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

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
          compact ? 'Dashboard' : 'Dashboard financiero',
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
        title: 'Dashboard financiero restringido',
        child: _cargando
            ? _buildCargando()
            : RefreshIndicator(
                onRefresh: _cargar,
                child: SingleChildScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: EdgeInsets.fromLTRB(
                    compact ? 16 : 24,
                    compact ? 16 : 24,
                    compact ? 16 : 24,
                    32,
                  ),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1520),
                      child: _error != null
                          ? _buildError()
                          : _buildContenido(compact),
                    ),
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
              icon: Icons.insights_outlined,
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
              'Cargando dashboard financiero',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Calculando ingresos, costos y gastos del periodo…',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildError() {
    return FinanceCard(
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
            'No se pudo cargar el dashboard',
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
    );
  }

  Widget _buildContenido(bool compact) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildControles(compact),
        if (_alertas.isNotEmpty) ...[
          const SizedBox(height: 14),
          _buildAlertas(),
        ],
        const SizedBox(height: 16),
        _buildKpis(compact),
        const SizedBox(height: 20),
        LayoutBuilder(
          builder: (context, constraints) {
            final ancho = constraints.maxWidth >= 1000;
            if (ancho) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 6, child: _buildEstadoResultados(compact)),
                  const SizedBox(width: 16),
                  Expanded(flex: 4, child: _buildComposicionGastos(compact)),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildEstadoResultados(compact),
                const SizedBox(height: 16),
                _buildComposicionGastos(compact),
              ],
            );
          },
        ),
        const SizedBox(height: 24),
        _buildAnalisisGastos(compact),
        const SizedBox(height: 24),
        _buildTendencias(compact),
        const SizedBox(height: 24),
        _buildProductos(compact),
      ],
    );
  }

  // ==================== CONTROLES ====================

  Widget _buildControles(bool compact) {
    final rango = _rangoPeriodo(_periodo);
    final selector = DropdownButtonFormField<String>(
      value: _periodo,
      isExpanded: true,
      decoration: _inputDecoration('Periodo'),
      items: _periodos
          .map(
            (p) => DropdownMenuItem(
              value: p,
              child: Text(_etiquetasPeriodo[p] ?? p),
            ),
          )
          .toList(),
      onChanged: (value) {
        if (value == null || value == _periodo) return;
        setState(() => _periodo = value);
        _cargar();
      },
    );
    final refrescar = IconButton(
      tooltip: 'Actualizar',
      onPressed: _cargando ? null : _cargar,
      icon: const Icon(Icons.refresh, size: 20),
      style: _iconButtonStyle(),
    );
    final titulo = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Estado de resultados',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          'Del ${_fechaCorta(rango['start']!)} al ${_fechaCorta(rango['end']!)}',
          style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
        ),
      ],
    );

    if (compact) {
      return FinanceCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            titulo,
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: selector),
                const SizedBox(width: 8),
                refrescar,
              ],
            ),
          ],
        ),
      );
    }
    return FinanceCard(
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          Expanded(child: titulo),
          const SizedBox(width: 12),
          SizedBox(width: 190, child: selector),
          const SizedBox(width: 8),
          refrescar,
        ],
      ),
    );
  }

  String _fechaCorta(String iso) {
    final d = DateTime.tryParse(iso);
    if (d == null) return iso;
    return '${d.day.toString().padLeft(2, '0')}/'
        '${d.month.toString().padLeft(2, '0')}/${d.year}';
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

  ButtonStyle _primaryButtonStyle() => ElevatedButton.styleFrom(
    backgroundColor: AppColors.primary,
    foregroundColor: Colors.white,
    elevation: 0,
    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
  );

  ButtonStyle _iconButtonStyle() => IconButton.styleFrom(
    foregroundColor: AppColors.textSecondary,
    backgroundColor: Colors.white,
    side: const BorderSide(color: AppColors.border),
    minimumSize: const Size(42, 42),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
  );

  // ==================== ALERTAS ====================

  Widget _buildAlertas() {
    return FinanceCard(
      accent: AppColors.warning,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: AppColors.warning),
              SizedBox(width: 8),
              Text(
                'Alertas financieras',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ..._alertas
              .take(3)
              .map(
                (a) => Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    '• ${a['mensaje'] ?? a['message'] ?? 'Alerta financiera'}',
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
              ),
        ],
      ),
    );
  }

  // ==================== KPIs ====================

  Widget _buildKpis(bool compact) {
    final ingresos = _num(_resumen['revenue']);
    final utilidadBruta = _num(_resumen['gross_profit']);
    final gastos = _num(_resumen['expenses']);
    final utilidadNeta = _num(_resumen['net_profit']);
    final margenBruto = _num(_resumen['gross_margin']);
    final margenNeto = _num(_resumen['net_margin']);
    final razonGastos = ingresos > 0 ? gastos / ingresos * 100 : 0.0;
    final valorSize = compact ? 19.0 : 24.0;

    final tarjetas = [
      FinanceKpiCard(
        label: 'Ingresos',
        value: formatoNumero(ingresos),
        icon: Icons.trending_up,
        accent: AppColors.primary,
        valueColor: AppColors.primary,
        caption: 'CUP · Ventas del periodo',
        valueSize: valorSize,
      ),
      FinanceKpiCard(
        label: 'Utilidad bruta',
        value: formatoNumero(utilidadBruta),
        icon: Icons.account_balance_outlined,
        accent: _colorResultado(utilidadBruta),
        valueColor: _colorResultado(utilidadBruta),
        caption: 'CUP · Margen bruto ${_pct(margenBruto)}',
        valueSize: valorSize,
      ),
      FinanceKpiCard(
        label: 'Gastos del periodo',
        value: formatoNumero(gastos),
        icon: Icons.receipt_long_outlined,
        accent: AppColors.warning,
        valueColor: AppColors.warning,
        caption: ingresos > 0
            ? 'CUP · ${_pct(razonGastos)} de los ingresos'
            : 'CUP · Sin ingresos en el periodo',
        valueSize: valorSize,
      ),
      FinanceKpiCard(
        label: 'Utilidad neta',
        value: formatoNumero(utilidadNeta),
        icon: Icons.account_balance_wallet_outlined,
        accent: _colorResultado(utilidadNeta),
        valueColor: _colorResultado(utilidadNeta),
        caption: 'CUP · Margen neto ${_pct(margenNeto)}',
        valueSize: valorSize,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final ancho = constraints.maxWidth;
        final columnas = ancho >= 1000 ? 4 : (ancho < 300 ? 1 : 2);
        if (columnas == 4) {
          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < tarjetas.length; i++) ...[
                  if (i > 0) const SizedBox(width: 12),
                  Expanded(child: tarjetas[i]),
                ],
              ],
            ),
          );
        }
        if (columnas == 1) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < tarjetas.length; i++) ...[
                if (i > 0) const SizedBox(height: 10),
                tarjetas[i],
              ],
            ],
          );
        }
        return Column(
          children: [
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: tarjetas[0]),
                  const SizedBox(width: 10),
                  Expanded(child: tarjetas[1]),
                ],
              ),
            ),
            const SizedBox(height: 10),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: tarjetas[2]),
                  const SizedBox(width: 10),
                  Expanded(child: tarjetas[3]),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  // ==================== ESTADO DE RESULTADOS ====================

  Widget _buildEstadoResultados(bool compact) {
    final ingresos = _num(_resumen['revenue']);
    final costo = _num(_resumen['cost_of_goods_sold']);
    final gastosCv = _num(_resumen['cost_of_sales_expenses']);
    final utilidadBruta = _num(_resumen['gross_profit']);
    final distribucion = _num(_resumen['distribution_expenses']);
    final administracion = _num(_resumen['administrative_expenses']);
    final otros = _num(_resumen['other_operating_expenses']);
    final utilidadOperativa = _num(_resumen['operating_profit']);
    final noOperativos = _num(_resumen['non_operating_expenses']);
    final utilidadNeta = _num(_resumen['net_profit']);
    final rango = _rangoPeriodo(_periodo);

    return FinanceCard(
      accent: AppColors.primary,
      padding: EdgeInsets.all(compact ? 14 : 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Estado de resultados',
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            'Del ${_fechaCorta(rango['start']!)} al ${_fechaCorta(rango['end']!)} · CUP',
            style: const TextStyle(
              fontSize: 11.5,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 12),
          _plRow(
            'Ingresos',
            ingresos,
            compact: compact,
            bold: true,
            color: AppColors.success,
          ),
          _plRow('− Costo de ventas (inventario)', costo, compact: compact),
          _plRow(
            '− Gastos operativos de costo de ventas',
            gastosCv,
            compact: compact,
          ),
          _plDivider(),
          _plRow(
            'Utilidad bruta',
            utilidadBruta,
            compact: compact,
            bold: true,
            color: _colorResultado(utilidadBruta),
            margen: _num(_resumen['gross_margin']),
          ),
          _plRow(
            '− Gastos de distribución y venta',
            distribucion,
            compact: compact,
          ),
          _plRow(
            '− Gastos de administración',
            administracion,
            compact: compact,
          ),
          _plRow('− Otros gastos operativos', otros, compact: compact),
          _plDivider(),
          _plRow(
            'Utilidad operativa',
            utilidadOperativa,
            compact: compact,
            bold: true,
            color: _colorResultado(utilidadOperativa),
            margen: _num(_resumen['operating_margin']),
          ),
          _plRow('− Gastos no operativos', noOperativos, compact: compact),
          _plDivider(),
          _plRow(
            'Utilidad neta',
            utilidadNeta,
            compact: compact,
            bold: true,
            color: _colorResultado(utilidadNeta),
            margen: _num(_resumen['net_margin']),
          ),
          const SizedBox(height: 8),
          const Text(
            'Los gastos con función «Costo de ventas» se restan antes de la utilidad bruta. '
            'Los no operativos se restan una sola vez, sin importar su función.',
            style: TextStyle(fontSize: 10.5, color: AppColors.textLight),
          ),
        ],
      ),
    );
  }

  Widget _plDivider() => const Padding(
    padding: EdgeInsets.symmetric(vertical: 4),
    child: Divider(height: 1, thickness: 1, color: AppColors.border),
  );

  Widget _plRow(
    String label,
    num value, {
    required bool compact,
    bool bold = false,
    Color? color,
    num? margen,
  }) {
    final amountColor = color ?? AppColors.textPrimary;
    final labelColor = bold ? AppColors.textPrimary : AppColors.textSecondary;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: bold ? 6 : 4.5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: bold ? 13.5 : 12.5,
                fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
                color: labelColor,
                height: 1.25,
              ),
            ),
          ),
          const SizedBox(width: 10),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: compact ? 132 : 200),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    _moneda(value),
                    style: TextStyle(
                      fontSize: bold ? 14 : 13,
                      fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
                      color: amountColor,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                if (margen != null)
                  Text(
                    'Margen ${_pct(margen)}',
                    style: const TextStyle(
                      fontSize: 10,
                      color: AppColors.textSecondary,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ==================== COMPOSICIÓN DE GASTOS ====================

  Widget _buildComposicionGastos(bool compact) {
    final total = _num(_resumen['expenses']);
    final datos = <(String, num, Color)>[
      (
        'Costo de ventas',
        _num(_resumen['cost_of_sales_expenses']),
        AppColors.warning,
      ),
      (
        'Distribución y venta',
        _num(_resumen['distribution_expenses']),
        AppColors.info,
      ),
      (
        'Administración',
        _num(_resumen['administrative_expenses']),
        AppColors.primary,
      ),
      (
        'Otros operativos',
        _num(_resumen['other_operating_expenses']),
        AppColors.textSecondary,
      ),
      (
        'No operativos',
        _num(_resumen['non_operating_expenses']),
        AppColors.error,
      ),
    ].where((e) => e.$2 > 0).toList();

    if (total <= 0 || datos.isEmpty) {
      return FinanceCard(
        padding: EdgeInsets.all(compact ? 16 : 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Composición de gastos',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              'Por función · CUP',
              style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
            ),
            const SizedBox(height: 20),
            const Center(
              child: FinanceIconTile(
                icon: Icons.pie_chart_outline,
                accent: AppColors.primary,
                size: 52,
              ),
            ),
            const SizedBox(height: 10),
            const Center(
              child: Text(
                'Sin gastos registrados en el periodo',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
            const SizedBox(height: 4),
            const Center(
              child: Text(
                'Cuando registre gastos verá su composición por función.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
            ),
          ],
        ),
      );
    }

    final secciones = [
      for (final d in datos)
        PieChartSectionData(
          value: d.$2.toDouble(),
          color: d.$3,
          radius: 28,
          showTitle: false,
        ),
    ];

    return FinanceCard(
      padding: EdgeInsets.all(compact ? 14 : 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Composición de gastos',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 2),
          const Text(
            'Por función · CUP',
            style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
          ),
          const SizedBox(height: 14),
          Center(
            child: SizedBox(
              width: 168,
              height: 168,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  PieChart(
                    PieChartData(
                      sections: secciones,
                      sectionsSpace: 2,
                      centerSpaceRadius: 48,
                      startDegreeOffset: -90,
                    ),
                  ),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        'GASTOS',
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.8,
                          color: AppColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          formatoNumero(total),
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textPrimary,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      const Text(
                        'CUP',
                        style: TextStyle(
                          fontSize: 9.5,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          for (final d in datos) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      color: d.$3,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      d.$1,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _moneda(d.$2),
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 2),
          Text(
            'Total de gastos del periodo: ${_moneda(total)}',
            style: const TextStyle(fontSize: 11, color: AppColors.textLight),
          ),
        ],
      ),
    );
  }

  // ==================== ANÁLISIS POR DIMENSIONES ====================

  Widget _buildAnalisisGastos(bool compact) {
    final tarjetas = [
      _dimensionCard(
        'Por naturaleza',
        '¿Qué se gastó?',
        _resumen['expenses_by_nature'],
        _etiquetaNaturaleza,
        AppColors.info,
      ),
      _dimensionCard(
        'Por función',
        '¿Para qué?',
        _resumen['expenses_by_function'],
        _etiquetaFuncion,
        AppColors.primary,
      ),
      _dimensionCard(
        'Fijos vs variables',
        '¿Cambia con las ventas?',
        _resumen['expenses_by_behavior'],
        _etiquetaComportamiento,
        AppColors.warning,
      ),
      _dimensionCard(
        'Operativos vs no operativos',
        'Relación con la operación',
        _resumen['expenses_by_relation'],
        _etiquetaRelacion,
        AppColors.success,
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FinanceSectionHeader(
          title: 'Análisis de gastos',
          subtitle: compact
              ? 'Cuatro dimensiones · mismo total'
              : 'Cuatro dimensiones · cada una suma el mismo gasto del periodo',
        ),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            final dos = constraints.maxWidth >= 900;
            final ancho = dos
                ? (constraints.maxWidth - 14) / 2
                : constraints.maxWidth;
            return Wrap(
              spacing: 14,
              runSpacing: 14,
              children: [
                for (final t in tarjetas) SizedBox(width: ancho, child: t),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _dimensionCard(
    String titulo,
    String subtitulo,
    dynamic raw,
    String Function(String?) etiqueta,
    Color accent,
  ) {
    final filas = _lista(raw);
    return FinanceCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            titulo,
            style: const TextStyle(
              fontSize: 14,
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
          const SizedBox(height: 12),
          if (filas.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'Sin gastos en el periodo',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
            )
          else
            for (final f in filas) _dimensionRow(f, etiqueta, accent),
        ],
      ),
    );
  }

  Widget _dimensionRow(
    Map<String, dynamic> fila,
    String Function(String?) etiqueta,
    Color accent,
  ) {
    final clave = fila['clave']?.toString();
    final monto = _num(fila['monto']);
    final porcentaje = _num(fila['porcentaje']).toDouble().clamp(0.0, 100.0);
    return Padding(
      padding: const EdgeInsets.only(bottom: 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  etiqueta(clave),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                formatoNumero(monto),
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 42,
                child: Text(
                  '${porcentaje.toStringAsFixed(1)}%',
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textSecondary,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: Container(
              height: 5,
              color: const Color(0xFFF1F3F6),
              child: FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: porcentaje / 100,
                child: Container(color: accent),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ==================== TENDENCIAS ====================

  Widget _buildTendencias(bool compact) {
    final series = _lista(_tendencias['serie']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FinanceSectionHeader(
          title: 'Tendencia de los últimos meses',
          subtitle: compact
              ? 'Utilidad neta después de costo de ventas y gastos'
              : 'Utilidad neta después de costo de ventas y gastos confirmados · CUP',
        ),
        const SizedBox(height: 12),
        if (_tendencias['disponible'] == false)
          FinanceCard(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                const Icon(Icons.error_outline, color: AppColors.error),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'No se pudo cargar la tendencia: ${_tendencias['motivo'] ?? ''}',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                TextButton(onPressed: _cargar, child: const Text('Reintentar')),
              ],
            ),
          )
        else if (series.isEmpty)
          const FinanceCard(
            padding: EdgeInsets.all(20),
            child: Text(
              'Sin historial mensual para la tienda.',
              style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
            ),
          )
        else
          FinanceCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (var i = 0; i < series.length; i++) ...[
                  if (i > 0)
                    const Divider(
                      height: 1,
                      thickness: 1,
                      color: AppColors.border,
                    ),
                  _trendRow(series[i], series, compact),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _trendRow(
    Map<String, dynamic> fila,
    List<Map<String, dynamic>> series,
    bool compact,
  ) {
    final utilidad = _num(fila['utilidad']);
    final ventas = _num(fila['ventas']);
    final costo = _num(fila['costo_ventas']);
    final gastos = _num(fila['gastos']);
    var maxAbs = 0.0;
    for (final s in series) {
      final v = _num(s['utilidad']).abs().toDouble();
      if (v > maxAbs) maxAbs = v;
    }
    final color = _colorResultado(utilidad);
    final metaStyle = const TextStyle(
      fontSize: 11,
      color: AppColors.textSecondary,
    );
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 12 : 16,
        vertical: 12,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(
                width: 74,
                child: Text(
                  _mesCorto(fila['mes']?.toString()),
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: Container(
                    height: 7,
                    color: const Color(0xFFF1F3F6),
                    child: FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: maxAbs > 0
                          ? (utilidad.abs() / maxAbs)
                                .toDouble()
                                .clamp(0.0, 1.0)
                                .toDouble()
                          : 0,
                      child: Container(color: color),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 140),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    _moneda(utilidad),
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: color,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Wrap(
            spacing: 12,
            runSpacing: 2,
            children: [
              Text('Ventas ${_moneda(ventas)}', style: metaStyle),
              Text('Costo ${_moneda(costo)}', style: metaStyle),
              Text('Gastos ${_moneda(gastos)}', style: metaStyle),
            ],
          ),
        ],
      ),
    );
  }

  String _mesCorto(String? mes) {
    if (mes == null || mes.length < 7) return mes ?? '—';
    final y = mes.substring(0, 4);
    final m = int.tryParse(mes.substring(5, 7));
    if (m == null || m < 1 || m > 12) return mes;
    return '${_meses[m - 1]} $y';
  }

  // ==================== PRODUCTOS ====================

  Widget _buildProductos(bool compact) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FinanceSectionHeader(
          title: 'Productos más rentables',
          subtitle: '${_productos.length} en el periodo',
        ),
        const SizedBox(height: 12),
        FinanceCard(
          padding: EdgeInsets.zero,
          child: _productos.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 26,
                  ),
                  child: Column(
                    children: [
                      const FinanceIconTile(
                        icon: Icons.inventory_2_outlined,
                        accent: AppColors.primary,
                        size: 48,
                      ),
                      const SizedBox(height: 10),
                      const Text(
                        'No hay datos de rentabilidad disponibles',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Registre ventas con costo para ver el ranking.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                )
              : Column(
                  children: [
                    for (var i = 0; i < _productos.length; i++) ...[
                      if (i > 0)
                        const Divider(
                          height: 1,
                          thickness: 1,
                          color: AppColors.border,
                        ),
                      _productRow(_productos[i], i + 1, compact),
                    ],
                  ],
                ),
        ),
      ],
    );
  }

  Widget _productRow(Map<String, dynamic> p, int posicion, bool compact) {
    final nombre =
        (p['nombre_producto'] ?? p['producto_nombre'] ?? 'Producto $posicion')
            .toString();
    final ganancia = _num(p['ganancia_cup'] ?? p['ganancia_total']);
    final porcentaje = _num(p['porcentaje_ganancia_cup']);
    final color = _colorResultado(ganancia);
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 12 : 16,
        vertical: 11,
      ),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              '$posicion',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: AppColors.primary,
              ),
            ),
          ),
          const SizedBox(width: 10),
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
                  'Margen ${_pct(porcentaje)}',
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
            constraints: const BoxConstraints(maxWidth: 140),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(
                _moneda(ganancia),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: color,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ==================== ETIQUETAS Y UTILIDADES ====================

  String _etiquetaNaturaleza(String? clave) {
    switch (clave) {
      case 'personal':
        return 'Personal';
      case 'materiales':
        return 'Materiales';
      case 'transporte':
        return 'Transporte';
      case 'publicidad':
        return 'Publicidad';
      case 'depreciacion':
        return 'Depreciación';
      case 'otros':
        return 'Otros';
      default:
        return clave ?? 'Otros';
    }
  }

  String _etiquetaFuncion(String? clave) {
    switch (clave) {
      case 'costo_ventas':
        return 'Costo de ventas';
      case 'venta':
        return 'Distribución y venta';
      case 'administracion':
        return 'Administración';
      case 'otros':
        return 'Otros';
      default:
        return clave ?? 'Otros';
    }
  }

  String _etiquetaComportamiento(String? clave) {
    switch (clave) {
      case 'fijo':
        return 'Fijos';
      case 'variable':
        return 'Variables';
      default:
        return clave ?? 'Variables';
    }
  }

  String _etiquetaRelacion(String? clave) {
    switch (clave) {
      case 'operativo':
        return 'Operativos';
      case 'no_operativo':
        return 'No operativos';
      default:
        return clave ?? 'Operativos';
    }
  }

  Color _colorResultado(num valor) =>
      valor >= 0 ? AppColors.success : AppColors.error;

  String _moneda(num valor) => 'CUP ${formatoNumero(valor)}';

  String _pct(num valor) => '${valor.toStringAsFixed(1)}%';

  num _num(dynamic valor) {
    if (valor is num) return valor;
    return num.tryParse('${valor ?? ''}') ?? 0;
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
