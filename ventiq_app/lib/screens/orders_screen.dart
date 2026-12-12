import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/order.dart';
import '../money/ticket_v1.dart';
import '../money/detalle_moneda.dart';
import '../money/product_currency_order.dart';
import '../money/pending_order_edit_v1.dart';
import '../money/exact_money.dart';
import '../models/payment_method.dart';
import '../services/order_service.dart';
import '../services/pending_order_payment_v1_service.dart';
import '../utils/price_utils.dart';
import '../utils/precio_efectivo.dart';
import '../services/price_list_cache_service.dart';
import '../services/payment_method_service.dart';
import '../services/printer_manager.dart';
import '../services/user_preferences_service.dart';
import '../services/turno_service.dart';
import '../services/auto_sync_service.dart';
import '../services/store_config_service.dart';
import '../services/currency_service.dart';
import '../services/moneda_venta_service.dart';
import '../utils/platform_utils.dart';
import '../utils/pdf_download.dart';
import '../utils/receipt_options.dart';
import '../utils/connection_error_handler.dart';
import '../utils/navigation_helper.dart';
import '../widgets/bottom_navigation.dart';
import '../widgets/checkout_payment_lines_editor.dart';
import '../widgets/app_drawer.dart';
import '../widgets/sales_monitor_fab.dart';
// import '../widgets/offline_status_badge.dart';
import '../widgets/notification_widget.dart';
import '../widgets/sync_status_chip.dart';
import '../widgets/moneda_venta_chip.dart';
import '../widgets/bill_count_dialog.dart';
import '../services/bank_sms_service.dart';
import '../widgets/transfer_sms_confirmation_banner.dart';
import '../widgets/order_product_summary.dart';
import '../models/product.dart';
import '../services/category_service.dart';
import '../services/product_service.dart';
import '../services/product_detail_service.dart';
import '../services/promotion_service.dart';
import '../utils/promotion_rules.dart';
import '../theme/ventiq_home_theme.dart';
import '../utils/uuid_generator.dart';

bool _rpcAusente(Object error, String functionName) {
  final text = error.toString().toLowerCase();
  if (text.contains('42501') ||
      text.contains('insufficient_privilege') ||
      text.contains('permission denied') ||
      text.contains('acceso denegado')) {
    return false;
  }
  final fn = functionName.toLowerCase();
  return text.contains('pgrst202') ||
      text.contains('could not find the function') ||
      text.contains('schema cache') ||
      (text.contains('does not exist') && text.contains(fn));
}

class OrderDetailScrollView extends StatelessWidget {
  final ScrollController controller;
  final List<Widget> children;

  const OrderDetailScrollView({super.key, required this.controller, required this.children});

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    controller: controller,
    primary: false,
    physics: const AlwaysScrollableScrollPhysics(),
    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
  );
}

class OrderCardNativeTotals extends StatelessWidget {
  final Order order;

  const OrderCardNativeTotals({super.key, required this.order});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        for (final entry in TicketV1.totalesNativos(order).entries)
          Text(
            '${entry.value.toMoneyString(2)} ${entry.key}',
            textAlign: TextAlign.end,
            style: const TextStyle(
              fontSize: 16.5,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.2,
              color: VentiqHomeTheme.primary,
            ),
          ),
        Text(
          'Equiv. CUP: ${TicketV1.equivalenteCupOrden(order).toMoneyString(2)} CUP',
          textAlign: TextAlign.end,
          style: const TextStyle(
            fontSize: 11.5,
            color: VentiqHomeTheme.textSecondary,
          ),
        ),
      ],
    );
  }
}

class OrdersScreen extends StatefulWidget {
  final String? autoOpenOrderId;
  const OrdersScreen({Key? key, this.autoOpenOrderId}) : super(key: key);

  static Future<({Uint8List bytes, String storeName})> buildCustomerInvoicePdf(
    Order order,
  ) async {
    final store = await UserPreferencesService().getStorePrintInfo();
    final storeName = store?['name'] as String? ?? 'Inventtia';
    final discount = _OrdersScreenState._getDiscountData(order);
    final items = order.items.where((item) => item.cantidad > 0).toList();
    final pdf = _OrdersScreenState._buildInvoicePdf(
      order: order,
      storeName: storeName,
      storeAddress: store?['address'] as String? ?? '',
      storeLocation: store?['location'] as String? ?? '',
      storePhone: store?['phone'] as String? ?? '',
      logoBytes: store?['logoBytes'] as Uint8List?,
      hasDiscount: discount['hasDiscount'] as bool,
      originalTotal: (discount['originalTotal'] as num).toDouble(),
      finalTotal: (discount['finalTotal'] as num).toDouble(),
      saved: (discount['saved'] as num).toDouble(),
      discountLabel: discount['label'] as String? ?? '',
      items: items,
      ingredientsByProduct: await _OrdersScreenState._loadIngredientsForProducts(items),
    );
    return (bytes: await pdf.save(), storeName: storeName);
  }

  @override
  State<OrdersScreen> createState() => _OrdersScreenState();
}

class _OrdersScreenState extends State<OrdersScreen> {
  final OrderService _orderService = OrderService();
  final PendingOrderPaymentV1Service _pendingPaymentV1 = PendingOrderPaymentV1Service();
  final Set<int> _confirmingNativePayments = {};
  final PrinterManager _printerManager = PrinterManager();
  final UserPreferencesService _userPreferencesService =
      UserPreferencesService();
  final TextEditingController _searchController = TextEditingController();
  List<Order> _filteredOrders = [];
  String _searchQuery = '';
  bool _isLoading = true;
  bool _allowDiscountOnVendedor = false;
  bool _isGeneratingCustomerInvoice = false;
  bool _isPrintingAllOrders = false;
  bool _allowPrintPendingOrders = false;
  bool _allowSellerMakeOrderModifications = false;
  double _usdRate = 0.0;
  bool _isLoadingUsdRate = false;

  /// Líneas temporales USD→CUP para resolver la tasa vigente en la fecha de
  /// cada orden (la tasa actual solo es fallback si no hay historial).
  ({List<Map<String, dynamic>> storeRates, List<Map<String, dynamic>> globalRates})?
  _usdTimelines;
  bool _isOfflineMode = false;
  bool _solicitarImagenOperacion = false;
  bool _isShowSkuEnabled = false;
  List<Map<String, dynamic>> _defaultOrderItems = [];
  final Map<int, String> _orderProductPhotos = {};

