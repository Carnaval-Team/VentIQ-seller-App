import 'dart:typed_data';
import 'dart:io';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../models/order.dart';
import '../models/mesa.dart';
import '../models/payment_method.dart';
import '../models/bank_sms_payment.dart';
import '../services/order_service.dart';
import '../services/user_preferences_service.dart';
import '../services/store_config_service.dart';
import '../services/currency_service.dart';
import '../services/product_recipe_cache_service.dart';
import '../services/moneda_venta_service.dart';
import '../services/server_time_service.dart';
import '../services/mesa_service.dart';
import '../services/mesa_cuenta_service.dart';
import '../services/sales_mode_service.dart';
import '../services/bank_sms_service.dart';
import '../theme/ventiq_home_theme.dart';
import '../utils/price_utils.dart';
import '../utils/promotion_rules.dart';
import '../utils/uuid_generator.dart';
import '../utils/package_image_picker.dart' as web_picker;
import '../widgets/checkout_amount_row.dart';
import '../widgets/checkout_payment_lines_editor.dart';
import '../money/checkout_totales_moneda.dart';
import '../money/cobro_v1_medios.dart';
import '../money/contrato_venta_operacion.dart';
import '../money/politica_moneda_store.dart';
import '../money/ticket_v1.dart';
import '../money/venta_v1_envio.dart';
import '../services/payment_method_service.dart';
import '../services/puntos_local_service.dart';
import '../services/home_extras_service.dart';
import '../services/cxc_solicitud_service.dart';
import 'cxc_solicitud_espera_screen.dart';
import '../utils/precio_efectivo.dart';
import '../widgets/puntos_reclamo_sheet.dart';
import '../widgets/transfer_sms_confirmation_banner.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'dart:convert';
import 'package:crypto/crypto.dart';

class CheckoutScreen extends StatefulWidget {
  final Order order;
  final String origenTipo;
  const CheckoutScreen({
    Key? key,
    required this.order,
    this.origenTipo = 'mostrador',
  }) : super(key: key);

  @override
  State<CheckoutScreen> createState() => _CheckoutScreenState();
}

class _CheckoutScreenState extends State<CheckoutScreen> {
  final OrderService _orderService = OrderService();
  final UserPreferencesService _userPreferencesService =
      UserPreferencesService();
  final _formKey = GlobalKey<FormState>();

  // Controllers for form fields
  final _promoCodeController = TextEditingController();
  final _buyerNameController = TextEditingController();
  final _buyerPhoneController = TextEditingController();
  final _extraContactsController = TextEditingController();

  // State variables
  double _promoDiscount = 0.0;
  bool _promoApplied = false;
  bool _isProcessing = false;
  bool _configLoading = true;
  bool _noSolicitarCliente = false; // Valor por defecto mientras se carga
  bool _modoRestaurante = false; // Si true, pedimos mesa en lugar de cliente
  bool _solicitarImagenOperacion = false;
  final ImagePicker _imagePicker = ImagePicker();
  Uint8List? _fotoOperacionBytes;
  String? _fotoOperacionNombre;
  String? _fotoOperacionMime;
  Mesa? _mesaSeleccionada; // Mesa elegida en modo restaurante
  List<Mesa> _mesasDisponibles = []; // Cache de mesas activas para el selector
  Map<int, List<Map<String, dynamic>>> _productPromotions =
      {}; // productId -> promotions
  Map<String, dynamic>? _globalPromotionData;
  /// Oferta de precio fijo (`precio_descuento`) por producto, de la caché local
  /// del riel de ofertas. D14: se cobra lo que más ahorra.
  Map<int, double> _ofertasFijas = {};
  double _usdRate = 0.0;
  bool _isLoadingUsdRate = false;
  // `mostrar_selector_moneda` retirado del admin; el selector lo gobiernan
  // las monedas aceptadas y la forzada (ver `_haySelectorMoneda`).
  final Map<int, String> _paymentCurrencyByMethodId = {};
  List<Map<String, dynamic>>? _editedPaymentLines;
  bool _loadingPaymentEditor = false;

  // ===== Multimoneda (Fase 3) =====
  // Monedas que acepta la tienda y su tasa a la moneda base (CUP).
  List<Map<String, dynamic>> _monedasTienda = const [];
  Map<String, double> _tasasMoneda = const {};

  /// Código de la moneda base contable.
  String get _monedaBase => PriceUtils.baseCurrency;

  /// Tasa de una divisa a la moneda base. La base siempre es 1.
  double _tasaDe(String codigo) =>
      codigo == _monedaBase ? 1.0 : (_tasasMoneda[codigo] ?? 0.0);

  /// Divisas que la tienda acepta **y** tienen tasa resoluble.
  ///
  /// Si solo hay una (el caso normal: CUP), el checkout se comporta igual que
  /// siempre y no se muestra ningún selector.
  List<String> get _divisasDisponibles => _monedasTienda
      .map((m) => (m['codigo'] ?? '').toString().trim().toUpperCase())
      .where((c) => c.isNotEmpty && _tasaDe(c) > 0)
      .toList();

  /// ¿Hay algo que elegir? Con una sola divisa no se pinta ningún control.
  ///
  /// Con la tienda forzando la divisa tampoco: el vendedor no puede cobrar en
  /// otra, así que ofrecerle el selector sería ofrecerle un error.
  ///
  /// El flag legacy `mostrar_selector_moneda` ya no gobierna esto: bastan las
  /// monedas aceptadas por la tienda. Quedó retirado del admin; la columna
  /// sigue existiendo solo para clientes anteriores.
  bool get _haySelectorMoneda =>
      _monedaForzada == null &&
      _divisasDisponibles.length > 1;

  /// Divisa que la tienda impone, ya validada contra las tasas que este
  /// checkout tiene cargadas. `null` = el vendedor elige libremente (lo de
  /// siempre).
  ///
  /// La valida el servicio al arrancar; aquí solo se comprueba que su tasa
  /// esté disponible en esta pantalla. Si no lo está (p. ej. falló la consulta
  /// de tasas), se trata como si no hubiera bloqueo: es peor dejar el cobro sin
  /// salida que desobedecer un bloqueo en una divisa que la RPC rechazaría.
  String? get _monedaForzada {
    final forzada = MonedaVentaService.forzada;
    if (forzada == null) return null;
    return _tasaDe(forzada) > 0 ? forzada : null;
  }

  // ===== Confirmación de pago por SMS (PAGOxMOVIL) =====
  final GlobalKey<TransferSmsConfirmationBannerState> _smsBannerKey =
      GlobalKey<TransferSmsConfirmationBannerState>();
  // Pago capturado y casado con el total de esta orden. Informativo: si es
  // null al crear la orden, la venta se cierra igual sin confirmar.
  BankSmsPayment? _confirmedPayment;

  // Discount percentages (you can make these configurable)
  static const double promoDiscountPercentage = 0.10; // 10% promo discount

  // Calculate and round promo discount
  double get roundedPromoDiscount =>
      PriceUtils.roundDiscountPrice(_promoDiscount);

  @override
  void initState() {
    super.initState();
    _loadStoreConfig();
    _loadProductPromotions();
    _loadGlobalPromotion();
    _loadUsdRate();
    _cargarOfertasFijas();
  }

  /// Carga la oferta de precio fijo de cada producto de la orden (D14) desde la
  /// caché local del riel de ofertas. Una sola lectura, sin consultas por
  /// producto.
  Future<void> _cargarOfertasFijas() async {
    try {
      final idTpv = await _userPreferencesService.getIdTpv();
      if (idTpv == null) return;
      final ofertas = await HomeExtrasService.ofertasFijasDe(idTpv: idTpv);
      if (!mounted || ofertas.isEmpty) return;
      setState(() => _ofertasFijas = ofertas);
    } catch (e) {
      debugPrint('⚠️ Ofertas de precio fijo en checkout: $e');
    }
  }

  /// `true` si algún producto de la orden se paga por transferencia.
  bool get _tieneTransferencia => _editedPaymentLines != null
      ? _editedPaymentLines!.any((line) => line['es_transferencia'] == true)
      : widget.order.items.any(
          (item) => item.paymentMethod?.esTransferencia ?? false,
        );

  /// Monto que debe casar el SMS: solo la parte por transferencia.
  /// Si todo es transferencia, coincide con [finalTotal].
  double get transferExpectedAmount {
    if (_editedPaymentLines != null) {
      return PriceUtils.paymentTotalCup(_editedPaymentLines!
          .where((line) => line['es_transferencia'] == true).toList());
    }
    var total = 0.0;
    for (final item in widget.order.items) {
      if (item.paymentMethod?.esTransferencia ?? false) {
        total += _calculateItemPrice(item);
      }
    }
    return total > 0 ? total : finalTotal;
  }

  /// Resuelve el pago SMS a persistir en el momento de crear la orden.
  Future<BankSmsPayment?> _resolveSmsPayment() async {
    if (!_tieneTransferencia) return null;
    final fromBanner = await _smsBannerKey.currentState?.resolveNow();
    if (fromBanner != null) return fromBanner;
    return TransferSmsConfirmation.resolvePayment(
      transferExpectedAmount,
      alreadyConfirmed: _confirmedPayment,
    );
  }

  Future<void> _finishSmsWatch(BankSmsPayment? payment) async {
    if (payment != null) {
      await BankSmsService().removePendingPayment(payment.nroTransaccionBanco);
    }
    BankSmsService().stopListening();
  }

  Future<void> _persistSmsConfirmation(int operationId) async {
    await TransferSmsConfirmation.persistToOperation(
      operationId: operationId,
      expectedAmount: transferExpectedAmount,
      alreadyConfirmed:
          _confirmedPayment ?? _smsBannerKey.currentState?.confirmedPayment,
    );
  }

  Future<void> _loadUsdRate() async {
    setState(() {
      _isLoadingUsdRate = true;
    });

    var monedas = const <Map<String, dynamic>>[];
    var tasas = const <String, double>{};

    try {
      // 1) Monedas que acepta ESTA tienda (app_dat_tienda_moneda).
      monedas = await CurrencyService.getMonedasTienda();
    } catch (e) {
      print('❌ Error cargando monedas de la tienda: $e');
    }

    try {
      // 2) Tasas a CUP de esas monedas. Usa la MISMA `fn_tasa_cambio` que el
      // servidor al registrar el cobro, así el importe mostrado y el guardado
      // no pueden discrepar.
      tasas = await CurrencyService.getRatesForStore();
    } catch (e) {
      print('❌ Error cargando tasas de la tienda: $e');
    }

    // Respaldo: si falla la consulta de monedas, mantener el comportamiento
    // previo (CUP + USD con la tasa cacheada).
    if (monedas.isEmpty) {
      monedas = [
        {'codigo': PriceUtils.baseCurrency, 'orden': 10},
        {'codigo': 'USD', 'orden': 20},
      ];
    }

    var usd = tasas['USD'] ?? 0.0;
    if (usd <= 0) {
      try {
        final cached = await UserPreferencesService().getCambioCupUsd();
        usd = cached > 0 ? cached : 0.0;
      } catch (_) {
        usd = 0.0;
      }
      if (usd > 0) tasas = {...tasas, 'USD': usd};
    }

    if (!mounted) return;
    setState(() {
      _monedasTienda = monedas;
      _tasasMoneda = {...tasas, PriceUtils.baseCurrency: 1.0};
      _usdRate = usd;
      _isLoadingUsdRate = false;
    });
    _aplicarMonedaVentaPorDefecto();
  }

