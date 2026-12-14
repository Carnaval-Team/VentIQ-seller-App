import 'package:flutter/material.dart';
import '../config/app_colors.dart';
import '../widgets/admin_drawer.dart';
import '../widgets/admin_bottom_navigation.dart';
import 'inventory_reception_screen.dart';
import 'inventory_operations_screen.dart';
import 'inventory_warehouse_screen.dart';
import 'inventory_stock_screen.dart';
import 'inventory_transfer_screen.dart';
import 'inventory_extraction_screen.dart';
import 'inventory_adjustment_screen.dart'; // Importar la pantalla de ajuste de inventario
import 'elaborated_products_extraction_screen.dart'; // Nueva pantalla
import 'inventory_extractionbysale_screen.dart'; // Venta por Acuerdo
import 'inventory_dashboard.dart';
import 'consignacion_screen.dart'; // Consignación
import 'inventory_ipv_report_screen.dart'; // Reporte IPV
import '../widgets/notification_widget.dart';
import '../services/permissions_service.dart';
import '../services/combustible_service.dart';
import '../services/user_preferences_service.dart';
import 'inventario/combustibles_tab.dart';

class InventoryScreen extends StatefulWidget {
  /// Índice inicial del TabBar (0 Dashboard, 1 Stock, 2 Movimientos, …).
  final int? initialTabIndex;

  const InventoryScreen({super.key, this.initialTabIndex});

  @override
  State<InventoryScreen> createState() => _InventoryScreenState();
}