  @override
  void initState() {
    super.initState();
    _filteredOrders = _orderService.orders;
    _searchController.addListener(_onSearchChanged);
    _loadUsdRate();
    _loadShowSkuSetting();
    _loadDefaultOrderItems();
    // Cargar órdenes desde Supabase y órdenes pendientes offline
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await Future.wait([
        _loadOrdersFromSupabase(),
        _loadDiscountPermission(),
        _loadPrintPendingPermission(),
        _loadSellerModificationsPermission(),
        _loadSolicitarImagenOperacion(),
      ]);
      if (widget.autoOpenOrderId != null) {
        _autoOpenOrder(widget.autoOpenOrderId!);
      }
    });
  }

  Future<void> _loadShowSkuSetting() async {
    final isEnabled = await _userPreferencesService.isShowSkuEnabled();
    if (mounted) {
      setState(() {
        _isShowSkuEnabled = isEnabled;
      });
    }
  }

  Future<void> _loadDefaultOrderItems() async {
    final items = await _userPreferencesService.getDefaultOrderItems();
    if (mounted) {
      setState(() {
        _defaultOrderItems = items;
      });
    }
  }

  void _autoOpenOrder(String orderId) {
    final target = _orderService.orders.where((o) => o.id == orderId).toList();
    if (target.isNotEmpty && mounted) {
      _showOrderDetails(target.first);
    }
  }

  Future<void> _loadUsdRate() async {
    setState(() {
      _isLoadingUsdRate = true;
    });

    try {
      final rate = await CurrencyService.getUsdRate();
      final timelines = await CurrencyService.loadUsdToCupRateTimelines();
      setState(() {
        _usdRate = rate;
        _usdTimelines = timelines;
        _isLoadingUsdRate = false;
      });
    } catch (e) {
      print('❌ Error loading USD rate: $e');
      setState(() {
        _usdRate = 0.0;
        _isLoadingUsdRate = false;
      });
    }
  }

  /// Tasa USD→CUP aplicable a una orden: la vigente en su [Order.fechaCreacion].
  /// Prioridad: historial cacheado (online o offline) → tasa actual cacheada.
  double _orderFallbackRate(Order order) {
    final timelines = _usdTimelines;
    if (timelines != null &&
        (timelines.storeRates.isNotEmpty || timelines.globalRates.isNotEmpty)) {
      final historical = CurrencyService.resolveUsdToCupRateAt(
        order.fechaCreacion,
        timelines,
      );
      if (historical != null && historical > 0) return historical;
    }
    return _usdRate;
  }

  Future<void> _loadDiscountPermission() async {
    try {
      final storeId = await _userPreferencesService.getIdTienda();
      if (storeId == null) {
        print('⚠️ No se pudo obtener id_tienda para verificar descuentos');
        return;
      }
      final allow = await StoreConfigService.getAllowDiscountOnVendedor(
        storeId,
      );
      if (mounted) {
        setState(() {
          _allowDiscountOnVendedor = allow;
        });
      }
    } catch (e) {
      print('❌ Error cargando permiso de descuento: $e');
    }
  }

  Future<void> _loadPrintPendingPermission() async {
    try {
      final storeId = await _userPreferencesService.getIdTienda();
      if (storeId == null) {
        print(
          '⚠️ No se pudo obtener id_tienda para permitir impresión de pendientes',
        );
        return;
      }
      final allow = await StoreConfigService.getAllowPrintPending(storeId);
      if (mounted) {
        setState(() {
          _allowPrintPendingOrders = allow;
        });
      }
    } catch (e) {
      print('❌ Error cargando permiso de impresión de pendientes: $e');
    }
  }

  Future<void> _loadSellerModificationsPermission() async {
    try {
      final storeId = await _userPreferencesService.getIdTienda();
      if (storeId == null) return;
      final allow =
          await StoreConfigService.getAllowSellerMakeOrderModifications(
            storeId,
          );
      if (mounted) {
        setState(() {
          _allowSellerMakeOrderModifications = allow;
        });
      }
    } catch (e) {
      print('❌ Error cargando permiso de modificación de órdenes: $e');
    }
  }

  Future<void> _loadSolicitarImagenOperacion() async {
    try {
      final storeId = await _userPreferencesService.getIdTienda();
      if (storeId == null) return;
      final value = await StoreConfigService.getSolicitarImagenOperacion(
        storeId,
      );
      if (mounted) {
        setState(() {
          _solicitarImagenOperacion = value;
        });
      }
    } catch (e) {
      print('❌ Error cargando solicitar_imagen_operacion: $e');
    }
  }

  bool _isPendingForDiscount(Order order) {
    return order.status == OrderStatus.enviada ||
        order.status == OrderStatus.procesando ||
        order.status == OrderStatus.pagoConfirmado ||
        order.status == OrderStatus.pendienteDeSincronizacion;
  }

  void _showDiscountSheet(
    Order order, {
    BuildContext? detailContext,
    VoidCallback? onDiscountApplied,
  }) {
    final baseTotal = order.total;
    final TextEditingController valueController = TextEditingController();
    int selectedType = 1; // 1 = %
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) {
        bool isSaving = false;
        String? error; // mensaje puntual (ej. supabase)

        return StatefulBuilder(
          builder: (context, setModalState) {
            double parsedValue = double.tryParse(valueController.text) ?? 0;
            if (parsedValue < 0) parsedValue = 0;

            final bool percentInvalid =
                selectedType == 1 && (parsedValue <= 0 || parsedValue > 100);
            final bool fixedInvalid =
                selectedType == 2 &&
                (parsedValue <= 0 || parsedValue > baseTotal);
            final bool hasValidationError = percentInvalid || fixedInvalid;

            final double effectiveValue =
                selectedType == 1
                    ? parsedValue.clamp(0, 100)
                    : parsedValue.clamp(0, baseTotal);

            double discountAmount =
                selectedType == 1
                    ? baseTotal * (effectiveValue / 100)
                    : effectiveValue;
            if (discountAmount > baseTotal) discountAmount = baseTotal;
            final double finalTotal = (baseTotal - discountAmount).clamp(
              0,
              double.maxFinite,
            );

            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.65,
              minChildSize: 0.5,
              maxChildSize: 0.9,
              builder: (context, scrollController) {
                return Container(
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.vertical(
                      top: Radius.circular(20),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black26,
                        blurRadius: 12,
                        offset: Offset(0, -4),
                      ),
                    ],
                  ),
                  child: SingleChildScrollView(
                    controller: scrollController,
                    padding: EdgeInsets.only(
                      left: 20,
                      right: 20,
                      top: 16,
                      bottom: MediaQuery.of(context).viewInsets.bottom + 24,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Center(
                          child: Container(
                            width: 42,
                            height: 5,
                            decoration: BoxDecoration(
                              color: Colors.grey[300],
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          'Aplicar descuento',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.2,
                            color: VentiqHomeTheme.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Total actual: ${MonedaVentaService.formatearPrecio(baseTotal, conSimbolo: true)}',
                          style: const TextStyle(
                            fontSize: 13.5,
                            color: VentiqHomeTheme.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: VentiqHomeTheme.primary.withValues(
                              alpha: 0.06,
                            ),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: VentiqHomeTheme.primary.withValues(
                                alpha: 0.18,
                              ),
                            ),
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.security_outlined,
                                color: VentiqHomeTheme.primary,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'Solo para órdenes pendientes. El descuento queda registrado junto a la operación.',
                                  style: TextStyle(
                                    color: Colors.grey[800],
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 18),
                        Text(
                          'Tipo de descuento',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: Colors.grey[800],
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: ChoiceChip(
                                label: const Text('Porcentaje'),
                                selected: selectedType == 1,
                                onSelected: (_) {
                                  setModalState(() {
                                    selectedType = 1;
                                  });
                                },
                                selectedColor: VentiqHomeTheme.primary
                                    .withValues(alpha: 0.12),
                                side: BorderSide(
                                  color:
                                      selectedType == 1
                                          ? VentiqHomeTheme.primary
                                          : VentiqHomeTheme.border,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                    VentiqHomeTheme.radiusChip,
                                  ),
                                ),
                                labelStyle: TextStyle(
                                  fontSize: 12.5,
                                  color:
                                      selectedType == 1
                                          ? VentiqHomeTheme.primary
                                          : VentiqHomeTheme.textSecondary,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: ChoiceChip(
                                label: const Text('Monto fijo'),
                                selected: selectedType == 2,
                                onSelected: (_) {
                                  setModalState(() {
                                    selectedType = 2;
                                  });
                                },
                                selectedColor: VentiqHomeTheme.primary
                                    .withValues(alpha: 0.12),
                                side: BorderSide(
                                  color:
                                      selectedType == 2
                                          ? VentiqHomeTheme.primary
                                          : VentiqHomeTheme.border,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                    VentiqHomeTheme.radiusChip,
                                  ),
                                ),
                                labelStyle: TextStyle(
                                  fontSize: 12.5,
                                  color:
                                      selectedType == 2
                                          ? VentiqHomeTheme.primary
                                          : VentiqHomeTheme.textSecondary,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        Text(
                          selectedType == 1
                              ? 'Porcentaje (0 - 100)'
                              : 'Monto a descontar',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: VentiqHomeTheme.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: valueController,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          inputFormatters: [
                            FilteringTextInputFormatter.allow(
                              RegExp(r'^\d+\.?\d{0,4}'),
                            ),
                          ],
                          decoration: InputDecoration(
                            prefixIcon: Icon(
                              selectedType == 1
                                  ? Icons.percent
                                  : Icons.attach_money,
                              color: VentiqHomeTheme.primary,
                            ),
                            hintText:
                                selectedType == 1
                                    ? 'Ej: 10 para 10%'
                                    : 'Ej: 50.00',
                            filled: true,
                            fillColor: VentiqHomeTheme.surface,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: const BorderSide(
                                color: VentiqHomeTheme.border,
                              ),
                            ),
                          ),
                          onChanged: (_) {
                            setModalState(() {
                              error = null;
                            });
                          },
                        ),
                        const SizedBox(height: 16),
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: VentiqHomeTheme.surface,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: VentiqHomeTheme.border),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    'Descuento',
                                    style: TextStyle(
                                      color: VentiqHomeTheme.textSecondary,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  Text(
                                    '-${MonedaVentaService.formatearPrecio(discountAmount, conSimbolo: true)}',
                                    style: const TextStyle(
                                      color: VentiqHomeTheme.danger,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    'Total con descuento',
                                    style: TextStyle(
                                      color: VentiqHomeTheme.textPrimary,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 14,
                                    ),
                                  ),
                                  Text(
                                    MonedaVentaService.formatearPrecio(
                                      finalTotal,
                                      conSimbolo: true,
                                    ),
                                    style: const TextStyle(
                                      color: VentiqHomeTheme.success,
                                      fontWeight: FontWeight.w800,
                                      fontSize: 16,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        if (error != null) ...[
                          const SizedBox(height: 10),
                          Text(
                            error!,
                            style: const TextStyle(
                              color: VentiqHomeTheme.danger,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                        if (hasValidationError) ...[
                          const SizedBox(height: 10),
                          Text(
                            percentInvalid
                                ? 'El porcentaje debe ser mayor que 0 y menor o igual a 100.'
                                : 'El monto debe ser mayor que 0 y no superar ${MonedaVentaService.formatearPrecio(baseTotal, conSimbolo: true)}.',
                            style: const TextStyle(
                              color: VentiqHomeTheme.danger,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                        const SizedBox(height: 18),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton(
                                onPressed:
                                    isSaving
                                        ? null
                                        : () => Navigator.of(context).pop(),
                                child: const Text('Cancelar'),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: ElevatedButton.icon(
                                onPressed:
                                    isSaving || hasValidationError
                                        ? null
                                        : () async {
                                          final value =
                                              double.tryParse(
                                                valueController.text,
                                              ) ??
                                              0;
                                          setModalState(() {
                                            isSaving = true;
                                            error = null;
                                          });
                                          final result = await _orderService
                                              .applyManualDiscount(
                                                order: order,
                                                discountType: selectedType,
                                                discountValue: value,
                                              );
                                          setModalState(() {
                                            isSaving = false;
                                          });
                                          if (!mounted) return;
                                          if (result['success'] == true) {
                                            Navigator.of(context).pop();
                                            setState(() {
                                              _filteredOrders =
                                                  _orderService.orders;
                                            });
                                            onDiscountApplied?.call();
                                            ScaffoldMessenger.of(
                                              context,
                                            ).showSnackBar(
                                              SnackBar(
                                                content: Text(
                                                  'Descuento aplicado. Total ahora: ${MonedaVentaService.formatearPrecio(result['precioFinal'] as double, conSimbolo: true)}',
                                                ),
                                                backgroundColor:
                                                    VentiqHomeTheme.success,
                                              ),
                                            );
                                          } else {
                                            setModalState(() {
                                              error =
                                                  result['error']?.toString() ??
                                                  'No se pudo aplicar el descuento';
                                            });
                                          }
                                        },
                                icon:
                                    isSaving
                                        ? const SizedBox(
                                          width: 16,
                                          height: 16,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white,
                                          ),
                                        )
                                        : const Icon(Icons.check),
                                label: Text(
                                  isSaving ? 'Guardando...' : 'Aplicar',
                                ),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: VentiqHomeTheme.primary,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 12,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  Future<void> _loadOrdersFromSupabase() async {
    setState(() {
      _isLoading = true;
    });

    try {
      // Offline / full-offline: cache local. Online: servidor.
      final useLocalData = await _userPreferencesService.shouldUseLocalData();
      _isOfflineMode = useLocalData;

      // Sin turno abierto el vendedor no debe ver órdenes (online u offline).
      final turnoAbierto = await TurnoService.getTurnoAbierto();
      if (turnoAbierto == null) {
        print('📭 Sin turno abierto — limpiando lista de órdenes del vendedor');
        _orderService.clearAllOrders();
        if (mounted) {
          setState(() {
            _filteredOrders = [];
            _isLoading = false;
            _isOfflineMode = useLocalData;
          });
        }
        return;
      }

      // Guardar cambios de estado locales antes de recargar (aplican tanto
      // en modo local como online, ya que pueden venir de operaciones aún
      // no sincronizadas).
      final localStateChanges = <String, OrderStatus>{};
      final pendingOperations =
          await _userPreferencesService.getPendingOperations();

      // Identificar órdenes que han sido modificadas offline
      for (final order in _orderService.orders) {
        // Conservar estados finales / locales al recargar (el getter orders
        // es una copia; el servicio los reescribe desde cache/servidor).
        if (order.status == OrderStatus.pendienteDeSincronizacion ||
            order.status == OrderStatus.completada ||
            order.status == OrderStatus.pagoConfirmado ||
            order.status == OrderStatus.cancelada ||
            order.status == OrderStatus.devuelta) {
          localStateChanges[order.id] = order.status;
        }

        // Capturar órdenes que tienen operaciones pendientes de cambio de estado
        for (final operation in pendingOperations) {
          if (operation['type'] == 'order_status_change' &&
              operation['order_id'] == order.id) {
            final newStatusString = operation['new_status'] as String;
            final newStatus = _stringToOrderStatus(newStatusString);
            if (newStatus != null) {
              localStateChanges[order.id] = newStatus;
              print(
                '📋 Cambio de estado offline detectado: ${order.id} -> $newStatusString',
              );
            }
            break;
          }
        }
      }

      // Cargar TODAS las órdenes del turno abierto combinando cache offline
      // + pendientes de sincronización + (si hay conexión real) datos
      // frescos del servidor. El mismo mecanismo que usan cierre_screen.dart
      // y venta_total_screen.dart, para que el conteo de órdenes del turno
      // sea consistente en toda la app.
      await _orderService.loadOrdersForOpenTurnoUnified();

      // Si hay conexión real (no estamos en offline/full-offline), dejar
      // también esas órdenes guardadas en el cache offline: así, si luego
      // se pierde la conexión, esta información ya está disponible sin
      // depender de que corra el auto-sync periódico primero.
      if (!useLocalData) {
        unawaited(
          AutoSyncService().pullServerOrdersForCurrentShift().catchError((e) {
            print('⚠️ No se pudo cachear órdenes para uso offline: $e');
            return 0;
          }),
        );
      }

      // Aplicar cambios de estado offline después de cargar todas las órdenes
      if (localStateChanges.isNotEmpty) {
        print(
          '🔄 Aplicando ${localStateChanges.length} cambios de estado offline...',
        );
        for (final entry in localStateChanges.entries) {
          _orderService.applyLocalOrderStatus(entry.key, entry.value);
        }
      }
      await _applyPendingStatusChanges();

      // Actualizar la UI después de cargar las órdenes
      if (mounted) {
        setState(() {
          _filteredOrders = _orderService.orders;
          _isLoading = false;
          _isOfflineMode = useLocalData;
        });
      }
    } catch (e) {
      print('❌ Error cargando órdenes: $e');
      final isConnectionError = ConnectionErrorHandler.isConnectionError(e);

      if (isConnectionError) {
        await _userPreferencesService.setOfflineMode(true);

        if (!mounted) return;

        setState(() {
          _isOfflineMode = true;
        });

        ConnectionErrorHandler.showConnectionErrorSnackBar(
          context: context,
          error: e,
          onRetry: _refreshOrders,
        );

        await _loadOrdersFromSupabase();
        return;
      }

      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _refreshOrders() async {
    // Recargar órdenes desde Supabase
    await _loadOrdersFromSupabase();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    setState(() {
      _searchQuery = _searchController.text.toLowerCase();
      _filterOrders();
    });
  }

  void _filterOrders() {
    final allOrders = _orderService.orders;
    List<Order> filtered;

    if (_searchQuery.isEmpty) {
      // Crear una nueva lista para evitar modificar la original
      filtered = List<Order>.from(allOrders);
    } else {
      filtered =
          allOrders.where((order) {
            final buyerName = order.buyerName?.toLowerCase() ?? '';
            final buyerPhone = order.buyerPhone?.toLowerCase() ?? '';
            return buyerName.contains(_searchQuery) ||
                buyerPhone.contains(_searchQuery);
          }).toList();
    }

    // Ordenar por prioridad de estado y luego por fecha
    filtered.sort((a, b) {
      final aPriority = _getStatusPriority(a.status);
      final bPriority = _getStatusPriority(b.status);

      if (aPriority != bPriority) {
        return aPriority.compareTo(bPriority);
      }

      // Si tienen la misma prioridad, ordenar por fecha (más recientes primero)
      return b.fechaCreacion.compareTo(a.fechaCreacion);
    });
    _filteredOrders = filtered;
  }

  int _getStatusPriority(OrderStatus status) {
    switch (status) {
      case OrderStatus.pendienteDeSincronizacion:
        return 2; // Agrupadas con Órdenes Pendientes
      case OrderStatus.borrador:
        return 1; // Borradores - prioridad muy alta
      case OrderStatus.enviada:
      case OrderStatus.procesando:
        return 2; // Pendientes - prioridad alta
      case OrderStatus.pagoConfirmado:
        return 3; // Pago confirmado - prioridad media
      case OrderStatus.completada:
      case OrderStatus.cancelada:
      case OrderStatus.devuelta:
        return 4; // Finalizadas - prioridad baja
    }
  }

  @override
  Widget build(BuildContext context) {
    _filterOrders();
    final orders = _filteredOrders;

    return Scaffold(
      backgroundColor: VentiqHomeTheme.surface,
      appBar: AppBar(
        title: const Text(
          'Órdenes',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.2,
            color: Colors.white,
          ),
        ),
        backgroundColor: VentiqHomeTheme.primary,
        foregroundColor: Colors.white,
        centerTitle: true,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        actions: [
          // const OfflineStatusBadge(showLabel: false),
          MonedaVentaChip(onChanged: (_) => setState(() {})),
          const NotificationWidget(),
          if (_isPrintingAllOrders)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                ),
              ),
            )
          else
            IconButton(
              icon: const Icon(Icons.print_outlined),
              onPressed: _printAllOrders,
              tooltip: 'Imprimir todas las órdenes',
            ),
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _refreshOrders,
            tooltip: 'Actualizar órdenes',
          ),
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
          _isLoading
              ? Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    CircularProgressIndicator(
                      strokeWidth: 2.6,
                      valueColor: AlwaysStoppedAnimation<Color>(
                        VentiqHomeTheme.primary,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Cargando órdenes...',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: VentiqHomeTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              )
              : RefreshIndicator(
                color: VentiqHomeTheme.primary,
                onRefresh: _refreshOrders,
                child: Column(
                  children: [
                    _buildSearchBar(),
                    Expanded(
                      child:
                          orders.isEmpty
                              ? _buildEmptyState()
                              : _buildOrdersList(orders),
                    ),
                  ],
                ),
              ),
          // Sync Status Chip positioned at bottom left
          const Positioned(bottom: 10, left: 16, child: SyncStatusChip()),
        ],
      ),
      endDrawer: const AppDrawer(),
      bottomNavigationBar: AppBottomNavigation(
        currentIndex: 2, // Órdenes tab
        onTap: _onBottomNavTap,
      ),
      floatingActionButton: const SalesMonitorFAB(),
    );
  }

  Widget _buildSearchBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: const BoxDecoration(
        color: VentiqHomeTheme.card,
        border: Border(bottom: BorderSide(color: VentiqHomeTheme.border)),
      ),
      child: TextField(
        controller: _searchController,
        style: const TextStyle(
          fontSize: 14,
          color: VentiqHomeTheme.textPrimary,
        ),
        decoration: InputDecoration(
          hintText: 'Buscar por nombre o teléfono del cliente...',
          hintStyle: const TextStyle(
            fontSize: 13.5,
            color: VentiqHomeTheme.textSecondary,
          ),
          filled: true,
          fillColor: VentiqHomeTheme.surface,
          prefixIcon: const Icon(
            Icons.search,
            color: VentiqHomeTheme.primary,
            size: 20,
          ),
          suffixIcon:
              _searchQuery.isNotEmpty
                  ? IconButton(
                    icon: const Icon(
                      Icons.clear,
                      color: VentiqHomeTheme.textSecondary,
                      size: 18,
                    ),
                    onPressed: () {
                      _searchController.clear();
                    },
                  )
                  : null,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(VentiqHomeTheme.radiusField),
            borderSide: const BorderSide(color: VentiqHomeTheme.border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(VentiqHomeTheme.radiusField),
            borderSide: const BorderSide(color: VentiqHomeTheme.border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(VentiqHomeTheme.radiusField),
            borderSide: const BorderSide(color: VentiqHomeTheme.primary, width: 1.5),
          ),
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.list_alt_outlined,
              size: 64,
              color: VentiqHomeTheme.textSecondary.withValues(alpha: 0.45),
            ),
            const SizedBox(height: 16),
            const Text(
              'No tienes órdenes aún',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: VentiqHomeTheme.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Crea tu primera orden desde el catálogo',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                height: 1.35,
                color: VentiqHomeTheme.textSecondary,
              ),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed:
                  () =>
                      Navigator.pushNamed(context, '/categories'), // Ir a Home
              icon: const Icon(Icons.home_outlined, size: 18),
              label: const Text(
                'Ir al Catálogo',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
              ),
              style: FilledButton.styleFrom(
                backgroundColor: VentiqHomeTheme.primary,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(
                  horizontal: 22,
                  vertical: 12,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOrdersList(List<Order> orders) {
    if (orders.isEmpty) return _buildEmptyState();

    // Agrupar órdenes por prioridad actualizada
    final draftOrders =
        orders
            .where((o) => _getStatusPriority(o.status) == 1)
            .toList(); // Borradores
    final pendingOrders =
        orders
            .where((o) => _getStatusPriority(o.status) == 2)
            .toList(); // Enviadas/Procesando
    final paymentConfirmedOrders =
        orders
            .where((o) => _getStatusPriority(o.status) == 3)
            .toList(); // Pago confirmado
    final completedOrders =
        orders
            .where((o) => _getStatusPriority(o.status) == 4)
            .toList(); // Completadas/Canceladas

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
      children: [
        // Órdenes borrador
        if (draftOrders.isNotEmpty) ...[
          _buildSectionHeader('📝 Borradores', draftOrders.length),
          ...draftOrders.map((order) => _buildOrderCard(order)),
          const SizedBox(height: 16),
        ],

        // Órdenes pendientes
        if (pendingOrders.isNotEmpty) ...[
          _buildSectionHeader('📋 Órdenes Pendientes', pendingOrders.length),
          ...pendingOrders.map((order) => _buildOrderCard(order)),
          const SizedBox(height: 16),
        ],

        // Órdenes con pago confirmado
        if (paymentConfirmedOrders.isNotEmpty) ...[
          _buildSectionHeader(
            '💰 Pago Confirmado',
            paymentConfirmedOrders.length,
          ),
          ...paymentConfirmedOrders.map((order) => _buildOrderCard(order)),
          const SizedBox(height: 16),
        ],

        // Órdenes completadas/finalizadas
        if (completedOrders.isNotEmpty) ...[
          _buildSectionHeader('✅ Completadas', completedOrders.length),
          ...completedOrders.map((order) => _buildOrderCard(order)),
        ],
      ],
    );
  }

  Widget _buildSectionHeader(String title, int count) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12, top: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: VentiqHomeTheme.tituloSeccion,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: VentiqHomeTheme.primary.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(VentiqHomeTheme.radiusChip),
              border: Border.all(
                color: VentiqHomeTheme.primary.withValues(alpha: 0.22),
              ),
            ),
            child: Text(
              count.toString(),
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                color: VentiqHomeTheme.primary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOrderCard(Order order) {
    final statusColor = _getStatusColor(order.status);

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: VentiqHomeTheme.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: VentiqHomeTheme.border),
        boxShadow: VentiqHomeTheme.shadowCard,
      ),
      child: InkWell(
        onTap: () => _showOrderDetails(order),
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header con ID y estado
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            order.id,
                            style: const TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.2,
                              color: VentiqHomeTheme.textPrimary,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (_getCarnavalOrderId(order.notas) != null) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: VentiqHomeTheme.primary.withValues(
                                alpha: 0.10,
                              ),
                              borderRadius: BorderRadius.circular(
                                VentiqHomeTheme.radiusChip,
                              ),
                              border: Border.all(
                                color: VentiqHomeTheme.primary.withValues(
                                  alpha: 0.24,
                                ),
                              ),
                            ),
                            child: const Text(
                              'Carnaval',
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.3,
                                color: VentiqHomeTheme.primary,
                              ),
                            ),
                          ),
                        ],
                        if (_getPackageNumber(order) != null) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: VentiqHomeTheme.success.withValues(
                                alpha: 0.10,
                              ),
                              borderRadius: BorderRadius.circular(
                                VentiqHomeTheme.radiusChip,
                              ),
                              border: Border.all(
                                color: VentiqHomeTheme.success.withValues(
                                  alpha: 0.24,
                                ),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.local_shipping_outlined,
                                  size: 11,
                                  color: VentiqHomeTheme.success,
                                ),
                                const SizedBox(width: 3),
                                Text(
                                  '#${_getPackageNumber(order)}',
                                  style: const TextStyle(
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.3,
                                    color: VentiqHomeTheme.success,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        // Badge de mesa (modo restaurante)
                        if (order.idMesa != null) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: VentiqHomeTheme.warning.withValues(
                                alpha: 0.10,
                              ),
                              borderRadius: BorderRadius.circular(
                                VentiqHomeTheme.radiusChip,
                              ),
                              border: Border.all(
                                color: VentiqHomeTheme.warning.withValues(
                                  alpha: 0.24,
                                ),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.table_restaurant,
                                  size: 11,
                                  color: VentiqHomeTheme.warning,
                                ),
                                const SizedBox(width: 3),
                                Text(
                                  order.mesaNumero != null
                                      ? 'Mesa ${order.mesaNumero}'
                                      : 'Mesa',
                                  style: const TextStyle(
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.3,
                                    color: VentiqHomeTheme.warning,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(
                        VentiqHomeTheme.radiusChip,
                      ),
                      border: Border.all(
                        color: statusColor.withValues(alpha: 0.28),
                      ),
                    ),
                    child: Text(
                      order.status.displayName,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.2,
                        color: statusColor,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              // Cliente y fecha
              Row(
                children: [
                  if (order.buyerName != null) ...[
                    const Icon(
                      Icons.person_outline,
                      size: 15,
                      color: VentiqHomeTheme.textSecondary,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        order.buyerName!,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: VentiqHomeTheme.textSecondary,
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 12),
                  ],
                  const Icon(
                    Icons.access_time,
                    size: 15,
                    color: VentiqHomeTheme.textSecondary,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    _formatDate(order.fechaCreacion),
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: VentiqHomeTheme.textSecondary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              // Información de productos y total
              Builder(
                builder: (_) {
                  final isNativeOrder = order.versionMonetaria == 'producto-v1';
                  final discountData = _getDiscountData(order);
                  final hasDiscount = !isNativeOrder &&
                      (discountData['hasDiscount'] as bool);
                  final displayTotal =
                      discountData['finalTotal'] as double? ?? order.total;
                  final originalTotal =
                      discountData['originalTotal'] as double? ?? displayTotal;
                  final saved = discountData['saved'] as double? ?? 0;
                  final label = discountData['label'] as String?;
                  final cardPayments =
                      PriceUtils.normalizePayments(order.pagos);
                  final cardCurrency =
                      PriceUtils.paymentDisplayCurrency(cardPayments);
                  final cardRate = PriceUtils.paymentUsdRate(
                        cardPayments,
                        fallbackRate: _orderFallbackRate(order),
                      ) ??
                      _orderFallbackRate(order);
                  final primaryTotalLabel = PriceUtils.formatCupAmountForPayments(
                    displayTotal,
                    cardPayments,
                    fallbackRate: _orderFallbackRate(order),
                  );
                  final showSecondary = !isNativeOrder && cardRate > 0;
                  final secondaryLabel =
                      cardCurrency == 'USD' ? 'Equivalente CUP' : 'USD';
                  final secondaryTotal = cardCurrency == 'USD'
                      ? '${displayTotal.toMoneyString(2)} CUP'
                      : cardRate > 0
                          ? '${(displayTotal / cardRate).toMoneyString(2)} USD'
                          : 'N/D';

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            '${order.distinctItemCount} producto${order.distinctItemCount == 1 ? '' : 's'}',
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: VentiqHomeTheme.textPrimary,
                            ),
                          ),
                          if (isNativeOrder)
                            Flexible(child: OrderCardNativeTotals(order: order))
                          else
                            Text(
                              primaryTotalLabel,
                              style: TextStyle(
                                fontSize: 16.5,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.2,
                                color:
                                    hasDiscount
                                        ? VentiqHomeTheme.success
                                        : VentiqHomeTheme.primary,
                              ),
                            ),
                        ],
                      ),
                      if (hasDiscount) ...[
                        const SizedBox(height: 4),
                        Text(
                          '$label · Ahorras ${PriceUtils.formatCupAmountForPayments(saved, cardPayments, fallbackRate: _orderFallbackRate(order))} (Antes ${PriceUtils.formatCupAmountForPayments(originalTotal, cardPayments, fallbackRate: _orderFallbackRate(order))})',
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: VentiqHomeTheme.success,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                      if (showSecondary) ...[
                        const SizedBox(height: 6),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              secondaryLabel,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: VentiqHomeTheme.textSecondary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (_isLoadingUsdRate)
                              const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            else
                              Text(
                                secondaryTotal,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w800,
                                  color: VentiqHomeTheme.primary,
                                ),
                              ),
                          ],
                        ),
                      ],
                    ],
                  );
                },
              ),
              const SizedBox(height: 8),
              // Preview de productos y botón de impresión
              if (order.items.isNotEmpty) ...[
                const Divider(height: 16, color: VentiqHomeTheme.border),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Productos: ${order.items.take(2).map((item) => item.nombre).join(', ')}${order.items.length > 2 ? '...' : ''}',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: VentiqHomeTheme.textSecondary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    // Botón de impresión pequeño para órdenes con pago confirmado o completadas
                    if (_canPrintOrder(order))
                      Container(
                        margin: const EdgeInsets.only(left: 8),
                        child: InkWell(
                          onTap: () => _printOrder(order),
                          borderRadius: BorderRadius.circular(
                            VentiqHomeTheme.radiusTile,
                          ),
                          child: Container(
                            padding: const EdgeInsets.all(6),
                            decoration: BoxDecoration(
                              color: VentiqHomeTheme.primary.withValues(
                                alpha: 0.08,
                              ),
                              borderRadius: BorderRadius.circular(
                                VentiqHomeTheme.radiusTile,
                              ),
                              border: Border.all(
                                color: VentiqHomeTheme.primary.withValues(
                                  alpha: 0.22,
                                ),
                              ),
                            ),
                            child: const Icon(
                              Icons.print,
                              size: 16,
                              color: VentiqHomeTheme.primary,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Color _getStatusColor(OrderStatus status) {
    switch (status) {
      case OrderStatus.borrador:
        return VentiqHomeTheme.textSecondary;
      case OrderStatus.enviada:
        return VentiqHomeTheme.primary;
      case OrderStatus.procesando:
        return VentiqHomeTheme.primaryLight;
      case OrderStatus.completada:
        return VentiqHomeTheme.success;
      case OrderStatus.cancelada:
        return VentiqHomeTheme.danger;
      case OrderStatus.devuelta:
        return VentiqHomeTheme.warning;
      case OrderStatus.pagoConfirmado:
        return VentiqHomeTheme.success;
      case OrderStatus.pendienteDeSincronizacion:
        return VentiqHomeTheme.warning; // Offline: pendiente de sincronizar
    }
  }

  String? _getCarnavalOrderId(String? notas) {
    if (notas == null) return null;
    final regex = RegExp(r'Venta desde orden (\d+)');
    final match = regex.firstMatch(notas);
    return match?.group(1);
  }

  /// Devuelve el número de paquete si la orden es de paquetería, null si no.
  String? _getPackageNumber(Order order) {
    final paq = order.paqueteria;
    if (paq == null || paq.isEmpty) return null;
    final numero =
        paq['numero_paquete']?.toString() ??
        (paq['paqueteria'] as Map<String, dynamic>?)?['paquete']?['numero']
            ?.toString();
    if (numero == null || numero.trim().isEmpty) return null;
    return numero.trim();
  }

  /// Devuelve el sub-objeto interno con remitente/destinatario/paquete.
  Map<String, dynamic>? _getPackageInfo(Order order) {
    final paq = order.paqueteria;
    if (paq == null || paq.isEmpty) return null;
    final inner = paq['paqueteria'];
    if (inner is Map<String, dynamic>) return inner;
    return null;
  }

  bool _canPrintOrder(Order order) {
    if (order.status == OrderStatus.pagoConfirmado ||
        order.status == OrderStatus.completada) {
      return true;
    }
    if (_allowPrintPendingOrders && order.status == OrderStatus.enviada) {
      return true;
    }
    final isCarnavalOrder = _getCarnavalOrderId(order.notas) != null;
    if (isCarnavalOrder &&
        (order.status == OrderStatus.enviada ||
            order.status == OrderStatus.procesando ||
            order.status == OrderStatus.pendienteDeSincronizacion)) {
      return true;
    }

    return false;
  }

  String _formatDate(DateTime date) {
    // Convert to local time if it's not already
    final localDate = date.toLocal();
    final now = DateTime.now();
    final difference = now.difference(localDate);

    if (difference.inDays == 0) {
      return 'Hoy ${localDate.hour.toString().padLeft(2, '0')}:${localDate.minute.toString().padLeft(2, '0')}';
    } else if (difference.inDays == 1) {
      return 'Ayer ${localDate.hour.toString().padLeft(2, '0')}:${localDate.minute.toString().padLeft(2, '0')}';
    } else if (difference.inDays < 7) {
      return '${difference.inDays} días atrás';
    } else {
      return '${localDate.day}/${localDate.month}/${localDate.year}';
    }
  }

  Future<void> _showOrderDetails(Order order) async {
    _orderProductPhotos.addAll(
      await _orderService.loadOrderProductPhotos(order.items.map((item) => item.producto.id)),
    );
    if (order.operationId != null) {
      final payments = await _orderService.getSalePayments(order.operationId!);
      if (payments.isNotEmpty) {
        order = order.copyWith(pagos: payments);
        // Mantener moneda en la lista en memoria (listar_ordenes no la traía).
        _orderService.applyLocalOrderPagos(order.id, payments);
      }
    }
    if (!mounted) return;
    int paymentBreakdownRefreshKey = 0;
    int operationPhotoRefreshKey = 0;
    int smsBannerRefreshKey = 0;
    Order currentOrder = order;
    Future<bool>? isCuentaPorCobrarFuture;
    final detailScrollController = ScrollController();

    Navigator.push(
      context,
      MaterialPageRoute(
        builder:
            (context) => StatefulBuilder(
              builder: (context, setDetailState) {
                order = currentOrder;
                isCuentaPorCobrarFuture ??= _orderService
                    .isVentaPendienteDePago(order);

                void refreshPaymentBreakdown() {
                  setDetailState(() {
                    paymentBreakdownRefreshKey += 1;
                  });
                }

                final hasLocalPagoPendiente = order.items.any(
                  (item) => item.paymentMethod?.esPagoPendiente ?? false,
                );

                void refreshOrderData() {
                  final updated =
                      _orderService.orders
                          .where((o) => o.id == currentOrder.id)
                          .toList();
                  setDetailState(() {
                    if (updated.isNotEmpty) {
                      final refreshed = updated.first;
                      // Preferir pagos con moneda (get_sale_payments2) frente
                      // a listar_ordenes histórico sin moneda/tasa.
                      final refreshedHasCurrency =
                          PriceUtils.normalizePayments(refreshed.pagos).any(
                            (p) =>
                                (p['moneda'] ?? p['currency']) != null &&
                                '${p['moneda'] ?? p['currency']}'
                                    .trim()
                                    .isNotEmpty,
                          );
                      final keepCurrentPagos =
                          (currentOrder.pagos?.isNotEmpty ?? false) &&
                          !refreshedHasCurrency;
                      currentOrder = keepCurrentPagos
                          ? refreshed.copyWith(pagos: currentOrder.pagos)
                          : (refreshed.pagos?.isNotEmpty ?? false)
                              ? refreshed
                              : refreshed.copyWith(pagos: currentOrder.pagos);
                      isCuentaPorCobrarFuture = _orderService
                          .isVentaPendienteDePago(currentOrder);
                    }
                  });
                }

                Future<void> reloadOrderAfterEdit() async {
                  await _loadOrdersFromSupabase();
                  refreshOrderData();
                  refreshPaymentBreakdown();
                }

                final discountData = _getDiscountData(order);
                final hasDiscount = discountData['hasDiscount'] as bool;
                final displayTotal =
                    discountData['finalTotal'] as double? ?? order.total;
                final originalTotal =
                    discountData['originalTotal'] as double? ?? displayTotal;
                final saved = discountData['saved'] as double? ?? 0;
                final label = discountData['label'] as String? ?? '';
                final detailPayments =
                    PriceUtils.normalizePayments(order.pagos);
                final detailCurrency =
                    PriceUtils.paymentDisplayCurrency(detailPayments);
                final detailUsdRate =
                    PriceUtils.paymentUsdRate(
                      detailPayments,
                      fallbackRate: _orderFallbackRate(order),
                    ) ??
                    _orderFallbackRate(order);
                String formatDetailAmount(double cupAmount) =>
                    PriceUtils.formatCupAmountForPayments(
                      cupAmount,
                      detailPayments,
                      fallbackRate: _orderFallbackRate(order),
                    );

                return SafeArea(
                  top: false,
                  child: Scaffold(
                    backgroundColor: VentiqHomeTheme.surface,
                    appBar: AppBar(
                      backgroundColor: VentiqHomeTheme.primary,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      scrolledUnderElevation: 0,
                      surfaceTintColor: Colors.transparent,
                      leading: IconButton(
                        icon: const Icon(Icons.arrow_back, color: Colors.white),
                        onPressed: () => Navigator.pop(context),
                      ),
                      title: Text(
                        order.id,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.2,
                        ),
                      ),
                      actions: [
                        Container(
                          margin: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(VentiqHomeTheme.radiusChip),
                            border: Border.all(color: Colors.white.withValues(alpha: 0.28)),
                          ),
                          child: Text(
                            order.status.displayName,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.2,
                            ),
                          ),
                        ),
                      ],
                    ),
                    body: OrderDetailScrollView(
                      controller: detailScrollController,
                      children: [
                        // ── Resumen general ──────────────────────────────────
                        _buildDetailSection(
                          title: 'Información General',
                          icon: Icons.info_outline,
                          child: Column(
                            children: [
                              _buildDetailRowNew('Fecha', _formatDate(order.fechaCreacion)),
                              _buildDetailRowNew('Productos', '${order.distinctItemCount}'),
                              // Orden v1: el total no es un escalar — se
                              // desglosa una fila por moneda de venta más el
                              // equivalente contable en CUP.
                              if (order.versionMonetaria == 'producto-v1') ...[
                                for (final entry in TicketV1.totalesNativos(order).entries)
                                  _buildDetailRowNew(
                                    'Total ${entry.key}',
                                    '${entry.value.toMoneyString(2)} ${entry.key}',
                                    valueStyle: const TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: -0.2,
                                      color: VentiqHomeTheme.primary,
                                    ),
                                  ),
                                _buildDetailRowNew(
                                  'Equiv. CUP',
                                  '${TicketV1.equivalenteCupOrden(order).toMoneyString(2)} CUP',
                                  valueStyle: const TextStyle(
                                    fontSize: 13,
                                    color: VentiqHomeTheme.textSecondary,
                                  ),
                                ),
                              ] else ...[
                                _buildDetailRowNew(
                                  'Total',
                                  formatDetailAmount(displayTotal),
                                  valueStyle: const TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.2,
                                    color: VentiqHomeTheme.primary,
                                  ),
                                ),
                                if (detailUsdRate > 0)
                                  _buildDetailRowNew(
                                    detailCurrency == 'USD' ? 'Equiv. CUP' : 'Equiv. USD',
                                    // displayTotal siempre es CUP (viene de order.total / descuento).
                                    // Cuando detailCurrency=='USD' el total ya se mostró
                                    // dividido por tasa, así que el equivalente CUP es displayTotal tal cual.
                                    detailCurrency == 'USD'
                                        ? '${displayTotal.toMoneyString(2)} CUP'
                                        : '${(displayTotal / detailUsdRate).toMoneyString(2)} USD',
                                    valueStyle: const TextStyle(
                                      fontSize: 13,
                                      color: VentiqHomeTheme.textSecondary,
                                    ),
                                  ),
                              ],
                              if (hasDiscount) ...[
                                _buildDetailRowNew(
                                  'Precio original',
                                  formatDetailAmount(originalTotal),
                                  valueStyle: const TextStyle(
                                    fontSize: 13.5,
                                    color: VentiqHomeTheme.textSecondary,
                                    decoration: TextDecoration.lineThrough,
                                  ),
                                ),
                                _buildDetailRowNew(
                                  'Descuento',
                                  '$label  −${formatDetailAmount(saved)}',
                                  valueStyle: const TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                    color: VentiqHomeTheme.success,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),

                        // ── Cuenta por Cobrar ─────────────────────────────────
                        FutureBuilder<bool>(
                          future: isCuentaPorCobrarFuture,
                          builder: (context, snapshot) {
                            if (snapshot.connectionState == ConnectionState.waiting) {
                              return const SizedBox.shrink();
                            }
                            if (snapshot.hasData && snapshot.data == true) {
                              final montoPendiente = order.items
                                  .where((item) => item.paymentMethod?.esPagoPendiente ?? false)
                                  .fold<double>(0.0, (sum, item) => sum + item.subtotal);
                              return Column(
                                children: [
                                  _buildDetailSection(
                                    title: 'Cuenta por Cobrar',
                                    icon: Icons.account_balance_wallet_outlined,
                                    child: Column(
                                      children: [
                                        _buildDetailRowNew(
                                          'Estado',
                                          'Pago pendiente',
                                          valueStyle: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.bold,
                                            color: VentiqHomeTheme.warning,
                                          ),
                                        ),
                                        if (montoPendiente > 0)
                                          _buildDetailRowNew(
                                            'Monto pendiente',
                                            MonedaVentaService.formatearPrecio(
                                              montoPendiente,
                                              conSimbolo: true,
                                            ),
                                            valueStyle: TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.bold,
                                              color: VentiqHomeTheme.danger,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                ],
                              );
                            }
                            return const SizedBox.shrink();
                          },
                        ),

                        // ── Estado Carnaval ───────────────────────────────────
                        if (_getCarnavalOrderId(order.notas) != null) ...[
                          const SizedBox(height: 12),
                          _buildDetailSection(
                            title: 'Estado Carnaval',
                            icon: Icons.store_outlined,
                            child: FutureBuilder<String?>(
                              future: _orderService.getCarnavalOrderStatus(
                                _getCarnavalOrderId(order.notas)!,
                              ),
                              builder: (context, snapshot) {
                                if (snapshot.connectionState == ConnectionState.waiting) {
                                  return _buildDetailRowNew('Estado', 'Cargando...');
                                }
                                if (snapshot.hasData) {
                                  return _buildDetailRowNew(
                                    'Estado',
                                    snapshot.data!,
                                    valueStyle: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.purple,
                                    ),
                                  );
                                }
                                return const SizedBox.shrink();
                              },
                            ),
                          ),
                        ],

                      // ── Paquete (paquetería) ──────────────────────────────
                      if (_getPackageNumber(order) != null) ...[
                        const SizedBox(height: 12),
                        _buildPackageSection(order),
                      ],

                        // ── Datos del cliente / Remitente y destinatario ──────
                        const SizedBox(height: 12),
                        _buildDetailSection(
                          title:
                              _getPackageInfo(order) != null
                                  ? 'Remitente y Destinatario'
                                  : 'Datos del Cliente',
                          icon:
                              _getPackageInfo(order) != null
                                  ? Icons.swap_horiz
                                  : Icons.person_outline,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (_getPackageInfo(order) != null) ...[
                                _buildPartyBlock(
                                  title: 'Remitente',
                                  icon: Icons.outbox_outlined,
                                  color: VentiqHomeTheme.primary,
                                  data:
                                      _getPackageInfo(order)!['remitente'] as Map<String, dynamic>?,
                                ),
                                const SizedBox(height: 10),
                                _buildPartyBlock(
                                  title: 'Destinatario',
                                  icon: Icons.move_to_inbox_outlined,
                                  color: VentiqHomeTheme.success,
                                  data:
                                      _getPackageInfo(order)!['destinatario']
                                          as Map<String, dynamic>?,
                                ),
                                const SizedBox(height: 4),
                              ] else if (order.buyerName != null || order.buyerPhone != null) ...[
                                if (order.buyerName != null)
                                  _buildDetailRowNew('Nombre', order.buyerName!),
                                if (order.buyerPhone != null && order.buyerPhone!.isNotEmpty)
                                  _buildDetailRowNew('Teléfono', order.buyerPhone!),
                                if (order.extraContacts != null && order.extraContacts!.isNotEmpty)
                                  _buildDetailRowNew('Contactos extra', order.extraContacts!),
                                const SizedBox(height: 8),
                              ],
                              if (order.operationId != null)
                                _buildOperationPhotoDetail(
                                  order.operationId!,
                                  refreshKey: operationPhotoRefreshKey,
                                  canEdit: _solicitarImagenOperacion && !_isOfflineMode,
                                  onPhotoChanged: () {
                                    setDetailState(() {
                                      operationPhotoRefreshKey += 1;
                                    });
                                  },
                                ),
                              if (order.buyerName == null && order.buyerPhone == null)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: Text(
                                    'Sin datos de cliente registrados',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: VentiqHomeTheme.textSecondary,
                                      fontStyle: FontStyle.italic,
                                    ),
                                  ),
                                ),
                              if (_getCarnavalOrderId(order.notas) == null &&
                                  _getPackageInfo(order) == null)
                                SizedBox(
                                  width: double.infinity,
                                  child: OutlinedButton.icon(
                                    onPressed:
                                        () => _showEditCustomerSheet(
                                          order,
                                          onCustomerUpdated: refreshOrderData,
                                        ),
                                    icon: const Icon(Icons.edit_outlined, size: 16),
                                    label: const Text('Editar datos del cliente'),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: VentiqHomeTheme.primary,
                                      side: const BorderSide(color: VentiqHomeTheme.primary),
                                      padding: const EdgeInsets.symmetric(vertical: 10),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),

                        // ── Desglose de pagos ─────────────────────────────────
                        // En cuenta por cobrar no aporta; el cobro aún no se desglosa.
                        FutureBuilder<bool>(
                          future: isCuentaPorCobrarFuture,
                          builder: (context, snapshot) {
                            final isCuentaPorCobrar =
                                snapshot.data == true ||
                                (snapshot.connectionState == ConnectionState.waiting &&
                                    hasLocalPagoPendiente);
                            if (isCuentaPorCobrar) {
                              return const SizedBox.shrink();
                            }
                            if (order.operationId == null &&
                                _getLocalPaymentBreakdown(order).isEmpty) {
                              return const SizedBox.shrink();
                            }
                            return Column(
                              children: [
                                const SizedBox(height: 12),
                                _buildDetailSection(
                                  title: 'Desglose de Pagos',
                                  icon: Icons.payments_outlined,
                                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                                  child: _buildPaymentBreakdown(
                                    order,
                                    refreshKey: paymentBreakdownRefreshKey,
                                    onPaymentUpdated: () async {
                                      // Traer pagos frescos (efectivo↔transfer)
                                      // y remount del banner SMS.
                                      var applied = false;
                                      if (currentOrder.operationId != null) {
                                        final payments = await _orderService.getSalePayments(
                                          currentOrder.operationId!,
                                        );
                                        if (payments.isNotEmpty) {
                                          _orderService.applyLocalOrderPagos(
                                            currentOrder.id,
                                            payments,
                                          );
                                          setDetailState(() {
                                            currentOrder = currentOrder.copyWith(pagos: payments);
                                          });
                                          applied = true;
                                        }
                                      }
                                      if (!applied) {
                                        // Offline o sin opId: leer de memoria.
                                        refreshOrderData();
                                      }
                                      setDetailState(() {
                                        paymentBreakdownRefreshKey += 1;
                                        smsBannerRefreshKey += 1;
                                      });
                                    },
                                  ),
                                ),
                              ],
                            );
                          },
                        ),

                      // ── Productos ─────────────────────────────────────────
                      const SizedBox(height: 12),
                      Builder(
                        builder: (context) {
                          // Primero los productos por defecto, luego el resto
                          // alfabéticamente.
                          final defaultIds =
                              _defaultOrderItems
                                  .map((e) {
                                    try {
                                      return Product.fromJson(
                                        e['product'] as Map<String, dynamic>,
                                      ).id;
                                    } catch (_) {
                                      return null;
                                    }
                                  })
                                  .whereType<int>()
                                  .toSet();
                          final visibleItems =
                              order.items.where((i) => i.cantidad > 0).toList()
                                ..sort((a, b) {
                                  final aD =
                                      defaultIds.contains(a.producto.id);
                                  final bD =
                                      defaultIds.contains(b.producto.id);
                                  if (aD != bD) return aD ? -1 : 1;
                                  return a.nombre.compareTo(b.nombre);
                                });
                            return _buildDetailSection(
                              title: 'Productos (${visibleItems.length})',
                              icon: Icons.shopping_bag_outlined,
                              outlined: false,
                              padding: EdgeInsets.zero,
                              child: Column(
                                children:
                                    visibleItems
                                        .map(
                                          (item) => Container(
                                            margin: const EdgeInsets.only(bottom: 8),
                                            padding: const EdgeInsets.all(12),
                                            decoration: BoxDecoration(
                                              color: VentiqHomeTheme.card,
                                              borderRadius: BorderRadius.circular(14),
                                              border: Border.all(color: VentiqHomeTheme.border),
                                              boxShadow: VentiqHomeTheme.shadowCard,
                                            ),
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                OrderProductSummary(
                                                  item: item,
                                                  photoUrl: _orderProductPhotos[item.producto.id],
                                                  formatAmount: formatDetailAmount,
                                                  currency: detailCurrency,
                                                  usdRate: detailUsdRate,
                                                  showSku:
                                                      _isShowSkuEnabled ||
                                                      _userPreferencesService.isShowSkuEnabledSync,
                                                ),
                                                // Ingredientes
                                                if (item.ingredientes != null &&
                                                    item.ingredientes!.isNotEmpty) ...[
                                                  const SizedBox(height: 10),
                                                  Container(
                                                    padding: const EdgeInsets.all(10),
                                                    decoration: BoxDecoration(
                                                      color: VentiqHomeTheme.warning.withValues(
                                                        alpha: 0.08,
                                                      ),
                                                      borderRadius: BorderRadius.circular(
                                                        VentiqHomeTheme.radiusChip,
                                                      ),
                                                      border: Border.all(
                                                        color: VentiqHomeTheme.warning.withValues(
                                                          alpha: 0.22,
                                                        ),
                                                      ),
                                                    ),
                                                    child: Column(
                                                      crossAxisAlignment: CrossAxisAlignment.start,
                                                      children: [
                                                        Row(
                                                          children: [
                                                            Icon(
                                                              Icons.restaurant,
                                                              size: 13,
                                                              color: VentiqHomeTheme.warning,
                                                            ),
                                                            const SizedBox(width: 4),
                                                            Text(
                                                              'Ingredientes utilizados:',
                                                              style: TextStyle(
                                                                fontSize: 12,
                                                                fontWeight: FontWeight.w700,
                                                                color: VentiqHomeTheme.warning,
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                        const SizedBox(height: 6),
                                                        ...item.ingredientes!.map(
                                                          (ingrediente) => Padding(
                                                            padding: const EdgeInsets.only(
                                                              left: 17,
                                                              bottom: 2,
                                                            ),
                                                            child: Text(
                                                              '• ${ingrediente['nombre_ingrediente']} — ${ingrediente['cantidad_vendida']} ${ingrediente['unidad_medida'] ?? 'unidades'}',
                                                              style: TextStyle(
                                                                fontSize: 12,
                                                                color: Colors.grey[700],
                                                              ),
                                                            ),
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ),
                                        )
                                        .toList(),
                              ),
                            );
                          },
                        ),

                        // ── Productos por defecto no incluidos (solo órdenes activas) ─
                        Builder(
                          builder: (context) {
                            if (order.status == OrderStatus.completada) {
                              return const SizedBox.shrink();
                            }
                            final ghostItems =
                                _defaultOrderItems.where((entry) {
                                  try {
                                    final p = Product.fromJson(
                                      entry['product'] as Map<String, dynamic>,
                                    );
                                    final alreadyIn = order.items.any(
                                      (i) => i.producto.id == p.id && i.cantidad > 0,
                                    );
                                    return !alreadyIn;
                                  } catch (_) {
                                    return false;
                                  }
                                }).toList();
                            if (ghostItems.isEmpty) return const SizedBox.shrink();
                            return Column(
                              children: [
                                const SizedBox(height: 12),
                                _buildDetailSection(
                                  title: 'Por defecto no incluidos (${ghostItems.length})',
                                  icon: Icons.playlist_add_check_outlined,
                                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                                  child: Column(
                                    children:
                                        ghostItems.map((entry) {
                                          final p = Product.fromJson(
                                            entry['product'] as Map<String, dynamic>,
                                          );
                                          return Opacity(
                                            opacity: 0.55,
                                            child: Container(
                                              margin: const EdgeInsets.only(bottom: 6),
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 14,
                                                vertical: 10,
                                              ),
                                              decoration: BoxDecoration(
                                                color: Colors.grey[50],
                                                borderRadius: BorderRadius.circular(8),
                                                border: Border.all(
                                                  color: Colors.grey[200]!,
                                                  style: BorderStyle.solid,
                                                ),
                                              ),
                                              child: Row(
                                                children: [
                                                  Expanded(
                                                    child: Column(
                                                      crossAxisAlignment: CrossAxisAlignment.start,
                                                      children: [
                                                        Text(
                                                          p.denominacion,
                                                          style: TextStyle(
                                                            fontSize: 13,
                                                            fontWeight: FontWeight.w600,
                                                            color: Colors.grey[600],
                                                          ),
                                                        ),
                                                        if ((_isShowSkuEnabled ||
                                                                _userPreferencesService
                                                                    .isShowSkuEnabledSync) &&
                                                            p.sku != null &&
                                                            p.sku!.isNotEmpty)
                                                          Text(
                                                            'SKU: ${p.sku}',
                                                            style: const TextStyle(
                                                              fontSize: 11,
                                                              color: Color(0xFF4A90E2),
                                                            ),
                                                          ),
                                                        if ((_isShowSkuEnabled ||
                                                                _userPreferencesService
                                                                    .isShowSkuEnabledSync) &&
                                                            p.descripcion != null &&
                                                            p.descripcion!.isNotEmpty)
                                                          Text(
                                                            p.descripcion!,
                                                            maxLines: 2,
                                                            overflow: TextOverflow.ellipsis,
                                                            style: TextStyle(
                                                              fontSize: 11,
                                                              color: Colors.grey[500],
                                                            ),
                                                          ),
                                                        Text(
                                                          '${MonedaVentaService.formatearPrecio(p.precio, conSimbolo: true)} c/u',
                                                          style: TextStyle(
                                                            fontSize: 11,
                                                            color:
                                                                Colors
                                                                    .grey[500],
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                  Container(
                                                    padding: const EdgeInsets.symmetric(
                                                      horizontal: 8,
                                                      vertical: 3,
                                                    ),
                                                    decoration: BoxDecoration(
                                                      color: Colors.grey.withOpacity(0.1),
                                                      borderRadius: BorderRadius.circular(4),
                                                      border: Border.all(
                                                        color: Colors.grey.withOpacity(0.3),
                                                      ),
                                                    ),
                                                    child: const Text(
                                                      'NO INCLUIDO',
                                                      style: TextStyle(
                                                        fontSize: 9,
                                                        fontWeight: FontWeight.w700,
                                                        color: Colors.grey,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          );
                                        }).toList(),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),

                        // ── Resumen de totales ────────────────────────────────
                        const SizedBox(height: 12),
                        _buildDetailSection(
                          title: 'Resumen',
                          icon: Icons.summarize_outlined,
                          child: Column(
                            children: [
                              // Orden v1: el total no es un escalar — una fila
                              // por moneda de venta y el equivalente contable.
                              if (order.versionMonetaria == 'producto-v1') ...[
                                for (final entry in TicketV1.totalesNativos(order).entries)
                                  _buildDetailRow(
                                    'Total ${entry.key}:',
                                    '${entry.value.toMoneyString(2)} ${entry.key}',
                                  ),
                                _buildDetailRow(
                                  'Equiv. CUP:',
                                  '${TicketV1.equivalenteCupOrden(order).toMoneyString(2)} CUP',
                                ),
                              ] else
                                _buildDetailRow('Total:', formatDetailAmount(displayTotal)),
                              if (hasDiscount) ...[
                                const SizedBox(height: 4),
                                _buildDetailRow('Antes:', formatDetailAmount(originalTotal)),
                                const SizedBox(height: 2),
                                _buildDetailRow(
                                  'Descuento:',
                                  '$label · -${formatDetailAmount(saved)}',
                                ),
                              ],
                            ],
                          ),
                        ),

                        // ── Confirmación SMS transferencia (órdenes pendientes)
                        if (TransferSmsConfirmation.isPendingForSmsWatch(order) &&
                            TransferSmsConfirmation.orderHasTransferencia(order)) ...[
                          const SizedBox(height: 12),
                          _buildDetailSection(
                            title: 'Transferencia',
                            icon: Icons.sms_outlined,
                            child: TransferSmsConfirmationBanner(
                              key: ValueKey(
                                'sms-banner-${order.operationId}-'
                                '$smsBannerRefreshKey-'
                                '${TransferSmsConfirmation.transferExpectedAmount(order, fallbackTotal: displayTotal).toStringAsFixed(2)}',
                              ),
                              expectedAmount: TransferSmsConfirmation.transferExpectedAmount(
                                order,
                                fallbackTotal: displayTotal,
                              ),
                              operationId: order.operationId,
                            ),
                          ),
                        ],

                        // ── Acciones ──────────────────────────────────────────
                        const SizedBox(height: 12),
                        _buildActionButtons(
                          order,
                          detailContext: context,
                          onDiscountApplied: refreshOrderData,
                          onOrderEdited: reloadOrderAfterEdit,
                        ),
                        const SizedBox(height: 24),
                      ],
                    ),
                  ),
                );
              },
            ),
      ),
    ).whenComplete(detailScrollController.dispose).then((_) {
      if (mounted) setState(() {});
    });
  }

  Widget _buildOperationPhotoDetail(
    int operationId, {
    int refreshKey = 0,
    bool canEdit = false,
    VoidCallback? onPhotoChanged,
  }) {
    return FutureBuilder<Map<String, dynamic>?>(
      key: ValueKey('op-photo-$operationId-$refreshKey'),
      future:
          Supabase.instance.client
              .from('app_dat_operacion_venta')
              .select('foto_operacion_url')
              .eq('id_operacion', operationId)
              .maybeSingle(),
      builder: (context, snapshot) {
        final url = snapshot.data?['foto_operacion_url'] as String?;
        final hasPhoto = url != null && url.isNotEmpty;

        // Sin foto y sin edición habilitada: no mostrar nada
        if (!hasPhoto && !canEdit) return const SizedBox.shrink();

        // Sin foto pero con edición: mostrar botón para agregar
        if (!hasPhoto && canEdit) {
          return Padding(
            padding: const EdgeInsets.only(top: 8),
            child: OutlinedButton.icon(
              onPressed: () => _pickAndUploadOperationPhoto(
                operationId,
                onPhotoChanged: onPhotoChanged,
              ),
              icon: const Icon(Icons.add_a_photo_outlined, size: 18),
              label: const Text('Agregar foto de la operación'),
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFF0EA5E9),
                side: const BorderSide(color: Color(0xFF0EA5E9)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
          );
        }

        // Con foto: mostrar imagen + acciones de edición si aplica
        final photoUrl = url!;
        return Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                onTap: () => showDialog<void>(
                  context: context,
                  builder: (dialogContext) => Dialog(
                    child: InteractiveViewer(child: Image.network(photoUrl)),
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.network(
                    photoUrl,
                    height: 160,
                    width: double.infinity,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => const ListTile(
                      leading: Icon(Icons.broken_image_outlined),
                      title: Text('No se pudo cargar la foto de la operación'),
                    ),
                  ),
                ),
              ),
              if (canEdit)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton.icon(
                        onPressed: () => _pickAndUploadOperationPhoto(
                          operationId,
                          onPhotoChanged: onPhotoChanged,
                        ),
                        icon: const Icon(Icons.edit_outlined, size: 16),
                        label: const Text('Cambiar'),
                        style: TextButton.styleFrom(
                          foregroundColor: const Color(0xFF0EA5E9),
                          textStyle: const TextStyle(fontSize: 13),
                        ),
                      ),
                      const SizedBox(width: 4),
                      TextButton.icon(
                        onPressed: () => _deleteOperationPhoto(
                          operationId,
                          onPhotoChanged: onPhotoChanged,
                        ),
                        icon: const Icon(Icons.delete_outline, size: 16),
                        label: const Text('Eliminar'),
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.red[400],
                          textStyle: const TextStyle(fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _pickAndUploadOperationPhoto(
    int operationId, {
    VoidCallback? onPhotoChanged,
  }) async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder:
          (sheetContext) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: const Icon(Icons.photo_camera_outlined),
                  title: const Text('Tomar foto'),
                  onTap: () => Navigator.pop(sheetContext, ImageSource.camera),
                ),
                ListTile(
                  leading: const Icon(Icons.photo_library_outlined),
                  title: const Text('Elegir de la galería'),
                  onTap: () => Navigator.pop(sheetContext, ImageSource.gallery),
                ),
              ],
            ),
          ),
    );
    if (source == null || !mounted) return;

    try {
      final picker = ImagePicker();
      final picked = await picker.pickImage(
        source: source,
        imageQuality: 80,
        maxWidth: 1400,
      );
      if (picked == null || !mounted) return;

      final bytes = await picked.readAsBytes();
      final mime = picked.mimeType ?? 'image/jpeg';
      final ext = mime.contains('png') ? 'png' : 'jpg';
      final storagePath =
          'operaciones/${operationId}_${DateTime.now().millisecondsSinceEpoch}.$ext';

      await Supabase.instance.client.storage
          .from('productos')
          .uploadBinary(
            storagePath,
            bytes,
            fileOptions: FileOptions(contentType: mime),
          );
      final publicUrl = Supabase.instance.client.storage
          .from('productos')
          .getPublicUrl(storagePath);

      try {
        final respuesta = await Supabase.instance.client.rpc(
          'fn_m01_adjuntar_foto_operacion',
          params: {
            'p_client_uuid': UuidGenerator.v4(),
            'p_id_operacion': operationId,
            'p_url': publicUrl,
          },
        );
        final mapa = respuesta is Map
            ? Map<String, dynamic>.from(respuesta)
            : null;
        if (mapa == null || mapa['success'] != true) {
          throw Exception(mapa?['message'] ?? 'No se adjuntó la foto');
        }
      } catch (e) {
        if (!_rpcAusente(e, 'fn_m01_adjuntar_foto_operacion')) rethrow;
        await Supabase.instance.client
            .from('app_dat_operacion_venta')
            .update({'foto_operacion_url': publicUrl})
            .eq('id_operacion', operationId);
      }

      onPhotoChanged?.call();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al subir la foto: $e'),
            backgroundColor: Colors.red[700],
          ),
        );
      }
    }
  }

  Future<void> _deleteOperationPhoto(
    int operationId, {
    VoidCallback? onPhotoChanged,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: const Text('Eliminar foto'),
            content: const Text('¿Estás seguro de que deseas eliminar la foto de esta operación?'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                style: TextButton.styleFrom(foregroundColor: Colors.red),
                child: const Text('Eliminar'),
              ),
            ],
          ),
    );
    if (confirmed != true || !mounted) return;

    try {
      try {
        final respuesta = await Supabase.instance.client.rpc(
          'fn_m01_quitar_foto_operacion',
          params: {
            'p_client_uuid': UuidGenerator.v4(),
            'p_id_operacion': operationId,
          },
        );
        final mapa = respuesta is Map
            ? Map<String, dynamic>.from(respuesta)
            : null;
        if (mapa == null || mapa['success'] != true) {
          throw Exception(mapa?['message'] ?? 'No se quitó la foto');
        }
      } catch (e) {
        if (!_rpcAusente(e, 'fn_m01_quitar_foto_operacion')) rethrow;
        await Supabase.instance.client
            .from('app_dat_operacion_venta')
            .update({'foto_operacion_url': null})
            .eq('id_operacion', operationId);
      }

      onPhotoChanged?.call();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al eliminar la foto: $e'),
            backgroundColor: Colors.red[700],
          ),
        );
      }
    }
  }

  Widget _buildDetailSection({
    required String title,
    required IconData icon,
    required Widget child,
    EdgeInsetsGeometry padding = const EdgeInsets.all(16),
    bool outlined = true,
  }) {
    return Container(
      decoration: outlined
          ? BoxDecoration(
              color: VentiqHomeTheme.card,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: VentiqHomeTheme.border),
              boxShadow: VentiqHomeTheme.shadowCard,
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: Row(
              children: [
                Icon(icon, size: 17, color: VentiqHomeTheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.1,
                      color: VentiqHomeTheme.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (outlined)
            const Divider(
              height: 1,
              thickness: 1,
              color: VentiqHomeTheme.border,
            ),
          Padding(padding: padding, child: child),
        ],
      ),
    );
  }

  Widget _buildDetailRowNew(
    String label,
    String value, {
    TextStyle? valueStyle,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 13.5,
                color: VentiqHomeTheme.textSecondary,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style:
                  valueStyle ??
                  const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: VentiqHomeTheme.textPrimary,
                  ),
            ),
          ),
        ],
      ),
    );
  }

  /// Sección de información del paquete (foto, número y descripción).
  Widget _buildPackageSection(Order order) {
    final info = _getPackageInfo(order);
    final paquete =
        (info?['paquete'] as Map<String, dynamic>?) ??
        const <String, dynamic>{};
    final numero =
        paquete['numero']?.toString() ??
        order.paqueteria?['numero_paquete']?.toString();
    final descripcion =
        paquete['descripcion']?.toString() ??
        order.paqueteria?['descripcion']?.toString();
    final fotoUrl = paquete['foto_url']?.toString();
    final fotosExtrasRaw = paquete['fotos_extras'];
    final List<String> fotosExtras =
        fotosExtrasRaw is List
            ? fotosExtrasRaw
                .map((e) => e?.toString() ?? '')
                .where((e) => e.trim().isNotEmpty)
                .toList()
            : <String>[];

    return _buildDetailSection(
      title: 'Paquete',
      icon: Icons.local_shipping_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (fotoUrl != null && fotoUrl.trim().isNotEmpty) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: GestureDetector(
                onTap: () => _showFullImage(fotoUrl),
                child: Image.network(
                  fotoUrl,
                  width: double.infinity,
                  height: 180,
                  fit: BoxFit.cover,
                  errorBuilder:
                      (_, __, ___) => Container(
                        height: 120,
                        color: Colors.grey[100],
                        alignment: Alignment.center,
                        child: Icon(
                          Icons.broken_image_outlined,
                          color: Colors.grey[400],
                          size: 40,
                        ),
                      ),
                  loadingBuilder: (_, child, progress) {
                    if (progress == null) return child;
                    return Container(
                      height: 120,
                      color: Colors.grey[100],
                      alignment: Alignment.center,
                      child: const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          if (fotosExtras.isNotEmpty) ...[
            Text(
              'Fotos adicionales (${fotosExtras.length})',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Colors.grey[700],
              ),
            ),
            const SizedBox(height: 6),
            SizedBox(
              height: 80,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: fotosExtras.length,
                separatorBuilder: (_, __) => const SizedBox(width: 6),
                itemBuilder: (_, i) {
                  final url = fotosExtras[i];
                  return GestureDetector(
                    onTap: () => _showFullImage(url),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.network(
                        url,
                        width: 80,
                        height: 80,
                        fit: BoxFit.cover,
                        errorBuilder:
                            (_, __, ___) => Container(
                              width: 80,
                              height: 80,
                              color: Colors.grey[100],
                              child: Icon(
                                Icons.broken_image_outlined,
                                color: Colors.grey[400],
                                size: 24,
                              ),
                            ),
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 10),
          ],
          if (numero != null && numero.trim().isNotEmpty)
            _buildDetailRowNew('Nº paquete', '#${numero.trim()}'),
          if (descripcion != null && descripcion.trim().isNotEmpty)
            _buildDetailRowNew('Descripción', descripcion.trim()),
        ],
      ),
    );
  }

  void _showFullImage(String url) {
    showDialog(
      context: context,
      builder:
          (_) => Dialog(
            backgroundColor: Colors.black,
            insetPadding: const EdgeInsets.all(12),
            child: GestureDetector(
              onTap: () => Navigator.pop(context),
              child: InteractiveViewer(
                child: Image.network(url, fit: BoxFit.contain),
              ),
            ),
          ),
    );
  }

  /// Bloque visual con los datos de remitente/destinatario.
  Widget _buildPartyBlock({
    required String title,
    required IconData icon,
    required Color color,
    required Map<String, dynamic>? data,
  }) {
    if (data == null || data.isEmpty) return const SizedBox.shrink();

    final nombre = data['nombre']?.toString();
    final telefono = data['telefono']?.toString();
    final direccion = data['direccion']?.toString();
    // Formato nuevo (GeoNames): pais_nombre / estado_nombre / ciudad_nombre.
    // Formato antiguo (carnavalapp): provincia_nombre / municipio_nombre.
    final ciudad =
        (data['ciudad_nombre'] ?? data['municipio_nombre'])?.toString();
    final estado =
        (data['estado_nombre'] ?? data['provincia_nombre'])?.toString();
    final pais = data['pais_nombre']?.toString();
    final ubicacion = [
      if (ciudad != null && ciudad.trim().isNotEmpty) ciudad,
      if (estado != null && estado.trim().isNotEmpty) estado,
      if (pais != null && pais.trim().isNotEmpty) pais,
    ].join(', ');

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(VentiqHomeTheme.radiusField),
        border: Border.all(color: color.withValues(alpha: 0.26)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 6),
              Text(
                title,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  color: color,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (nombre != null && nombre.trim().isNotEmpty)
            _buildDetailRowNew('Nombre', nombre),
          if (telefono != null && telefono.trim().isNotEmpty)
            _buildDetailRowNew('Teléfono', telefono),
          if (direccion != null && direccion.trim().isNotEmpty)
            _buildDetailRowNew('Dirección', direccion),
          if (ubicacion.isNotEmpty) _buildDetailRowNew('Ubicación', ubicacion),
        ],
      ),
    );
  }

  Widget _buildRawServerData(Order order) {
    final encoder = const JsonEncoder.withIndent('  ');

    final rawData = <String, dynamic>{
      'id': order.id,
      'fechaCreacion': order.fechaCreacion.toIso8601String(),
      'status': order.status.name,
      'total': order.total,
      'operationId': order.operationId,
      'isOfflineOrder': order.isOfflineOrder,
      'buyerName': order.buyerName,
      'buyerPhone': order.buyerPhone,
      'extraContacts': order.extraContacts,
      'paymentMethod': order.paymentMethod,
      'sellerName': order.sellerName,
      'tpvName': order.tpvName,
      'notas': order.notas,
      'descuento': order.descuento,
      'pagos': order.pagos,
      'items':
          order.items
              .map(
                (item) => {
                  'id': item.id,
                  'nombre': item.nombre,
                  'cantidad': item.cantidad,
                  'precioUnitario': item.precioUnitario,
                  'precioBase': item.precioBase,
                  'subtotal': item.subtotal,
                  'ubicacionAlmacen': item.ubicacionAlmacen,
                  'cantidadInicial': item.cantidadInicial,
                  'cantidadFinal': item.cantidadFinal,
                  'entradasProducto': item.entradasProducto,
                  'inventoryData': item.inventoryData,
                  'promotionData': item.promotionData,
                  'paymentMethod': item.paymentMethod?.toJson(),
                  'ingredientes': item.ingredientes,
                  'producto': item.producto.toJson(),
                  'variante': item.variante?.toJson(),
                },
              )
              .toList(),
    };

    String jsonText;
    try {
      jsonText = encoder.convert(rawData);
    } catch (e) {
      jsonText = 'Error serializando datos: $e';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.data_object, size: 16, color: Colors.grey[600]),
            const SizedBox(width: 6),
            Text(
              'Datos del Servidor (Debug)',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Colors.grey[700],
              ),
            ),
            const Spacer(),
            IconButton(
              icon: Icon(Icons.copy, size: 16, color: Colors.grey[600]),
              tooltip: 'Copiar JSON',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: jsonText));
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('JSON copiado al portapapeles'),
                    duration: Duration(seconds: 2),
                  ),
                );
              },
            ),
          ],
        ),
        const SizedBox(height: 6),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFF1E1E1E),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Colors.grey[700]!),
          ),
          child: SelectableText(
            jsonText,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 11,
              color: Color(0xFFD4D4D4),
              height: 1.5,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildActionButtons(
    Order order, {
    BuildContext? detailContext,
    VoidCallback? onDiscountApplied,
    Future<void> Function()? onOrderEdited,
  }) {
    return Column(
      children: [
        const Divider(color: VentiqHomeTheme.border),
        const SizedBox(height: 16),
        const Text('Acciones:', style: VentiqHomeTheme.tituloSeccion),
        const SizedBox(height: 12),

        // Botón de imprimir (siempre disponible para órdenes con pago confirmado o completadas)
        if (_canPrintOrder(order)) ...[
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: () => _printOrder(order),
              icon: const Icon(Icons.print),
              label: const Text('Imprimir Factura'),
              style: ElevatedButton.styleFrom(
                backgroundColor: VentiqHomeTheme.primary,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
        ],

        // Botón para generar factura de cliente en PDF (solo orden completada)
        if (order.status == OrderStatus.completada) ...[
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed:
                  _isGeneratingCustomerInvoice
                      ? null
                      : () {
                        Navigator.pop(detailContext ?? context);
                        Future.microtask(() => _generateCustomerInvoice(order));
                      },
              icon:
                  _isGeneratingCustomerInvoice
                      ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            Colors.white,
                          ),
                        ),
                      )
                      : const Icon(Icons.picture_as_pdf_outlined),
              label: Text(
                _isGeneratingCustomerInvoice
                    ? 'Generando factura...'
                    : 'Generar factura cliente',
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: VentiqHomeTheme.success,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
        ],

        // Botones de gestión solo para órdenes que no estén en estado final
        // Las órdenes de Carnaval no permiten acciones de gestión
        if (_getCarnavalOrderId(order.notas) == null &&
            order.status != OrderStatus.cancelada &&
            order.status != OrderStatus.devuelta &&
            order.status != OrderStatus.completada) ...[
          // Botón Editar orden (solo para órdenes pendientes con operationId y si la config lo permite)
          if (_allowSellerMakeOrderModifications &&
              order.status == OrderStatus.enviada &&
              order.operationId != null &&
              !_isOfflineMode) ...[
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: () {
                  _showEditPendingOrderSheet(
                    order,
                    sheetContext: detailContext,
                    onOrderUpdated: onOrderEdited,
                  );
                },
                icon: const Icon(Icons.edit_note),
                label: const Text('Editar productos de la orden'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: VentiqHomeTheme.primaryLight,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
          // Botones: descuento + contar billetes, cancelar, confirmar pago
          FutureBuilder<List<bool>>(
            future: Future.wait([
              _hasEffectivoPayment(order),
              _orderService.isVentaPendienteDePago(order),
            ]),
            builder: (context, snapshot) {
              final hasEfectivo = snapshot.data?[0] ?? false;
              // Órdenes con saldo a "Pago Pendiente" (cuenta por cobrar) no
              // se confirman desde el TPV: la cartera se gestiona en
              // administración. El botón queda como aviso, sin acción.
              final esPagoPendiente = snapshot.data?[1] ?? false;
              final confirmLabel =
                  esPagoPendiente ? 'Cuenta por Cobrar' : 'Confirmar Pago';
              const confirmMessage =
                  '¿Confirmas que el pago de esta orden ha sido recibido?';
              final confirmIcon =
                  esPagoPendiente
                      ? Icons.account_balance_wallet_outlined
                      : Icons.payment;

              final showDiscount =
                  _allowDiscountOnVendedor && _isPendingForDiscount(order);

              final topRowChildren = <Widget>[
                if (showDiscount)
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed:
                          () => _showDiscountSheet(
                            order,
                            detailContext: detailContext,
                            onDiscountApplied: onDiscountApplied,
                          ),
                      icon: const Icon(Icons.percent),
                      label: const Text('Realizar descuento'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: VentiqHomeTheme.primaryLight,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                if (showDiscount && hasEfectivo) const SizedBox(width: 8),
                if (hasEfectivo)
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Navigator.pop(
                          detailContext ?? context,
                        ); // Cerrar pantalla de detalles
                        _showBillCountDialog(order);
                      },
                      icon: const Icon(Icons.calculate_outlined),
                      label: const Text('Contar Billetes'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: VentiqHomeTheme.primary,
                        side: const BorderSide(color: VentiqHomeTheme.primary),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
              ];

              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (topRowChildren.isNotEmpty) Row(children: topRowChildren),
                  if (topRowChildren.isNotEmpty) const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed:
                              () => _showConfirmationDialog(
                                order,
                                OrderStatus.cancelada,
                                'Cancelar Orden',
                                '¿Estás seguro de que quieres cancelar esta orden?',
                                VentiqHomeTheme.danger,
                                detailContext: detailContext,
                              ),
                          icon: const Icon(Icons.cancel_outlined),
                          label: const Text('Cancelar'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: VentiqHomeTheme.danger,
                            side: const BorderSide(
                              color: VentiqHomeTheme.danger,
                            ),
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed:
                          esPagoPendiente
                              ? () => ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    'Las cuentas por cobrar se gestionan desde administración.',
                                  ),
                                ),
                              )
                              : order.versionMonetaria == 'producto-v1'
                              ? () => _confirmPendingNativePayment(order, detailContext: detailContext)
                              : () => _showConfirmationDialog(
                                order,
                                OrderStatus.completada,
                                confirmLabel,
                                confirmMessage,
                                VentiqHomeTheme.success,
                                detailContext: detailContext,
                              ),
                      icon: Icon(confirmIcon),
                      label: Text(confirmLabel),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: esPagoPendiente
                            ? VentiqHomeTheme.warning
                            : VentiqHomeTheme.success,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      ],
    );
  }

  Future<void> _confirmPendingNativePayment(Order order, {BuildContext? detailContext, bool countBills = false}) async {
    final operationId = order.operationId;
    if (operationId == null || !_confirmingNativePayments.add(operationId)) return;
    var registered = false;
    final originRoute = ModalRoute.of(detailContext ?? context);
    try {
      final quote = await _pendingPaymentV1.prepare(order);
      if (!mounted || originRoute?.isCurrent != true ||
          (detailContext != null && !detailContext.mounted)) {
        return;
      }
      final request = quote['solicitud'] as Map;
      final payments = (request['pagos'] as List).cast<Map>();
      if (countBills && quote['reintento'] != true) {
        final cash = <String, ExactMoney>{};
        for (final payment in payments.where((p) => p['es_efectivo'] == true)) {
          final currency = payment['moneda'] as String;
          cash[currency] = (cash[currency] ?? ExactMoney.cero) + ExactMoney.parse(payment['monto_nativo'] as String);
        }
        if (cash.isNotEmpty) {
          var counted = false;
          await Navigator.push<void>(context, MaterialPageRoute(builder: (_) => Scaffold(
            backgroundColor: VentiqHomeTheme.surface,
            body: BillCountDialog(
              order: order,
              userPreferencesService: _userPreferencesService,
              expectedNativeCash: cash.map((currency, amount) => MapEntry(currency, double.parse(amount.toString()))),
              confirmLabel: 'Continuar',
              onConfirmPayment: () => counted = true,
            ),
          )));
          if (!counted || !mounted) return;
        }
      }
      final accepted = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(quote['reintento'] == true ? 'Reintentar confirmacion' : 'Confirmar pago'),
          content: SingleChildScrollView(child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (quote['reintento'] == true)
                const Text('Se reintentara la misma solicitud. No vuelvas a cobrar dinero si ya lo recibiste.'),
              if (payments.isEmpty)
                const Text('No queda saldo por cobrar. Se completara la orden sin registrar otro pago.')
              else ...[
                const Text('Confirma solo si recibiste los siguientes importes pendientes de la orden:'),
                const SizedBox(height: 12),
                for (final payment in payments)
                  Text('${payment['monto_nativo']} ${payment['moneda']} · ${payment['medio_nombre'] ?? payment['id_medio_pago']}'),
              ],
            ],
          )),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancelar')),
            ElevatedButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Confirmar')),
          ],
        ),
      );
      if (accepted != true || !mounted) return;
      final navigator = Navigator.of(context, rootNavigator: true);
      final loading = DialogRoute<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const PopScope(canPop: false, child: AlertDialog(
          content: Row(children: [
            CircularProgressIndicator(), SizedBox(width: 16),
            Expanded(child: Text('Registrando el pago...')),
          ]),
        )),
      );
      navigator.push(loading);
      try {
        await _pendingPaymentV1.confirm(quote);
        registered = true;
      } finally {
        if (navigator.mounted && loading.isActive) navigator.removeRoute(loading);
      }
      if (!mounted) return;
      if (detailContext != null && detailContext.mounted) Navigator.pop(detailContext);
      await _loadOrdersFromSupabase();
      if (!mounted) return;
      final refreshed = _orderService.getOrderById(order.id);
      if (refreshed != null && await _userPreferencesService.isPrintEnabled() && mounted) {
        final result = await _printerManager.printInvoice(context, refreshed);
        if (!result.success && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Pago registrado. ${result.message}')));
        }
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Pago registrado y orden completada.')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
          registered ? 'Pago registrado; no se pudo refrescar o imprimir: $error'
            : 'No se pudo confirmar: $error. Si ya entregaron el dinero, reintenta sin cobrar de nuevo.',
        )));
      }
    } finally {
      _confirmingNativePayments.remove(operationId);
    }
  }

  /// Mostrar pantalla de conteo de billetes (solo la parte en efectivo).
  Future<void> _showBillCountDialog(Order order) async {
    if (order.versionMonetaria == 'producto-v1') {
      await _confirmPendingNativePayment(order, countBills: true);
      return;
    }
    final cashExpected = await _resolveCashExpectedAmount(order);
    if (!mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder:
            (context) => Scaffold(backgroundColor: VentiqHomeTheme.surface,
              body: BillCountDialog(
                order: order,
                expectedAmount: cashExpected,
                userPreferencesService: _userPreferencesService,
                onConfirmPayment: () {
                  _updateOrderStatus(order, OrderStatus.completada);
                },
              ),
            ),
      ),
    );
  }

  /// Suma solo los pagos en efectivo de la orden (no el total mixto).
  Future<double> _resolveCashExpectedAmount(Order order) async {
    List<Map<String, dynamic>> payments;
    if (_isOfflineMode || order.operationId == null) {
      payments = _getLocalPaymentBreakdown(order);
    } else {
      try {
        payments = await _orderService.getSalePayments(order.operationId!);
        if (payments.isEmpty) payments = _getLocalPaymentBreakdown(order);
      } catch (e) {
        print('⚠️ No se pudo leer pagos online para conteo: $e');
        payments = _getLocalPaymentBreakdown(order);
      }
    }

    var cash = 0.0;
    for (final payment in payments) {
      final esEfectivo =
          (payment['medio_pago_es_efectivo'] ?? payment['es_efectivo']) ==
          true;
      if (esEfectivo) {
        cash += _resolvePaymentAmount(payment);
      }
    }

    if (cash <= 0) {
      cash = order.items
          .where((item) => item.paymentMethod?.esEfectivo ?? false)
          .fold<double>(0.0, (sum, item) => sum + item.subtotal);
    }

    return cash > 0 ? cash : order.total;
  }

  void _showConfirmationDialog(
    Order order,
    OrderStatus newStatus,
    String title,
    String message,
    Color color, {
    BuildContext? detailContext,
  }) async {
    // Verificar si es cancelación y si se requiere contraseña maestra
    if (newStatus == OrderStatus.cancelada) {
      try {
        final storeConfig = await _userPreferencesService.getStoreConfig();
        if (storeConfig != null &&
            storeConfig['need_master_password_to_cancel'] == true) {
          _showMasterPasswordDialog(
            order,
            newStatus,
            title,
            message,
            color,
            detailContext: detailContext,
          );
          return;
        }
      } catch (e) {
        print('❌ Error al verificar configuración de contraseña maestra: $e');
        // Continuar con el flujo normal si hay error en la configuración
      }
    }

    // Flujo normal para otros estados o cuando no se requiere contraseña maestra
    showDialog(
      context: context,
      builder:
          (context) => AlertDialog(
            title: Text(title),
            content: Text(message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancelar'),
              ),
              ElevatedButton(
                onPressed: () async {
                  Navigator.pop(context);
                  await _updateOrderStatus(order, newStatus);
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: color,
                  foregroundColor: Colors.white,
                ),
                child: const Text('Confirmar'),
              ),
            ],
          ),
    );
  }

  Future<void> _updateOrderStatus(Order order, OrderStatus newStatus) async {
    // Mostrar indicador de carga
    showDialog(
      context: context,
      barrierDismissible: false,
      builder:
          (context) => AlertDialog(
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircularProgressIndicator(color: VentiqHomeTheme.primary),
                SizedBox(height: 16),
                Text('Actualizando estado...'),
              ],
            ),
          ),
    );

    try {
      // Llamar al servicio actualizado que ahora es async
      final result = await _orderService.updateOrderStatus(order.id, newStatus);

      // Cerrar indicador de carga
      Navigator.pop(context);

      if (result['success'] == true) {
        // Si se confirma el pago de una orden con transferencia, intenta
        // adjuntar el SMS (informativo; no bloquea si no hay match).
        if ((newStatus == OrderStatus.completada ||
                newStatus == OrderStatus.pagoConfirmado) &&
            order.operationId != null &&
            TransferSmsConfirmation.orderHasTransferencia(order)) {
          final discountData = _getDiscountData(order);
          final displayTotal =
              discountData['finalTotal'] as double? ?? order.total;
          await TransferSmsConfirmation.persistToOperation(
            operationId: order.operationId!,
            expectedAmount: TransferSmsConfirmation.transferExpectedAmount(
              order,
              fallbackTotal: displayTotal,
            ),
          );
        }

        // Recargar órdenes. En offline no ir al servidor: el estado ya está
        // en memoria y en cache local.
        try {
          await _loadOrdersFromSupabase();
        } catch (e) {
          print('⚠️ No se pudo recargar órdenes tras cambio de estado: $e');
        }

        // Actualizar la UI solo si fue exitoso
        setState(() {
          _filterOrders(); // Actualizar y re-ordenar la lista filtrada
        });

        // Buscar la orden actualizada para usar la nueva fechaCreacion
        final updatedOrder = _orderService.getOrderById(order.id) ?? order;

        String statusMessage = '';
        switch (newStatus) {
          case OrderStatus.cancelada:
            // Al cancelar, volver al listado de órdenes y recargar la info.
            Navigator.pushNamedAndRemoveUntil(
              context,
              '/orders',
              (route) => false,
            );
            return;
          case OrderStatus.devuelta:
            statusMessage = 'Orden marcada como devuelta';
            break;
          case OrderStatus.completada:
          case OrderStatus.pagoConfirmado:
            // Abrir directo el selector de tipo de impresión (o imprimir
            // con la impresora guardada). Cancelar ahí cancela la impresión.
            final isPrintEnabled =
                await _userPreferencesService.isPrintEnabled();
            if (isPrintEnabled && mounted) {
              final printResult = await _printerManager.printInvoice(
                context,
                updatedOrder,
              );
              final wasCancelled = printResult.message
                  .toLowerCase()
                  .contains('cancelada');
              if (!printResult.success && !wasCancelled) {
                _showErrorDialog('Error de impresión', printResult.message);
                return;
              }
            }
            if (!mounted) return;
            Navigator.pushNamedAndRemoveUntil(
              context,
              '/orders',
              (route) => false,
            );
            return;
          default:
            statusMessage = 'Estado actualizado correctamente';
        }

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(statusMessage),
            backgroundColor: VentiqHomeTheme.success,
          ),
        );
      } else {
        // Mostrar error si falló la actualización
        _showErrorDialog(
          'Error al actualizar estado',
          result['error'] ?? 'No se pudo actualizar el estado de la orden',
        );
      }
    } catch (e) {
      // Cerrar indicador de carga si hay excepción
      Navigator.pop(context);

      _showErrorDialog(
        'Error de conexión',
        'No se pudo conectar con el servidor. Verifica tu conexión a internet.',
      );

      print('Error en _updateOrderStatus: $e');
    }
  }

  List<Map<String, dynamic>> _getLocalPaymentBreakdown(Order order) {
    return PriceUtils.normalizePayments(order.pagos)
        .where((pago) => pago['origen'] != 'linea')
        .toList();
  }

  /// Cobro ya recibido, o el pago de la venta guardado al generarla.
  Future<List<Map<String, dynamic>>> _pagosVisibles(Order order) async {
    if (!_isOfflineMode && order.operationId != null) {
      final server = await _orderService.getSalePayments(order.operationId!);
      if (server.isNotEmpty) return server;
    }
    final locales =
        PriceUtils.normalizePayments(order.pagos)
            .where((pago) => pago['origen'] != 'linea')
            .toList();
    if (locales.isNotEmpty) return locales;
    return UserPreferencesService.pagosDeMapa(
      await _userPreferencesService.mapaPagosVenta(),
      orderId: order.id,
      operationId: order.operationId,
      clientUuid: order.clientUuid,
    );
  }

  Widget _buildPaymentBreakdown(
    Order order, {
    int refreshKey = 0,
    VoidCallback? onPaymentUpdated,
  }) {
    final canEdit =
        _getCarnavalOrderId(order.notas) == null &&
        _canEditPaymentBreakdown(order);

    return FutureBuilder<List<Map<String, dynamic>>>(
      key: ValueKey('payment-breakdown-$refreshKey'),
      future: _pagosVisibles(order),
      builder: (context, snapshot) {
        final payments = snapshot.data ?? const <Map<String, dynamic>>[];

        if (snapshot.connectionState == ConnectionState.waiting) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildPaymentBreakdownHeader(
                order,
                const <Map<String, dynamic>>[],
                canEdit: false,
                onPaymentUpdated: onPaymentUpdated,
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: VentiqHomeTheme.surface,
                  borderRadius: BorderRadius.circular(
                    VentiqHomeTheme.radiusField,
                  ),
                  border: Border.all(color: VentiqHomeTheme.border),
                ),
                child: const Row(
                  children: [
                    SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    SizedBox(width: 8),
                    Text('Cargando desglose de pagos...'),
                  ],
                ),
              ),
            ],
          );
        }

        return _buildPaymentBreakdownContent(
          order,
          payments,
          canEdit: canEdit,
          onPaymentUpdated: onPaymentUpdated,
          forceEmptyState: snapshot.hasError && payments.isEmpty,
        );
      },
    );
  }

  Future<void> _editarPagoDeLaVenta(
    Order order,
    List<Map<String, dynamic>> actuales,
    VoidCallback? onUpdated,
  ) async {
    final loaded = await PaymentMethodService.getPaymentMethodsWithCache(
      isOfflineModeEnabled: _isOfflineMode || order.operationId == null,
    );
    final methods =
        loaded.where((method) => method.esActivo && !method.esPagoPendiente).toList();
    if (methods.isEmpty || !mounted) {
      _showErrorDialog(
        'Pagos',
        'No se pueden editar los pagos. Sincroniza los medios de la tienda.',
      );
      return;
    }
    final rates = <String, double>{'CUP': 1};
    if (order.versionMonetaria == 'producto-v1') {
      rates.addAll(TicketV1.tasasSnapshot(order.items));
    } else {
      final usd = _orderFallbackRate(order);
      if (usd > 0) rates['USD'] = usd;
    }
    final totalCup =
        order.versionMonetaria == 'producto-v1'
            ? TicketV1.equivalenteCupOrden(order)
            : order.total;
    final iniciales =
        actuales.isNotEmpty || order.versionMonetaria != 'producto-v1'
            ? actuales
            : TicketV1.pagosDesdeLineas(order.items);
    final result = await showModalBottomSheet<List<Map<String, dynamic>>>(
      context: context,
      isScrollControlled: true,
      builder:
          (context) => SafeArea(
            child: CheckoutPaymentLinesEditor(
              initialPayments: iniciales,
              methods: methods,
              rates: rates,
              totalCup: totalCup,
              onSave: (lines) => Navigator.pop(context, lines),
            ),
          ),
    );
    if (result == null || !mounted) return;
    await _userPreferencesService.guardarPagosVenta(
      orderId: order.id,
      operationId: order.operationId,
      clientUuid: order.clientUuid,
      payments: result,
    );
    _orderService.recordarPagos(order, result);
    onUpdated?.call();
  }

  Widget _buildPaymentBreakdownHeader(
    Order order,
    List<Map<String, dynamic>> payments, {
    required bool canEdit,
    VoidCallback? onPaymentUpdated,
  }) {
    return Row(
      children: [
        const Expanded(
          child: Text(
            'Desglose de Pagos:',
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.1,
              color: VentiqHomeTheme.textPrimary,
            ),
          ),
        ),
        if (canEdit)
          Container(
            decoration: BoxDecoration(
              color: VentiqHomeTheme.primary.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(VentiqHomeTheme.radiusChip),
              border: Border.all(
                color: VentiqHomeTheme.primary.withValues(alpha: 0.22),
              ),
            ),
            child: IconButton(
              tooltip: 'Editar desglose de pagos',
              icon: const Icon(
                Icons.edit,
                size: 18,
                color: VentiqHomeTheme.primary,
              ),
              onPressed:
                  () => _showPaymentBreakdownEditor(
                    order,
                    payments,
                    onUpdated: onPaymentUpdated,
                  ),
            ),
          ),
      ],
    );
  }

  Widget _buildPaymentBreakdownContent(
    Order order,
    List<Map<String, dynamic>> payments, {
    required bool canEdit,
    VoidCallback? onPaymentUpdated,
    bool forceEmptyState = false,
  }) {
    final header = _buildPaymentBreakdownHeader(
      order,
      payments,
      canEdit: canEdit,
      onPaymentUpdated: onPaymentUpdated,
    );

    if (forceEmptyState || payments.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          header,
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: VentiqHomeTheme.surface,
              borderRadius: BorderRadius.circular(VentiqHomeTheme.radiusField),
              border: Border.all(color: VentiqHomeTheme.border),
            ),
            child: const Text(
              'No hay información de pagos disponible',
              style: TextStyle(
                fontSize: 13,
                color: VentiqHomeTheme.textSecondary,
                fontStyle: FontStyle.italic,
              ),
            ),
          ),
        ],
      );
    }

    final totalPaidCup = PriceUtils.paymentTotalCup(
      payments,
      fallbackRate: _orderFallbackRate(order),
    );
    final usdPaid = PriceUtils.paymentTotalUsd(payments);
    final primaryCurrency = PriceUtils.paymentDisplayCurrency(payments);
    final historicalRate = PriceUtils.paymentUsdRate(
      payments,
      fallbackRate: _orderFallbackRate(order),
    );
    final effectiveRate = historicalRate ?? _orderFallbackRate(order);
    final primaryTotal = primaryCurrency == 'USD'
        ? usdPaid
        : totalPaidCup;
    final primaryTotalLabel = '${primaryTotal.toMoneyString(2)} $primaryCurrency';
    final secondaryLabel = primaryCurrency == 'USD'
        ? 'Equivalente CUP'
        : usdPaid > 0
            ? 'Pagado en USD'
            : 'Equivalente USD';
    final secondaryTotal = primaryCurrency == 'USD'
        ? '${totalPaidCup.toMoneyString(2)} CUP'
        : usdPaid > 0
            ? '${usdPaid.toMoneyString(2)} USD'
            : effectiveRate > 0
                ? '${(totalPaidCup / effectiveRate).toMoneyString(2)} USD'
                : 'N/D';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        header,
        const SizedBox(height: 8),
        ...payments.map(
          (payment) => Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: VentiqHomeTheme.primary.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: VentiqHomeTheme.primary.withValues(alpha: 0.18),
              ),
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: _getPaymentMethodColor(payment),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    _getPaymentMethodIcon(payment),
                    size: 16,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _resolvePaymentMethodName(payment),
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: VentiqHomeTheme.textPrimary,
                        ),
                      ),
                      if (payment['referencia_pago'] != null &&
                          payment['referencia_pago'].toString().isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          'Ref: ${payment['referencia_pago']}',
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: VentiqHomeTheme.textSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      PriceUtils.formatPaymentAmount(payment),
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: VentiqHomeTheme.primary,
                      ),
                    ),
                    if (_resolveOriginalPaymentAmount(payment) != null &&
                        _resolveOriginalPaymentAmount(payment) !=
                            _resolvePaymentAmount(payment)) ...[
                      const SizedBox(height: 2),
                      Text(
                        'Antes: \$${_resolveOriginalPaymentAmount(payment)!.toMoneyString(2)}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.grey,
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: VentiqHomeTheme.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: VentiqHomeTheme.border),
          ),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Total pagos',
                    style: TextStyle(
                      color: VentiqHomeTheme.textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    primaryTotalLabel,
                    style: const TextStyle(
                      color: VentiqHomeTheme.textPrimary,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    secondaryLabel,
                    style: TextStyle(
                      color: VentiqHomeTheme.textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (_isLoadingUsdRate &&
                      historicalRate == null &&
                      usdPaid == 0)
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: VentiqHomeTheme.primary,
                      ),
                    )
                  else
                    Text(
                      secondaryTotal,
                      style: const TextStyle(
                        color: VentiqHomeTheme.primary,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  bool _canEditPaymentBreakdown(Order order) {
    return _isPendingForDiscount(order);
  }

  int _resolvePaymentMethodId(Map<String, dynamic> payment) {
    final id = payment['medio_pago_id'] ?? payment['id_medio_pago'];
    if (id is num) return id.toInt();
    return int.tryParse(id?.toString() ?? '') ?? 0;
  }

  String _resolvePaymentMethodName(Map<String, dynamic> payment) {
    final name =
        payment['medio_pago_denominacion'] ??
        payment['medio_pago_nombre'] ??
        payment['denominacion'] ??
        payment['metodo_pago'] ??
        payment['medio_pago'];
    if (name is String && name.trim().isNotEmpty) {
      return name;
    }
    return _getCustomPaymentMethodName(payment);
  }

  double _resolvePaymentAmount(Map<String, dynamic> payment) {
    final amount =
        payment['monto'] ?? payment['total'] ?? payment['monto_total'];
    if (amount is num) return amount.toDouble();
    return double.tryParse(amount?.toString() ?? '') ?? 0.0;
  }

  double? _resolveOriginalPaymentAmount(Map<String, dynamic> payment) {
    final original =
        payment['importe_sin_descuento'] ??
        payment['total_sin_descuento'] ??
        payment['monto_sin_descuento'];
    if (original == null) return null;
    if (original is num) return original.toDouble();
    return double.tryParse(original.toString());
  }

  Color _getPaymentMethodColorFromMethod(PaymentMethod method) {
    if (method.esEfectivo) {
      return VentiqHomeTheme.success;
    } else if (method.esDigital) {
      return VentiqHomeTheme.primary;
    }
    return VentiqHomeTheme.warning;
  }

  Future<List<PaymentMethod>> _loadPaymentMethodsForEdit() async {
    final isOfflineModeEnabled =
        await _userPreferencesService.isOfflineModeEnabled();
    if (isOfflineModeEnabled) {
      final paymentMethodsData =
          await _userPreferencesService.getPaymentMethodsOffline();
      return paymentMethodsData
          .map((data) => PaymentMethod.fromJson(data))
          .toList();
    }
    return PaymentMethodService.getActivePaymentMethods();
  }

  Future<void> _showPaymentBreakdownEditor(
    Order order,
    List<Map<String, dynamic>> payments, {
    VoidCallback? onUpdated,
  }) async {
    final cobrado = payments.any((pago) => pago['payment_id'] != null);
    if (!cobrado) {
      await _editarPagoDeLaVenta(order, payments, onUpdated);
      return;
    }
    final operationId = order.operationId;

    final amountController = TextEditingController();
    Map<String, dynamic>? selectedSource;
    PaymentMethod? selectedTarget;
    bool isSaving = false;
    String? errorMessage;
    Future<List<PaymentMethod>>? paymentMethodsFuture;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.82,
              minChildSize: 0.5,
              maxChildSize: 0.95,
              builder: (context, scrollController) {
                return Container(
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.vertical(
                      top: Radius.circular(20),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black26,
                        blurRadius: 12,
                        offset: Offset(0, -4),
                      ),
                    ],
                  ),
                  child: SingleChildScrollView(
                    controller: scrollController,
                    padding: EdgeInsets.only(
                      left: 20,
                      right: 20,
                      top: 16,
                      bottom: MediaQuery.of(context).viewInsets.bottom + 24,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Center(
                          child: Container(
                            width: 42,
                            height: 5,
                            decoration: BoxDecoration(
                              color: Colors.grey[300],
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          'Editar desglose de pagos',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF1F2937),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Mueve un monto desde un método existente hacia otro.',
                          style: TextStyle(
                            fontSize: 14,
                            color: Colors.grey[600],
                          ),
                        ),
                        const SizedBox(height: 20),
                        FutureBuilder<List<PaymentMethod>>(
                          future:
                              paymentMethodsFuture ??=
                                  _loadPaymentMethodsForEdit(),
                          builder: (context, methodsSnapshot) {
                            if (methodsSnapshot.connectionState ==
                                ConnectionState.waiting) {
                              return Container(
                                padding: const EdgeInsets.all(16),
                                decoration: BoxDecoration(
                                  color: Colors.grey[50],
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(color: Colors.grey[200]!),
                                ),
                                child: const Row(
                                  children: [
                                    SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    ),
                                    SizedBox(width: 12),
                                    Text('Cargando métodos de pago...'),
                                  ],
                                ),
                              );
                            }

                            if (!methodsSnapshot.hasData ||
                                methodsSnapshot.data!.isEmpty) {
                              return Container(
                                padding: const EdgeInsets.all(16),
                                decoration: BoxDecoration(
                                  color: Colors.red[50],
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(color: Colors.red[200]!),
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Icon(
                                      Icons.warning_amber,
                                      color: Colors.red[400],
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          const Text(
                                            'No pudimos cargar los métodos de pago.',
                                            style: TextStyle(
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                          const Text(
                                            'Revisa tu conexión y vuelve a intentarlo.',
                                          ),
                                          const SizedBox(height: 10),
                                          OutlinedButton(
                                            onPressed: () {
                                              setModalState(() {
                                                paymentMethodsFuture =
                                                    _loadPaymentMethodsForEdit();
                                              });
                                            },
                                            child: const Text('Reintentar'),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            }

                            final methods = methodsSnapshot.data!;
                            final sourceAmount =
                                selectedSource == null
                                    ? 0.0
                                    : _resolvePaymentAmount(selectedSource!);
                            final amountToMove =
                                double.tryParse(amountController.text) ?? 0.0;
                            final sourceId =
                                selectedSource == null
                                    ? null
                                    : _resolvePaymentMethodId(selectedSource!);
                            final isAmountValid =
                                amountToMove > 0 &&
                                amountToMove <= sourceAmount;
                            final canSave =
                                selectedSource != null &&
                                selectedTarget != null &&
                                isAmountValid &&
                                !isSaving;

                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Origen',
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: Color(0xFF111827),
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Wrap(
                                  spacing: 12,
                                  runSpacing: 12,
                                  children:
                                      payments.map((payment) {
                                        final isSelected = identical(
                                          payment,
                                          selectedSource,
                                        );
                                        final accentColor =
                                            _getPaymentMethodColor(payment);
                                        final paymentAmount =
                                            _resolvePaymentAmount(payment);
                                        return GestureDetector(
                                          onTap: () {
                                            setModalState(() {
                                              selectedSource = payment;
                                              errorMessage = null;
                                              final currentAmount =
                                                  double.tryParse(
                                                    amountController.text,
                                                  ) ??
                                                  0.0;
                                              if (currentAmount <= 0 ||
                                                  currentAmount >
                                                      paymentAmount) {
                                                amountController
                                                    .text = paymentAmount
                                                    .toStringAsFixed(2);
                                              }
                                              if (selectedTarget != null &&
                                                  selectedTarget!.id ==
                                                      _resolvePaymentMethodId(
                                                        payment,
                                                      )) {
                                                selectedTarget = null;
                                              }
                                            });
                                          },
                                          child: AnimatedContainer(
                                            duration: const Duration(
                                              milliseconds: 180,
                                            ),
                                            padding: const EdgeInsets.all(12),
                                            constraints: const BoxConstraints(
                                              minWidth: 150,
                                            ),
                                            decoration: BoxDecoration(
                                              color:
                                                  isSelected
                                                      ? accentColor.withOpacity(
                                                        0.12,
                                                      )
                                                      : Colors.white,
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                              border: Border.all(
                                                color:
                                                    isSelected
                                                        ? accentColor
                                                        : Colors.grey[200]!,
                                                width: 1.2,
                                              ),
                                              boxShadow: [
                                                if (isSelected)
                                                  BoxShadow(
                                                    color: accentColor
                                                        .withOpacity(0.2),
                                                    blurRadius: 8,
                                                    offset: const Offset(0, 4),
                                                  ),
                                              ],
                                            ),
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Row(
                                                  children: [
                                                    Container(
                                                      padding:
                                                          const EdgeInsets.all(
                                                            6,
                                                          ),
                                                      decoration: BoxDecoration(
                                                        color: accentColor,
                                                        borderRadius:
                                                            BorderRadius.circular(
                                                              8,
                                                            ),
                                                      ),
                                                      child: Icon(
                                                        _getPaymentMethodIcon(
                                                          payment,
                                                        ),
                                                        size: 16,
                                                        color: Colors.white,
                                                      ),
                                                    ),
                                                    const Spacer(),
                                                    if (isSelected)
                                                      const Icon(
                                                        Icons.check_circle,
                                                        color: Color(
                                                          0xFF10B981,
                                                        ),
                                                        size: 18,
                                                      ),
                                                  ],
                                                ),
                                                const SizedBox(height: 10),
                                                Text(
                                                  _resolvePaymentMethodName(
                                                    payment,
                                                  ),
                                                  style: const TextStyle(
                                                    fontWeight: FontWeight.w600,
                                                    color: Color(0xFF1F2937),
                                                  ),
                                                ),
                                                const SizedBox(height: 4),
                                                Text(
                                                  'Disponible: \$${paymentAmount.toMoneyString(2)}',
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    color: Colors.grey[600],
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        );
                                      }).toList(),
                                ),
                                const SizedBox(height: 20),
                                const Text(
                                  'Destino',
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: Color(0xFF111827),
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Wrap(
                                  spacing: 12,
                                  runSpacing: 12,
                                  children:
                                      methods.map((method) {
                                        final isDisabled =
                                            sourceId != null &&
                                            method.id == sourceId;
                                        final isSelected =
                                            method == selectedTarget;
                                        final accentColor =
                                            _getPaymentMethodColorFromMethod(
                                              method,
                                            );
                                        return GestureDetector(
                                          onTap:
                                              isDisabled
                                                  ? null
                                                  : () {
                                                    setModalState(() {
                                                      selectedTarget = method;
                                                      errorMessage = null;
                                                    });
                                                  },
                                          child: AnimatedContainer(
                                            duration: const Duration(
                                              milliseconds: 180,
                                            ),
                                            padding: const EdgeInsets.all(12),
                                            constraints: const BoxConstraints(
                                              minWidth: 150,
                                            ),
                                            decoration: BoxDecoration(
                                              color:
                                                  isDisabled
                                                      ? Colors.grey[100]
                                                      : isSelected
                                                      ? accentColor.withOpacity(
                                                        0.12,
                                                      )
                                                      : Colors.white,
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                              border: Border.all(
                                                color:
                                                    isSelected
                                                        ? accentColor
                                                        : Colors.grey[200]!,
                                                width: 1.2,
                                              ),
                                              boxShadow: [
                                                if (isSelected)
                                                  BoxShadow(
                                                    color: accentColor
                                                        .withOpacity(0.2),
                                                    blurRadius: 8,
                                                    offset: const Offset(0, 4),
                                                  ),
                                              ],
                                            ),
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Row(
                                                  children: [
                                                    Container(
                                                      padding:
                                                          const EdgeInsets.all(
                                                            6,
                                                          ),
                                                      decoration: BoxDecoration(
                                                        color:
                                                            isDisabled
                                                                ? Colors
                                                                    .grey[300]
                                                                : accentColor,
                                                        borderRadius:
                                                            BorderRadius.circular(
                                                              8,
                                                            ),
                                                      ),
                                                      child: Icon(
                                                        method.typeIcon,
                                                        size: 16,
                                                        color: Colors.white,
                                                      ),
                                                    ),
                                                    const Spacer(),
                                                    if (isSelected)
                                                      const Icon(
                                                        Icons.check_circle,
                                                        color: Color(
                                                          0xFF10B981,
                                                        ),
                                                        size: 18,
                                                      ),
                                                  ],
                                                ),
                                                const SizedBox(height: 10),
                                                Text(
                                                  method.denominacion,
                                                  style: TextStyle(
                                                    fontWeight: FontWeight.w600,
                                                    color:
                                                        isDisabled
                                                            ? Colors.grey[400]
                                                            : const Color(
                                                              0xFF1F2937,
                                                            ),
                                                  ),
                                                ),
                                                const SizedBox(height: 4),
                                                Text(
                                                  isDisabled
                                                      ? 'Selecciona otro origen'
                                                      : 'Mover aquí',
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    color: Colors.grey[600],
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        );
                                      }).toList(),
                                ),
                                const SizedBox(height: 20),
                                TextFormField(
                                  controller: amountController,
                                  keyboardType:
                                      const TextInputType.numberWithOptions(
                                        decimal: true,
                                      ),
                                  inputFormatters: [
                                    FilteringTextInputFormatter.allow(
                                      RegExp(r'^\d+\.?\d{0,2}'),
                                    ),
                                  ],
                                  onChanged: (_) {
                                    setModalState(() {
                                      errorMessage = null;
                                    });
                                  },
                                  decoration: InputDecoration(
                                    labelText: 'Monto a mover',
                                    prefixText: '\$',
                                    helperText:
                                        selectedSource == null
                                            ? 'Selecciona un origen primero'
                                            : 'Máximo disponible: \$${sourceAmount.toMoneyString(2)}',
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 12),
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFF8FAFC),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: const Color(0xFFE2E8F0),
                                    ),
                                  ),
                                  child: Column(
                                    children: [
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceBetween,
                                        children: [
                                          const Text('Monto a transferir'),
                                          Text(
                                            '\$${amountToMove.toMoneyString(2)}',
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w600,
                                              color: Color(0xFF2563EB),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 6),
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceBetween,
                                        children: [
                                          const Text('Origen'),
                                          Text(
                                            selectedSource == null
                                                ? '--'
                                                : _resolvePaymentMethodName(
                                                  selectedSource!,
                                                ),
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceBetween,
                                        children: [
                                          const Text('Destino'),
                                          Text(
                                            selectedTarget?.denominacion ??
                                                '--',
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                                if (!isAmountValid &&
                                    selectedSource != null &&
                                    amountToMove > 0)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 12),
                                    child: Text(
                                      'El monto supera el disponible del método origen.',
                                      style: TextStyle(
                                        color: Colors.red[400],
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                if (errorMessage != null)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 12),
                                    child: Text(
                                      errorMessage!,
                                      style: TextStyle(
                                        color: Colors.red[400],
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                const SizedBox(height: 20),
                                Row(
                                  children: [
                                    Expanded(
                                      child: OutlinedButton(
                                        onPressed:
                                            isSaving
                                                ? null
                                                : () => Navigator.pop(context),
                                        style: OutlinedButton.styleFrom(
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 14,
                                          ),
                                          side: const BorderSide(
                                            color: Color(0xFFE2E8F0),
                                          ),
                                        ),
                                        child: const Text('Cancelar'),
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: ElevatedButton(
                                        onPressed:
                                            canSave
                                                ? () async {
                                                  setModalState(() {
                                                    isSaving = true;
                                                    errorMessage = null;
                                                  });
                                                  final result = await _orderService
                                                      .moveSalePaymentAmount(
                                                        orderId: order.id,
                                                        operationId:
                                                            operationId,
                                                        fromPaymentMethodId:
                                                            _resolvePaymentMethodId(
                                                              selectedSource!,
                                                            ),
                                                        toPaymentMethodId:
                                                            selectedTarget!.id,
                                                        amount: amountToMove,
                                                        sourceCurrencyCode:
                                                            PriceUtils.paymentCurrency(selectedSource!),
                                                        sourceExchangeRate:
                                                            PriceUtils.paymentRate(selectedSource!),
                                                      );
                                                  if (!mounted) return;
                                                  if (!context.mounted) return;

                                                  if (result['success'] ==
                                                      true) {
                                                    // Si el movimiento toca
                                                    // transferencia, reiniciar
                                                    // el revisor SMS (monto
                                                    // nuevo o efectivo→transf).
                                                    final sourceIsTransfer =
                                                        TransferSmsConfirmation
                                                            .paymentLooksLikeTransfer(
                                                      selectedSource!,
                                                    );
                                                    final targetIsTransfer =
                                                        selectedTarget
                                                                ?.esTransferencia ==
                                                            true;
                                                    if (operationId != null &&
                                                        (sourceIsTransfer ||
                                                            targetIsTransfer)) {
                                                      await TransferSmsConfirmation
                                                          .clearFromOperation(
                                                        operationId,
                                                      );
                                                      // Escuchar de nuevo
                                                      // aunque solo quede
                                                      // efectivo (el banner
                                                      // se ocultará solo).
                                                      if (targetIsTransfer ||
                                                          sourceIsTransfer) {
                                                        // ignore: unawaited_futures
                                                        BankSmsService()
                                                            .startListening();
                                                      }
                                                    }
                                                    Navigator.pop(context);
                                                    onUpdated?.call();
                                                    setState(() {});
                                                    ScaffoldMessenger.of(
                                                      context,
                                                    ).showSnackBar(
                                                      const SnackBar(
                                                        content: Text(
                                                          'Desglose actualizado correctamente',
                                                        ),
                                                        backgroundColor:
                                                            Colors.green,
                                                      ),
                                                    );
                                                  } else {
                                                    setModalState(() {
                                                      isSaving = false;
                                                      errorMessage =
                                                          result['error'] ??
                                                          'No se pudo actualizar el desglose.';
                                                    });
                                                  }
                                                }
                                                : null,
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor: const Color(
                                            0xFF4A90E2,
                                          ),
                                          foregroundColor: Colors.white,
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 14,
                                          ),
                                        ),
                                        child:
                                            isSaving
                                                ? const SizedBox(
                                                  width: 20,
                                                  height: 20,
                                                  child:
                                                      CircularProgressIndicator(
                                                        strokeWidth: 2,
                                                        color: Colors.white,
                                                      ),
                                                )
                                                : const Text('Guardar cambio'),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  void _showEditCustomerSheet(Order order, {VoidCallback? onCustomerUpdated}) {
    final nameController = TextEditingController(text: order.buyerName ?? '');
    final phoneController = TextEditingController(text: order.buyerPhone ?? '');
    final screenContext = context;

    showModalBottomSheet(
      context: screenContext,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        bool isSaving = false;
        String? error;

        return StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.55,
              minChildSize: 0.4,
              maxChildSize: 0.85,
              builder: (_, scrollController) {
                return Container(
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.vertical(
                      top: Radius.circular(20),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black26,
                        blurRadius: 12,
                        offset: Offset(0, -4),
                      ),
                    ],
                  ),
                  child: SingleChildScrollView(
                    controller: scrollController,
                    padding: EdgeInsets.only(
                      left: 20,
                      right: 20,
                      top: 16,
                      bottom:
                          MediaQuery.of(sheetContext).viewInsets.bottom + 24,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Center(
                          child: Container(
                            width: 42,
                            height: 5,
                            decoration: BoxDecoration(
                              color: Colors.grey[300],
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          'Editar datos del cliente',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF1F2937),
                          ),
                        ),
                        const SizedBox(height: 20),
                        TextField(
                          controller: nameController,
                          textCapitalization: TextCapitalization.words,
                          decoration: InputDecoration(
                            labelText: 'Nombre del cliente',
                            prefixIcon: const Icon(Icons.person_outline),
                            filled: true,
                            fillColor: Colors.grey[100],
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide.none,
                            ),
                          ),
                          onChanged: (_) => setSheetState(() => error = null),
                        ),
                        const SizedBox(height: 14),
                        TextField(
                          controller: phoneController,
                          keyboardType: TextInputType.phone,
                          decoration: InputDecoration(
                            labelText: 'Teléfono',
                            prefixIcon: const Icon(Icons.phone_outlined),
                            filled: true,
                            fillColor: Colors.grey[100],
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide.none,
                            ),
                          ),
                          onChanged: (_) => setSheetState(() => error = null),
                        ),
                        if (error != null) ...[
                          const SizedBox(height: 10),
                          Text(
                            error!,
                            style: const TextStyle(
                              color: Colors.red,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                        const SizedBox(height: 20),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton(
                                onPressed:
                                    isSaving
                                        ? null
                                        : () =>
                                            Navigator.of(sheetContext).pop(),
                                child: const Text('Cancelar'),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: ElevatedButton.icon(
                                onPressed:
                                    isSaving
                                        ? null
                                        : () async {
                                          setSheetState(() {
                                            isSaving = true;
                                            error = null;
                                          });
                                          final result = await _orderService
                                              .updateCustomerInfo(
                                                order: order,
                                                buyerName:
                                                    nameController.text
                                                            .trim()
                                                            .isEmpty
                                                        ? null
                                                        : nameController.text
                                                            .trim(),
                                                buyerPhone:
                                                    phoneController.text
                                                            .trim()
                                                            .isEmpty
                                                        ? null
                                                        : phoneController.text
                                                            .trim(),
                                              );
                                          setSheetState(() => isSaving = false);
                                          if (!mounted) return;
                                          if (result['success'] == true) {
                                            Navigator.of(sheetContext).pop();
                                            setState(() {
                                              _filteredOrders =
                                                  _orderService.orders;
                                            });
                                            onCustomerUpdated?.call();
                                            ScaffoldMessenger.of(
                                              screenContext,
                                            ).showSnackBar(
                                              const SnackBar(
                                                content: Text(
                                                  'Datos del cliente actualizados',
                                                ),
                                                backgroundColor: Color(
                                                  0xFF10B981,
                                                ),
                                              ),
                                            );
                                          } else {
                                            setSheetState(() {
                                              error =
                                                  result['error']?.toString() ??
                                                  'No se pudo actualizar';
                                            });
                                          }
                                        },
                                icon:
                                    isSaving
                                        ? const SizedBox(
                                          width: 16,
                                          height: 16,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white,
                                          ),
                                        )
                                        : const Icon(Icons.save_outlined),
                                label: Text(
                                  isSaving ? 'Guardando...' : 'Guardar',
                                ),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF4A90E2),
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 12,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        );
      },
    ).whenComplete(() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        nameController.dispose();
        phoneController.dispose();
      });
    });
  }

  Color _getPaymentMethodColor(Map<String, dynamic> payment) {
    final esEfectivo =
        (payment['medio_pago_es_efectivo'] ?? payment['es_efectivo']) == true;
    final esDigital =
        (payment['medio_pago_es_digital'] ?? payment['es_digital']) == true;

    if (esEfectivo) {
      return VentiqHomeTheme.success;
    } else if (esDigital) {
      return VentiqHomeTheme.primary;
    } else {
      return VentiqHomeTheme.warning;
    }
  }

  IconData _getPaymentMethodIcon(Map<String, dynamic> payment) {
    final esEfectivo =
        (payment['medio_pago_es_efectivo'] ?? payment['es_efectivo']) == true;
    final esDigital =
        (payment['medio_pago_es_digital'] ?? payment['es_digital']) == true;

    if (esEfectivo) {
      return Icons.payments;
    } else if (esDigital) {
      return Icons.credit_card;
    } else {
      return Icons.account_balance;
    }
  }

  /// Verificar si la orden tiene pagos en efectivo
  Future<bool> _hasEffectivoPayment(Order order) async {
    if (_isOfflineMode || order.operationId == null) {
      final localPayments = _getLocalPaymentBreakdown(order);
      return localPayments.any(
        (payment) =>
            (payment['medio_pago_es_efectivo'] ?? payment['es_efectivo']) ==
            true,
      );
    }

    try {
      if (order.versionMonetaria == 'producto-v1') {
        final guardados = _getLocalPaymentBreakdown(order);
        if (guardados.isNotEmpty) {
          return guardados.any(
            (payment) =>
                (payment['medio_pago_es_efectivo'] ?? payment['es_efectivo']) ==
                    true &&
                PriceUtils.paymentAmount(payment) > 0,
          );
        }
      }
      final payments = await _orderService.getSalePayments(order.operationId!);
      return payments.any(
        (payment) => payment['medio_pago_es_efectivo'] == true,
      );
    } catch (e) {
      print('❌ Error verificando pagos en efectivo: $e');
      return false;
    }
  }

  /// Calcula información de descuento para mostrar totales e info
  static Map<String, dynamic> _getDiscountData(Order order) {
    final descuento = order.descuento;
    if (descuento == null) {
      return {
        'hasDiscount': false,
        'originalTotal': order.total,
        'finalTotal': order.total,
        'saved': 0.0,
        'label': null,
      };
    }

    final double montoReal =
        (descuento['monto_real'] as num?)?.toDouble() ?? order.total;
    final double montoDescontado =
        (descuento['monto_descontado'] as num?)?.toDouble() ?? 0.0;
    final int tipo = (descuento['tipo_descuento'] as num?)?.toInt() ?? 1;
    final double valor =
        (descuento['valor_descuento'] as num?)?.toDouble() ?? 0.0;

    final double finalTotal = (montoReal - montoDescontado).clamp(
      0,
      double.maxFinite,
    );
    final bool isPercent = tipo == 1;
    final String label =
        isPercent
            ? 'Descuento ${valor.toStringAsFixed(0)}%'
            : 'Descuento fijo ${MonedaVentaService.formatearPrecio(valor, conSimbolo: true)}';

    return {
      'hasDiscount': true,
      'originalTotal': montoReal,
      'finalTotal': finalTotal,
      'saved': montoDescontado,
      'label': label,
    };
  }

  Future<void> _generateCustomerInvoice(Order order) async {
    print('📄 Generar factura cliente (PDF) - Orden: ${order.id}');

    // En Web: generar el PDF y descargarlo directamente en el navegador
    if (PlatformUtils.isWeb) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Generando factura PDF...'),
            backgroundColor: Colors.blueAccent,
            duration: Duration(seconds: 2),
          ),
        );
      }
      setState(() => _isGeneratingCustomerInvoice = true);
      try {
        final invoice = await OrdersScreen.buildCustomerInvoicePdf(order);
        downloadPdfWeb(invoice.bytes, 'factura_${order.id}.pdf');
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Factura descargada como PDF.'),
              backgroundColor: Colors.green,
              duration: Duration(seconds: 3),
            ),
          );
        }
      } catch (e) {
        print('Error generando factura web: \$e');
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Error al generar factura: \$e'),
              backgroundColor: Colors.red,
            ),
          );
        }
      } finally {
        if (mounted) setState(() => _isGeneratingCustomerInvoice = false);
      }
      return;
    }

    bool didShowDialog = false;
    if (mounted) {
      didShowDialog = true;
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) {
          return AlertDialog(
            content: Row(
              children: const [
                SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: 12),
                Expanded(child: Text('Generando factura en PDF...')),
              ],
            ),
          );
        },
      );
    }

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Generando factura PDF...'),
          backgroundColor: Colors.blueAccent,
          duration: Duration(seconds: 2),
        ),
      );
    }

    setState(() {
      _isGeneratingCustomerInvoice = true;
    });

    try {
      final invoice = await OrdersScreen.buildCustomerInvoicePdf(order);
      final storeName = invoice.storeName;
      print('🏪 Tienda: $storeName');

      final output = await getTemporaryDirectory();
      final file = File('${output.path}/factura_${order.id}.pdf');
      await file.writeAsBytes(invoice.bytes);

      print('✅ PDF generado: ${file.path}');

      if (didShowDialog && mounted) {
        try {
          Navigator.of(context, rootNavigator: true).pop();
        } catch (_) {}
        didShowDialog = false;
      }

      await Share.shareXFiles(
        [XFile(file.path, mimeType: 'application/pdf')],
        text:
            'Factura de $storeName - Orden ${order.id}. Comparte por WhatsApp u otra app.',
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Factura generada. Selecciona WhatsApp u otra app.'),
            backgroundColor: Colors.green,
            duration: Duration(seconds: 3),
          ),
        );
      }
    } catch (e) {
      print('❌ Error generando factura cliente: $e');

      if (didShowDialog && mounted) {
        try {
          Navigator.of(context, rootNavigator: true).pop();
        } catch (_) {}
        didShowDialog = false;
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al generar factura: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (didShowDialog && mounted) {
        try {
          Navigator.of(context, rootNavigator: true).pop();
        } catch (_) {}
      }
      if (mounted) {
        setState(() {
          _isGeneratingCustomerInvoice = false;
        });
      }
    }
  }

  static pw.Document _buildInvoicePdf({
    required Order order,
    required String storeName,
    required String storeAddress,
    required String storeLocation,
    required String storePhone,
    required Uint8List? logoBytes,
    required bool hasDiscount,
    required double originalTotal,
    required double finalTotal,
    required double saved,
    required String discountLabel,
    required List<OrderItem> items,
    required Map<int, List<Map<String, dynamic>>> ingredientsByProduct,
  }) {
    final pdf = pw.Document();
    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        build:
            (context) => [
              pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  if (logoBytes != null)
                    pw.Container(
                      width: 72,
                      height: 72,
                      decoration: pw.BoxDecoration(
                        borderRadius: pw.BorderRadius.circular(12),
                        border: pw.Border.all(
                          color: PdfColors.grey300,
                          width: 1,
                        ),
                      ),
                      child: pw.ClipRRect(
                        horizontalRadius: 12,
                        verticalRadius: 12,
                        child: pw.Image(
                          pw.MemoryImage(logoBytes),
                          fit: pw.BoxFit.cover,
                        ),
                      ),
                    ),
                  if (logoBytes != null) pw.SizedBox(width: 16),
                  pw.Expanded(
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text(
                          storeName,
                          style: pw.TextStyle(
                            fontSize: 20,
                            fontWeight: pw.FontWeight.bold,
                            color: PdfColors.black,
                          ),
                        ),
                        if (storeAddress.isNotEmpty || storeLocation.isNotEmpty)
                          pw.Text(
                            [
                              if (storeAddress.isNotEmpty) storeAddress,
                              if (storeLocation.isNotEmpty) storeLocation,
                            ].join(' · '),
                            style: const pw.TextStyle(
                              fontSize: 10,
                              color: PdfColors.grey600,
                            ),
                          ),
                        if (storePhone.isNotEmpty)
                          pw.Text(
                            'Tel: $storePhone',
                            style: const pw.TextStyle(
                              fontSize: 10,
                              color: PdfColors.grey600,
                            ),
                          ),
                      ],
                    ),
                  ),
                  pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.end,
                    children: [
                      pw.Text(
                        'Factura Cliente',
                        style: pw.TextStyle(
                          fontSize: 16,
                          fontWeight: pw.FontWeight.bold,
                          color: PdfColor.fromHex('#0F172A'),
                        ),
                      ),
                      pw.SizedBox(height: 4),
                      pw.Text(
                        'Orden: ${order.id}',
                        style: const pw.TextStyle(
                          fontSize: 11,
                          color: PdfColors.grey700,
                        ),
                      ),
                      pw.Text(
                        _formatInvoiceDate(order.fechaCreacion),
                        style: const pw.TextStyle(
                          fontSize: 11,
                          color: PdfColors.grey700,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              pw.SizedBox(height: 24),
              pw.Container(
                padding: const pw.EdgeInsets.all(12),
                decoration: pw.BoxDecoration(
                  color: PdfColor.fromHex('#F8FAFC'),
                  borderRadius: pw.BorderRadius.circular(12),
                  border: pw.Border.all(color: PdfColors.grey300, width: 1),
                ),
                child: pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text(
                          'Cliente',
                          style: pw.TextStyle(
                            fontSize: 12,
                            fontWeight: pw.FontWeight.bold,
                            color: PdfColor.fromHex('#334155'),
                          ),
                        ),
                        pw.Text(
                          order.buyerName?.isNotEmpty == true
                              ? order.buyerName!
                              : 'Cliente Final',
                          style: const pw.TextStyle(
                            fontSize: 11,
                            color: PdfColors.grey700,
                          ),
                        ),
                        if (order.buyerPhone != null &&
                            order.buyerPhone!.isNotEmpty)
                          pw.Text(
                            order.buyerPhone!,
                            style: const pw.TextStyle(
                              fontSize: 10,
                              color: PdfColors.grey600,
                            ),
                          ),
                      ],
                    ),
                    pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.end,
                      children: [
                        pw.Text(
                          'Estado',
                          style: pw.TextStyle(
                            fontSize: 12,
                            fontWeight: pw.FontWeight.bold,
                            color: PdfColor.fromHex('#334155'),
                          ),
                        ),
                        pw.Container(
                          padding: const pw.EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: pw.BoxDecoration(
                            color: PdfColor.fromHex('#DCFCE7'),
                            borderRadius: pw.BorderRadius.circular(8),
                          ),
                          child: pw.Text(
                            'Completada',
                            style: pw.TextStyle(
                              fontSize: 11,
                              fontWeight: pw.FontWeight.bold,
                              color: PdfColor.fromHex('#15803D'),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              pw.SizedBox(height: 20),
              pw.Text(
                'Productos',
                style: pw.TextStyle(
                  fontSize: 13,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColor.fromHex('#0F172A'),
                ),
              ),
              pw.SizedBox(height: 8),
              pw.Table(
                border: pw.TableBorder(
                  horizontalInside: pw.BorderSide(
                    color: PdfColors.grey300,
                    width: 0.4,
                  ),
                  bottom: pw.BorderSide(color: PdfColors.grey300, width: 0.6),
                ),
                columnWidths: {
                  0: const pw.FlexColumnWidth(4),
                  1: const pw.FlexColumnWidth(1.3),
                  2: const pw.FlexColumnWidth(1.5),
                  3: const pw.FlexColumnWidth(1.7),
                },
                children: [
                  pw.TableRow(
                    children: [
                      _pdfHeaderCell('Producto'),
                      _pdfHeaderCell('Cant.'),
                      _pdfHeaderCell('Precio'),
                      _pdfHeaderCell('Subtotal'),
                    ],
                  ),
                  ...items.expand((item) {
                    final List<pw.TableRow> rows = [
                      pw.TableRow(
                        children: [
                          _pdfBodyCell(item.nombre),
                          _pdfBodyCell(
                            PriceUtils.formatQuantity(item.cantidad),
                          ),
                          _pdfBodyCell(
                            item.seleccion != null
                                ? '${item.displayPrice.toMoneyString(2)} ${item.seleccion!.monedaVenta}'
                                : MonedaVentaService.formatearPrecio(
                                    item.displayPrice,
                                    conSimbolo: true,
                                  ),
                          ),
                          _pdfBodyCell(
                            item.seleccion != null
                                ? '${item.subtotal.toMoneyString(2)} ${item.seleccion!.monedaVenta}'
                                : MonedaVentaService.formatearPrecio(
                                    item.subtotal,
                                    conSimbolo: true,
                                  ),
                            isBold: true,
                          ),
                        ],
                      ),
                    ];
                    final ingredientes =
                        item.ingredientes ??
                        ingredientsByProduct[item.producto.id];
                    if (ingredientes != null && ingredientes.isNotEmpty) {
                      rows.add(
                        pw.TableRow(
                          children: [
                            _pdfBodyCell(
                              '    Aditamentos',
                              isBold: true,
                              isIngredient: true,
                            ),
                            _pdfBodyCell('', isIngredient: true),
                            _pdfBodyCell('', isIngredient: true),
                            _pdfBodyCell('', isIngredient: true),
                          ],
                        ),
                      );
                      rows.addAll(
                        ingredientes.map<pw.TableRow>((ingrediente) {
                          final nombreIngrediente =
                              (ingrediente['nombre_ingrediente'] ??
                                      'Ingrediente')
                                  .toString();
                          final double cantidadBase =
                              (ingrediente['cantidad_necesaria'] ??
                                          ingrediente['cantidad_vendida'] ??
                                          0)
                                      is num
                                  ? (ingrediente['cantidad_necesaria'] ??
                                          ingrediente['cantidad_vendida'])
                                      .toDouble()
                                  : 0;
                          final unidad =
                              (ingrediente['unidad_medida'] ?? 'unid')
                                  .toString();
                          final double cantidadTotal =
                              (ingrediente['cantidad_vendida'] is num)
                                  ? (ingrediente['cantidad_vendida'] as num)
                                      .toDouble()
                                  : (cantidadBase * item.cantidad);
                          return pw.TableRow(
                            children: [
                              _pdfBodyCell(
                                '    $nombreIngrediente',
                                isIngredient: true,
                              ),
                              _pdfBodyCell(
                                '${cantidadTotal.toStringAsFixed(2)} $unidad',
                                isIngredient: true,
                              ),
                              _pdfBodyCell('', isIngredient: true),
                              _pdfBodyCell('', isIngredient: true),
                            ],
                          );
                        }),
                      );
                    }
                    return rows;
                  }),
                ],
              ),
              pw.SizedBox(height: 18),
              pw.Container(
                padding: const pw.EdgeInsets.all(12),
                decoration: pw.BoxDecoration(
                  color: PdfColor.fromHex('#F1F5F9'),
                  borderRadius: pw.BorderRadius.circular(12),
                  border: pw.Border.all(color: PdfColors.grey300, width: 1),
                ),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    if (order.versionMonetaria == 'producto-v1') ...[
                      for (final entry in TicketV1.totalesNativos(order).entries)
                        pw.Row(
                          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                          children: [
                            _pdfSummaryLabel('Total ${entry.key}', isBold: true),
                            _pdfSummaryValue(
                              '${entry.value.toMoneyString(2)} ${entry.key}',
                              isBold: true,
                            ),
                          ],
                        ),
                      pw.SizedBox(height: 4),
                      _pdfSummaryValue(
                        'Equiv. CUP: ${TicketV1.equivalenteCupOrden(order).toMoneyString(2)} CUP',
                        fontSize: 10,
                      ),
                    ] else ...[
                      pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                        children: [
                          _pdfSummaryLabel('Total sin descuento'),
                          _pdfSummaryValue(
                            MonedaVentaService.formatearPrecio(
                              originalTotal,
                              conSimbolo: true,
                            ),
                          ),
                        ],
                      ),
                      if (hasDiscount) ...[
                        pw.SizedBox(height: 4),
                        pw.Row(
                          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                          children: [
                            _pdfSummaryLabel(
                              discountLabel.isNotEmpty
                                  ? discountLabel
                                  : 'Descuento aplicado',
                            ),
                            _pdfSummaryValue(
                              '- ${MonedaVentaService.formatearPrecio(saved, conSimbolo: true)}',
                              color: PdfColor.fromHex('#DC2626'),
                            ),
                          ],
                        ),
                      ],
                      pw.Divider(
                        color: PdfColors.grey400,
                        height: 14,
                        thickness: 0.6,
                      ),
                      pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                        children: [
                          _pdfSummaryLabel(
                            'Total a pagar',
                            fontSize: 13,
                            isBold: true,
                          ),
                          _pdfSummaryValue(
                            MonedaVentaService.formatearPrecio(
                              finalTotal,
                              conSimbolo: true,
                            ),
                            fontSize: 14,
                            isBold: true,
                            color: PdfColor.fromHex('#0F172A'),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              pw.SizedBox(height: 16),
              pw.Text(
                '${ReceiptOptions(order, restaurantMode: StoreConfigService.modoRestauranteSync).thanksMessage}.',
                style: const pw.TextStyle(
                  fontSize: 11,
                  color: PdfColors.grey700,
                ),
              ),
            ],
      ),
    );
    return pdf;
  }

  static pw.Widget _pdfHeaderCell(String text) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(vertical: 6),
      child: pw.Text(
        text,
        style: pw.TextStyle(
          fontSize: 11,
          fontWeight: pw.FontWeight.bold,
          color: PdfColor.fromHex('#1F2937'),
        ),
      ),
    );
  }

  static pw.Widget _pdfBodyCell(
    String text, {
    bool isBold = false,
    bool isIngredient = false,
  }) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(vertical: 4),
      child: pw.Text(
        text.replaceAll('\u202F', ' '),
        style: pw.TextStyle(
          fontSize: isIngredient ? 9 : 10,
          fontWeight:
              isBold
                  ? pw.FontWeight.bold
                  : (isIngredient
                      ? pw.FontWeight.normal
                      : pw.FontWeight.normal),
          color:
              isIngredient
                  ? PdfColor.fromHex('#6B7280')
                  : PdfColor.fromHex('#334155'),
        ),
      ),
    );
  }

  static pw.Widget _pdfSummaryLabel(
    String text, {
    double fontSize = 12,
    bool isBold = false,
  }) {
    return pw.Text(
      text.replaceAll('\u202F', ' '),
      style: pw.TextStyle(
        fontSize: fontSize,
        fontWeight: isBold ? pw.FontWeight.bold : pw.FontWeight.normal,
        color: PdfColor.fromHex('#475569'),
      ),
    );
  }

  /// Carga ingredientes de múltiples productos elaborados en una sola consulta
  static Future<Map<int, List<Map<String, dynamic>>>> _loadIngredientsForProducts(
    List<OrderItem> items,
  ) async {
    return {
      for (final item in items)
        if (item.ingredientes != null)
          item.producto.id: item.ingredientes!
              .whereType<Map>()
              .map((ingredient) => Map<String, dynamic>.from(ingredient))
              .toList(),
    };
  }

  static pw.Widget _pdfSummaryValue(
    String text, {
    double fontSize = 12,
    bool isBold = false,
    PdfColor color = PdfColors.black,
  }) {
    return pw.Text(
      text.replaceAll('\u202F', ' '),
      style: pw.TextStyle(
        fontSize: fontSize,
        fontWeight: isBold ? pw.FontWeight.bold : pw.FontWeight.normal,
        color: color,
      ),
    );
  }

  static String _formatInvoiceDate(DateTime date) {
    final local = date.toLocal();
    final two = (int v) => v.toString().padLeft(2, '0');
    return '${two(local.day)}/${two(local.month)}/${local.year} ${two(local.hour)}:${two(local.minute)}';
  }

  Future<Uint8List?> _downloadImageBytes(String? url) async {
    if (url == null || url.isEmpty) return null;

    const objectPrefix =
        'https://vsieeihstajlrdvpuooh.supabase.co/storage/v1/object/public/images_back/';
    const renderPrefix =
        'https://vsieeihstajlrdvpuooh.supabase.co/storage/v1/render/image/public/images_back/';

    // Construir URL de render con dimensiones fijas para supabase
    final renderUrl =
        url.contains(objectPrefix)
            ? '${url.replaceFirst(objectPrefix, renderPrefix)}?width=500&height=600'
            : url;

    try {
      final response = await http.get(Uri.parse(renderUrl));
      if (response.statusCode == 200) {
        return response.bodyBytes;
      }
      return null;
    } catch (e) {
      print('⚠️ No se pudo descargar imagen de tienda: $e');
      return null;
    }
  }

  Widget _buildDetailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 14,
              color: Colors.black54,
              fontWeight: FontWeight.w500,
            ),
          ),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: const TextStyle(
                fontSize: 14,
                color: Colors.black87,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _onBottomNavTap(int index) {
    switch (index) {
      case 0: // Home → /mesas si modo restaurante, /categories si no
        NavigationHelper.goHome(context, removeStack: false);
        break;
      case 1: // Carrito: preorden, o la cuenta de mesa abierta en restaurante
        NavigationHelper.goCarrito(context);
        break;
      case 2: // Órdenes (current)
        break;
      case 3: // Configuración
        Navigator.pushNamed(context, '/settings');
        break;
    }
  }

  /// Verificar configuración de Impresión y mostrar diálogo si está habilitada
  Future<void> _checkAndShowPrintDialog(Order order) async {
    print(
      'DEBUG: Verificando configuración de Impresión para orden ${order.id}',
    );

    // Verificar si la Impresión está habilitada
    final isPrintEnabled = await _userPreferencesService.isPrintEnabled();
    print('DEBUG: Impresión habilitada: $isPrintEnabled');

    if (isPrintEnabled) {
      print('DEBUG: Impresión habilitada - Usando PrinterManager');
      print(' Plataforma detectada: ${PlatformUtils.isWeb ? "Web" : "Móvil"}');

      // Usar PrinterManager que decide automáticamente el tipo de Impresión
      Future.delayed(Duration(milliseconds: 500), () {
        _printOrderWithManager(order);
      });
    } else {
      print(
        'DEBUG: Impresión deshabilitada - No se muestra diálogo de Impresión',
      );
    }
  }

  /// Imprimir orden usando PrinterManager (detecta automáticamente la plataforma)
  Future<void> _printOrderWithManager(Order order) async {
    try {
      print(
        '🖨️ Iniciando impresión con PrinterManager para orden ${order.id}',
      );

      var printableOrder = order;
      if (order.operationId != null) {
        final payments = await _orderService.getSalePayments(order.operationId!);
        if (payments.isNotEmpty) {
          printableOrder = order.copyWith(pagos: payments);
        }
      }
      // Usar PrinterManager que maneja automáticamente web vs móvil
      final result = await _printerManager.printInvoice(context, printableOrder);

      if (result.success) {
        _showSuccessDialog('¡Factura Impresa!', result.message);
        print('✅ ${result.message} (${result.platform})');
      } else {
        _showErrorDialog('Error de Impresión', result.message);
        print('❌ ${result.message} (${result.platform})');
      }

      if (result.details != null) {
        print('ℹ️ Detalles: ${result.details}');
      }
    } catch (e) {
      _showErrorDialog('Error', 'Ocurrió un error durante la impresión: $e');
      print('❌ Error en _printOrderWithManager: $e');
    }
  }

  /// Mostrar diálogo de error
  void _showErrorDialog(String title, String message) {
    showDialog(
      context: context,
      builder:
          (context) => AlertDialog(
            title: Row(
              children: [
                Icon(Icons.error, color: Colors.red),
                SizedBox(width: 8),
                Text(title),
              ],
            ),
            content: Text(message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('OK'),
              ),
            ],
          ),
    );
  }

  /// Mostrar diálogo de éxito
  void _showSuccessDialog(String title, String message) {
    showDialog(
      context: context,
      builder:
          (context) => AlertDialog(
            title: Row(
              children: [
                Icon(Icons.check_circle, color: Colors.green),
                SizedBox(width: 8),
                Text(title),
              ],
            ),
            content: Text(message),
            actions: [
              ElevatedButton(
                onPressed: () => Navigator.pop(context),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.green,
                  foregroundColor: Colors.white,
                ),
                child: const Text('¡Genial!'),
              ),
            ],
          ),
    );
  }

  /// Imprimir orden individual (usa PrinterManager para detectar plataforma)
  Future<void> _printOrder(Order order) async {
    // Usar el mismo método unificado para impresión manual
    await _printOrderWithManager(order);
  }

  /// Imprimir todas las órdenes en una sola impresión (solo ticket cliente)
  Future<void> _printAllOrders() async {
    if (_isPrintingAllOrders) return;

    final isPrintEnabled = await _userPreferencesService.isPrintEnabled();
    if (!isPrintEnabled) {
      _showErrorDialog(
        'Impresión deshabilitada',
        'Habilita la impresión en Configuración para usar esta opción.',
      );
      return;
    }

    final ordersToPrint =
        _orderService.orders
            .where((order) => _canPrintOrder(order))
            .where((order) => order.items.isNotEmpty)
            .toList();

    if (ordersToPrint.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No hay órdenes disponibles para imprimir.'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    setState(() {
      _isPrintingAllOrders = true;
    });

    try {
      final printableOrders = <Order>[];
      for (final order in ordersToPrint) {
        if (order.operationId != null) {
          final payments =
              await _orderService.getSalePayments(order.operationId!);
          printableOrders.add(
            payments.isEmpty ? order : order.copyWith(pagos: payments),
          );
        } else {
          printableOrders.add(order);
        }
      }
      final result = await _printerManager.printCustomerReceiptsBatch(
        context,
        printableOrders,
      );

      if (result.success) {
        _showSuccessDialog('¡Impresión lista!', result.message);
        print('✅ ${result.message} (${result.platform})');
      } else {
        _showErrorDialog('Error de Impresión', result.message);
        print('❌ ${result.message} (${result.platform})');
      }

      if (result.details != null) {
        print('ℹ️ Detalles: ${result.details}');
      }
    } catch (e) {
      _showErrorDialog('Error', 'Ocurrió un error durante la impresión: $e');
      print('❌ Error en _printAllOrders: $e');
    } finally {
      if (mounted) {
        setState(() {
          _isPrintingAllOrders = false;
        });
      }
    }
  }

  // Personalizar nombres de métodos de pago para el desglose
  String _getCustomPaymentMethodName(Map<String, dynamic> payment) {
    final mediopagoId =
        payment['medio_pago_id'] ??
        payment['id_medio_pago'] ??
        payment['tipo_pago'];
    final esEfectivo =
        (payment['medio_pago_es_efectivo'] ?? payment['es_efectivo']) == true;
    final esDigital =
        (payment['medio_pago_es_digital'] ?? payment['es_digital']) == true;

    if (mediopagoId == 1 || esEfectivo) {
      return 'Dinero en efectivo';
    } else if (esDigital) {
      return 'Pago digital';
    } else {
      return 'Transferencia';
    }
  }

  // Convertir string a OrderStatus
  OrderStatus? _stringToOrderStatus(String statusString) {
    switch (statusString.toLowerCase()) {
      case 'borrador':
        return OrderStatus.borrador;
      case 'enviada':
        return OrderStatus.enviada;
      case 'pagoconfirmado':
      case 'pago_confirmado':
        return OrderStatus.pagoConfirmado;
      case 'completada':
        return OrderStatus.completada;
      case 'cancelada':
        return OrderStatus.cancelada;
      case 'devuelta':
        return OrderStatus.devuelta;
      case 'pendientedesincronizacion':
      case 'pendiente_de_sincronizacion':
        return OrderStatus.pendienteDeSincronizacion;
      default:
        print('⚠️ Estado no reconocido: $statusString');
        return null;
    }
  }

  /// Aplicar cambios de estado pendientes que no se han sincronizado
  Future<bool> _applyPendingStatusChanges() async {
    try {
      final pendingOperations =
          await _userPreferencesService.getPendingOperations();

      if (pendingOperations.isEmpty) {
        print('ℹ️ No hay operaciones pendientes de cambio de estado');
        return false;
      }

      print(
        '🔄 Aplicando ${pendingOperations.length} operaciones pendientes...',
      );
      bool hasChanges = false;

      for (final operation in pendingOperations) {
        if (operation['type'] == 'order_status_change') {
          final orderId = operation['order_id'] as String;
          final newStatusString = operation['new_status'] as String;
          final newStatus = _stringToOrderStatus(newStatusString);

          if (newStatus != null) {
            final applied = _orderService.applyLocalOrderStatus(
              orderId,
              newStatus,
            );
            if (applied) {
              hasChanges = true;
              print(
                '🔄 Operación pendiente aplicada: $orderId -> $newStatusString',
              );
            } else if (_orderService.getOrderById(orderId) == null) {
              print(
                '⚠️ Orden no encontrada para operación pendiente: $orderId',
              );
            }
          }
        }
      }

      if (hasChanges) {
        print('✅ Se aplicaron cambios de estado - UI será actualizada');
      }

      return hasChanges;
    } catch (e) {
      print('❌ Error aplicando cambios de estado pendientes: $e');
      return false;
    }
  }

  // ============================================================
  // EDICIÓN DE ÓRDENES PENDIENTES
  // ============================================================

  void _showEditPendingOrderSheet(
    Order order, {
    BuildContext? sheetContext,
    Future<void> Function()? onOrderUpdated,
  }) {
    if (_isOfflineMode || order.isOfflineOrder || order.operationId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Para editar esta orden necesitas conexión y que esté sincronizada.'),
        ),
      );
      return;
    }
    showModalBottomSheet(
      context: sheetContext ?? context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: Colors.transparent,
      builder:
          (ctx) => _EditPendingOrderSheet(
            order: order,
            orderService: _orderService,
            userPreferencesService: _userPreferencesService,
            onOrderUpdated: onOrderUpdated ?? _loadOrdersFromSupabase,
            isOfflineMode: _isOfflineMode,
            showSkuEnabled: _isShowSkuEnabled,
            usdRate: _orderFallbackRate(order),
            defaultOrderItems: _defaultOrderItems,
            pendingOrders:
                _orderService.orders
                    .where((o) => o.status == OrderStatus.enviada)
                    .toList(),
          ),
    );
  }

  void _showMasterPasswordDialog(
    Order order,
    OrderStatus newStatus,
    String title,
    String message,
    Color color, {
    BuildContext? detailContext,
  }) {
    final TextEditingController passwordController = TextEditingController();
    bool obscurePassword = true;

    showDialog(
      context: context,
      builder:
          (context) => StatefulBuilder(
            builder:
                (context, setDialogState) => AlertDialog(
                  title: Row(
                    children: [
                      Icon(Icons.vpn_key, color: Colors.orange, size: 28),
                      const SizedBox(width: 12),
                      const Text(
                        'Contraseña Maestra',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  content: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Ingresa la contraseña maestra para cancelar esta orden.',
                        style: TextStyle(fontSize: 16),
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        controller: passwordController,
                        obscureText: obscurePassword,
                        decoration: InputDecoration(
                          labelText: 'Contraseña Maestra',
                          prefixIcon: const Icon(Icons.lock),
                          suffixIcon: IconButton(
                            icon: Icon(
                              obscurePassword
                                  ? Icons.visibility
                                  : Icons.visibility_off,
                            ),
                            onPressed: () {
                              setDialogState(() {
                                obscurePassword = !obscurePassword;
                              });
                            },
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    ],
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Cancelar'),
                    ),
                    ElevatedButton(
                      onPressed: () async {
                        final enteredPassword = passwordController.text.trim();
                        if (enteredPassword.isEmpty) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Por favor ingresa la contraseña'),
                              backgroundColor: Colors.orange,
                            ),
                          );
                          return;
                        }

                        // Verificar la contraseña
                        try {
                          final storeConfig =
                              await _userPreferencesService.getStoreConfig();
                          final storedPassword =
                              storeConfig?['master_password'];

                          if (storedPassword == null) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'No hay contraseña maestra configurada',
                                ),
                                backgroundColor: Colors.red,
                              ),
                            );
                            return;
                          }

                          // Encriptar la contraseña ingresada para compararla
                          final bytes = utf8.encode(enteredPassword);
                          final digest = sha256.convert(bytes);
                          final encryptedEnteredPassword = digest.toString();

                          if (encryptedEnteredPassword == storedPassword) {
                            // Contraseña correcta - proceder con la cancelación
                            Navigator.pop(
                              context,
                            ); // Cerrar diálogo de contraseña
                            if (detailContext != null)
                              Navigator.pop(
                                detailContext,
                              ); // Cerrar pantalla de detalles
                            _updateOrderStatus(order, newStatus);
                          } else {
                            // Contraseña incorrecta
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Contraseña incorrecta'),
                                backgroundColor: Colors.red,
                              ),
                            );
                          }
                        } catch (e) {
                          print('❌ Error al verificar contraseña maestra: $e');
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                'Error al verificar contraseña: $e',
                              ),
                              backgroundColor: Colors.red,
                            ),
                          );
                        }
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: color,
                        foregroundColor: Colors.white,
                      ),
                      child: const Text('Confirmar'),
                    ),
                  ],
                ),
          ),
    );
  }
}

