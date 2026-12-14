import 'package:flutter/material.dart';

import '../config/app_colors.dart';
import '../services/combustible_service.dart';
import '../services/permissions_service.dart';
import '../services/user_preferences_service.dart';
import '../widgets/admin_drawer.dart';
import '../widgets/admin_navigation_chrome.dart';
import '../widgets/notification_widget.dart';
import 'consignacion_screen.dart';
import 'elaborated_products_extraction_screen.dart';
import 'inventario/combustibles_tab.dart';
import 'inventory_adjustment_screen.dart';
import 'inventory_dashboard.dart';
import 'inventory_extraction_screen.dart';
import 'inventory_extractionbysale_screen.dart';
import 'inventory_ipv_report_screen.dart';
import 'inventory_operations_screen.dart';
import 'inventory_reception_screen.dart';
import 'inventory_stock_screen.dart';
import 'inventory_transfer_screen.dart';
import 'inventory_warehouse_screen.dart';

/// Inventario para la vista web de escritorio.
///
/// Monta las mismas pestañas y pantallas que la versión móvil
/// (`InventoryScreen`), con cabecera de escritorio y menú lateral. En anchos
/// < 1100 px muestra `AdminBottomNavigation`; en escritorio solo el drawer.
/// La pestaña Resumen es el mismo widget en ambas plataformas.
class InventoryWebScreen extends StatefulWidget {
  /// Índice inicial del TabBar (0 Resumen, 1 Stock, 2 Movimientos, …).
  /// Coincide con el orden de `_buildTabs` / `TabBarView`.
  final int? initialTabIndex;

  const InventoryWebScreen({super.key, this.initialTabIndex});

  @override
  State<InventoryWebScreen> createState() => _InventoryWebScreenState();
}