class _InventoryScreenState extends State<InventoryScreen>
    with TickerProviderStateMixin {
  /// Se crea después de saber si la tienda tiene combustibles: la quinta
  /// pestaña no puede decidirse en `initState`.
  TabController? _tabController;
  bool _tieneCombustibles = false;
  int? _idTienda;
  bool _isLoading = true;
  String _errorMessage = '';
  final PermissionsService _permissionsService = PermissionsService();
  final UserPreferencesService _userPrefs = UserPreferencesService();
  bool _canCreateInventoryOperations = false;
  bool _canCreateReception = false;
  bool _canCreateTransfer = false;
  bool _canCreateAdjustment = false;
  bool _canCreateExtraction = false;
  bool _isAlmacenero = false;
  int? _assignedWarehouseId;

  /// Clave del tab «Movimientos» para recargarlo al volver de una pantalla
  /// que crea operaciones (recepción, extracción, transferencia, ajuste...).
  final GlobalKey<InventoryOperationsScreenState> _operationsKey =
      GlobalKey<InventoryOperationsScreenState>();

  @override
  void initState() {
    super.initState();
    _initTabs();
    _checkUserRole();
    _checkPermissions();
    _loadInitialData();
  }

  /// Construye el `TabController` con 4 pestañas o 5 si la tienda tiene al
  /// menos un producto combustible. Si la consulta falla, el Inventario sigue
  /// funcionando con las 4 de siempre: la pestaña extra nunca es obligatoria.
  Future<void> _initTabs() async {
    var tieneCombustibles = false;
    int? idTienda;
    try {
      idTienda = await _userPrefs.getIdTienda();
      if (idTienda != null) {
        tieneCombustibles = await CombustibleService.tieneCombustibles(idTienda);
      }
    } catch (_) {
      tieneCombustibles = false;
    }

    if (!mounted) return;
    final length = tieneCombustibles ? 5 : 4;
    final initial = widget.initialTabIndex;
    final controller = TabController(
      length: length,
      vsync: this,
      initialIndex:
          initial != null && initial >= 0 && initial < length ? initial : 0,
    );
    controller.addListener(_onTabChanged);
    setState(() {
      _idTienda = idTienda;
      _tieneCombustibles = tieneCombustibles;
      _tabController = controller;
    });
  }

  Future<void> _checkUserRole() async {
    final role = await _permissionsService.getUserRole();
    final isAlmacenero = role == UserRole.almacenero;

    if (isAlmacenero) {
      final warehouseId = await _permissionsService.getAssignedWarehouse();
      if (mounted) {
        setState(() {
          _isAlmacenero = isAlmacenero;
          _assignedWarehouseId = warehouseId;
        });
      }
    }
  }

  Future<void> _checkPermissions() async {
    final permissions = await Future.wait([
      _permissionsService.canPerformAction('inventory.create_reception'),
      _permissionsService.canPerformAction('inventory.create_transfer'),
      _permissionsService.canPerformAction('inventory.create_adjustment'),
      _permissionsService.canPerformAction('inventory.create_extraction'),
    ]);

    final canCreate = permissions.any((p) => p);
    if (!mounted) return;
    setState(() {
      _canCreateInventoryOperations = canCreate;
      _canCreateReception = permissions[0];
      _canCreateTransfer = permissions[1];
      _canCreateAdjustment = permissions[2];
      _canCreateExtraction = permissions[3];
    });
  }

  @override
  void dispose() {
    _tabController?.removeListener(_onTabChanged);
    _tabController?.dispose();
    super.dispose();
  }

  void _onTabChanged() {
    // Puede dispararse durante el dispose o antes de tener controller.
    if (!mounted) return;
    setState(() {}); // Rebuild to update FAB
  }

  void _loadInitialData() async {
    setState(() {
      _isLoading = true;
      _errorMessage = '';
    });

    try {
      // Simular carga inicial si es necesaria
      await Future.delayed(const Duration(milliseconds: 500));

      setState(() {
        _isLoading = false;
      });
    } catch (e) {
      setState(() {
        _isLoading = false;
        _errorMessage = 'Error al cargar datos iniciales: $e';
      });
    }
  }

  void _showFabOptions() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) => Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.8,
        ),
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.only(
            topLeft: Radius.circular(20),
            topRight: Radius.circular(20),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Handle bar
            Container(
              width: 40,
              height: 4,
              margin: const EdgeInsets.only(top: 12, bottom: 20),
              decoration: BoxDecoration(
                color: Colors.grey[300],
                borderRadius: BorderRadius.circular(2),
              ),
            ),

            // Title
            const Padding(
              padding: EdgeInsets.only(bottom: 20),
              child: Text(
                'Opciones de Inventario',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: Colors.black87,
                ),
              ),
            ),

            // Scrollable menu options
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    if (_canCreateReception)
                      _buildMenuOption(
                        icon: Icons.input,
                        title: 'Recepción de Productos',
                        subtitle: 'Registrar entrada de mercancía',
                        color: const Color(0xFF10B981),
                        onTap: () {
                          Navigator.pop(context);
                          _navigateToReception();
                        },
                      ),

                    if (_canCreateTransfer)
                      _buildMenuOption(
                        icon: Icons.swap_horiz,
                        title: 'Transferencia entre Almacenes',
                        subtitle: 'Mover productos entre ubicaciones',
                        color: const Color(0xFF4A90E2),
                        onTap: () {
                          Navigator.pop(context);
                          _navigateToTransfer();
                        },
                      ),

                    if (_canCreateAdjustment)
                      _buildMenuOption(
                        icon: Icons.trending_up,
                        title: 'Ajuste por Exceso',
                        subtitle: 'Reducir inventario por sobrante',
                        color: const Color(0xFFFF6B35),
                        onTap: () {
                          Navigator.pop(context);
                          _navigateToExcessAdjustment();
                        },
                      ),

                    if (_canCreateAdjustment)
                      _buildMenuOption(
                        icon: Icons.trending_down,
                        title: 'Ajuste por Faltante',
                        subtitle: 'Aumentar inventario por faltante',
                        color: const Color(0xFFFF8C42),
                        onTap: () {
                          Navigator.pop(context);
                          _navigateToShortageAdjustment();
                        },
                      ),

                    if (_canCreateExtraction)
                      _buildMenuOption(
                        icon: Icons.output,
                        title: 'Extracción de Productos',
                        subtitle: 'Registrar salida de mercancía',
                        color: const Color(0xFFEF4444),
                        onTap: () {
                          Navigator.pop(context);
                          _navigateToExtraction();
                        },
                      ),

                    if (_canCreateExtraction)
                      _buildMenuOption(
                        icon: Icons.output,
                        title: 'Extracción de Productos Elaborados',
                        subtitle: 'Registrar salida de productos elaborados',
                        color: const Color(0xFFEF4444),
                        onTap: () {
                          Navigator.pop(context);
                          _navigateToElaboratedProductsExtraction();
                        },
                      ),

                    if (_canCreateExtraction)
                      _buildMenuOption(
                        icon: Icons.point_of_sale,
                        title: 'Venta por Acuerdo',
                        subtitle:
                            'Registrar venta directa con precio personalizado',
                        color: const Color(0xFF10B981),
                        onTap: () {
                          Navigator.pop(context);
                          _navigateToSaleByAgreement();
                        },
                      ),

                    if (_canCreateTransfer)
                      _buildMenuOption(
                        icon: Icons.handshake,
                        title: 'Asignar Productos en Consignación',
                        subtitle:
                            'Enviar productos a otra tienda en consignación',
                        color: const Color(0xFF9333EA),
                        onTap: () {
                          Navigator.pop(context);
                          _navigateToConsignacion();
                        },
                      ),

                    _buildMenuOption(
                      icon: Icons.assessment,
                      title: 'Consultar IPV',
                      subtitle: 'Ver reporte de inventario, precios y ventas',
                      color: const Color(0xFF06B6D4),
                      onTap: () {
                        Navigator.pop(context);
                        _navigateToIPVReport();
                      },
                    ),

                    _buildMenuOption(
                      icon: Icons.filter_list,
                      title: 'Filtro de Búsqueda',
                      subtitle: 'Filtrar y buscar productos',
                      color: const Color(0xFF8B5CF6),
                      onTap: () {
                        Navigator.pop(context);
                        _showSearchFilter();
                      },
                    ),

                    const SizedBox(height: 20),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _navigateToReception() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const InventoryReceptionScreen()),
    );
    _reloadOperationsTab();
  }

  /// Recarga el tab «Movimientos» al regresar de una pantalla que puede
  /// haber creado una operación. Es barato si nada cambió.
  void _reloadOperationsTab() {
    _operationsKey.currentState?.reload();
  }

  Future<void> _navigateToTransfer() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const InventoryTransferScreen()),
    );
    _reloadOperationsTab();
  }

  Future<void> _navigateToExtraction() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => const InventoryExtractionScreen(),
      ),
    );
    _reloadOperationsTab();
  }

  Future<void> _navigateToElaboratedProductsExtraction() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => const ElaboratedProductsExtractionScreen(),
      ),
    );
    _reloadOperationsTab();
  }

  Future<void> _navigateToSaleByAgreement() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => const InventoryExtractionBySaleScreen(),
      ),
    );
    _reloadOperationsTab();
  }

  Future<void> _navigateToConsignacion() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const ConsignacionScreen()),
    );
    _reloadOperationsTab();
  }

  void _navigateToIPVReport() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const InventoryIPVReportScreen()),
    );
  }

  /// Acciones rápidas del resumen (misma navegación que el menú del FAB).
  Future<void> _runQuickAction(String action) async {
    switch (action) {
      case 'reception':
        await _navigateToReception();
      case 'transfer':
        await _navigateToTransfer();
      case 'adjustment':
        {
          final elegido = await showDialog<String>(
            context: context,
            builder:
                (context) => AlertDialog(
                  title: const Text('Ajuste de inventario'),
                  content: const Text('Elige el tipo de ajuste a registrar.'),
                  actions: [
          const EndDrawerButton(),
                    TextButton(
                      onPressed: () => Navigator.pop(context, 'excess'),
                      child: const Text('Exceso'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(context, 'shortage'),
                      child: const Text('Faltante'),
                    ),
                  ],
                ),
          );
          if (elegido == 'excess') {
            await _navigateToExcessAdjustment();
          } else if (elegido == 'shortage') {
            await _navigateToShortageAdjustment();
          }
        }
      case 'extraction':
        await _navigateToExtraction();
    }
  }

  Future<void> _navigateToExcessAdjustment() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => const InventoryAdjustmentScreen(
          operationType: 4, // Tipo de operación para exceso (restar)
          adjustmentType: 'excess',
        ),
      ),
    );
    _reloadOperationsTab();
  }

  Future<void> _navigateToShortageAdjustment() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => const InventoryAdjustmentScreen(
          operationType: 3, // Tipo de operación para faltante (sumar)
          adjustmentType: 'shortage',
        ),
      ),
    );
    _reloadOperationsTab();
  }

  void _showSearchFilter() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Filtro de Búsqueda'),
        content: const Text(
          'La funcionalidad de filtro avanzado estará disponible próximamente.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Entendido'),
          ),
        ],
      ),
    );
  }

  Widget _buildMenuOption({
    required IconData icon,
    required String title,
    required String subtitle,
    required Color color,
    required VoidCallback onTap,
  }) {
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
      leading: Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: color.withOpacity(0.1),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(icon, color: color, size: 24),
      ),
      title: Text(
        title,
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(color: Colors.grey[600], fontSize: 14),
      ),
      onTap: onTap,
    );
  }

  Widget? _buildFloatingActionButton() {
    // Show FAB on all tabs now
    if (!_canCreateInventoryOperations) {
      return null;
    }

    return FloatingActionButton(
      onPressed: _showFabOptions,
      backgroundColor: AppColors.primary,
      foregroundColor: Colors.white,
      tooltip: 'Opciones de Inventario',
      child: const Icon(Icons.add),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isNarrow = MediaQuery.of(context).size.width < 480;
    final tabController = _tabController;
    // Las dos listas (pestañas y vistas) deben tener el mismo largo siempre.
    final conCombustibles = _tieneCombustibles && _idTienda != null;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
toolbarHeight: isNarrow ? 48 : null,
        title: Text(
          'Control de Inventario',
          style: TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w600,
            fontSize: isNarrow ? 17 : 20,
          ),
        ),
        centerTitle: true,
        backgroundColor: AppColors.primary,
        elevation: 0,
        iconTheme: const IconThemeData(color: Colors.white),
        actions: [
          // Notification widget
          const NotificationWidget(),
          Builder(
            builder: (context) => IconButton(
              icon: const Icon(Icons.menu, color: Colors.white),
              onPressed: () => Scaffold.of(context).openEndDrawer(),
              tooltip: 'Menú',
            ),
          ),
        ],
        bottom: tabController == null
            ? null
            : TabBar(
                controller: tabController,
                labelColor: Colors.white,
                unselectedLabelColor: Colors.white70,
                indicatorColor: Colors.white,
                // En pantallas pequeñas, iconos y texto más compactos para
                // dejar más espacio al listado.
                labelStyle: TextStyle(fontSize: isNarrow ? 11 : 14),
                tabs: tabsInventario(
                  tieneCombustibles: conCombustibles,
                  angosto: isNarrow,
                ),
              ),
      ),
      body: (_isLoading || tabController == null)
          ? const Center(
              child: CircularProgressIndicator(color: AppColors.primary),
            )
          : _errorMessage.isNotEmpty
          ? Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.error_outline, size: 64, color: AppColors.error),
                  const SizedBox(height: 16),
                  Text(
                    _errorMessage,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 16),
                  ElevatedButton(
                    onPressed: _loadInitialData,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                    ),
                    child: const Text('Reintentar'),
                  ),
                ],
              ),
            )
          : TabBarView(
              controller: tabController,
              children: [
                InventoryDashboard(onQuickAction: _runQuickAction),
                InventoryStockScreen(
                  isAlmacenero: _isAlmacenero,
                  assignedWarehouseId: _assignedWarehouseId,
                ),
                InventoryOperationsScreen(key: _operationsKey),
                const InventoryWarehouseScreen(),
                if (conCombustibles) CombustiblesTab(idTienda: _idTienda!),
              ],
            ),
      floatingActionButton: _buildFloatingActionButton(),
      endDrawer: const AdminDrawer(),
      bottomNavigationBar: AdminBottomNavigation(
        currentRoute: '/inventory',
        onTap: (index) {
          // El AdminBottomNavigation ya maneja la navegación automáticamente
        },
      ),
    );
  }
}