// ================================================================
// _EditPendingOrderSheet
// Bottom-sheet para editar productos de una orden Pendiente.
// ================================================================

class _EditPendingOrderSheet extends StatefulWidget {
  final Order order;
  final OrderService orderService;
  final UserPreferencesService userPreferencesService;
  final Future<void> Function() onOrderUpdated;
  final bool isOfflineMode;
  final List<Order> pendingOrders;
  final bool showSkuEnabled;
  final double usdRate;
  final List<Map<String, dynamic>> defaultOrderItems;

  const _EditPendingOrderSheet({
    required this.order,
    required this.orderService,
    required this.userPreferencesService,
    required this.onOrderUpdated,
    required this.isOfflineMode,
    required this.pendingOrders,
    this.showSkuEnabled = false,
    this.usdRate = 0.0,
    this.defaultOrderItems = const [],
  });

  @override
  State<_EditPendingOrderSheet> createState() => _EditPendingOrderSheetState();
}

class _EditPendingOrderSheetState extends State<_EditPendingOrderSheet> {
  // ── estado local (nada se envía a Supabase hasta presionar "Listo") ──

  // Copia trabajada de los items (local hasta presionar "Guardar cambios")
  late List<OrderItem> _items;
  final Map<int, String> _productPhotos = {};
  double _total = 0;
  late List<Map<String, dynamic>> _pagosVenta;

