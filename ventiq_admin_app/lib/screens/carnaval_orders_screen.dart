import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/carnaval_pickup_summary.dart';
import '../services/carnaval_service.dart';
import '../services/export_service.dart';
import '../services/permissions_service.dart';
import '../services/user_preferences_service.dart';
import '../utils/whatsapp_helper.dart';
import '../widgets/admin_drawer.dart';
import '../widgets/carnaval_order_detail_sheet.dart';
import '../widgets/carnaval_pickup_products_sheet.dart';
import 'carnaval_audit_screen.dart';
import 'carnaval_bitacora_screen.dart';
import 'carnaval_orders_dashboard_screen.dart';
import '../widgets/admin_navigation_chrome.dart';

class CarnavalOrdersScreen extends StatefulWidget {
  const CarnavalOrdersScreen({Key? key}) : super(key: key);

  @override
  State<CarnavalOrdersScreen> createState() => _CarnavalOrdersScreenState();
}

class _CarnavalOrdersScreenState extends State<CarnavalOrdersScreen> {
  static const _adminIds = [3, 29, 38];
  static const _pageSize = 20;
  static const _paymentMethods = [
    'Efectivo',
    'Transferencia',
    'Zelle',
    'Stripe',
    'Tropipay',
  ];
  static const _allStatuses = [
    'Nuevo',
    'Procesando',
    'Asignado',
    'Entregando',
    'Completado',
    'Cancelado',
  ];

  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();

