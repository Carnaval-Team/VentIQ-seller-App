import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';
import '../config/app_colors.dart';
import '../widgets/admin_drawer.dart';
import '../widgets/admin_bottom_navigation.dart';
import '../services/dashboard_service.dart';
import '../services/currency_service.dart';
import '../services/user_preferences_service.dart';
import '../services/permissions_service.dart';
import '../services/notification_service.dart';
import '../services/store_selector_service.dart';
import '../widgets/admin_ai_assistant_sheet.dart';
import '../widgets/notification_widget.dart';
import '../widgets/onboarding_burbuja.dart';

class DashboardWebScreen extends StatefulWidget {
  const DashboardWebScreen({super.key});

  @override
  State<DashboardWebScreen> createState() => _DashboardWebScreenState();
}

class _DashboardWebScreenState extends State<DashboardWebScreen> {
  bool _isLoading = true;
  Map<String, dynamic> _dashboardData = {};
  String _selectedTimeFilter = '1 mes';
  final DashboardService _dashboardService = DashboardService();
  final UserPreferencesService _userPreferencesService =
      UserPreferencesService();
  final PermissionsService _permissionsService = PermissionsService();
  final NotificationService _notificationService = NotificationService();

  String _currentStoreName = 'Cargando...';
  List<Map<String, dynamic>> _userStores = [];
  double _usdRate = 0.0;
  bool _isLoadingUsdRate = false;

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
    _loadStoreInfo();
    _loadDashboardData();
    // En web `/dashboard` resuelve a ESTA pantalla, no a `DashboardScreen`
    // (móvil). Sin esta línea el dashboard web se quedaba sin campana, sin
    // realtime y sin aviso de producto agotado, aunque el móvil sí los tenía.
    _notificationService.initialize();
  }

  Future<void> _loadStoreInfo() async {
    try {
      final stores = await _userPreferencesService.getUserStores();
      final currentStoreInfo =
          await _userPreferencesService.getCurrentStoreInfo();

      setState(() {
        _userStores = stores;
        _currentStoreName =
            currentStoreInfo?['denominacion'] ?? 'Tienda Principal';
      });
    } catch (e) {
      print('❌ Error loading store info: $e');
      setState(() {
        _currentStoreName = 'Tienda Principal';
      });
    }
  }

  void _loadDashboardData() async {
    setState(() {
      _isLoading = true;
    });

    try {
      print('💱 Fetching exchange rates...');
      await CurrencyService.fetchAndUpdateExchangeRates();

      _loadUsdRate();

      final hasValidStore = await DashboardService.validateSupervisorStore();

      if (!hasValidStore) {
        print('❌ Supervisor no tiene id_tienda válido');
        _loadMockData();
        return;
      }

      print('🔄 Loading dashboard data for period: $_selectedTimeFilter');
      final realData = await DashboardService.getStoreAnalysis(
        periodo: _selectedTimeFilter,
      );

      if (realData != null) {
        print('✅ Real data loaded successfully');
        setState(() {
          _dashboardData = realData;
          _isLoading = false;
        });
      } else {
        print('⚠️ No real data available, using mock data');
        _loadMockData();
      }
    } catch (e) {
      print('❌ Error loading dashboard data: $e');
      _loadMockData();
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
        _usdRate = 440.0;
        _isLoadingUsdRate = false;
      });
    }
  }

  void _loadMockData() {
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

    final selectedStore = await showDialog<Map<String, dynamic>>(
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
                    final storeId = store['id_tienda'] as int;
                    final isCurrentStore =
                        store['denominacion'] == _currentStoreName;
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
                        store['denominacion'] ?? 'Tienda ${store['id_tienda']}',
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
                          Text('ID: ${store['id_tienda']}'),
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
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancelar'),
            ),
          ],
        );
      },
    );

    final tiendaActual = await _userPreferencesService.getIdTienda();
    if (selectedStore != null && selectedStore['id_tienda'] != tiendaActual) {
      await _switchStore(selectedStore);
    }
  }

  /// Obtener color según el rol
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

  Future<void> _switchStore(Map<String, dynamic> store) async {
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

      final storeId = store['id_tienda'] as int;
      final selector = StoreSelectorService();
      await selector.initialize();
      Store? tienda;
      for (final candidata in selector.userStores) {
        if (candidata.id == storeId) {
          tienda = candidata;
          break;
        }
      }
      tienda ??= Store(
        id: storeId,
        denominacion: (store['denominacion'] as String?) ?? 'Tienda $storeId',
        createdAt: DateTime.now(),
      );

      // Misma ruta que el selector del app bar y el dashboard móvil:
      // preferencias, cachés de la tienda y menú.
      _permissionsService.clearAllCache();
      await selector.selectStore(tienda);

      final userRole = await _permissionsService.getUserRoleForStore(storeId);
      print(
        '🔄 Rol obtenido para tienda $storeId: ${_permissionsService.getRoleName(userRole)}',
      );

      final rolesByStore = await _userPreferencesService.getUserRolesByStore();
      rolesByStore[storeId] =
          _permissionsService.getRoleName(userRole).toLowerCase();
      await _userPreferencesService.saveUserRolesByStore(rolesByStore);
      if (!mounted) return;
      print('💾 Rol guardado para tienda $storeId: ${rolesByStore[storeId]}');

      setState(() {
        _currentStoreName = tienda!.denominacion;
      });
      _loadDashboardData();

      // Close loading dialog
      if (mounted) {
        Navigator.of(context).pop();

        // Show success message
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Cambiado a: ${store['denominacion']}'),
            backgroundColor: Colors.green,
            duration: const Duration(seconds: 2),
          ),
        );
      }

      // En web recarga la página para que las pantallas ya montadas
      // vuelvan a leer la tienda nueva. En otras plataformas es no-op.
      selector.reloadAfterStoreSwitchIfWeb();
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
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        titleSpacing: 20,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _currentStoreName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w600,
                fontSize: 17,
                letterSpacing: -0.2,
              ),
            ),
            Text(
              'Inventtia Gestión · Dashboard',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Colors.white.withOpacity(0.72),
                fontWeight: FontWeight.w400,
                fontSize: 11,
                height: 1.25,
              ),
            ),
          ],
        ),
        centerTitle: false,
        backgroundColor: AppColors.primary,
        elevation: 0,
        scrolledUnderElevation: 0,
        // Degradado sutil azul → azul oscuro: da profundidad sin ensuciar y
        // mantiene el contraste del texto blanco.
        flexibleSpace: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [AppColors.primary, AppColors.primaryDark],
            ),
          ),
        ),
        iconTheme: const IconThemeData(color: Colors.white),
        actions: [
          if (_userStores.length > 1)
            IconButton(
              icon: const Icon(Icons.store, color: Colors.white),
              onPressed: _showStoreSelectionDialog,
              tooltip: 'Seleccionar Tienda: $_currentStoreName',
            ),
          IconButton(
            icon: const Icon(Icons.support_agent, color: Colors.white),
            onPressed: () => AdminAiAssistantSheet.show(context),
            tooltip: 'Asistente de ayuda',
          ),
          // Campana de notificaciones: el dashboard web no la tenía. Es la
          // misma que la del dashboard móvil, sobre el mismo
          // `NotificationService`, así que las dos vistas comparten contador,
          // realtime y panel.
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
          _isLoading ? _buildLoadingState() : _buildWebDashboard(),
          Positioned(bottom: 16, left: 16, child: _buildUsdRateChip()),
          // Checklist de activación, flotante abajo a la derecha (estilo
          // Stripe). En web `/dashboard` resuelve a esta pantalla, no a
          // `dashboard_screen.dart`: sin esta línea el Dueño de una tienda en
          // borrador no veía el aviso por ningún sitio.
          //
          // `margenDerecho: 84` la pone **a la izquierda** del FAB de
          // accesos rápidos, compartiendo su línea de base. No se puede apilar
          // encima: por arriba arranca el FAB del asistente de IA
          // (`ai_assistant_overlay.dart`), que el usuario puede arrastrar a
          // cualquier parte de la pantalla. Se mueve el aviso, no los botones:
          // esos son permanentes y llevan ahí desde antes.
          const OnboardingBurbuja(margenDerecho: 84),
        ],
      ),
      endDrawer: const AdminDrawer(),
      // La barra inferior se mantiene también en escritorio: es la navegación
      // que el usuario ya conoce de la app Android y el cliente la pidió así.
      bottomNavigationBar: AdminBottomNavigation(
        currentIndex: 0,
        onTap: _onBottomNavTap,
      ),
      floatingActionButton: _buildSpeedDialFAB(),
    );
  }

  Widget _buildLoadingState() {
    return const Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          CircularProgressIndicator(color: AppColors.primary),
          SizedBox(height: 16),
          Text(
            'Cargando dashboard...',
            style: TextStyle(fontSize: 16, color: AppColors.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _buildWebDashboard() {
    final screenWidth = MediaQuery.of(context).size.width;
    final isWide = screenWidth >= 1200;
    final isMedium = screenWidth >= 900;
    final padding = isWide ? 24.0 : 16.0;

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(padding, 16, padding, 20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1800),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // AlertaPendientesCard (compras) oculto a propósito en el dashboard.
              _buildPageHeader(isWide),
              const SizedBox(height: 14),
              _buildWebKPISection(isWide: isWide, isMedium: isMedium),
              const SizedBox(height: 14),
              _buildChartsRow(),
              const SizedBox(height: 14),
              _buildInventorySection(),
              const SizedBox(height: 76), // Espacio para el FAB
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPageHeader(bool isWide) {
    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text(
          'Dashboard / Resumen',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w500,
            letterSpacing: 0.2,
            color: AppColors.textLight,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Resumen ejecutivo',
          style: TextStyle(
            fontSize: isWide ? 22 : 19,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.4,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          '$_currentStoreName · $_selectedTimeFilter',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 11.5,
            color: AppColors.textSecondary,
          ),
        ),
      ],
    );

    final controls = Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Flexible(child: _buildPeriodSelector()),
        const SizedBox(width: 8),
        _iconAction(
          icon: Icons.refresh_rounded,
          tooltip: 'Actualizar datos',
          onPressed: _loadDashboardData,
        ),
      ],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 820) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [title, const SizedBox(height: 16), controls],
          );
        }
        return Row(
          children: [
            Expanded(flex: 4, child: title),
            const SizedBox(width: 16),
            Expanded(flex: 6, child: controls),
          ],
        );
      },
    );
  }

  Widget _buildPeriodSelector() {
    // `_timeFilterOptions` está en orden descendente; se pinta del período más
    // corto al más largo, que es como se lee un selector de fechas.
    final options = _timeFilterOptions.reversed.toList();

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF1F2937).withOpacity(0.05),
            blurRadius: 3,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Wrap(
        spacing: 2,
        runSpacing: 2,
        children:
            options.map((value) {
              final selected = value == _selectedTimeFilter;
              return TextButton(
                onPressed: () {
                  if (value == _selectedTimeFilter) return;
                  setState(() {
                    _selectedTimeFilter = value;
                  });
                  _loadDashboardData();
                },
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  backgroundColor:
                      selected ? AppColors.primary.withOpacity(0.10) : null,
                  foregroundColor:
                      selected ? AppColors.primary : AppColors.textSecondary,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                  textStyle: TextStyle(
                    fontSize: 12,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
                child: Text(value),
              );
            }).toList(),
      ),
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
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onPressed,
          child: Container(
            width: 34,
            height: 34,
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

  Widget _buildWebKPISection({required bool isWide, required bool isMedium}) {
    final salesChange = (_dashboardData['salesChange'] as num?)?.toDouble();
    final ordersChange = (_dashboardData['ordersChange'] as num?)?.toDouble();
    final expensesChange = (_dashboardData['expensesChange'] as num?)?.toDouble();
    final salesData = _dashboardData['salesData'] as List<FlSpot>? ?? const [];
    final outOfStock = (_dashboardData['outOfStock'] as num?)?.toInt() ?? 0;

    final cards = <Widget>[
      _buildKpiCard(
        label: 'Ventas total',
        value:
            '\$${_formatCurrency((_dashboardData['totalSales'] as num?)?.toDouble() ?? 0.0)}',
        icon: Icons.trending_up,
        accent: AppColors.success,
        trend: salesChange,
        hint: 'Sin comparación previa',
        sparkline: salesData,
        onTap: () => Navigator.pushNamed(context, '/sales'),
      ),
      _buildKpiCard(
        label: 'Órdenes',
        value: '${_dashboardData['totalOrders'] ?? 0}',
        icon: Icons.receipt_long,
        accent: AppColors.info,
        trend: ordersChange,
        hint: 'Órdenes del período',
        sparkline: salesData,
        onTap: () => Navigator.pushNamed(context, '/inventory'),
      ),
      _buildKpiCard(
        label: 'Productos',
        value: '${_dashboardData['totalProducts'] ?? 0}',
        icon: Icons.inventory_2_outlined,
        accent: AppColors.warning,
        note: '$outOfStock sin stock',
        hint: 'Catálogo activo',
        onTap: () => Navigator.pushNamed(context, '/products'),
      ),
      _buildKpiCard(
        label: 'Gastos',
        value:
            '\$${_formatCurrency((_dashboardData['totalExpenses'] as num?)?.toDouble() ?? 0.0)}',
        icon: Icons.money_off,
        accent: AppColors.error,
        trend: expensesChange,
        hint: 'Egresos del período · se registran en el fondo',
        sparkline: salesData,
        trendIsGoodWhenPositive: false,
        // Los egresos se cargan al Fondo de Inversión: esta cifra solo tiene
        // sentido como puerta a la pantalla que los registra.
        onTap: () => Navigator.pushNamed(context, '/fondo-inversion'),
      ),
    ];

    if (isWide) {
      return Row(children: _spacedRow(cards, 16));
    }
    if (isMedium) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: _spacedRow(cards.sublist(0, 2), 16)),
          const SizedBox(height: 16),
          Row(children: _spacedRow(cards.sublist(2), 16)),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < cards.length; i++) ...[
          cards[i],
          if (i != cards.length - 1) const SizedBox(height: 12),
        ],
      ],
    );
  }

  List<Widget> _spacedRow(List<Widget> children, double gap) {
    final result = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      result.add(Expanded(child: children[i]));
      if (i != children.length - 1) result.add(SizedBox(width: gap));
    }
    return result;
  }

  Widget _buildKpiCard({
    required String label,
    required String value,
    required IconData icon,
    required Color accent,
    double? trend,
    String? note,
    String? hint,
    List<FlSpot>? sparkline,
    VoidCallback? onTap,
    bool trendIsGoodWhenPositive = true,
  }) {
    final hasTrend = trend != null;
    final trendIsGood = !hasTrend || (trend >= 0) == trendIsGoodWhenPositive;
    final trendColor = hasTrend
        ? (trendIsGood ? AppColors.success : AppColors.error)
        : accent;

    final card = Container(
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
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // La barra de acento va como hijo y no como borde: un `Border` no
          // uniforme no admite `borderRadius` y la tarjeta se rompe.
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
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: accent.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(icon, size: 16, color: accent),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Container(height: 1, color: AppColors.border),
                const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Flexible(
                      child: Text(
                        value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 22,
                          height: 1.15,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.5,
                          color: AppColors.textPrimary,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    if (sparkline != null && sparkline.length > 1) ...[
                      const SizedBox(width: 6),
                      SizedBox(
                        width: 54,
                        height: 22,
                        child: CustomPaint(
                          painter: _SparklinePainter(
                            spots: sparkline,
                            color: accent,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 6),
                if (hasTrend)
                  _buildTrendChip(trend, trendColor)
                else if (note != null)
                  Text(
                    note,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: accent,
                    ),
                  )
                else
                  Text(
                    hint ?? 'Este período',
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
        ],
      ),
    );

    if (onTap == null) return card;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: card,
      ),
    );
  }

  Widget _buildTrendChip(double trend, Color color) {
    final positive = trend >= 0;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.10),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withOpacity(0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            positive ? Icons.trending_up : Icons.trending_down,
            size: 13,
            color: color,
          ),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              '${positive ? '+' : ''}${trend.toStringAsFixed(1)}% vs. anterior',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildChartsRow() {
    final screenWidth = MediaQuery.of(context).size.width;
    final isLargeScreen = screenWidth > 1200;

    if (isLargeScreen) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(flex: 8, child: _buildSalesChart()),
          const SizedBox(width: 16),
          Expanded(flex: 5, child: _buildCategoryChart()),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSalesChart(),
        const SizedBox(height: 16),
        _buildCategoryChart(),
      ],
    );
  }

  Widget _buildSalesChart() {
    final spots = _dashboardData['salesData'] as List<FlSpot>? ?? const [];

    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Tendencia de ventas',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.2,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Últimos $_selectedTimeFilter',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              _periodPill(_selectedTimeFilter),
              const SizedBox(width: 10),
              _legendDot('Ventas', AppColors.primary),
              const SizedBox(width: 2),
              _buildCardMenu(
                detailLabel: 'Ver ventas',
                onDetail: () => Navigator.pushNamed(context, '/sales'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(height: 1, color: AppColors.border),
          const SizedBox(height: 10),
          SizedBox(
            height: 186,
            child:
                spots.isEmpty
                    ? const Center(
                      child: Text(
                        'Sin datos para el período',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: AppColors.textLight,
                        ),
                      ),
                    )
                    : LineChart(
                      LineChartData(
                        gridData: FlGridData(
                          show: true,
                          drawVerticalLine: false,
                          horizontalInterval: _getYAxisInterval(),
                          getDrawingHorizontalLine:
                              (value) =>
                                  const FlLine(
                                    color: Color(0xFFEFF1F5),
                                    strokeWidth: 1,
                                  ),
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
                              reservedSize: 30,
                              interval: _getXAxisInterval(),
                              getTitlesWidget: (double value, TitleMeta meta) {
                                final label = _getChartLabel(value.toInt());
                                if (label.isEmpty) {
                                  return const SizedBox.shrink();
                                }
                                return Padding(
                                  padding: const EdgeInsets.only(top: 8),
                                  child: Text(
                                    label,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      color: AppColors.textLight,
                                      fontWeight: FontWeight.w500,
                                      fontSize: 10,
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
                              reservedSize: 52,
                              getTitlesWidget: (double value, TitleMeta meta) {
                                return Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: Text(
                                    _formatYAxisLabel(value),
                                    textAlign: TextAlign.right,
                                    style: const TextStyle(
                                      color: AppColors.textLight,
                                      fontWeight: FontWeight.w500,
                                      fontSize: 10,
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                        borderData: FlBorderData(show: false),
                        minX: 0,
                        maxX: _getMaxX(),
                        minY: 0,
                        maxY: _getMaxY(),
                        clipData: FlClipData.none(),
                        lineTouchData: LineTouchData(
                          touchTooltipData: LineTouchTooltipData(
                            getTooltipItems:
                                (touchedSpots) => touchedSpots
                                    .map(
                                      (spot) => LineTooltipItem(
                                        '\$ ${_formatCurrency(spot.y)}',
                                        const TextStyle(
                                          color: Colors.white,
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    )
                                    .toList(),
                          ),
                        ),
                        lineBarsData: [
                          LineChartBarData(
                            spots: spots,
                            isCurved: true,
                            gradient: const LinearGradient(
                              colors: [AppColors.primary, Color(0xFF4A90E2)],
                            ),
                            barWidth: 2.4,
                            isStrokeCapRound: true,
                            dotData: FlDotData(
                              show: true,
                              getDotPainter:
                                  (spot, percent, bar, index) =>
                                      FlDotCirclePainter(
                                        radius: 3,
                                        color: Colors.white,
                                        strokeWidth: 2,
                                        strokeColor: AppColors.primary,
                                      ),
                            ),
                            belowBarData: BarAreaData(
                              show: true,
                              gradient: LinearGradient(
                                colors: [
                                  AppColors.primary.withOpacity(0.22),
                                  AppColors.primary.withOpacity(0.0),
                                ],
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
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

  Widget _buildCategoryChart() {
    final categoryData =
        _dashboardData['categoryData'] as List<Map<String, dynamic>>? ??
        const [];
    final total = categoryData.fold<double>(
      0,
      (sum, item) => sum + ((item['value'] as num?)?.toDouble() ?? 0),
    );

    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Distribución por categorías',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.2,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${categoryData.length} categorías con movimiento',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              _buildCardMenu(
                detailLabel: 'Ver categorías',
                onDetail: () => Navigator.pushNamed(context, '/categories'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(height: 1, color: AppColors.border),
          const SizedBox(height: 12),
          Row(
            children: [
              SizedBox(
                width: 140,
                height: 140,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    PieChart(
                      PieChartData(
                        sections: _buildPieSections(categoryData),
                        borderData: FlBorderData(show: false),
                        sectionsSpace: 3,
                        centerSpaceRadius: 26,
                        startDegreeOffset: -90,
                      ),
                    ),
                    Text(
                      '${categoryData.length}',
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        height: 1.1,
                        color: AppColors.textPrimary,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children:
                      categoryData.take(5).map((item) {
                        final value =
                            (item['value'] as num?)?.toDouble() ?? 0;
                        final pct = total <= 0 ? 0.0 : (value / total) * 100;
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: Color(item['color'] ?? 0xFF9E9E9E),
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  item['name'] ?? 'Sin nombre',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    color: AppColors.textSecondary,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                _formatCompact(value),
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                  color: AppColors.textLight,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                              const SizedBox(width: 8),
                              SizedBox(
                                width: 34,
                                child: Text(
                                  '${pct.toStringAsFixed(0)}%',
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
          const SizedBox(height: 8),
          Container(height: 1, color: AppColors.border),
          const SizedBox(height: 2),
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
              child: const Text('Ver detalle de categorías'),
            ),
          ),
        ],
      ),
    );
  }

  List<PieChartSectionData> _buildPieSections(
    List<Map<String, dynamic>> categoryData,
  ) {
    return categoryData.map((item) {
      return PieChartSectionData(
        color: Color(item['color'] ?? 0xFF9E9E9E),
        value: (item['value'] ?? 0).toDouble(),
        radius: 40,
        showTitle: false, // No mostrar títulos en el pie
      );
    }).toList();
  }

  Widget _buildInventorySection() {
    final outOfStock = (_dashboardData['outOfStock'] as num?)?.toInt() ?? 0;
    final lowStock = (_dashboardData['lowStock'] as num?)?.toInt() ?? 0;
    final okStock = (_dashboardData['okStock'] as num?)?.toInt() ?? 0;
    final total = outOfStock + lowStock + okStock;

    final stats = <Widget>[
      _buildInventoryStat(
        label: 'Sin stock',
        count: outOfStock,
        color: AppColors.error,
        total: total,
        status: 'Acción crítica',
      ),
      _buildInventoryStat(
        label: 'Stock bajo',
        count: lowStock,
        color: AppColors.warning,
        total: total,
        status: 'Revisar pedidos',
      ),
      _buildInventoryStat(
        label: 'Stock OK',
        count: okStock,
        color: AppColors.success,
        total: total,
        status: 'Normal',
      ),
    ];

    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Estado del inventario',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.2,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '$total productos monitoreados',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton.icon(
                onPressed: () => Navigator.pushNamed(context, '/inventory'),
                icon: const Icon(Icons.arrow_forward_rounded, size: 16),
                label: const Text('Ver inventario'),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.primary,
                  textStyle: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(height: 1, color: AppColors.border),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth < 720) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < stats.length; i++) ...[
                      stats[i],
                      if (i != stats.length - 1)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 10),
                          child: Divider(height: 1, color: AppColors.border),
                        ),
                    ],
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < stats.length; i++) ...[
                    Expanded(child: stats[i]),
                    if (i != stats.length - 1)
                      Container(
                        width: 1,
                        height: 50,
                        margin: const EdgeInsets.symmetric(horizontal: 16),
                        color: AppColors.border,
                      ),
                  ],
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildInventoryStat({
    required String label,
    required int count,
    required Color color,
    required int total,
    required String status,
  }) {
    final pct = total <= 0 ? 0.0 : count / total;
    final pctLabel = '${(pct * 100).toStringAsFixed(1)}%';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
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
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '$count',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                height: 1.1,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: pct,
            minHeight: 6,
            backgroundColor: color.withOpacity(0.12),
            valueColor: AlwaysStoppedAnimation<Color>(color),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: Text(
                '$pctLabel del catálogo',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11,
                  color: AppColors.textLight,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              status,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// Contenedor base de las tarjetas del dashboard: blanco, radio 12, borde
  /// hairline y sombra mínima del design system.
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

  /// Pastilla compacta con el período activo, al estilo del selector de año
  /// que acompaña a los gráficos.
  Widget _periodPill(String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.border),
      ),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: AppColors.textSecondary,
        ),
      ),
    );
  }

  String _formatCompact(double value) {
    if (value >= 1000000) {
      return '${(value / 1000000).toStringAsFixed(1)}M';
    }
    if (value >= 1000) {
      return '${(value / 1000).toStringAsFixed(1)}K';
    }
    return value.toStringAsFixed(0);
  }

  /// Menú de tres puntos de las tarjetas de gráficos.
  Widget _buildCardMenu({
    required String detailLabel,
    required VoidCallback onDetail,
  }) {
    return PopupMenuButton<String>(
      tooltip: 'Opciones',
      padding: EdgeInsets.zero,
      icon: const Icon(Icons.more_horiz, size: 20, color: AppColors.textLight),
      onSelected: (value) {
        if (value == 'refresh') {
          _loadDashboardData();
        } else if (value == 'detail') {
          onDetail();
        }
      },
      itemBuilder:
          (context) => [
            const PopupMenuItem<String>(
              value: 'refresh',
              height: 40,
              child: Text(
                'Actualizar datos',
                style: TextStyle(fontSize: 13),
              ),
            ),
            PopupMenuItem<String>(
              value: 'detail',
              height: 40,
              child: Text(detailLabel, style: const TextStyle(fontSize: 13)),
            ),
          ],
    );
  }

  Widget _buildSpeedDialFAB() {
    return FloatingActionButton(
      onPressed: () {
        _showQuickActionsDialog();
      },
      backgroundColor: AppColors.primary,
      elevation: 8.0,
      child: const Icon(Icons.apps, color: Colors.white),
    );
  }

  void _showQuickActionsDialog() {
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.apps, color: AppColors.primary),
              SizedBox(width: 8),
              Text('Accesos Rápidos'),
            ],
          ),
          content: SizedBox(
            width: 300,
            child: GridView.count(
              shrinkWrap: true,
              crossAxisCount: 2,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              childAspectRatio: 1.2,
              children: [
                _buildQuickActionItem(
                  'Productos',
                  Icons.inventory_2,
                  AppColors.primary,
                  () => Navigator.pushNamed(context, '/products'),
                ),
                _buildQuickActionItem(
                  'Categorías',
                  Icons.category,
                  AppColors.success,
                  () => Navigator.pushNamed(context, '/categories'),
                ),
                _buildQuickActionItem(
                  'Inventario',
                  Icons.warehouse,
                  AppColors.warning,
                  () => Navigator.pushNamed(context, '/inventory'),
                ),
                _buildQuickActionItem(
                  'Ventas',
                  Icons.point_of_sale,
                  AppColors.info,
                  () => Navigator.pushNamed(context, '/sales'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cerrar'),
            ),
          ],
        );
      },
    );
  }

  Widget _buildQuickActionItem(
    String title,
    IconData icon,
    Color color,
    VoidCallback onTap,
  ) {
    return InkWell(
      onTap: () {
        Navigator.of(context).pop(); // Cerrar diálogo
        onTap(); // Ejecutar acción
      },
      borderRadius: BorderRadius.circular(12),
      child: Container(
        decoration: BoxDecoration(
          color: color.withOpacity(0.1),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withOpacity(0.3)),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 32, color: color),
            const SizedBox(height: 8),
            Text(
              title,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: color,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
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
          const Icon(Icons.attach_money, size: 16, color: AppColors.primary),
          const SizedBox(width: 4),
          _isLoadingUsdRate
              ? const SizedBox(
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

  String _formatCurrency(double value) {
    if (value == 0) return '0.00';
    if (value >= 1000000) {
      double millions = value / 1000000;
      return '${millions.toStringAsFixed(1)}M';
    } else if (value >= 100000) {
      return '${(value / 1000).toStringAsFixed(0)}K';
    } else {
      return value.toStringAsFixed(2);
    }
  }

  String _getChartLabel(int index) {
    // Usar las etiquetas reales del servicio si están disponibles
    if (_dashboardData['salesLabels'] != null &&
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
    if (_dashboardData['salesData'] != null) {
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

    // Un período sin ventas deja el máximo en 0 y fl_chart no dibuja un eje
    // con minY == maxY.
    if (maxValue <= 0) {
      return 1000;
    }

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

  void _onBottomNavTap(int index) {
    switch (index) {
      case 0:
        break;
      case 1:
        Navigator.pushNamed(context, '/products');
        break;
      case 2:
        Navigator.pushNamed(context, '/inventory');
        break;
      case 3:
        Navigator.pushNamed(context, '/settings');
        break;
    }
  }
}

/// Sparkline mínima para las tarjetas KPI: reutiliza los puntos del gráfico de
/// ventas para dibujar una línea con relleno degradado, sin otro paquete.
class _SparklinePainter extends CustomPainter {
  _SparklinePainter({required this.spots, required this.color});

  final List<FlSpot> spots;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (spots.length < 2 || size.width <= 0 || size.height <= 0) {
      return;
    }

    var minY = spots.first.y;
    var maxY = spots.first.y;
    for (final spot in spots) {
      if (spot.y < minY) minY = spot.y;
      if (spot.y > maxY) maxY = spot.y;
    }
    final range = (maxY - minY) < 0.0001 ? 1.0 : maxY - minY;

    final line = Path();
    for (var i = 0; i < spots.length; i++) {
      final dx = size.width * (i / (spots.length - 1));
      final dy =
          size.height - 2 - ((spots[i].y - minY) / range) * (size.height - 4);
      if (i == 0) {
        line.moveTo(dx, dy);
      } else {
        line.lineTo(dx, dy);
      }
    }

    canvas.drawPath(
      Path.from(line)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height)
        ..close(),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withOpacity(0.18), color.withOpacity(0.0)],
        ).createShader(Offset.zero & size),
    );

    canvas.drawPath(
      line,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round
        ..isAntiAlias = true,
    );
  }

  @override
  bool shouldRepaint(covariant _SparklinePainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.spots != spots;
}
