import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../config/app_colors.dart';
import '../services/financial_reports_service.dart';
import '../services/permissions_service.dart';
import '../services/user_preferences_service.dart';
import '../utils/navigation_guard.dart';
import '../widgets/admin_ui/admin_ui.dart';
import '../widgets/financial_menu_widget.dart';
import '../widgets/profit_gate.dart';
import '../widgets/store_selector_widget.dart';
import '../widgets/admin_navigation_chrome.dart';
import '../widgets/admin_drawer.dart';

/// Reportes financieros.
///
/// Reescrita en la fase 5 del plan `docs/planes/vistas-mock/PLAN.md`:
/// - Rentabilidad: resumen real + top y productos con pérdida.
/// - Proyecciones: **Disponible** (dato), **Compromisos** (dato, con semáforo
///   por moneda) y **Tendencia** (rango pesimista/base/optimista, marcado
///   ESTIMADO). Nunca un importe proyectado único.
/// - Presupuesto: por centro/tipo con desviación.
/// - Aprobaciones: pendientes reales de `app_cont_aprobacion_gastos`.
class FinancialReportsScreen extends StatefulWidget {
  const FinancialReportsScreen({super.key});

  @override
  State<FinancialReportsScreen> createState() => _FinancialReportsScreenState();
}

class _FinancialReportsScreenState extends State<FinancialReportsScreen>
    with SingleTickerProviderStateMixin {
  final FinancialReportsService _service = FinancialReportsService();
  final NumberFormat _dinero = NumberFormat('#,##0.00', 'es');
  late final TabController _tabs;

  bool _cargando = true;
  Map<String, dynamic> _rentabilidad = const {};
  Map<String, dynamic> _flujo = const {};
  Map<String, dynamic> _presupuesto = const {};
  List<Map<String, dynamic>> _aprobaciones = const [];
  bool _puedeAprobar = false;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 4, vsync: this);
    _cargar();
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _cargar() async {
    setState(() => _cargando = true);
    final storeId = await UserPreferencesService().getIdTienda();
    if (storeId == null) {
      if (mounted) setState(() => _cargando = false);
      return;
    }

    final ahora = DateTime.now();
    final inicioMes = DateTime(ahora.year, ahora.month, 1);
    final desde = inicioMes.toIso8601String().split('T')[0];
    final hasta = ahora.toIso8601String().split('T')[0];
    final periodo = '${ahora.year}-${ahora.month.toString().padLeft(2, '0')}';

    final resultados = await Future.wait([
      _service.generateProfitabilityReport(
        storeId: storeId,
        startDate: desde,
        endDate: hasta,
      ),
      _service.generateCashFlowProjections(storeId: storeId, monthsAhead: 6),
      _service.getBudgetVarianceAnalysis(storeId: storeId, period: periodo),
      _service.getPendingApprovals(storeId: storeId),
    ]);
    final puedeAprobar =
        await NavigationGuard.canPerformAction('financial.approve') ||
        await PermissionsService().isSuperAdmin();

    if (!mounted) return;
    setState(() {
      _rentabilidad = resultados[0] as Map<String, dynamic>;
      _flujo = resultados[1] as Map<String, dynamic>;
      _presupuesto = resultados[2] as Map<String, dynamic>;
      _aprobaciones = resultados[3] as List<Map<String, dynamic>>;
      _puedeAprobar = puedeAprobar;
      _cargando = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        title: const Text('Reportes Financieros'),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        actions: const [
          const EndDrawerButton(),
          AppBarStoreSelectorWidget(),
          FinancialMenuWidget(),
          SizedBox(width: 8),
        ],
        bottom: TabBar(
          controller: _tabs,
          indicatorColor: Colors.white,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white70,
          isScrollable: true,
          tabs: const [
            Tab(text: 'Rentabilidad'),
            Tab(text: 'Proyecciones'),
            Tab(text: 'Presupuesto'),
            Tab(text: 'Aprobaciones'),
          ],
        ),
      ),
      endDrawer: const AdminDrawer(),
      body: ProfitGate(
        title: 'Reportes financieros restringidos',
        child: _cargando
            ? const Center(child: CircularProgressIndicator())
            : RefreshIndicator(
                onRefresh: _cargar,
                child: TabBarView(
                  controller: _tabs,
                  children: [
                    _tabRentabilidad(),
                    _tabProyecciones(),
                    _tabPresupuesto(),
                    _tabAprobaciones(),
                  ],
                ),
              ),
      ),
    );
  }

  // ==================== RENTABILIDAD ====================

  Widget _tabRentabilidad() {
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

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final columnas = constraints.maxWidth >= 900 ? 4 : 2;
            final ancho =
                (constraints.maxWidth - (columnas - 1) * 12) / columnas;
            final tarjetas = [
              KpiCard(
                label: 'Ingresos',
                value: _moneda(_num(resumen['ingresos'])),
                note: 'Periodo actual',
                accent: AppColors.success,
                icon: Icons.trending_up,
              ),
              KpiCard(
                label: 'Costo de ventas',
                value: _moneda(_num(resumen['costo_ventas'])),
                note: 'Costo de lo vendido',
                accent: AppColors.warning,
                icon: Icons.inventory_2_outlined,
              ),
              KpiCard(
                label: 'Gastos',
                value: _moneda(_num(resumen['gastos'])),
                note: 'Registrados en el periodo',
                accent: AppColors.info,
                icon: Icons.receipt_long_outlined,
              ),
              KpiCard(
                label: 'Utilidad neta',
                value: _moneda(_num(resumen['utilidad_neta'])),
                note: 'Margen ${_num(resumen['margen_pct']).toStringAsFixed(1)}%',
                accent: AppColors.primary,
                icon: Icons.account_balance_wallet_outlined,
              ),
            ];
            return Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final t in tarjetas) SizedBox(width: ancho, child: t),
              ],
            );
          },
        ),
        const SizedBox(height: 16),
        PanelSeccion(
          title: 'Productos más rentables',
          subtitle: '${top.length} con utilidad positiva',
          child: top.isEmpty
              ? const EstadoVacio(
                  compact: true,
                  icon: Icons.inventory_2_outlined,
                  title: 'Sin productos con utilidad',
                  message: 'Registra ventas y costos para ver el ranking.',
                )
              : Column(
                  children: [
                    for (var i = 0; i < top.length; i++) ...[
                      if (i > 0) const Divider(height: 1),
                      _filaProducto(top[i], color: AppColors.success),
                    ],
                  ],
                ),
        ),
        const SizedBox(height: 16),
        PanelSeccion(
          title: 'Productos con pérdida',
          subtitle: '${negativos.length} en negativo',
          child: negativos.isEmpty
              ? const EstadoVacio(
                  compact: true,
                  icon: Icons.check_circle_outline,
                  title: 'Ningún producto en pérdida',
                  message: 'Todos los productos vendidos cubren su costo.',
                )
              : Column(
                  children: [
                    for (var i = 0; i < negativos.length; i++) ...[
                      if (i > 0) const Divider(height: 1),
                      _filaProducto(negativos[i], color: AppColors.error),
                    ],
                  ],
                ),
        ),
        const SizedBox(height: 16),
        PanelSeccion(
          title: 'Rentabilidad por producto vendido',
          subtitle: '${lista.length} en el periodo',
          child: lista.isEmpty
              ? const EstadoVacio(
                  compact: true,
                  icon: Icons.bar_chart,
                  title: 'Sin ventas en el periodo',
                  message: 'Cuando haya ventas aparecerá el detalle por producto.',
                )
              : Column(
                  children: [
                    for (var i = 0; i < lista.length; i++) ...[
                      if (i > 0) const Divider(height: 1),
                      _filaProductoVendido(lista[i]),
                    ],
                  ],
                ),
        ),
        const SizedBox(height: 16),
        Text(
          'Margen configurado: ${_num(margen['productos_con_margen']).toInt()} '
          'productos · promedio ${_num(margen['margen_promedio']).toStringAsFixed(1)}%',
          style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
        ),
        const SizedBox(height: 24),
      ],
    );
  }

  Widget _filaProducto(Map<String, dynamic> p, {required Color color}) {
    final nombre =
        (p['producto_nombre'] ?? p['nombre_producto'] ?? 'Producto').toString();
    final monto = _num(p['utilidad_bruta_cup'] ?? p['ganancia_cup'] ?? p['perdida_total']);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              nombre,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, color: Color(0xFF1F2937)),
            ),
          ),
          Text(
            _moneda(monto),
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _filaProductoVendido(Map<String, dynamic> p) {
    final nombre =
        (p['nombre_producto'] ?? p['producto_nombre'] ?? 'Producto').toString();
    final ganancia = _num(p['ganancia_cup']);
    final porcentaje = _num(p['porcentaje_ganancia_cup']);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  nombre,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      const TextStyle(fontSize: 13, color: Color(0xFF1F2937)),
                ),
                Text(
                  'Venta ${_moneda(_num(p['precio_venta_cup']))} · '
                  'costo ${_moneda(_num(p['precio_costo_cup']))}',
                  style: const TextStyle(
                      fontSize: 11, color: Color(0xFF6B7280)),
                ),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                _moneda(ganancia),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: ganancia >= 0 ? AppColors.success : AppColors.error,
                ),
              ),
              Text(
                '${porcentaje.toStringAsFixed(1)}%',
                style: const TextStyle(
                    fontSize: 11, color: Color(0xFF6B7280)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ==================== PROYECCIONES ====================

  Widget _tabProyecciones() {
    if (_flujo['disponible'] == false) {
      return _vacio(
        'Sin datos de caja',
        (_flujo['motivo'] ?? 'La tienda no tiene caja ni compromisos')
            .toString(),
      );
    }

    final disponible = _lista(_mapa(_flujo['disponible'])['totales_por_moneda']);
    final compromisos = _lista(_flujo['compromisos']);
    final tendencia = _mapa(_flujo['tendencia']);
    final rango = _mapa(tendencia['rango']);

    // Disponible por moneda, para el semáforo (nunca se suma CUP con USD).
    // `fn_fdi_reporte_caja` devuelve por moneda: saldo, reservado, disponible.
    final disponiblePorMoneda = <String, double>{};
    for (final d in disponible) {
      final moneda = (d['moneda'] ?? 'CUP').toString();
      disponiblePorMoneda[moneda] = (disponiblePorMoneda[moneda] ?? 0) +
          _num(d['disponible'] ?? d['saldo']);
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        PanelSeccion(
          title: 'Disponible hoy',
          subtitle: 'Dato real de caja, por moneda',
          child: disponible.isEmpty
              ? const EstadoVacio(
                  compact: true,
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
        PanelSeccion(
          title: 'Compromisos próximos',
          subtitle: '${compromisos.length} con fecha y acreedor · dato exacto',
          child: compromisos.isEmpty
              ? const EstadoVacio(
                  compact: true,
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
        PanelSeccion(
          title: 'Tendencia',
          subtitle: 'Rango de los últimos meses · ESTIMADO',
          trailing: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: AppColors.warning.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(6),
            ),
            child: const Text(
              'ESTIMADO',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: AppColors.warning,
                letterSpacing: 0.5,
              ),
            ),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: _bloqueRango(
                      'Pesimista',
                      _num(rango['pesimista']),
                      AppColors.error,
                    ),
                  ),
                  Expanded(
                    child: _bloqueRango(
                      'Base',
                      _num(rango['base']),
                      AppColors.primary,
                    ),
                  ),
                  Expanded(
                    child: _bloqueRango(
                      'Optimista',
                      _num(rango['optimista']),
                      AppColors.success,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                'Método: ${tendencia['metodo'] ?? 'histórico'} · '
                '${tendencia['meses'] ?? 3} meses. No es una promesa: es el '
                'rango observado. Los compromisos de arriba son el dato que '
                'evita un impago.',
                style: const TextStyle(
                    fontSize: 11, color: AppColors.textSecondary),
              ),
            ],
            ),
        ),
        if (_aprobaciones.isNotEmpty && !_puedeAprobar) ...[
          const SizedBox(height: 8),
          const Text(
            'Solo el dueño o un superadmin puede aprobar o rechazar estos gastos.',
            style: TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
          ),
        ],
        const SizedBox(height: 24),
      ],
    );
  }

  Widget _filaMoneda(Map<String, dynamic> d) {
    final moneda = (d['moneda'] ?? 'CUP').toString();
    final disponibleMoneda = _num(d['disponible'] ?? d['saldo']);
    final saldo = _num(d['saldo']);
    final reservado = _num(d['reservado']);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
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
                      color: Color(0xFF1F2937)),
                ),
                Text(
                  'Saldo ${_moneda(saldo)} · reservado ${_moneda(reservado)}',
                  style: const TextStyle(
                      fontSize: 11, color: Color(0xFF6B7280)),
                ),
              ],
            ),
          ),
          Text(
            _moneda(disponibleMoneda),
            style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: Color(0xFF1F2937)),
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
      padding: const EdgeInsets.symmetric(vertical: 10),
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
                  style:
                      const TextStyle(fontSize: 13, color: Color(0xFF1F2937)),
                ),
                Text(
                  [
                    if (fecha != null)
                      DateFormat('dd/MM/yyyy').format(fecha.toLocal()),
                    if ((c['documento'] ?? '').toString().isNotEmpty)
                      c['documento'].toString(),
                    (c['origen'] ?? '').toString(),
                  ].where((e) => e.isNotEmpty).join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 11, color: Color(0xFF6B7280)),
                ),
              ],
            ),
          ),
          Text(
            '${_moneda(monto)} $moneda',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: alcanza ? Color(0xFF1F2937) : AppColors.error,
            ),
          ),
        ],
      ),
    );
  }

  Widget _bloqueRango(String etiqueta, num valor, Color color) {
    return Column(
      children: [
        Text(
          etiqueta.toUpperCase(),
          style: const TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w600,
            color: AppColors.textSecondary,
            letterSpacing: 0.4,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          _moneda(valor),
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      ],
    );
  }

  // ==================== PRESUPUESTO ====================

  Widget _tabPresupuesto() {
    if (_presupuesto['disponible'] == false) {
      return _vacio(
        'Sin presupuesto definido',
        (_presupuesto['motivo'] ??
                'Crea una línea de presupuesto para comparar con el gasto real')
            .toString(),
      );
    }

    final filas = _lista(_presupuesto['filas']);
    final totalPresupuesto = _num(_presupuesto['total_presupuesto']);
    final totalReal = _num(_presupuesto['total_real']);
    final desviacion = _num(_presupuesto['desviacion']);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final ancho = (constraints.maxWidth - 24) / 3;
            return Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                SizedBox(
                  width: ancho,
                  child: KpiCard(
                    label: 'Presupuesto',
                    value: _moneda(totalPresupuesto),
                    note: 'Definido para el periodo',
                    accent: AppColors.primary,
                    icon: Icons.savings_outlined,
                  ),
                ),
                SizedBox(
                  width: ancho,
                  child: KpiCard(
                    label: 'Gasto real',
                    value: _moneda(totalReal),
                    note: 'Registrado en el periodo',
                    accent: AppColors.warning,
                    icon: Icons.receipt_long_outlined,
                  ),
                ),
                SizedBox(
                  width: ancho,
                  child: KpiCard(
                    label: 'Desviación',
                    value: _moneda(desviacion),
                    note: desviacion > 0 ? 'Por encima' : 'Dentro o por debajo',
                    accent:
                        desviacion > 0 ? AppColors.error : AppColors.success,
                    icon: Icons.compare_arrows,
                  ),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 16),
        PanelSeccion(
          title: 'Por centro y tipo de costo',
          subtitle: '${filas.length} líneas',
          child: filas.isEmpty
              ? const EstadoVacio(
                  compact: true,
                  icon: Icons.savings_outlined,
                  title: 'Sin líneas de presupuesto',
                  message:
                      'El presupuesto se define desde Configuración financiera.',
                )
              : Column(
                  children: [
                    for (var i = 0; i < filas.length; i++) ...[
                      if (i > 0) const Divider(height: 1),
                      _filaPresupuesto(filas[i]),
                    ],
                  ],
                ),
        ),
        const SizedBox(height: 24),
      ],
    );
  }

  Widget _filaPresupuesto(Map<String, dynamic> f) {
    final centro =
        (f['centro'] ?? f['tipo'] ?? 'Sin centro').toString();
    final presupuesto = _num(f['presupuesto']);
    final real = _num(f['real']);
    final excedido = presupuesto > 0 && real > presupuesto;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  centro,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      const TextStyle(fontSize: 13, color: Color(0xFF1F2937)),
                ),
                Text(
                  'Real ${_moneda(real)} de ${_moneda(presupuesto)}',
                  style: const TextStyle(
                      fontSize: 11, color: Color(0xFF6B7280)),
                ),
              ],
            ),
          ),
          Text(
            _moneda(real - presupuesto),
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: excedido ? AppColors.error : AppColors.success,
            ),
          ),
        ],
      ),
    );
  }

  // ==================== APROBACIONES ====================

  Widget _tabAprobaciones() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        PanelSeccion(
          title: 'Pendientes de aprobación',
          subtitle: '${_aprobaciones.length} solicitudes',
          child: _aprobaciones.isEmpty
              ? const EstadoVacio(
                  compact: true,
                  icon: Icons.task_alt,
                  title: 'Sin solicitudes pendientes',
                  message:
                      'Los gastos excepcionales que requieran aprobación aparecerán aquí.',
                )
              : Column(
                  children: [
                    for (var i = 0; i < _aprobaciones.length; i++) ...[
                      if (i > 0) const Divider(height: 1),
                      _filaAprobacion(_aprobaciones[i]),
                    ],
                  ],
                ),
        ),
        const SizedBox(height: 24),
      ],
    );
  }

  Widget _filaAprobacion(Map<String, dynamic> a) {
    final fecha = DateTime.tryParse('${a['created_at'] ?? ''}');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (a['descripcion'] ?? 'Gasto sin descripción').toString(),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style:
                      const TextStyle(fontSize: 13, color: Color(0xFF1F2937)),
                ),
                Text(
                  [
                    if (fecha != null)
                      DateFormat('dd/MM/yyyy').format(fecha.toLocal()),
                    if ((a['motivo'] ?? '').toString().isNotEmpty)
                      a['motivo'].toString(),
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 11, color: Color(0xFF6B7280)),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            _moneda(_num(a['monto'])),
            style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Color(0xFF1F2937)),
          ),
          if (_puedeAprobar) ...[
            IconButton(
              tooltip: 'Aprobar',
              icon: const Icon(Icons.check_circle_outline,
                  size: 18, color: AppColors.success),
              onPressed: () => _resolver(a, 2),
            ),
            IconButton(
              tooltip: 'Rechazar',
              icon: const Icon(Icons.cancel_outlined,
                  size: 18, color: AppColors.error),
              onPressed: () => _resolver(a, 3),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _resolver(Map<String, dynamic> a, int estado) async {
    try {
      await _service.resolveApproval(
        approvalId: (a['id'] as num).toInt(),
        estado: estado,
        motivo: estado == 2 ? 'Aprobado desde reportes' : 'Rechazado desde reportes',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(estado == 2 ? 'Aprobación aceptada' : 'Aprobación rechazada'),
          backgroundColor: Colors.green,
        ),
      );
      await _cargar();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('No se pudo resolver: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  // ==================== UTILIDADES ====================

  Widget _vacio(String titulo, String mensaje) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        PanelSeccion(
          title: titulo,
          child: EstadoVacio(
            icon: Icons.info_outline,
            title: titulo,
            message: mensaje,
            action: OutlinedButton.icon(
              onPressed: _cargar,
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Reintentar'),
            ),
          ),
        ),
      ],
    );
  }

  String _moneda(num valor) => '\$${_dinero.format(valor)}';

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

  num _num(dynamic valor) {
    if (valor is num) return valor;
    return num.tryParse('${valor ?? ''}') ?? 0;
  }
}