  bool _isLoading = true;
  bool _isLoadingMore = false;
  bool _isExporting = false;
  bool _isLoadingPickupProducts = false;
  bool _isBulkAssignMode = false;
  bool _isBulkAssigning = false;
  bool _isAuditing = false;
  bool _hasMore = true;
  int _currentPage = 0;
  int? _carnavalStoreId;
  int? _ventiqStoreId;
  bool _isAdmin = false;
  bool _isGerente = false;
  bool _canExport = false;
  List<Map<String, dynamic>> _orders = [];
  Map<int, int> _ventiqOps = {}; // carnaval order id -> ventiq operation id
  // id repartidor -> {nombre, telefono}. Se carga una sola vez (son pocos)
  // para no consultar Supabase fila a fila al pintar las órdenes.
  Map<int, Map<String, dynamic>> _repartidores = {};
  bool _repartidoresRefetched = false;
  String? _selectedStatus;
  DateTime? _dateFrom;
  DateTime? _dateTo;
  bool _filterByStatusDate = false;
  String? _selectedPaymentMethod;
  bool? _selectedAccountingStatus;
  bool _filtersExpanded = true;
  final Set<int> _updatingAccountingIds = {};
  final Set<int> _selectedOrderIds = {};

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _init();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scrollController.position.pixels >=
            _scrollController.position.maxScrollExtent - 200 &&
        !_isLoadingMore &&
        _hasMore) {
      _loadMore();
    }
  }

  void _onSearch() {
    _loadOrders();
  }

  Future<void> _init() async {
    try {
      final storeId = await UserPreferencesService().getIdTienda();
      if (storeId == null) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }
      _ventiqStoreId = storeId;
      final carnavalId = await CarnavalService.getCarnavalStoreId(storeId);
      if (carnavalId == null) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }
      _carnavalStoreId = carnavalId;
      _isAdmin = _adminIds.contains(carnavalId);
      final permissionsService = PermissionsService();
      _isGerente = await permissionsService.getUserRole() == UserRole.gerente;
      _canExport = await permissionsService.canPerformAction(
        'carnaval.export',
      );
      _repartidores = await CarnavalService.getRepartidoresMap();
      await _loadOrders();
    } catch (e) {
      print('❌ Error init carnaval orders: $e');
      if (mounted) setState(() => _isLoading = false);
    }
  }

  int? get _searchOrderId {
    final text = _searchController.text.trim();
    if (text.isEmpty) return null;
    return int.tryParse(text);
  }

  Future<void> _loadVentiqOps(List<Map<String, dynamic>> orders) async {
    final futures = <Future<MapEntry<int, int?>>>[];
    for (final o in orders) {
      final id = o['id'] as int?;
      if (id != null && !_ventiqOps.containsKey(id)) {
        futures.add(
          CarnavalService.getVentiqOperationId(
            id,
          ).then((opId) => MapEntry(id, opId)),
        );
      }
    }
    if (futures.isEmpty) return;
    final results = await Future.wait(futures);
    final newOps = <int, int>{};
    for (final entry in results) {
      if (entry.value != null) newOps[entry.key] = entry.value!;
    }
    if (newOps.isNotEmpty && mounted) {
      setState(() => _ventiqOps.addAll(newOps));
    }
  }

  /// Si alguna orden trae un `repartidor` que no está en el mapa (p.ej. dado
  /// de alta después de abrir la pantalla), refresca el mapa una sola vez.
  Future<void> _ensureRepartidores(List<Map<String, dynamic>> orders) async {
    if (_repartidoresRefetched) return;
    final missing = orders.any((o) {
      final raw = o['repartidor'];
      if (raw == null) return false;
      final id = raw is int ? raw : int.tryParse(raw.toString());
      return id != null && !_repartidores.containsKey(id);
    });
    if (!missing) return;
    _repartidoresRefetched = true;
    final fresh = await CarnavalService.getRepartidoresMap(forceRefresh: true);
    if (mounted) setState(() => _repartidores = fresh);
  }

  Future<void> _loadOrders() async {
    if (!mounted || _carnavalStoreId == null) return;
    setState(() => _isLoading = true);
    _currentPage = 0;
    _ventiqOps = {};
    final orders = await CarnavalService.getCarnavalOrders(
      _carnavalStoreId!,
      _isAdmin,
      page: 0,
      pageSize: _pageSize,
      statusFilter: _selectedStatus,
      orderIdFilter: _searchOrderId,
      dateFrom: _dateFrom,
      dateTo: _dateTo,
      filterByStatusDate: _filterByStatusDate,
      paymentMethodFilter: _selectedPaymentMethod,
      contabilizadaFilter: _selectedAccountingStatus,
      ventiqStoreId: _ventiqStoreId,
    );
    final ordersWithDireccion = await _enrichOrdersWithDireccion(orders);
    final enrichedOrders = await _enrichOrdersWithAccounting(
      ordersWithDireccion,
    );
    if (!mounted) return;
    setState(() {
      _orders = enrichedOrders;
      _hasMore = orders.length == _pageSize;
      _isLoading = false;
      // Tras recargar, dropear IDs que ya no estén en la lista visible.
      if (_isBulkAssignMode) {
        final visibleIds = enrichedOrders
            .map((o) => (o['id'] as num?)?.toInt())
            .whereType<int>()
            .toSet();
        _selectedOrderIds.removeWhere((id) => !visibleIds.contains(id));
      }
    });
    _loadVentiqOps(orders);
    _ensureRepartidores(orders);
  }

  Future<void> _loadMore() async {
    if (_isLoadingMore) return;
    setState(() => _isLoadingMore = true);
    _currentPage++;
    final orders = await CarnavalService.getCarnavalOrders(
      _carnavalStoreId!,
      _isAdmin,
      page: _currentPage,
      pageSize: _pageSize,
      statusFilter: _selectedStatus,
      orderIdFilter: _searchOrderId,
      dateFrom: _dateFrom,
      dateTo: _dateTo,
      filterByStatusDate: _filterByStatusDate,
      paymentMethodFilter: _selectedPaymentMethod,
      contabilizadaFilter: _selectedAccountingStatus,
      ventiqStoreId: _ventiqStoreId,
    );
    final ordersWithDireccion = await _enrichOrdersWithDireccion(orders);
    final enrichedOrders = await _enrichOrdersWithAccounting(
      ordersWithDireccion,
    );
    if (!mounted) return;
    setState(() {
      _orders.addAll(enrichedOrders);
      _hasMore = orders.length == _pageSize;
      _isLoadingMore = false;
    });
    _loadVentiqOps(orders);
    _ensureRepartidores(orders);
  }

  Future<List<Map<String, dynamic>>> _enrichOrdersWithAccounting(
    List<Map<String, dynamic>> orders,
  ) async {
    final orderIds = orders
        .map((order) => (order['id'] as num?)?.toInt())
        .whereType<int>()
        .toList();
    final info = await CarnavalService.getCarnavalOrdersAccountingInfo(
      orderIds,
      ventiqStoreId: _ventiqStoreId,
    );
    return orders.map((order) {
      final enriched = Map<String, dynamic>.from(order);
      final orderId = (order['id'] as num?)?.toInt();
      final accounting = orderId == null ? null : info[orderId];
      if (accounting != null) enriched.addAll(accounting);
      return enriched;
    }).toList();
  }

  Future<void> _setAccountingStatus(Map<String, dynamic> order) async {
    final orderId = (order['id'] as num?)?.toInt();
    final operationId = (order['operation_id'] as num?)?.toInt() ??
        (orderId == null ? null : _ventiqOps[orderId]);
    if (operationId == null || _updatingAccountingIds.contains(operationId)) {
      return;
    }
    final newValue = order['contabilizada'] != true;
    setState(() => _updatingAccountingIds.add(operationId));
    try {
      await CarnavalService.updateCarnavalOrderAccountingStatus(
        operationId: operationId,
        contabilizada: newValue,
        ventiqStoreId: _ventiqStoreId,
      );
      if (!mounted) return;
      await _loadOrders();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo actualizar la contabilización: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _updatingAccountingIds.remove(operationId));
      }
    }
  }

  Future<List<Map<String, dynamic>>> _enrichOrdersWithDireccion(
    List<Map<String, dynamic>> orders,
  ) async {
    final enriched = await Future.wait(
      orders.map((order) async {
        final result = Map<String, dynamic>.from(order);
        final userId = (result['user_id'] as num?)?.toInt();

        // En recogida no hay destino a domicilio que resolver.
        if (CarnavalService.isMetodoRecogida(
          result['metodo_entrega']?.toString(),
        )) {
          return result;
        }

        // Se resuelve la dirección DESTINADA por la orden (direccion_id o
        // cruce user_id + direccion), nunca la última del usuario: ésa puede
        // ser de otro envío y mostraría una ubicación equivocada.
        final direccionInfo = await CarnavalService.getOrderDireccion(
          result['direccion']?.toString() ?? '',
          userId: userId,
          direccionId: (result['direccion_id'] as num?)?.toInt(),
        );
        // Solo nombres/coordenadas. NUNCA addAll: Direcciones.id pisa
        // Orders.id y hace que el estado parezca de otra orden al cruzar con BD.
        if (direccionInfo != null) {
          final provincia = direccionInfo['provincia_nombre'];
          final municipio = direccionInfo['municipio_nombre'];
          final coordenadas = direccionInfo['coordenadas'];
          if (provincia != null) result['provincia_nombre'] = provincia;
          if (municipio != null) result['municipio_nombre'] = municipio;
          if (coordenadas != null) result['coordenadas'] = coordenadas;
        }
        return result;
      }),
    );
    return enriched;
  }

  /// Abre la ubicación de la orden en el mapa del sistema.
  Future<void> _openMapa(String coordenadas) async {
    final parts = coordenadas.split(',');
    if (parts.length != 2) return;
    final lat = double.tryParse(parts[0].trim());
    final lng = double.tryParse(parts[1].trim());
    if (lat == null || lng == null) return;

    final uri = Uri.parse(
      'https://www.google.com/maps/search/?api=1&query=$lat,$lng',
    );
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No se pudo abrir el mapa')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('No se pudo abrir el mapa: $e')),
        );
      }
    }
  }

  Color _statusColor(String? status) {
    switch (status) {
      case 'Nuevo':
        return Colors.orange;
      case 'En Revision':
        return Colors.blue;
      case 'Pendiente de Pago':
        return Colors.amber;
      case 'Procesando':
        return Colors.indigo;
      case 'Asignado':
        return Colors.purple;
      case 'Entregando':
        return Colors.deepOrange;
      case 'Completado':
        return Colors.teal;
      case 'Cancelado':
        return Colors.red;
      default:
        return Colors.grey;
    }
  }

  String _formatDestino(String? nombre, String? municipio, String? provincia) {
    final parts = <String>[];
    if (nombre != null && nombre.isNotEmpty) parts.add(nombre);
    final loc = [
      if (municipio != null && municipio.isNotEmpty && municipio != '-')
        municipio,
      if (provincia != null && provincia.isNotEmpty && provincia != '-')
        provincia,
    ].join(', ');
    if (loc.isNotEmpty) parts.add('→ $loc');
    return parts.join(' ');
  }

  Color _paymentColor(String? metodoPago) {
    switch (metodoPago?.toLowerCase()) {
      case 'efectivo':
        return Colors.green;
      case 'transferencia':
        return Colors.blue;
      default:
        return Colors.grey[600]!;
    }
  }

  void _openOrderDetail(Map<String, dynamic> order) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => CarnavalOrderDetailSheet(
        order: order,
        isAdmin: _isAdmin,
        isGerente: _isGerente,
        carnavalStoreId: _carnavalStoreId!,
        ventiqStoreId: _ventiqStoreId,
        onOrderUpdated: _loadOrders,
      ),
    );
  }

  void _openDashboard() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const CarnavalOrdersDashboardScreen()),
    );
  }

  /// Bitácora de capitán: quién tocó las cantidades de las órdenes.
  /// Solo para la tienda principal (mismo `_isAdmin` que asignar/cancelar),
  /// porque muestra movimientos de todos los proveedores.
  void _openBitacora() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const CarnavalBitacoraScreen()),
    );
  }

  /// Auditoría: compara cantidades Carnaval vs operaciones Inventtia.
  /// Usa los mismos filtros de fecha/estado de la lista actual.
  void _openAudit() {
    if (_carnavalStoreId == null) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => CarnavalAuditScreen(
          carnavalStoreId: _carnavalStoreId!,
          isAdmin: _isAdmin,
          dateFrom: _dateFrom,
          dateTo: _dateTo,
          statusFilter: _selectedStatus,
        ),
      ),
    );
  }

  /// Auditoría de totales: suma los OrderDetails y compara con Orders.total.
  Future<void> _runTotalAudit() async {
    if (_orders.isEmpty || _carnavalStoreId == null || _isAuditing) return;

    setState(() => _isAuditing = true);
    try {
      final orderIds = _orders
          .map((o) => o['id'] as int?)
          .whereType<int>()
          .toList();
      final expectedMap = await CarnavalService.getExpectedOrderTotals(
        orderIds,
      );

      final discrepancies = <_TotalAuditDiscrepancy>[];
      for (final order in _orders) {
        final id = order['id'] as int?;
        if (id == null) continue;

        final actual = (order['total'] as num?)?.toDouble() ?? 0;
        final expected = expectedMap[id] ?? 0;
        if ((actual - expected).abs() >= 0.01) {
          discrepancies.add(
            _TotalAuditDiscrepancy(
              orderId: id,
              actual: actual,
              expected: expected,
            ),
          );
        }
      }

      if (!mounted) return;
      _showTotalAuditResults(discrepancies, _orders.length);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error en auditoría de totales: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isAuditing = false);
    }
  }

  void _showTotalAuditResults(
    List<_TotalAuditDiscrepancy> discrepancies,
    int auditedCount,
  ) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Row(
          children: [
            Icon(
              discrepancies.isEmpty ? Icons.check_circle : Icons.warning,
              color: discrepancies.isEmpty ? Colors.green : Colors.orange,
            ),
            const SizedBox(width: 8),
            const Expanded(child: Text('Auditoría de totales')),
          ],
        ),
        content: SizedBox(
          width: 360,
          child: discrepancies.isEmpty
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.verified, color: Colors.green, size: 48),
                    const SizedBox(height: 12),
                    Text(
                      'Se auditaron $auditedCount orden(es) y el total de los detalles coincide con el total de la orden en todas.',
                      textAlign: TextAlign.center,
                    ),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Se encontraron ${discrepancies.length} orden(es) con totales inconsistentes de $auditedCount auditadas:',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      height: 260,
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: discrepancies
                              .map(_buildDiscrepancyTile)
                              .toList(),
                        ),
                      ),
                    ),
                  ],
                ),
        ),
        actions: [
          const EndDrawerButton(),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cerrar'),
          ),
        ],
      ),
    );
  }

  Widget _buildDiscrepancyTile(_TotalAuditDiscrepancy d) {
    final diff = d.actual - d.expected;
    final isLower = diff < 0;
    final color = isLower ? Colors.red : Colors.orange;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Orden #${d.orderId}',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 4),
          Text('Total orden: \$${d.actual.toStringAsFixed(2)} CUP'),
          Text('Suma detalles: \$${d.expected.toStringAsFixed(2)} CUP'),
          Text(
            'Diferencia: \$${diff.abs().toStringAsFixed(2)} CUP '
            '(${isLower ? 'faltante' : 'sobrante'})',
            style: TextStyle(color: color, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  String _exportDeliveryType(dynamic value) {
    final delivery = value?.toString().trim().toLowerCase() ?? '';
    if (delivery.contains('domicilio') || delivery.contains('delivery')) {
      return 'Domicilio';
    }
    if (CarnavalService.isMetodoRecogida(value?.toString()) ||
        delivery.contains('recoger')) {
      return 'Recogida';
    }
    return value?.toString().trim().isNotEmpty == true ? value.toString() : '-';
  }

  String _exportResponsible(Map<String, dynamic> order) {
    if (CarnavalService.isMetodoRecogida(order['metodo_entrega']?.toString())) {
      final admin = order['completado_por']?.toString().trim();
      return admin?.isNotEmpty == true ? admin! : '-';
    }
    final rawId = order['repartidor'];
    final id = rawId is int ? rawId : int.tryParse(rawId?.toString() ?? '');
    final driver = id == null
        ? null
        : _repartidores[id]?['nombre']?.toString().trim();
    return driver?.isNotEmpty == true ? driver! : '-';
  }

  Future<void> _showExportDialog() async {
    if (!_canExport) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No tienes permiso para exportar las órdenes'),
            backgroundColor: Colors.red,
          ),
        );
      }
      return;
    }
    if (_orders.isEmpty || _isExporting) return;
    final format = await showModalBottomSheet<ExportFormat>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(
              title: Text(
                'Exportar órdenes mostradas',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              subtitle: Text('Selecciona el formato del reporte'),
            ),
            ListTile(
              leading: const Icon(Icons.picture_as_pdf, color: Colors.red),
              title: const Text('PDF'),
              onTap: () => Navigator.pop(context, ExportFormat.pdf),
            ),
            ListTile(
              leading: const Icon(Icons.table_chart, color: Colors.green),
              title: const Text('Excel'),
              onTap: () => Navigator.pop(context, ExportFormat.excel),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (format == null || !mounted) return;
    await _exportOrders(format);
  }

  Future<void> _exportOrders(ExportFormat format) async {
    setState(() => _isExporting = true);
    try {
      await _ensureRepartidores(_orders);
      final exportOrders = _orders
          .map(
            (order) => {
              'numero_orden': order['id'],
              'tipo_pago':
                  order['metodo_pago']?.toString().trim().isNotEmpty == true
                  ? order['metodo_pago'].toString()
                  : '-',
              'tipo_entrega': _exportDeliveryType(order['metodo_entrega']),
              'responsable': _exportResponsible(order),
              'estado': order['status'] ?? 'Desconocido',
              'monto':
                  '\$${((order['total'] as num?)?.toDouble() ?? 0).toStringAsFixed(2)} CUP',
              'monto_valor': (order['total'] as num?)?.toDouble() ?? 0,
            },
          )
          .toList();
      if (!mounted) return;
      await ExportService().exportCarnavalOrders(
        context: context,
        orders: exportOrders,
        format: format,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al exportar las órdenes: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<Set<String>?> _choosePickupStatuses() {
    final selectedStatuses = _selectedStatus == null
        ? _allStatuses.toSet()
        : {_selectedStatus!};
    return showModalBottomSheet<Set<String>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setModalState) => SafeArea(
          child: FractionallySizedBox(
            heightFactor: 0.85,
            child: Column(
              children: [
                const ListTile(
                  leading: Icon(Icons.local_shipping_outlined),
                  title: Text(
                    'Productos por recoger',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  subtitle: Text('Selecciona uno o varios estados'),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      TextButton(
                        onPressed: () => setModalState(
                          () => selectedStatuses.addAll(_allStatuses),
                        ),
                        child: const Text('Seleccionar todos'),
                      ),
                      TextButton(
                        onPressed: () => setModalState(selectedStatuses.clear),
                        child: const Text('Limpiar'),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListView(
                    children: _allStatuses
                        .map(
                          (status) => CheckboxListTile(
                            value: selectedStatuses.contains(status),
                            title: Text(status),
                            onChanged: (selected) => setModalState(() {
                              if (selected == true) {
                                selectedStatuses.add(status);
                              } else {
                                selectedStatuses.remove(status);
                              }
                            }),
                          ),
                        )
                        .toList(),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: selectedStatuses.isEmpty
                          ? null
                          : () => Navigator.pop(
                              context,
                              Set<String>.from(selectedStatuses),
                            ),
                      icon: const Icon(Icons.inventory_2_outlined),
                      label: const Text('Ver productos por recoger'),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showPickupProducts() async {
    if (_carnavalStoreId == null || _isLoadingPickupProducts) return;
    final statuses = await _choosePickupStatuses();
    if (statuses == null || statuses.isEmpty || !mounted) return;
    setState(() => _isLoadingPickupProducts = true);

    try {
      const pageSize = 500;
      final orderIds = <int>{};
      for (final status in statuses) {
        var page = 0;
        while (true) {
          final orders = await CarnavalService.getCarnavalOrders(
            _carnavalStoreId!,
            _isAdmin,
            page: page,
            pageSize: pageSize,
            statusFilter: status,
            orderIdFilter: _searchOrderId,
            dateFrom: _dateFrom,
            dateTo: _dateTo,
            filterByStatusDate: _filterByStatusDate,
            paymentMethodFilter: _selectedPaymentMethod,
            contabilizadaFilter: _selectedAccountingStatus,
            ventiqStoreId: _ventiqStoreId,
          );
          orderIds.addAll(
            orders
                .map((order) => (order['id'] as num?)?.toInt())
                .whereType<int>(),
          );
          if (orders.length < pageSize) break;
          page++;
        }
      }

      final details = await CarnavalService.getOrderDetailsForOrders(
        orderIds.toList(),
      );
      final summary = buildCarnavalPickupSummary(
        details,
        excludedProviderId: 177,
      );
      if (!mounted) return;
      _openPickupProductsSheet(summary, orderIds.length);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error al cargar productos por recoger: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoadingPickupProducts = false);
    }
  }

  void _openPickupProductsSheet(
    List<CarnavalPickupProvider> summary,
    int orderCount,
  ) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) =>
          CarnavalPickupProductsSheet(summary: summary, orderCount: orderCount),
    );
  }

  bool _canBulkAssign(Map<String, dynamic> order) {
    if (!_isAdmin || CarnavalService.isMetodoRecogida(order['metodo_entrega']?.toString())) {
      return false;
    }
    return const {'Nuevo', 'Procesando', 'Asignado', 'Entregando'}.contains(
      order['status']?.toString(),
    );
  }

  void _toggleBulkOrder(Map<String, dynamic> order) {
    if (!_canBulkAssign(order)) return;
    final orderId = (order['id'] as num?)?.toInt();
    if (orderId == null) return;
    setState(() {
      if (!_selectedOrderIds.add(orderId)) _selectedOrderIds.remove(orderId);
    });
  }

  void _cancelBulkAssign() {
    setState(() {
      _isBulkAssignMode = false;
      _selectedOrderIds.clear();
    });
  }

  Future<int?> _showBulkRepartidorPicker() async {
    final repartidores = await CarnavalService.getRepartidores();
    if (!mounted) return null;
    if (repartidores.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No hay repartidores disponibles')),
      );
      return null;
    }
    return showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: FractionallySizedBox(
          heightFactor: 0.7,
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.delivery_dining),
                title: const Text(
                  'Seleccionar repartidor',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                subtitle: Text(
                  'Se asignará a ${_selectedOrderIds.length} órdenes',
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView.builder(
                  itemCount: repartidores.length,
                  itemBuilder: (context, index) {
                    final repartidor = repartidores[index];
                    final id = (repartidor['id'] as num?)?.toInt();
                    final nombre =
                        repartidor['nombre']?.toString().trim().isNotEmpty == true
                        ? repartidor['nombre'].toString().trim()
                        : 'Repartidor #$id';
                    final telefono = CarnavalService.formatRepartidorTelefono(
                      repartidor['telefono'],
                    );
                    return ListTile(
                      leading: const CircleAvatar(
                        child: Icon(Icons.delivery_dining),
                      ),
                      title: Text(nombre),
                      subtitle: telefono == null ? null : Text(telefono),
                      enabled: id != null,
                      onTap: id == null ? null : () => Navigator.pop(context, id),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _handleBulkAssignButton() async {
    if (_isBulkAssigning) return;
    if (!_isBulkAssignMode) {
      setState(() {
        _isBulkAssignMode = true;
        _selectedOrderIds.clear();
      });
      return;
    }
    if (_selectedOrderIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Selecciona al menos una orden')),
      );
      return;
    }

    final selectedOrders = _orders
        .where(
          (order) => _selectedOrderIds.contains(
            (order['id'] as num?)?.toInt(),
          ),
        )
        .toList();
    final deliveringCount = selectedOrders
        .where((order) => order['status'] == 'Entregando')
        .length;
    if (deliveringCount > 0) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Reasignar órdenes en entrega'),
          content: Text(
            '$deliveringCount ${deliveringCount == 1 ? 'orden está' : 'órdenes están'} en entrega y volverán al estado "Asignado". ¿Continuar?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Continuar'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    final repartidorId = await _showBulkRepartidorPicker();
    if (repartidorId == null || !mounted) return;
    setState(() => _isBulkAssigning = true);
    try {
      final changedBy = await UserPreferencesService().getAdminName();
      final results = await Future.wait(
        selectedOrders.map((order) {
          final orderId = (order['id'] as num).toInt();
          final hasRepartidor = order['repartidor'] != null;
          if (hasRepartidor) {
            return CarnavalService.reassignDelivery(
              orderId,
              repartidorId,
              resetToAsignado: order['status'] == 'Entregando',
              changedBy: changedBy,
            );
          }
          return CarnavalService.assignDelivery(
            orderId,
            repartidorId,
            metodoEntrega: order['metodo_entrega']?.toString() ?? 'Domicilio',
            changedBy: changedBy,
          );
        }),
      );
      final updatedCount = results.where((result) => result).length;
      if (!mounted) return;
      _cancelBulkAssign();
      await _loadOrders();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            updatedCount == selectedOrders.length
                ? '$updatedCount órdenes asignadas correctamente'
                : '$updatedCount de ${selectedOrders.length} órdenes actualizadas',
          ),
          backgroundColor: updatedCount == selectedOrders.length
              ? Colors.green
              : Colors.orange,
        ),
      );
    } finally {
      if (mounted) setState(() => _isBulkAssigning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        title: const Text('Órdenes Carnaval'),
        actions: [
          if (_isAdmin)
            IconButton(
              onPressed: _isBulkAssigning ? null : _handleBulkAssignButton,
              tooltip: _isBulkAssignMode
                  ? 'Asignar ${_selectedOrderIds.length} órdenes'
                  : 'Asignar varias órdenes',
              icon: _isBulkAssigning
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : Badge(
                      isLabelVisible:
                          _isBulkAssignMode && _selectedOrderIds.isNotEmpty,
                      label: Text('${_selectedOrderIds.length}'),
                      child: Icon(
                        _isBulkAssignMode
                            ? Icons.check_circle_outline
                            : Icons.playlist_add_check,
                      ),
                    ),
            ),
          if (_isAdmin && _isBulkAssignMode)
            IconButton(
              onPressed: _isBulkAssigning ? null : _cancelBulkAssign,
              tooltip: 'Cancelar selección',
              icon: const Icon(Icons.close),
            ),
          IconButton(
            onPressed: _carnavalStoreId == null || _isLoadingPickupProducts
                ? null
                : _showPickupProducts,
            tooltip: 'Productos por recoger',
            icon: _isLoadingPickupProducts
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.local_shipping_outlined),
          ),
        ],
      ),
      endDrawer: const AdminDrawer(),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
      floatingActionButton:
          _orders.isEmpty || _carnavalStoreId == null || !_canExport
          ? null
          : FloatingActionButton.extended(
              onPressed: _isExporting ? null : _showExportDialog,
              icon: _isExporting
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.file_download_outlined),
              label: Text(_isExporting ? 'Exportando...' : 'Exportar'),
            ),
      body: _isLoading && _orders.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : _carnavalStoreId == null
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Tu tienda no está vinculada a Carnaval.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 16),
                ),
              ),
            )
          : Column(
              children: [
                if (_isBulkAssignMode)
                  Material(
                    color: Colors.purple.withValues(alpha: 0.08),
                    child: ListTile(
                      leading: const Icon(
                        Icons.playlist_add_check,
                        color: Colors.purple,
                      ),
                      title: Text(
                        _selectedOrderIds.isEmpty
                            ? 'Selecciona las órdenes'
                            : '${_selectedOrderIds.length} órdenes seleccionadas',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: const Text(
                        'Toca el botón superior nuevamente para asignar o reasignar',
                      ),
                    ),
                  ),
                ListTile(
                  leading: const Icon(Icons.filter_alt_outlined),
                  title: const Text('Filtros'),
                  subtitle: Text(
                    _selectedPaymentMethod != null ||
                            _selectedAccountingStatus != null ||
                            _selectedStatus != null ||
                            _dateFrom != null ||
                            _dateTo != null
                        ? 'Hay filtros activos'
                        : 'Buscar y filtrar órdenes',
                  ),
                  trailing: Icon(
                    _filtersExpanded ? Icons.expand_less : Icons.expand_more,
                  ),
                  onTap: () =>
                      setState(() => _filtersExpanded = !_filtersExpanded),
                ),
                if (_filtersExpanded) ...[
                  // Search bar + dashboard icon
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _searchController,
                            keyboardType: TextInputType.number,
                            onSubmitted: (_) => _onSearch(),
                            decoration: InputDecoration(
                              hintText: 'Buscar por ID de orden...',
                              prefixIcon: const Icon(Icons.search, size: 20),
                              suffixIcon: _searchController.text.isNotEmpty
                                  ? IconButton(
                                      icon: const Icon(Icons.clear, size: 20),
                                      onPressed: () {
                                        _searchController.clear();
                                        _loadOrders();
                                      },
                                    )
                                  : null,
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (_isAdmin)
                          IconButton(
                            onPressed: _openDashboard,
                            icon: const Icon(Icons.dashboard),
                            tooltip: 'Dashboard',
                            style: IconButton.styleFrom(
                              backgroundColor: Colors.indigo.withValues(
                                alpha: 0.1,
                              ),
                            ),
                          ),
                        const SizedBox(width: 8),
                        IconButton(
                          onPressed: _openAudit,
                          icon: const Icon(Icons.rule_folder_outlined),
                          tooltip: 'Auditoría Carnaval vs Inventtia',
                          style: IconButton.styleFrom(
                            backgroundColor: Colors.teal.withValues(alpha: 0.1),
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton(
                          onPressed: _isAuditing ? null : _runTotalAudit,
                          icon: _isAuditing
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.orange,
                                  ),
                                )
                              : const Icon(
                                  Icons.account_balance_wallet_outlined,
                                ),
                          tooltip: 'Auditoría de totales',
                          style: IconButton.styleFrom(
                            backgroundColor: Colors.orange.withValues(
                              alpha: 0.1,
                            ),
                          ),
                        ),
                        if (_isAdmin) ...[
                          const SizedBox(width: 8),
                          IconButton(
                            onPressed: _openBitacora,
                            icon: const Icon(Icons.fact_check_outlined),
                            tooltip: 'Bitácora de capitán',
                            style: IconButton.styleFrom(
                              backgroundColor: Colors.deepPurple.withValues(
                                alpha: 0.1,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(
                          value: false,
                          icon: Icon(Icons.add_circle_outline, size: 16),
                          label: Text('Fecha de creación'),
                        ),
                        ButtonSegment(
                          value: true,
                          icon: Icon(Icons.history, size: 16),
                          label: Text('Llegada al estado'),
                        ),
                      ],
                      selected: {_filterByStatusDate},
                      showSelectedIcon: false,
                      onSelectionChanged: (selection) {
                        final byStatusDate = selection.first;
                        if (byStatusDate && _selectedStatus == null) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Selecciona primero el estado que deseas consultar',
                              ),
                            ),
                          );
                          return;
                        }
                        setState(() => _filterByStatusDate = byStatusDate);
                        _loadOrders();
                      },
                    ),
                  ),
                  if (_filterByStatusDate && _selectedStatus != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Mostrando órdenes que llegaron a “$_selectedStatus” durante el período',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.indigo,
                          ),
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String?>(
                            value: _selectedPaymentMethod,
                            decoration: const InputDecoration(
                              labelText: 'Método de pago',
                              prefixIcon: Icon(Icons.payment),
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                            items: [
                              const DropdownMenuItem<String?>(
                                value: null,
                                child: Text('Todos'),
                              ),
                              ..._paymentMethods.map(
                                (method) => DropdownMenuItem<String?>(
                                  value: method,
                                  child: Text(method),
                                ),
                              ),
                            ],
                            onChanged: (value) {
                              setState(() => _selectedPaymentMethod = value);
                              _loadOrders();
                            },
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: DropdownButtonFormField<bool?>(
                            value: _selectedAccountingStatus,
                            decoration: const InputDecoration(
                              labelText: 'Contabilización',
                              prefixIcon: Icon(Icons.fact_check_outlined),
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                            items: const [
                              DropdownMenuItem<bool?>(
                                value: null,
                                child: Text('Todas'),
                              ),
                              DropdownMenuItem<bool?>(
                                value: true,
                                child: Text('Contabilizadas'),
                              ),
                              DropdownMenuItem<bool?>(
                                value: false,
                                child: Text('No contabilizadas'),
                              ),
                            ],
                            onChanged: (value) {
                              setState(() => _selectedAccountingStatus = value);
                              _loadOrders();
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                  // Date range filter
                  _buildDateRangeRow(),
                  // Status chips
                  SizedBox(
                    height: 48,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      children: [
                        _buildStatusChip(null, 'Todos'),
                        ..._allStatuses.map((s) => _buildStatusChip(s, s)),
                      ],
                    ),
                  ),
                ],
                // Orders list
                Expanded(
                  child: _isLoading
                      ? const Center(child: CircularProgressIndicator())
                      : RefreshIndicator(
                          onRefresh: _loadOrders,
                          child: _orders.isEmpty
                              ? ListView(
                                  children: const [
                                    SizedBox(height: 120),
                                    Center(
                                      child: Column(
                                        children: [
                                          Icon(
                                            Icons.receipt_long,
                                            size: 64,
                                            color: Colors.grey,
                                          ),
                                          SizedBox(height: 16),
                                          Text(
                                            'No hay órdenes',
                                            style: TextStyle(
                                              fontSize: 18,
                                              color: Colors.grey,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                )
                              : ListView.builder(
                                  controller: _scrollController,
                                  padding: const EdgeInsets.fromLTRB(
                                    12,
                                    12,
                                    12,
                                    88,
                                  ),
                                  itemCount:
                                      _orders.length + (_hasMore ? 1 : 0),
                                  itemBuilder: (context, index) {
                                    if (index == _orders.length) {
                                      return const Padding(
                                        padding: EdgeInsets.all(16),
                                        child: Center(
                                          child: CircularProgressIndicator(),
                                        ),
                                      );
                                    }
                                    return _buildOrderCard(_orders[index]);
                                  },
                                ),
                        ),
                ),
              ],
            ),
    );
  }

  String _fmtDate(DateTime dt) =>
      '${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')}/${dt.year}';

  Widget _buildDateRangeRow() {
    final hasFilter = _dateFrom != null || _dateTo != null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton.icon(
              icon: const Icon(Icons.date_range, size: 16),
              label: Text(
                _dateFrom != null ? _fmtDate(_dateFrom!) : 'Desde',
                style: TextStyle(
                  fontSize: 12,
                  color: _dateFrom != null ? Colors.indigo : Colors.grey[600],
                ),
              ),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                side: BorderSide(
                  color: _dateFrom != null
                      ? Colors.indigo
                      : Colors.grey.shade300,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              onPressed: () async {
                final picked = await showDatePicker(
                  context: context,
                  initialDate: _dateFrom ?? DateTime.now(),
                  firstDate: DateTime(2022),
                  lastDate: _dateTo ?? DateTime.now(),
                );
                if (picked != null) {
                  setState(() => _dateFrom = picked);
                  _loadOrders();
                }
              },
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 6),
            child: Text('—', style: TextStyle(color: Colors.grey)),
          ),
          Expanded(
            child: OutlinedButton.icon(
              icon: const Icon(Icons.date_range, size: 16),
              label: Text(
                _dateTo != null ? _fmtDate(_dateTo!) : 'Hasta',
                style: TextStyle(
                  fontSize: 12,
                  color: _dateTo != null ? Colors.indigo : Colors.grey[600],
                ),
              ),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                side: BorderSide(
                  color: _dateTo != null ? Colors.indigo : Colors.grey.shade300,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              onPressed: () async {
                final picked = await showDatePicker(
                  context: context,
                  initialDate: _dateTo ?? DateTime.now(),
                  firstDate: _dateFrom ?? DateTime(2022),
                  lastDate: DateTime.now(),
                );
                if (picked != null) {
                  setState(() => _dateTo = picked);
                  _loadOrders();
                }
              },
            ),
          ),
          if (hasFilter) ...[
            const SizedBox(width: 6),
            IconButton(
              icon: const Icon(Icons.clear, size: 18),
              tooltip: 'Limpiar fechas',
              style: IconButton.styleFrom(
                backgroundColor: Colors.red.withValues(alpha: 0.1),
                foregroundColor: Colors.red,
                padding: const EdgeInsets.all(6),
                minimumSize: const Size(32, 32),
              ),
              onPressed: () {
                setState(() {
                  _dateFrom = null;
                  _dateTo = null;
                });
                _loadOrders();
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStatusChip(String? status, String label) {
    final isSelected = _selectedStatus == status;
    final color = status != null ? _statusColor(status) : Colors.grey[700]!;

    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: ChoiceChip(
        label: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            color: isSelected ? Colors.white : color,
            fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal,
          ),
        ),
        selected: isSelected,
        selectedColor: color,
        backgroundColor: color.withValues(alpha: 0.1),
        side: BorderSide.none,
        visualDensity: VisualDensity.compact,
        onSelected: (_) {
          setState(() {
            _selectedStatus = isSelected ? null : status;
            if (_selectedStatus == null) _filterByStatusDate = false;
          });
          _loadOrders();
        },
      ),
    );
  }

  Widget _buildForeignCurrencyBadge({
    required String symbol,
    required double amount,
    required String code,
    required Color color,
    required Color bg,
  }) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.payments_outlined, size: 13, color: color),
            const SizedBox(width: 4),
            Text(
              '$symbol${amount.toStringAsFixed(2)} $code',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOrderCard(Map<String, dynamic> order) {
    final status = order['status'] as String? ?? 'Desconocido';
    final total = (order['total'] as num?)?.toDouble() ?? 0;
    final moneda = (order['moneda'] as String?)?.toUpperCase();
    final totalUsd = (order['totalUsd'] as num?)?.toDouble();
    final totalEuro = (order['totalEuro'] as num?)?.toDouble();
    final createdAt = order['created_at'] as String?;
    final orderId = order['id'];
    final orderIdInt = (orderId as num?)?.toInt();
    final canBulkAssign = _canBulkAssign(order);
    final isSelected =
        orderIdInt != null && _selectedOrderIds.contains(orderIdInt);
    final metodoEntrega = order['metodo_entrega'] as String? ?? '-';
    final metodoPago = order['metodo_pago'] as String? ?? '-';
    final proveedorId = order['proveedor_id'];
    final repartidor = order['repartidor'];
    final repartidorId = repartidor is int
        ? repartidor
        : int.tryParse(repartidor?.toString() ?? '');
    final repartidorInfo = repartidorId != null
        ? _repartidores[repartidorId]
        : null;
    final repartidorNombre = (repartidorInfo?['nombre'] as String?)?.trim();
    final repartidorTel = CarnavalService.formatRepartidorTelefono(
      repartidorInfo?['telefono'],
    );
    final repartidorLabel =
        (repartidorNombre != null && repartidorNombre.isNotEmpty)
        ? (repartidorTel != null
              ? '$repartidorNombre · $repartidorTel'
              : repartidorNombre)
        : 'Repartidor #$repartidor';
    final usuario = order['Usuarios'] as Map<String, dynamic>?;
    final clienteName = usuario?['name'] as String? ?? '';
    final clientePhone = usuario?['telefono'] as String? ?? '';
    final int? ventiqOpId =
        (order['operation_id'] as num?)?.toInt() ?? _ventiqOps[orderId];
    final contabilizada = order['contabilizada'] == true;
    final isCash = metodoPago.toLowerCase() == 'efectivo';
    final updatingAccounting =
        ventiqOpId != null && _updatingAccountingIds.contains(ventiqOpId);

    final paqueteria = order['paqueteria'];
    final isPaqueteria = paqueteria is Map && paqueteria.isNotEmpty;
    final paquete = isPaqueteria ? paqueteria['paquete'] as Map? : null;
    final numeroPaquete = paquete?['numero']?.toString();
    final descPaquete = paquete?['descripcion']?.toString();
    // El destinatario puede venir en el wrapper exterior (formato carnaval) o
    // en el sub-objeto interno paqueteria.paqueteria.destinatario (nuevo).
    Map? destinatarioInfo;
    if (isPaqueteria) {
      final inner = paqueteria['paqueteria'];
      if (inner is Map && inner['destinatario'] is Map) {
        destinatarioInfo = inner['destinatario'] as Map;
      } else if (paqueteria['destinatario'] is Map) {
        destinatarioInfo = paqueteria['destinatario'] as Map;
      }
    }
    final destNombre = destinatarioInfo?['nombre']?.toString();
    // Nuevo formato (GeoNames): ciudad_nombre / estado_nombre / pais_nombre.
    // Formato antiguo (carnavalapp): municipio_nombre / provincia_nombre.
    final destMunicipio =
        (destinatarioInfo?['ciudad_nombre'] ??
                destinatarioInfo?['municipio_nombre'])
            ?.toString();
    final destProvincia =
        (destinatarioInfo?['estado_nombre'] ??
                destinatarioInfo?['provincia_nombre'] ??
                order['provincia_nombre'])
            ?.toString();
    final ubicacionMunicipio =
        destMunicipio ?? order['municipio_nombre']?.toString();
    final ubicacionProvincia = destProvincia;
    // Coordenadas del destino resueltas desde `Direcciones` al enriquecer.
    final coordenadasRaw = order['coordenadas']?.toString().trim();
    final coordenadas =
        (coordenadasRaw != null && coordenadasRaw.contains(','))
        ? coordenadasRaw
        : null;

    String dateStr = '-';
    if (createdAt != null) {
      final dt = DateTime.tryParse(createdAt);
      if (dt != null) {
        dateStr =
            '${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')}/${dt.year}';
      }
    }

    final BorderSide cardSide;
    if (_isBulkAssignMode && isSelected) {
      cardSide = const BorderSide(color: Colors.purple, width: 2);
    } else if (isPaqueteria) {
      cardSide = const BorderSide(color: Colors.blue, width: 2);
    } else {
      cardSide = BorderSide.none;
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      color: _isBulkAssignMode && isSelected
          ? Colors.purple.withValues(alpha: 0.06)
          : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: cardSide,
      ),
      child: InkWell(
        onTap: () {
          if (_isBulkAssignMode) {
            if (canBulkAssign) {
              _toggleBulkOrder(order);
            } else {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text(
                    'Solo se pueden asignar órdenes de domicilio en Nuevo, Procesando, Asignado o Entregando',
                  ),
                ),
              );
            }
            return;
          }
          _openOrderDetail(order);
        },
        borderRadius: BorderRadius.circular(12),
        child: Opacity(
          opacity: _isBulkAssignMode && !canBulkAssign ? 0.45 : 1,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
              Row(
                children: [
                  if (_isBulkAssignMode) ...[
                    Icon(
                      isSelected
                          ? Icons.check_circle
                          : (canBulkAssign
                                ? Icons.radio_button_unchecked
                                : Icons.block),
                      color: isSelected
                          ? Colors.purple
                          : (canBulkAssign
                                ? Colors.grey
                                : Colors.grey.shade400),
                      size: 22,
                    ),
                    const SizedBox(width: 8),
                  ],
                  if (isPaqueteria) ...[
                    const Icon(
                      Icons.local_shipping_outlined,
                      size: 18,
                      color: Colors.blue,
                    ),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    'Orden #$orderId',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                  if (isPaqueteria) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.blue.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: const [
                          Icon(
                            Icons.inventory_2_outlined,
                            size: 12,
                            color: Colors.blue,
                          ),
                          SizedBox(width: 3),
                          Text(
                            'Paquete',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: Colors.blue,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const Spacer(),
                  // El contacto por WhatsApp se hace tocando el teléfono del
                  // cliente, más abajo en esta misma tarjeta.
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: _statusColor(status).withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      status,
                      style: TextStyle(
                        color: _statusColor(status),
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
              if (ubicacionMunicipio != null || ubicacionProvincia != null) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    const Icon(
                      Icons.location_on_outlined,
                      size: 15,
                      color: Colors.indigo,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        _formatDestino(
                          null,
                          ubicacionMunicipio,
                          ubicacionProvincia,
                        ),
                        style: TextStyle(fontSize: 12, color: Colors.grey[700]),
                      ),
                    ),
                    if (coordenadas != null) ...[
                      const SizedBox(width: 4),
                      InkWell(
                        onTap: () => _openMapa(coordenadas),
                        borderRadius: BorderRadius.circular(4),
                        child: const Padding(
                          padding: EdgeInsets.all(2),
                          child: Icon(
                            Icons.map_outlined,
                            size: 16,
                            color: Colors.indigo,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
              if (isPaqueteria &&
                  (numeroPaquete != null || descPaquete != null)) ...[
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.blue.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: Colors.blue.withValues(alpha: 0.2),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (numeroPaquete != null && numeroPaquete.isNotEmpty)
                        Row(
                          children: [
                            const Icon(
                              Icons.confirmation_number_outlined,
                              size: 13,
                              color: Colors.blue,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              'Paquete #$numeroPaquete',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: Colors.blue.shade700,
                              ),
                            ),
                          ],
                        ),
                      if (descPaquete != null && descPaquete.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          descPaquete,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey[700],
                          ),
                        ),
                      ],
                      if (destNombre != null && destNombre.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Icon(
                              Icons.person_pin_circle_outlined,
                              size: 13,
                              color: Colors.grey[600],
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                _formatDestino(
                                  destNombre,
                                  destMunicipio,
                                  destProvincia,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.grey[700],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
              if (clienteName.isNotEmpty || clientePhone.isNotEmpty) ...[
                const SizedBox(height: 4),
                Row(
                  children: [
                    Icon(Icons.person, size: 14, color: Colors.grey[600]),
                    const SizedBox(width: 4),
                    if (clienteName.isNotEmpty)
                      Flexible(
                        child: Text(
                          clienteName,
                          style: TextStyle(
                            fontSize: 13,
                            color: Colors.grey[700],
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    if (clientePhone.isNotEmpty) ...[
                      const SizedBox(width: 12),
                      // Si el número es contactable, tocarlo abre WhatsApp.
                      // Si no lo es (vacío, relleno tipo 5555555), se muestra
                      // como texto plano y no reacciona al toque.
                      if (WhatsAppHelper.isContactable(clientePhone))
                        Flexible(
                          child: InkWell(
                            onTap: () async {
                              final ok = await WhatsAppHelper.openChat(
                                clientePhone,
                                message:
                                    'Hola, le contactamos por su orden #$orderId.',
                              );
                              if (!ok && context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('No se pudo abrir WhatsApp'),
                                    backgroundColor: Colors.red,
                                  ),
                                );
                              }
                            },
                            borderRadius: BorderRadius.circular(4),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 2,
                                vertical: 2,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.chat,
                                    size: 14,
                                    color: WhatsAppHelper.brandColor,
                                  ),
                                  const SizedBox(width: 4),
                                  Flexible(
                                    child: Text(
                                      clientePhone,
                                      style: const TextStyle(
                                        fontSize: 12,
                                        color: WhatsAppHelper.brandColor,
                                        fontWeight: FontWeight.w600,
                                      ),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        )
                      else ...[
                        Icon(Icons.phone, size: 14, color: Colors.grey[600]),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            clientePhone,
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey[600],
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ],
              if (ventiqOpId != null) ...[
                const SizedBox(height: 4),
                Row(
                  children: [
                    const Icon(Icons.link, size: 14, color: Colors.indigo),
                    const SizedBox(width: 4),
                    Text(
                      'Op. Inventtia #$ventiqOpId',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Colors.indigo,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Icon(
                      contabilizada
                          ? Icons.check_circle
                          : Icons.pending_outlined,
                      size: 14,
                      color: contabilizada ? Colors.green : Colors.orange,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      contabilizada ? 'Contabilizada' : 'No contabilizada',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: contabilizada ? Colors.green : Colors.orange,
                      ),
                    ),
                    if (isCash && _isAdmin) ...[
                      const Spacer(),
                      TextButton.icon(
                        onPressed: updatingAccounting
                            ? null
                            : () => _setAccountingStatus(order),
                        icon: updatingAccounting
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Icon(
                                contabilizada
                                    ? Icons.undo
                                    : Icons.fact_check_outlined,
                                size: 16,
                              ),
                        label: Text(
                          contabilizada ? 'Revertir' : 'Contabilizar',
                        ),
                      ),
                    ],
                  ],
                ),
              ],
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(Icons.calendar_today, size: 14, color: Colors.grey[600]),
                  const SizedBox(width: 4),
                  Text(
                    dateStr,
                    style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                  ),
                  const SizedBox(width: 16),
                  Icon(Icons.attach_money, size: 14, color: Colors.grey[600]),
                  Text(
                    '\$${total.toStringAsFixed(2)} CUP',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Colors.grey[800],
                    ),
                  ),
                ],
              ),
              if (moneda == 'USD' && totalUsd != null && totalUsd > 0) ...[
                const SizedBox(height: 4),
                _buildForeignCurrencyBadge(
                  symbol: '\$',
                  amount: totalUsd,
                  code: 'USD',
                  color: Colors.green.shade700,
                  bg: Colors.green.withValues(alpha: 0.10),
                ),
              ] else if (moneda == 'EUR' &&
                  totalEuro != null &&
                  totalEuro > 0) ...[
                const SizedBox(height: 4),
                _buildForeignCurrencyBadge(
                  symbol: '€',
                  amount: totalEuro,
                  code: 'EUR',
                  color: Colors.blue.shade700,
                  bg: Colors.blue.withValues(alpha: 0.10),
                ),
              ],
              const SizedBox(height: 6),
              Row(
                children: [
                  Icon(Icons.local_shipping, size: 14, color: Colors.grey[600]),
                  const SizedBox(width: 4),
                  Text(
                    metodoEntrega,
                    style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                  ),
                  const SizedBox(width: 16),
                  Icon(
                    Icons.payment,
                    size: 14,
                    color: _paymentColor(metodoPago),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    metodoPago,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: _paymentColor(metodoPago),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Icon(Icons.store, size: 14, color: Colors.grey[600]),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      'Proveedor #$proveedorId',
                      style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (repartidor != null)
                    // Icono + texto dentro del mismo Expanded con
                    // mainAxisAlignment.end: así el bloque completo se pega al
                    // borde derecho y el icono queda junto al texto. flex 2 para
                    // que "Nombre · Teléfono" quepa sin recortarse.
                    Expanded(
                      flex: 2,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Icon(
                            Icons.delivery_dining,
                            size: 15,
                            color: Colors.purple[400],
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              repartidorLabel,
                              textAlign: TextAlign.end,
                              style: TextStyle(
                                fontSize: 13,
                                color: Colors.purple[400],
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        ),
      ),
    );
  }
}

class _TotalAuditDiscrepancy {
  final int orderId;
  final double actual;
  final double expected;

  const _TotalAuditDiscrepancy({
    required this.orderId,
    required this.actual,
    required this.expected,
  });
}