  /// Usa la **moneda de venta** como divisa por defecto de las líneas de pago.
  ///
  /// Es el último punto que faltaba del diseño: si el vendedor muestra los
  /// precios en EUR porque va a cobrar en EUR, el cobro no debería empezar en
  /// CUP obligándole a cambiar divisa en cada método.
  ///
  /// Condiciones (todas deliberadas):
  /// * la divisa tiene que ser de la tienda y tener tasa resoluble (si no, la
  ///   RPC rechazaría el pago);
  /// * sin bloqueo, el vendedor tiene que haber elegido **activamente** una
  ///   divisa distinta de la base (si no, `actual` es CUP y aquí no se hace
  ///   nada) y no se pisa una elección previa del cajero;
  /// * con la tienda forzando la divisa esa condición desaparece: ya no es una
  ///   preferencia del teléfono sino la única divisa legal, así que se aplica
  ///   aunque el cajero hubiera tocado algo antes.
  ///
  /// **No** se exige el flag legado `mostrar_selector_moneda`: ese flag gobernaba
  /// el antiguo toggle CUP/USD. Si el vendedor fijó EUR como moneda de venta y la
  /// tienda acepta EUR, el cobro tiene que ir en EUR aunque el flag esté apagado;
  /// de lo contrario el Home mostraría los precios en EUR y el cobro se
  /// registraría en CUP, que es justo la incoherencia que esto viene a cerrar.
  void _aplicarMonedaVentaPorDefecto() {
    final forzada = _monedaForzada;
    if (forzada == null && _paymentCurrencyByMethodId.isNotEmpty) return;

    final moneda = forzada ?? MonedaVentaService.actual;
    if (moneda == _monedaBase || _tasaDe(moneda) <= 0) return;
    for (final item in widget.order.items) {
      final method = item.paymentMethod;
      if (method == null || method.esPagoPendiente) continue;
      _paymentCurrencyByMethodId[method.id] = moneda;
    }
    if (mounted) setState(() {});
  }

  Future<void> _loadGlobalPromotion() async {
    try {
      final promotionData = await _userPreferencesService.getPromotionData();
      if (mounted) {
        setState(() {
          _globalPromotionData = promotionData;
        });
      }
    } catch (e) {
      print('❌ Error cargando promoción global: $e');
    }
  }

  Future<void> _loadStoreConfig() async {
    try {
      final storeId = await _userPreferencesService.getIdTienda();
      if (storeId != null) {
        // Primero intentar obtener del cache (debe estar disponible desde login)
        final config = await StoreConfigService.getStoreConfigFromCache();

        if (config != null) {
          // Usar configuración del cache
          _noSolicitarCliente = config['no_solicitar_cliente'] ?? false;
          // Ojo: no es el flag de tienda a secas. En una venta de mostrador
          // (drawer → "Venta de Mostrador") no hay mesa ni comensal, así que el
          // checkout tiene que pedir cliente como en el flujo normal.
          _modoRestaurante =
              (config['modo_restaurante'] ?? false) &&
              !SalesModeService.mostradorActivo;
          _solicitarImagenOperacion =
              config['solicitar_imagen_operacion'] ?? false;
          // `mostrar_selector_moneda` ya no gobierna el selector: bastan las
          // monedas aceptadas por la tienda (ver `_haySelectorMoneda`).
          print(
            '✅ Configuración cargada desde cache - No solicitar cliente: $_noSolicitarCliente, Modo restaurante: $_modoRestaurante',
          );
        } else {
          // Fallback: cargar desde Supabase si no está en cache
          print(
            '⚠️ Configuración no encontrada en cache, cargando desde Supabase...',
          );
          final noSolicitar = await StoreConfigService.getNoSolicitarCliente(
            storeId,
          );
          _noSolicitarCliente = noSolicitar;
          _modoRestaurante =
              await StoreConfigService.getModoRestaurante(storeId) &&
              !SalesModeService.mostradorActivo;
          _solicitarImagenOperacion =
              await StoreConfigService.getSolicitarImagenOperacion(storeId);
          print(
            '✅ Configuración cargada desde Supabase - No solicitar cliente: $_noSolicitarCliente, Modo restaurante: $_modoRestaurante',
          );
        }

        // En modo restaurante NO pedimos cliente; el "buyer" se llena con etiqueta de mesa
        // En modo no-restaurante, si la tienda dice no_solicitar_cliente, ponemos "Cliente"
        if (_modoRestaurante) {
          // El nombre real se setea al elegir mesa (ver _seleccionarMesa).
          _buyerNameController.text = 'Mesa';
          // Si OrderService ya tiene una mesa activa (porque venimos del flujo
          // MesaDetailScreen → categorías → checkout), la preseleccionamos.
          final activeId = _orderService.activeMesaId;
          if (activeId != null) {
            await _precargarMesaActiva(activeId);
          }
          // Y disparamos la carga de mesas disponibles para el selector.
          _cargarMesasDisponibles();
        } else if (_noSolicitarCliente) {
          _buyerNameController.text = 'Cliente';
        }

        // Notificar al widget que se actualizó la configuración
        if (mounted) {
          setState(() {
            _configLoading = false;
          });
        }
        // La moneda forzada/aceptada se resuelve aquí y `_loadUsdRate()`
        // corre en paralelo: si esta carga termina después, es la que puede
        // aplicar la divisa por defecto. Es idempotente.
        _aplicarMonedaVentaPorDefecto();
      }
    } catch (e) {
      print('❌ Error cargando configuración: $e');
      // Usar valor por defecto en caso de error
      _noSolicitarCliente = false;
      _modoRestaurante = false;
      if (mounted) {
        setState(() {
          _configLoading = false;
        });
      }
    }
  }

  /// Carga las mesas activas en background para el selector.
  Future<void> _cargarMesasDisponibles() async {
    try {
      final mesas = await MesaService().listMesasWithStats();
      if (mounted) {
        setState(() {
          _mesasDisponibles = mesas.where((m) => m.activa).toList();
        });
      }
    } catch (e) {
      print('⚠️ No se pudieron cargar mesas para el selector: $e');
    }
  }

  /// Si OrderService.activeMesaId está seteado, busca la mesa correspondiente.
  Future<void> _precargarMesaActiva(int idMesa) async {
    try {
      final mesas = await MesaService().listMesasWithStats();
      Mesa? found;
      for (final m in mesas) {
        if (m.id == idMesa) {
          found = m;
          break;
        }
      }
      if (found != null && mounted) {
        setState(() {
          _mesaSeleccionada = found;
          _buyerNameController.text = 'Mesa ${found!.numero}';
        });
      }
    } catch (e) {
      print('⚠️ Error precargando mesa activa $idMesa: $e');
    }
  }

  /// Cargar promociones de productos desde preferencias
  Future<void> _loadProductPromotions() async {
    try {
      // Obtener IDs únicos de los productos en la orden
      final productIds =
          widget.order.items.map((item) => item.producto.id).toSet();

      print('🎯 Cargando promociones para ${productIds.length} productos');

      for (final productId in productIds) {
        final promotions = await _userPreferencesService.getProductPromotions(
          productId,
        );

        if (promotions != null && promotions.isNotEmpty) {
          if (mounted) {
            setState(() {
              _productPromotions[productId] = promotions;
            });
          }
          print(
            '  ✅ Producto $productId: ${promotions.length} promocion(es) cargada(s)',
          );
        }
      }
    } catch (e) {
      print('❌ Error cargando promociones de productos: $e');
    }
  }

  @override
  void dispose() {
    _promoCodeController.dispose();
    _buyerNameController.dispose();
    _buyerPhoneController.dispose();
    _extraContactsController.dispose();
    // No detenemos la escucha global aquí: el SMS puede llegar tras salir
    // del checkout (p.ej. orden pendiente) y el servicio la apaga por
    // inactividad (20 min). Se detiene al asociar el SMS a la operación.
    super.dispose();
  }

  /// Calcula el subtotal de la orden aplicando promociones según método de pago
  /// Las promociones se aplican solo si coincide el método de pago requerido
  double get subtotal {
    double total = 0.0;

    for (final item in widget.order.items) {
      total += _calculateItemPrice(item);
    }

    return total;
  }

  ///Calcula el precio de un item aplicando promoción si corresponde según método de pago
  double _calculateItemPrice(OrderItem item) {
    final productId = item.producto.id;
    final paymentMethodId = item.paymentMethod?.id;

    final productPromotions = _productPromotions[productId];

    final applicablePromotion = PromotionRules.pickPromotionForPayment(
      productPromotions: productPromotions,
      globalPromotion: _globalPromotionData,
      paymentMethodId: paymentMethodId,
      quantity: item.cantidad,
    );

    // Si no hay promoción aplicable, es un caso de precio base
    // Pero debemos asegurar que si es "Pago Regular" (999), se mantenga esa intención
    if (applicablePromotion == null) {
      return item.subtotal;
    }

    // Aplicar promoción
    final esRecargo = PromotionRules.isRecargoPromotionType(
      applicablePromotion,
    );

    // D14: la base de la línea (lista si el producto está en la lista del TPV)
    // se pasa explícita; la promoción se calcula sobre ella y no sobre el
    // `precio_base` de la RPC, que va contra el precio general. Después se
    // compara con la oferta de precio fijo y se cobra la que más ahorra.
    final factorLinea =
        (item.presentacionFactor ?? 1) <= 0
            ? 1.0
            : item.presentacionFactor!;
    final ofertaBase = _ofertasFijas[productId];
    final linea = resolverPrecioLinea(
      baseLista: item.precioBase ?? item.precioUnitario,
      baseGeneral: item.producto.precioGeneralCup,
      promocion: applicablePromotion,
      ofertaFija: ofertaBase == null ? null : ofertaBase * factorLinea,
      origenBase: item.producto.origenPrecio,
    );
    final precioFinal = linea.precioUnitario;

    final itemTotal = precioFinal * item.cantidad;

    print('  💰 ${item.producto.denominacion}:');
    print(
      '     - Método Pago ID: $paymentMethodId -> Tipo Pago: ${PromotionRules.resolvePaymentType(paymentMethodId)}',
    );
    print('     - Precio base: \$${linea.precioBase.toStringAsFixed(2)}');
    print(
      '     - Precio calculado: \$${precioFinal.toStringAsFixed(2)} '
      '${linea.ganoOferta ? "(oferta de precio fijo)" : (esRecargo ? "(recargo)" : "(promoción)")}',
    );
    print('     - Cantidad: ${item.cantidad}');
    print('     - Total item: \$${itemTotal.toStringAsFixed(2)}');

    return itemTotal;
  }

  double get totalAfterPromo => subtotal - _promoDiscount;

  double get finalTotal => totalAfterPromo;

  /// Ids de método de pago presentes en la orden.
  Set<int> get _methodIdsCobrados => widget.order.items
      .map((item) => item.paymentMethod?.id)
      .whereType<int>()
      .toSet();

  /// Moneda en la que se presenta el total del checkout.
  ///
  /// Si todas las líneas comparten una divisa distinta de la base, se muestra
  /// en esa divisa; si hay mezcla (o es la base), se muestra en la moneda base.
  String get _monedaVisualizacion {
    if (_editedPaymentLines != null) {
      final currencies = _editedPaymentLines!.map(PriceUtils.paymentCurrency).toSet();
      return currencies.length == 1 ? currencies.first : _monedaBase;
    }
    final ids = _methodIdsCobrados;
    if (ids.isEmpty) return _monedaBase;
    final monedas = ids
        .map((id) => _paymentCurrencyByMethodId[id] ?? _monedaBase)
        .toSet();
    if (monedas.length == 1 && monedas.first != _monedaBase) {
      return _tasaDe(monedas.first) > 0 ? monedas.first : _monedaBase;
    }
    return _monedaBase;
  }

  double _displayAmount(double cupAmount) {
    final moneda = _monedaVisualizacion;
    if (moneda == _monedaBase) return cupAmount;
    final tasa = _tasaDe(moneda);
    return tasa > 0 ? cupAmount / tasa : cupAmount;
  }

  String _formatCheckoutAmount(double cupAmount) =>
      '${_displayAmount(cupAmount).toMoneyString(2)} $_monedaVisualizacion';