  // Registro de cambios pendientes de commit
  // Cada entrada describe UNA operación a ejecutar en orden:
  //   { 'op': 'update', 'id_extraccion': int, 'nueva_cantidad': double }
  //   { 'op': 'remove', 'id_extraccion': int }
  //   { 'op': 'add',    'payload': Map, 'item': OrderItem }
  final List<Map<String, dynamic>> _pendingOps = [];

  bool _isSaving = false; // cargando mientras se commitean cambios
  String? _errorMessage;
  bool _hasPendingChanges = false;

  // Flujo "añadir producto"
  bool _showAddProduct = false;
  final _categoryService = CategoryService();
  final _productService = ProductService();
  List<Category> _categories = [];
  bool _loadingCategories = false;
  Category? _selectedCategory;
  Map<String, List<Product>> _productsBySubcat = {};
  bool _loadingProducts = false;
  Product? _selectedProduct;
  List<Map<String, dynamic>> _inventoryOptions = [];
  bool _loadingDetail = false;
  Map<String, dynamic>? _selectedInventory;
  double _addQuantity = 1;
  String _addCurrency = 'CUP';
  double _currentAddUsdRate = 0;
  Map<String, dynamic>? _editRequest;
  List<String> _allowedCurrencies = [];
  List<PaymentMethod> _availablePaymentMethods = [];
  bool _loadingEditContext = true;
  int _detailRequest = 0;
  bool get _isV1 => _activeOrder.versionMonetaria == ProductCurrencySeleccion.version;

