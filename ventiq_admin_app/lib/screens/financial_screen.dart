import 'package:flutter/material.dart';

import '../config/app_colors.dart';
import '../services/financial_service.dart';
import '../services/gastos_service.dart';
import '../services/permissions_service.dart';
import '../services/store_selector_service.dart';
import '../utils/gastos_utils.dart';
import '../utils/navigation_guard.dart';
import '../utils/screen_protection_mixin.dart';
import '../widgets/admin_drawer.dart';
import '../widgets/admin_navigation_chrome.dart';
import '../widgets/financial_menu_widget.dart';
import '../widgets/store_selector_widget.dart';
import 'finanzas/finance_ui.dart';
import 'financial_activity_history_screen.dart';
import 'financial_expenses_screen.dart';

class FinancialScreen extends StatefulWidget {
  const FinancialScreen({super.key});

  @override
  State<FinancialScreen> createState() => _FinancialScreenState();
}

class _FinancialScreenState extends State<FinancialScreen>
    with ScreenProtectionMixin {
  @override
  String get protectedRoute => '/financial';

  final FinancialService _financialService = FinancialService();
  final StoreSelectorService _storeService = StoreSelectorService();

  int? _idTiendaCargada;
  bool _isInitializing = false;
  bool _isConfigured = false;
  bool _isLoading = true;
  int _pendingOperationsCount = 0;
  String? _pendingCountError;
  String? _configError;
  String? _activitiesError;
  List<Map<String, dynamic>> _recentActivities = [];
  bool _canEditFinancial = false;
  bool _canViewGanancias = false;

  @override
  void initState() {
    super.initState();
    _storeService.addListener(_alCambiarTienda);
    _storeService.initialize();
    _loadPermissions();
    _loadData(inicial: true);
  }

  @override
  void dispose() {
    _storeService.removeListener(_alCambiarTienda);
    super.dispose();
  }

  void _alCambiarTienda() {
    final id = _storeService.selectedStore?.id;
    if (!mounted || id == null || id == _idTiendaCargada) return;
    _idTiendaCargada = id;
    _loadPermissions();
    _loadData();
  }

  Future<void> _loadPermissions() async {
    final results = await Future.wait([
      NavigationGuard.canPerformAction('financial.edit'),
      PermissionsService().canViewGanancias(),
    ]);
    if (!mounted) return;
    setState(() {
      _canEditFinancial = results[0];
      _canViewGanancias = results[1];
    });
  }

  Future<void> _loadData({bool inicial = false}) async {
    if (inicial && mounted) {
      setState(() => _isLoading = true);
    }
    _idTiendaCargada =
        _storeService.selectedStore?.id ?? _idTiendaCargada;
    await _checkConfigurationStatus();
    await _loadPendingOperationsCount();
    await _loadRecentActivities();
    if (mounted) setState(() => _isLoading = false);
  }

  Future<void> _checkConfigurationStatus() async {
    try {
      final isConfigured = await _financialService.isSystemConfigured();
      if (!mounted) return;
      setState(() {
        _isConfigured = isConfigured;
        _configError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isConfigured = false;
        _configError = errorGastos(e).mensaje;
      });
    }
  }

  Future<void> _loadPendingOperationsCount() async {
    try {
      final count =
          await _financialService.getPendingOperationsCountOptimized();
      if (!mounted) return;
      setState(() {
        _pendingOperationsCount = count;
        _pendingCountError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _pendingOperationsCount = 0;
        _pendingCountError = errorGastos(e).mensaje;
      });
    }
  }

  Future<void> _loadRecentActivities() async {
    try {
      final activities = await _financialService.getRecentActivities(
        limit: 5,
      );
      if (!mounted) return;
      setState(() {
        _recentActivities = activities;
        _activitiesError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _recentActivities = [];
        _activitiesError = errorGastos(e).mensaje;
      });
    }
  }

  Future<void> _initializeFinancialSystem() async {
    if (_isInitializing) return;
    setState(() => _isInitializing = true);
    try {
      await _financialService.initializeFinancialSystem();
      if (!mounted) return;
      setState(() => _isInitializing = false);
      await _loadData();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Sistema financiero configurado exitosamente'),
          backgroundColor: AppColors.success,
          duration: Duration(seconds: 3),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isInitializing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('No se pudo configurar: ${errorGastos(e).mensaje}'),
          backgroundColor: AppColors.error,
          duration: const Duration(seconds: 5),
        ),
      );
    }
  }

  Future<void> _abrirGastos({int initialTab = 0, bool abrirNuevo = false}) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => FinancialExpensesScreen(
          initialTab: initialTab,
          abrirNuevoGasto: abrirNuevo,
        ),
      ),
    );
    if (mounted) await _loadData();
  }

  Future<void> _abrirRuta(String route) async {
    await Navigator.pushNamed(context, route);
    if (mounted) await _loadData();
  }

  Future<void> _abrirHistorial() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => const FinancialActivityHistoryScreen(),
      ),
    );
    if (mounted) await _loadData();
  }

  @override
  Widget build(BuildContext context) {
    if (isCheckingPermissions) {
      return buildPermissionLoadingWidget();
    }
    if (!hasAccess) {
      return buildAccessDeniedWidget();
    }

    final compact = MediaQuery.sizeOf(context).width < 720;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: AppColors.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        leading: const AdminBackButton(color: AppColors.textPrimary),
        titleSpacing: 0,
        title: Text(
          compact ? 'Finanzas' : 'Módulo Financiero',
          style: TextStyle(
            fontSize: compact ? 19 : 20,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _isLoading ? null : () => _loadData(),
            tooltip: 'Actualizar',
          ),
          const AppBarStoreSelectorWidget(
            showStoreName: true,
            foregroundColor: AppColors.textPrimary,
            backgroundColor: Colors.white,
            borderColor: AppColors.border,
          ),
          if (!compact)
            const FinancialMenuWidget(iconColor: AppColors.textPrimary),
          const EndDrawerButton(),
          const SizedBox(width: 2),
        ],
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1, thickness: 1, color: AppColors.border),
        ),
      ),
      endDrawer: const AdminDrawer(),
      body: _isLoading ? _buildLoading() : _buildBody(compact),
    );
  }

  Widget _buildLoading() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const FinanceIconTile(
              icon: Icons.account_balance_wallet_outlined,
              accent: AppColors.primary,
              size: 64,
            ),
            const SizedBox(height: 20),
            const SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(strokeWidth: 3),
            ),
            const SizedBox(height: 16),
            const Text(
              'Cargando módulo financiero',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Verificando configuración y cargando datos…',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(bool compact) {
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        compact ? 16 : 24,
        compact ? 16 : 24,
        compact ? 16 : 24,
        32,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1520),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHero(compact),
              SizedBox(height: compact ? 16 : 20),
              _buildKpis(compact),
              SizedBox(height: compact ? 22 : 28),
              _buildModules(compact),
              SizedBox(height: compact ? 22 : 28),
              _buildRecentActivity(compact),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHero(bool compact) {
    final storeName =
        _storeService.selectedStore?.denominacion ?? 'tu tienda';
    final statusColor = _isConfigured
        ? AppColors.success
        : (_configError != null ? AppColors.error : AppColors.warning);
    final statusLabel = _isConfigured
        ? 'Sistema configurado'
        : (_configError != null
              ? 'No se pudo verificar'
              : 'Configuración pendiente');
    final statusIcon = _isConfigured
        ? Icons.check_circle_outline
        : (_configError != null ? Icons.error_outline : Icons.schedule);

    final titleStyle = TextStyle(
      fontSize: compact ? 23 : 28,
      fontWeight: FontWeight.w700,
      height: 1.12,
      color: AppColors.textPrimary,
    );
    final subtitleStyle = TextStyle(
      fontSize: compact ? 13.5 : 14.5,
      color: AppColors.textSecondary,
      height: 1.4,
    );

    Widget statusPill() => FinanceStatusPill(
      label: statusLabel,
      color: statusColor,
      icon: statusIcon,
    );

    final primary = _isConfigured
        ? ElevatedButton.icon(
            onPressed: () => _abrirGastos(abrirNuevo: _canEditFinancial),
            icon: Icon(_canEditFinancial ? Icons.add : Icons.receipt_long),
            label: Text(_canEditFinancial ? 'Nuevo gasto' : 'Ver gastos'),
            style: _primaryButtonStyle(),
          )
        : _configError != null
        ? ElevatedButton.icon(
            onPressed: _isLoading ? null : () => _loadData(inicial: true),
            icon: const Icon(Icons.refresh),
            label: const Text('Reintentar'),
            style: _primaryButtonStyle(),
          )
        : ElevatedButton.icon(
            onPressed: _isInitializing || !_canEditFinancial
                ? null
                : _initializeFinancialSystem,
            icon: _isInitializing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.play_arrow),
            label: Text(
              _isInitializing ? 'Configurando…' : 'Configurar sistema',
            ),
            style: _primaryButtonStyle(),
          );

    final secondary = OutlinedButton.icon(
      onPressed: () => _abrirRuta('/financial-configuration'),
      icon: const Icon(Icons.tune, size: 18),
      label: const Text('Ver configuración'),
      style: _secondaryButtonStyle(),
    );

    if (compact) {
      return FinanceCard(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'SISTEMA FINANCIERO',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 1.1,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
                statusPill(),
              ],
            ),
            const SizedBox(height: 10),
            Text('Tus finanzas, claras', style: titleStyle),
            const SizedBox(height: 8),
            Text(
              _isConfigured
                  ? 'Control diario de gastos, costos y cierres de $storeName.'
                  : (_configError != null
                        ? 'No se pudo verificar la configuración: $_configError'
                        : 'Inicializa categorías de gastos, centros de costo y márgenes para empezar.'),
              style: subtitleStyle,
            ),
            const SizedBox(height: 16),
            SizedBox(width: double.infinity, child: primary),
            if (_isConfigured) ...[
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.center,
                child: TextButton.icon(
                  onPressed: () => _abrirRuta('/financial-configuration'),
                  icon: const Icon(Icons.tune, size: 16),
                  label: const Text('Ver configuración'),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.primary,
                    textStyle: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      );
    }

    return FinanceCard(
      padding: const EdgeInsets.all(24),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'SISTEMA FINANCIERO INVENTTIA',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 1.2,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                Text('Tus finanzas, claras y bajo control', style: titleStyle),
                const SizedBox(height: 8),
                Text(
                  _isConfigured
                      ? 'Control integral de finanzas, costos y rentabilidad de $storeName'
                      : (_configError != null
                            ? 'No se pudo verificar la configuración: $_configError'
                            : 'Inicializa categorías de gastos, centros de costo y márgenes para empezar.'),
                  style: subtitleStyle,
                ),
                const SizedBox(height: 12),
                statusPill(),
              ],
            ),
          ),
          const SizedBox(width: 24),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.end,
                children: [secondary, primary],
              ),
            ],
          ),
        ],
      ),
    );
  }

  ButtonStyle _primaryButtonStyle() => ElevatedButton.styleFrom(
    backgroundColor: AppColors.primary,
    foregroundColor: Colors.white,
    elevation: 0,
    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
  );

  ButtonStyle _secondaryButtonStyle() => OutlinedButton.styleFrom(
    foregroundColor: AppColors.textPrimary,
    backgroundColor: Colors.white,
    side: const BorderSide(color: AppColors.border),
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
  );

  Widget _buildKpis(bool compact) {
    final pendientesConError = _pendingCountError != null;
    final pendientesColor = pendientesConError
        ? AppColors.error
        : (_pendingOperationsCount > 0
              ? AppColors.warning
              : AppColors.success);
    final pendientes = FinanceKpiCard(
      label: 'Salidas pendientes',
      value: pendientesConError ? '—' : '$_pendingOperationsCount',
      icon: pendientesConError
          ? Icons.error_outline
          : (_pendingOperationsCount > 0
                ? Icons.pending_actions
                : Icons.check_circle_outline),
      accent: pendientesColor,
      valueColor: pendientesColor,
      caption: pendientesConError
          ? 'No se pudo consultar'
          : (_pendingOperationsCount > 0
                ? 'Requieren clasificación'
                : 'Todo clasificado'),
      actionLabel: pendientesConError
          ? 'Reintentar'
          : (_pendingOperationsCount > 0 ? 'Procesar' : null),
      onAction: pendientesConError
          ? _loadPendingOperationsCount
          : () => _abrirGastos(initialTab: 1),
      onTap: pendientesConError
          ? null
          : () => _abrirGastos(initialTab: 1),
    );

    final actividad = FinanceKpiCard(
      label: 'Actividad reciente',
      value:
          _activitiesError != null ? '—' : '${_recentActivities.length}',
      icon: Icons.history,
      accent: AppColors.primary,
      valueColor: AppColors.primary,
      caption: _activitiesError != null
          ? 'No se pudo cargar'
          : 'Movimientos registrados',
      actionLabel: _activitiesError != null
          ? 'Reintentar'
          : (_recentActivities.isNotEmpty ? 'Ver todo' : null),
      onAction: _activitiesError != null ? _loadRecentActivities : _abrirHistorial,
      onTap: _activitiesError != null ? null : _abrirHistorial,
    );

    final estado = FinanceKpiCard(
      label: 'Estado del sistema',
      value: _configError != null
          ? '—'
          : (_isConfigured ? 'Configurado' : 'Pendiente'),
      valueSize: 22,
      icon: _configError != null
          ? Icons.error_outline
          : (_isConfigured ? Icons.verified_outlined : Icons.settings_outlined),
      accent: _configError != null
          ? AppColors.error
          : (_isConfigured ? AppColors.success : AppColors.warning),
      valueColor: _configError != null
          ? AppColors.error
          : (_isConfigured ? AppColors.success : AppColors.warning),
      caption: _configError != null
          ? 'No se pudo verificar'
          : (_isConfigured
                ? 'Parámetros contables activos'
                : 'Complete la configuración'),
      actionLabel: _configError != null
          ? 'Reintentar'
          : (_isConfigured ? null : 'Configurar'),
      onAction: _configError != null
          ? () => _loadData()
          : () => _abrirRuta('/financial-configuration'),
      onTap: _configError != null
          ? null
          : () => _abrirRuta('/financial-configuration'),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final apilado = compact || constraints.maxWidth < 840;
        if (apilado) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: pendientes),
                    const SizedBox(width: 10),
                    Expanded(child: actividad),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              estado,
            ],
          );
        }

        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: pendientes),
              const SizedBox(width: 14),
              Expanded(child: actividad),
              const SizedBox(width: 14),
              Expanded(child: estado),
            ],
          ),
        );
      },
    );
  }

  Widget _buildModules(bool compact) {
    final pendientesBadge =
        _pendingCountError == null && _pendingOperationsCount > 0
            ? (compact
                  ? '$_pendingOperationsCount'
                  : '$_pendingOperationsCount pendientes')
            : null;
    final modules = <_FinanceModule>[
      if (_canViewGanancias)
        const _FinanceModule(
          title: 'Dashboard',
          subtitle: 'KPIs y métricas en tiempo real',
          icon: Icons.dashboard_outlined,
          color: AppColors.primary,
          route: '/financial-dashboard',
        ),
      if (_canViewGanancias)
        const _FinanceModule(
          title: 'Reportes',
          subtitle: 'Análisis y proyecciones',
          icon: Icons.analytics_outlined,
          color: Color(0xFF6558C9),
          route: '/financial-reports',
        ),
      _FinanceModule(
        title: 'Gastos',
        subtitle: 'Gestión de gastos operativos',
        icon: Icons.receipt_long_outlined,
        color: AppColors.warning,
        badge: pendientesBadge,
        onTap: () => _abrirGastos(),
      ),
      if (_canViewGanancias)
        const _FinanceModule(
          title: 'Costos',
          subtitle: 'Análisis de costos de producción',
          icon: Icons.restaurant_menu,
          color: AppColors.success,
          route: '/restaurant-costs',
        ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FinanceSectionHeader(
          title: compact ? 'Módulos' : 'Módulos financieros',
          subtitle: compact ? null : 'Accesos directos',
        ),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            final maxWidth = constraints.maxWidth;
            final n = modules.length;
            final double cardWidth;
            final double cardHeight;
            if (n == 1) {
              cardWidth = compact ? maxWidth : maxWidth.clamp(0, 380).toDouble();
              cardHeight = compact ? 132.0 : 96.0;
            } else if (compact || maxWidth / n < 270) {
              cardWidth = (maxWidth - 12) / 2;
              cardHeight = compact ? 132.0 : 96.0;
            } else {
              cardWidth = (maxWidth - 12 * (n - 1)) / n;
              cardHeight = 96.0;
            }
            final usarCompacto = compact || cardWidth < 190;
            return Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final module in modules)
                  SizedBox(
                    width: cardWidth,
                    height: cardHeight,
                    child: FinanceModuleCard(
                      title: module.title,
                      subtitle: module.subtitle,
                      icon: module.icon,
                      accent: module.color,
                      badge: module.badge,
                      compact: usarCompacto,
                      onTap: module.onTap ??
                          () => _abrirRuta(module.route!),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildRecentActivity(bool compact) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FinanceSectionHeader(
          title: 'Actividad reciente',
          trailing: _recentActivities.isNotEmpty
              ? TextButton(
                  onPressed: _abrirHistorial,
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.primary,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  child: const Text('Ver todo'),
                )
              : null,
        ),
        const SizedBox(height: 12),
        if (_activitiesError != null)
          FinanceCard(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                const Icon(Icons.error_outline, color: AppColors.error),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'No se pudo cargar la actividad reciente: $_activitiesError',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                TextButton(
                  onPressed: _loadRecentActivities,
                  child: const Text('Reintentar'),
                ),
              ],
            ),
          )
        else if (_recentActivities.isEmpty)
          FinanceCard(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
            child: Column(
              children: [
                Icon(
                  Icons.history,
                  size: 42,
                  color: Colors.grey.shade400,
                ),
                const SizedBox(height: 10),
                const Text(
                  'No hay actividades recientes',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Los movimientos financieros aparecerán aquí.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          )
        else
          FinanceCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (var i = 0; i < _recentActivities.length && i < 5; i++) ...[
                  if (i > 0)
                    const Divider(
                      height: 1,
                      thickness: 1,
                      color: AppColors.border,
                    ),
                  _buildActivityRow(_recentActivities[i], compact),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildActivityRow(Map<String, dynamic> activity, bool compact) {
    final tipo = activity['tipo_actividad'] as String? ?? 'unknown';
    final descripcion =
        activity['descripcion'] as String? ?? 'Sin descripción';
    final fecha = activity['fecha_actividad'] != null
        ? DateTime.tryParse(activity['fecha_actividad'].toString()) ??
              DateTime.now()
        : DateTime.now();
    final rawMonto = activity['monto'];
    final monto = rawMonto is num
        ? rawMonto
        : num.tryParse(rawMonto?.toString() ?? '');
    final metadata = activity['metadata'];
    final moneda = metadata is Map
        ? metadata['moneda']?.toString()
        : null;

    final visual = _activityVisual(tipo);
    final amountText = monto == null ? null : formatoMonto(monto, moneda);

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 12 : 16,
        vertical: compact ? 12 : 13,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FinanceIconTile(
            icon: visual.icon,
            accent: visual.color,
            size: 36,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  descripcion,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                    height: 1.25,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  _fechaRelativa(fecha),
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: compact ? 118 : 180),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (amountText != null)
                  Text(
                    amountText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: visual.color,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  )
                else
                  FinanceStatusPill(
                    label: visual.label,
                    color: visual.color,
                  ),
                if (amountText != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    visual.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: visual.color,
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

  _ActivityVisual _activityVisual(String tipo) {
    switch (tipo) {
      case 'gasto_registrado':
        return const _ActivityVisual(
          Icons.receipt_long_outlined,
          AppColors.primary,
          'Registrado',
        );
      case 'gasto_actualizado':
        return const _ActivityVisual(
          Icons.edit_outlined,
          AppColors.primary,
          'Editado',
        );
      case 'gasto_anulado':
      case 'gasto_eliminado':
        return const _ActivityVisual(
          Icons.block,
          AppColors.error,
          'Anulado',
        );
      case 'egreso_clasificado':
        return const _ActivityVisual(
          Icons.swap_horiz,
          AppColors.info,
          'Clasificado',
        );
      case 'operacion_procesada':
        return const _ActivityVisual(
          Icons.check_circle_outline,
          AppColors.success,
          'Procesado',
        );
      case 'operacion_omitida':
      case 'operacion_eliminada':
        return const _ActivityVisual(
          Icons.remove_circle_outline,
          AppColors.textSecondary,
          'Omitida',
        );
      default:
        return const _ActivityVisual(
          Icons.info_outline,
          AppColors.textSecondary,
          'Actividad',
        );
    }
  }

  String _fechaRelativa(DateTime date) {
    final now = DateTime.now();
    final hoy = DateTime(now.year, now.month, now.day);
    final dia = DateTime(date.year, date.month, date.day);
    final diferencia = hoy.difference(dia).inDays;
    String dos(int n) => n.toString().padLeft(2, '0');
    if (diferencia == 0) {
      return 'Hoy, ${dos(date.hour)}:${dos(date.minute)}';
    }
    if (diferencia == 1) return 'Ayer';
    if (diferencia > 1 && diferencia < 7) return 'Hace $diferencia días';
    return '${dos(date.day)}/${dos(date.month)}/${date.year}';
  }
}

class _FinanceModule {
  final String title;
  final String subtitle;
  final IconData icon;
  final Color color;
  final String? route;
  final String? badge;
  final VoidCallback? onTap;

  const _FinanceModule({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.color,
    this.route,
    this.badge,
    this.onTap,
  });
}

class _ActivityVisual {
  final IconData icon;
  final Color color;
  final String label;

  const _ActivityVisual(this.icon, this.color, this.label);
}
