import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:fl_chart/fl_chart.dart';
import '../config/app_colors.dart';
import '../widgets/motion/motion.dart';
import '../main.dart' show appNavigatorKey;
import '../widgets_home/home_widget_launcher.dart';
import '../widgets_home/home_widget_service.dart';
import '../widgets_home/screens/widget_tutorial_sheet.dart';
import '../widgets/admin_drawer.dart';
import '../widgets/admin_bottom_navigation.dart';
import '../services/dashboard_service.dart';
import '../services/currency_service.dart';
import '../services/user_preferences_service.dart';
import '../services/permissions_service.dart';
import '../services/changelog_service.dart';
import '../widgets/changelog_dialog.dart';
import '../widgets/notification_widget.dart';
import '../services/notification_service.dart';
import '../services/store_selector_service.dart';
import '../utils/subscription_protection_mixin.dart';
import '../utils/navigation_guard.dart';
import '../widgets/consignaciones_widget.dart';
import '../widgets/onboarding_burbuja.dart';
import '../services/fondo_inversion_service.dart';


class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen>
    with SubscriptionProtectionMixin {
  @override
  String get protectedRoute => '/dashboard';
  bool _isLoading = true;
  Map<String, dynamic> _dashboardData = {};
  String _selectedTimeFilter = '1 mes';
  final DashboardService _dashboardService = DashboardService();
  final UserPreferencesService _userPreferencesService =
      UserPreferencesService();
  final PermissionsService _permissionsService = PermissionsService();
  final ChangelogService _changelogService = ChangelogService();
  final NotificationService _notificationService = NotificationService();
  final StoreSelectorService _storeSelectorService = StoreSelectorService();

  String _currentStoreName = 'Cargando...';
  int? _currentStoreId;
  List<Store> _userStores = [];
  double _usdRate = 0.0;
  bool _isLoadingUsdRate = false;
  Map<String, double> _fondoTotalesPorMoneda = {};

  final List<String> _timeFilterOptions = [
    '5 años',
    '3 años',
    '1 año',
    '6 meses',
    '3 meses',
    '1 mes',
    'Semana',
    'Día',
  ];

  @override
  void initState() {
    super.initState();
    _storeSelectorService.addListener(_onStoreChanged);
    _storeSelectorService.initialize();
    _verifySubscriptionOnLoad();
    _loadStoreInfo();
    _loadDashboardData(); // Ya incluye _loadUsdRate() después de actualizar las tasas
    _checkForChangelog();
    // Inicializar servicio de notificaciones para suscribirse a Realtime
    _notificationService.initialize();
    // Home Screen Widgets: enrutado de aperturas, limpieza y tutorial.
    _initHomeWidgets();
  }

  /// Arranque de los Home Screen Widgets (solo Android).
  ///
  /// - Atiende el flujo de configuración nativo y los deep links del widget.
  /// - Refresca los snapshots con los datos frescos de esta sesión.
  /// - Muestra el tutorial la primera vez, después del changelog.
  Future<void> _initHomeWidgets() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;

    await HomeWidgetLauncher.attach(appNavigatorKey);
    await HomeWidgetService.pruneRemovedWidgets();
    await HomeWidgetService.refreshAll();

    if (!mounted) return;
    // Espera a que el diálogo de changelog termine para no apilar modales.
    await Future.delayed(const Duration(seconds: 3));
    if (!mounted) return;
    await WidgetTutorialSheet.showIfNeeded(context);
  }

  @override
  void dispose() {
    _storeSelectorService.removeListener(_onStoreChanged);
    super.dispose();
  }

  /// Verifica la suscripción al cargar el dashboard
  Future<void> _verifySubscriptionOnLoad() async {
    try {
      // Verificar suscripción con el NavigationGuard
      final hasValidSubscription = await NavigationGuard.hasValidSubscription();

      if (!hasValidSubscription && mounted) {
        print('⚠️ Dashboard cargado sin suscripción válida - redirigiendo');

        // Usar el NavigationGuard para redirección
        await NavigationGuard.checkSubscriptionAndRedirect(
          context,
          '/dashboard',
        );
      } else {
        print('✅ Dashboard cargado con suscripción válida');
      }
    } catch (e) {
      print('❌ Error verificando suscripción en dashboard: $e');
    }
  }

  Future<void> _loadStoreInfo() async {
    try {
      await _storeSelectorService.initialize();
      final selectedStore = _storeSelectorService.selectedStore;

      setState(() {
        _userStores = _storeSelectorService.userStores;
        _currentStoreName = selectedStore?.denominacion ?? 'Tienda Principal';
        _currentStoreId = selectedStore?.id;
      });
    } catch (e) {
      print('❌ Error loading store info: $e');
      setState(() {
        _currentStoreName = 'Tienda Principal';
        _currentStoreId = null;
        _userStores = [];
      });
    }
  }

  Future<void> _onStoreChanged() async {
    final selectedStore = _storeSelectorService.selectedStore;
    if (!mounted || selectedStore == null) {
      return;
    }
    if (_currentStoreId == selectedStore.id) {
      return;
    }

    setState(() {
      _currentStoreId = selectedStore.id;
      _currentStoreName = selectedStore.denominacion;
      _userStores = _storeSelectorService.userStores;
    });

    _loadDashboardData();
  }

  void _loadDashboardData() async {
    setState(() {
      _isLoading = true;
    });

    try {
      // Fetch and update exchange rates first
      print('💱 Fetching exchange rates...');
      await CurrencyService.fetchAndUpdateExchangeRates();

      // Load USD rate after updating exchange rates
      _loadUsdRate();

      // Validar que el supervisor tenga id_tienda
      print('🔍 Validating supervisor store access...');
      final hasValidStore = await DashboardService.validateSupervisorStore();

      if (!hasValidStore) {
        print('❌ Supervisor no tiene id_tienda válido - usando datos mock');
        _loadMockData();
        return;
      }

      print('✅ Supervisor validation passed - loading real data');

      // Llamar a ambas funciones en paralelo
      print('🔄 Loading dashboard data for period: $_selectedTimeFilter');
      _loadFondo();
      final results = await Future.wait([
        DashboardService.getStoreAnalysis(periodo: _selectedTimeFilter),
      ]);

      final realData = results[0];

      if (realData != null && realData.isNotEmpty) {
        print('✅ Real data loaded successfully');
        print('📊 Data keys: ${realData.keys.toList()}');

        // Verificar que los datos no estén vacíos
        final totalSales = realData['totalSales'] ?? 0.0;
        final totalProducts = realData['totalProducts'] ?? 0;
        final period = realData['period'] ?? 'unknown';
        final lastUpdated = realData['lastUpdated'] ?? 'unknown';

        print('📊 Key metrics loaded:');
        print('  - totalSales: $totalSales');
        print('  - totalProducts: $totalProducts');
        print('  - period: $period (String)');
        print('  - lastUpdated: $lastUpdated (String)');

        setState(() {
          _dashboardData = realData;
          _isLoading = false;
        });
      } else {
        print('⚠️ RPC returned null or empty data - using mock data');
        _loadMockData();
      }
    } catch (e) {
      print('❌ Error loading dashboard data: $e');
      print('❌ Stack trace: ${StackTrace.current}');
      _loadMockData();
    }
  }

  Future<void> _loadFondo() async {
    try {
      final idTienda =
          _currentStoreId ?? await _userPreferencesService.getIdTienda();
      if (idTienda == null) return;
      final res = await FondoInversionService().saldos(idTienda);
      if (!mounted) return;
      setState(() => _fondoTotalesPorMoneda = res.totalesPorMoneda);
    } catch (e) {
      print('⚠️ Error cargando saldo del fondo: $e');
    }
  }

  Future<void> _loadUsdRate() async {
    setState(() {
      _isLoadingUsdRate = true;
    });

    try {
      print('💱 Loading effective USD→CUP rate...');
      final usdRate = await CurrencyService.getEffectiveUsdToCupRate();

      setState(() {
        _usdRate = usdRate;
        _isLoadingUsdRate = false;
      });

      print('✅ Effective USD rate loaded: $_usdRate');
    } catch (e) {
      print('❌ Error loading USD rate: $e');
      setState(() {
        _usdRate = 440.0; // Default fallback rate
        _isLoadingUsdRate = false;
      });
    }
  }

  void _loadMockData() {
    print('⚠️ Loading mock data as fallback');
    print('⚠️ Reason: Either validation failed or RPC returned no data');

    // Fallback con datos básicos cuando no hay datos reales
    Future.delayed(const Duration(milliseconds: 500), () {
      setState(() {
        _dashboardData = {
          'totalProducts': 0,
          'totalSales': 0.0,
          'totalOrders': 0,
          'totalExpenses': 0.0,
          'salesChange': 0.0,
          'ordersChange': 0.0,
          'productsChange': 0.0,
          'expensesChange': 0.0,
          'outOfStock': 0,
          'lowStock': 0,
          'okStock': 0,
          'salesData': <FlSpot>[],
          'categoryData': [
            {'name': 'Sin datos', 'value': 1, 'color': 0xFF9E9E9E},
          ],
          'period': _selectedTimeFilter,
          'lastUpdated': DateTime.now().toIso8601String(),
        };
        _isLoading = false;
      });

      print('📊 Mock data loaded:');
      print('  - totalSales: 0.0');
      print('  - totalProducts: 0');
      print('  - period: $_selectedTimeFilter (String)');
      print('  - lastUpdated: ${DateTime.now().toIso8601String()} (String)');
      print('⚠️ This indicates the RPC is not returning real data');
    });
  }

  Future<void> _showStoreSelectionDialog() async {
    if (_userStores.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No hay tiendas disponibles'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    final selectedStore = await showDialog<Store>(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.store, color: AppColors.primary),
              SizedBox(width: 8),
              Text('Seleccionar Tienda'),
            ],
          ),
          content: SizedBox(
            width: double.maxFinite,
            child: FutureBuilder<Map<int, UserRole>>(
              future: _permissionsService.getUserRolesByStore(),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }

                final rolesByStore = snapshot.data ?? {};

                return ListView.builder(
                  shrinkWrap: true,
                  itemCount: _userStores.length,
                  itemBuilder: (context, index) {
                    final store = _userStores[index];
                    final storeId = store.id;
                    final isCurrentStore = storeId == _currentStoreId;
                    final userRole = rolesByStore[storeId] ?? UserRole.none;
                    final roleName = _permissionsService.getRoleName(userRole);

                    return ListTile(
                      leading: CircleAvatar(
                        backgroundColor:
                            isCurrentStore
                                ? AppColors.primary
                                : AppColors.primary.withOpacity(0.1),
                        child: Icon(
                          Icons.store,
                          color:
                              isCurrentStore ? Colors.white : AppColors.primary,
                          size: 20,
                        ),
                      ),
                      title: Text(
                        store.denominacion,
                        style: TextStyle(
                          fontWeight:
                              isCurrentStore
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                          color: isCurrentStore ? AppColors.primary : null,
                        ),
                      ),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('ID: ${store.id}'),
                          const SizedBox(height: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: _getRoleColor(userRole).withOpacity(0.1),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              'Rol: $roleName',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: _getRoleColor(userRole),
                              ),
                            ),
                          ),
                        ],
                      ),
                      trailing:
                          isCurrentStore
                              ? const Icon(
                                Icons.check_circle,
                                color: AppColors.primary,
                              )
                              : null,
                      onTap: () {
                        Navigator.of(context).pop(store);
                      },
                    );
                  },
                );
              },
            ),
          ),
          actions: [
          const EndDrawerButton(),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancelar'),
            ),
          ],
        );
      },
    );

    if (selectedStore != null && selectedStore.id != _currentStoreId) {
      await _switchStore(selectedStore);
    }
  }

  Color _getRoleColor(UserRole role) {
    switch (role) {
      case UserRole.dueno:
        return Colors.amber.shade800;
      case UserRole.gerente:
        return Colors.green;
      case UserRole.supervisor:
        return Colors.blue;
      case UserRole.auditor:
        return Colors.teal;
      case UserRole.almacenero:
        return Colors.orange;
      case UserRole.vendedor:
        return Colors.purple;
      case UserRole.recursosHumanos:
        return Colors.teal;
      case UserRole.none:
        return Colors.grey;
    }
  }

  Future<void> _switchStore(Store store) async {
    try {
      // Show loading indicator
      showDialog(
        context: context,
        barrierDismissible: false,
        builder:
            (context) => const AlertDialog(
              content: Row(
                children: [
                  CircularProgressIndicator(),
                  SizedBox(width: 16),
                  Text('Cambiando tienda...'),
                ],
              ),
            ),
      );

      final storeId = store.id;

      // Limpiar TODO el caché de roles para forzar recarga completa
      _permissionsService.clearAllCache();
      print('🧹 TODO el caché de roles limpiado al cambiar de tienda');

      // Actualizar la tienda seleccionada en el servicio centralizado
      await _storeSelectorService.selectStore(store);

      // Obtener el rol para esta tienda y guardarlo
      final userRole = await _permissionsService.getUserRoleForStore(storeId);
      print(
        '🔄 Rol obtenido para tienda $storeId: ${_permissionsService.getRoleName(userRole)}',
      );

      // Guardar el rol en preferencias para esta tienda
      final rolesByStore = await _userPreferencesService.getUserRolesByStore();
      rolesByStore[storeId] =
          _permissionsService.getRoleName(userRole).toLowerCase();
      await _userPreferencesService.saveUserRolesByStore(rolesByStore);
      print('💾 Rol guardado para tienda $storeId: ${rolesByStore[storeId]}');

      // Close loading dialog
      if (mounted) {
        Navigator.of(context).pop();

        // Show success message
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Cambiado a: ${store.denominacion}'),
            backgroundColor: Colors.green,
            duration: const Duration(seconds: 2),
          ),
        );
      }

      // Ya persistimos tienda y rol: en Web recargamos para descartar el
      // estado en memoria de las pantallas montadas. En móvil es no-op.
      _storeSelectorService.reloadAfterStoreSwitchIfWeb();
    } catch (e) {
      print('❌ Error switching store: $e');

      // Close loading dialog if still open
      if (mounted) {
        Navigator.of(context).pop();

        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Error al cambiar tienda'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return buildProtectedContent(
      Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(
title: const Text(
            'Dashboard Ejecutivo',
            style: TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w600,
              fontSize: 20,
            ),
          ),
          centerTitle: true,
          backgroundColor: AppColors.primary,
          elevation: 0,
          iconTheme: const IconThemeData(color: Colors.white),
          actions: [
            // Store selector button
            if (_userStores.length > 1)
              IconButton(
                icon: const Icon(Icons.store, color: Colors.white),
                onPressed: _showStoreSelectionDialog,
                tooltip: 'Seleccionar Tienda: $_currentStoreName',
              ),
            // Notification widget
            const NotificationWidget(),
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
        body: Stack(
          children: [
            // Misma precondición que el dashboard web: el dashboard solo se
            // desmonta mientras no haya datos. Si hay datos, un refresco no
            // borra la pantalla (el `RevealGroup` conserva su controller y la
            // entrada no se repite al cambiar de período) y arriba se
            // superpone una barra de 2 px.
            if (_isLoading && _dashboardData.isEmpty)
              _buildLoadingState()
            else
              _buildDashboard(),
            if (_isLoading && _dashboardData.isNotEmpty)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: LinearProgressIndicator(
                  minHeight: 2,
                  color: AppColors.primary,
                  backgroundColor: AppColors.primary.withValues(alpha: 0.15),
                ),
              ),
            // USD Rate Chip positioned at bottom left
            Positioned(bottom: 16, left: 16, child: _buildUsdRateChip()),
            // Checklist de activación, flotante abajo a la derecha (estilo
            // Stripe). Va el último para quedar por encima y se oculta solo si
            // la tienda ya está activa.
            const OnboardingBurbuja(),
          ],
        ),
        endDrawer: const AdminDrawer(),
        bottomNavigationBar: AdminBottomNavigation(
          currentRoute: '/dashboard',
          onTap: _onBottomNavTap,
        ),
        // El botón del asistente ahora es global (AiAssistantOverlay en main),
        // por eso ya no se define aquí para evitar duplicarlo.
      ),
    );
  }

  /// Mientras no hay datos: la forma real de la pantalla en gris, no un
  /// spinner centrado. Ver `_DashboardSkeleton`.
  Widget _buildLoadingState() {
    return const _DashboardSkeleton();
  }

  Widget _buildDashboard() {
    // Una sola línea de tiempo para las seis secciones: entran en cascada al
    // montar y no vuelven a entrar cuando cambia el período, porque el
    // `RevealGroup` conserva su controller mientras la pantalla siga montada.
    return RevealGroup(
      count: 6,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // El checklist de activación ya no va aquí como tarjeta: vive en la
            // burbuja flotante de abajo a la derecha (`OnboardingBurbuja`,
            // montada en el build). Tenerlo en los dos sitios era un duplicado.
            // AlertaPendientesCard (compras) oculto a propósito en el dashboard.

            // Filtro de tiempo
            Reveal(index: 0, child: _buildTimeFilterSection()),
            const SizedBox(height: 24),

            /* // Widget de consignaciones (si hay)
          FutureBuilder<int?>(
            future: _userPreferencesService.getIdTienda(),
            builder: (context, snapshot) {
              if (snapshot.hasData && snapshot.data != null) {
                return Column(
                  children: [
                    ConsignacionesWidget(idTienda: snapshot.data!),
                    const SizedBox(height: 24),
                  ],
                );
              }
              return const SizedBox.shrink();
            },
          ), */

            // KPIs principales
            Reveal(index: 1, child: _buildKPISection()),
            const SizedBox(height: 24),

            // Métricas de ventas
            Reveal(index: 2, child: _buildSalesSection()),
            const SizedBox(height: 24),

            // Distribución por categorías
            Reveal(index: 3, child: _buildCategorySection()),
            const SizedBox(height: 24),

            // Estado del inventario
            Reveal(index: 4, child: _buildInventorySection()),
            const SizedBox(height: 24),

            // Accesos rápidos
            Reveal(index: 5, child: _buildQuickActionsSection()),
          ],
        ),
      ),
    );
  }

  Widget _buildTimeFilterSection() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          const Icon(Icons.filter_list, color: AppColors.primary, size: 24),
          const SizedBox(width: 12),
          const Text(
            'Período:',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                border: Border.all(color: AppColors.border),
                borderRadius: BorderRadius.circular(8),
                color: AppColors.background,
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: _selectedTimeFilter,
                  isExpanded: true,
                  icon: const Icon(
                    Icons.keyboard_arrow_down,
                    color: AppColors.primary,
                  ),
                  style: const TextStyle(
                    fontSize: 14,
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.w500,
                  ),
                  items:
                      _timeFilterOptions.map((String value) {
                        return DropdownMenuItem<String>(
                          value: value,
                          child: Text(value),
                        );
                      }).toList(),
                  onChanged: (String? newValue) {
                    if (newValue != null && newValue != _selectedTimeFilter) {
                      setState(() {
                        _selectedTimeFilter = newValue;
                      });
                      _loadDashboardData();
                    }
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildKPISection() {
    // Un `Reveal` por tarjeta sobre el mismo controller: las tres cuentan y
    // entran a la vez, con 45 ms de desfase.
    return RevealGroup(
      count: 3,
      child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'KPIs Principales',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
            IconButton(
              // Gira solo mientras `_isLoading`; en reposo el icono queda
              // derecho, sin ticker de fondo.
              icon: _RotatingIcon(
                icon: Icons.refresh,
                spinning: _isLoading,
                size: 24,
                color: AppColors.primary,
              ),
              onPressed: _loadDashboardData,
              tooltip: 'Actualizar datos',
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: Reveal(
                index: 0,
                child: _buildKPICard(
                  title: 'Ventas Total',
                  value:
                      '\$${_formatCurrency(_dashboardData['totalSales']?.toDouble() ?? 0.0)} - ${_dashboardData['totalOrders'] ?? 0} órdenes',
                  // El contador reproduce el mismo texto compuesto: importe
                  // formateado y, detrás, el número de órdenes del período.
                  numericValue:
                      _dashboardData['totalSales']?.toDouble() ?? 0.0,
                  formatValue:
                      (v) =>
                          '\$${_formatCurrency(v)} - ${_dashboardData['totalOrders'] ?? 0} órdenes',
                  subtitle:
                      '${(_dashboardData['salesChange'] ?? 0.0) >= 0 ? '+' : '-'} ${(_dashboardData['salesChange'] ?? 0.0).toStringAsFixed(2)}% ${_getPreviousPeriodLabel()}',
                  icon: Icons.trending_up,
                  color: AppColors.success,
                  onTap:
                      () => NavigationGuard.navigateWithPermission(
                        context,
                        '/sales',
                      ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: Reveal(
                index: 1,
                child: _buildKPICard(
                  title: 'Productos',
                  value: '${_dashboardData['totalProducts'] ?? 0}',
                  numericValue:
                      (_dashboardData['totalProducts'] ?? 0).toDouble(),
                  formatValue: (v) => '${v.round()}',
                  subtitle: '${_dashboardData['outOfStock'] ?? 0} sin stock',
                  icon: Icons.inventory,
                  color: AppColors.warning,
                  onTap:
                      () => NavigationGuard.navigateWithPermission(
                        context,
                        '/products-dashboard',
                      ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Reveal(
                index: 2,
                child: _buildKPICard(
                  title: 'Fondo',
                  value: _fondoValor(),
                  numericValue: _fondoTotalesPorMoneda.length == 1
                      ? _fondoTotalesPorMoneda.values.first
                      : null,
                  formatValue: _fondoTotalesPorMoneda.length == 1
                      ? (v) =>
                          '${_formatFondoMonto(v)} ${_fondoTotalesPorMoneda.keys.first}'
                      : null,
                  subtitle: 'Fondo de inversión',
                  icon: Icons.savings,
                  onTap:
                      () => NavigationGuard.navigateWithPermission(
                        context,
                        '/fondo-inversion',
                      ),
                  color: AppColors.primary,
                ),
              ),
            ),
          ],
        ),
      ],
      ),
    );
  }

  Widget _buildKPICard({
    required String title,
    required String value,
    required String subtitle,
    required IconData icon,
    required Color color,
    VoidCallback? onTap,
    // Cifra numérica que el contador anima. Sin ella se pinta `value` tal cual:
    // el formateo de esta pantalla tiene tramos que no se reconstruyen desde un
    // `double`, así que cada llamador decide.
    double? numericValue,
    // Cómo se pinta cada frame del contador. Debe reproducir exactamente el
    // texto de `value` en su último frame.
    String Function(double valor)? formatValue,
  }) {
    Widget cardContent = AnimatedSurface(
      // En móvil no hay cursor: sin `MouseRegion` y sin hover. El press se
      // queda en las dos, porque ahí sí hay dedo.
      hover: false,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 14,
                  color: AppColors.textSecondary,
                  fontWeight: FontWeight.w500,
                ),
              ),
              Icon(icon, size: 20, color: color),
            ],
          ),
          const SizedBox(height: 8),
          if (numericValue != null && formatValue != null)
            CountUp(
              value: numericValue,
              format: formatValue,
              // Dos decimales en los frames intermedios: contar una cifra de
              // moneda de unidad en unidad se ve a saltos. El último frame usa
              // el valor exacto, así que aterriza en `formatValue(x)`.
              decimals: 2,
              style: const TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.bold,
                color: AppColors.textPrimary,
              ),
            )
          else
            Text(
              value,
              maxLines: value.contains('\n') ? 4 : 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: value.contains('\n') ? 16 : 24,
                height: value.contains('\n') ? 1.25 : null,
                fontWeight: FontWeight.bold,
                color: AppColors.textPrimary,
              ),
            ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            style: TextStyle(
              fontSize: 12,
              color: color,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );

    if (onTap != null) {
      return InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: cardContent,
      );
    }

    return cardContent;
  }

  Widget _buildSalesSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Tendencia de Ventas ($_selectedTimeFilter)',
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w600,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 12),
        Container(
          height: 230,
          padding: const EdgeInsets.fromLTRB(0, 12, 12, 0),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.border),
          ),
          child: Center(
            child: ChartReveal(
              animate: false,
              builder: (context, t) => LineChart(
              LineChartData(
                gridData: FlGridData(
                  show: true,
                  drawVerticalLine: false,
                  horizontalInterval: _getYAxisInterval(),
                  getDrawingHorizontalLine: (value) {
                    return FlLine(color: AppColors.border, strokeWidth: 1);
                  },
                ),
                titlesData: FlTitlesData(
                  show: true,
                  rightTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  topTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 40,
                      interval: _getXAxisInterval(),
                      getTitlesWidget: (double value, TitleMeta meta) {
                        final label = _getChartLabel(value.toInt());
                        if (label.isEmpty) return const SizedBox.shrink();

                        return SideTitleWidget(
                          axisSide: meta.axisSide,
                          child: Container(
                            width: 35,
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(
                              label,
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                                fontWeight: FontWeight.w500,
                                fontSize: 10,
                              ),
                              textAlign: TextAlign.center,
                              overflow: TextOverflow.visible,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  leftTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      interval: _getYAxisInterval(),
                      reservedSize: 60,
                      getTitlesWidget: (double value, TitleMeta meta) {
                        return Container(
                          width: 55,
                          padding: const EdgeInsets.only(right: 6),
                          child: Text(
                            _formatYAxisLabel(value),
                            style: const TextStyle(
                              color: AppColors.textSecondary,
                              fontWeight: FontWeight.w500,
                              fontSize: 10,
                            ),
                            textAlign: TextAlign.right,
                            overflow: TextOverflow.visible,
                          ),
                        );
                      },
                    ),
                  ),
                ),
                borderData: FlBorderData(
                  show: true,
                  border: Border.all(color: AppColors.border, width: 1),
                ),
                minX: 0,
                maxX: _getMaxX(),
                minY: 0,
                maxY: _getMaxY(),
                clipData: FlClipData.none(),
                lineBarsData: [
                  LineChartBarData(
                    // La curva se dibuja de izquierda a derecha multiplicando la
                    // altura por `t`; los ejes no se mueven porque el máximo
                    // sale de la serie completa.
                    spots: _escalaY(
                      (_dashboardData['salesData'] as List<FlSpot>?) ??
                          const <FlSpot>[],
                      t,
                    ),
                    isCurved: true,
                    gradient: LinearGradient(
                      colors: [
                        AppColors.primary,
                        AppColors.primary.withOpacity(0.3),
                      ],
                    ),
                    barWidth: 3,
                    isStrokeCapRound: true,
                    dotData: const FlDotData(show: true),
                    belowBarData: BarAreaData(
                      show: true,
                      gradient: LinearGradient(
                        colors: [
                          AppColors.primary.withOpacity(0.3),
                          AppColors.primary.withOpacity(0.1),
                        ],
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                      ),
                    ),
                  ),
                ],
              ),
              // Durante la entrada el dibujo lo lleva `ChartReveal` (la `t` de
              // arriba) y fl_chart no debe animar por su cuenta: con su
              // `duration` por defecto arrancaría en el valor final. Terminada
              // la entrada, sí retargetea suave al cambiar de período.
              duration:
                  t >= 1 ? MotionTokens.chartRetarget : Duration.zero,
              curve: MotionCurves.enter,
            ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildCategorySection() {
    final categoryData =
        _dashboardData['categoryData'] as List<Map<String, dynamic>>? ?? [];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Distribución por Categorías',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w600,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            children: [
              // Pie Chart
              Expanded(
                flex: 3,
                child: SizedBox(
                  height: 200,
                  child: ChartReveal(
                    animate: false,
                    builder: (context, t) => PieChart(
                      PieChartData(
                        sections: _buildPieSections(categoryData, t),
                        borderData: FlBorderData(show: false),
                        sectionsSpace: 2,
                        centerSpaceRadius: 50,
                        startDegreeOffset: -90,
                      ),
                      // La dona la abre `ChartReveal` multiplicando cada valor
                      // por `t`; fl_chart no debe animar además. Ojo:
                      // `PieChart` nombra sus tiempos `swapAnimation*`.
                      swapAnimationDuration:
                          t >= 1 ? MotionTokens.chartRetarget : Duration.zero,
                      swapAnimationCurve: MotionCurves.enter,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              // Legend
              Expanded(
                flex: 2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children:
                      categoryData.map((item) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            children: [
                              Container(
                                width: 12,
                                height: 12,
                                decoration: BoxDecoration(
                                  color: Color(item['color'] ?? 0xFF9E9E9E),
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  item['name'] ?? 'Sin nombre',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: AppColors.textSecondary,
                                    fontWeight: FontWeight.w500,
                                  ),
                                  overflow: TextOverflow.ellipsis,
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
        ),
      ],
    );
  }

  /// Secciones de la dona escaladas por `t`: con `t = 0` no hay anillo y a
  /// medida que sube se abre hasta los valores reales. Multiplicar el valor
  /// mantiene la proporción entre categorías durante toda la entrada.
  List<PieChartSectionData> _buildPieSections(
    List<Map<String, dynamic>> categoryData, [
    double t = 1,
  ]) {
    return categoryData.map((item) {
      return PieChartSectionData(
        color: Color(item['color'] ?? 0xFF9E9E9E),
        value: (item['value'] ?? 0).toDouble() * t,
        radius: 60,
        showTitle: false, // No mostrar títulos en el pie
      );
    }).toList();
  }

  /// Las mismas `FlSpot` con la altura multiplicada por `t`.
  List<FlSpot> _escalaY(List<FlSpot> spots, double t) {
    if (t >= 1) return spots;
    return <FlSpot>[for (final spot in spots) FlSpot(spot.x, spot.y * t)];
  }

  Widget _buildInventorySection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Estado del Inventario',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w600,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            children: [
              Expanded(
                child: _buildInventoryItem(
                  'Sin Stock',
                  '${_dashboardData['outOfStock'] ?? 0}',
                  Icons.warning,
                  AppColors.error,
                ),
              ),
              Container(width: 1, height: 40, color: AppColors.border),
              Expanded(
                child: _buildInventoryItem(
                  'Stock Bajo',
                  '${_dashboardData['lowStock'] ?? 0}',
                  Icons.inventory_2,
                  AppColors.warning,
                ),
              ),
              Container(width: 1, height: 40, color: AppColors.border),
              Expanded(
                child: _buildInventoryItem(
                  'Stock OK',
                  '${_dashboardData['okStock'] ?? 0}',
                  Icons.check_circle,
                  AppColors.success,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildInventoryItem(
    String title,
    String value,
    IconData icon,
    Color color,
  ) {
    return Column(
      children: [
        Icon(icon, size: 24, color: color),
        const SizedBox(height: 8),
        Text(
          value,
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
            color: color,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          title,
          style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  Widget _buildQuickActionsSection() {
    return FutureBuilder<UserRole>(
      future: _permissionsService.getUserRole(),
      builder: (context, snapshot) {
        final userRole = snapshot.data ?? UserRole.none;
        final isAlmacenero = userRole == UserRole.almacenero;
        
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Accesos Rápidos',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 12),
            GridView.count(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisCount: 2,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              childAspectRatio: 2.5,
              children: [
                _buildQuickActionCard(
                  'Productos',
                  Icons.inventory_2,
                  AppColors.primary,
                  () => NavigationGuard.navigateWithPermission(
                    context,
                    '/products-dashboard',
                  ),
                ),
                // Categorías - Solo para Gerente, Supervisor, Auditor (NO Almacenero)
                if (!isAlmacenero)
                  _buildQuickActionCard(
                    'Categorías',
                    Icons.category,
                    AppColors.success,
                    () =>
                        NavigationGuard.navigateWithPermission(context, '/settings'),
                  ),
                _buildQuickActionCard(
                  'Almacenes',
                  Icons.store,
                  AppColors.warning,
                  () =>
                      NavigationGuard.navigateWithPermission(context, '/warehouse'),
                ),
                // Ventas - Solo para Gerente, Supervisor, Auditor (NO Almacenero)
                if (!isAlmacenero)
                  _buildQuickActionCard(
                    'Ventas',
                    Icons.point_of_sale,
                    AppColors.info,
                    () => NavigationGuard.navigateWithPermission(context, '/sales'),
                  ),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _buildQuickActionCard(
    String title,
    IconData icon,
    Color color,
    VoidCallback onTap,
  ) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: AnimatedSurface(
        // Móvil: sin hover (no hay cursor), con press (sí hay dedo).
        hover: false,
        child: Row(
          children: [
            Container(
              width: 4,
              height: double.infinity,
              decoration: BoxDecoration(
                color: color,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(12),
                  bottomLeft: Radius.circular(12),
                ),
              ),
            ),
            const SizedBox(width: 16),
            Icon(icon, size: 24, color: color),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                title,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _getChartLabel(int index) {
    // Usar las etiquetas reales del servicio si están disponibles
    if (_dashboardData != null &&
        _dashboardData['salesLabels'] != null &&
        _dashboardData['salesLabels'] is List<String>) {
      final labels = _dashboardData['salesLabels'] as List<String>;
      return index < labels.length ? labels[index] : '';
    }

    // Fallback a etiquetas estáticas si no hay datos del servicio
    switch (_selectedTimeFilter) {
      case 'Día':
        const labels = ['6AM', '9AM', '12PM', '3PM', '6PM', '9PM'];
        return index < labels.length ? labels[index] : '';
      case 'Semana':
        const labels = ['Lun', 'Mar', 'Mié', 'Jue', 'Vie', 'Sáb', 'Dom'];
        return index < labels.length ? labels[index] : '';
      case '1 mes':
        const labels = ['S1', 'S2', 'S3', 'S4'];
        return index < labels.length ? labels[index] : '';
      case '3 meses':
        const labels = ['Mes 1', 'Mes 2', 'Mes 3'];
        return index < labels.length ? labels[index] : '';
      case '6 meses':
        const labels = ['M1', 'M2', 'M3', 'M4', 'M5', 'M6'];
        return index < labels.length ? labels[index] : '';
      case '1 año':
        const labels = ['Q1', 'Q2', 'Q3', 'Q4'];
        return index < labels.length ? labels[index] : '';
      case '3 años':
        const labels = ['Año 1', 'Año 2', 'Año 3'];
        return index < labels.length ? labels[index] : '';
      case '5 años':
        const labels = ['A1', 'A2', 'A3', 'A4', 'A5'];
        return index < labels.length ? labels[index] : '';
      default:
        return '';
    }
  }

  /// Obtiene el intervalo para mostrar etiquetas en el eje X
  double _getXAxisInterval() {
    final maxX = _getMaxX();

    // Para evitar sobreposición de etiquetas según el período
    switch (_selectedTimeFilter) {
      case 'Día':
        return 1; // Mostrar todas las horas
      case 'Semana':
        return 1; // Mostrar todos los días
      case '1 mes':
        // Para mes, mostrar cada 5 días para evitar sobreposición
        return maxX > 15 ? 5 : 3;
      case '3 meses':
      case '6 meses':
        return maxX > 10 ? 2 : 1;
      case '1 año':
      case '3 años':
      case '5 años':
        return 1;
      default:
        // Lógica general para otros casos
        if (maxX <= 6) {
          return 1;
        } else if (maxX <= 12) {
          return 2;
        } else {
          return (maxX / 5).ceilToDouble();
        }
    }
  }

  double _getMaxX() {
    // Usar el número real de datos si están disponibles
    if (_dashboardData != null && _dashboardData['salesData'] != null) {
      final salesData = _dashboardData['salesData'] as List<FlSpot>;
      if (salesData.isNotEmpty) {
        return salesData.length.toDouble() - 1;
      }
    }

    // Fallback a valores por defecto
    switch (_selectedTimeFilter) {
      case 'Día':
        return 5;
      case 'Semana':
        return 6;
      case '1 mes':
        return 30; // Cambiar de 3 a 30 para días del mes
      case '3 meses':
        return 2;
      case '6 meses':
        return 5;
      case '1 año':
        return 3;
      case '3 años':
        return 2;
      case '5 años':
        return 4;
      default:
        return 6;
    }
  }

  double _getMaxY() {
    // Obtener el valor máximo de los datos reales
    final salesData = _dashboardData['salesData'] as List<FlSpot>? ?? [];
    if (salesData.isEmpty) {
      return 1000; // Valor por defecto
    }

    double maxValue = salesData
        .map((spot) => spot.y)
        .reduce((a, b) => a > b ? a : b);

    // Agregar un 20% de margen superior para que el gráfico se vea mejor
    return maxValue * 1.2;
  }

  double _getYAxisInterval() {
    final maxY = _getMaxY();

    // Calcular intervalo dinámico para mostrar máximo 10 etiquetas
    // Dividir maxY entre 8-10 para obtener un intervalo apropiado
    double targetInterval = maxY / 8;

    // Redondear a números "bonitos"
    if (targetInterval <= 1) {
      return 1;
    } else if (targetInterval <= 2) {
      return 2;
    } else if (targetInterval <= 5) {
      return 5;
    } else if (targetInterval <= 10) {
      return 10;
    } else if (targetInterval <= 20) {
      return 20;
    } else if (targetInterval <= 50) {
      return 50;
    } else if (targetInterval <= 100) {
      return 100;
    } else if (targetInterval <= 200) {
      return 200;
    } else if (targetInterval <= 500) {
      return 500;
    } else if (targetInterval <= 1000) {
      return 1000;
    } else if (targetInterval <= 2000) {
      return 2000;
    } else if (targetInterval <= 5000) {
      return 5000;
    } else if (targetInterval <= 10000) {
      return 10000;
    } else if (targetInterval <= 20000) {
      return 20000;
    } else if (targetInterval <= 50000) {
      return 50000;
    } else if (targetInterval <= 100000) {
      return 100000;
    } else if (targetInterval <= 200000) {
      return 200000;
    } else if (targetInterval <= 500000) {
      return 500000;
    } else if (targetInterval <= 1000000) {
      return 1000000;
    } else if (targetInterval <= 2000000) {
      return 2000000;
    } else if (targetInterval <= 5000000) {
      return 5000000;
    } else {
      return 10000000;
    }
  }

  String _formatYAxisLabel(double value) {
    if (value == 0) return '0';

    if (value >= 1000000) {
      // Para millones, mostrar con 1 decimal si es necesario
      double millions = value / 1000000;
      if (millions == millions.roundToDouble()) {
        return '${millions.toStringAsFixed(0)}M';
      } else {
        return '${millions.toStringAsFixed(1)}M';
      }
    } else if (value >= 1000) {
      // Para miles, sin decimales
      return '${(value / 1000).toStringAsFixed(0)}K';
    } else {
      return value.toStringAsFixed(0);
    }
  }

  /// Formatea valores de moneda para mostrar K y M para números grandes
  String _formatCurrency(double value) {
    if (value == 0) return '0.00';

    if (value >= 1000000) {
      // Para millones, mostrar con 1 decimal
      double millions = value / 1000000;
      if (millions == millions.roundToDouble()) {
        return '${millions.toStringAsFixed(0)}M';
      } else {
        return '${millions.toStringAsFixed(1)}M';
      }
    } else if (value >= 100000) {
      // Para valores >= 100,000, mostrar en K sin decimales
      return '${(value / 1000).toStringAsFixed(0)}K';
    } else {
      // Para valores menores, mostrar con decimales normales
      return value.toStringAsFixed(2);
    }
  }

  /// Monto del fondo con miles por espacio (`1 234.50`), sin abreviar a K/M.
  String _formatFondoMonto(double value) {
    final negativo = value < 0;
    final texto = value.abs().toStringAsFixed(2);
    final partes = texto.split('.');
    final entero = partes.first;
    final buffer = StringBuffer();
    for (var i = 0; i < entero.length; i++) {
      if (i > 0 && (entero.length - i) % 3 == 0) buffer.write(' ');
      buffer.write(entero[i]);
    }
    return '${negativo ? '-' : ''}$buffer.${partes.last}';
  }

  /// Valor principal del KPI Fondo: una línea por moneda (nunca solo CUP).
  String _fondoValor() {
    if (_fondoTotalesPorMoneda.isEmpty) return '0.00';
    final ordenadas = _fondoTotalesPorMoneda.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return ordenadas
        .map((e) => '${_formatFondoMonto(e.value)} ${e.key}')
        .join('\n');
  }

  /// Obtiene la etiqueta de comparación para el período anterior
  String _getPreviousPeriodLabel() {
    switch (_selectedTimeFilter) {
      case 'Día':
        return 'vs ayer';
      case 'Semana':
        return 'vs semana anterior';
      case '1 mes':
        return 'vs mes anterior';
      case '3 meses':
        return 'vs 3 meses anteriores';
      case '6 meses':
        return 'vs 6 meses anteriores';
      case '1 año':
        return 'vs año anterior';
      case '3 años':
        return 'vs 3 años anteriores';
      case '5 años':
        return 'vs 5 años anteriores';
      default:
        return 'vs período anterior';
    }
  }

  void _onBottomNavTap(int index) {
    // El AdminBottomNavigation ya maneja la navegación automáticamente
    // Esta función se mantiene por compatibilidad pero no es necesaria
    // ya que AdminBottomNavigation usa _handleTap internamente
  }

  Widget _buildUsdRateChip() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.primary.withOpacity(0.3)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.1),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.attach_money, size: 16, color: AppColors.primary),
          const SizedBox(width: 4),
          _isLoadingUsdRate
              ? SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: AppColors.primary,
                ),
              )
              : Text(
                'USD: \$${_usdRate.toStringAsFixed(0)}',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
        ],
      ),
    );
  }

  Future<void> _checkForChangelog() async {
    try {
      // Obtener el changelog más reciente para obtener la versión actual
      final changelog = await _changelogService.getLatestChangelog();
      if (changelog == null) return;

      // Verificar si es primera vez o hay nueva versión
      final shouldShowChangelog = await _userPreferencesService
          .isFirstTimeOpening(changelog.version);

      if (shouldShowChangelog) {
        // Wait a bit for the screen to load
        await Future.delayed(const Duration(milliseconds: 1500));

        if (mounted) {
          await showDialog(
            context: context,
            barrierDismissible: false,
            builder: (context) => ChangelogDialog(changelog: changelog),
          );

          // Guardar la versión actual del changelog
          await _userPreferencesService.saveAppVersion(changelog.version);
          print(
            '📱 Changelog mostrado y versión guardada: ${changelog.version}',
          );
        }
      } else {
        print(
          '📱 Changelog no mostrado - Versión actual: ${changelog.version}',
        );
      }
    } catch (e) {
      debugPrint('Error checking changelog: $e');
    }
  }
}

/// Icono que gira mientras la pantalla carga y se queda quieto en reposo.
///
/// Tiene su propio `AnimationController` porque el giro es una línea de tiempo
/// independiente de la entrada de las tarjetas: si colgara del mismo controller
/// que el `RevealGroup`, girar el icono reiniciaría la entrada. El giro no
/// aporta información que no dé ya la barra de progreso; existe para que el
/// icono diga «estoy trabajando» sin mover nada del layout.
class _RotatingIcon extends StatefulWidget {
  const _RotatingIcon({
    required this.icon,
    required this.spinning,
    required this.size,
    required this.color,
  });

  final IconData icon;
  final bool spinning;
  final double size;
  final Color color;

  @override
  State<_RotatingIcon> createState() => _RotatingIconState();
}

class _RotatingIconState extends State<_RotatingIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    // El kit no tiene un token de giro; se reutiliza `MotionTokens.chart`
    // (700 ms por vuelta) para no escribir una `Duration` a mano, que es justo
    // lo que vigila `test/motion_contract_test.dart`.
    _controller = AnimationController(
      vsync: this,
      duration: MotionTokens.chart,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // `MediaQuery` no se lee en `initState`; aquí ya está disponible. Si el
    // sistema pide reducir movimiento, el giro no arranca nunca.
    if (widget.spinning && !prefersReducedMotion(context)) {
      if (!_controller.isAnimating && _controller.value == 0) {
        _controller.repeat();
      }
    } else {
      _detener();
    }
  }

  @override
  void didUpdateWidget(_RotatingIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.spinning != widget.spinning) {
      if (widget.spinning && !prefersReducedMotion(context)) {
        _controller.repeat();
      } else {
        _detener();
      }
    }
  }

  /// Parar **y** volver a cero: dejarlo donde cayó lo congelaría torcido.
  void _detener() {
    if (!_controller.isAnimating && _controller.value == 0) return;
    _controller.stop();
    _controller.value = 0;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final icono = Icon(widget.icon, size: widget.size, color: widget.color);
    // Con movimiento reducido el icono se pinta quieto: girar es movimiento
    // decorativo, y la barra de progreso ya informa de la carga.
    if (prefersReducedMotion(context)) return icono;
    return RotationTransition(turns: _controller, child: icono);
  }
}

/// Esqueleto del dashboard móvil: la composición real (filtro, KPIs, gráficos,
/// inventario y accesos) en formas grises.
///
/// Nada de cifras de relleno: un cero se lee como un dato medido y el contrato
/// del repo prohíbe inventar datos, así que aquí solo hay cajas.
class _DashboardSkeleton extends StatelessWidget {
  const _DashboardSkeleton();

  @override
  Widget build(BuildContext context) {
    return SkeletonScope(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: const [
            // Filtro de tiempo
            SkeletonPanel(
              child: Row(
                children: [
                  SkeletonBox(width: 24, height: 24, radius: 6),
                  SizedBox(width: 12),
                  SkeletonBox(width: 60, height: 14),
                  SizedBox(width: 16),
                  Expanded(
                    child: SkeletonBox(
                      width: double.infinity,
                      height: 36,
                      radius: 8,
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(height: 24),
            // Fila de título + refrescar
            SkeletonBox(width: 170, height: 18),
            SizedBox(height: 12),
            // KPI a lo ancho y pareja de KPIs
            SkeletonPanel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SkeletonBox(width: 90, height: 12),
                  SizedBox(height: 12),
                  SkeletonBox(width: 170, height: 22),
                  SizedBox(height: 10),
                  SkeletonBox(width: 120, height: 11),
                ],
              ),
            ),
            SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: SkeletonPanel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SkeletonBox(width: 70, height: 12),
                        SizedBox(height: 12),
                        SkeletonBox(width: 90, height: 22),
                        SizedBox(height: 10),
                        SkeletonBox(width: 80, height: 11),
                      ],
                    ),
                  ),
                ),
                SizedBox(width: 12),
                Expanded(
                  child: SkeletonPanel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SkeletonBox(width: 70, height: 12),
                        SizedBox(height: 12),
                        SkeletonBox(width: 90, height: 22),
                        SizedBox(height: 10),
                        SkeletonBox(width: 80, height: 11),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            SizedBox(height: 24),
            // Gráfico de ventas
            SkeletonBox(width: 200, height: 18),
            SizedBox(height: 12),
            SkeletonPanel(
              child: SkeletonBox(
                width: double.infinity,
                height: 190,
                radius: 8,
              ),
            ),
            SizedBox(height: 24),
            // Dona + leyenda
            SkeletonBox(width: 220, height: 18),
            SizedBox(height: 12),
            SkeletonPanel(
              child: Row(
                children: [
                  SkeletonBox(width: 150, height: 150, radius: 75),
                  SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SkeletonBox(width: double.infinity, height: 12),
                        SizedBox(height: 10),
                        SkeletonBox(width: double.infinity, height: 12),
                        SizedBox(height: 10),
                        SkeletonBox(width: double.infinity, height: 12),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(height: 24),
            // Accesos rápidos
            SkeletonBox(width: 150, height: 18),
            SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: SkeletonBox(height: 64, radius: 12)),
                SizedBox(width: 12),
                Expanded(child: SkeletonBox(height: 64, radius: 12)),
              ],
            ),
            SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: SkeletonBox(height: 64, radius: 12)),
                SizedBox(width: 12),
                Expanded(child: SkeletonBox(height: 64, radius: 12)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