  /// Importe de la orden en cada moneda, sin convertir entre ellas.
  ///
  /// En `producto-v1` cada línea tiene su moneda y `subtotal`/`finalTotal`
  /// suman importes de monedas distintas: no sirven para mostrar. En el
  /// cobro anterior la moneda es la elegida para el medio de pago de cada
  /// línea; [conDescuento] reparte el descuento promocional como el cobro.
  Map<String, double> _importesPorMoneda({required bool conDescuento}) {
    if (_esV1) return TicketV1.totalesNativos(widget.order);

    if (_editedPaymentLines != null) {
      return CheckoutTotalesMoneda.desdePagos(
        _editedPaymentLines!,
        escala: conDescuento || finalTotal <= 0 ? 1.0 : subtotal / finalTotal,
      );
    }

    return CheckoutTotalesMoneda.desdeLineas(
      [
        for (final item in widget.order.items)
          (
            cup: _calculateItemPrice(item),
            moneda: item.paymentMethod == null ||
                    item.paymentMethod!.esPagoPendiente
                ? _monedaBase
                : (_paymentCurrencyByMethodId[item.paymentMethod!.id] ??
                    _monedaBase),
          ),
      ],
      tasa: _tasaDe,
      base: _monedaBase,
      factor: conDescuento && subtotal > 0 ? finalTotal / subtotal : 1.0,
    );
  }

  String _formatImportesPorMoneda(
    Map<String, double> importes, {
    String prefijo = '',
  }) =>
      CheckoutTotalesMoneda.formatear(
        importes,
        orden: _divisasDisponibles,
        base: _monedaBase,
        prefijo: prefijo,
      );

  /// Equivalente en moneda base del total; en `producto-v1` con la tasa del
  /// snapshot de cada línea, no con la actual.
  double get _totalEquivalenteBase =>
      _esV1 ? TicketV1.equivalenteCupOrden(widget.order) : finalTotal;

  // Calculate payment breakdown from individual product payment methods
  Map<String, double> get paymentBreakdown {
    Map<String, double> breakdown = {};
    if (_editedPaymentLines != null) {
      for (final line in _editedPaymentLines!) {
        final name = line['denominacion'].toString();
        breakdown[name] = (breakdown[name] ?? 0) + PriceUtils.paymentCupEquivalent(line);
      }
      return breakdown;
    }

    for (final item in widget.order.items) {
      if (item.paymentMethod != null) {
        final methodName = item.paymentMethod!.denominacion;
        final itemTotal = _calculateItemPrice(item);
        breakdown[methodName] = (breakdown[methodName] ?? 0.0) + itemTotal;
      }
    }

    return breakdown;
  }

  /// Pago inicial de una venta producto-v1: un renglón por medio y moneda.
  /// El importe es el nativo de cada línea y el equivalente usa su tasa
  /// guardada. No se aplasta todo el medio a una sola divisa.
  List<Map<String, dynamic>> _lineasPagoV1() {
    final grouped = <String, Map<String, dynamic>>{};
    for (final item in widget.order.items) {
      if (item.cantidad <= 0) continue;
      final sel = item.seleccion;
      final cobro = sel == null ? null : VentaV1Lineas.desdeMapa(sel.toJson());
      final moneda = cobro?.moneda ?? sel?.monedaVenta ?? _monedaBase;
      final pendiente = cobro?.pendiente == true || sel?.tipoCobro == 'pendiente';
      final medio = pendiente ? 998 : (cobro?.medio ?? sel?.idMedioPago ?? item.paymentMethod?.id);
      if (medio == null) continue;
      final neto = cobro != null
          ? (double.tryParse(cobro.neto) ?? 0)
          : item.subtotal;
      final cup = cobro != null
          ? (double.tryParse(cobro.cup) ?? neto)
          : item.subtotal;
      final key = '$medio|$moneda';
      final method = item.paymentMethod;
      final line = grouped.putIfAbsent(key, () {
        final tasa = moneda == _monedaBase || neto == 0 ? 1.0 : (cup / neto);
        return {
          'id_medio_pago': medio,
          'denominacion': pendiente
              ? 'Cuenta por cobrar'
              : (method?.denominacion ?? 'Pago'),
          'monto': 0.0,
          'moneda': moneda,
          'tasa_cambio': moneda == _monedaBase ? 1.0 : tasa,
          if (moneda == 'USD') 'tasa_usd': tasa,
          'monto_cup_equivalente': 0.0,
          'es_digital': method?.esDigital ?? false,
          'es_efectivo': !pendiente && (method?.esEfectivo ?? medio == 1),
          'es_transferencia': method?.esTransferencia ?? false,
        };
      });
      line['monto'] = (line['monto'] as double) + neto;
      line['monto_cup_equivalente'] =
          (line['monto_cup_equivalente'] as double) + cup;
      if (moneda != _monedaBase) {
        final monto = line['monto'] as double;
        final eq = line['monto_cup_equivalente'] as double;
        if (monto > 0) {
          line['tasa_cambio'] = eq / monto;
          if (moneda == 'USD') line['tasa_usd'] = eq / monto;
        }
      }
    }
    return grouped.values.toList();
  }

