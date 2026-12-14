import 'package:flutter/material.dart';
import '../config/app_colors.dart';
import '../services/permissions_service.dart';
import '../services/store_selector_service.dart';
import '../services/user_preferences_service.dart';
import '../utils/navigation_guard.dart';

class AdminBottomNavigation extends StatefulWidget {
  final String? currentRoute;
  final int? currentIndex;
  final Function(int)? onTap;

  const AdminBottomNavigation({
    Key? key,
    this.currentRoute,
    this.currentIndex,
    this.onTap,
  }) : super(key: key);

  @override
  State<AdminBottomNavigation> createState() => _AdminBottomNavigationState();
}

class _AdminBottomNavigationState extends State<AdminBottomNavigation> {
  final PermissionsService _permissionsService = PermissionsService();
  final UserPreferencesService _userPrefs = UserPreferencesService();
  final StoreSelectorService _storeService = StoreSelectorService();
  List<BottomNavigationBarItem> _items = [];
  List<String> _routes = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _storeService.addListener(_alCambiarTienda);
    _loadNavigationItems();
  }

  @override
  void dispose() {
    _storeService.removeListener(_alCambiarTienda);
    super.dispose();
  }

  void _alCambiarTienda() {
    if (!mounted) return;
    _loadNavigationItems();
  }

  Future<void> _loadNavigationItems() async {
    // Obtener tienda actual y rol para esa tienda. Si algo falla (sesión,
    // permisos, red) se sigue con el rol nulo: la barra debe pintarse igual
    // con las opciones comunes en vez de quedarse en el spinner.
    UserRole? userRole;
    try {
      final currentStoreId = await _userPrefs.getIdTienda();
      userRole = currentStoreId != null
          ? await _permissionsService.getUserRoleForStore(currentStoreId)
          : await _permissionsService.getUserRole();
    } catch (_) {
      userRole = null;
    }

    final items = <BottomNavigationBarItem>[];
    final routes = <String>[];

    // Dashboard - Todos
    items.add(
      const BottomNavigationBarItem(
        icon: Icon(Icons.dashboard_outlined),
        activeIcon: Icon(Icons.dashboard),
        label: 'Dashboard',
      ),
    );
    routes.add('/dashboard');

    // Productos - Dueño, Gerente, Supervisor, Auditor y Almacenero
    if (userRole == UserRole.dueno ||
        userRole == UserRole.gerente ||
        userRole == UserRole.supervisor ||
        userRole == UserRole.auditor ||
        userRole == UserRole.almacenero) {
      items.add(
        const BottomNavigationBarItem(
          icon: Icon(Icons.inventory_2_outlined),
          activeIcon: Icon(Icons.inventory_2),
          label: 'Productos',
        ),
      );
      routes.add('/products-dashboard');
    }

    // Inventario - Dueño, Gerente, Supervisor, Auditor y Almacenero
    if (userRole == UserRole.dueno ||
        userRole == UserRole.gerente ||
        userRole == UserRole.supervisor ||
        userRole == UserRole.auditor ||
        userRole == UserRole.almacenero) {
      items.add(
        const BottomNavigationBarItem(
          icon: Icon(Icons.warehouse_outlined),
          activeIcon: Icon(Icons.warehouse),
          label: 'Inventario',
        ),
      );
      routes.add('/inventory');
    }

    // Almacenes - Todos (pero almacenero solo ve el suyo)
    items.add(
      const BottomNavigationBarItem(
        icon: Icon(Icons.store_outlined),
        activeIcon: Icon(Icons.store),
        label: 'Almacenes',
      ),
    );
    routes.add('/warehouse');

    // Configuración - Dueño, Gerente y Supervisor
    if (userRole == UserRole.dueno ||
        userRole == UserRole.gerente ||
        userRole == UserRole.supervisor) {
      items.add(
        const BottomNavigationBarItem(
          icon: Icon(Icons.settings_outlined),
          activeIcon: Icon(Icons.settings),
          label: 'Config',
        ),
      );
      routes.add('/settings');
    }

    if (!mounted) return;
    setState(() {
      _items = items;
      _routes = routes;
      _isLoading = false;
    });
  }

  int _getCurrentIndex() {
    // Si se pasó currentRoute, buscar su índice
    if (widget.currentRoute != null) {
      final index = _routes.indexOf(widget.currentRoute!);
      return index >= 0 ? index : 0;
    }
    // Si se pasó currentIndex (legacy), usarlo
    if (widget.currentIndex != null) {
      return widget.currentIndex!.clamp(0, _items.length - 1);
    }
    return 0;
  }

  void _handleTap(int index) async {
    // SIEMPRE usar navegación por ruta para evitar problemas con índices
    if (index >= 0 && index < _routes.length) {
      final route = _routes[index];

      // Si ya estamos en la ruta, no hacer nada
      if (widget.currentRoute == route) {
        return;
      }

      // Verificar suscripción y permisos antes de navegar
      final canNavigate = await NavigationGuard.canNavigate(route, context);
      if (canNavigate) {
        Navigator.pushReplacementNamed(context, route);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Escritorio: la navegación es el endDrawer; la barra inferior rompe densidad.
    if (MediaQuery.sizeOf(context).width >= 1100) {
      return const SizedBox.shrink();
    }

    if (_isLoading) {
      return Container(
        height: 60,
        color: Colors.white,
        child: const Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.1),
            blurRadius: 8,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: BottomNavigationBar(
        currentIndex: _getCurrentIndex(),
        onTap: _handleTap,
        type: BottomNavigationBarType.fixed,
        backgroundColor: Colors.white,
        selectedItemColor: AppColors.primary,
        unselectedItemColor: Colors.grey[600],
        selectedFontSize: 12,
        unselectedFontSize: 11,
        iconSize: 24,
        elevation: 0,
        items: _items,
      ),
    );
  }
}