  // Búsqueda de productos por texto
  final TextEditingController _productSearchController =
      TextEditingController();
  List<Product> _searchResults = [];
  bool _isSearching = false;
  bool _showSearchResults = false;

  // Búsqueda de órdenes pendientes
  final TextEditingController _orderSearchController = TextEditingController();
  bool _showOrderSearch = false;
  String _orderSearchQuery = '';

  // Orden activa (puede cambiar si el usuario busca y selecciona otra)
  late Order _activeOrder;

  // Método de pago heredado de la orden (no se pide al añadir producto)
  PaymentMethod? _selectedPaymentMethod;

  // Promociones para el producto seleccionado
  Map<String, dynamic>? _globalPromotion;
  List<Map<String, dynamic>>? _productPromotions;
  final _promotionService = PromotionService();

  /// Método de pago dominante de la orden (ítems o desglose de pagos).
  PaymentMethod _paymentMethodFromOrder(List<PaymentMethod> available) {
    for (final item in _items) {
      final pm = item.paymentMethod;
      if (pm != null) {
        final match = available.where((m) => m.id == pm.id);
        return match.isNotEmpty ? match.first : pm;
      }
    }

    for (final op in _pendingOps) {
      if (op['op'] != 'add') continue;
      final raw = (op['payload'] as Map?)?['id_medio_pago'];
      final id = raw is int ? raw : int.tryParse('$raw');
      if (id == null) continue;
      final match = available.where((m) => m.id == id);
      if (match.isNotEmpty) return match.first;
      return PaymentMethod(
        id: id,
        denominacion: 'Método #$id',
        esEfectivo: id == 1 || id == 999,
        esDigital: false,
        esActivo: true,
      );
    }

    final pagos = _activeOrder.pagos;
    if (pagos != null && pagos.isNotEmpty) {
      int? bestId;
      double bestMonto = -1;
      String? bestName;
      for (final raw in pagos) {
        if (raw is! Map) continue;
        final p = Map<String, dynamic>.from(raw);
        final idRaw = p['id_medio_pago'] ?? p['medio_pago_id'];
        final id = idRaw is int ? idRaw : int.tryParse('$idRaw');
        if (id == null) continue;
        final monto =
            (p['monto'] as num?)?.toDouble() ??
            (p['total'] as num?)?.toDouble() ??
            0;
        if (monto >= bestMonto) {
          bestMonto = monto;
          bestId = id;
          bestName =
              (p['medio_pago_denominacion'] ??
                      p['medio_pago_nombre'] ??
                      p['denominacion'] ??
                      p['metodo_pago'] ??
                      p['medio_pago'])
                  ?.toString();
        }
      }
      if (bestId != null) {
        final match = available.where((m) => m.id == bestId);
        if (match.isNotEmpty) return match.first;
        return PaymentMethod(
          id: bestId,
          denominacion:
              bestName?.isNotEmpty == true ? bestName! : 'Método #$bestId',
          esEfectivo: bestId == 1 || bestId == 999,
          esDigital: false,
          esActivo: true,
        );
      }
    }

    if (available.isNotEmpty) {
      final efectivo = available.where((m) => m.esEfectivo);
      return efectivo.isNotEmpty ? efectivo.first : available.first;
    }

    return PaymentMethod(
      id: 1,
      denominacion: 'Efectivo',
      esEfectivo: true,
      esDigital: false,
      esActivo: true,
    );
  }