  List<Map<String, dynamic>> get _currencyPaymentLines {
    if (_editedPaymentLines != null) {
      return _editedPaymentLines!.map((line) => Map<String, dynamic>.from(line)).toList();
    }
    if (_esV1) return _lineasPagoV1();
    // La clave es (método, moneda), no solo el método: así el MISMO método
    // puede cobrarse en dos divisas distintas en la misma venta (decisión D1).
    final grouped = <String, Map<String, dynamic>>{};
    final orderSubtotal = subtotal;
    final allocationFactor = orderSubtotal > 0 ? finalTotal / orderSubtotal : 1.0;
    for (final item in widget.order.items) {
      final method = item.paymentMethod;
      if (method == null) continue;
      final methodId = method.id;
      final currency = _paymentCurrencyByMethodId[methodId] ?? _monedaBase;
      final tasa = _tasaDe(currency);

      // Sin tasa no hay forma de consolidar: la línea no se envía y la
      // validación avisa antes de cobrar.
      if (currency != _monedaBase && tasa <= 0) continue;

      final cupAmount = _calculateItemPrice(item) * allocationFactor;
      final key = '$methodId|$currency';
      final line = grouped.putIfAbsent(
        key,
        () => {
          'id_medio_pago': methodId,
          'denominacion': method.denominacion,
          'monto': 0.0,
          'moneda': currency,
          'tasa_cambio': currency == _monedaBase ? 1.0 : tasa,
          // Compatibilidad con la RPC antigua (solo entiende `tasa_usd`).
          'tasa_usd': currency == 'USD' ? tasa : null,
          'tipo_pago': methodId == 1 ? 1 : 2,
          'es_digital': method.esDigital,
          'es_efectivo': method.esEfectivo,
          'es_transferencia': method.esTransferencia,
        },
      );
      line['monto'] =
          (line['monto'] as double) +
          (currency == _monedaBase ? cupAmount : cupAmount / tasa);
    }
    return grouped.values.toList();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
        top: false,
        child: Scaffold(
      backgroundColor: VentiqHomeTheme.surface,
      appBar: AppBar(
        backgroundColor: VentiqHomeTheme.primary,
        elevation: 0,
        title: const Text(
          'Finalizar Orden',
          style: TextStyle(
            color: Colors.white,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        centerTitle: true,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: Form(
        key: _formKey,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildOrderSummary(),
              const SizedBox(height: 20),
              _buildPromoSection(),
              const SizedBox(height: 20),
              _buildPaymentBreakdownSection(),
              const SizedBox(height: 20),
              if (_modoRestaurante)
                _buildMesaSelectorSection()
              else
                _buildBuyerInfoSection(),
              const SizedBox(height: 20),
              // _buildExtraContactsSection(),
              const SizedBox(height: 30),
              _buildFinalTotalSection(),
              if (_tieneTransferencia) ...[
                const SizedBox(height: 16),
                TransferSmsConfirmationBanner(
                  key: _smsBannerKey,
                  expectedAmount: transferExpectedAmount,
                  onConfirmedChanged: (payment) {
                    _confirmedPayment = payment;
                    if (mounted) setState(() {});
                  },
                ),
              ],
              if (_solicitarImagenOperacion) ...[
                const SizedBox(height: 20),
                if (widget.order.isOfflineOrder)
                  _buildOfflinePhotoNotice()
                else
                  _buildOperationPhotoSection(),
              ],
              const SizedBox(height: 20),
              _buildCreateOrderButton(),
            ],
          ),
        ),
      ),
    ));
  }

  Widget _buildOrderSummary() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: VentiqHomeTheme.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: VentiqHomeTheme.border),
        boxShadow: VentiqHomeTheme.shadowCard,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Resumen de la Orden', style: VentiqHomeTheme.tituloSeccion),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '${widget.order.distinctItemCount} producto${widget.order.distinctItemCount == 1 ? '' : 's'}',
                style: const TextStyle(
                  fontSize: 14,
                  color: VentiqHomeTheme.textSecondary,
                ),
              ),
              Text(
                _formatImportesPorMoneda(
                  _importesPorMoneda(conDescuento: false),
                ),
                textAlign: TextAlign.end,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: VentiqHomeTheme.textPrimary,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPromoSection() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: VentiqHomeTheme.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: VentiqHomeTheme.border),
        boxShadow: VentiqHomeTheme.shadowCard,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Código de Promoción', style: VentiqHomeTheme.tituloSeccion),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  controller: _promoCodeController,
                  enabled: !_promoApplied,
                  decoration: const InputDecoration(
                    hintText: 'Ingresa código promocional',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ElevatedButton(
                onPressed: _promoApplied ? _removePromo : _applyPromo,
                style: ElevatedButton.styleFrom(
                  backgroundColor:
                      _promoApplied
                          ? VentiqHomeTheme.danger
                          : VentiqHomeTheme.primary,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: Text(_promoApplied ? 'Quitar' : 'Aplicar'),
              ),
            ],
          ),
          if (_promoApplied) ...[
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Descuento promocional:',
                  style: TextStyle(
                    fontSize: 14,
                    color: VentiqHomeTheme.success,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '-${_formatCheckoutAmount(_promoDiscount)}',
                  style: const TextStyle(
                    fontSize: 14,
                    color: VentiqHomeTheme.success,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  bool get _esV1 => widget.order.versionMonetaria == 'producto-v1';

  Future<void> _editPaymentLines() async {
    setState(() => _loadingPaymentEditor = true);
    try {
      final offline = widget.order.isOfflineOrder ||
          await _userPreferencesService.shouldUseLocalData();
      final loaded = await PaymentMethodService.getPaymentMethodsWithCache(
        isOfflineModeEnabled: offline,
      );
      final methods = <int, PaymentMethod>{
        for (final item in widget.order.items)
          if (item.paymentMethod != null) item.paymentMethod!.id: item.paymentMethod!,
        for (final method in loaded) method.id: method,
      }.values.where((m) => m.esActivo && !m.esPagoPendiente).toList();
      final methodsConCxc = CxcSolicitudService.conMedioCxc(
        methods,
        puedeCrear: await CxcSolicitudService.tpvPuedeCrear(),
      );
      final currencies = _monedaForzada != null
          ? [_monedaForzada!]
          : _divisasDisponibles;
      final rates = {for (final currency in currencies) currency: _tasaDe(currency)};
      final initial = _currencyPaymentLines;
      if (_esV1) {
        rates.addAll(TicketV1.tasasSnapshot(widget.order.items));
      }
      if (methodsConCxc.isEmpty || rates.isEmpty || initial.any((line) =>
          !rates.containsKey(PriceUtils.paymentCurrency(line)) ||
          !methodsConCxc.any((m) => m.id == line['id_medio_pago']))) {
        _showErrorMessage('No se pueden editar los pagos. Sincroniza los medios y las tasas de la tienda.');
        return;
      }
      if (!mounted) return;
      final result = await showModalBottomSheet<List<Map<String, dynamic>>>(
        context: context,
        isScrollControlled: true,
        builder: (context) => SafeArea(child: CheckoutPaymentLinesEditor(
          initialPayments: initial,
          methods: methodsConCxc,
          rates: rates,
          totalCup: _esV1 ? _totalEquivalenteBase : finalTotal,
          onSave: (lines) => Navigator.pop(context, lines),
        )),
      );
      if (result != null && mounted) {
        setState(() {
          _editedPaymentLines = result;
          _confirmedPayment = null;
        });
      }
    } catch (e) {
      if (mounted) _showErrorMessage('No se pudo abrir el desglose: $e');
    } finally {
      if (mounted) setState(() => _loadingPaymentEditor = false);
    }
  }

  Widget _buildPaymentBreakdownSection() {
    if (_esV1) return _buildDesgloseV1();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_editedPaymentLines == null)
          _buildPaymentBreakdownDetails(paymentBreakdown)
        else
          Card(child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('Desglose de Pagos', style: VentiqHomeTheme.tituloSeccion),
              if (_monedaForzada != null) _buildMonedaForzadaBadge(_monedaForzada!),
              for (final line in _editedPaymentLines!)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text('${line['denominacion']}: ${PriceUtils.formatPaymentAmount(line)}'),
                ),
              Text('Equivalente: ${PriceUtils.paymentTotalCup(_editedPaymentLines!).toStringAsFixed(2)} CUP'),
            ]),
          )),
        OutlinedButton.icon(
          onPressed: _isProcessing || _isLoadingUsdRate || _loadingPaymentEditor
              ? null : _editPaymentLines,
          icon: const Icon(Icons.edit_outlined),
          label: Text(_loadingPaymentEditor ? 'Cargando medios de pago…' : 'Distribuir pagos'),
        ),
      ],
    );
  }

  Widget _buildDesgloseV1() {
    final lines = _currencyPaymentLines;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: VentiqHomeTheme.card,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: VentiqHomeTheme.border),
            boxShadow: VentiqHomeTheme.shadowCard,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Desglose de Pagos', style: VentiqHomeTheme.tituloSeccion),
              const SizedBox(height: 12),
              if (lines.isEmpty)
                const Text(
                  'Algunos productos no tienen método de pago asignado',
                  style: TextStyle(
                    fontSize: 14,
                    color: VentiqHomeTheme.warning,
                    fontWeight: FontWeight.w600,
                  ),
                )
              else
                for (final line in lines)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${line['denominacion']}',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: VentiqHomeTheme.textPrimary,
                            ),
                          ),
                        ),
                        Text(
                          PriceUtils.formatPaymentAmount(line),
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: VentiqHomeTheme.primary,
                          ),
                        ),
                      ],
                    ),
                  ),
              const SizedBox(height: 8),
              const Divider(),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Total por métodos de pago:',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: VentiqHomeTheme.textPrimary,
                    ),
                  ),
                  Text(
                    _formatImportesPorMoneda(
                      _importesPorMoneda(conDescuento: false),
                    ),
                    textAlign: TextAlign.end,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: VentiqHomeTheme.primary,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        OutlinedButton.icon(
          onPressed: _isProcessing || _isLoadingUsdRate || _loadingPaymentEditor
              ? null
              : _editPaymentLines,
          icon: const Icon(Icons.edit_outlined),
          label: Text(
            _loadingPaymentEditor
                ? 'Cargando medios de pago…'
                : 'Distribuir pagos',
          ),
        ),
      ],
    );
  }

  Widget _buildPaymentBreakdownDetails(Map<String, double> breakdown) {
    final forzada = _monedaForzada;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: VentiqHomeTheme.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: VentiqHomeTheme.border),
        boxShadow: VentiqHomeTheme.shadowCard,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Desglose de Pagos', style: VentiqHomeTheme.tituloSeccion),
          // Aquí no llega el chip de la barra: sin este aviso, el vendedor
          // vería desaparecer el selector por línea sin saber por qué.
          if (forzada != null) ...[
            const SizedBox(height: 4),
            _buildMonedaForzadaBadge(forzada),
          ],
          const SizedBox(height: 12),
          if (breakdown.isEmpty) ...[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: VentiqHomeTheme.warning.withOpacity(0.10),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: VentiqHomeTheme.warning.withOpacity(0.35),
                ),
              ),
              child: const Row(
                children: [
                  Icon(
                    Icons.warning_amber_rounded,
                    color: VentiqHomeTheme.warning,
                    size: 20,
                  ),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Algunos productos no tienen método de pago asignado',
                      style: TextStyle(
                        fontSize: 14,
                        color: VentiqHomeTheme.warning,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ] else ...[
            ...breakdown.entries.map((entry) {
              final methodName = entry.key;
              final amount = entry.value;
              final icon = _getPaymentMethodIcon(methodName);
              final methodInfo = _paymentMethodInfoForName(methodName);
              final methodId = methodInfo?.id;
              final esPendiente = methodInfo?.esPagoPendiente ?? false;
              final currency = methodId == null
                  ? _monedaBase
                  : (_paymentCurrencyByMethodId[methodId] ?? _monedaBase);
              final tasaLinea = _tasaDe(currency);
              final displayAmount = (currency == _monedaBase || tasaLinea <= 0)
                  ? amount
                  : amount / tasaLinea;
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Text(icon, style: const TextStyle(fontSize: 16)),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              methodName,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: VentiqHomeTheme.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (methodId != null && !esPendiente && _haySelectorMoneda) ...[
                      _buildCurrencySelector(methodId, currency),
                      const SizedBox(width: 8),
                    ],
                    Text(
                      '${displayAmount.toMoneyString(2)} $currency',
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: VentiqHomeTheme.primary,
                      ),
                    ),
                  ],
                ),
              );
            }).toList(),
            const SizedBox(height: 8),
            const Divider(),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Total por métodos de pago:',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: VentiqHomeTheme.textPrimary,
                  ),
                ),
                Text(
                  _formatImportesPorMoneda(
                    _importesPorMoneda(conDescuento: false),
                  ),
                  textAlign: TextAlign.end,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: VentiqHomeTheme.primary,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// Recuerda que la divisa de cobro la impone la tienda y no se puede cambiar.
  Widget _buildMonedaForzadaBadge(String moneda) {
    return Tooltip(
      message: 'La tienda fuerza esta moneda: la venta se cobra en ella.',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.lock_outline,
            size: 13,
            color: VentiqHomeTheme.textSecondary,
          ),
          const SizedBox(width: 4),
          Text(
            'Moneda fija: $moneda',
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: VentiqHomeTheme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  /// Busca el método de pago asociado a un nombre del desglose para obtener
  /// su id real y si es Pago Pendiente.
  ({int id, bool esPagoPendiente})? _paymentMethodInfoForName(String name) {
    for (final item in widget.order.items) {
      final method = item.paymentMethod;
      if (method != null && method.denominacion == name) {
        return (id: method.id, esPagoPendiente: method.esPagoPendiente);
      }
    }
    return null;
  }

  /// Selector de moneda de la línea, **adaptado al número de divisas**.
  ///
  /// - 1 divisa (lo normal: solo CUP): no se pinta nada.
  /// - 2 divisas: toggle compacto, un solo toque (como el CUP/USD de antes).
  /// - 3 o más: menú desplegable.
  ///
  /// Actualiza [_paymentCurrencyByMethodId], que usan `_currencyPaymentLines`,
  /// el desglose offline y la validación previa al cobro.
  Widget _buildCurrencySelector(int methodId, String currency) {
    final opciones = _divisasDisponibles;
    if (opciones.length < 2) return const SizedBox.shrink();

    void seleccionar(String c) {
      setState(() {
        if (c == _monedaBase) {
          _paymentCurrencyByMethodId.remove(methodId);
        } else {
          _paymentCurrencyByMethodId[methodId] = c;
        }
      });
    }

    if (opciones.length == 2) {
      return Container(
        decoration: BoxDecoration(
          color: VentiqHomeTheme.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: VentiqHomeTheme.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: opciones.map((c) {
            final selected = c == currency;
            return GestureDetector(
              onTap: () => seleccionar(c),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: selected
                      ? VentiqHomeTheme.primary
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  c,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: selected
                        ? Colors.white
                        : VentiqHomeTheme.textSecondary,
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      );
    }

    return PopupMenuButton<String>(
      initialValue: currency,
      tooltip: 'Moneda de cobro',
      onSelected: seleccionar,
      itemBuilder: (_) => opciones
          .map((c) => PopupMenuItem<String>(value: c, child: Text(c)))
          .toList(),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: VentiqHomeTheme.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: VentiqHomeTheme.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              currency,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
            const Icon(Icons.arrow_drop_down, size: 16),
          ],
        ),
      ),
    );
  }

  String _getPaymentMethodIcon(String methodName) {
    final lowerName = methodName.toLowerCase();
    if (lowerName.contains('efectivo') || lowerName.contains('cash'))
      return '💵';
    if (lowerName.contains('digital') ||
        lowerName.contains('tarjeta') ||
        lowerName.contains('card'))
      return '💳';
    if (lowerName.contains('transferencia') || lowerName.contains('transfer'))
      return '🏦';
    return '💰';
  }

  // ====================== MODO RESTAURANTE: SELECTOR DE MESA ======================

  Widget _buildMesaSelectorSection() {
    final mesa = _mesaSeleccionada;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: VentiqHomeTheme.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color:
              mesa == null
                  ? VentiqHomeTheme.warning.withOpacity(0.5)
                  : VentiqHomeTheme.border,
          width: mesa == null ? 1.4 : 1,
        ),
        boxShadow: VentiqHomeTheme.shadowCard,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.table_restaurant,
                color: VentiqHomeTheme.warning,
                size: 22,
              ),
              const SizedBox(width: 8),
              const Text('Mesa de la cuenta', style: VentiqHomeTheme.tituloSeccion),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: VentiqHomeTheme.warning.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text(
                  'Modo Restaurante',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    color: VentiqHomeTheme.warning,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (mesa == null) ...[
            const Text(
              'Selecciona una mesa para asociar esta cuenta',
              style: TextStyle(
                fontSize: 13,
                color: VentiqHomeTheme.textSecondary,
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _abrirSelectorMesas,
                icon: const Icon(Icons.search),
                label: const Text('Seleccionar mesa'),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
          ] else ...[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: VentiqHomeTheme.primary.withOpacity(0.06),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: VentiqHomeTheme.primary.withOpacity(0.18),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: VentiqHomeTheme.primary,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      mesa.numero,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Mesa ${mesa.numero}',
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: VentiqHomeTheme.textPrimary,
                          ),
                        ),
                        Row(
                          children: [
                            if (mesa.zona != null && mesa.zona!.isNotEmpty) ...[
                              const Icon(
                                Icons.location_on_outlined,
                                size: 12,
                                color: VentiqHomeTheme.textSecondary,
                              ),
                              const SizedBox(width: 2),
                              Text(
                                mesa.zona!,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: VentiqHomeTheme.textSecondary,
                                ),
                              ),
                              const SizedBox(width: 8),
                            ],
                            const Icon(
                              Icons.people_alt_outlined,
                              size: 12,
                              color: VentiqHomeTheme.textSecondary,
                            ),
                            const SizedBox(width: 2),
                            Text(
                              'Cap: ${mesa.capacidad}',
                              style: const TextStyle(
                                fontSize: 12,
                                color: VentiqHomeTheme.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.swap_horiz),
                    color: VentiqHomeTheme.primary,
                    tooltip: 'Cambiar mesa',
                    onPressed: _abrirSelectorMesas,
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _abrirSelectorMesas() async {
    // Si la lista está vacía, intentar cargar
    if (_mesasDisponibles.isEmpty) {
      await _cargarMesasDisponibles();
    }

    if (!mounted) return;

    final selected = await showModalBottomSheet<Mesa>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _MesaPickerSheet(mesas: _mesasDisponibles),
    );

    if (selected != null) {
      setState(() {
        _mesaSeleccionada = selected;
        _buyerNameController.text = 'Mesa ${selected.numero}';
      });
      // También guardar como mesa activa en el servicio (por consistencia).
      _orderService.setActiveMesa(idMesa: selected.id, numero: selected.numero);
    }
  }

  Widget _buildBuyerInfoSection() {
    if (_noSolicitarCliente) {
      return const SizedBox.shrink();
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: VentiqHomeTheme.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: VentiqHomeTheme.border),
        boxShadow: VentiqHomeTheme.shadowCard,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Datos del Comprador', style: VentiqHomeTheme.tituloSeccion),
          const SizedBox(height: 12),
          TextFormField(
            controller: _buyerNameController,
            decoration: const InputDecoration(
              labelText: 'Nombre completo *',
            ),
            validator: (value) {
              if (value == null || value.trim().isEmpty) {
                return 'El nombre es requerido';
              }
              return null;
            },
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _buyerPhoneController,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(
              labelText: 'Teléfono (opcional)',
            ),
            validator: (value) {
              // Phone is now optional, no validation required
              return null;
            },
          ),
        ],
      ),
    );
  }

  Widget _buildExtraContactsSection() {
    // Si no se solicita cliente, ocultar esta sección también
    if (_noSolicitarCliente) {
      return const SizedBox.shrink();
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: VentiqHomeTheme.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: VentiqHomeTheme.border),
        boxShadow: VentiqHomeTheme.shadowCard,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Contactos Adicionales',
            style: VentiqHomeTheme.tituloSeccion,
          ),
          const SizedBox(height: 8),
          const Text(
            'Opcional - Contactos extras del cliente',
            style: TextStyle(
              fontSize: 12,
              color: VentiqHomeTheme.textSecondary,
            ),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _extraContactsController,
            maxLines: 3,
            decoration: const InputDecoration(
              hintText: 'Ej: María - 555-1234, Juan - 555-5678',
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFinalTotalSection() {
    final totales = _importesPorMoneda(conDescuento: true);
    final subtotales = _importesPorMoneda(conDescuento: false);
    final descuentos = CheckoutTotalesMoneda.diferencia(subtotales, totales);
    final esBase = totales.isEmpty ||
        (totales.length == 1 && totales.keys.single == _monedaBase);
    final equivalenteBase = _totalEquivalenteBase;
    final secondaryLabel = esBase
        ? (_usdRate > 0
              ? 'Equivalente USD (1 USD = ${_usdRate.toStringAsFixed(2)} $_monedaBase)'
              : 'Equivalente USD')
        : 'Equivalente $_monedaBase';
    final secondaryAmount = esBase
        ? (_usdRate > 0
              ? '${(equivalenteBase / _usdRate).toMoneyString(2)} USD'
              : 'N/D')
        : '${equivalenteBase.toMoneyString(2)} $_monedaBase';

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: VentiqHomeTheme.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: VentiqHomeTheme.border),
        boxShadow: VentiqHomeTheme.shadowCard,
      ),
      child: Column(
        children: [
          CheckoutAmountRow(
            label: 'Subtotal:',
            amount: _formatImportesPorMoneda(subtotales),
            labelStyle: const TextStyle(
              fontSize: 14,
              color: VentiqHomeTheme.textSecondary,
            ),
            amountStyle: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: VentiqHomeTheme.textPrimary,
            ),
          ),
          if (_promoDiscount > 0) ...[
            const SizedBox(height: 4),
            CheckoutAmountRow(
              label: 'Descuento promocional:',
              amount: descuentos.isEmpty
                  ? '-${_formatCheckoutAmount(_promoDiscount)}'
                  : _formatImportesPorMoneda(descuentos, prefijo: '-'),
              labelStyle: const TextStyle(
                fontSize: 14,
                color: VentiqHomeTheme.success,
              ),
              amountStyle: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: VentiqHomeTheme.success,
              ),
            ),
          ],
          const Divider(height: 18),
          CheckoutAmountRow(
            label: 'Total Final:',
            amount: _formatImportesPorMoneda(totales),
            labelStyle: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: VentiqHomeTheme.textPrimary,
            ),
            amountStyle: const TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w800,
              color: VentiqHomeTheme.primary,
            ),
          ),
          const SizedBox(height: 8),
          CheckoutAmountRow(
            label: secondaryLabel,
            amount: secondaryAmount,
            isLoading: _isLoadingUsdRate,
            labelStyle: const TextStyle(
              fontSize: 13,
              color: VentiqHomeTheme.textSecondary,
              fontWeight: FontWeight.w600,
            ),
            amountStyle: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: VentiqHomeTheme.textPrimary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOperationPhotoSection() {
    final hasPhoto = _fotoOperacionBytes != null;
    final accent = hasPhoto ? VentiqHomeTheme.success : VentiqHomeTheme.primary;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: accent.withOpacity(0.06),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: accent.withOpacity(0.25)),
      ),
      child: Row(
        children: [
          Icon(
            hasPhoto ? Icons.check_circle_outline : Icons.add_a_photo_outlined,
            color: accent,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              hasPhoto
                  ? 'Foto de la operación seleccionada'
                  : 'Debes adjuntar una foto para crear la operación',
              style: const TextStyle(
                fontSize: 13,
                color: VentiqHomeTheme.textPrimary,
              ),
            ),
          ),
          TextButton(
            onPressed: _pickOperationPhoto,
            child: Text(hasPhoto ? 'Cambiar' : 'Agregar'),
          ),
        ],
      ),
    );
  }

  Widget _buildOfflinePhotoNotice() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: VentiqHomeTheme.warning.withOpacity(0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: VentiqHomeTheme.warning.withOpacity(0.3)),
      ),
      child: Row(
        children: [
          const Icon(Icons.wifi_off_rounded, color: VentiqHomeTheme.warning),
          const SizedBox(width: 12),
          const Expanded(
            child: Text(
              'En modo offline no se puede gestionar la imagen de la operación. '
              'La orden se creará sin foto.',
              style: TextStyle(
                fontSize: 13,
                color: VentiqHomeTheme.textSecondary,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickOperationPhoto() async {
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
    if (source == null) return;

    try {
      Uint8List bytes;
      String name;
      String? mime;
      if (kIsWeb) {
        final picked = await web_picker.pickImageWeb(
          useCamera: source == ImageSource.camera,
        );
        if (picked == null) return;
        bytes = picked.bytes;
        name = picked.name;
        mime = picked.mimeType;
      } else {
        final picked = await _imagePicker.pickImage(
          source: source,
          imageQuality: 80,
          maxWidth: 1400,
        );
        if (picked == null) return;
        bytes = await picked.readAsBytes();
        name = picked.name;
        mime = picked.mimeType;
      }
      if (!mounted) return;
      setState(() {
        _fotoOperacionBytes = bytes;
        _fotoOperacionNombre = name;
        _fotoOperacionMime = mime;
      });
    } catch (e) {
      if (mounted) _showErrorMessage('No se pudo seleccionar la foto: $e');
    }
  }

  Future<String?> _uploadOperationPhoto() async {
    final bytes = _fotoOperacionBytes;
    if (bytes == null) return null;
    final filename = (_fotoOperacionNombre ?? 'operacion.jpg').replaceAll(
      RegExp(r'[^A-Za-z0-9._-]'),
      '_',
    );
    final path =
        'operaciones/${DateTime.now().millisecondsSinceEpoch}_$filename';
    await Supabase.instance.client.storage
        .from('productos')
        .uploadBinary(
          path,
          bytes,
          fileOptions: FileOptions(
            contentType: _fotoOperacionMime ?? 'image/jpeg',
          ),
        );
    return Supabase.instance.client.storage
        .from('productos')
        .getPublicUrl(path);
  }

  /// Guarda la foto en disco para subirla cuando haya conexión.
  Future<String?> _persistOfflineOperationPhoto(String orderId) async {
    final bytes = _fotoOperacionBytes;
    if (bytes == null || kIsWeb) return null;
    try {
      final dir = await getApplicationDocumentsDirectory();
      final folder = Directory(p.join(dir.path, 'operaciones_offline'));
      if (!await folder.exists()) {
        await folder.create(recursive: true);
      }
      final ext = (_fotoOperacionMime?.contains('png') == true) ? 'png' : 'jpg';
      final file = File(p.join(folder.path, '$orderId.$ext'));
      await file.writeAsBytes(bytes, flush: true);
      print('📷 Foto offline guardada en ${file.path}');
      return file.path;
    } catch (e) {
      print('❌ Error guardando foto offline: $e');
      return null;
    }
  }

  Widget _buildCreateOrderButton() {
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton(
        onPressed: _isProcessing ? null : _createOrder,
        style: ElevatedButton.styleFrom(
          backgroundColor: VentiqHomeTheme.primary,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(vertical: 16),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        child:
            _isProcessing
                ? const SizedBox(
                  height: 20,
                  width: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                  ),
                )
                : const Text(
                  'Crear Orden',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
      ),
    );
  }

  void _applyPromo() {
    final promoCode = _promoCodeController.text.trim();
    if (promoCode.isEmpty) {
      _showErrorMessage('Ingresa un código promocional');
      return;
    }

    // Simple promo validation (you can make this more sophisticated)
    if (promoCode.toUpperCase() == 'DESCUENTO10' ||
        promoCode.toUpperCase() == 'PROMO10') {
      setState(() {
        _promoDiscount = PriceUtils.roundDiscountPrice(
          totalAfterPromo * promoDiscountPercentage,
        );
        _promoApplied = true;
      });
      _showSuccessMessage('¡Código promocional aplicado!');
    } else {
      _showErrorMessage('Código promocional inválido');
    }
  }

  void _removePromo() {
    setState(() {
      _promoDiscount = 0.0;
      _promoApplied = false;
      _promoCodeController.clear();
    });
  }

  // Generar código de cliente basado en el nombre encriptado (máximo 20 caracteres)
  String _generateClientCode(String buyerName) {
    // Crear hash MD5 del nombre
    final bytes = utf8.encode(buyerName.toLowerCase().trim());
    final digest = md5.convert(bytes);

    // Tomar los primeros 12 caracteres del hash para mantener el código bajo 20 caracteres
    final clientCode = 'CLI${digest.toString().substring(0, 12).toUpperCase()}';

    print(
      '🔐 Código generado para "$buyerName": $clientCode (${clientCode.length} caracteres)',
    );
    return clientCode;
  }

  // Registrar cliente en Supabase y retornar el ID del cliente
  Future<int?> _registerClientInSupabase(
    String buyerName,
    String buyerPhone,
  ) async {
    try {
      print('🔄 Registrando cliente en Supabase...');
      print('  - Nombre: $buyerName');
      print(
        '  - Teléfono: ${buyerPhone.isNotEmpty ? buyerPhone : "No proporcionado"}',
      );

      // Generar código de cliente encriptado
      final clientCode = _generateClientCode(buyerName);

      final response = await Supabase.instance.client.rpc(
        'fn_insertar_cliente_con_contactos',
        params: {
          'p_codigo_cliente':
              clientCode, // Código generado desde nombre encriptado
          'p_contactos': null, // Sin contactos adicionales por ahora
          'p_direccion': null, // No tenemos dirección
          'p_documento_identidad': null, // No tenemos documento
          'p_email': null, // No tenemos email
          'p_fecha_nacimiento': null, // No tenemos fecha nacimiento
          'p_genero': null, // No tenemos género
          'p_limite_credito': 0, // Sin límite de crédito
          'p_nombre_completo': buyerName,
          'p_telefono': buyerPhone.isNotEmpty ? buyerPhone : null,
          'p_tipo_cliente': 1, // Tipo cliente por defecto
        },
      );

      print('✅ Respuesta fn_insertar_cliente_con_contactos:');
      print('$response');

      if (response != null && response['status'] == 'success') {
        final idCliente = response['id_cliente'] as int;
        print('✅ Cliente registrado exitosamente - ID: $idCliente');
        return idCliente; // Retornar el ID del cliente
      } else {
        print(
          '⚠️ Advertencia al registrar cliente: ${response?['message'] ?? "Respuesta vacía"}',
        );
        return null;
      }
    } catch (e) {
      print('❌ Error al registrar cliente en Supabase: $e');
      // No lanzamos excepción para no interrumpir el flujo de la venta
      return null;
    }
  }

  void _createOrder() async {
    // En modo restaurante el formulario del comprador puede estar oculto;
    // sólo validar el form si seguimos pidiendo cliente.
    if (!_modoRestaurante && !_formKey.currentState!.validate()) {
      return;
    }

    // En modo restaurante, exigir mesa seleccionada
    if (_modoRestaurante && _mesaSeleccionada == null) {
      _showErrorMessage('Debes seleccionar una mesa antes de crear la cuenta');
      return;
    }

    if (_solicitarImagenOperacion &&
        !widget.order.isOfflineOrder &&
        _fotoOperacionBytes == null) {
      _showErrorMessage('Debes adjuntar una foto para crear la operación');
      return;
    }

    if (_esV1 && _promoApplied) {
      _showErrorMessage('El descuento de la venta nueva se hace en el detalle.');
      return;
    }

    // Validate that all products have payment methods assigned
    final breakdown = paymentBreakdown;
    if (breakdown.isEmpty) {
      _showErrorMessage(
        'Todos los productos deben tener un método de pago asignado',
      );
      return;
    }

    // Toda divisa distinta de la base necesita tasa para poder consolidar.
    // Antes solo se comprobaba USD; con más divisas hay que comprobarlas todas.
    // La venta nueva ya trae su tasa en cada linea y no usa este desglose.
    if (_esV1) {
      if (widget.order.items.any((item) => item.seleccion == null)) {
        _showErrorMessage('Falta la moneda de un producto. Vuelve al detalle.');
        return;
      }
    }
    final sinTasa = _esV1 ? <String>{} : _paymentCurrencyByMethodId.values
        .where((c) => c != _monedaBase && _tasaDe(c) <= 0)
        .toSet();
    if (sinTasa.isNotEmpty) {
      _showErrorMessage(
        'No hay tipo de cambio para ${sinTasa.join(", ")}. '
        'Sincroniza la tienda o cobra en $_monedaBase.',
      );
      return;
    }

    // Offline se cobra como online: las tasas de TODAS las monedas de la
    // tienda viajan en el sync (tasas_tienda_cup), así que cualquier divisa
    // con tasa cacheada es válida. Las que no tengan tasa ya quedaron
    // bloqueadas por el chequeo `sinTasa` de arriba.

    final tienePagoPendiente = !_esV1 &&
        widget.order.items.any(
          (item) => item.paymentMethod?.esPagoPendiente ?? false,
        );
    if (tienePagoPendiente && !await CxcSolicitudService.tpvPuedeCrear()) {
      _showErrorMessage(
        'Este TPV no puede crear solicitudes de cuenta por cobrar. '
        'Cambia el método de pago de los productos.',
      );
      return;
    }
    if (tienePagoPendiente &&
        _buyerNameController.text.trim().isEmpty) {
      _showErrorMessage('Indica el nombre del cliente para la cuenta por cobrar.');
      return;
    }
    final isOfflineCxc =
        widget.order.isOfflineOrder ||
        await _userPreferencesService.shouldStayFullyOffline() ||
        await _userPreferencesService.isOfflineModeEnabled();
    if (tienePagoPendiente && isOfflineCxc) {
      if (CxcSolicitudService.pendingHashOffline == null) {
        final auth = await pedirAutorizacionCxcOffline(context);
        if (auth == null) return;
        CxcSolicitudService.pendingNombreOffline = auth.nombre;
        CxcSolicitudService.pendingHashOffline = auth.llaveHash;
      }
    }

    // Un importe 0 es una línea del pago de la venta (no se descarta).
    // El total asignado, sin contar esos ceros, tiene que cubrir la orden.
    final paymentLines = _currencyPaymentLines;
    final objetivo = _esV1 ? _totalEquivalenteBase : finalTotal;
    if (_isLoadingUsdRate || _loadingPaymentEditor) return;
    final monedaInvalida = !_esV1 && paymentLines.any((line) {
      final currency = PriceUtils.paymentCurrency(line);
      return !_divisasDisponibles.contains(currency) ||
          (_monedaForzada != null && currency != _monedaForzada);
    });
    final importeInvalido = paymentLines.any((line) {
      final amount = PriceUtils.paymentAmount(line);
      return !amount.isFinite || amount < 0;
    });
    final noCuadra = objetivo > 0 && (paymentLines.isEmpty ||
        (PriceUtils.paymentTotalCup(paymentLines) - objetivo).abs() > 0.01);
    if (monedaInvalida || importeInvalido || noCuadra) {
      _showErrorMessage('Revisa el desglose: las monedas deben estar habilitadas y los pagos deben coincidir con el total.');
      return;
    }

    setState(() {
      _isProcessing = true;
    });

    try {
      // Anti-rollback: actualizar timestamp observado en cada venta
      await _userPreferencesService.updateLastSeenTimestamp();

      final buyerName = _buyerNameController.text.trim();
      final buyerPhone = _buyerPhoneController.text.trim();
      final isOffline =
          widget.order.isOfflineOrder ||
          await _userPreferencesService.shouldStayFullyOffline() ||
          await _userPreferencesService.isOfflineModeEnabled();

      if (_solicitarImagenOperacion &&
          !isOffline &&
          _fotoOperacionBytes == null) {
        throw StateError('Debes adjuntar una foto para crear la operación');
      }

      // Online: subir ya. Offline: se omite la foto (no se puede gestionar).
      String? fotoOperacionUrl;
      if (_solicitarImagenOperacion &&
          !isOffline &&
          _fotoOperacionBytes != null) {
        fotoOperacionUrl = await _uploadOperationPhoto();
        if (fotoOperacionUrl == null) {
          throw StateError('No se pudo subir la foto de la operación');
        }
      }

      if (isOffline) {
        print(
          '🔌 Procesando orden offline - Capturando datos del cliente y creando orden offline',
        );
        await _processOfflineOrder(buyerName, buyerPhone, breakdown);
      } else {
        print('🌐 Procesando orden online - Flujo normal');
        await _processOnlineOrder(
          buyerName,
          buyerPhone,
          breakdown,
          fotoOperacionUrl,
        );
      }
    } catch (e) {
      _showErrorMessage('Error al crear la orden: $e');
    } finally {
      if (mounted) {
        setState(() {
          _isProcessing = false;
        });
      }
    }
  }

  /// Procesar orden en modo offline
  Future<void> _processOfflineOrder(
    String buyerName,
    String buyerPhone,
    Map<String, double> breakdown,
  ) async {
    try {
      final conMedios = _conMediosEditados(widget.order);
      if (conMedios == null) return;

      // Obtener datos del usuario
      final userData = await _userPreferencesService.getUserData();
      final idTienda = await _userPreferencesService.getIdTienda();
      final idTpv = await _userPreferencesService.getIdTpv();
      final idSeller = await _userPreferencesService.getIdSeller();

      // Generar ID único para la orden offline (para la UI) y un client_uuid
      // estable para idempotencia al sincronizar (evita ventas duplicadas).
      final offlineOrderId = '${DateTime.now().millisecondsSinceEpoch}';
      final clientUuid = UuidGenerator.v4();

      // Puntos de la venta. Se emiten aquí (sin red) con el `client_uuid` como
      // llave: el sincronizador los encuentra después por esa misma llave y
      // registra el reclamo cuando la venta sube. Si falla, `emitir` devuelve
      // null y la venta sigue igual.
      final puntosOffline = await PuntosLocalService.instance.emitir(
        clave: clientUuid,
        puntos: await PuntosLocalService.instance.calcularPara(widget.order),
      );

      // Calcular totales
      double subtotal = 0.0;
      double totalDescuentos = _promoDiscount;

      // Preparar desglose de pagos por método
      Map<String, Map<String, dynamic>> paymentBreakdown = {};
      final itemTotals = <String, double>{};

      for (final item in widget.order.items) {
        final itemTotal = _calculateItemPrice(item);
        subtotal += itemTotal;
        itemTotals[item.id] = itemTotal;

        print('🔌 OFFLINE - Producto: ${item.producto.denominacion}');
        print('  - Precio unitario base: \$${item.precioUnitario}');
        print(
          '  - Subtotal con método de pago: \$${itemTotal.toStringAsFixed(2)}',
        );
        print(
          '  - Método de pago: ${item.paymentMethod?.denominacion ?? "Sin método"}',
        );

        // Agrupar por método de pago
        final rawMethodId = item.paymentMethod?.id;
        final normalizedMethodId = rawMethodId;
        final paymentMethodId = normalizedMethodId?.toString() ?? 'sin_metodo';
        final currency = normalizedMethodId == null
                ? _monedaBase
                : (_paymentCurrencyByMethodId[normalizedMethodId] ??
                      _monedaBase);
        final tasaLinea = _tasaDe(currency);
        // Clave (método, moneda): el mismo método puede ir en dos divisas.
        final clave = '$paymentMethodId|$currency';
        if (!paymentBreakdown.containsKey(clave)) {
          paymentBreakdown[clave] = {
            'id_medio_pago': normalizedMethodId,
            'denominacion': item.paymentMethod?.denominacion ?? 'Sin método',
            'monto': 0.0,
            'moneda': currency,
            'tasa_cambio': currency == _monedaBase ? 1.0 : tasaLinea,
            'tasa_usd': currency == 'USD' ? tasaLinea : null,
            'es_digital': item.paymentMethod?.esDigital ?? false,
            'es_efectivo': item.paymentMethod?.esEfectivo ?? false,
          };
        }
        paymentBreakdown[clave]!['monto'] =
            (paymentBreakdown[clave]!['monto'] as double) +
            (currency == _monedaBase ? itemTotal : itemTotal / tasaLinea);
      }

      final total = subtotal - totalDescuentos;

      final openTurno = await _userPreferencesService.getOfflineTurno();
      final localTurnoId =
          openTurno?['local_id']?.toString() ??
          openTurno?['local_turno_id']?.toString();

      // Hora corregida contra el servidor (ver ServerTimeService) para que
      // fecha_creacion no quede desfasada por un reloj de dispositivo mal
      // ajustado, y así la orden se siga asociando al turno correcto.
      final nowServerCorrected = ServerTimeService().now();

      // Crear estructura de orden virtual con datos del cliente
      final orderData = {
        'id': offlineOrderId,
        'client_uuid': clientUuid,
        'id_tienda': idTienda,
        'id_tpv': idTpv,
        'id_vendedor': idSeller,
        'id_usuario': userData['userId'],
        'fecha_creacion': nowServerCorrected.toIso8601String(),
        'subtotal': subtotal,
        'total_descuentos': totalDescuentos,
        'total': total,
        'estado': 'pendiente_sincronizacion',
        // Estado de negocio con el que debe quedar la orden tras sincronizar.
        // Una venta de checkout es 'completada'. Se usa al subir (para aplicar
        // el cambio de estado en el servidor) y al marcar la orden sincronizada
        // (para reescribir el estado local y poder purgarla).
        'estado_final': 'completada',
        'is_pending_sync': true,
        'created_offline_at': nowServerCorrected.toIso8601String(),
        if (localTurnoId != null) 'local_turno_id': localTurnoId,
        // DATOS DEL CLIENTE / MESA CAPTURADOS
        'buyer_name': buyerName,
        'buyer_phone': buyerPhone,
        'extra_contacts': _extraContactsController.text.trim(),
        'promo_code': _promoApplied ? _promoCodeController.text.trim() : null,
        'promo_discount': _promoDiscount,
        'id_mesa': _mesaSeleccionada?.id,
        'mesa_numero': _mesaSeleccionada?.numero,
        'items': await Future.wait(
          widget.order.items.map((item) async {
            final itemTotal =
                itemTotals[item.id] ?? _calculateItemPrice(item);
            // ✅ CORREGIDO: Usar el precio unitario correcto calculado desde el subtotal
            final precioUnitarioCorrect =
                item.cantidad > 0
                    ? itemTotal / item.cantidad
                    : item.precioUnitario;

            print(
              '💾 GUARDANDO OFFLINE - Producto: ${item.producto.denominacion}',
            );
            print('  - Precio unitario base: \$${item.precioUnitario}');
            print(
              '  - Subtotal con método de pago: \$${itemTotal.toStringAsFixed(2)}',
            );
            print(
              '  - Precio unitario correcto guardado: \$${precioUnitarioCorrect}',
            );
            print(
              '  - Método de pago: ${item.paymentMethod?.denominacion ?? "Sin método"}',
            );

            final ingredientes =
                await ProductRecipeCacheService().snapshotIngredientsForItem(
                  item,
                );

            return {
              'id_producto': item.producto.id,
              'denominacion': item.producto.denominacion,
              'cantidad': item.cantidad,
              'precio_unitario':
                  precioUnitarioCorrect, // ✅ Precio correcto según método de pago
              'subtotal': itemTotal, // ✅ Subtotal con precio correcto
              'id_medio_pago': item.paymentMethod?.id,
              'metodo_pago': item.paymentMethod?.denominacion,
              'medio_pago_es_efectivo': item.paymentMethod?.esEfectivo ?? false,
              'medio_pago_es_digital': item.paymentMethod?.esDigital ?? false,
              'inventory_metadata': item.inventoryData,
              'es_elaborado': item.producto.esElaborado,
              'es_servicio': item.producto.esServicio,
              if (ingredientes != null) 'ingredientes': ingredientes,
              // FASE 4 presentaciones: `cantidad` está en la presentación
              // elegida, así que la orden pendiente tiene que llevar cuál es.
              // Sin esto, al sincronizar horas después el ítem se sube sin
              // presentación y el servidor cae al fallback de la base: "2"
              // se interpreta como 2 Bolsas cuando eran 2 Bultos.
              //
              // Nombre y factor van también porque el resumen de cierre se
              // arma offline y no puede consultar la cadena.
              'id_presentacion': item.idPresentacion,
              'presentacion_nombre': item.presentacionNombre,
              'presentacion_factor': item.presentacionFactor,
            };
          }),
        ),
        'desglose_pagos': _currencyPaymentLines,
        'origen': {'tipo': widget.origenTipo},
        if (CxcSolicitudService.pendingNombreOffline != null)
          'cxc_autorizado_por_nombre': CxcSolicitudService.pendingNombreOffline,
        if (CxcSolicitudService.pendingHashOffline != null)
          'cxc_llave_hash': CxcSolicitudService.pendingHashOffline,
      };
      ContratoPendiente.aplicar(
        pending: orderData,
        version: widget.order.versionMonetaria,
        origen: widget.origenTipo,
        selecciones: [
          for (final item in conMedios.items) item.seleccion?.toJson(),
        ],
      );

      // Persistir foto localmente para subirla al sincronizar
      if (_solicitarImagenOperacion && _fotoOperacionBytes != null) {
        final localPath = await _persistOfflineOperationPhoto(offlineOrderId);
        if (localPath != null) {
          orderData['foto_operacion_local_path'] = localPath;
          orderData['foto_operacion_mime'] = _fotoOperacionMime ?? 'image/jpeg';
        } else if (kIsWeb) {
          // Fallback web: base64 en la orden pendiente
          orderData['foto_operacion_base64'] = base64Encode(
            _fotoOperacionBytes!,
          );
          orderData['foto_operacion_mime'] = _fotoOperacionMime ?? 'image/jpeg';
        }
      }

      // Confirmación de pago por SMS (informativa). En offline no podemos
      // llamar al RPC; guardamos el SMS parseado en la orden pendiente para
      // que la sincronización lo suba junto con la venta.
      final smsPayment = await _resolveSmsPayment();
      if (smsPayment != null) {
        orderData['pago_sms_json'] = smsPayment.toJson();
      }

      // Guardar orden pendiente
      await _userPreferencesService.savePendingOrder(orderData);
      await _finishSmsWatch(smsPayment);

      // Actualizar inventario en cache
      for (final item in widget.order.items) {
        // 🚫 No rebajar stock local de productos elaborados ni servicios.
        // En el flujo online el backend descuenta los ingredientes en lugar
        // del producto elaborado; al sincronizarse ocurrirá lo mismo. Si lo
        // descontáramos aquí, el cache offline se quedaría sin stock (porque
        // el "stock" de un elaborado se calcula dinámicamente a partir de
        // sus ingredientes) y la cantidad se restaría dos veces.
        if (item.producto.esElaborado || item.producto.esServicio) {
          print(
            '⏭️ OFFLINE - Omitiendo rebaja de stock local para '
            '${item.producto.esElaborado ? "elaborado" : "servicio"}: '
            '${item.producto.denominacion} (id=${item.producto.id})',
          );
          continue;
        }

        final inventoryMetadata = item.inventoryData;

        if (inventoryMetadata != null) {
          final variantId = (inventoryMetadata['id_variante'] as num?)?.toInt();
          final inventoryId =
              (inventoryMetadata['id_inventario'] as num?)?.toInt();
          final locationId =
              (inventoryMetadata['id_ubicacion'] as num?)?.toInt();

          // FASE 5: el delta va sobre la PRESENTACION vendida y sin truncar.
          // `item.cantidad` esta en la presentacion elegida desde la Fase 4, asi
          // que aplicarlo a la base descontaria Bolsas por Bultos; y `.toInt()`
          // se comia las ventas fraccionadas (0,5 kg -> 0).
          await _userPreferencesService.updateProductInventoryInCache(
            item.producto.id,
            variantId,
            item.cantidad,
            inventoryId: inventoryId,
            locationId: locationId,
            presentationId:
                item.idPresentacion ??
                (inventoryMetadata['id_presentacion'] as num?)?.toInt(),
          );
        } else {
          await _userPreferencesService.updateProductInventoryInCache(
            item.producto.id,
            null,
            item.cantidad,
            presentationId: item.idPresentacion,
          );
        }
      }

      // Limpiar orden actual
      _orderService.cancelCurrentOrder();

      // Mostrar mensaje de éxito
      _showSuccessMessage(
        '¡Orden offline creada exitosamente!\nSe sincronizará cuando tengas conexión.',
      );

      print('✅ Orden offline creada con datos del cliente: $offlineOrderId');
      print(
        '👤 Cliente: $buyerName${buyerPhone.isNotEmpty ? " - $buyerPhone" : ""}',
      );
      print('💰 Resumen de orden offline:');
      print('  - Subtotal: \$${subtotal.toStringAsFixed(2)}');
      print('  - Descuentos: \$${totalDescuentos.toStringAsFixed(2)}');
      print('  - Total final: \$${total.toStringAsFixed(2)}');
      print('💳 Desglose de pagos offline:');
      paymentBreakdown.forEach((key, value) {
        print(
          '  - ${value['denominacion']}: \$${value['monto'].toStringAsFixed(2)}',
        );
      });
      print('📦 Inventario actualizado en cache');

      // Si era flujo de mesa, volvemos a la pantalla de la mesa.
      final idMesaOffline = _mesaSeleccionada?.id;
      // En una venta de mostrador no se toca el contexto de mesa: la cuenta
      // activa pertenece a otro comensal y limpiarla le borraría al mesero el
      // atajo a su nota abierta.
      if (!SalesModeService.mostradorActivo) {
        _orderService.clearActiveMesa();
        // En offline no pasamos por finalizeOrderWithDetails (donde
        // OrderService llama a marcarCerrada + clearActive), así que limpiamos
        // aquí la cuenta activa para que NavigationHelper.goHome regrese a
        // /mesas en vez de a /categories.
        MesaCuentaService().clearActive();
      }
      // Puntos: se enseña el código al cliente antes de salir. Es modal; el
      // vendedor lo muestra y lo cierra para continuar.
      if (puntosOffline != null && mounted) {
        await PuntosReclamoSheet.mostrar(
          context,
          token: puntosOffline,
          cliente: buyerName,
        );
      }

      if (_modoRestaurante && idMesaOffline != null) {
        Navigator.pushNamedAndRemoveUntil(
          context,
          '/mesa-detail',
          (route) => route.settings.name == '/mesas',
          arguments: idMesaOffline,
        );
      } else {
        // Servicentro y mostrador: abrir órdenes con el detalle de la venta.
        Navigator.pushNamedAndRemoveUntil(
          context,
          '/orders',
          (route) => false,
          arguments: offlineOrderId,
        );
      }
    } catch (e) {
      print('❌ Error creando orden offline: $e');
      _showErrorMessage('Error al crear la orden offline: $e');
    }
  }

  /// Refresca la política y completa el contrato si la tienda ya lo exige.
  /// Null: se mostró el error y la venta no se envió.
  Future<Order?> _conContratoDeOperacion(Order order) async {
    final idTienda = await _userPreferencesService.getIdTienda();
    if (idTienda != null) {
      await StoreConfigService.syncStoreConfig(idTienda);
    }
    final politica = await PoliticaMonedaStore.leer();
    if (!ContratoVentaOperacion.exige(
      version: order.versionMonetaria,
      modoActivo: politica.modoActivo,
      bloqueaOrdenNueva: politica.bloqueaOrdenNueva,
    )) {
      return order;
    }
    final offline = await _userPreferencesService.shouldUseLocalData();
    final medios = await PaymentMethodService.getPaymentMethodsWithCache(
      isOfflineModeEnabled: offline,
    );
    final preparado = ContratoVentaOperacion.preparar(
      order: order,
      modoActivo: politica.modoActivo,
      bloqueaOrdenNueva: politica.bloqueaOrdenNueva,
      origen: widget.origenTipo,
      medios: medios,
    );
    if (preparado.error != null) {
      _showErrorMessage(preparado.error!);
      return null;
    }
    return preparado.order;
  }

  /// Lleva el desglose de «Distribuir pagos» a las líneas producto-v1.
  /// Null: se mostró el error y la venta no se envió.
  Order? _conMediosEditados(Order order) {
    final editadas = _editedPaymentLines;
    if (editadas == null || order.versionMonetaria != 'producto-v1') {
      return order;
    }
    final resultado = CobroV1Medios.aplicar(order.items, editadas);
    if (resultado.error != null) {
      _showErrorMessage(resultado.error!);
      return null;
    }
    return order.copyWith(items: resultado.items);
  }

  /// Procesar orden en modo online (flujo original)
  Future<void> _processOnlineOrder(
    String buyerName,
    String buyerPhone,
    Map<String, double> breakdown,
    String? fotoOperacionUrl,
  ) async {
    try {
      // 1. Registrar el cliente en Supabase si tenemos datos.
      // En modo restaurante NO registramos cliente — la cuenta se asocia a una mesa.
      int? idCliente;

      if (!_modoRestaurante && buyerName.isNotEmpty) {
        idCliente = await _registerClientInSupabase(buyerName, buyerPhone);
        print('📝 ID Cliente capturado: $idCliente');
      } else if (_modoRestaurante) {
        print(
          '🍽️ Modo restaurante: omitiendo registro de cliente (mesa ${_mesaSeleccionada?.numero})',
        );
      }

      // 2. Create order with all the collected information
      final orderData = {
        'buyerName': buyerName,
        'buyerPhone': buyerPhone,
        'extraContacts': _extraContactsController.text.trim(),
        'paymentMethod':
            'Múltiples métodos', // Since we have individual payment methods per product
        'promoCode': _promoApplied ? _promoCodeController.text.trim() : null,
        'promoDiscount': _promoDiscount,
        'finalTotal': finalTotal,
        'originalTotal': subtotal,
        'idCliente': idCliente, // Agregar ID del cliente al orderData
        'idMesa': _mesaSeleccionada?.id, // ID de mesa en modo restaurante
        'paymentBreakdown': breakdown, // Add payment breakdown
        'fotoOperacionUrl': fotoOperacionUrl,
        'id': widget.order.id,
        'origen': {'tipo': widget.origenTipo},
      };

      // Update the order with final information
      final updatedOrder = widget.order.copyWith(
        total: finalTotal,
        notas: _buildOrderNotes(orderData),
        buyerName: _buyerNameController.text.trim(),
        buyerPhone: _buyerPhoneController.text.trim(),
        extraContacts:
            _extraContactsController.text.trim().isNotEmpty
                ? _extraContactsController.text.trim()
                : null,
        paymentMethod: 'Múltiples métodos',
        pagos: _currencyPaymentLines,
        idMesa: _mesaSeleccionada?.id,
        mesaNumero: _mesaSeleccionada?.numero,
      );

      // La web a veces llega aquí con la política vieja en caché. Si la tienda
      // ya exige el contrato, fn_registrar_venta_v3 rechaza la fila. Se refresca
      // la política y, si falta el contrato, se arma en CUP con el precio y el
      // medio que ya tiene cada línea.
      final conContrato = await _conContratoDeOperacion(updatedOrder);
      if (conContrato == null) return;
      final orderParaEnviar = _conMediosEditados(conContrato);
      if (orderParaEnviar == null) return;

      // Finalize the order
      final result = await _orderService.finalizeOrderWithDetails(
        orderParaEnviar,
        orderData,
      );

      if (result['success'] == true) {
        // Confirmación de pago por SMS (informativa). Si llegó un SMS de
        // PAGOxMOVIL que cuadra con el total, lo adjuntamos a la operación.
        final operationId = result['operationId'];
        if (operationId is int) {
          await _persistSmsConfirmation(operationId);
          final esCxc = !_esV1 &&
              widget.order.items.any(
                (item) => item.paymentMethod?.esPagoPendiente ?? false,
              );
          if (esCxc) {
            final idTienda = await _userPreferencesService.getIdTienda();
            final idTpv = await _userPreferencesService.getIdTpv();
            if (idTienda != null && idTpv != null) {
              try {
                final idClienteCxc = await CxcSolicitudService.asegurarCliente(
                  idTienda: idTienda,
                  nombre: _buyerNameController.text.trim(),
                  telefono: _buyerPhoneController.text.trim(),
                );
                await CxcSolicitudService.crearOnline(
                  idOperacion: operationId,
                  idClienteCxc: idClienteCxc,
                  idTpv: idTpv,
                );
                CxcSolicitudService.pendingNombreOffline = null;
                CxcSolicitudService.pendingHashOffline = null;
                if (mounted) {
                  await Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) =>
                          CxcSolicitudEsperaScreen(idOperacion: operationId),
                    ),
                  );
                }
              } catch (e) {
                _showErrorMessage(
                  'La venta quedó registrada, pero no se pudo crear la solicitud de CxC: $e',
                );
              }
            }
          }
          await _userPreferencesService.guardarPagosVenta(
            orderId: 'ORD-$operationId',
            operationId: operationId,
            clientUuid: updatedOrder.clientUuid,
            payments: _currencyPaymentLines
                .map((line) => Map<String, dynamic>.from(line))
                .toList(),
          );
        }

        // Show success and navigate back
        if (result['paymentWarning'] != null) {
          _showErrorMessage(
            'Orden creada con advertencia: ${result['paymentWarning']}',
          );
        } else {
          _showSuccessMessage('¡Orden registrada exitosamente!');
        }

        // Si estábamos en flujo de mesa, volver a la pantalla de la mesa
        // (más natural que ir a /orders global).
        final idMesa = _mesaSeleccionada?.id;

        // Puntos: OrderService ya emitió el código y lo registró en el
        // servidor (venta online). Se enseña antes de salir.
        final puntosOnline = result['puntos'];
        if (puntosOnline is Map && mounted) {
          await PuntosReclamoSheet.mostrar(
            context,
            token: TokenPuntos(
              token: puntosOnline['token'] as String,
              puntos: (puntosOnline['puntos'] as num).toInt(),
              confirmado: puntosOnline['confirmado'] == true,
            ),
            cliente: buyerName,
          );
        }

        // Igual que en offline: la venta de mostrador no arrastra la mesa.
        if (!SalesModeService.mostradorActivo) {
          _orderService.clearActiveMesa();
          // Belt-and-suspenders: OrderService.finalizeOrderWithDetails ya hace
          // clearActive() tras marcarCerrada, pero si esa rama no se ejecutó
          // por alguna razón (cuenta no asociada, error silencioso), aquí lo
          // garantizamos para que el Home vuelva a /mesas.
          MesaCuentaService().clearActive();
        }
        if (_modoRestaurante && idMesa != null) {
          Navigator.pushNamedAndRemoveUntil(
            context,
            '/mesa-detail',
            (route) => route.settings.name == '/mesas',
            arguments: idMesa,
          );
        } else {
          final createdOrderId =
              operationId != null ? 'ORD-$operationId' : null;
          if (createdOrderId != null) {
            _orderService.updateOrderIdInCache(updatedOrder.id, createdOrderId);
          }
          // Servicentro y mostrador: abrir órdenes + detalle de la venta.
          Navigator.pushNamedAndRemoveUntil(
            context,
            '/orders',
            (route) => false,
            arguments: createdOrderId,
          );
        }
      } else {
        _showErrorMessage('Error al registrar la venta: ${result['error']}');
      }
    } catch (e) {
      print('❌ Error procesando orden online: $e');
      _showErrorMessage('Error al procesar la orden: $e');
    }
  }

  String _buildOrderNotes(Map<String, dynamic> orderData) {
    final notes = <String>[];

    if (orderData['buyerName']?.isNotEmpty == true) {
      notes.add('Cliente: ${orderData['buyerName']}');
    }

    if (orderData['buyerPhone']?.isNotEmpty == true) {
      notes.add('Teléfono: ${orderData['buyerPhone']}');
    }

    if (orderData['extraContacts']?.isNotEmpty == true) {
      notes.add('Contactos adicionales: ${orderData['extraContacts']}');
    }

    if (orderData['paymentMethod'] != null) {
      notes.add('Método de pago: ${orderData['paymentMethod']}');
    }

    // Add payment breakdown details
    if (orderData['paymentBreakdown'] != null) {
      final breakdown = orderData['paymentBreakdown'] as Map<String, double>;
      notes.add('Desglose de pagos:');
      breakdown.forEach((method, amount) {
        notes.add('  - $method: \$${amount.toStringAsFixed(2)}');
      });
    }

    if (orderData['promoCode']?.isNotEmpty == true) {
      notes.add(
        'Código promocional: ${orderData['promoCode']} (Descuento: \$${orderData['promoDiscount']?.toStringAsFixed(2) ?? '0.00'})',
      );
    }

    notes.add(
      'Total original: \$${orderData['originalTotal']?.toStringAsFixed(2) ?? '0.00'}',
    );
    notes.add(
      'Total final: \$${orderData['finalTotal']?.toStringAsFixed(2) ?? '0.00'}',
    );

    return notes.join('\n');
  }

  void _showSuccessMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: VentiqHomeTheme.success),
    );
  }

  void _showErrorMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: VentiqHomeTheme.danger),
    );
  }
}