class _InventoryWebScreenState extends State<InventoryWebScreen>
    with TickerProviderStateMixin {
  TabController? _tabController;
  bool _tieneCombustibles = false;
  int? _idTienda;
  int? _assignedWarehouseId;
  bool _isLoading = true;
  String _errorMessage = '';

  final PermissionsService _permissionsService = PermissionsService();
  final UserPreferencesService _userPrefs = UserPreferencesService();

  bool _canCreateReception = false;
  bool _canCreateTransfer = false;
  bool _canCreateAdjustment = false;
  bool _canCreateExtraction = false;

  final GlobalKey<InventoryOperationsScreenState> _operationsKey =
      GlobalKey<InventoryOperationsScreenState>();

  @override
  void initState() {
    super.initState();
    _initTabs();
    _checkPermissions();
  }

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
    setState(() {
      _idTienda = idTienda;
      _tieneCombustibles = tieneCombustibles;
      _tabController = controller;
      _isLoading = false;
    });
  }

  Future<void> _checkPermissions() async {
    final results = await Future.wait([
      _permissionsService.canPerformAction('inventory.create_reception'),
      _permissionsService.canPerformAction('inventory.create_transfer'),
      _permissionsService.canPerformAction('inventory.create_adjustment'),
      _permissionsService.canPerformAction('inventory.create_extraction'),
    ]);

    // El alcance por rol también aplica en escritorio: sin esto, un almacenero
    // veía el stock de todos los almacenes desde la web.
    int? almacenAsignado;
    try {
      if (await _permissionsService.getUserRole() == UserRole.almacenero) {
        almacenAsignado = await _permissionsService.getAssignedWarehouse();
      }
    } catch (_) {
      almacenAsignado = null;
    }

    if (!mounted) return;
    setState(() {
      _canCreateReception = results[0];
      _canCreateTransfer = results[1];
      _canCreateAdjustment = results[2];
      _canCreateExtraction = results[3];
      _assignedWarehouseId = almacenAsignado;
    });
  }

  bool get _canCreateAny =>
      _canCreateReception ||
      _canCreateTransfer ||
      _canCreateAdjustment ||
      _canCreateExtraction;

  void _reloadOperationsTab() {
    _operationsKey.currentState?.reload();
  }

  // ── Operaciones ─────────────────────────────────────────────────────────

  /// Ejecuta una operación de inventario. `action` lo usan tanto el menú de la
  /// cabecera como las acciones rápidas del resumen.
  Future<void> _runOperation(String action, {bool fromMenu = false}) async {
    if (fromMenu && mounted) Navigator.of(context).maybePop();

    switch (action) {
      case 'reception':
        if (!_canCreateReception) return;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const InventoryReceptionScreen(),
          ),
        );
      case 'transfer':
        if (!_canCreateTransfer) return;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const InventoryTransferScreen(),
          ),
        );
      case 'adjustment':
        if (!_canCreateAdjustment) return;
        await _showAdjustmentChoice();
      case 'adjustment_excess':
        if (!_canCreateAdjustment) return;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const InventoryAdjustmentScreen(
              operationType: 4,
              adjustmentType: 'excess',
            ),
          ),
        );
      case 'adjustment_shortage':
        if (!_canCreateAdjustment) return;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const InventoryAdjustmentScreen(
              operationType: 3,
              adjustmentType: 'shortage',
            ),
          ),
        );
      case 'extraction':
        if (!_canCreateExtraction) return;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const InventoryExtractionScreen(),
          ),
        );
      case 'extraction_elaborated':
        if (!_canCreateExtraction) return;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const ElaboratedProductsExtractionScreen(),
          ),
        );
      case 'extraction_sale':
        if (!_canCreateExtraction) return;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const InventoryExtractionBySaleScreen(),
          ),
        );
      case 'consignment':
        if (!_canCreateTransfer) return;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const ConsignacionScreen(),
          ),
        );
      case 'ipv':
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const InventoryIPVReportScreen(),
          ),
        );
        return;
      case 'filter':
        await _showFilterPlaceholder();
        return;
    }
    _reloadOperationsTab();
  }

  Future<void> _showAdjustmentChoice() async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder:
          (dialogContext) => AlertDialog(
            title: const Text('Ajuste de inventario'),
            content: const Text(
              'Elige el tipo de ajuste a registrar.',
              style: TextStyle(fontSize: 13),
            ),
            actions: [
          const EndDrawerButton(),
              TextButton(
                onPressed: () {
                  Navigator.of(dialogContext).pop();
                  _runOperation('adjustment_excess');
                },
                child: const Text('Exceso'),
              ),
              TextButton(
                onPressed: () {
                  Navigator.of(dialogContext).pop();
                  _runOperation('adjustment_shortage');
                },
                child: const Text('Faltante'),
              ),
            ],
          ),
    );
  }

  Future<void> _showFilterPlaceholder() async {
    await showDialog<void>(
      context: context,
      builder:
          (dialogContext) => AlertDialog(
            title: const Text('Filtro de búsqueda'),
            content: const Text(
              'Estará disponible próximamente.',
              style: TextStyle(fontSize: 13),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Entendido'),
              ),
            ],
          ),
    );
  }

  // ── Build ───────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final controller = _tabController;
    final narrow = MediaQuery.of(context).size.width < 720;
    final sidePad = narrow ? 12.0 : 24.0;

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.primary,
        elevation: 0,
        scrolledUnderElevation: 0,
        iconTheme: const IconThemeData(color: Colors.white),
        title: const Text(
          'Inventario',
          style: TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w600,
            fontSize: 18,
          ),
        ),
        actions: [
          Builder(
            builder:
                (context) => IconButton(
                  tooltip: 'Menú',
                  icon: const Icon(Icons.menu_rounded),
                  onPressed: () => Scaffold.of(context).openEndDrawer(),
                ),
          ),
          const NotificationWidget(),
          const SizedBox(width: 8),
        ],
      ),
      endDrawer: const AdminDrawer(),
      bottomNavigationBar: adminBottomNavIfCompact(
        context,
        currentRoute: '/inventory',
      ),
      body: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(sidePad, 14, sidePad, 0),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1800),
                child: LayoutBuilder(
                  builder: (context, constraints) =>
                      _buildPageHeader(constraints.maxWidth),
                ),
              ),
            ),
          ),
          if (controller != null) _buildTabs(controller),
          Expanded(
            child: controller == null
                ? const Center(child: CircularProgressIndicator())
                : TabBarView(
                    controller: controller,
                    children: [
                      InventoryDashboard(
                        onQuickAction: _runOperation,
                        showHeader: false,
                      ),
                      InventoryStockScreen(
                        isAlmacenero: false,
                        assignedWarehouseId: _assignedWarehouseId,
                      ),
                      InventoryOperationsScreen(key: _operationsKey),
                      const InventoryWarehouseScreen(),
                      if (_tieneCombustibles && _idTienda != null)
                        CombustiblesTab(idTienda: _idTienda!),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  /// Cabecera responsive: en pantallas estrechas (web abierta en un móvil) los
  /// botones van debajo del título a ancho completo; si no, se aprietan y
  /// parten el texto en columnas de una letra.
  Widget _buildPageHeader(double width) {
    if (width >= 720) return _buildWidePageHeader();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Inventario',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.3,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 2),
        const Text(
          'Stock, movimientos y almacenes',
          style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _outlineButton(
                'IPV',
                Icons.description_outlined,
                () => _runOperation('ipv'),
              ),
            ),
            if (_canCreateAny) ...[
              const SizedBox(width: 8),
              Expanded(child: _nuevaOperacionMenu(expanded: true)),
            ],
          ],
        ),
      ],
    );
  }

  Widget _nuevaOperacionMenu({bool expanded = false}) {
    final button = Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: AppColors.primary,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.add_rounded, size: 17, color: Colors.white),
          const SizedBox(width: 6),
          const Flexible(
            child: Text(
              'Nueva operación',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
          ),
          const SizedBox(width: 4),
          const Icon(
            Icons.keyboard_arrow_down_rounded,
            size: 18,
            color: Colors.white,
          ),
        ],
      ),
    );

    return PopupMenuButton<String>(
      // Sin tooltip: en móvil aparecía un cartel flotante sobre las pestañas.
      tooltip: '',
      onSelected: (value) => _runOperation(value),
      itemBuilder: (context) => _operationMenuItems(),
      child: expanded
          ? SizedBox(width: double.infinity, child: Center(child: button))
          : button,
    );
  }

  Widget _buildWidePageHeader() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: const [
              Text(
                'Inventario / Resumen',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  letterSpacing: 0.2,
                  color: AppColors.textLight,
                ),
              ),
              SizedBox(height: 3),
              Text(
                'Control de inventario',
                style: TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.4,
                  color: AppColors.textPrimary,
                ),
              ),
              SizedBox(height: 1),
              Text(
                'Stock, movimientos y almacenes de la tienda',
                style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        _outlineButton(
          'Consultar IPV',
          Icons.description_outlined,
          () => _runOperation('ipv'),
        ),
        const SizedBox(width: 8),
        if (_canCreateAny) _nuevaOperacionMenu(),
      ],
    );
  }

  List<PopupMenuEntry<String>> _operationMenuItems() {
    PopupMenuItem<String> item(String value, IconData icon, String label) {
      return PopupMenuItem<String>(
        value: value,
        height: 42,
        child: Row(
          children: [
            Icon(icon, size: 16, color: AppColors.textSecondary),
            const SizedBox(width: 10),
            Text(label, style: const TextStyle(fontSize: 12.5)),
          ],
        ),
      );
    }

    return [
      if (_canCreateReception)
        item('reception', Icons.input_rounded, 'Recepción de productos'),
      if (_canCreateTransfer)
        item('transfer', Icons.swap_horiz_rounded, 'Transferencia entre almacenes'),
      if (_canCreateAdjustment)
        item('adjustment_excess', Icons.trending_up_rounded, 'Ajuste por exceso'),
      if (_canCreateAdjustment)
        item('adjustment_shortage', Icons.trending_down_rounded, 'Ajuste por faltante'),
      if (_canCreateExtraction)
        item('extraction', Icons.output_rounded, 'Extracción de productos'),
      if (_canCreateExtraction)
        item(
          'extraction_elaborated',
          Icons.restaurant_outlined,
          'Extracción de elaborados',
        ),
      if (_canCreateExtraction)
        item('extraction_sale', Icons.handshake_outlined, 'Venta por acuerdo'),
      if (_canCreateTransfer)
        item(
          'consignment',
          Icons.inventory_outlined,
          'Productos en consignación',
        ),
      const PopupMenuDivider(),
      item('filter', Icons.filter_alt_outlined, 'Filtro de búsqueda'),
    ];
  }

  Widget _outlineButton(String label, IconData icon, VoidCallback onTap) {
    return OutlinedButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 16),
      label: Text(label),
      style: OutlinedButton.styleFrom(
        foregroundColor: AppColors.textPrimary,
        backgroundColor: Colors.white,
        side: const BorderSide(color: AppColors.border),
        minimumSize: const Size(0, 36),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
      ),
    );
  }

  Widget _buildTabs(TabController controller) {
    final narrow = MediaQuery.of(context).size.width < 720;
    final margin = narrow ? 12.0 : 24.0;

    Widget tab(IconData icon, String label) {
      return Tab(
        icon: narrow ? null : Icon(icon, size: 17),
        text: label,
        height: narrow ? 40 : 48,
      );
    }

    return Container(
      margin: EdgeInsets.fromLTRB(margin, 12, margin, 0),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      child: TabBar(
        controller: controller,
        isScrollable: true,
        tabAlignment: TabAlignment.start,
        indicatorColor: AppColors.primary,
        indicatorWeight: 2,
        labelColor: AppColors.primary,
        unselectedLabelColor: AppColors.textSecondary,
        labelStyle: TextStyle(
          fontSize: narrow ? 12 : 13,
          fontWeight: FontWeight.w600,
        ),
        unselectedLabelStyle: TextStyle(
          fontSize: narrow ? 12 : 13,
          fontWeight: FontWeight.w500,
        ),
        tabs: [
          tab(Icons.dashboard_outlined, 'Resumen'),
          tab(Icons.inventory_2_outlined, 'Stock'),
          tab(Icons.swap_vert_rounded, 'Movimientos'),
          tab(Icons.warehouse_outlined, 'Almacenes'),
          if (_tieneCombustibles)
            tab(Icons.local_gas_station_outlined, 'Combustibles'),
        ],
      ),
    );
  }
}