  @override
  void initState() {
    super.initState();
    _activeOrder = widget.order;
    _items = List.from(widget.order.items);
    _pagosVenta =
        PriceUtils.normalizePayments(widget.order.pagos)
            .where((pago) => pago['origen'] != 'linea')
            .map((pago) => Map<String, dynamic>.from(pago))
            .toList();
    _mergeGhostDefaultItems();
    _recalcTotal();
    _cargarPagosGuardados();
    _loadItemPhotos();
    _loadEditContext();
  }

  Future<void> _cargarPagosGuardados() async {
    if (_pagosVenta.isNotEmpty) return;
    final guardados = UserPreferencesService.pagosDeMapa(
      await widget.userPreferencesService.mapaPagosVenta(),
      orderId: widget.order.id,
      operationId: widget.order.operationId,
      clientUuid: widget.order.clientUuid,
    );
    if (!mounted || _pagosVenta.isNotEmpty) return;
    if (guardados.isNotEmpty) {
      setState(() => _pagosVenta = guardados);
      return;
    }
    final op = widget.order.operationId;
    if (op == null) return;
    final server = await widget.orderService.getSalePayments(op);
    if (!mounted || server.isEmpty || _pagosVenta.isNotEmpty) return;
    setState(
      () => _pagosVenta =
          server.where((pago) => pago['origen'] != 'linea').toList(),
    );
  }

  Future<void> _guardarPagosVenta() {
    return widget.userPreferencesService.guardarPagosVenta(
      orderId: widget.order.id,
      operationId: widget.order.operationId,
      clientUuid: widget.order.clientUuid,
      payments: _pagosVenta,
    );
  }

  Future<void> _editarPagosVenta() async {
    final loaded = await PaymentMethodService.getPaymentMethodsWithCache(
      isOfflineModeEnabled: widget.isOfflineMode,
    );
    final methods =
        loaded.where((method) => method.esActivo && !method.esPagoPendiente).toList();
    if (methods.isEmpty || !mounted) {
      _setError('No se pueden editar los pagos. Sincroniza los medios de la tienda.');
      return;
    }
    final rates = <String, double>{'CUP': 1};
    if (_isV1) {
      rates.addAll(TicketV1.tasasSnapshot(_items));
    } else if (widget.usdRate > 0) {
      rates['USD'] = widget.usdRate;
    }
    final iniciales =
        _pagosVenta.isNotEmpty || !_isV1
            ? _pagosVenta
            : TicketV1.pagosDesdeLineas(_items);
    final result = await showModalBottomSheet<List<Map<String, dynamic>>>(
      context: context,
      isScrollControlled: true,
      builder:
          (context) => SafeArea(
            child: CheckoutPaymentLinesEditor(
              initialPayments: iniciales,
              methods: methods,
              rates: rates,
              totalCup: _total,
              onSave: (lines) => Navigator.pop(context, lines),
            ),
          ),
    );
    if (result == null || !mounted) return;
    setState(() {
      _pagosVenta = result;
      _hasPendingChanges = true;
    });
  }