/// Bottom sheet con grilla de mesas activas para asociar al checkout.
/// Devuelve la mesa elegida vía Navigator.pop.
class _MesaPickerSheet extends StatefulWidget {
  final List<Mesa> mesas;
  const _MesaPickerSheet({required this.mesas});

  @override
  State<_MesaPickerSheet> createState() => _MesaPickerSheetState();
}

class _MesaPickerSheetState extends State<_MesaPickerSheet> {
  String _busqueda = '';
  String? _zonaFiltro;

  List<String> get _zonas {
    final s = <String>{};
    for (final m in widget.mesas) {
      final z = m.zona?.trim();
      if (z != null && z.isNotEmpty) s.add(z);
    }
    return s.toList()..sort();
  }

  List<Mesa> get _filtradas {
    return widget.mesas.where((m) {
      if (_zonaFiltro != null && m.zona != _zonaFiltro) return false;
      if (_busqueda.trim().isNotEmpty) {
        final q = _busqueda.trim().toLowerCase();
        if (!m.numero.toLowerCase().contains(q) &&
            !(m.zona?.toLowerCase().contains(q) ?? false)) {
          return false;
        }
      }
      return true;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.7,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      builder: (ctx, scrollController) {
        return Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
          ),
          child: Column(
            children: [
              Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  color: VentiqHomeTheme.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Row(
                  children: [
                    const Icon(
                      Icons.table_restaurant,
                      color: VentiqHomeTheme.warning,
                    ),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Seleccionar Mesa',
                        style: VentiqHomeTheme.tituloSeccion,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  decoration: const InputDecoration(
                    hintText: 'Buscar mesa...',
                    prefixIcon: Icon(Icons.search, size: 20),
                    isDense: true,
                  ),
                  onChanged: (v) => setState(() => _busqueda = v),
                ),
              ),
              if (_zonas.isNotEmpty)
                SizedBox(
                  height: 44,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(right: 6, top: 8),
                        child: ChoiceChip(
                          label: const Text(
                            'Todas',
                            style: TextStyle(fontSize: 12),
                          ),
                          selected: _zonaFiltro == null,
                          onSelected: (_) => setState(() => _zonaFiltro = null),
                        ),
                      ),
                      for (final z in _zonas)
                        Padding(
                          padding: const EdgeInsets.only(right: 6, top: 8),
                          child: ChoiceChip(
                            label: Text(
                              z,
                              style: const TextStyle(fontSize: 12),
                            ),
                            selected: _zonaFiltro == z,
                            onSelected: (_) => setState(() => _zonaFiltro = z),
                          ),
                        ),
                    ],
                  ),
                ),
              Expanded(
                child:
                    _filtradas.isEmpty
                        ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(32),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                   Icons.search_off,
                                   size: 56,
                                   color: VentiqHomeTheme.border,
                                 ),
                                 const SizedBox(height: 12),
                                 Text(
                                   widget.mesas.isEmpty
                                       ? 'No hay mesas activas creadas.\nVe a "Mesas y Comensales" para crear una.'
                                       : 'No hay mesas que coincidan con los filtros',
                                   textAlign: TextAlign.center,
                                   style: const TextStyle(
                                     color: VentiqHomeTheme.textSecondary,
                                   ),
                                 ),
                              ],
                            ),
                          ),
                        )
                        : GridView.builder(
                          controller: scrollController,
                          padding: EdgeInsets.fromLTRB(
                            16,
                            16,
                            16,
                            16 + MediaQuery.paddingOf(context).bottom,
                          ),
                          gridDelegate:
                              const SliverGridDelegateWithMaxCrossAxisExtent(
                                maxCrossAxisExtent: 150,
                                mainAxisSpacing: 10,
                                crossAxisSpacing: 10,
                                childAspectRatio: 1,
                              ),
                          itemCount: _filtradas.length,
                          itemBuilder: (_, i) {
                            final m = _filtradas[i];
                            Color border;
                            Color bg;
                            if (m.ordenesAbiertas == 0) {
                              border = VentiqHomeTheme.success;
                              bg = VentiqHomeTheme.success.withOpacity(0.07);
                            } else if (m.ordenesAbiertas == 1) {
                              border = VentiqHomeTheme.warning;
                              bg = VentiqHomeTheme.warning.withOpacity(0.09);
                            } else {
                              border = VentiqHomeTheme.danger;
                              bg = VentiqHomeTheme.danger.withOpacity(0.07);
                            }
                            return Material(
                              color: bg,
                              borderRadius: BorderRadius.circular(12),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(12),
                                onTap: () => Navigator.pop(context, m),
                                child: Container(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: border,
                                      width: 1.5,
                                    ),
                                  ),
                                  padding: const EdgeInsets.all(10),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        m.numero,
                                        style: const TextStyle(
                                          fontSize: 18,
                                          fontWeight: FontWeight.w800,
                                          color: VentiqHomeTheme.textPrimary,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      if (m.zona != null && m.zona!.isNotEmpty)
                                        Text(
                                          m.zona!,
                                          style: const TextStyle(
                                            fontSize: 11,
                                            color: VentiqHomeTheme.textSecondary,
                                            fontStyle: FontStyle.italic,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      const Spacer(),
                                      Row(
                                        children: [
                                          const Icon(
                                            Icons.people_alt_outlined,
                                            size: 13,
                                            color: VentiqHomeTheme.textSecondary,
                                          ),
                                          const SizedBox(width: 3),
                                          Text(
                                            '${m.capacidad}',
                                            style: const TextStyle(
                                              fontSize: 12,
                                              color: VentiqHomeTheme.textSecondary,
                                            ),
                                          ),
                                          const Spacer(),
                                          if (m.ordenesAbiertas > 0)
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 5,
                                                    vertical: 1,
                                                  ),
                                              decoration: BoxDecoration(
                                                color: border,
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                              ),
                                              child: Text(
                                                '${m.ordenesAbiertas}',
                                                style: const TextStyle(
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.bold,
                                                  color: Colors.white,
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
              ),
            ],
          ),
        );
      },
    );
  }
}
