import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';
import '../config/app_colors.dart';
import '../models/warehouse.dart';
import '../models/inventory.dart';
import '../services/warehouse_service.dart';
import '../services/inventory_service.dart';
import '../services/product_service.dart';
import '../services/user_preferences_service.dart';
import '../services/store_config_service.dart';
import '../services/tpv_service.dart';
import '../services/printer_manager.dart';
import '../services/printer_preferences_service.dart';
import '../services/wifi_printer_service.dart';
import '../widgets/conversion_info_widget.dart';
import '../widgets/product_selector_widget.dart';
import '../widgets/location_selector_widget.dart';
import '../services/product_search_service.dart';
import '../utils/presentation_converter.dart';
import '../services/export_service.dart';
import '../services/currency_service.dart';
import '../utils/ticket_text_utils.dart';

class InventoryExtractionBySaleScreen extends StatefulWidget {
  const InventoryExtractionBySaleScreen({super.key});

  @override
  State<InventoryExtractionBySaleScreen> createState() =>
      _InventoryExtractionBySaleScreenState();
}

class _InventoryExtractionBySaleScreenState
    extends State<InventoryExtractionBySaleScreen> {
  final _formKey = GlobalKey<FormState>();
  final _clienteController = TextEditingController();
  final _observacionesController = TextEditingController();

  static String _lastCliente = '';
  static String _lastObservaciones = '';

  // Valores del cliente/observaciones de la venta actual para imprimir el ticket
  // (se capturan antes de limpiar los controladores).
  String _lastClientNameForPrint = '';
  String _lastObservationsForPrint = '';

  // Captura en tiempo real del campo cliente/observaciones para evitar
  // que se pierda el valor si el controlador no está sincronizado.
  String _clienteInput = '';
  String _observacionesInput = '';

  List<Map<String, dynamic>> _selectedProducts = [];
  WarehouseZone? _selectedSourceLocation;
  bool _isLoading = false;
  bool _showDescriptionInSelectors = false;
  bool _isGeneratingOffer = false;
  String _offerCurrencyCode = 'CUP';

  /// Moneda y tasa usadas solo para imprimir el ticket (no afectan el registro).
  String _printCurrencyCode = 'CUP';
  double? _printExchangeRate;

  // Configuración de impresión de la tienda
  bool _guardarImpresoraPorDefecto = false;
  List<String> _ticketsAImprimir = ['cliente', 'almacen'];
  Map<String, int> _copiasPorTicket = {'cliente': 1, 'almacen': 1};

  // Motivos de venta
  List<Map<String, dynamic>> _motivoVentaOptions = [];
  Map<String, dynamic>? _selectedMotivoVenta;
  bool _isLoadingMotivos = false;

  // Medios de pago
  List<Map<String, dynamic>> _medioPagoOptions = [];
  Map<String, dynamic>? _selectedMedioPago;
  bool _isLoadingMediosPago = false;

  // TPVs
  List<Map<String, dynamic>> _tpvOptions = [];
  Map<String, dynamic>? _selectedTPV;
  bool _isLoadingTPVs = false;

  // ID de la operación pendiente (para cancelar si el usuario regresa)
  int? _pendingOperationId;
  // ID y fecha de la última operación registrada para impresión del ticket
  int? _lastOperationIdForPrint;
  DateTime? _lastOperationCreatedAtForPrint;

  @override
  void initState() {
    super.initState();
    _loadPersistedValues();
    _clienteController.addListener(_onClienteChanged);
    _observacionesController.addListener(_onObservacionesChanged);
    _loadShowDescriptionConfig();
    _loadMotivoVentaOptions();
    _loadMedioPagoOptions();
    _loadTPVOptions();
    _loadStorePrintConfig();
  }

  Future<void> _loadStorePrintConfig() async {
    try {
      final userPrefs = UserPreferencesService();
      final userData = await userPrefs.getUserData();
      final idTienda = userData['idTienda'] as int?;
      if (idTienda == null) return;

      final guardar = await StoreConfigService.getGuardarImpresoraPorDefecto(idTienda);
      final tickets = await StoreConfigService.getTicketsAImprimir(idTienda);
      final copias = await StoreConfigService.getCopiasPorTicket(idTienda);

      if (mounted) {
        setState(() {
          _guardarImpresoraPorDefecto = guardar;
          _ticketsAImprimir = tickets.isNotEmpty ? tickets : ['cliente', 'almacen'];
          _copiasPorTicket = copias;
        });
      }
      print('🖨️ Configuración de impresión cargada: guardar=$guardar, tickets=$_ticketsAImprimir, copias=$_copiasPorTicket');
    } catch (e) {
      print('❌ Error cargando configuración de impresión: $e');
    }
  }

  void _loadPersistedValues() {
    _clienteController.text = _lastCliente;
    _observacionesController.text = _lastObservaciones;
    _clienteInput = _lastCliente;
    _observacionesInput = _lastObservaciones;
  }

  void _onClienteChanged() {
    _clienteInput = _clienteController.text;
  }

  void _onObservacionesChanged() {
    _observacionesInput = _observacionesController.text;
  }

  void _savePersistedValues() {
    _lastCliente = _clienteInput;
    _lastObservaciones = _observacionesInput;
  }

  Future<void> _loadShowDescriptionConfig() async {
    try {
      final userPreferencesService = UserPreferencesService();
      final showDescription =
          await userPreferencesService.getShowDescriptionInSelectors();
      setState(() {
        _showDescriptionInSelectors = showDescription;
      });
      print(
        '📋 ExtractionBySale - Configuración "Mostrar descripción en selectores" cargada: $showDescription',
      );
    } catch (e) {
      print(
        '❌ ExtractionBySale - Error al cargar configuración de mostrar descripción: $e',
      );
      // Mantener valor por defecto (false)
    }
  }

  Future<void> _loadMotivoVentaOptions() async {
    setState(() => _isLoadingMotivos = true);

    try {
      // Cargar todos los motivos de extracción
      final allMotivos = await InventoryService.getMotivoExtraccionOptions();

      // Filtrar solo los que contengan "venta" en su denominación (case insensitive)
      _motivoVentaOptions =
          allMotivos.where((motivo) {
            final denominacion =
                (motivo['denominacion'] ?? '').toString().toLowerCase();
            return denominacion.contains('venta');
          }).toList();

      // Buscar y seleccionar automáticamente "Venta normal"
      if (_motivoVentaOptions.isNotEmpty) {
        // Intentar encontrar "Venta normal" específicamente
        final ventaNormal = _motivoVentaOptions.firstWhere(
          (motivo) {
            final denominacion =
                (motivo['denominacion'] ?? '').toString().toLowerCase();
            return denominacion == 'venta normal';
          },
          orElse:
              () =>
                  _motivoVentaOptions
                      .first, // Fallback al primero si no encuentra "Venta normal"
        );
        _selectedMotivoVenta = ventaNormal;

        print(
          '🎯 Motivo seleccionado automáticamente: ${_selectedMotivoVenta!['denominacion']}',
        );
      }

      print('✅ Motivos de venta cargados: ${_motivoVentaOptions.length}');
      for (var motivo in _motivoVentaOptions) {
        print('   - ${motivo['denominacion']} (ID: ${motivo['id']})');
      }

      setState(() => _isLoadingMotivos = false);
    } catch (e) {
      print('❌ Error cargando motivos de venta: $e');
      setState(() => _isLoadingMotivos = false);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al cargar tipos de venta: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _loadMedioPagoOptions() async {
    setState(() => _isLoadingMediosPago = true);

    try {
      final mediosPago = await InventoryService.getMedioPagoOptions();
      _medioPagoOptions = mediosPago;

      // Seleccionar efectivo por defecto
      if (_medioPagoOptions.isNotEmpty) {
        _selectedMedioPago = _medioPagoOptions.firstWhere(
          (medio) => medio['es_efectivo'] == true,
          orElse: () => _medioPagoOptions.first,
        );
      }

      print('✅ Medios de pago cargados: ${_medioPagoOptions.length}');
      setState(() => _isLoadingMediosPago = false);
    } catch (e) {
      print('❌ Error cargando medios de pago: $e');
      setState(() => _isLoadingMediosPago = false);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al cargar medios de pago: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _loadTPVOptions() async {
    setState(() => _isLoadingTPVs = true);

    try {
      final userPrefs = UserPreferencesService();
      final userData = await userPrefs.getUserData();
      final idTienda = userData['idTienda'] as int?;

      if (idTienda == null) {
        throw Exception('No se encontró ID de tienda');
      }

      final tpvs = await TpvService.getTpvsByStore();
      _tpvOptions = tpvs;

      // Seleccionar el primero por defecto
      if (_tpvOptions.isNotEmpty) {
        _selectedTPV = _tpvOptions.first;
      }

      print('✅ TPVs cargados: ${_tpvOptions.length}');
      for (var tpv in _tpvOptions) {
        print('   - ${tpv['denominacion']} (ID: ${tpv['id']})');
      }

      setState(() => _isLoadingTPVs = false);
    } catch (e) {
      print('❌ Error cargando TPVs: $e');
      setState(() => _isLoadingTPVs = false);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al cargar TPVs: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    _clienteController.removeListener(_onClienteChanged);
    _observacionesController.removeListener(_onObservacionesChanged);
    _clienteController.dispose();
    _observacionesController.dispose();
    super.dispose();
  }

  void _addProductToExtraction(Map<String, dynamic> product) {
    if (_selectedSourceLocation == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Debe seleccionar una zona primero'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    // Asegurar que el producto tiene el campo 'id' (puede venir como 'id_producto')
    final productWithId = Map<String, dynamic>.from(product);
    if (productWithId['id'] == null && productWithId['id_producto'] != null) {
      productWithId['id'] = productWithId['id_producto'];
    }

    showDialog(
      context: context,
      builder:
          (context) => _ProductQuantityWithPriceDialog(
            product: productWithId,
            sourceLocation: _selectedSourceLocation,
            onProductAdded: (productData) {
              print('productData');
              print(productData);
              setState(() {
                _selectedProducts.add(productData);
              });
            },
          ),
    );
    print('_selectedProducts');
    print(_selectedProducts);
  }

  void _removeProductFromExtraction(int index) {
    setState(() {
      _selectedProducts.removeAt(index);
    });
  }

  double _calculateTotal() {
    return _selectedProducts.fold(
      0.0,
      (sum, product) =>
          sum +
          ((product['precio_unitario'] ?? 0.0) * (product['cantidad'] ?? 0.0)),
    );
  }

  void _showExtractionConfirmation() {
    showDialog(
      context: context,
      builder:
          (context) => AlertDialog(
            title: const Text(
              'Confirmar Venta por Acuerdo',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            content: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Ubicación origen
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.success.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: AppColors.success.withOpacity(0.3),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.location_on,
                          color: AppColors.success.withOpacity(0.7),
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Zona de Origen:',
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 12,
                                ),
                              ),
                              Text(
                                _selectedSourceLocation?.name ??
                                    'No seleccionada',
                                style: const TextStyle(fontSize: 14),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Lista de productos
                  const Text(
                    'Productos a Vender:',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                  const SizedBox(height: 8),
                  ..._selectedProducts.map((productData) {
                    return Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.success.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: AppColors.success.withOpacity(0.3),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Nombre del producto - ocupa todo el ancho
                          SizedBox(
                            width: double.infinity,
                            child: Text(
                              productData['denominacion'] ?? 'Sin nombre',
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),

                          // Primera fila: SKU y Variante
                          Row(
                            children: [
                              Expanded(
                                flex: 1,
                                child: Text(
                                  'SKU: ${productData['sku_producto'] ?? 'N/A'}',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                              if (productData['variante'] != null &&
                                  productData['variante'].toString().isNotEmpty)
                                Expanded(
                                  flex: 1,
                                  child: Text(
                                    'Variante: ${productData['variante']}',
                                    style: TextStyle(
                                      color: AppColors.success.withOpacity(0.6),
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),

                          // Segunda fila: Cantidad y Precio
                          Row(
                            children: [
                              Expanded(
                                flex: 1,
                                child: Text(
                                  'Cantidad: ${productData['cantidad']}',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                              Expanded(
                                flex: 1,
                                child: Text(
                                  'Precio: \$${(productData['precio_unitario'] ?? 0.0).toStringAsFixed(2)}',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w500,
                                    color: AppColors.success,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),

                          // Tercera fila: Subtotal - centrado y destacado
                          SizedBox(
                            width: double.infinity,
                            child: Text(
                              'Subtotal: \$${((productData['cantidad'] ?? 0.0) * (productData['precio_unitario'] ?? 0.0)).toStringAsFixed(2)}',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                color: AppColors.success,
                                fontSize: 16,
                              ),
                              textAlign: TextAlign.right,
                            ),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                  const SizedBox(height: 16),

                  // Total
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.success.withOpacity(0.2),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppColors.success),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'TOTAL:',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                          ),
                        ),
                        Text(
                          '\$${_calculateTotal().toStringAsFixed(2)}',
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 18,
                            color: AppColors.success,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Cliente y observaciones
                  if (_clienteController.text.isNotEmpty ||
                      _observacionesController.text.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.info.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: AppColors.info.withOpacity(0.3),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (_clienteController.text.isNotEmpty)
                            Text('Cliente: ${_clienteController.text}'),
                          if (_observacionesController.text.isNotEmpty)
                            Text(
                              'Observaciones: ${_observacionesController.text}',
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancelar'),
              ),
              ElevatedButton(
                onPressed: () {
                  Navigator.pop(context);
                  _submitExtraction();
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.success,
                ),
                child: const Text('Confirmar Venta'),
              ),
            ],
          ),
    );
  }

  Future<void> _submitExtraction() async {
    // Reiniciar valores del ticket de la venta anterior
    _lastClientNameForPrint = '';
    _lastObservationsForPrint = '';

    if (!_formKey.currentState!.validate()) return;
    if (_selectedProducts.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Debe seleccionar al menos un producto')),
      );
      return;
    }
    if (_selectedSourceLocation == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Debe seleccionar una zona de origen')),
      );
      return;
    }
    if (_selectedMotivoVenta == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Debe seleccionar un tipo de venta')),
      );
      return;
    }
    if (_selectedTPV == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Debe seleccionar un TPV')));
      return;
    }
    if (_selectedMedioPago == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Debe seleccionar un medio de pago')),
      );
      return;
    }

    setState(() => _isLoading = true);

    // Forzar cierre del teclado y confirmar el texto editado.
    FocusManager.instance.primaryFocus?.unfocus();

    // Capturar cliente/observaciones antes de que cualquier setState/clear
    // pueda perder el valor del controlador.
    final clienteNombre = _clienteInput.trim();
    final observacionesText = _observacionesInput.trim();

    _lastClientNameForPrint = clienteNombre;
    _lastObservationsForPrint = observacionesText;

    _savePersistedValues();

    try {
      final userPrefs = UserPreferencesService();
      final userUuid = await userPrefs.getUserId();
      final userData = await userPrefs.getUserData();
      final idTienda = userData['idTienda'] as int?;
      final idTpv = _selectedTPV!['id'] as int;

      if (userUuid == null || idTienda == null) {
        throw Exception('No se encontró información del usuario o tienda');
      }

      // Preparar productos usando el mismo formato que order_service.dart
      final productos =
          _selectedProducts.map((product) {
            return {
              'id_producto': product['meta']['id_producto'],
              'id_variante': product['id_variante'],
              'id_opcion_variante': product['id_opcion_variante'],
              'id_ubicacion': product['id_ubicacion'],
              'id_presentacion': product['meta']['id_presentacion'] ?? 1,
              'cantidad': product['cantidad'],
              'precio_unitario': product['precio_unitario'],
              'sku_producto':
                  product['sku_producto'] ?? product['id_producto'].toString(),
              'sku_ubicacion': product['sku_ubicacion'],
              'es_producto_venta':
                  true, // Mark as sales product like in order_service
            };
          }).toList();

      // Preparar observaciones con información del cliente y total
      String observaciones = '';
      if (clienteNombre.isNotEmpty) {
        observaciones += 'Cliente: $clienteNombre. ';
      }
      observaciones += 'Total: \$${_calculateTotal().toStringAsFixed(2)}. ';
      if (observacionesText.isNotEmpty) {
        observaciones += observacionesText;
      }

      final tipoVenta = _selectedMotivoVenta!['denominacion'] ?? 'Venta';

      print('📝 Registrando venta usando fn_registrar_venta:');
      print('   - Tipo: $tipoVenta');
      print('   - Productos: ${productos.length}');
      print('   - Total: CUP ${_calculateTotal().toStringAsFixed(2)}');
      print('   - TPV ID: $idTpv');

      // Usar fn_registrar_venta como en order_service.dart
      final rpcParams = {
        'p_codigo_promocion': null,
        'p_denominacion':
            'Venta por Acuerdo - ${DateTime.now().millisecondsSinceEpoch}',
        'p_estado_inicial': 1,
        'p_id_tpv': idTpv,
        'p_observaciones': observaciones,
        'p_productos': productos,
        'p_uuid': userUuid,
        'p_id_cliente': null,
      };

      print('=== PARAMETROS RPC fn_registrar_venta ===');
      print('p_codigo_promocion: ${rpcParams['p_codigo_promocion']}');
      print('p_denominacion: ${rpcParams['p_denominacion']}');
      print('p_estado_inicial: ${rpcParams['p_estado_inicial']}');
      print('p_id_tpv: ${rpcParams['p_id_tpv']}');
      print('p_observaciones: ${rpcParams['p_observaciones']}');
      print('p_uuid: ${rpcParams['p_uuid']}');
      print('p_productos (${productos.length} items): $productos');
      print('========================================');

      // Llamar a fn_registrar_venta usando Supabase directamente
      final response = await Supabase.instance.client.rpc(
        'fn_registrar_venta',
        params: rpcParams,
      );

      print('Respuesta fn_registrar_venta: $response');

      if (response != null && response['status'] == 'success') {
        final operationId = response['id_operacion'] as int?;
        if (operationId == null) {
          throw Exception('No se recibió ID de operación válido del servidor');
        }

        // Guardar ID por si el usuario regresa antes de completar y para imprimir
        setState(() {
          _pendingOperationId = operationId;
          _lastOperationIdForPrint = operationId;
        });

        print('✅ Venta registrada con ID: $operationId');

        // Registrar pagos usando fn_registrar_pago_venta como en order_service.dart
        try {
          final totalVenta = _calculateTotal();
          final idMedioPago = _selectedMedioPago!['id'];
          final medioPagoNombre =
              _selectedMedioPago!['denominacion'] ?? 'Desconocido';

          print('💳 Registrando pago:');
          print('   - Monto: CUP ${totalVenta.toStringAsFixed(2)}');
          print('   - Medio: $medioPagoNombre (ID: $idMedioPago)');

          // Preparar array de pagos
          List<Map<String, dynamic>> pagos = [
            {
              'id_medio_pago': idMedioPago,
              'monto': totalVenta,
              'referencia_pago':
                  'Venta por Acuerdo - ${DateTime.now().millisecondsSinceEpoch}',
            },
          ];

          // Llamar a fn_registrar_pago_venta
          final pagoResponse = await Supabase.instance.client.rpc(
            'fn_registrar_pago_venta',
            params: {'p_id_operacion_venta': operationId, 'p_pagos': pagos},
          );

          print('Respuesta fn_registrar_pago_venta: $pagoResponse');

          if (pagoResponse == true) {
            print('✅ Pago registrado exitosamente');
          } else {
            print(
              '⚠️ Advertencia: Respuesta inesperada del registro de pago: $pagoResponse',
            );
          }
        } catch (pagoError, stackTrace) {
          print('❌ Error al registrar pago vía RPC: $pagoError');
          print('🔴 Stack trace: $stackTrace');

          // Fallback: si fn_registrar_pago_venta rechaza el pago porque el
          // creador de la venta no es vendedor (ej. venta creada por gerente),
          // insertamos directamente en app_dat_pago_venta usando la RLS de
          // gerente/supervisor.
          try {
            final totalVenta = _calculateTotal();
            final idMedioPago = _selectedMedioPago!['id'];
            await Supabase.instance.client.from('app_dat_pago_venta').insert({
              'id_operacion_venta': operationId,
              'id_medio_pago': idMedioPago,
              'monto': totalVenta,
              'referencia_pago':
                  'Venta por Acuerdo - ${DateTime.now().millisecondsSinceEpoch}',
              'creado_por': userUuid,
              'importe_sin_descuento': totalVenta,
              'fecha_pago': DateTime.now().toIso8601String(),
            });
            print('✅ Pago registrado directamente (fallback)');
          } catch (fallbackError) {
            print('❌ Error al registrar pago (fallback): $fallbackError');

            // Mostrar advertencia pero no fallar la operación
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    'Advertencia: Venta registrada pero error en pago: $pagoError',
                  ),
                  backgroundColor: Colors.orange,
                  duration: const Duration(seconds: 5),
                ),
              );
            }
          }
        }

        // Completar operación automáticamente usando fn_registrar_cambio_estado_operacion
        try {
          print('🔄 Completando operación automáticamente...');

          final completeResponse = await Supabase.instance.client.rpc(
            'fn_registrar_cambio_estado_operacion',
            params: {
              'p_id_operacion': operationId,
              'p_nuevo_estado': 2, // Estado completado
              'p_uuid_usuario': userUuid,
            },
          );

          print(
            'Respuesta fn_registrar_cambio_estado_operacion: $completeResponse',
          );
          print('✅ Operación completada automáticamente');
          // Operación completada: ya no se puede cancelar
          if (mounted) setState(() => _pendingOperationId = null);
        } catch (completeError) {
          print('❌ Error al completar operación: $completeError');
          // No fallar la operación principal por esto
        }

        if (mounted) {
          // Capturar cliente/observaciones para el ticket antes de limpiar
          _lastClientNameForPrint = clienteNombre;
          _lastObservationsForPrint = observacionesText;

          // Limpiar campos de cliente y observaciones
          _clienteController.clear();
          _observacionesController.clear();
          _lastCliente = '';
          _lastObservaciones = '';

          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Venta por acuerdo registrada y completada exitosamente',
              ),
              backgroundColor: AppColors.success,
            ),
          );

          // ✅ Mostrar diálogo de impresión INMEDIATAMENTE (sin delay)
          // El diálogo se mostrará antes de que se cierre la pantalla
          _showPrintDialog();
        }
      } else {
        throw Exception(
          response?['message'] ?? 'Error en el registro de venta',
        );
      }
    } catch (e) {
      print('❌ Error en _submitExtraction: $e');
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Error al registrar venta: $e')));
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<String?> _showOfferCurrencyDialog({required String initialCurrency}) {
    const currencies = <String>['CUP', 'USD', 'EUR', 'MLC'];
    final normalizedInitial =
        currencies.contains(initialCurrency) ? initialCurrency : currencies[0];

    return showDialog<String>(
      context: context,
      builder: (dialogContext) {
        String selectedCurrency = normalizedInitial;

        return StatefulBuilder(
          builder: (context, setStateDialog) {
            return AlertDialog(
              title: const Text('Moneda de la oferta'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ...currencies.map(
                      (c) => RadioListTile<String>(
                        value: c,
                        groupValue: selectedCurrency,
                        onChanged: (value) {
                          if (value == null) return;
                          setStateDialog(() {
                            selectedCurrency = value;
                          });
                        },
                        title: Text(c),
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Cancelar'),
                ),
                ElevatedButton(
                  onPressed: () =>
                      Navigator.pop(dialogContext, selectedCurrency),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.success,
                  ),
                  child: const Text('Generar PDF'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _onOfferPdfPressed() async {
    if (_selectedProducts.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Debe seleccionar al menos un producto')),
      );
      return;
    }

    final selectedCurrency = await _showOfferCurrencyDialog(
      initialCurrency: _offerCurrencyCode,
    );
    if (selectedCurrency == null) return;

    if (!mounted) return;
    setState(() {
      _offerCurrencyCode = selectedCurrency;
    });

    await _generateOfferPdf(currencyCode: selectedCurrency);
  }

  Future<void> _generateOfferPdf({required String currencyCode}) async {
    if (_selectedProducts.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Debe seleccionar al menos un producto')),
      );
      return;
    }

    setState(() => _isGeneratingOffer = true);

    try {
      final userPrefs = UserPreferencesService();
      final userData = await userPrefs.getUserData();
      final idTienda = userData['idTienda'] as int?;

      Map<String, dynamic>? tiendaData;
      if (idTienda != null) {
        tiendaData =
            await Supabase.instance.client
                .from('app_dat_tienda')
                .select('denominacion, direccion, ubicacion')
                .eq('id', idTienda)
                .maybeSingle();
      }

      final storeName =
          (tiendaData?['denominacion'] ?? 'Tienda').toString().trim().isEmpty
              ? 'Tienda'
              : (tiendaData?['denominacion'] ?? 'Tienda').toString();

      final storeAddress = (tiendaData?['direccion'])?.toString();
      final storeLocation = (tiendaData?['ubicacion'])?.toString();

      final productsForPdf =
          _selectedProducts.map<Map<String, dynamic>>((p) {
            return {
              'denominacion': p['denominacion'],
              'sku_producto': p['sku_producto'],
              'cantidad': p['cantidad'],
              'precio_unitario': p['precio_unitario'],
              'descripcion': p['descripcion'],
              'descripcion_corta': p['descripcion_corta'],
            };
          }).toList();

      await ExportService().exportCommercialOfferPdf(
        context: context,
        storeName: storeName,
        storeAddress: storeAddress,
        storeLocation: storeLocation,
        currencyCode: currencyCode,
        offerTitle: 'OFERTA COMERCIAL',
        issuedAt: DateTime.now(),
        clientName:
            _clienteController.text.isEmpty ? null : _clienteController.text,
        observations:
            _observacionesController.text.isEmpty
                ? null
                : _observacionesController.text,
        products: productsForPdf,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Error al generar oferta: $e')));
      }
    } finally {
      if (mounted) {
        setState(() => _isGeneratingOffer = false);
      }
    }
  }

  Future<void> _cancelarOperacionPendiente() async {
    final opId = _pendingOperationId;
    if (opId == null) return;

    try {
      final userPrefs = UserPreferencesService();
      final userUuid = await userPrefs.getUserId();

      await Supabase.instance.client.rpc(
        'fn_registrar_cambio_estado_operacion',
        params: {
          'p_id_operacion': opId,
          'p_nuevo_estado': 4, // Estado cancelado
          'p_uuid_usuario': userUuid,
        },
      );

      print('↩️ Operación #$opId cancelada por regreso del usuario');
    } catch (e) {
      print('❌ Error cancelando operación pendiente: $e');
    } finally {
      if (mounted) setState(() => _pendingOperationId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (_pendingOperationId != null) {
          final confirmar = await showDialog<bool>(
            context: context,
            builder:
                (ctx) => AlertDialog(
                  title: const Text('Cancelar operación'),
                  content: const Text(
                    '¿Desea cancelar la operación en curso y regresar?',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('No'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.red,
                      ),
                      child: const Text('Sí, cancelar'),
                    ),
                  ],
                ),
          );
          if (confirmar == true) {
            await _cancelarOperacionPendiente();
            if (mounted) Navigator.pop(context);
          }
        } else {
          Navigator.pop(context);
        }
      },
      child: Scaffold(
      appBar: AppBar(
        title: const Text('Venta por Acuerdo'),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () async {
            if (_pendingOperationId != null) {
              final confirmar = await showDialog<bool>(
                context: context,
                builder:
                    (ctx) => AlertDialog(
                      title: const Text('Cancelar operación'),
                      content: const Text(
                        '¿Desea cancelar la operación en curso y regresar?',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          child: const Text('No'),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.red,
                          ),
                          child: const Text('Sí, cancelar'),
                        ),
                      ],
                    ),
              );
              if (confirmar == true) {
                await _cancelarOperacionPendiente();
                if (mounted) Navigator.pop(context);
              }
            } else {
              Navigator.pop(context);
            }
          },
        ),
      ),
      body: Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16.0),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Selector de ubicación usando componente reutilizable
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: LocationSelectorWidget(
                          type: LocationSelectorType.single,
                          title: 'Zona de Origen',
                          includeConsignations: true,
                          subtitle:
                              'Seleccione la zona desde donde se venderán los productos',
                          selectedLocation: _selectedSourceLocation,
                          onLocationChanged: (location) {
                            setState(() {
                              _selectedSourceLocation = location;
                              _selectedProducts.clear();
                            });
                          },
                          validationMessage:
                              _selectedSourceLocation == null
                                  ? 'Debe seleccionar una zona de origen'
                                  : null,
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),

                    // Información del cliente
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Información de la Venta',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 16),
                            // Dropdown de Tipo de Venta
                            if (_isLoadingMotivos)
                              const Center(
                                child: Padding(
                                  padding: EdgeInsets.all(16.0),
                                  child: CircularProgressIndicator(),
                                ),
                              )
                            else if (_motivoVentaOptions.isEmpty)
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: Colors.orange.withOpacity(0.1),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: Colors.orange.withOpacity(0.3),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.warning_amber,
                                      color: Colors.orange[700],
                                    ),
                                    const SizedBox(width: 12),
                                    const Expanded(
                                      child: Text(
                                        'No hay tipos de venta configurados en el sistema',
                                        style: TextStyle(fontSize: 14),
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            else
                              DropdownButtonFormField<Map<String, dynamic>>(
                                value: _selectedMotivoVenta,
                                decoration: const InputDecoration(
                                  labelText: 'Tipo de Venta',
                                  border: OutlineInputBorder(),
                                  prefixIcon: Icon(Icons.sell),
                                  hintText: 'Seleccione el tipo de venta',
                                ),
                                items:
                                    _motivoVentaOptions.map((motivo) {
                                      return DropdownMenuItem(
                                        value: motivo,
                                        child: Text(
                                          motivo['denominacion'] ??
                                              'Sin nombre',
                                          style: const TextStyle(fontSize: 14),
                                        ),
                                      );
                                    }).toList(),
                                onChanged: (motivo) {
                                  setState(() => _selectedMotivoVenta = motivo);
                                },
                                validator: (value) {
                                  if (value == null) {
                                    return 'Debe seleccionar un tipo de venta';
                                  }
                                  return null;
                                },
                              ),
                            const SizedBox(height: 16),
                            // Dropdown de TPV
                            if (_isLoadingTPVs)
                              const Center(
                                child: Padding(
                                  padding: EdgeInsets.all(16.0),
                                  child: CircularProgressIndicator(),
                                ),
                              )
                            else if (_tpvOptions.isEmpty)
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: Colors.orange.withOpacity(0.1),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: Colors.orange.withOpacity(0.3),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.warning_amber,
                                      color: Colors.orange[700],
                                    ),
                                    const SizedBox(width: 12),
                                    const Expanded(
                                      child: Text(
                                        'No hay TPVs configurados en el sistema',
                                        style: TextStyle(fontSize: 14),
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            else
                              DropdownButtonFormField<Map<String, dynamic>>(
                                value: _selectedTPV,
                                decoration: const InputDecoration(
                                  labelText: 'Punto de Venta (TPV)',
                                  border: OutlineInputBorder(),
                                  prefixIcon: Icon(Icons.point_of_sale),
                                  hintText: 'Seleccione el TPV',
                                ),
                                items:
                                    _tpvOptions.map((tpv) {
                                      return DropdownMenuItem(
                                        value: tpv,
                                        child: Text(
                                          tpv['denominacion'] ?? 'Sin nombre',
                                          style: const TextStyle(fontSize: 14),
                                        ),
                                      );
                                    }).toList(),
                                onChanged: (tpv) {
                                  setState(() => _selectedTPV = tpv);
                                },
                                validator: (value) {
                                  if (value == null) {
                                    return 'Debe seleccionar un TPV';
                                  }
                                  return null;
                                },
                              ),
                            const SizedBox(height: 16),
                            // Dropdown de Medio de Pago
                            if (_isLoadingMediosPago)
                              const Center(
                                child: Padding(
                                  padding: EdgeInsets.all(16.0),
                                  child: CircularProgressIndicator(),
                                ),
                              )
                            else if (_medioPagoOptions.isEmpty)
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: Colors.orange.withOpacity(0.1),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: Colors.orange.withOpacity(0.3),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.warning_amber,
                                      color: Colors.orange[700],
                                    ),
                                    const SizedBox(width: 12),
                                    const Expanded(
                                      child: Text(
                                        'No hay medios de pago configurados',
                                        style: TextStyle(fontSize: 14),
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            else
                              DropdownButtonFormField<Map<String, dynamic>>(
                                value: _selectedMedioPago,
                                isExpanded: true,
                                decoration: const InputDecoration(
                                  labelText: 'Medio de Pago',
                                  border: OutlineInputBorder(),
                                  prefixIcon: Icon(Icons.payment),
                                  hintText: 'Seleccione el medio de pago',
                                ),
                                items:
                                    _medioPagoOptions.map((medio) {
                                      return DropdownMenuItem(
                                        value: medio,
                                        child: Row(
                                          children: [
                                            Icon(
                                              medio['es_efectivo'] == true
                                                  ? Icons.money
                                                  : medio['es_digital'] == true
                                                  ? Icons.credit_card
                                                  : Icons.payment,
                                              size: 18,
                                              color: Colors.grey[600],
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                medio['denominacion'] ??
                                                    'Sin nombre',
                                                style: const TextStyle(
                                                  fontSize: 14,
                                                ),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ],
                                        ),
                                      );
                                    }).toList(),
                                onChanged: (medio) {
                                  setState(() => _selectedMedioPago = medio);
                                },
                                validator: (value) {
                                  if (value == null) {
                                    return 'Debe seleccionar un medio de pago';
                                  }
                                  return null;
                                },
                              ),
                            const SizedBox(height: 16),
                            TextFormField(
                              controller: _clienteController,
                              decoration: const InputDecoration(
                                labelText: 'Cliente',
                                border: OutlineInputBorder(),
                                prefixIcon: Icon(Icons.person),
                                hintText: 'Nombre del cliente (opcional)',
                              ),
                            ),
                            const SizedBox(height: 16),
                            TextFormField(
                              controller: _observacionesController,
                              decoration: const InputDecoration(
                                labelText: 'Observaciones',
                                border: OutlineInputBorder(),
                                prefixIcon: Icon(Icons.notes),
                                hintText: 'Detalles adicionales (opcional)',
                              ),
                              maxLines: 2,
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),

                    // Selector de productos usando componente reutilizable
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Seleccionar Productos',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 16),
                            if (_selectedSourceLocation == null)
                              Container(
                                padding: const EdgeInsets.all(16),
                                decoration: BoxDecoration(
                                  color: Colors.orange.withOpacity(0.1),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: Colors.orange.withOpacity(0.3),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.info_outline,
                                      color: Colors.orange[700],
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Text(
                                        'Seleccione una zona de origen para ver productos disponibles',
                                        style: TextStyle(
                                          color: Colors.orange[700],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            else
                              SizedBox(
                                height: 300,
                                child: ProductSelectorWidget(
                                  key: ValueKey(
                                    'product_selector_${_selectedSourceLocation!.id}',
                                  ),
                                  searchType: ProductSearchType.withStock,
                                  requireInventory: true,
                                  locationId: int.tryParse(
                                    _selectedSourceLocation!.id,
                                  ),
                                  searchHint: 'Buscar productos para vender...',
                                  onProductSelected: _addProductToExtraction,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),

                    // Lista de productos seleccionados
                    if (_selectedProducts.isNotEmpty)
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text(
                                    'Productos Seleccionados',
                                    style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  Text(
                                    '${_selectedProducts.length} items',
                                    style: const TextStyle(
                                      color: AppColors.success,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 16),
                              ListView.separated(
                                shrinkWrap: true,
                                physics: const NeverScrollableScrollPhysics(),
                                itemCount: _selectedProducts.length,
                                separatorBuilder:
                                    (context, index) => const Divider(),
                                itemBuilder: (context, index) {
                                  final product = _selectedProducts[index];
                                  return ListTile(
                                    contentPadding: EdgeInsets.zero,
                                    title: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '${product['denominacion']}',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        // Mostrar descripción si está habilitado y existe
                                        if (_showDescriptionInSelectors &&
                                            _hasDescription(product)) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            _getProductDescription(product),
                                            style: TextStyle(
                                              fontSize: 13,
                                              color: Colors.grey[600],
                                              fontStyle: FontStyle.italic,
                                            ),
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ],
                                        if (product['sku_producto'] != null &&
                                            product['sku_producto']
                                                .toString()
                                                .isNotEmpty) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            'SKU: ${product['sku_producto']}',
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: Colors.grey[600],
                                              fontFamily: 'monospace',
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                    subtitle: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'Cantidad: ${product['cantidad']}',
                                        ),
                                        Text(
                                          'Precio: CUP ${(product['precio_unitario'] ?? 0.0).toStringAsFixed(2)}',
                                          style: const TextStyle(
                                            color: AppColors.success,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                        Text(
                                          'Subtotal: CUP ${((product['cantidad'] ?? 0.0) * (product['precio_unitario'] ?? 0.0)).toStringAsFixed(2)}',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ],
                                    ),
                                    trailing: IconButton(
                                      icon: const Icon(
                                        Icons.delete,
                                        color: Colors.red,
                                      ),
                                      onPressed: () {
                                        _removeProductFromExtraction(index);
                                      },
                                    ),
                                  );
                                },
                              ),
                              const Divider(),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text(
                                    'TOTAL:',
                                    style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  Text(
                                    'CUP ${_calculateTotal().toStringAsFixed(2)}',
                                    style: const TextStyle(
                                      fontSize: 20,
                                      fontWeight: FontWeight.bold,
                                      color: AppColors.success,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          // Botón fijo en la parte inferior
          if (_selectedProducts.isNotEmpty)
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                boxShadow: [
                  BoxShadow(
                    color: Colors.grey.withOpacity(0.2),
                    spreadRadius: 1,
                    blurRadius: 3,
                    offset: const Offset(0, -2),
                  ),
                ],
              ),
              child: SafeArea(
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed:
                            (_isLoading || _isGeneratingOffer)
                                ? null
                                : _onOfferPdfPressed,
                        icon:
                            _isGeneratingOffer
                                ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                                : const Icon(Icons.picture_as_pdf),
                        label: const Text('Oferta PDF'),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                          side: const BorderSide(color: AppColors.success),
                          foregroundColor: AppColors.success,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: ElevatedButton(
                        onPressed:
                            (_isLoading || _isGeneratingOffer)
                                ? null
                                : _showExtractionConfirmation,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.success,
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        child:
                            _isLoading
                                ? const CircularProgressIndicator(
                                  color: Colors.white,
                                )
                                : Text(
                                  'Confirmar Venta (${_selectedProducts.length} productos)',
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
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

  /// Verifica si el producto tiene descripción disponible
  bool _hasDescription(Map<String, dynamic> product) {
    final descripcion = product['descripcion'];
    final descripcionCorta = product['descripcion_corta'];

    return (descripcion != null && descripcion.toString().isNotEmpty) ||
        (descripcionCorta != null && descripcionCorta.toString().isNotEmpty);
  }

  /// Obtiene la descripción del producto, priorizando descripcion sobre descripcion_corta
  String _getProductDescription(Map<String, dynamic> product) {
    final descripcion = product['descripcion'];
    final descripcionCorta = product['descripcion_corta'];

    if (descripcion != null && descripcion.toString().isNotEmpty) {
      return descripcion.toString();
    } else if (descripcionCorta != null &&
        descripcionCorta.toString().isNotEmpty) {
      return descripcionCorta.toString();
    }

    return '';
  }

  /// 🖨️ Mostrar diálogo de impresión después de completar la extracción
  void _showPrintDialog() {
    showDialog(
      context: context,
      barrierDismissible: false, // Evitar cerrar tocando afuera
      builder:
          (context) => AlertDialog(
            title: Row(
              children: [
                const Icon(Icons.print, color: Color(0xFF4A90E2)),
                const SizedBox(width: 8),
                const Expanded(child: Text('¿Deseas imprimir el ticket?')),
              ],
            ),
            content: const Text(
              'Se imprimirá un ticket con los detalles de la venta por acuerdo.',
            ),
            actions: [
              TextButton(
                onPressed: () {
                  Navigator.pop(context); // Cerrar diálogo
                  Navigator.pop(context); // Cerrar pantalla
                },
                child: const Text('No'),
              ),
              ElevatedButton.icon(
                onPressed: () {
                  Navigator.pop(context); // Cerrar diálogo
                  _printExtractionTicket(); // Iniciar impresión
                  // La pantalla se cerrará después de que termine la impresión
                },
                icon: const Icon(Icons.print),
                label: const Text('Sí, Imprimir'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF4A90E2),
                  foregroundColor: Colors.white,
                ),
              ),
            ],
          ),
    );
  }

  /// Diálogo: moneda del ticket (USD = precio USD del producto; CUP = pide tasa).
  Future<String?> _showPrintCurrencyDialog() {
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        String selected = _printCurrencyCode == 'USD' ? 'USD' : 'CUP';
        return StatefulBuilder(
          builder: (context, setStateDialog) {
            return AlertDialog(
              title: const Text('Moneda del ticket'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Elige en qué moneda se imprimirán los precios.',
                  ),
                  const SizedBox(height: 8),
                  RadioListTile<String>(
                    value: 'USD',
                    groupValue: selected,
                    onChanged: (v) {
                      if (v == null) return;
                      setStateDialog(() => selected = v);
                    },
                    title: const Text('USD'),
                    subtitle: const Text(
                      'Usa el precio en USD del producto',
                    ),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                  ),
                  RadioListTile<String>(
                    value: 'CUP',
                    groupValue: selected,
                    onChanged: (v) {
                      if (v == null) return;
                      setStateDialog(() => selected = v);
                    },
                    title: const Text('CUP'),
                    subtitle: const Text(
                      'Pide la tasa USD→CUP para convertir al imprimir',
                    ),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Cancelar'),
                ),
                ElevatedButton(
                  onPressed: () => Navigator.pop(dialogContext, selected),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF4A90E2),
                    foregroundColor: Colors.white,
                  ),
                  child: const Text('Continuar'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  /// Diálogo: tasa de cambio para imprimir en CUP (precio_usd × tasa).
  Future<double?> _showPrintExchangeRateDialog() async {
    double suggested = 1;
    try {
      suggested = await CurrencyService.getEffectiveUsdToCupRate();
      if (suggested <= 0) suggested = 1;
    } catch (_) {}

    final controller = TextEditingController(
      text: suggested.toStringAsFixed(2),
    );

    final result = await showDialog<double>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Tasa USD → CUP'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Ingresa la tasa que se usará para imprimir los precios en CUP '
                '(precio USD del producto × tasa).',
              ),
              const SizedBox(height: 16),
              TextField(
                controller: controller,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Tasa',
                  suffixText: 'CUP / USD',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancelar'),
            ),
            ElevatedButton(
              onPressed: () {
                final parsed = double.tryParse(
                  controller.text.trim().replaceAll(',', '.'),
                );
                if (parsed == null || parsed <= 0) {
                  ScaffoldMessenger.of(dialogContext).showSnackBar(
                    const SnackBar(
                      content: Text('Ingresa una tasa válida mayor que 0'),
                    ),
                  );
                  return;
                }
                Navigator.pop(dialogContext, parsed);
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF4A90E2),
                foregroundColor: Colors.white,
              ),
              child: const Text('Usar tasa'),
            ),
          ],
        );
      },
    );

    controller.dispose();
    return result;
  }

  /// Precio unitario para el ticket según moneda/tasa de impresión.
  double _unitPriceForPrint(Map<String, dynamic> product) {
    final usd = (product['precio_venta_usd'] as num?)?.toDouble();
    final cupFallback = (product['precio_unitario'] as num?)?.toDouble() ?? 0.0;

    if (_printCurrencyCode == 'USD') {
      return usd ?? cupFallback;
    }

    // CUP: precio USD × tasa; si no hay USD, usa el precio unitario CUP de la venta.
    final rate = _printExchangeRate;
    if (usd != null && rate != null && rate > 0) {
      return usd * rate;
    }
    return cupFallback;
  }

  /// Asegura que cada producto tenga precio_venta_usd si existe en BD.
  Future<void> _ensureUsdPricesForPrint() async {
    for (var i = 0; i < _selectedProducts.length; i++) {
      final p = _selectedProducts[i];
      if (p['precio_venta_usd'] != null) continue;
      final idRaw = p['id_producto'] ?? p['id'];
      final id =
          idRaw is int
              ? idRaw
              : int.tryParse(idRaw?.toString() ?? '');
      if (id == null) continue;
      try {


        final rows = await Supabase.instance.client
            .from('app_v_precio_venta_base_vigente')
            .select('id, precio_venta_usd')
            .eq('id_producto', id)
            
            .order('id', ascending: false)
            .limit(1);
        if (rows.isNotEmpty) {
          final usd = (rows.first['precio_venta_usd'] as num?)?.toDouble();
          if (usd != null) {
            _selectedProducts[i] = {...p, 'precio_venta_usd': usd};
          }
        }
      } catch (e) {
        print('⚠️ No se pudo obtener precio USD del producto $id: $e');
      }
    }
  }

  /// 🖨️ Método para imprimir ticket de extracción - Seleccionar tipo de impresora
  Future<void> _printExtractionTicket() async {
    try {
      print('🖨️ Iniciando impresión de ticket de extracción...');

      if (!mounted) return;

      // Verificar si hay productos para imprimir
      if (_selectedProducts.isEmpty) {
        if (mounted)
          _showErrorDialog('Error', 'No hay productos para imprimir');
        return;
      }

      // 1) Siempre imprimir en CUP usando el precio unitario de la venta.
      //    Se omite la selección de moneda temporalmente mientras se corrige la lógica.
      setState(() {
        _printCurrencyCode = 'CUP';
        _printExchangeRate = null;
      });

      // 2) Si hay una impresora guardada por defecto, usarla directamente.
      String? printerType;
      final prefs = PrinterPreferencesService();
      final savedWifi = await prefs.getDefaultWiFiPrinter();
      final savedBt = await prefs.getDefaultBluetoothPrinter();

      if (savedWifi != null && savedBt == null) {
        print('✅ Impresora WiFi por defecto encontrada, imprimiendo directamente...');
        await _printExtractionTicketWiFi(preselected: savedWifi);
        return;
      }
      if (savedBt != null && savedWifi == null) {
        print('✅ Impresora Bluetooth por defecto encontrada, imprimiendo directamente...');
        final savedDevice = BluetoothInfo(
          name: savedBt['name']?.toString() ?? 'Impresora BT',
          macAdress: savedBt['mac']?.toString() ?? '',
        );
        await _printExtractionTicketBluetooth(preselected: savedDevice);
        return;
      }

      // 3) Si hay ambas o ninguna, dejar que el usuario elija el tipo.
      printerType = await showDialog<String>(
        context: context,
        builder:
            (context) => AlertDialog(
              title: Row(
                children: [
                  const Icon(Icons.print, color: Color(0xFF4A90E2)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: const Text(
                      'Seleccionar Impresora',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('¿Cómo deseas imprimir el ticket?'),
                  const SizedBox(height: 16),
                  ListTile(
                    leading: const Icon(Icons.wifi, color: Color(0xFF10B981)),
                    title: const Text('Impresora WiFi'),
                    subtitle: const Text('Imprimir por red WiFi'),
                    onTap: () => Navigator.pop(context, 'wifi'),
                  ),
                  ListTile(
                    leading: const Icon(
                      Icons.bluetooth,
                      color: Color(0xFF4A90E2),
                    ),
                    title: const Text('Impresora Bluetooth'),
                    subtitle: const Text('Imprimir por Bluetooth'),
                    onTap: () => Navigator.pop(context, 'bluetooth'),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Cancelar'),
                ),
              ],
            ),
      );

      if (printerType == null || !mounted) return;

      if (printerType == 'wifi') {
        await _printExtractionTicketWiFi();
      } else {
        await _printExtractionTicketBluetooth();
      }
    } catch (e) {
      print('❌ Error en _printExtractionTicket: $e');
      if (mounted) {
        _showErrorDialog('Error', 'Ocurrió un error al imprimir: $e');
      }
    }
  }

  /// 🖨️ Imprimir ticket usando WiFi
  Future<void> _printExtractionTicketWiFi({
    Map<String, dynamic>? preselected,
  }) async {
    try {
      print('📶 Imprimiendo por WiFi...');

      if (!mounted) return;

      final wifiService = WiFiPrinterService();

      Map<String, dynamic>? selectedPrinter = preselected;
      if (selectedPrinter == null) {
        // Mostrar diálogo de selección de impresora WiFi
        selectedPrinter = await wifiService.showPrinterSelectionDialog(
          context,
          allowSaveDefault: _guardarImpresoraPorDefecto,
        );
        if (selectedPrinter == null) {
          print('❌ No se seleccionó impresora WiFi');
          return;
        }
      }

      if (!mounted) return;

      // Mostrar diálogo de progreso
      showDialog(
        context: context,
        barrierDismissible: false,
        builder:
            (context) => const AlertDialog(
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(color: Color(0xFF10B981)),
                  SizedBox(height: 16),
                  Text('Imprimiendo por WiFi...'),
                ],
              ),
            ),
      );

      // Conectar e imprimir
      bool connected = await wifiService.connectToPrinter(
        selectedPrinter['ip'],
        port: selectedPrinter['port'] ?? 9100,
      );

      if (!connected) {
        if (mounted) {
          Navigator.pop(context);
          _showErrorDialog(
            'Error de Conexión',
            'No se pudo conectar a la impresora WiFi',
          );
        }
        return;
      }

      // Generar ticket
      final profile = await CapabilityProfile.load();
      final generator = Generator(PaperSize.mm58, profile);

      final currentStore = await UserPreferencesService().getCurrentStoreInfo();
      final storeName = (currentStore?['denominacion'] as String?)?.isNotEmpty == true
          ? currentStore!['denominacion'] as String
          : 'INVENTTIA';
      final operationId = _lastOperationIdForPrint;
      DateTime? operationCreatedAt = _lastOperationCreatedAtForPrint;
      if (operationId != null && operationCreatedAt == null) {
        try {
          final opData = await Supabase.instance.client
              .from('app_dat_operaciones')
              .select('created_at')
              .eq('id', operationId)
              .single();
          operationCreatedAt = DateTime.parse(opData['created_at'] as String);
          _lastOperationCreatedAtForPrint = operationCreatedAt;
        } catch (e) {
          print('⚠️ No se pudo obtener fecha de la operación: $e');
        }
      }

      // Imprimir según configuración de tienda
      // 'caja' (recibo de caja) es un ticket de la venta del TPV; la extracción
      // solo tiene ticket de cliente y de almacén.
      final ticketsExtraccion =
          _ticketsAImprimir.where((t) => t != 'caja').toList();
      final ticketsToPrint =
          ticketsExtraccion.isNotEmpty ? ticketsExtraccion : ['cliente'];
      var allPrinted = true;

      for (var t = 0; t < ticketsToPrint.length; t++) {
        final ticketType = ticketsToPrint[t];
        final copies = _copiasPorTicket[ticketType] ?? 1;

        for (var c = 0; c < copies; c++) {
          print('📄 Imprimiendo $ticketType copia ${c + 1}/$copies');
          final bytes = _generateExtractionTicket(
            generator,
            ticketType: ticketType,
            storeName: storeName,
            operationId: operationId,
            operationCreatedAt: operationCreatedAt,
          );
          final printed = await wifiService.sendRawBytes(bytes);

          if (!printed) {
            allPrinted = false;
            await wifiService.disconnect();
            if (!mounted) return;
            Navigator.pop(context);
            _showErrorDialog(
              'Error',
              'No se pudo imprimir el ticket de ${_ticketDisplayName(ticketType)}',
            );
            return;
          }

          // Pausa entre copias del mismo ticket
          if (c < copies - 1) {
            await Future.delayed(const Duration(seconds: 2));
          }
        }

        // Pausa entre tickets distintos
        if (t < ticketsToPrint.length - 1) {
          await Future.delayed(const Duration(seconds: 3));
        }
      }

      await wifiService.disconnect();

      if (!mounted) return;
      Navigator.pop(context);

      if (allPrinted) {
        print('✅ Copias impresas exitosamente');
        _showSuccessDialog(
          '¡Impreso!',
          'Las copias configuradas se imprimieron correctamente por WiFi',
        );
        Future.delayed(const Duration(seconds: 2), () {
          if (mounted) {
            Navigator.pop(context); // Cerrar diálogo
            Navigator.pop(context); // Cerrar pantalla
          }
        });
      }
    } catch (e) {
      print('❌ Error imprimiendo por WiFi: $e');
      if (mounted) {
        try {
          Navigator.pop(context);
        } catch (_) {}
        _showErrorDialog('Error WiFi', 'Error al imprimir por WiFi: $e');
      }
    }
  }

  String _ticketDisplayName(String ticketType) {
    switch (ticketType) {
      case 'cliente':
        return 'cliente';
      case 'almacen':
        return 'almacén';
      default:
        return ticketType;
    }
  }

  /// 🖨️ Imprimir ticket usando Bluetooth
  Future<void> _printExtractionTicketBluetooth({
    BluetoothInfo? preselected,
  }) async {
    try {
      print('📱 Imprimiendo por Bluetooth...');

      if (!mounted) return;

      final printerManager = PrinterManager();
      final bluetoothService = printerManager.bluetoothService;

      BluetoothInfo? selectedDevice = preselected;

      if (selectedDevice == null) {
        // Mostrar diálogo de confirmación solo si no hay impresora preseleccionada
        bool shouldPrint = await printerManager.showPrintConfirmationDialog(
          context,
        );
        if (!shouldPrint || !mounted) return;

        // Seleccionar dispositivo Bluetooth
        selectedDevice = await bluetoothService.showDeviceSelectionDialog(
          context,
          allowSaveDefault: _guardarImpresoraPorDefecto,
        );
        if (selectedDevice == null || !mounted) return;
      } else {
        // Inicializar Bluetooth si se usa la impresora guardada
        final ok = await bluetoothService.initializeBluetooth(context);
        if (!ok) {
          _showErrorDialog(
            'Bluetooth',
            'No se pudo inicializar Bluetooth.',
          );
          return;
        }
      }

      // ✅ Verificar si el widget sigue montado
      if (!mounted) {
        print('⚠️ Widget desmontado después de seleccionar dispositivo');
        return;
      }

      // Paso 3: Mostrar diálogo de progreso - Conectando
      print('🔌 Paso 3: Conectando a impresora');
      showDialog(
        context: context,
        barrierDismissible: false,
        builder:
            (context) => AlertDialog(
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: const [
                  CircularProgressIndicator(color: Color(0xFF4A90E2)),
                  SizedBox(height: 16),
                  Text('Conectando a impresora...'),
                ],
              ),
            ),
      );

      // Conectar a la impresora
      bool connected = await bluetoothService.connectToDevice(selectedDevice);
      if (!connected) {
        if (mounted) {
          Navigator.pop(context);
          _showErrorDialog(
            'Conexión Fallida',
            'No se pudo conectar a la impresora',
          );
        }
        return;
      }

      // ✅ Verificar si el widget sigue montado
      if (!mounted) {
        print('⚠️ Widget desmontado después de conectar');
        await bluetoothService.disconnect();
        return;
      }

      // Paso 4: Actualizar diálogo - Imprimiendo
      print('🖨️ Paso 4: Imprimiendo ticket');
      Navigator.pop(context);
      showDialog(
        context: context,
        barrierDismissible: false,
        builder:
            (context) => AlertDialog(
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: const [
                  CircularProgressIndicator(color: Color(0xFF4A90E2)),
                  SizedBox(height: 16),
                  Text('Imprimiendo ticket...'),
                ],
              ),
            ),
      );

      // Generar y enviar tickets según configuración de tienda
      final profile = await CapabilityProfile.load();
      final generator = Generator(PaperSize.mm58, profile);

      final currentStore = await UserPreferencesService().getCurrentStoreInfo();
      final storeName = (currentStore?['denominacion'] as String?)?.isNotEmpty == true
          ? currentStore!['denominacion'] as String
          : 'INVENTTIA';
      final operationId = _lastOperationIdForPrint;
      DateTime? operationCreatedAt = _lastOperationCreatedAtForPrint;
      if (operationId != null && operationCreatedAt == null) {
        try {
          final opData = await Supabase.instance.client
              .from('app_dat_operaciones')
              .select('created_at')
              .eq('id', operationId)
              .single();
          operationCreatedAt = DateTime.parse(opData['created_at'] as String);
          _lastOperationCreatedAtForPrint = operationCreatedAt;
        } catch (e) {
          print('⚠️ No se pudo obtener fecha de la operación: $e');
        }
      }

      // 'caja' (recibo de caja) es un ticket de la venta del TPV; la extracción
      // solo tiene ticket de cliente y de almacén.
      final ticketsExtraccion =
          _ticketsAImprimir.where((t) => t != 'caja').toList();
      final ticketsToPrint =
          ticketsExtraccion.isNotEmpty ? ticketsExtraccion : ['cliente'];
      var allPrinted = true;

      for (var t = 0; t < ticketsToPrint.length; t++) {
        final ticketType = ticketsToPrint[t];
        final copies = _copiasPorTicket[ticketType] ?? 1;

        for (var c = 0; c < copies; c++) {
          print(
            '📄 Imprimiendo $ticketType copia ${c + 1}/$copies',
          );
          final bytes = _generateExtractionTicket(
            generator,
            ticketType: ticketType,
            storeName: storeName,
            operationId: operationId,
            operationCreatedAt: operationCreatedAt,
          );
          final printed = await bluetoothService.writeBytesSafe(
            bytes,
            jobName: 'Extraction Ticket $ticketType ${c + 1}',
            settleAfter: false,
          );

          if (!printed) {
            allPrinted = false;
            await bluetoothService.disconnect();
            if (!mounted) return;
            Navigator.pop(context);
            _showErrorDialog(
              'Error',
              'No se pudo imprimir el ticket de ${_ticketDisplayName(ticketType)}',
            );
            return;
          }

          // Pausa entre copias del mismo ticket
          if (c < copies - 1) {
            await Future.delayed(const Duration(seconds: 2));
          }
        }

        // Pausa entre tickets distintos
        if (t < ticketsToPrint.length - 1) {
          await Future.delayed(const Duration(seconds: 3));
        }
      }

      // Desconectar
      await bluetoothService.disconnect();

      // ✅ Verificar si el widget sigue montado antes de cerrar diálogo
      if (!mounted) {
        print('⚠️ Widget desmontado antes de mostrar resultado');
        return;
      }

      // Paso 5: Cerrar diálogo y mostrar resultado
      print(' Paso 5: Mostrar resultado');
      Navigator.pop(context);

      if (allPrinted) {
        if (mounted) {
          _showSuccessDialog(
            '¡Ticket Impreso!',
            'El ticket se imprimió correctamente',
          );
          // Cerrar la pantalla después de mostrar el éxito
          Future.delayed(const Duration(seconds: 3), () {
            if (mounted) {
              Navigator.pop(context); // Cerrar diálogo de éxito
              Navigator.pop(context); // Cerrar pantalla de venta
            }
          });
        }
        print(' Ticket impreso exitosamente');
      } else {
        if (mounted) {
          _showErrorDialog(
            'Error de Impresión',
            'No se pudo imprimir el ticket',
          );
          // Cerrar la pantalla después de mostrar el error
          Future.delayed(const Duration(seconds: 3), () {
            if (mounted) {
              Navigator.pop(context); // Cerrar diálogo de error
              Navigator.pop(context); // Cerrar pantalla de venta
            }
          });
        }
        print(' Error al imprimir ticket');
      }
    } catch (e) {
      if (mounted) {
        try {
          Navigator.pop(context);
        } catch (_) {}
        _showErrorDialog('Error', 'Ocurrió un error al imprimir: $e');
        // Cerrar la pantalla después de mostrar el error
        Future.delayed(const Duration(seconds: 3), () {
          if (mounted) {
            Navigator.pop(context); // Cerrar diálogo de error
            Navigator.pop(context); // Cerrar pantalla de venta
          }
        });
      }
      print(' Error en _printExtractionTicket: $e');
    }
  }

  /// Generar contenido del ticket de extracción
  List<int> _generateExtractionTicket(
    Generator generator, {
    required String ticketType,
    required String storeName,
    int? operationId,
    DateTime? operationCreatedAt,
  }) {
    List<int> bytes = [];
    List<int> line(String text, {PosStyles? styles}) {
      return generator.text(
        sanitizeForThermalPrinter(text),
        styles: styles ?? const PosStyles(),
      );
    }

    // Header con datos de la tienda
    bytes += line(
      sanitizeForThermalPrinter(storeName.toUpperCase()),
      styles: PosStyles(align: PosAlign.center, bold: true),
    );
    bytes += line(
      'VENTA POR ACUERDO',
      styles: PosStyles(align: PosAlign.center, bold: true),
    );

    // Indicador de copia
    final copyLabel =
        ticketType == 'almacen'
            ? 'COMPROBANTE ALMACEN'
            : 'COMPROBANTE PRINCIPAL';
    bytes += line(
      copyLabel,
      styles: PosStyles(align: PosAlign.center, bold: true),
    );
    bytes += line(
      '----------------------------',
      styles: PosStyles(align: PosAlign.center),
    );

    // Información de la venta
    final opIdText = operationId != null ? operationId.toString() : 'N/A';
    bytes += line(
      'ID: $opIdText',
      styles: PosStyles(align: PosAlign.left, bold: true),
    );
    bytes += line(
      'Cliente: ${_lastClientNameForPrint.isNotEmpty ? _lastClientNameForPrint : 'N/A'}',
      styles: PosStyles(align: PosAlign.left),
    );
    bytes += line(
      'Tipo: ${_selectedMotivoVenta?['denominacion'] ?? 'N/A'}',
      styles: PosStyles(align: PosAlign.left),
    );
    bytes += line(
      'Pago: ${_selectedMedioPago?['denominacion'] ?? 'N/A'}',
      styles: PosStyles(align: PosAlign.left),
    );
    final fechaText = operationCreatedAt != null
        ? _formatDateTime(operationCreatedAt)
        : _formatDateTime(DateTime.now());
    bytes += line(
      'Fecha: $fechaText',
      styles: PosStyles(align: PosAlign.left),
    );
    bytes += line(
      'Moneda: $_printCurrencyCode',
      styles: PosStyles(align: PosAlign.left),
    );
    if (_printCurrencyCode == 'CUP' &&
        _printExchangeRate != null &&
        _printExchangeRate! > 0) {
      bytes += line(
        'Tasa: 1 USD = ${_printExchangeRate!.toStringAsFixed(2)} CUP',
        styles: PosStyles(align: PosAlign.left),
      );
    }
    bytes += line(
      '----------------------------',
      styles: PosStyles(align: PosAlign.center),
    );

    // Productos
    double total = 0;
    for (var product in _selectedProducts) {
      final cantidad = (product['cantidad'] as num?)?.toDouble() ?? 0;
      final precio = _unitPriceForPrint(product);
      final subtotal = cantidad * precio;
      total += subtotal;

      String nombre = product['denominacion'] ??
          product['nombre_producto'] ??
          product['nombre'] ??
          'Producto';
      final variante = product['variante'] as String? ?? '';
      if (variante.isNotEmpty) nombre = '$nombre ($variante)';

      for (final wrapped in formatTicketProductLines(
        cantidad % 1 == 0 ? cantidad.toInt() : cantidad.toStringAsFixed(2),
        nombre,
      )) {
        bytes += line(wrapped, styles: PosStyles(align: PosAlign.left));
      }
      bytes += line(
        '  $_printCurrencyCode ${precio.toStringAsFixed(2)} = $_printCurrencyCode ${subtotal.toStringAsFixed(2)}',
        styles: PosStyles(align: PosAlign.right),
      );
    }

    // Total
    bytes += line(
      '----------------------------',
      styles: PosStyles(align: PosAlign.center),
    );
    bytes += line(
      'TOTAL: $_printCurrencyCode ${total.toStringAsFixed(2)}',
      styles: PosStyles(align: PosAlign.right, bold: true),
    );

    // Observaciones
    if (_lastObservationsForPrint.isNotEmpty) {
      bytes += line(
        '----------------------------',
        styles: PosStyles(align: PosAlign.center),
      );
      for (final wrapped in wrapTicketText(
        'Obs: ${_lastObservationsForPrint}',
      )) {
        bytes += line(wrapped, styles: PosStyles(align: PosAlign.left));
      }
    }

    // Footer
    bytes += line(
      '----------------------------',
      styles: PosStyles(align: PosAlign.center),
    );
    bytes += line(
      'Gracias por su compra',
      styles: PosStyles(align: PosAlign.center, bold: true),
    );
    bytes += generator.emptyLines(2);
    bytes += generator.cut();

    return bytes;
  }

  /// Formatea una fecha/hora para impresión en ticket.
  String _formatDateTime(DateTime date) {
    final local = date.toLocal();
    return '${local.day.toString().padLeft(2, '0')}/'
        '${local.month.toString().padLeft(2, '0')}/'
        '${local.year} '
        '${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}';
  }

  /// Mostrar diálogo de error
  void _showErrorDialog(String title, String message) {
    showDialog(
      context: context,
      builder:
          (context) => AlertDialog(
            title: Row(
              children: [
                const Icon(Icons.error, color: Colors.red),
                const SizedBox(width: 8),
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
                const Icon(Icons.check_circle, color: Colors.green),
                const SizedBox(width: 8),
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
}

// Dialog widget for selecting product quantity and price
class _ProductQuantityWithPriceDialog extends StatefulWidget {
  final Map<String, dynamic> product;
  final WarehouseZone? sourceLocation;
  final Function(Map<String, dynamic>) onProductAdded;

  const _ProductQuantityWithPriceDialog({
    required this.product,
    required this.sourceLocation,
    required this.onProductAdded,
  });

  @override
  State<_ProductQuantityWithPriceDialog> createState() =>
      _ProductQuantityWithPriceDialogState();
}

class _ProductQuantityWithPriceDialogState
    extends State<_ProductQuantityWithPriceDialog> {
  final _formKey = GlobalKey<FormState>();
  final _quantityController = TextEditingController();
  final _priceController = TextEditingController();
  Map<String, dynamic>? _selectedVariant;
  List<Map<String, dynamic>> _availableVariants = [];
  bool _isLoadingVariants = false;
  double _maxAvailableStock = 0.0;

  @override
  void initState() {
    super.initState();
    _maxAvailableStock =
        (widget.product['stock_disponible'] as num?)?.toDouble() ?? 0.0;
    // Set default price from product
    _priceController
        .text = ((widget.product['precio_venta'] as num?)?.toDouble() ?? 0.0)
        .toStringAsFixed(2);
    _loadLocationSpecificVariants();
  }

  @override
  void dispose() {
    _quantityController.dispose();
    _priceController.dispose();
    super.dispose();
  }

  Future<void> _loadLocationSpecificVariants() async {
    print('🔄 _loadLocationSpecificVariants iniciado');
    
    if (widget.sourceLocation == null) {
      print('⚠️ sourceLocation es nulo');
      return;
    }

    final sourceLayoutId = int.tryParse(widget.sourceLocation!.id);
    if (sourceLayoutId == null) {
      print('⚠️ No se pudo parsear sourceLayoutId: ${widget.sourceLocation!.id}');
      return;
    }

    print('📍 sourceLayoutId: $sourceLayoutId');

    setState(() => _isLoadingVariants = true);

    try {
      final productId = widget.product['id'] ?? widget.product['id_producto'];
      
      if (productId == null) {
        print('❌ Error: El producto no tiene un ID válido');
        setState(() => _isLoadingVariants = false);
        return;
      }

      print('🔍 Obteniendo variantes del producto $productId...');
      
      final variants = await InventoryService.getProductVariantsInLocation(
        idProducto: productId is int ? productId : int.parse(productId.toString()),
        idLayout: sourceLayoutId,
      );

      print('✅ Variantes obtenidas: ${variants.length}');
      print('📋 Variantes: $variants');

      setState(() {
        _availableVariants = variants;
        if (variants.isNotEmpty) {
          _selectedVariant = variants.first;
          print('✅ Variante seleccionada: $_selectedVariant');
        }
      });

      // Cargar stock real DESPUÉS de establecer la variante
      if (_selectedVariant != null) {
        print('📦 Cargando stock real para variante seleccionada...');
        await _loadRealStockForVariant(_selectedVariant!);
      } else {
        print('⚠️ _selectedVariant es nulo después de cargar variantes');
      }

      setState(() {
        _isLoadingVariants = false;
      });
    } catch (e, stackTrace) {
      print('❌ Error en _loadLocationSpecificVariants: $e');
      print('📍 StackTrace: $stackTrace');
      
      setState(() => _isLoadingVariants = false);
      // Fallback data
      _availableVariants = [
        {
          'id_variante': null,
          'variante': 'Estándar',
          'id_presentacion': 1,
          'presentacion_nombre': 'Unidad',
          'stock_disponible': _maxAvailableStock,
        },
      ];
      _selectedVariant = _availableVariants.first;
    }
  }

  Future<void> _loadRealStockForVariant(Map<String, dynamic> variant) async {
    try {
      print('📍 _loadRealStockForVariant iniciado');
      print('📋 Variante recibida: $variant');
      
      final rawId = widget.product['id'] ?? widget.product['id_producto'];
      if (rawId == null) {
        print('⚠️ No se puede obtener stock real: ID de producto nulo');
        return;
      }

      final idProducto = rawId is int ? rawId : int.parse(rawId.toString());
      final idUbicacion = int.tryParse(widget.sourceLocation!.id);
      final idPresentacion = variant['id_presentacion'] as int?;

      print('🔎 idProducto: $idProducto, idUbicacion: $idUbicacion, idPresentacion: $idPresentacion');

      if (idUbicacion == null || idPresentacion == null) {
        print('⚠️ No se puede obtener stock real: ubicación o presentación nula');
        print('   - idUbicacion: $idUbicacion');
        print('   - idPresentacion: $idPresentacion');
        return;
      }

      print('✅ Parámetros válidos, llamando a getStockRealByLocationPresentation...');

      // Obtener stock real de app_dat_inventario_productos
      final stockReal = await InventoryService.getStockRealByLocationPresentation(
        idProducto: idProducto,
        idUbicacion: idUbicacion,
        idPresentacion: idPresentacion,
      );

      print('✅ Stock real recibido: $stockReal');

      setState(() {
        _maxAvailableStock = stockReal;
        print('📊 Stock real actualizado para variante: $stockReal unidades');
      });
    } catch (e, stackTrace) {
      print('❌ Error cargando stock real: $e');
      print('📍 StackTrace: $stackTrace');
      // Mantener el stock de la variante si hay error
    }
  }

  void _onVariantChanged(Map<String, dynamic>? variant) {
    setState(() {
      _selectedVariant = variant;
      _maxAvailableStock = variant?['stock_disponible']?.toDouble() ?? 0.0;
      _quantityController.clear();
    });
    
    // Cargar stock real cuando cambia la variante
    if (variant != null) {
      _loadRealStockForVariant(variant);
    }
  }

  void _submitProduct() async {
    if (!_formKey.currentState!.validate()) return;
    if (_selectedVariant == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Debe seleccionar una variante')),
      );
      return;
    }

    final quantity = double.parse(_quantityController.text);
    final price = double.parse(_priceController.text);

    double? precioVentaUsd =
        (widget.product['precio_venta_usd'] as num?)?.toDouble() ??
        (widget.product['precio_venta_usd_calc'] as num?)?.toDouble();

    if (precioVentaUsd == null) {
      final productId = widget.product['id'] ?? widget.product['id_producto'];
      final id =
          productId is int
              ? productId
              : int.tryParse(productId?.toString() ?? '');
      if (id != null) {
        try {
  

          final rows = await Supabase.instance.client
              .from('app_v_precio_venta_base_vigente')
              .select('id, precio_venta_usd')
              .eq('id_producto', id)
              
              .order('id', ascending: false)
              .limit(1);
          if (rows.isNotEmpty) {
            precioVentaUsd =
                (rows.first['precio_venta_usd'] as num?)?.toDouble();
          }
        } catch (e) {
          print('⚠️ No se pudo cargar precio USD al agregar producto: $e');
        }
      }
    }

    final productData = {
      'id_producto': widget.product['id'],
      'id_variante': _selectedVariant!['id_variante'],
      'id_opcion_variante': _selectedVariant!['id_opcion_variante'],
      'id_ubicacion': int.tryParse(widget.sourceLocation!.id),
      'id_presentacion': _selectedVariant!['id_presentacion'] ?? 1,
      'cantidad': quantity,
      'precio_unitario': price,
      if (precioVentaUsd != null) 'precio_venta_usd': precioVentaUsd,
      'sku_producto': widget.product['sku_producto'] ?? '',
      'denominacion_corta': widget.product['denominacion_corta'] ?? '',
      'sku_ubicacion': widget.sourceLocation?.name ?? '',
      'denominacion':
          widget.product['denominacion'] ??
          widget.product['nombre_producto'] ??
          '',
      'variante': _selectedVariant!['variante'] ?? '',
      'zona_nombre': widget.sourceLocation?.name ?? '',
      'meta': widget.product,
    };

    if (!mounted) return;
    widget.onProductAdded(productData);
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      contentPadding: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      content: Container(
        width: MediaQuery.of(context).size.width * 0.9,
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.8,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: AppColors.success,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(16),
                  topRight: Radius.circular(16),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.product['denominacion'] ??
                              widget.product['nombre_producto'] ??
                              'Producto',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (widget.product['sku_producto'] != null)
                          Text(
                            'SKU: ${widget.product['sku_producto']}',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                            ),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close, color: Colors.white),
                  ),
                ],
              ),
            ),

            // Content
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Form(
                  key: _formKey,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Variant Selection
                      if (_isLoadingVariants)
                        const Center(child: CircularProgressIndicator())
                      else if (_availableVariants.isNotEmpty) ...[
                        const Text(
                          'Seleccionar Presentación',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 16,
                          ),
                        ),
                        const SizedBox(height: 12),
                        ..._availableVariants.map((variant) {
                          final isSelected = _selectedVariant == variant;
                          return GestureDetector(
                            onTap: () => _onVariantChanged(variant),
                            child: Container(
                              margin: const EdgeInsets.only(bottom: 8),
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color:
                                    isSelected
                                        ? AppColors.success.withOpacity(0.1)
                                        : Colors.white,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color:
                                      isSelected
                                          ? AppColors.success
                                          : AppColors.border,
                                  width: isSelected ? 2 : 1,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    isSelected
                                        ? Icons.radio_button_checked
                                        : Icons.radio_button_unchecked,
                                    color:
                                        isSelected
                                            ? AppColors.success
                                            : Colors.grey,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          variant['presentacion_nombre'] ??
                                              'Sin presentación',
                                          style: TextStyle(
                                            fontWeight: FontWeight.w600,
                                            color:
                                                isSelected
                                                    ? AppColors.success
                                                    : Colors.black87,
                                          ),
                                        ),
                                        Text(
                                          'Stock: ${variant['stock_disponible']?.toStringAsFixed(1) ?? '0.0'}',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: Colors.grey[600],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        }).toList(),
                        const SizedBox(height: 20),
                      ],

                      // Quantity Input
                      const Text(
                        'Cantidad',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextFormField(
                        controller: _quantityController,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        style: const TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.bold,
                        ),
                        textAlign: TextAlign.center,
                        decoration: InputDecoration(
                          hintText: '0',
                          hintStyle: TextStyle(
                            fontSize: 28,
                            color: Colors.grey[400],
                          ),
                          prefixIcon: const Padding(
                            padding: EdgeInsets.only(left: 12, right: 8),
                            child: Icon(Icons.inventory, size: 28),
                          ),
                          prefixIconConstraints: const BoxConstraints(
                            minWidth: 56,
                            minHeight: 56,
                          ),
                          suffixText:
                              _selectedVariant?['presentacion_nombre'] ?? '',
                          suffixStyle: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w500,
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 20,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: const BorderSide(width: 2),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide(
                              color: Colors.grey[400]!,
                              width: 2,
                            ),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide(
                              color: AppColors.success,
                              width: 2.5,
                            ),
                          ),
                        ),
                        validator: (value) {
                          if (value == null || value.isEmpty) {
                            return 'Ingrese una cantidad';
                          }
                          final quantity = double.tryParse(value);
                          if (quantity == null || quantity <= 0) {
                            return 'La cantidad debe ser mayor a 0';
                          }
                          if (quantity > _maxAvailableStock) {
                            return 'Stock insuficiente (Max: ${_maxAvailableStock.toStringAsFixed(1)})';
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: 16),

                      // Price Input
                      const Text(
                        'Precio de Venta',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextFormField(
                        controller: _priceController,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: InputDecoration(
                          hintText: 'Ingrese el precio',
                          prefixIcon: const Icon(Icons.attach_money),
                          suffixText: 'CUP',
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        validator: (value) {
                          if (value == null || value.isEmpty) {
                            return 'Ingrese un precio';
                          }
                          final price = double.tryParse(value);
                          if (price == null) {
                            return 'Ingrese un precio';
                          }
                          return null;
                        },
                      ),

                      // Stock Info
                      if (_selectedVariant != null) ...[
                        const SizedBox(height: 16),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: AppColors.info.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.info_outline, color: AppColors.info),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Stock disponible: ${_maxAvailableStock.toStringAsFixed(1)} unidades',
                                  style: TextStyle(color: AppColors.info),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),

            // Action Buttons
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: Colors.grey[50],
                borderRadius: const BorderRadius.only(
                  bottomLeft: Radius.circular(16),
                  bottomRight: Radius.circular(16),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Cancelar'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: ElevatedButton(
                      onPressed:
                          _selectedVariant == null ? null : _submitProduct,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.success,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                      ),
                      child: const Text('Agregar Producto'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