  Widget _buildPagoVentaCard() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Material(
        color: const Color(0xFFF0F9FF),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Pago de la venta',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  TextButton(
                    onPressed: _isSaving ? null : _editarPagosVenta,
                    child: const Text('Editar'),
                  ),
                ],
              ),
              if (_pagosVenta.isEmpty)
                const Text(
                  'Sin pago guardado. Es independiente de cada producto.',
                  style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                )
              else
                for (final pago in _pagosVenta)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Text(
                      '${pago['denominacion'] ?? 'Pago'}: ${PriceUtils.formatPaymentAmount(pago)}',
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _loadEditContext() async {
    if (!_isV1) {
      setState(() {
        _allowedCurrencies = ['CUP'];
        _loadingEditContext = false;
      });
      return;
    }
    final operationId = _activeOrder.operationId;
    final result = await widget.orderService.editPendingOrderV1({
      'accion': 'contexto',
      'version_monetaria': ProductCurrencySeleccion.version,
      'id_operacion': '$operationId',
    });
    if (!mounted || _activeOrder.operationId != operationId) return;
    final currencies = result['monedas_habilitadas'];
    final valid =
        result['success'] == true &&
        currencies is List &&
        currencies.isNotEmpty &&
        currencies.every((c) => c == 'CUP' || c == 'USD');
    setState(() {
      _loadingEditContext = false;
      _allowedCurrencies = valid ? List<String>.from(currencies) : [];
      if (valid) {
        _addCurrency = _allowedCurrencies.first;
      } else {
        _errorMessage =
            result['error']?.toString() ?? 'No se pudo verificar la política original de la orden.';
      }
    });
  }

  Future<void> _loadItemPhotos() async {
    final photos = await widget.orderService.loadOrderProductPhotos(
      _items.map((item) => item.producto.id),
      preferences: widget.userPreferencesService,
    );
    if (mounted) setState(() => _productPhotos.addAll(photos));
  }

  /// Agrega al listado local los productos por defecto que NO están en la orden
  /// (o que tienen cantidad 0), como ítems "fantasma" con id ITEM-DEFAULT-*.
  void _mergeGhostDefaultItems() {
    for (final entry in widget.defaultOrderItems) {
      try {
        final product = Product.fromJson(
          entry['product'] as Map<String, dynamic>,
        );
        final defaultCantidad = (entry['cantidad'] as num).toDouble();
        final alreadyInOrder = _items.any(
          (i) => i.producto.id == product.id && i.cantidad > 0,
        );
        if (!alreadyInOrder) {
          _items.add(
            OrderItem(
              id: 'ITEM-DEFAULT-${product.id}',
              producto: product,
              cantidad: defaultCantidad,
              precioUnitario: product.precio,
              precioBase: product.precio,
              ubicacionAlmacen: 'Por defecto',
            ),
          );
        }
      } catch (_) {}
    }
  }

  bool _isGhostItem(OrderItem item) => item.id.startsWith('ITEM-DEFAULT-');

  @override
  void dispose() {
    _productSearchController.dispose();
    _orderSearchController.dispose();
    super.dispose();
  }

  void _recalcTotal() {
    _total =
        _isV1
            ? PendingOrderEditV1.equivalenteCup(_items)
            : _items
                .where((item) => !_isGhostItem(item))
                .fold(0.0, (sum, item) => sum + item.subtotal);
    _editRequest = null;
  }

  String? _nativePrice(Map<String, dynamic> inv) => DetalleMoneda.precioConfigurado(
    moneda: _addCurrency,
    precioCup: (inv['precio_venta'] as num?)?.toDouble() ?? 0,
    precioUsd: (inv['_precio_usd'] as num?)?.toDouble(),
    origenUsd: inv['_origen_usd'] as String?,
    factor: 1,
    esVariante: (inv['id_variante'] as num? ?? 0) > 0,
  );

  String _nativePriceLabel(Map<String, dynamic> inv, {double quantity = 1}) {
    final price = _nativePrice(inv);
    return price == null
        ? 'Sin precio en $_addCurrency'
        : '${(double.parse(price) * quantity).toMoneyString(2)} $_addCurrency';
  }

  // ── helpers ──────────────────────────────────────────────────

  int? _extractionId(OrderItem item) {
    final raw = item.inventoryData?['id_extraccion'];
    if (raw == null) return null;
    if (raw is int) return raw;
    return int.tryParse(raw.toString());
  }

  // ── operaciones locales (sin tocar Supabase) ──────────────────

  void _updateQtyLocal(OrderItem item, double delta) {
    _setQtyLocal(item, item.cantidad + delta);
  }

  void _setQtyLocal(OrderItem item, double newQty) {
    // Ghost items cannot be qty-edited directly — user must go through catalog
    if (_isGhostItem(item)) return;
    if (!newQty.isFinite) {
      _setError('La cantidad no es válida.');
      return;
    }
    if (newQty <= 0) {
      _removeItemLocal(item);
      return;
    }
    setState(() {
      final idx = _items.indexWhere((i) => i.id == item.id);
      if (idx == -1) return;
      _items[idx] = _items[idx].copyWith(cantidad: newQty);
      _recalcTotal();
      _errorMessage = null;
      _hasPendingChanges = true;

      // Registrar / actualizar en _pendingOps
      final extrId = _extractionId(item);
      if (extrId != null) {
        // Si ya hay una op 'update' para este extraccion, reemplazarla
        final opIdx = _pendingOps.indexWhere(
          (o) => o['op'] == 'update' && o['id_extraccion'] == extrId,
        );
        if (opIdx != -1) {
          _pendingOps[opIdx]['nueva_cantidad'] = newQty;
        } else {
          _pendingOps.add({
            'op': 'update',
            'id_extraccion': extrId,
            'nueva_cantidad': newQty,
          });
        }
      } else {
        // Item nuevo aún no guardado: mantener sincronizada la operación 'add'
        final opIdx = _pendingOps.indexWhere(
          (o) => o['op'] == 'add' && o['item_id'] == item.id,
        );
        if (opIdx != -1) {
          _pendingOps[opIdx]['payload']['cantidad'] = newQty;
        }
      }
    });
  }

  void _setAddQuantity(double quantity) {
    if (quantity <= 0) return;
    setState(() => _addQuantity = quantity.clamp(0.01, 9999).toDouble());
  }

  void _removeItemLocal(OrderItem item) {
    // Ghost items: just remove from local list, no pending op needed
    if (_isGhostItem(item)) {
      setState(() => _items.removeWhere((i) => i.id == item.id));
      return;
    }
    setState(() {
      // Quitar cualquier op previa para este item
      final extrId = _extractionId(item);
      if (extrId != null) {
        _pendingOps.removeWhere(
          (o) =>
              (o['op'] == 'update' || o['op'] == 'remove') &&
              o['id_extraccion'] == extrId,
        );
        // Si el item existía antes (tiene id_extraccion real), agregar 'remove'
        // Solo si el id_extraccion no era de un item recién añadido localmente
        final isNew = item.id.startsWith('ITEM-NEW-');
        if (!isNew) {
          _pendingOps.add({'op': 'remove', 'id_extraccion': extrId});
        }
      } else {
        // Item nuevo sin extraccion (nunca commitado): solo quitar de la lista
        _pendingOps.removeWhere(
          (o) => o['op'] == 'add' && o['item_id'] == item.id,
        );
      }
      _items.removeWhere((i) => i.id == item.id);
      _recalcTotal();
      _errorMessage = null;
      _hasPendingChanges = true;
    });
  }

  void _addItemLocal({
    required Product product,
    required Map<String, dynamic> inv,
    required double cantidad,
    required int paymentMethodId,
    double? precioFinal,
    double? precioBase,
    ProductCurrencySeleccion? seleccion,
  }) {
    final variantId = inv['_variant_id'] as int?;
    final variantNombre = inv['_variant_nombre'] as String?;
    final hasVariant = variantId != null;
    // precioFinal = precio ya calculado con promoción+método de pago
    // Si no se pasó, usar precio_venta del inventario (sin promo, flujo legacy)
    final baseFromInv =
        (inv['precio_venta'] as num? ?? product.precio).toDouble();
    final precio = precioFinal ?? baseFromInv;

    setState(() {
      // Quitar ghost antes de buscar duplicados: los ghosts no tienen
      // inventoryData y con ids null (servicios) coincidían por error,
      // dejando un índice stale tras el removeWhere.
      _items.removeWhere((i) => _isGhostItem(i) && i.producto.id == product.id);

      final existIdx = _items.indexWhere((i) {
        if (seleccion != null || _isGhostItem(i)) return false;
        final sameProduct = i.producto.id == product.id;
        final sameVariant =
            (i.inventoryData?['id_variante'] ?? i.variante?.id) ==
            (inv['id_variante']);
        final sameUbicacion =
            (i.inventoryData?['id_ubicacion']) == (inv['id_ubicacion']);
        return sameProduct && sameVariant && sameUbicacion;
      });

      if (existIdx != -1) {
        // Producto ya existe → sumar cantidad localmente
        final existing = _items[existIdx];
        final newQty =
            existing.cantidad > 0 ? existing.cantidad + cantidad : cantidad;
        _items[existIdx] = existing.copyWith(cantidad: newQty);

        // Actualizar / agregar op
        final extrId = _extractionId(existing);
        if (extrId != null) {
          // Item ya estaba en la orden original → update
          final opIdx = _pendingOps.indexWhere(
            (o) => o['op'] == 'update' && o['id_extraccion'] == extrId,
          );
          if (opIdx != -1) {
            _pendingOps[opIdx]['nueva_cantidad'] = newQty;
          } else {
            _pendingOps.add({
              'op': 'update',
              'id_extraccion': extrId,
              'nueva_cantidad': newQty,
            });
          }
        } else {
          // Item nuevo que todavía no se commitó → actualizar su op 'add'
          final opIdx = _pendingOps.indexWhere(
            (o) => o['op'] == 'add' && o['item_id'] == existing.id,
          );
          if (opIdx != -1) {
            _pendingOps[opIdx]['payload']['cantidad'] = newQty;
          }
        }
      } else {
        // Producto nuevo en la lista local
        final tempId = 'ITEM-NEW-${DateTime.now().millisecondsSinceEpoch}';
        final newItem = OrderItem(
          id: tempId,
          producto: product,
          variante:
              hasVariant
                  ? ProductVariant(
                    id: variantId,
                    nombre: variantNombre ?? '',
                    precio: precio,
                    cantidad: cantidad,
                  )
                  : null,
          cantidad: cantidad,
          precioUnitario: precio,
          seleccion: seleccion,
          paymentMethod: _selectedPaymentMethod,
          ubicacionAlmacen:
              '${inv['almacen_nombre'] ?? ''} - ${inv['ubicacion_nombre'] ?? ''}'
                  .trim(),
          inventoryData: {
            'id_extraccion': null, // se llenará tras commit
            'id_variante': inv['id_variante'],
            'id_opcion_variante': inv['id_opcion_variante'],
            'id_ubicacion': inv['id_ubicacion'],
            'id_presentacion': inv['id_presentacion'],
            'sku_producto': inv['sku_producto'],
            'sku_ubicacion': inv['sku_ubicacion'],
          },
        );
        _items.add(newItem);
        _pendingOps.add({
          'op': 'add',
          'item_id': tempId,
          'payload': {
            'id_producto': product.id,
            'id_variante': inv['id_variante'],
            'id_opcion_variante': inv['id_opcion_variante'],
            'id_ubicacion': inv['id_ubicacion'],
            'id_presentacion': inv['id_presentacion'],
            'cantidad': cantidad,
            'precio_unitario': precio,
            // precio_real = precio base sin promo (para auditoría)
            'precio_real': precioBase ?? baseFromInv,
            'sku_producto': inv['sku_producto'] ?? product.id.toString(),
            'sku_ubicacion': inv['sku_ubicacion'],
            'id_medio_pago': paymentMethodId,
          },
        });
      }

      _recalcTotal();
      _errorMessage = null;
      _hasPendingChanges = true;
      _showAddProduct = false;
      _selectedProduct = null;
      _selectedCategory = null;
    });
  }

  void _setError(String msg) => setState(() => _errorMessage = msg);

  // ── cancelar (descartar cambios locales) ─────────────────────

  Future<void> _cancel() async {
    if (_isSaving) return;
    if (_hasPendingChanges) {
      final confirm = await showDialog<bool>(
        context: context,
        builder:
            (ctx) => AlertDialog(
              title: const Text('Descartar cambios'),
              content: const Text(
                '¿Seguro que quieres cancelar? Se perderán todos los cambios que hiciste.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Seguir editando'),
                ),
                ElevatedButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.red,
                    foregroundColor: Colors.white,
                  ),
                  child: const Text('Descartar'),
                ),
              ],
            ),
      );
      if (confirm != true || !mounted) return;
    }
    Navigator.pop(context);
  }

  // ── confirmar: aplicar todos los cambios a Supabase ──────────

  Future<void> _commit() async {
    // Asegurar que el campo de cantidad en edición se confirme antes de guardar
    FocusScope.of(context).unfocus();
    await Future<void>.delayed(Duration.zero);
    if (!mounted) return;

    if (!_hasPendingChanges) {
      Navigator.pop(context);
      return;
    }

    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    try {
      await _guardarPagosVenta();
      widget.orderService.recordarPagos(widget.order, _pagosVenta);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _errorMessage = 'No se pudo guardar el pago de la venta: $error';
      });
      return;
    }

    if (_pendingOps.isEmpty) {
      await widget.onOrderUpdated();
      if (!mounted) return;
      Navigator.pop(context, true);
      return;
    }
    if (_activeOrder.operationId == null) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _errorMessage = 'La orden no tiene ID de operación.';
      });
      return;
    }

    Map<String, dynamic> result;
    try {
      if (_isV1) {
        _editRequest ??= PendingOrderEditV1.solicitud(
          order: _activeOrder,
          items: _items,
          operations: _pendingOps,
          clientUuid: UuidGenerator.v4(),
        );
        result = await widget.orderService.editPendingOrderV1(_editRequest!);
      } else {
        result = await widget.orderService.editPendingOrderV2(
          operationId: _activeOrder.operationId!,
          operations: _pendingOps,
        );
      }
    } catch (error) {
      result = {'success': false, 'error': error.toString()};
    }

    if (!mounted) return;

    if (result['success'] != true) {
      setState(() {
        _isSaving = false;
        _errorMessage = result['error']?.toString() ?? 'Error desconocido';
      });
      return;
    }

    setState(() => _hasPendingChanges = false);
    final balance = result['pendiente_cobro'];
    if (balance is List && balance.isNotEmpty) {
      await showDialog<void>(
        context: context,
        builder:
            (ctx) => AlertDialog(
              title: const Text('Cambios guardados'),
              content: Text(
                'Los cobros realizados no se modificaron. Queda pendiente de cobro:\n\n${balance.map((b) => '${b['monto']} ${b['moneda']}').join('\n')}',
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Entendido')),
              ],
            ),
      );
    }
    await widget.onOrderUpdated();
    if (!mounted) return;
    Navigator.pop(context);
  }

  // ── FLUJO AÑADIR PRODUCTO ────────────────────────────────────

  Future<void> _startAddProduct() async {
    if (_loadingEditContext || _allowedCurrencies.isEmpty) {
      _setError('No se pudo verificar la política original. Reabre la edición para reintentar.');
      return;
    }
    setState(() {
      _showAddProduct = true;
      _selectedCategory = null;
      _productsBySubcat = {};
      _selectedProduct = null;
      _inventoryOptions = [];
      _selectedInventory = null;
      _addQuantity = 1;
      _addCurrency = _allowedCurrencies.first;
      _currentAddUsdRate = 0;
      _availablePaymentMethods = [];
      _selectedPaymentMethod = null;
      _globalPromotion = null;
      _productPromotions = null;
      _loadingCategories = true;
      _productSearchController.clear();
      _searchResults = [];
      _showSearchResults = false;
      _isSearching = false;
    });

    // Categorías + métodos (solo para resolver el de la orden; no se muestra selector)
    final futures = await Future.wait([
      _categoryService.getCategories().catchError((_) => <Category>[]),
      PaymentMethodService.getPaymentMethodsWithCache(
        isOfflineModeEnabled: widget.isOfflineMode,
      ).catchError((_) => <PaymentMethod>[]),
    ]);

    if (mounted) {
      setState(() {
        _categories = futures[0] as List<Category>;
        final online = futures[1] as List<PaymentMethod>;
        // Solo métodos activos de BD/cache. Sin inyección de pseudo-métodos.
        _availablePaymentMethods = online.where((m) => m.esActivo && !m.esPagoPendiente).toList();
        if (!_isV1) {
          _selectedPaymentMethod = _paymentMethodFromOrder(online);
        } else if (_availablePaymentMethods.isNotEmpty) {
          final inherited = _paymentMethodFromOrder(_availablePaymentMethods);
          _selectedPaymentMethod = _availablePaymentMethods.firstWhere(
            (m) => m.id == inherited.id,
            orElse: () => DetalleMoneda.medioReal(_availablePaymentMethods)!,
          );
        }
        _loadingCategories = false;
      });
    }
  }

  Future<void> _selectCategory(Category cat) async {
    setState(() {
      _selectedCategory = cat;
      _loadingProducts = true;
      _productsBySubcat = {};
      _selectedProduct = null;
      _inventoryOptions = [];
      _selectedInventory = null;
    });
    try {
      final useLocal =
          widget.isOfflineMode ||
          await widget.userPreferencesService.shouldUseLocalData();
      final prods = await _productService.getProductsByCategory(
        cat.id,
        forceLocal: useLocal,
      );
      if (mounted) {
        setState(() {
          _productsBySubcat = prods;
          _loadingProducts = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loadingProducts = false;
          _errorMessage = 'Error al cargar productos: $e';
        });
      }
    }
  }

  void _switchToOrder(Order order) {
    if (order.versionMonetaria != _activeOrder.versionMonetaria) return;
    if (_hasPendingChanges) {
      showDialog<bool>(
        context: context,
        builder:
            (ctx) => AlertDialog(
              title: const Text('Cambiar de orden'),
              content: const Text(
                'Tienes cambios sin guardar. ¿Descartar cambios y cambiar de orden?',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Cancelar'),
                ),
                ElevatedButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.orange,
                    foregroundColor: Colors.white,
                  ),
                  child: const Text('Descartar y cambiar'),
                ),
              ],
            ),
      ).then((confirmed) {
        if (confirmed == true && mounted) {
          _applyOrderSwitch(order);
        }
      });
    } else {
      _applyOrderSwitch(order);
    }
  }

  void _applyOrderSwitch(Order order) {
    setState(() {
      _activeOrder = order;
      _items = List.from(order.items);
      _pendingOps.clear();
      _hasPendingChanges = false;
      _errorMessage = null;
      _showAddProduct = false;
      _selectedProduct = null;
      _selectedCategory = null;
      _productsBySubcat = {};
      _inventoryOptions = [];
      _selectedInventory = null;
      _loadingEditContext = true;
      _allowedCurrencies = [];
      _showOrderSearch = false;
      _orderSearchQuery = '';
      _orderSearchController.clear();
      _recalcTotal();
    });
    _loadItemPhotos();
    _loadEditContext();
  }

  Future<void> _searchProductsByText(String query) async {
    if (query.trim().isEmpty) {
      setState(() {
        _searchResults = [];
        _showSearchResults = false;
        _isSearching = false;
      });
      return;
    }
    setState(() => _isSearching = true);
    try {
      final storeId = await widget.userPreferencesService.getIdTienda();
      if (storeId == null) {
        if (mounted) {
          setState(() {
            _isSearching = false;
            _errorMessage = 'No se encontró la tienda';
          });
        }
        return;
      }
      final response = await Supabase.instance.client.rpc(
        'fn_listar_inventario_productos_paged2',
        params: {
          'p_pagina': 1,
          'p_limite': 50,
          'p_id_tienda': storeId,
          'p_es_vendible': true,
          'p_mostrar_sin_stock': false,
          'p_busqueda': query.trim(),
        },
      );

      print('RPC response: $response');

      if (!mounted) return;

      // Agrupar por id_producto sumando stock (equivalente a _groupDuplicateProducts)
      final Map<int, Map<String, dynamic>> grouped = {};
      if (response is List) {
        for (final row in response) {
          if (row is! Map<String, dynamic>) continue;
          final id = row['id_producto'] as num?;
          if (id == null) continue;
          final productId = id.toInt();
          if (grouped.containsKey(productId)) {
            final ex = grouped[productId]!;
            final exStock = (ex['stock_disponible'] as num?)?.toDouble() ?? 0.0;
            final newStock =
                ((row['stock_disponible'] ?? row['cantidad_final']) as num?)
                    ?.toDouble() ??
                0.0;
            ex['stock_disponible'] = exStock + newStock;
            final exRes = (ex['stock_reservado'] as num?)?.toDouble() ?? 0.0;
            final newRes = (row['stock_reservado'] as num?)?.toDouble() ?? 0.0;
            ex['stock_reservado'] = exRes + newRes;
          } else {
            grouped[productId] = Map<String, dynamic>.from(row);
          }
        }
      }

      print('Grouped data: $grouped');

      // Lista de precios del TPV: el CUP viene del servidor en la caché.
      final listaTpv = await PriceListCacheService().leer();
      final List<Product> products =
          grouped.values.map((row) {
            print('Creating product from row: $row');
            return aplicarListaAProducto(
              Product(
              id: (row['id_producto'] as num).toInt(),
              denominacion: row['nombre_producto'] ?? 'Sin nombre',
              descripcion: row['descripcion'],
              sku: row['sku_producto'] ?? '', // Corrected debug print
              foto: row['imagen'],
              precio: (row['precio_venta'] as num?)?.toDouble() ?? 0.0,
              cantidad: (row['stock_disponible'] as num?)?.toDouble() ?? 0.0,
              esRefrigerado: row['es_refrigerado'] ?? false,
              esFragil: row['es_fragil'] ?? false,
              esPeligroso: row['es_peligroso'] ?? false,
              esVendible: row['es_vendible'] ?? true,
              esComprable: row['es_comprable'] ?? false,
              esInventariable: row['es_inventariable'] ?? false,
              esPorLotes: row['es_por_lotes'] ?? false,
              esElaborado: row['es_elaborado'] ?? false,
              esServicio: row['es_servicio'] ?? false,
              categoria: row['categoria'],
              ),
              listaTpv,
            );
          }).toList();

      setState(() {
        _searchResults = products;
        _showSearchResults = true;
        _isSearching = false;
      });
    } catch (e) {
      print('Error buscando productos: $e');
      if (mounted) {
        setState(() {
          _isSearching = false;
          _searchResults = [];
          _showSearchResults = true;
        });
      }
    }
  }

  void _clearSearch() {
    _productSearchController.clear();
    setState(() {
      _searchResults = [];
      _showSearchResults = false;
      _isSearching = false;
    });
  }

  Future<void> _selectProduct(Product product, {double? initialQuantity}) async {
    final detailRequest = ++_detailRequest;
    setState(() {
      _selectedProduct = product;
      _currentAddUsdRate = 0;
      _loadingDetail = true;
      _inventoryOptions = [];
      _selectedInventory = null;
      // 0 es un valor válido en Dart para `??`, pero no como cantidad a agregar
      _addQuantity =
          (initialQuantity != null && initialQuantity > 0)
              ? initialQuantity
              : 1;
      _globalPromotion = null;
      _productPromotions = null;
    });
    try {
      // Cargar detalle de producto y promociones en paralelo
      final results = await Future.wait([
        ProductDetailService().getProductDetail(product.id),
        widget.isOfflineMode
            ? widget.userPreferencesService.getPromotionData()
            : _promotionService.getGlobalPromotion(
              await widget.userPreferencesService.getIdTienda() ?? 0,
            ),
        widget.isOfflineMode
            ? widget.userPreferencesService.getProductPromotions(product.id)
            : _promotionService.getProductPromotions(product.id),
        CurrencyService.getRate('USD', 'CUP').catchError((_) => 0.0),
      ]);

      if (mounted && detailRequest == _detailRequest && _selectedProduct?.id == product.id) {
        final detailed = results[0] as Product;
        final globalPromo = results[1] as Map<String, dynamic>?;
        final productPromos = results[2] as List<Map<String, dynamic>>?;

        final options = <Map<String, dynamic>>[];
        if (detailed.variantes.isNotEmpty) {
          for (final variant in detailed.variantes) {
            final meta = variant.inventoryMetadata ?? {};
            options.add({
              ...meta,
              'precio_venta': variant.precio,
              '_precio_usd':
                  (meta['id_variante'] as num? ?? 0) > 0
                      ? variant.precioUsd
                      : (variant.precioUsd ?? detailed.precioUsd),
              '_origen_usd': detailed.origenPrecioUsd,
              'cantidad_disponible': variant.cantidad,
              '_variant_nombre': variant.nombre,
              '_variant_id': variant.id,
            });
          }
        } else if (detailed.inventoryMetadata != null) {
          final meta = detailed.inventoryMetadata!;
          options.add({
            ...meta,
            'precio_venta': detailed.precio,
            '_precio_usd': detailed.precioUsd,
            '_origen_usd': detailed.origenPrecioUsd,
            'cantidad_disponible': detailed.cantidad,
          });
        }
        setState(() {
          _selectedProduct = detailed;
          _inventoryOptions = options;
          _currentAddUsdRate = (results[3] as num).toDouble();
          if (detailed.foto?.trim().isNotEmpty ?? false) {
            _productPhotos[product.id] = detailed.foto!;
          }
          _globalPromotion = globalPromo;
          _productPromotions =
              (productPromos?.isNotEmpty ?? false) ? productPromos : null;
          _loadingDetail = false;
          if (options.length == 1) _selectedInventory = options.first;
        });
      }
    } catch (e) {
      if (mounted && detailRequest == _detailRequest && _selectedProduct?.id == product.id) {
        setState(() {
          _loadingDetail = false;
          _errorMessage = 'Error al cargar detalle: $e';
        });
      }
    }
  }

  /// Calcula el precio final considerando promoción y método de pago,
  /// replicando la lógica de OrderItem._getFinalPrice().
  ///
  /// precioBase  = precio sin descuento (precio_venta del inventario)
  /// paymentId   = id del método de pago seleccionado
  double _calcFinalPrice(double precioBase, int? paymentId) {
    final promotion = PromotionRules.pickPromotionForPayment(
      productPromotions: _productPromotions,
      globalPromotion: _globalPromotion,
      paymentMethodId: paymentId,
      quantity: _addQuantity,
    );

    if (promotion == null) {
      // Sin promoción aplicable: efectivo (id=1) obtiene precio_unitario
      // (que ya fue calculado con descuento al cargar el catálogo),
      // otros métodos pagan precio base completo.
      // Como en este flujo precioBase es el precio del inventario (precio completo),
      // efectivo recibe ese mismo valor (no hay promoción que cambie el precio).
      return precioBase;
    }

    // Base explícita de la línea (la de la lista del TPV si existe) y regla
    // D14: se cobra lo que más ahorra entre promoción y oferta de precio fijo.
    final linea = resolverPrecioLinea(
      baseLista: precioBase,
      baseGeneral: _selectedProduct?.precioGeneralCup,
      promocion: promotion,
      origenBase: _selectedProduct?.origenPrecio,
    );
    return linea.precioUnitario;
  }

  Future<void> _confirmAddProduct() async {
    // _QuantityTextField solo confirma en blur; forzar commit antes de leer
    FocusScope.of(context).unfocus();
    await Future<void>.delayed(Duration.zero);
    if (!mounted) return;

    if (_selectedProduct == null ||
        _selectedInventory == null ||
        _selectedPaymentMethod == null) {
      return;
    }
    if (!_addQuantity.isFinite || _addQuantity <= 0) {
      _setError('La cantidad debe ser mayor que 0');
      return;
    }
    if (!_isV1) {
      final base =
          (_selectedInventory!['precio_venta'] as num?)?.toDouble() ?? _selectedProduct!.precio;
      _addItemLocal(
        product: _selectedProduct!,
        inv: _selectedInventory!,
        cantidad: _addQuantity,
        paymentMethodId: _selectedPaymentMethod!.id,
        precioBase: base,
        precioFinal: _calcFinalPrice(base, _selectedPaymentMethod!.id),
      );
      return;
    }
    final price = _nativePrice(_selectedInventory!);
    if (price == null) {
      _setError('No hay precio configurado en $_addCurrency para este producto.');
      return;
    }
    if (_addCurrency == 'USD' && _currentAddUsdRate <= 0) {
      _setError('Falta una tasa USD → CUP válida. No se convirtió el precio CUP.');
      return;
    }
    final selection = DetalleMoneda.seleccion(
      idProducto: _selectedProduct!.id,
      cantidad: _addQuantity,
      moneda: _addCurrency,
      precio: price,
      tasa: (_addCurrency == 'CUP' ? 1.0 : _currentAddUsdRate).toStringAsFixed(2),
      idMedioPago: _selectedPaymentMethod!.id,
      // Snapshot producto-v1: de dónde salió el precio de la línea (F4.2).
      origenPrecio: _selectedProduct!.origenPrecio,
      idLista: _selectedProduct!.idLista,
      tasaLista: _selectedProduct!.tasaLista,
      metodoRedondeo: _selectedProduct!.metodoRedondeoLista,
    );
    _addItemLocal(
      product: _selectedProduct!,
      inv: _selectedInventory!,
      cantidad: _addQuantity,
      paymentMethodId: _selectedPaymentMethod!.id,
      precioFinal: double.parse(price),
      precioBase: double.parse(price),
      seleccion: selection,
    );
  }

  // ── build ─────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: _showAddProduct ? 0.92 : 0.75,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      builder:
          (ctx, scrollCtrl) => Container(
            decoration: const BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
              boxShadow: [BoxShadow(color: Colors.black26, blurRadius: 12)],
            ),
            child: Column(
              children: [
                // Handle
                Container(
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey[300],
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                // Cabecera
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 4,
                  ),
                  child: Row(
                    children: [
                      if (_showAddProduct) ...[
                        IconButton(
                          icon: const Icon(Icons.arrow_back),
                          onPressed:
                              () => setState(() {
                                if (_selectedProduct != null) {
                                  _selectedProduct = null;
                                  _inventoryOptions = [];
                                  _selectedInventory = null;
                                  _globalPromotion = null;
                                  _productPromotions = null;
                                } else if (_selectedCategory != null) {
                                  _selectedCategory = null;
                                  _productsBySubcat = {};
                                } else {
                                  _clearSearch();
                                  _showAddProduct = false;
                                }
                              }),
                        ),
                        Expanded(
                          child: Text(
                            _selectedProduct != null
                                ? 'Detalle del producto'
                                : _selectedCategory != null
                                ? 'Productos: ${_selectedCategory!.name}'
                                : 'Agregar producto',
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF1F2937),
                            ),
                          ),
                        ),
                      ] else ...[
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      'Editar ${_activeOrder.id}',
                                      style: const TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.w600,
                                        color: Color(0xFF1F2937),
                                      ),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  /* if (widget.pendingOrders.length > 1)
                                    IconButton(
                                      icon: Icon(
                                        _showOrderSearch
                                            ? Icons.search_off
                                            : Icons.swap_horiz,
                                        color: const Color(0xFF0EA5E9),
                                        size: 20,
                                      ),
                                      tooltip: 'Buscar otra orden',
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(),
                                      onPressed: () => setState(() {
                                        _showOrderSearch = !_showOrderSearch;
                                        if (!_showOrderSearch) {
                                          _orderSearchQuery = '';
                                          _orderSearchController.clear();
                                        }
                                      }),
                                    ), */
                                ],
                              ),
                              if (_activeOrder.buyerName != null &&
                                  _activeOrder.buyerName!.isNotEmpty)
                                Text(
                                  _activeOrder.buyerName!,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.grey[500],
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              for (final entry
                                  in (_isV1 ? PendingOrderEditV1.totales(_items) : {'CUP': _total})
                                      .entries)
                                Text(
                                  '${entry.value.toMoneyString(2)} ${entry.key}',
                                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                                ),
                              Text(
                                'Equiv. CUP: ${_total.toMoneyString(2)} CUP',
                                style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                              ),
                              const Text(
                                'Las líneas existentes conservan su precio y tasa.',
                                style: TextStyle(fontSize: 11, color: Colors.grey),
                              ),
                            ],
                          ),
                        ),
                        if (!_showOrderSearch)
                          ElevatedButton.icon(
                            onPressed:
                                _isSaving || _loadingEditContext || _allowedCurrencies.isEmpty
                                    ? null
                                    : _startAddProduct,
                            icon: const Icon(Icons.add, size: 18),
                            label: const Text('Añadir'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF0EA5E9),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              textStyle: const TextStyle(fontSize: 13),
                            ),
                          ),
                      ],
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: _cancel,
                      ),
                    ],
                  ),
                ),
                if (_errorMessage != null)
                  Container(
                    margin: const EdgeInsets.symmetric(horizontal: 16),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.red[50],
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.red[200]!),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.error_outline,
                          color: Colors.red[600],
                          size: 16,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _errorMessage!,
                            style: TextStyle(
                              color: Colors.red[700],
                              fontSize: 13,
                            ),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close, size: 16),
                          onPressed: () => setState(() => _errorMessage = null),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                        ),
                      ],
                    ),
                  ),
                const Divider(height: 1),
                // Barra de búsqueda de órdenes (visible sólo cuando _showOrderSearch)
                if (_showOrderSearch && !_showAddProduct)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                    child: TextField(
                      controller: _orderSearchController,
                      autofocus: true,
                      decoration: InputDecoration(
                        hintText: 'Buscar por ID de orden o cliente...',
                        hintStyle: TextStyle(
                          color: Colors.grey[400],
                          fontSize: 14,
                        ),
                        prefixIcon: const Icon(
                          Icons.search,
                          color: Color(0xFF0EA5E9),
                        ),
                        suffixIcon:
                            _orderSearchQuery.isNotEmpty
                                ? IconButton(
                                  icon: const Icon(Icons.clear, size: 20),
                                  onPressed:
                                      () => setState(() {
                                        _orderSearchQuery = '';
                                        _orderSearchController.clear();
                                      }),
                                )
                                : null,
                        filled: true,
                        fillColor: Colors.grey[100],
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide.none,
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(
                            color: Color(0xFF0EA5E9),
                            width: 1.5,
                          ),
                        ),
                      ),
                      onChanged: (v) => setState(() => _orderSearchQuery = v),
                    ),
                  ),
                // Contenido principal
                Expanded(
                  child:
                      _isSaving
                          ? const Center(child: CircularProgressIndicator())
                          : _showAddProduct
                          ? _buildAddProductFlow(scrollCtrl)
                          : _showOrderSearch
                          ? _buildOrderSearchResults(scrollCtrl)
                          : Column(
                            children: [
                              _buildPagoVentaCard(),
                              Expanded(child: _buildItemList(scrollCtrl)),
                            ],
                          ),
                ),
                // Botón guardar / listo
                if (!_showAddProduct)
                  SafeArea(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                      child: Row(
                        children: [
                          // Cancelar — descarta todo
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _isSaving ? null : _cancel,
                              icon: const Icon(Icons.close, size: 18),
                              label: const Text('Cancelar'),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.red,
                                side: const BorderSide(color: Colors.red),
                                padding: const EdgeInsets.symmetric(
                                  vertical: 14,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          // Listo — guarda todos los cambios
                          Expanded(
                            flex: 2,
                            child: ElevatedButton.icon(
                              onPressed: _isSaving ? null : _commit,
                              icon:
                                  _isSaving
                                      ? const SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Colors.white,
                                        ),
                                      )
                                      : Icon(
                                        _hasPendingChanges
                                            ? Icons.check
                                            : Icons.check,
                                      ),
                              label: Text(
                                _isSaving
                                    ? 'Guardando...'
                                    : _hasPendingChanges
                                    ? 'Guardar cambios'
                                    : 'Listo',
                              ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor:
                                    _hasPendingChanges
                                        ? const Color(0xFF10B981)
                                        : Colors.grey[400],
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(
                                  vertical: 14,
                                ),
                                textStyle: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
    );
  }

  // ── búsqueda de órdenes pendientes ───────────────────────────

  Widget _buildOrderSearchResults(ScrollController ctrl) {
    final query = _orderSearchQuery.toLowerCase().trim();
    final filtered =
        widget.pendingOrders.where((o) {
          if (o.versionMonetaria != _activeOrder.versionMonetaria) return false;
          if (query.isEmpty) return true;
          final matchId = o.id.toLowerCase().contains(query);
          final matchBuyer = (o.buyerName ?? '').toLowerCase().contains(query);
          return matchId || matchBuyer;
        }).toList();

    if (filtered.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.receipt_long_outlined,
              size: 48,
              color: Colors.grey[300],
            ),
            const SizedBox(height: 8),
            Text(
              query.isEmpty
                  ? 'No hay órdenes pendientes'
                  : 'No se encontraron órdenes',
              style: TextStyle(color: Colors.grey[500], fontSize: 14),
            ),
          ],
        ),
      );
    }

    return ListView.separated(
      controller: ctrl,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemCount: filtered.length,
      itemBuilder: (_, i) {
        final o = filtered[i];
        final isActive = o.operationId == _activeOrder.operationId;
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 4,
            vertical: 4,
          ),
          leading: CircleAvatar(
            backgroundColor:
                isActive
                    ? const Color(0xFF0EA5E9).withOpacity(0.15)
                    : Colors.grey[100],
            child: Icon(
              Icons.receipt_outlined,
              color: isActive ? const Color(0xFF0EA5E9) : Colors.grey[500],
              size: 20,
            ),
          ),
          title: Row(
            children: [
              Expanded(
                child: Text(
                  o.id,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color:
                        isActive
                            ? const Color(0xFF0EA5E9)
                            : const Color(0xFF1F2937),
                  ),
                ),
              ),
              if (isActive)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0EA5E9).withOpacity(0.12),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: const Text(
                    'ACTUAL',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF0EA5E9),
                    ),
                  ),
                ),
            ],
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (o.buyerName != null && o.buyerName!.isNotEmpty)
                Text(
                  o.buyerName!,
                  style: TextStyle(fontSize: 12, color: Colors.grey[500]),
                ),
              Text(
                '${MonedaVentaService.formatearPrecio(o.total, conSimbolo: true)} · ${o.items.length} producto${o.items.length == 1 ? '' : 's'}',
                style: TextStyle(fontSize: 12, color: Colors.grey[600]),
              ),
            ],
          ),
          trailing:
              isActive
                  ? null
                  : const Icon(Icons.chevron_right, color: Color(0xFF0EA5E9)),
          onTap: isActive ? null : () => _switchToOrder(o),
        );
      },
    );
  }

  // ── lista de items ────────────────────────────────────────────

  Widget _buildItemList(ScrollController ctrl) {
    if (_items.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.shopping_cart_outlined,
              size: 56,
              color: Colors.grey[300],
            ),
            const SizedBox(height: 12),
            Text(
              'No hay productos en la orden',
              style: TextStyle(color: Colors.grey[500], fontSize: 15),
            ),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: _startAddProduct,
              icon: const Icon(Icons.add),
              label: const Text('Añadir producto'),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF0EA5E9),
                foregroundColor: Colors.white,
              ),
            ),
          ],
        ),
      );
    }

    // Primero los productos por defecto, luego el resto; dentro de cada grupo
    // se ordena alfabéticamente por nombre.
    final defaultProductIds =
        widget.defaultOrderItems
            .map((e) {
              try {
                return Product.fromJson(
                  e['product'] as Map<String, dynamic>,
                ).id;
              } catch (_) {
                return null;
              }
            })
            .whereType<int>()
            .toSet();
    final sorted = List<OrderItem>.from(_items)
      ..sort((a, b) {
        final aDefault =
            defaultProductIds.contains(a.producto.id) || _isGhostItem(a);
        final bDefault =
            defaultProductIds.contains(b.producto.id) || _isGhostItem(b);
        if (aDefault != bDefault) return aDefault ? -1 : 1;
        return a.nombre.toLowerCase().compareTo(b.nombre.toLowerCase());
      });

    return ListView.separated(
      controller: ctrl,
      padding: const EdgeInsets.all(16),
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemCount: sorted.length,
      itemBuilder: (_, i) => _buildItemTile(sorted[i]),
    );
  }

  Widget _buildItemTile(OrderItem item) {
    final isNew = item.id.startsWith('ITEM-NEW-');
    final isGhost = _isGhostItem(item);
    // Detectar si la cantidad fue modificada respecto al original
    final origItem =
        widget.order.items
            .where((i) => i.producto.id == item.producto.id)
            .firstOrNull;
    final wasModified =
        origItem != null && origItem.cantidad != item.cantidad && !isNew;

    return Opacity(
      opacity: isGhost ? 0.55 : 1.0,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            OrderProductThumbnail(url: item.producto.foto ?? _productPhotos[item.producto.id]),
            const SizedBox(width: 8),
            // Info producto
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          item.nombre,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color:
                                isGhost
                                    ? Colors.grey[500]
                                    : const Color(0xFF1F2937),
                          ),
                        ),
                      ),
                      if (isGhost)
                        Container(
                          margin: const EdgeInsets.only(left: 6),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.grey.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: Colors.grey.withOpacity(0.3),
                            ),
                          ),
                          child: const Text(
                            'NO INCLUIDO',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: Colors.grey,
                            ),
                          ),
                        ),
                      if (isNew)
                        Container(
                          margin: const EdgeInsets.only(left: 6),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF0EA5E9).withOpacity(0.12),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: const Text(
                            'NUEVO',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF0EA5E9),
                            ),
                          ),
                        ),
                      if (wasModified)
                        Container(
                          margin: const EdgeInsets.only(left: 6),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.orange.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: const Text(
                            'EDITADO',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: Colors.orange,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  if ((widget.showSkuEnabled ||
                          widget.userPreferencesService.isShowSkuEnabledSync) &&
                      item.producto.sku != null &&
                      item.producto.sku!.isNotEmpty)
                    Text(
                      'SKU: ${item.producto.sku}',
                      style: const TextStyle(
                        fontSize: 11,
                        color: Color(0xFF0EA5E9),
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  if ((widget.showSkuEnabled ||
                          widget.userPreferencesService.isShowSkuEnabledSync) &&
                      item.producto.descripcion != null &&
                      item.producto.descripcion!.isNotEmpty)
                    Text(
                      item.producto.descripcion!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: Colors.grey[500]),
                    ),
                  Text(
                    item.seleccion != null
                        ? '${item.precioUnitario.toMoneyString(2)} ${item.seleccion!.monedaVenta} c/u · Total: ${item.subtotal.toMoneyString(2)} ${item.seleccion!.monedaVenta}'
                        : '${MonedaVentaService.formatearPrecio(item.precioUnitario, conSimbolo: true)} c/u · Total: ${MonedaVentaService.formatearPrecio(item.subtotal, conSimbolo: true)}',
                    style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                  ),
                  if (item.seleccion?.monedaVenta == 'USD')
                    Text(
                      'Equiv. CUP: ${TicketV1.equivalenteCupItem(item).toMoneyString(2)} CUP · Tasa: ${item.seleccion!.snapshotTasa?['valor_publicado']}',
                      style: TextStyle(fontSize: 11, color: Colors.grey[500]),
                    ),
                  if (widget.usdRate > 0 && item.seleccion == null)
                    Text(
                      'USD ${(item.subtotal / widget.usdRate).toMoneyString(2)} · ${(item.precioUnitario / widget.usdRate).toMoneyString(2)} c/u',
                      style: TextStyle(fontSize: 11, color: Colors.grey[400]),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            // Controles cantidad — ghost items get an "Agregar" button instead
            if (isGhost)
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ElevatedButton.icon(
                    onPressed:
                        _isSaving
                            ? null
                            : () async {
                              final product = item.producto;
                              await _startAddProduct();
                              await _selectProduct(
                                product,
                                initialQuantity:
                                    item.cantidad > 0 ? item.cantidad : 1,
                              );
                            },
                    icon: const Icon(Icons.add, size: 14),
                    label: const Text(
                      'Agregar',
                      style: TextStyle(fontSize: 12),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF0EA5E9),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  GestureDetector(
                    onTap: () => _removeItemLocal(item),
                    child: Text(
                      'Ocultar',
                      style: TextStyle(fontSize: 10, color: Colors.grey[400]),
                    ),
                  ),
                ],
              )
            else
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Botón eliminar (tap largo en "-" o botón rojo)
                  _CtrlButton(
                    icon: Icons.delete_outline,
                    color: Colors.red[400]!,
                    enabled: !_isSaving,
                    onTap: () => _removeItemLocal(item),
                  ),
                  const SizedBox(width: 4),
                  _CtrlButton(
                    icon: Icons.remove,
                    color: const Color(0xFF6B7280),
                    enabled: !_isSaving,
                    onTap: () {
                      final step = item.cantidad % 1 != 0 ? 0.5 : 1.0;
                      _updateQtyLocal(item, -step);
                    },
                  ),
                  const SizedBox(width: 6),
                  _QuantityTextField(
                    value: item.cantidad,
                    enabled: !_isSaving,
                    width: 64,
                    fontSize: 15,
                    onChanged: (value) => _setQtyLocal(item, value),
                  ),
                  const SizedBox(width: 6),
                  _CtrlButton(
                    icon: Icons.add,
                    color: const Color(0xFF0EA5E9),
                    enabled: !_isSaving,
                    onTap: () {
                      final step = item.cantidad % 1 != 0 ? 0.5 : 1.0;
                      _updateQtyLocal(item, step);
                    },
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  // ── flujo añadir producto ─────────────────────────────────────

  Widget _buildAddProductFlow(ScrollController ctrl) {
    if (_loadingCategories) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_selectedProduct != null) {
      return _buildProductDetail(ctrl);
    }
    if (_selectedCategory != null) {
      return _buildProductList(ctrl);
    }
    return _buildCategoryAndSearchView(ctrl);
  }

  Widget _buildCategoryAndSearchView(ScrollController ctrl) {
    return Column(
      children: [
        // Barra de búsqueda
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: TextField(
            controller: _productSearchController,
            decoration: InputDecoration(
              hintText: 'Buscar producto por nombre, SKU...',
              hintStyle: TextStyle(color: Colors.grey[400], fontSize: 14),
              prefixIcon:
                  _isSearching
                      ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                      : const Icon(Icons.search, color: Color(0xFF0EA5E9)),
              suffixIcon:
                  _productSearchController.text.isNotEmpty
                      ? IconButton(
                        icon: const Icon(Icons.clear, size: 20),
                        onPressed: _clearSearch,
                      )
                      : null,
              filled: true,
              fillColor: Colors.grey[100],
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 10,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(
                  color: Color(0xFF0EA5E9),
                  width: 1.5,
                ),
              ),
            ),
            onChanged: (value) {
              if (value.trim().length >= 2) {
                _searchProductsByText(value);
              } else if (value.isEmpty) {
                _clearSearch();
              }
            },
          ),
        ),
        // Contenido: resultados de búsqueda o categorías
        Expanded(
          child:
              _showSearchResults
                  ? _buildSearchResults(ctrl)
                  : _buildCategoryList(ctrl),
        ),
      ],
    );
  }

  Widget _buildSearchResults(ScrollController ctrl) {
    if (_isSearching) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_searchResults.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.search_off, size: 48, color: Colors.grey[400]),
            const SizedBox(height: 8),
            Text(
              'No se encontraron productos',
              style: TextStyle(color: Colors.grey[500], fontSize: 14),
            ),
          ],
        ),
      );
    }
    return ListView.builder(
      controller: ctrl,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      itemCount: _searchResults.length,
      itemBuilder: (_, i) {
        final p = _searchResults[i];
        final showSkuSetting =
            widget.showSkuEnabled ||
            widget.userPreferencesService.isShowSkuEnabledSync;
        final hasSku = p.sku != null && p.sku!.isNotEmpty;
        print('🔍 DEBUG Producto $i: ${p.denominacion}');
        print('   - SKU: ${p.sku}');
        print('   - widget.showSkuEnabled: ${widget.showSkuEnabled}');
        print(
          '   - isShowSkuEnabledSync: ${widget.userPreferencesService.isShowSkuEnabledSync}',
        );
        print('   - showSkuSetting (OR result): $showSkuSetting');
        print('   - hasSku: $hasSku');
        print('   - Mostrar SKU: ${showSkuSetting && hasSku}');
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          leading: OrderProductThumbnail(url: p.foto),
          title: Text(
            p.denominacion,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showSkuSetting && hasSku)
                Text(
                  'SKU: ${p.sku}',
                  style: const TextStyle(
                    color: Color(0xFF0EA5E9),
                    fontWeight: FontWeight.w500,
                    fontSize: 11,
                  ),
                ),
              if (showSkuSetting &&
                  p.descripcion != null &&
                  p.descripcion!.isNotEmpty)
                Text(
                  p.descripcion!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Colors.grey[500], fontSize: 12),
                ),
              Row(
                children: [
                  Text(
                    '${p.precio.toMoneyString(2)} CUP',
                    style: const TextStyle(
                      color: Color(0xFF0EA5E9),
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Stock: ${p.cantidad}',
                    style: TextStyle(color: Colors.grey[500], fontSize: 11),
                  ),
                ],
              ),
            ],
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () {
            _clearSearch();
            _selectProduct(p);
          },
        );
      },
    );
  }

  Widget _buildCategoryList(ScrollController ctrl) {
    return ListView.builder(
      controller: ctrl,
      padding: const EdgeInsets.all(16),
      itemCount: _categories.length,
      itemBuilder: (_, i) {
        final cat = _categories[i];
        return ListTile(
          leading: CircleAvatar(
            backgroundColor: const Color(0xFF0EA5E9).withOpacity(0.15),
            child: const Icon(Icons.category, color: Color(0xFF0EA5E9)),
          ),
          title: Text(
            cat.name,
            style: const TextStyle(fontWeight: FontWeight.w500),
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _selectCategory(cat),
        );
      },
    );
  }

  Widget _buildProductList(ScrollController ctrl) {
    if (_loadingProducts) {
      return const Center(child: CircularProgressIndicator());
    }
    final allProducts = _productsBySubcat.values.expand((l) => l).toList();
    if (allProducts.isEmpty) {
      return Center(
        child: Text(
          'No hay productos en esta categoría',
          style: TextStyle(color: Colors.grey[500]),
        ),
      );
    }

    // Agrupar por subcategoría
    return ListView(
      controller: ctrl,
      padding: const EdgeInsets.all(16),
      children:
          _productsBySubcat.entries.map((entry) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (entry.key.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      entry.key,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF6B7280),
                      ),
                    ),
                  ),
                ],
                ...entry.value.map(
                  (p) => ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                    leading: OrderProductThumbnail(url: p.foto),
                    title: Text(
                      p.denominacion,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if ((widget.showSkuEnabled ||
                                widget
                                    .userPreferencesService
                                    .isShowSkuEnabledSync) &&
                            p.sku != null &&
                            p.sku!.isNotEmpty)
                          Text(
                            'SKU: ${p.sku}',
                            style: const TextStyle(
                              color: Color(0xFF0EA5E9),
                              fontWeight: FontWeight.w500,
                              fontSize: 11,
                            ),
                          ),
                        if ((widget.showSkuEnabled ||
                                widget
                                    .userPreferencesService
                                    .isShowSkuEnabledSync) &&
                            p.descripcion != null &&
                            p.descripcion!.isNotEmpty)
                          Text(
                            p.descripcion!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: Colors.grey[500],
                            ),
                          ),
                        Text(
                          '${p.precio.toMoneyString(2)} CUP',
                          style: const TextStyle(
                            color: Color(0xFF0EA5E9),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => _selectProduct(p),
                  ),
                ),
              ],
            );
          }).toList(),
    );
  }

  Widget _buildProductDetail(ScrollController ctrl) {
    if (_loadingDetail) {
      return const Center(child: CircularProgressIndicator());
    }
    final product = _selectedProduct!;

    return SingleChildScrollView(
      controller: ctrl,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: OrderProductThumbnail(
              url: _productPhotos[product.id] ?? product.foto,
              size: 160,
            ),
          ),
          const SizedBox(height: 16),
          // Nombre y precio
          Text(
            product.denominacion,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: Color(0xFF1F2937),
            ),
          ),
          if ((widget.showSkuEnabled ||
                  widget.userPreferencesService.isShowSkuEnabledSync) &&
              product.sku != null &&
              product.sku!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'SKU: ${product.sku}',
              style: const TextStyle(
                fontSize: 13,
                color: Color(0xFF0EA5E9),
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
          if ((widget.showSkuEnabled ||
                  widget.userPreferencesService.isShowSkuEnabledSync) &&
              product.descripcion != null &&
              product.descripcion!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              product.descripcion!,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: Colors.grey[600]),
            ),
          ],
          const SizedBox(height: 4),
          Row(
            children: [
              Text(
                _selectedInventory == null
                    ? 'Selecciona una ubicación para ver el precio'
                    : _nativePriceLabel(_selectedInventory!),
                style: const TextStyle(
                  fontSize: 16,
                  color: Color(0xFF0EA5E9),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),

          Wrap(
            spacing: 8,
            children: [
              for (final currency in _allowedCurrencies)
                ChoiceChip(
                  label: Text(currency),
                  selected: _addCurrency == currency,
                  onSelected: (_) => setState(() => _addCurrency = currency),
                ),
            ],
          ),
          if (_addCurrency == 'USD')
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                _currentAddUsdRate > 0
                    ? 'Tasa para esta línea nueva: 1 USD = ${_currentAddUsdRate.toMoneyString(2)} CUP'
                    : 'Sin tasa USD → CUP. No se puede agregar en USD.',
              ),
            ),
          const SizedBox(height: 12),
          // Opciones de inventario / variantes
          if (_inventoryOptions.isEmpty) ...[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.orange[50],
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.orange[200]!),
              ),
              child: Row(
                children: [
                  Icon(Icons.warning_amber, color: Colors.orange[700]),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'No hay inventario disponible para este producto.',
                    ),
                  ),
                ],
              ),
            ),
          ] else ...[
            const Text(
              'Selecciona ubicación / variante:',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Color(0xFF374151),
              ),
            ),
            const SizedBox(height: 10),
            ..._inventoryOptions.map((inv) {
              final isSelected = identical(inv, _selectedInventory);
              final variantNombre = inv['_variant_nombre'] as String?;
              final label =
                  variantNombre != null && variantNombre.isNotEmpty
                      ? '$variantNombre — ${inv['ubicacion_nombre'] ?? 'Sin ubicación'}'
                      : '${inv['ubicacion_nombre'] ?? 'Sin ubicación'} / ${inv['almacen_nombre'] ?? ''}'
                          .trim();
              final stock = (inv['cantidad_disponible'] as num?)?.toDouble() ?? 0;
              final priceLabel = _nativePriceLabel(inv);

              return GestureDetector(
                onTap: () => setState(() => _selectedInventory = inv),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color:
                        isSelected
                            ? const Color(0xFF0EA5E9).withOpacity(0.08)
                            : Colors.grey[50],
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color:
                          isSelected
                              ? const Color(0xFF0EA5E9)
                              : Colors.grey[200]!,
                      width: isSelected ? 1.8 : 1,
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              label.trim(),
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color:
                                    isSelected
                                        ? const Color(0xFF0EA5E9)
                                        : const Color(0xFF1F2937),
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Stock: ${stock.toStringAsFixed(stock % 1 == 0 ? 0 : 1)}  ·  $priceLabel',
                              style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                            ),
                          ],
                        ),
                      ),
                      if (isSelected)
                        const Icon(
                          Icons.check_circle,
                          color: Color(0xFF0EA5E9),
                        ),
                    ],
                  ),
                ),
              );
            }),
          ],

          const SizedBox(height: 20),

          if (_isV1)
            DropdownButtonFormField<PaymentMethod>(
              value: _selectedPaymentMethod,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Medio para el cobro de esta línea'),
              items: [
                for (final method in _availablePaymentMethods)
                  DropdownMenuItem(
                    value: method,
                    child: Text(method.denominacion, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (method) => setState(() => _selectedPaymentMethod = method),
            ),
          if (_availablePaymentMethods.isEmpty)
            const Text('No hay medios de pago activos disponibles.'),
          const SizedBox(height: 16),
          // Cantidad
          if (_selectedInventory != null) ...[
            const Text(
              'Cantidad:',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Color(0xFF374151),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _CtrlButton(
                  icon: Icons.remove,
                  color: const Color(0xFF6B7280),
                  enabled: _addQuantity > 0.01,
                  onTap: () {
                    final step = _addQuantity % 1 != 0 ? 0.5 : 1.0;
                    _setAddQuantity(_addQuantity - step);
                  },
                ),
                const SizedBox(width: 12),
                _QuantityTextField(
                  value: _addQuantity,
                  enabled: true,
                  width: 86,
                  fontSize: 18,
                  onChanged: _setAddQuantity,
                ),
                const SizedBox(width: 12),
                _CtrlButton(
                  icon: Icons.add,
                  color: const Color(0xFF0EA5E9),
                  enabled: true,
                  onTap: () {
                    final step = _addQuantity % 1 != 0 ? 0.5 : 1.0;
                    _setAddQuantity(_addQuantity + step);
                  },
                ),
              ],
            ),
            const SizedBox(height: 24),

            // Resumen con precio ajustado por promoción + método de pago de la orden
            Builder(
              builder: (context) {
                final precioBase = double.tryParse(_nativePrice(_selectedInventory!) ?? '') ?? 0;
                final precioFinal =
                    _selectedPaymentMethod != null && _activeOrder.versionMonetaria != 'producto-v1'
                        ? _calcFinalPrice(precioBase, _selectedPaymentMethod!.id)
                        : precioBase;
                final hasDiscount =
                    (precioFinal - precioBase).abs() > 0.001 &&
                    _selectedPaymentMethod != null;
                final isRecargo = precioFinal > precioBase;

                return Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color:
                        hasDiscount
                            ? (isRecargo
                                ? Colors.orange.withOpacity(0.06)
                                : const Color(0xFF10B981).withOpacity(0.06))
                            : const Color(0xFF0EA5E9).withOpacity(0.06),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color:
                          hasDiscount
                              ? (isRecargo
                                  ? Colors.orange.withOpacity(0.3)
                                  : const Color(0xFF10B981).withOpacity(0.3))
                              : const Color(0xFF0EA5E9).withOpacity(0.2),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          // Lado izquierdo: cantidad × precio unitario final
                          Row(
                            children: [
                              Text(
                                '${PriceUtils.formatQuantity(_addQuantity)} × ${_nativePriceLabel(_selectedInventory!)}',
                                style: const TextStyle(fontWeight: FontWeight.w500),
                              ),
                              if (hasDiscount) ...[
                                const SizedBox(width: 6),
                                Text(
                                  MonedaVentaService.formatearPrecio(
                                    precioBase,
                                    conSimbolo: true,
                                  ),
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.grey[500],
                                    decoration: TextDecoration.lineThrough,
                                  ),
                                ),
                              ],
                            ],
                          ),
                          // Total
                          Text(
                            _nativePriceLabel(_selectedInventory!, quantity: _addQuantity),
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color:
                                  hasDiscount
                                      ? (isRecargo
                                          ? Colors.orange[700]
                                          : const Color(0xFF10B981))
                                      : const Color(0xFF0EA5E9),
                              fontSize: 16,
                            ),
                          ),
                        ],
                      ),
                      // Etiqueta de promoción aplicada
                      if (hasDiscount) ...[
                        const SizedBox(height: 4),
                        Text(
                          isRecargo
                              ? 'Recargo aplicado por método de pago'
                              : 'Descuento aplicado por método de pago',
                          style: TextStyle(
                            fontSize: 11,
                            color:
                                isRecargo
                                    ? Colors.orange[700]
                                    : const Color(0xFF10B981),
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
            const SizedBox(height: 20),

            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed:
                    (_isSaving ||
                            _selectedPaymentMethod == null ||
                            (_isV1 &&
                                (_nativePrice(_selectedInventory!) == null ||
                                    (_addCurrency == 'USD' && _currentAddUsdRate <= 0))))
                        ? null
                        : _confirmAddProduct,
                icon:
                    _isSaving
                        ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                        : const Icon(Icons.add_shopping_cart),
                label: Text(
                  _isSaving
                      ? 'Agregando...'
                      : _selectedPaymentMethod == null
                      ? 'Cargando método de pago...'
                      : 'Agregar a la orden',
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor:
                      _selectedPaymentMethod == null
                          ? Colors.grey[400]
                          : const Color(0xFF10B981),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  textStyle: const TextStyle(
                    fontSize: 16,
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
}

// Campo compacto para capturar cantidades manuales (enteros o decimales).
// Emite onChanged en cuanto el texto es un número completo válido, para que
// agregar/editar/guardar siempre usen lo escrito. No emite si el texto termina
// en separador decimal incompleto (p. ej. "1." / "1,").
class _QuantityTextField extends StatefulWidget {
  final double value;
  final bool enabled;
  final ValueChanged<double> onChanged;
  final double width;
  final double fontSize;

  const _QuantityTextField({
    required this.value,
    required this.enabled,
    required this.onChanged,
    this.width = 64,
    this.fontSize = 15,
  });

  @override
  State<_QuantityTextField> createState() => _QuantityTextFieldState();
}

class _QuantityTextFieldState extends State<_QuantityTextField> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;

  String _formatQuantity(double value) {
    if (value % 1 == 0) return value.toInt().toString();
    return value.toString();
  }

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: _formatQuantity(widget.value));
    _focusNode = FocusNode()..addListener(_handleFocusChange);
  }

  @override
  void didUpdateWidget(covariant _QuantityTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Solo sincronizar desde el padre si el campo no está en edición
    // (p. ej. botones +/-), para no pisar "1." mientras se escribe.
    if (!_focusNode.hasFocus && oldWidget.value != widget.value) {
      _controller.text = _formatQuantity(widget.value);
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_handleFocusChange);
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _handleFocusChange() {
    if (_focusNode.hasFocus) {
      _controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _controller.text.length,
      );
      return;
    }
    _commitValue(formatText: true);
  }

  /// Aplica el texto actual al padre si es una cantidad válida.
  /// Con [formatText] reformatea el campo (blur / submit).
  void _commitValue({bool formatText = false}) {
    final raw = _controller.text.trim();
    if (raw.isEmpty) {
      if (formatText) _controller.text = _formatQuantity(widget.value);
      return;
    }

    // Decimal incompleto: dejar escribir sin notificar ni reformatear
    if (raw.endsWith('.') || raw.endsWith(',')) return;

    final normalized = raw.replaceAll(',', '.');
    final parsed = double.tryParse(normalized);
    if (parsed == null || parsed <= 0) {
      if (formatText) _controller.text = _formatQuantity(widget.value);
      return;
    }

    final nextValue = parsed.clamp(0.01, 9999).toDouble();
    if (formatText) _controller.text = _formatQuantity(nextValue);
    if (nextValue != widget.value) {
      widget.onChanged(nextValue);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.width,
      height: 36,
      child: TextField(
        controller: _controller,
        focusNode: _focusNode,
        enabled: widget.enabled,
        textAlign: TextAlign.center,
        keyboardType: const TextInputType.numberWithOptions(
          decimal: true,
          signed: false,
        ),
        textInputAction: TextInputAction.done,
        onChanged: (_) => _commitValue(),
        inputFormatters: [
          FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
          TextInputFormatter.withFunction((oldValue, newValue) {
            final text = newValue.text;
            // Un solo separador decimal (punto o coma)
            final separators = RegExp(r'[.,]').allMatches(text).length;
            if (separators > 1) return oldValue;
            return newValue;
          }),
        ],
        style: TextStyle(
          fontSize: widget.fontSize,
          fontWeight: FontWeight.w700,
          color: const Color(0xFF1F2937),
        ),
        decoration: InputDecoration(
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 6,
            vertical: 8,
          ),
          filled: true,
          fillColor: widget.enabled ? Colors.white : Colors.grey[100],
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide(color: Colors.grey[300]!),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide(color: Colors.grey[300]!),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: Color(0xFF0EA5E9), width: 1.4),
          ),
        ),
        onSubmitted: (_) => _commitValue(formatText: true),
      ),
    );
  }
}

// Botón circular de control de cantidad
class _CtrlButton extends StatelessWidget {
  final IconData icon;
  final Color color;
  final bool enabled;
  final VoidCallback onTap;

  const _CtrlButton({
    required this.icon,
    required this.color,
    required this.enabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: enabled ? onTap : null,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 100),
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: enabled ? color.withOpacity(0.12) : Colors.grey[100],
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: enabled ? color.withOpacity(0.4) : Colors.grey[200]!,
          ),
        ),
        child: Icon(icon, size: 18, color: enabled ? color : Colors.grey[400]),
      ),
    );
  }
}
