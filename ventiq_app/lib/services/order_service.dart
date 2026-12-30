import '../money/contrato_venta_operacion.dart';
import '../money/offline_readiness.dart';
import '../money/politica_moneda.dart';
import '../money/politica_moneda_store.dart';
import '../money/product_currency_order.dart';
import '../money/venta_v1_envio.dart';
import 'venta_v1_cliente.dart';
import '../models/order.dart';
import '../models/product.dart';
import '../models/payment_method.dart';
import '../models/mesa_cuenta.dart';
import '../models/pedido_resultado.dart';
import '../utils/precio_efectivo.dart';
import '../utils/promotion_rules.dart';
import '../utils/price_utils.dart';
import '../utils/uuid_generator.dart';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'user_preferences_service.dart';
import 'puntos_local_service.dart';
import 'mesa_cuenta_service.dart';
import 'sales_mode_service.dart';
import 'store_config_service.dart';
import 'auto_sync_service.dart';
import 'turno_service.dart'; // Import TurnoService
import 'connectivity_service.dart';
import '../models/price_list_cache.dart';
import 'price_list_cache_service.dart';
import 'price_list_sale_guard.dart';
import 'rpc_m01.dart';

class OrderService extends ChangeNotifier {
  static final OrderService _instance = OrderService._internal();
  factory OrderService() => _instance;
  OrderService._internal();

  Order? _currentOrder;
  DecisionDuplicado? duplicadoPendiente;
  final List<Order> _orders = [];

  /// Clave estable por operación y estado destino. Un reintento de la misma
  /// sesión no abre otro cambio.
  final Map<String, String> _estadoUuidPorOperacion = {};

  // ID de mesa activa para el flujo de modo restaurante (se setea desde
  // MesaDetailScreen antes de empezar a agregar productos; el checkout la lee
  // al finalizar la orden).
  int? _activeMesaId;
  String? _activeMesaNumero;

  // Getter para la orden actual
  Order? get currentOrder => _currentOrder;

  bool _mismaSeleccion(OrderItem item, ProductCurrencySeleccion? seleccion) {
    if (item.seleccion == null && seleccion == null) return true;
    if (item.seleccion == null || seleccion == null) return false;
    return item.seleccion!.monedaVenta == seleccion.monedaVenta &&
        item.seleccion!.tipoCobro == seleccion.tipoCobro &&
        item.seleccion!.idMedioPago == seleccion.idMedioPago;
  }
  List<Order> get orders => List.from(_orders);

  /// Identidad de una fila de `detalles.items` de `fn_listar_ordenes`.
  ///
  /// El join con inventario puede repetir una extracción, pero dos
  /// extracciones del mismo producto (otra moneda, ubicación o presentación)
  /// son líneas distintas y ninguna se puede descartar.
  static String claveLineaServidor(Map<String, dynamic> item) {
    final extraccion = item['id_extraccion'];
    if (extraccion != null) return 'ext_$extraccion';
    final linea = item['id_linea_cliente']?.toString() ?? '';
    if (linea.isNotEmpty) return 'lin_$linea';
    return [
      item['id_producto'],
      item['variante']?['id'] ?? 'no_variant',
      item['id_presentacion'] ?? 'no_presentacion',
      item['id_ubicacion'] ?? 'no_ubicacion',
      item['moneda_venta'] ?? 'no_moneda',
    ].join('_');
  }

  /// Mutates the in-memory list. Do not assign into [orders] (it is a copy).
  bool applyLocalOrderStatus(String orderId, OrderStatus newStatus) {
    final idx = _orders.indexWhere((o) => o.id == orderId);
    if (idx == -1) return false;
    if (_orders[idx].status == newStatus) return false;
    _orders[idx] = _orders[idx].copyWith(status: newStatus);
    return true;
  }

  bool applyLocalOrderPagos(
    String orderId,
    List<Map<String, dynamic>> payments,
  ) {
    final idx = _orders.indexWhere((o) => o.id == orderId);
    if (idx == -1) return false;
    _orders[idx] = _orders[idx].copyWith(
      pagos: PriceUtils.normalizePayments(payments),
    );
    return true;
  }

  int? get activeMesaId => _activeMesaId;
  String? get activeMesaNumero => _activeMesaNumero;

  /// Asocia una mesa al flujo de venta actual.
  /// Se llama desde MesaDetailScreen antes de "+ Nueva Cuenta".
  void setActiveMesa({required int idMesa, String? numero}) {
    _activeMesaId = idMesa;
    _activeMesaNumero = numero;
    print('🍽️ Mesa activa: $idMesa ($numero)');
  }

  /// Limpia la mesa activa (al cancelar/finalizar venta o al salir del modo).
  void clearActiveMesa() {
    if (_activeMesaId != null) {
      print('🍽️ Mesa activa limpiada (era $_activeMesaId)');
    }
    _activeMesaId = null;
    _activeMesaNumero = null;
  }

  // Crear una nueva orden o obtener la actual
  Order getCurrentOrCreateOrder() {
    if (_currentOrder == null ||
        _currentOrder!.status != OrderStatus.borrador) {
      _currentOrder = Order(
        id: 'ORD-${DateTime.now().millisecondsSinceEpoch}',
        fechaCreacion: DateTime.now(),
        items: [],
        total: 0.0,
        status: OrderStatus.borrador,
        pagos: null, // ✅ Inicializar pagos como null para órdenes nuevas
      );
    }
    return _currentOrder!;
  }

  /// Resultado del ultimo item pedido por la ruta de Fase 2. Lo consulta la UI
  /// justo despues de addItemToCurrentOrder para saber si el plato se envio a
  /// cocina y con que numero de comanda, sin tener que recargar la cuenta.
  /// Es null cuando la linea no paso por fn_pedir_item_cuenta.
  PedidoResultado? _ultimoPedido;
  PedidoResultado? get ultimoPedido => _ultimoPedido;

  // Agregar item a la orden actual
  //
  // En modo restaurante, si hay una cuenta de mesa activa
  // (MesaCuentaService.activeCuentaId != null), el item NO se guarda en el
  // carrito local: se persiste directamente en BD vía
  // `MesaCuentaService.agregarItem`. Esto evita duplicar la lógica de carrito
  // en cada pantalla — categorías, detalles, escáner, búsqueda llaman a este
  // mismo método y el redirect es transparente.
  //
  // EXCEPCIÓN: venta de mostrador (`SalesModeService.mostradorActivo`). Es una
  // venta normal, sin mesa ni comensal, así que el item tiene que ir al
  // carrito local aunque quede una cuenta de mesa activa en memoria — si no,
  // los productos del mostrador terminaban cargados a la cuenta del último
  // comensal atendido.
  /// Datos de la presentación de una línea: `(id, nombre, factorRel)`.
  ///
  /// FASE 4 presentaciones. Los tres vienen en `inventoryData`, puestos por la
  /// pantalla que sí tiene la cadena cargada
  /// (`product_details_screen._buildInventoryData`).
  ///
  /// No se resuelve aquí desde `producto.toJson()`: **`Product` no lleva las
  /// presentaciones** (ni el campo ni la clave en `toJson`), así que
  /// `PresentacionCadenaLocal.resolver` sobre él devuelve lista vacía siempre.
  /// La cadena vive en el payload del caché offline y en el estado de la
  /// pantalla, no en el modelo.
  ///
  /// Devuelve `null` si no hay presentación: el item queda sin ella y
  /// `equivalenteBase` cae a factor 1, o sea el comportamiento anterior a Fase 4.
  (int, String, double)? _datosPresentacion(
    Map<String, dynamic>? inventoryData,
  ) {
    final idPres = (inventoryData?['id_presentacion'] as num?)?.toInt();
    if (idPres == null) return null;

    final nombre = inventoryData?['presentacion_nombre'] as String?;
    final factor =
        (inventoryData?['presentacion_factor_rel'] as num?)?.toDouble();

    // Sin nombre ni factor el id solo sirve para el servidor; no se inventa
    // factor 1 porque daría equivalentes falsos en el cierre.
    if (nombre == null || nombre.isEmpty || factor == null) return null;
    return (idPres, nombre, factor);
  }

  Future<void> addItemToCurrentOrder({
    required Product producto,
    ProductVariant? variante,
    required double cantidad,
    required String ubicacionAlmacen,
    Map<String, dynamic>? inventoryData,
    double? precioUnitario,
    double? precioBase,
    Map<String, dynamic>? promotionData,
    ProductCurrencySeleccion? seleccion,
    bool unirConfirmado = false,
    bool unirCancelado = false,
  }) async {
    // D11: con lista de precios asignada al TPV, si su caché no sirve no se
    // agregan productos. La comprobación es local (caché de
    // `fn_lista_precio_tpv`); si hay red y la caché falta o es de otro TPV, el
    // guard pide **una** sincronización puntual y reintenta, para que el
    // vendedor online no tenga que sincronizar a mano. Offline sigue bloqueando.
    // Todas las pantallas que agregan al carrito pasan por este método.
    await PriceListSaleGuard(
      sincronizar: AutoSyncService().refrescarListaPrecios,
    ).exigir();

    final politica = await PoliticaMonedaStore.leer();
    if (politica.bloqueaOrdenNueva) {
      final readiness = await OfflineReadiness.inspeccionar();
      throw PoliticaMonedaException(
        readiness.listo
            ? 'La política de moneda está incompleta. No se creó la orden.'
            : readiness.mensaje,
      );
    }
    if (politica.modoActivo && seleccion == null) {
      throw PoliticaMonedaException('La linea necesita moneda, precio y tasa');
    }
    if (!politica.modoActivo && seleccion != null) {
      throw PoliticaMonedaException('La moneda por producto no esta activa');
    }
    duplicadoPendiente = null;
    var precio = precioUnitario ?? (variante?.precio ?? producto.precio);
    var precioOriginal = precioBase ?? (variante?.precio ?? producto.precio);

    // D3b/D21: si la pantalla llegó con el precio **general** cacheado antes de
    // que el TPV sincronizara su lista, manda el CUP que calculó el servidor.
    // Solo en ese caso exacto: no toca variantes con precio propio, ni precios
    // personalizados, ni promociones (esos no coinciden con la base general).
    if (seleccion == null && variante == null) {
      try {
        final enLista = await PriceListCacheService().precioDe(producto.id);
        final baseGeneral = producto.precio;
        final corregido = precioDeListaSobreGeneral(
          precioRecibido: precio,
          baseGeneral: baseGeneral,
          cupLista: enLista?.cup,
        );
        if (corregido != null) {
          precio = corregido;
          // El «original» de una línea de lista es el de la lista, no el general.
          if ((precioOriginal - baseGeneral).abs() <= 0.005) {
            precioOriginal = corregido;
          }
        }
      } catch (e) {
        print('⚠️ addItemToCurrentOrder: no se pudo leer la lista: $e');
      }
    }

    // Flujo de mesa: redirigir a la cuenta abierta de la mesa.
    final cuentaService = MesaCuentaService();
    final idCuentaActiva =
        SalesModeService.mostradorActivo ? null : cuentaService.activeCuentaId;
    if (idCuentaActiva != null) {
      if (seleccion != null) {
        await cuentaService.pedirOrderItem(
          idCuenta: idCuentaActiva,
          item: OrderItem(
            id: 'mesa-${seleccion.idLineaCliente}',
            producto: producto,
            variante: variante,
            cantidad: cantidad,
            precioUnitario: precio,
            precioBase: precioOriginal,
            ubicacionAlmacen: ubicacionAlmacen,
            inventoryData: inventoryData,
            promotionData: promotionData,
            seleccion: seleccion,
          ),
        );
        return;
      }
      final inv = inventoryData ?? const {};
      final idOpcionVariante =
          inv['id_opcion_variante'] is num
              ? (inv['id_opcion_variante'] as num).toInt()
              : null;
      final idPresentacion =
          inv['id_presentacion'] is num
              ? (inv['id_presentacion'] as num).toInt()
              : null;
      final idUbicacion =
          inv['id_ubicacion'] is num
              ? (inv['id_ubicacion'] as num).toInt()
              : null;

      try {
        // ══════════════════════════════════════════════════════════════════
        // FASE 2 · pedir != cobrar
        //
        // Con cocina_activa la linea se PIDE: se descuenta el inventario del
        // almacen correcto (barra o cocina) y, si el plato va a cocina, se
        // dispara la comanda. Sin cocina, se agrega igual que siempre y el
        // inventario se mueve al cobrar.
        //
        // La bifurcacion vive aqui, en un solo punto: todas las pantallas
        // (categorias, detalle, escaner, busqueda) pasan por este metodo.
        // ══════════════════════════════════════════════════════════════════
        if (StoreConfigService.cocinaActivaSync) {
          final res = await cuentaService.pedirItem(
            idCuenta: idCuentaActiva,
            idProducto: producto.id,
            cantidad: cantidad,
            precioUnitario: precio,
            idVariante: variante?.id,
            idOpcionVariante: idOpcionVariante,
            idPresentacion: idPresentacion,
            idUbicacion: idUbicacion,
            precioBase: precioOriginal,
            promotionData: promotionData,
            inventoryData: inventoryData,
            skuProducto: producto.sku,
            skuUbicacion: inv['sku_ubicacion'] as String?,
          );
          _ultimoPedido = res;
          print('🍽️ ${res.mensaje} (cuenta $idCuentaActiva)');
        } else {
          _ultimoPedido = null;
          await cuentaService.agregarItem(
            idCuenta: idCuentaActiva,
            idProducto: producto.id,
            cantidad: cantidad,
            precioUnitario: precio,
            idVariante: variante?.id,
            idOpcionVariante: idOpcionVariante,
            idPresentacion: idPresentacion,
            idUbicacion: idUbicacion,
            precioBase: precioOriginal,
            promotionData: promotionData,
            inventoryData: inventoryData,
            skuProducto: producto.sku,
            skuUbicacion: inv['sku_ubicacion'] as String?,
          );
          print(
            '🍽️ Item "${producto.denominacion}" agregado a cuenta $idCuentaActiva',
          );
        }
      } catch (e) {
        _ultimoPedido = null;
        print('❌ Error agregando item a cuenta de mesa: $e');
        rethrow;
      }
      return;
    }

    final order = getCurrentOrCreateOrder();

    // Verificar si ya existe un item similar. La presentación forma parte de
    // la identidad de la línea: `cantidad` está EN LA PRESENTACIÓN ELEGIDA, así
    // que sumar líneas con presentaciones distintas mezclaría unidades y al RPC
    // llegaría una sola `id_presentacion` para todo el total.
    final idPresNuevo = (inventoryData?['id_presentacion'] as num?)?.toInt();
    final existingItemIndex = order.items.indexWhere(
      (item) =>
          item.producto.id == producto.id &&
          ((item.variante == null && variante == null) ||
              (item.variante?.id == variante?.id)) &&
          (item.inventoryData?['id_presentacion'] as num?)?.toInt() ==
              idPresNuevo &&
          _mismaSeleccion(item, seleccion),
    );

    if (existingItemIndex != -1 && seleccion != null) {
      final decision = DuplicadoLinea.decidir(
        mismaPresentacion: true,
        mismaMoneda: true,
        mismoMedio: true,
        confirmado: unirConfirmado,
        cancelado: unirCancelado,
      );
      duplicadoPendiente = decision;
      if (decision != DecisionDuplicado.unir) return;
    }

    if (existingItemIndex != -1) {
      // Actualizar cantidad del item existente
      final existingItem = order.items[existingItemIndex];
      final updatedItem = existingItem.copyWith(
        cantidad: existingItem.cantidad + cantidad,
      );
      order.items[existingItemIndex] = updatedItem;
    } else {
      // Crear nuevo item con datos completos de inventario
      //
      // FASE 4 presentaciones: `cantidad` viene EN LA PRESENTACIÓN ELEGIDA (no en
      // unidades base), así que el item tiene que llevar cuál es. El nombre y el
      // factor se congelan aquí porque el cierre de turno se arma offline y ya no
      // puede consultar `app_dat_producto_presentacion`.
      final presDatos = _datosPresentacion(inventoryData);
      final newItem = OrderItem(
        id: 'ITEM-${DateTime.now().millisecondsSinceEpoch}-${order.items.length}',
        producto: producto,
        variante: variante,
        cantidad: cantidad,
        precioUnitario: precio,
        precioBase: precioOriginal,
        ubicacionAlmacen: ubicacionAlmacen,
        inventoryData: inventoryData,
        promotionData: promotionData,
        idPresentacion: presDatos?.$1,
        presentacionNombre: presDatos?.$2,
        presentacionFactor: presDatos?.$3,
        seleccion: seleccion,
      );
      order.items.add(newItem);
    }

    // Una orden versionada exige client_uuid propio: el contrato v1 lo
    // requiere y la preorden persistida se relee con esa misma validacion.
    final ordenVersionada = seleccion == null
        ? order
        : order.copyWith(
            versionMonetaria: ProductCurrencySeleccion.version,
            clientUuid: order.clientUuid ?? UuidGenerator.v4(),
          );
    // Actualizar total de la orden
    _updateOrderTotal(ordenVersionada);

    // Guardar automáticamente en persistencia
    _savePersistentPreorder();
    notifyListeners();
  }

  // Actualizar cantidad de un item
  void updateItemQuantity(String itemId, double newQuantity) {
    if (_currentOrder == null) return;

    final itemIndex = _currentOrder!.items.indexWhere(
      (item) => item.id == itemId,
    );
    if (itemIndex != -1) {
      if (newQuantity <= 0) {
        _currentOrder!.items.removeAt(itemIndex);
      } else {
        _currentOrder!.items[itemIndex] = _currentOrder!.items[itemIndex]
            .copyWith(cantidad: newQuantity);
      }
      _updateOrderTotal(_currentOrder!);

      // Guardar automáticamente en persistencia
      _savePersistentPreorder();
      notifyListeners();
    }
  }

  /// Refrescar promociones desde cache offline para items sin datos de promoción
  Future<void> refreshPromotionsFromCache({bool force = false}) async {
    if (_currentOrder == null || _currentOrder!.items.isEmpty) {
      return;
    }

    try {
      final userPrefs = UserPreferencesService();
      final globalPromotion = await userPrefs.getPromotionData();

      final productIds =
          _currentOrder!.items.map((item) => item.producto.id).toSet();
      final Map<int, List<Map<String, dynamic>>> productPromotions = {};

      for (final productId in productIds) {
        final promotions = await userPrefs.getProductPromotions(productId);
        if (promotions != null && promotions.isNotEmpty) {
          productPromotions[productId] = promotions;
        }
      }

      final updatedItems =
          _currentOrder!.items.map((item) {
            if (!force && item.promotionData != null) {
              return item;
            }

            final productPromos = productPromotions[item.producto.id];
            final activePromotion = PromotionRules.pickPromotionForDisplay(
              productPromotions: productPromos,
              globalPromotion: globalPromotion,
              quantity: item.cantidad,
            );

            if (activePromotion == null) {
              return force ? item.copyWith(promotionData: null) : item;
            }

            return item.copyWith(promotionData: activePromotion);
          }).toList();

      _currentOrder = _currentOrder!.copyWith(items: updatedItems);
      _updateOrderTotal(_currentOrder!);
      await _savePersistentPreorder();
    } catch (e) {
      print('❌ Error actualizando promociones offline: $e');
    }
  }

  /// Aplica un descuento manual para vendedores y actualiza la operación
  /// [discountType]: 1 = porcentaje, 2 = monto fijo
  Future<Map<String, dynamic>> applyManualDiscount({
    required Order order,
    required int discountType,
    required double discountValue,
  }) async {
    try {
      final userPrefs = UserPreferencesService();
      final isOfflineModeEnabled = await userPrefs.isOfflineModeEnabled();

      if (isOfflineModeEnabled) {
        return {
          'success': false,
          'error':
              'No es posible aplicar descuentos en modo offline. Conéctate para continuar.',
        };
      }

      final operationId = order.operationId;
      if (operationId == null) {
        return {
          'success': false,
          'error': 'La orden no tiene operación válida',
        };
      }

      final idSeller = await userPrefs.getIdSeller();
      final userId = await userPrefs.getUserId();

      if (idSeller == null || userId == null) {
        return {
          'success': false,
          'error':
              'Faltan datos del vendedor o usuario para registrar el descuento',
        };
      }

      try {
        final response = await Supabase.instance.client.rpc(
          'fn_m01_aplicar_descuento_manual',
          params: {
            'p_client_uuid': UuidGenerator.v4(),
            'p_id_operacion': operationId,
            'p_tipo_descuento': discountType,
            'p_valor_descuento': discountValue,
          },
        );
        final map = response is Map
            ? Map<String, dynamic>.from(response)
            : null;
        if (map == null || map['success'] != true) {
          return {
            'success': false,
            'error': map?['message'] ?? 'No se aplicó el descuento',
          };
        }
        final precioFinalRpc = (map['precio_final'] as num?)?.toDouble();
        final montoBaseRpc = (map['monto_base'] as num?)?.toDouble();
        final montoDescontadoRpc =
            (map['monto_descontado'] as num?)?.toDouble();
        if (precioFinalRpc != null) {
          final idx = _orders.indexWhere((o) => o.id == order.id);
          if (idx != -1) {
            _orders[idx] = _orders[idx].copyWith(
              total: precioFinalRpc,
              descuento: {
                'monto_real': montoBaseRpc,
                'monto_descontado': montoDescontadoRpc,
                'tipo_descuento': discountType,
                'valor_descuento': discountValue,
              },
            );
          }
        }
        return {
          'success': true,
          'montoBase': montoBaseRpc,
          'montoDescontado': montoDescontadoRpc,
          'precioFinal': precioFinalRpc,
        };
      } catch (e) {
        if (!_isRpcUnavailable(e, 'fn_m01_aplicar_descuento_manual')) {
          return {
            'success': false,
            'error': 'Error al aplicar el descuento: $e',
          };
        }
      }

      // Obtener datos de la operación para conocer cliente e importe original
      final operation =
          await Supabase.instance.client
              .from('app_dat_operacion_venta')
              .select('id_cliente, importe_total, precio_con_descuento_total')
              .eq('id_operacion', operationId)
              .maybeSingle();

      final double montoBase =
          (() {
            final precioDescuento = operation?['precio_con_descuento_total'];
            final importeTotal = operation?['importe_total'];
            if (precioDescuento != null)
              return (precioDescuento as num).toDouble();
            if (importeTotal != null) return (importeTotal as num).toDouble();
            return order.total;
          })();

      double montoDescontado =
          discountType == 1 ? montoBase * (discountValue / 100) : discountValue;
      if (montoDescontado < 0) montoDescontado = 0;

      final double precioFinal = (montoBase - montoDescontado).clamp(
        0,
        double.maxFinite,
      );

      // Registrar descuento en tabla app_dat_descuentos_vendedor
      await Supabase.instance.client
          .from('app_dat_descuentos_vendedor')
          .insert({
            'id_vendedor': idSeller,
            'uuid_usuario': userId,
            'id_operacion': operationId,
            'monto_real': montoBase,
            'monto_descontado': montoDescontado,
            'tipo_descuento': discountType,
            'valor_descuento': discountValue,
            'id_cliente': operation?['id_cliente'],
            'id_producto': null,
          });

      // Actualizar precio_con_descuento_total en app_dat_operacion_venta
      await Supabase.instance.client
          .from('app_dat_operacion_venta')
          .update({'precio_con_descuento_total': precioFinal})
          .eq('id_operacion', operationId);

      // Ajustar el pago de mayor importe EQUIVALENTE.
      //
      // Antes se ordenaban por `monto` NATIVO (comparar 45.000 CUP con 50 USD no
      // significa nada) y se escribía `monto = precioFinal` a secas, sin tocar
      // `moneda`, `tasa_usd` ni `monto_cup_equivalente`. En una venta en USD eso
      // grababa un importe en CUP como si fueran dólares y dejaba el equivalente
      // desincronizado con el importe.
      //
      // Ahora: se elige por equivalente en moneda base, el descuento se resta de
      // ese equivalente y el importe nativo se recalcula con la tasa del propio
      // pago. La fila queda coherente: monto × tasa = equivalente.
      final List<dynamic>? pagosResponse = await Supabase.instance.client
          .from('app_dat_pago_venta')
          .select('id, monto, moneda, tasa_usd, monto_cup_equivalente')
          .eq('id_operacion_venta', operationId);

      if (pagosResponse != null && pagosResponse.isNotEmpty) {
        final pagos = List<Map<String, dynamic>>.from(pagosResponse);

        double equivalenteDe(Map<String, dynamic> pago) {
          if (PriceUtils.paymentCurrency(pago) == PriceUtils.baseCurrency) {
            return PriceUtils.paymentAmount(pago);
          }
          return PriceUtils.paymentCupEquivalent(pago);
        }

        pagos.sort((a, b) => equivalenteDe(b).compareTo(equivalenteDe(a)));
        final pagoMayor = pagos.first;
        final pagoId = pagoMayor['id'] as int;

        // La aritmética vive en PriceUtils (función pura, con tests propios).
        final ajuste = PriceUtils.ajustarPagoPorDescuento(
          pagoMayor,
          montoDescontado: montoDescontado,
          montoBaseTotal: montoBase,
        );

        await Supabase.instance.client
            .from('app_dat_pago_venta')
            .update({
              'monto': ajuste.montoNativo,
              'importe_sin_descuento': ajuste.baseNativo,
              'monto_cup_equivalente': ajuste.equivalenteBase,
            })
            .eq('id', pagoId);
      }

      // Actualizar cache local de la orden (incluir descuento para impresión)
      final idx = _orders.indexWhere((o) => o.id == order.id);
      if (idx != -1) {
        _orders[idx] = _orders[idx].copyWith(
          total: precioFinal,
          descuento: {
            'monto_real': montoBase,
            'monto_descontado': montoDescontado,
            'tipo_descuento': discountType,
            'valor_descuento': discountValue,
          },
        );
      }

      return {
        'success': true,
        'montoBase': montoBase,
        'montoDescontado': montoDescontado,
        'precioFinal': precioFinal,
      };
    } catch (e) {
      print('❌ Error al aplicar descuento manual: $e');
      return {
        'success': false,
        'error': 'Error al aplicar el descuento: ${e.toString()}',
      };
    }
  }

  Future<Map<String, dynamic>> updateCustomerInfo({
    required Order order,
    required String? buyerName,
    required String? buyerPhone,
  }) async {
    try {
      final operationId = order.operationId;
      if (operationId == null) {
        return {
          'success': false,
          'error': 'La orden no tiene operación válida',
        };
      }

      // Buscar id_cliente / id_cliente_cxc de la operación
      final operation =
          await Supabase.instance.client
              .from('app_dat_operacion_venta')
              .select('id_cliente, id_cliente_cxc')
              .eq('id_operacion', operationId)
              .maybeSingle();

      final idClienteCxc = operation?['id_cliente_cxc'] as int?;
      final idCliente = operation?['id_cliente'] as int?;

      if (idClienteCxc == null && idCliente == null) {
        return {
          'success': false,
          'error':
              'Esta orden no tiene un cliente registrado en la base de datos',
        };
      }

      // Preparar datos a actualizar
      final updateData = <String, dynamic>{};
      if (buyerName != null && buyerName.isNotEmpty) {
        updateData['nombre_completo'] = buyerName;
      }
      if (buyerPhone != null) {
        // Permitir limpiar teléfono enviando string vacío → null
        updateData['telefono'] = buyerPhone.isEmpty ? null : buyerPhone;
      }
      if (updateData.isEmpty) {
        return {'success': false, 'error': 'No hay datos para actualizar'};
      }

      // Los clientes de cuentas por cobrar (app_dat_cliente_cxc) se editan
      // desde administración; el TPV solo actualiza app_dat_clientes.
      if (idClienteCxc != null) {
        return {
          'success': false,
          'error':
              'Los datos de clientes de cuentas por cobrar se editan desde administración',
        };
      }
      if (idCliente != null) {
        try {
          await Supabase.instance.client.rpc(
            'fn_m01_actualizar_cliente_venta',
            params: {
              'p_client_uuid': UuidGenerator.v4(),
              'p_id_operacion': operationId,
              'p_nombre': buyerName,
              'p_telefono': buyerPhone,
              'p_actualizar_telefono': buyerPhone != null,
            },
          );
        } catch (e) {
          if (!_isRpcUnavailable(e, 'fn_m01_actualizar_cliente_venta')) {
            rethrow;
          }
          await Supabase.instance.client
              .from('app_dat_clientes')
              .update(updateData)
              .eq('id', idCliente);
        }
      }

      // Actualizar cache local
      final idx = _orders.indexWhere((o) => o.id == order.id);
      if (idx != -1) {
        _orders[idx] = _orders[idx].copyWith(
          buyerName: buyerName,
          buyerPhone: buyerPhone,
        );
      }

      return {'success': true};
    } catch (e) {
      print('❌ Error al actualizar datos del cliente: $e');
      return {
        'success': false,
        'error': 'Error al actualizar: ${e.toString()}',
      };
    }
  }

  Future<Map<String, dynamic>> moveSalePaymentAmount({
    required String orderId,
    int? operationId,
    required int fromPaymentMethodId,
    required int toPaymentMethodId,
    required double amount,
    String? sourceCurrencyCode,
    double? sourceExchangeRate,
  }) async {
    try {
      final userPrefs = UserPreferencesService();
      final isOfflineModeEnabled = await userPrefs.isOfflineModeEnabled();
      if (isOfflineModeEnabled) {
        return _moveSalePaymentAmountOffline(
          orderId: orderId,
          fromPaymentMethodId: fromPaymentMethodId,
          toPaymentMethodId: toPaymentMethodId,
          amount: amount,
          sourceCurrencyCode: sourceCurrencyCode,
          sourceExchangeRate: sourceExchangeRate,
          userPrefs: userPrefs,
        );
      }

      if (operationId == null) {
        return {
          'success': false,
          'error': 'La orden aún no está sincronizada.',
        };
      }

      if (fromPaymentMethodId == toPaymentMethodId) {
        return {
          'success': false,
          'error':
              'Selecciona un método de pago diferente para mover el monto.',
        };
      }

      if (amount <= 0) {
        return {
          'success': false,
          'error': 'El monto a mover debe ser mayor que 0.',
        };
      }

      final userId = await userPrefs.getUserId();
      if (userId == null) {
        return {
          'success': false,
          'error': 'No se encontró el usuario para registrar el ajuste.',
        };
      }

      try {
        final response = await Supabase.instance.client.rpc(
          'fn_m01_mover_pago_venta',
          params: {
            'p_client_uuid': UuidGenerator.v4(),
            'p_id_operacion': operationId,
            'p_id_medio_origen': fromPaymentMethodId,
            'p_id_medio_destino': toPaymentMethodId,
            'p_monto': amount,
            'p_moneda': sourceCurrencyCode,
            'p_tasa': sourceExchangeRate,
          },
        );
        final map = response is Map
            ? Map<String, dynamic>.from(response)
            : null;
        if (map == null || map['success'] != true) {
          return {
            'success': false,
            'error': map?['message'] ?? 'No se movió el pago',
          };
        }
        return {
          'success': true,
          'sourceAmount': (map['source_amount'] as num?)?.toDouble(),
          'newSourceAmount': (map['new_source_amount'] as num?)?.toDouble(),
          'movedAmount': (map['moved_amount'] as num?)?.toDouble() ?? amount,
        };
      } catch (e) {
        if (!_isRpcUnavailable(e, 'fn_m01_mover_pago_venta')) {
          return {
            'success': false,
            'error': 'Error al ajustar el desglose: $e',
          };
        }
      }

      final List<dynamic>? pagosResponse = await Supabase.instance.client
          .from('app_dat_pago_venta')
          .select('id, id_medio_pago, monto, moneda, tasa_cambio, tasa_usd, monto_cup_equivalente')
          .eq('id_operacion_venta', operationId);

      if (pagosResponse == null || pagosResponse.isEmpty) {
        return {
          'success': false,
          'error': 'No se encontraron pagos asociados a la operación.',
        };
      }

      final pagos = List<Map<String, dynamic>>.from(pagosResponse);
      final sourceIndex = pagos.indexWhere(
        (pago) => pago['id_medio_pago'] == fromPaymentMethodId &&
            (sourceCurrencyCode == null || PriceUtils.paymentCurrency(pago) == sourceCurrencyCode) &&
            (sourceExchangeRate == null || PriceUtils.paymentRate(pago) == sourceExchangeRate),
      );

      if (sourceIndex == -1) {
        return {'success': false, 'error': 'El pago origen no fue encontrado.'};
      }

      final sourcePago = pagos[sourceIndex];
      final sourceAmount = PriceUtils.paymentAmount(sourcePago);

      if (amount > sourceAmount) {
        return {
          'success': false,
          'error':
              'El monto a mover no puede ser mayor al saldo del método origen.',
        };
      }

      // `amount` viene en la moneda NATIVA del pago origen. Se mueve su VALOR en
      // moneda base, de modo que el traspaso sigue siendo correcto aunque origen
      // y destino estén en divisas distintas.
      final double sourceRate =
          PriceUtils.paymentCurrency(sourcePago) == PriceUtils.baseCurrency
          ? 1.0
          : PriceUtils.paymentRate(sourcePago);
      if (!sourceRate.isFinite || sourceRate <= 0) {
        return {'success': false, 'error': 'El pago origen no tiene una tasa válida.'};
      }
      final sourceCurrency = PriceUtils.paymentCurrency(sourcePago);
      final double valorMovidoBase = amount * sourceRate;

      final targetPago = pagos.firstWhere(
        (pago) => pago['id_medio_pago'] == toPaymentMethodId &&
            PriceUtils.paymentCurrency(pago) == sourceCurrency &&
            (sourceCurrency == PriceUtils.baseCurrency ||
                PriceUtils.paymentRate(pago) == sourceRate),
        orElse: () => {},
      );

      final newSourceAmount = sourceAmount - amount;
      final bool removeSource = newSourceAmount <= 0.0001;

      if (removeSource) {
        await Supabase.instance.client
            .from('app_dat_pago_venta')
            .delete()
            .eq('id', sourcePago['id']);
      } else {
        // El equivalente se recalcula: antes solo se bajaba `monto` y el
        // equivalente quedaba con el valor viejo (el total de la operación).
        final double nuevoEquivOrigen =
            (PriceUtils.paymentCupEquivalent(sourcePago) - valorMovidoBase)
                .clamp(0, double.maxFinite)
                .toDouble();
        await Supabase.instance.client
            .from('app_dat_pago_venta')
            .update({
              'monto': newSourceAmount,
              'monto_cup_equivalente': nuevoEquivOrigen,
            })
            .eq('id', sourcePago['id']);
      }

      if (targetPago.isNotEmpty) {
        final double nuevoMontoDestino =
            PriceUtils.paymentAmount(targetPago) + amount;
        final double nuevoEquivDestino =
            PriceUtils.paymentCupEquivalent(targetPago) + valorMovidoBase;

        await Supabase.instance.client
            .from('app_dat_pago_venta')
            .update({
              'monto': nuevoMontoDestino,
              'monto_cup_equivalente': nuevoEquivDestino,
            })
            .eq('id', targetPago['id']);
      } else {
        final tipoPago = toPaymentMethodId == 1 ? 1 : 2;
        // `moneda` y `monto_cup_equivalente` se declaran EXPLÍCITAMENTE.
        // Antes se omitían: `moneda` tomaba el DEFAULT 'CUP' y el equivalente
        // quedaba NULL. Es el origen de 51 de los 666 equivalentes nulos que
        // hay en producción (filas con referencia 'Ajuste Inventtia Caja').
        //
        // El destino de un traspaso es CUP porque este flujo no maneja la
        // moneda por línea; cuando lo haga (Fase 3.2), se tomará de ahí.
        await Supabase.instance.client.from('app_dat_pago_venta').insert({
          'id_operacion_venta': operationId,
          'id_medio_pago': toPaymentMethodId,
          'monto': amount,
          'moneda': sourceCurrency,
          'tasa_cambio': sourceRate,
          if (sourceCurrency == 'USD') 'tasa_usd': sourceRate,
          'monto_cup_equivalente': valorMovidoBase,
          'tipo_pago': tipoPago,
          'referencia_pago':
              'Ajuste Inventtia Caja - ${DateTime.now().millisecondsSinceEpoch}',
          'creado_por': userId,
        });
      }

      return {
        'success': true,
        'sourceAmount': sourceAmount,
        'newSourceAmount': newSourceAmount.clamp(0, double.maxFinite),
        'movedAmount': amount,
      };
    } catch (e) {
      print('❌ Error ajustando desglose de pagos: $e');
      return {
        'success': false,
        'error': 'Error al ajustar el desglose: ${e.toString()}',
      };
    }
  }

  Future<Map<String, dynamic>> _moveSalePaymentAmountOffline({
    required String orderId,
    required int fromPaymentMethodId,
    required int toPaymentMethodId,
    required double amount,
    String? sourceCurrencyCode,
    double? sourceExchangeRate,
    required UserPreferencesService userPrefs,
  }) async {
    if (fromPaymentMethodId == toPaymentMethodId) {
      return {
        'success': false,
        'error': 'Selecciona un método de pago diferente para mover el monto.',
      };
    }
    if (amount <= 0) {
      return {
        'success': false,
        'error': 'El monto a mover debe ser mayor que 0.',
      };
    }

    final orderIndex = _orders.indexWhere((order) => order.id == orderId);
    if (orderIndex == -1) {
      return {'success': false, 'error': 'La orden no fue encontrada.'};
    }

    final payments =
        (_orders[orderIndex].pagos ?? const <dynamic>[])
            .whereType<Map>()
            .map((payment) => Map<String, dynamic>.from(payment))
            .toList();
    final sourceIndex = payments.indexWhere((payment) {
      final rawId = payment['medio_pago_id'] ?? payment['id_medio_pago'];
      return (rawId is num ? rawId.toInt() : int.tryParse('$rawId')) ==
          fromPaymentMethodId &&
          (sourceCurrencyCode == null || PriceUtils.paymentCurrency(payment) == sourceCurrencyCode) &&
          (sourceExchangeRate == null || PriceUtils.paymentRate(payment) == sourceExchangeRate);
    });
    if (sourceIndex == -1) {
      return {'success': false, 'error': 'El pago origen no fue encontrado.'};
    }

    final sourcePago = payments[sourceIndex];
    final sourceAmount = PriceUtils.paymentAmount(sourcePago);
    if (amount > sourceAmount) {
      return {
        'success': false,
        'error':
            'El monto a mover no puede ser mayor al saldo del método origen.',
      };
    }

    // `amount` viene en la moneda nativa del pago origen; el traspaso se hace
    // por su VALOR en moneda base para que siga siendo correcto aunque origen y
    // destino estén en divisas distintas.
    final double sourceRate =
        PriceUtils.paymentCurrency(sourcePago) == PriceUtils.baseCurrency
        ? 1.0
        : PriceUtils.paymentRate(sourcePago);
    if (!sourceRate.isFinite || sourceRate <= 0) {
      return {'success': false, 'error': 'El pago origen no tiene una tasa válida.'};
    }
    final sourceCurrency = PriceUtils.paymentCurrency(sourcePago);
    final double valorMovidoBase = amount * sourceRate;

    final newSourceAmount = sourceAmount - amount;
    if (newSourceAmount <= 0.0001) {
      payments.removeAt(sourceIndex);
    } else {
      payments[sourceIndex]['monto'] = newSourceAmount;
      payments[sourceIndex]['monto_cup_equivalente'] = newSourceAmount * sourceRate;
    }

    final targetIndex = payments.indexWhere((payment) {
      final rawId = payment['medio_pago_id'] ?? payment['id_medio_pago'];
      return (rawId is num ? rawId.toInt() : int.tryParse('$rawId')) ==
          toPaymentMethodId &&
          PriceUtils.paymentCurrency(payment) == sourceCurrency &&
          (sourceCurrency == PriceUtils.baseCurrency ||
              PriceUtils.paymentRate(payment) == sourceRate);
    });
    if (targetIndex != -1) {
      final targetPago = payments[targetIndex];
      final targetAmount = PriceUtils.paymentAmount(targetPago);
      payments[targetIndex]['monto'] = targetAmount + amount;
      payments[targetIndex]['monto_cup_equivalente'] =
          (targetAmount + amount) * sourceRate;
    } else {
      final methods = await userPrefs.getPaymentMethodsOffline();
      final target = methods.cast<Map<String, dynamic>?>().firstWhere(
        (method) => (method?['id'] as num?)?.toInt() == toPaymentMethodId,
        orElse: () => null,
      );
      // `moneda` explícita: sin ella el sincronizador tendría que adivinarlo y
      // una divisa nueva se leería como CUP.
      payments.add({
        'id_medio_pago': toPaymentMethodId,
        'denominacion': target?['denominacion'] ?? 'Método $toPaymentMethodId',
        'monto': amount,
        'moneda': sourceCurrency,
        'tasa_cambio': sourceRate,
        if (sourceCurrency == 'USD') 'tasa_usd': sourceRate,
        'monto_cup_equivalente': valorMovidoBase,
        'es_digital': target?['es_digital'] ?? false,
        'es_efectivo': target?['es_efectivo'] ?? false,
      });
    }

    final persisted = await userPrefs.updatePendingOrderPayments(
      orderId,
      payments,
    );
    if (!persisted) {
      return {
        'success': false,
        'error':
            'Solo se puede editar offline una orden creada en este dispositivo.',
      };
    }
    _orders[orderIndex] = _orders[orderIndex].copyWith(pagos: payments);
    return {
      'success': true,
      'sourceAmount': sourceAmount,
      'newSourceAmount': newSourceAmount.clamp(0, double.maxFinite),
      'movedAmount': amount,
    };
  }

  /// Deja en memoria el pago de la venta, incluidos los importes 0.
  void recordarPagos(Order order, List<Map<String, dynamic>> payments) {
    final index = _orders.indexWhere(
      (o) =>
          o.id == order.id ||
          (order.operationId != null && o.operationId == order.operationId),
    );
    if (index < 0) return;
    _orders[index] = _orders[index].copyWith(pagos: payments);
    if (_currentOrder?.id == order.id) _currentOrder = _orders[index];
    notifyListeners();
  }

  // Actualizar método de pago de un item
  void updateItemPaymentMethod(String itemId, PaymentMethod? paymentMethod) {
    if (_currentOrder == null) return;

    final itemIndex = _currentOrder!.items.indexWhere(
      (item) => item.id == itemId,
    );
    if (itemIndex != -1) {
      final actual = _currentOrder!.items[itemIndex];
      var seleccion = actual.seleccion;
      if (seleccion != null && paymentMethod != null) {
        seleccion = paymentMethod.esPagoPendiente
            ? seleccion.copyWith(tipoCobro: 'pendiente', limpiarMedio: true)
            : seleccion.copyWith(
                tipoCobro: 'medio_pago',
                idMedioPago: paymentMethod.id,
              );
      }
      _currentOrder!.items[itemIndex] = actual.copyWith(
        paymentMethod: paymentMethod,
        seleccion: seleccion,
      );

      // Recalcular total ya que el precio puede cambiar según el método de pago
      _updateOrderTotal(_currentOrder!);

      // Guardar automáticamente en persistencia
      _savePersistentPreorder();
      notifyListeners();
    }
  }

  // Remover item de la orden
  void removeItemFromCurrentOrder(String itemId) {
    if (_currentOrder == null) return;

    _currentOrder!.items.removeWhere((item) => item.id == itemId);
    _updateOrderTotal(_currentOrder!);

    // Guardar automáticamente en persistencia
    _savePersistentPreorder();
  }

  // Actualizar total de la orden
  void _updateOrderTotal(Order order) {
    final newTotal = order.items.fold(0.0, (sum, item) => sum + item.subtotal);
    _currentOrder = order.copyWith(total: newTotal);
  }

  // Finalizar orden actual
  void finalizeCurrentOrder({String? notas}) {
    if (_currentOrder == null || _currentOrder!.items.isEmpty) return;

    final finalizedOrder = _currentOrder!.copyWith(
      status: OrderStatus.enviada,
      notas: notas,
    );

    _orders.add(finalizedOrder);
    _currentOrder = null; // Limpiar orden actual

    // Limpiar persistencia cuando se finaliza la orden
    clearPersistentPreorder();
  }

  // Finalizar orden con detalles completos del checkout
  Future<Map<String, dynamic>> finalizeOrderWithDetails(
    Order order,
    Map<String, dynamic> orderData,
  ) async {
    if (order.items.isEmpty) {
      throw Exception('No hay productos en la orden');
    }

    try {
      // Registrar venta en Supabase usando fn_registrar_venta
      final result = await _registerSaleInSupabase(order, orderData);

      if (result['success'] == true) {
        final finalizedOrder = order.copyWith(
          status: OrderStatus.enviada,
          buyerName: orderData['buyerName'],
          buyerPhone: orderData['buyerPhone'],
          extraContacts: orderData['extraContacts'],
          paymentMethod: orderData['paymentMethod'],
          notas: orderData['notas'],
        );

        _orders.add(finalizedOrder);
        _currentOrder = null; // Limpiar orden actual

        // Limpiar persistencia cuando se finaliza la orden
        clearPersistentPreorder();

        // Puntos del programa de fidelidad. Este es el ÚNICO camino online (lo
        // comparten checkout y las dos preorden), así que el código se emite
        // aquí una sola vez. Un fallo de puntos nunca tumba la venta: el
        // servicio ya devuelve null en vez de lanzar.
        Map<String, dynamic>? puntos;
        final idOperacionPuntos = result['operationId'];
        if (idOperacionPuntos is int) {
          try {
            final servicio = PuntosLocalService.instance;
            final emitido = await servicio.emitir(
              clave: 'ORD-$idOperacionPuntos',
              puntos: await servicio.calcularPara(finalizedOrder),
              idOperacion: idOperacionPuntos,
            );
            if (emitido != null) {
              puntos = {
                'token': emitido.token,
                'puntos': emitido.puntos,
                'confirmado': emitido.confirmado,
              };
            }
          } catch (e) {
            print('⚠️ No se pudieron emitir los puntos de la venta: $e');
          }
        }

        // Flujo de mesa: si esta venta provino de una cuenta abierta de
        // mesa, marcarla como cerrada en BD (estado=2) y vincularla a la
        // operación recién creada. No es bloqueante: si falla solo logueamos.
        //
        // En venta de mostrador se salta: la cuenta que quedó activa en memoria
        // es de otra mesa y cerrarla aquí le borraría la nota al mesero.
        final cuentaService = MesaCuentaService();
        final idCuentaActiva =
            SalesModeService.mostradorActivo
                ? null
                : cuentaService.activeCuentaId;
        final opId = result['operationId'];
        if (idCuentaActiva != null && opId is int) {
          try {
            await cuentaService.marcarCerrada(
              idCuenta: idCuentaActiva,
              idOperacionVenta: opId,
            );
            print(
              '🍽️ Cuenta $idCuentaActiva cerrada y vinculada a operación $opId',
            );
          } catch (e) {
            print('⚠️ Error marcando cuenta cerrada (venta sí registrada): $e');
          }
          cuentaService.clearActive();
        }

        return {
          'success': true,
          'operationId': result['operationId'],
          'message': 'Orden registrada exitosamente',
          'puntos': puntos,
        };
      } else {
        return {
          'success': false,
          'error': result['error'] ?? 'Error desconocido al registrar la venta',
        };
      }
    } catch (e) {
      print('Error al finalizar orden: $e');
      return {
        'success': false,
        'error': 'Error al procesar la orden: ${e.toString()}',
      };
    }
  }

  // Cancelar orden actual
  void cancelCurrentOrder() {
    _currentOrder = null;
    notifyListeners();
    // En venta de mostrador el contexto de mesa no es nuestro: cancelar el
    // carrito local no debe borrarle al mesero la cuenta que tenía abierta.
    if (!SalesModeService.mostradorActivo) {
      // Limpiar también la mesa activa para no arrastrar contexto entre cuentas.
      clearActiveMesa();
      // Y la cuenta activa (si se canceló desde preorder/checkout cargado desde
      // una cuenta de mesa).
      MesaCuentaService().clearActive();
    }

    // Limpiar persistencia cuando se cancela la orden
    clearPersistentPreorder();
  }

  // ==================== MODO RESTAURANTE: CARGAR DESDE CUENTA ABIERTA ====================

  /// Hidrata `_currentOrder` con los items de una cuenta de mesa, para que el
  /// flujo de preorden/checkout estándar funcione tal cual.
  ///
  /// Se llama al pulsar "Cerrar Nota" en CuentaMesaScreen — la pantalla de
  /// preorden mostrará exactamente los productos que ya estaban en BD, y al
  /// finalizar el checkout `_registerSaleInSupabase` enviará `p_id_cuenta_abierta`
  /// para que la cuenta quede marcada como cerrada.
  Future<void> loadPreorderFromCuenta(MesaCuenta cuenta) async {
    final items = <OrderItem>[];

    for (final ci in cuenta.items) {
      // Reconstruimos un `Product` "ligero" con la info que tiene el item.
      // No tenemos todos los campos del Product original, pero los que sí son
      // suficientes para los cálculos del checkout (id, denominacion, precio,
      // es_elaborado, es_servicio).
      final product = Product(
        id: ci.idProducto,
        denominacion: ci.productoNombre ?? 'Producto ${ci.idProducto}',
        sku: ci.skuProducto,
        precio: ci.precioUnitario,
        cantidad: 0,
        esRefrigerado: false,
        esFragil: false,
        esPeligroso: false,
        esVendible: true,
        esComprable: false,
        esInventariable: !ci.productoEsServicio,
        esPorLotes: false,
        esElaborado: ci.productoEsElaborado,
        esServicio: ci.productoEsServicio,
        categoria: '',
      );

      ProductVariant? variante;
      if (ci.idVariante != null) {
        variante = ProductVariant(
          id: ci.idVariante!,
          nombre: ci.varianteNombre ?? 'Variante',
          precio: ci.precioUnitario,
          cantidad: 0,
        );
      }

      // Recomponer inventoryData con los ids relevantes (para que el flujo de
      // venta los reenvíe a fn_registrar_venta_mesa).
      final invData = <String, dynamic>{
        if (ci.inventoryData != null) ...ci.inventoryData!,
        if (ci.idUbicacion != null) 'id_ubicacion': ci.idUbicacion,
        if (ci.idPresentacion != null) 'id_presentacion': ci.idPresentacion,
        if (ci.idVariante != null) 'id_variante': ci.idVariante,
        if (ci.idOpcionVariante != null)
          'id_opcion_variante': ci.idOpcionVariante,
        if (ci.skuProducto != null) 'sku_producto': ci.skuProducto,
        if (ci.skuUbicacion != null) 'sku_ubicacion': ci.skuUbicacion,
        // El item ya descontó inventario al pedirse (fn_pedir_item_cuenta con
        // origen barra): al cobrar NO vuelve a descontarse. El chequeo de
        // stock de la preorden debe ignorar este item o contaría doble.
        'stock_movido': ci.stockMovido,
        // Marcador para que sepamos que esto vino de una cuenta abierta.
        'from_cuenta_item_id': ci.id,
      };

      items.add(
        OrderItem(
          id: 'CUENTAITEM-${ci.id}',
          producto: product,
          variante: variante,
          cantidad: ci.cantidad,
          precioUnitario: ci.precioUnitario,
          precioBase: ci.precioBase,
          ubicacionAlmacen: ci.ubicacionNombre ?? '',
          inventoryData: invData,
          promotionData: ci.promotionData,
          // FASE 4: la cuenta de mesa ya guardaba `id_presentacion` por línea.
          // El nombre y el factor no vienen de la RPC de la cuenta, así que
          // quedan null: la línea se muestra sin etiqueta de presentación en vez
          // de inventarse un factor 1 que daría equivalentes falsos.
          idPresentacion: ci.idPresentacion,
        ),
      );
    }

    _currentOrder = Order(
      id: 'CUENTA-${cuenta.id}',
      fechaCreacion: cuenta.createdAt,
      items: items,
      total: 0.0,
      status: OrderStatus.borrador,
      idMesa: cuenta.idMesa,
      mesaNumero: cuenta.mesaNumero,
    );
    _updateOrderTotal(_currentOrder!);

    // Mantener mesa + cuenta activas para que el checkout las propague.
    _activeMesaId = cuenta.idMesa;
    _activeMesaNumero = cuenta.mesaNumero;
    MesaCuentaService().setActive(
      idCuenta: cuenta.id,
      idMesa: cuenta.idMesa,
      mesaNumero: cuenta.mesaNumero,
      mesaZona: cuenta.mesaZona,
    );

    print(
      '🍽️ Preorden hidratada desde cuenta ${cuenta.id} con ${items.length} items',
    );
  }

  // Obtener orden por ID
  Order? getOrderById(String orderId) {
    try {
      return _orders.firstWhere((order) => order.id == orderId);
    } catch (e) {
      return null;
    }
  }

  // Actualizar ID de orden en el cache con el operationId de Supabase
  void updateOrderIdInCache(String oldId, String newId) {
    final idx = _orders.indexWhere((o) => o.id == oldId);
    if (idx != -1) {
      _orders[idx] = _orders[idx].copyWith(id: newId);
      print('✅ Order ID actualizado en cache: $oldId -> $newId');
    }
  }

  // Actualizar estado de una orden
  Future<Map<String, dynamic>> updateOrderStatus(
    String orderId,
    OrderStatus newStatus,
  ) async {
    try {
      final userPrefs = UserPreferencesService();
      final isOfflineModeEnabled = await userPrefs.isOfflineModeEnabled();
      final pendingOrders = await userPrefs.getPendingOrders();
      final isPendingUnsynced = pendingOrders.any((pendingOrder) {
        if (pendingOrder['synced'] == true) return false;
        final pendingId = pendingOrder['id']?.toString();
        final pendingOperationId = pendingOrder['id_operacion'];
        final pendingDisplay =
            pendingOperationId is num
                ? 'ORD-${pendingOperationId.toInt()}'
                : null;
        return pendingId == orderId || pendingDisplay == orderId;
      });

      if (isOfflineModeEnabled || isPendingUnsynced) {
        print(
          isPendingUnsynced
              ? '📝 Orden aún no sincronizada - cambio de estado en cola local'
              : '🔌 Modo offline - Actualizando estado de orden offline...',
        );
        return await _updateOrderStatusOffline(orderId, newStatus);
      }

      // Extraer el ID de operación del orderId (formato: ORD-{id_operacion})
      final operationId = int.tryParse(orderId.replaceFirst('ORD-', ''));
      if (operationId == null) {
        return {'success': false, 'error': 'ID de orden inválido: $orderId'};
      }

      // Actualizar estado en Supabase
      final supabaseResult = await updateOrderStatusInSupabase(
        operationId,
        newStatus,
      );

      if (supabaseResult['success'] == true) {
        // Actualizar estado local solo si Supabase fue exitoso
        final orderIndex = _orders.indexWhere((order) => order.id == orderId);
        if (orderIndex != -1) {
          final updatedOrder = _orders[orderIndex].copyWith(status: newStatus);
          print('updatedOrder: ${updatedOrder.status} $newStatus');
          _orders[orderIndex] = updatedOrder;
        }

        return {'success': true, 'message': 'Estado actualizado correctamente'};
      } else {
        return supabaseResult;
      }
    } catch (e) {
      print('Error en updateOrderStatus: $e');
      return {
        'success': false,
        'error': 'Error al actualizar estado: ${e.toString()}',
      };
    }
  }

  // Actualizar estado de orden en Supabase usando fn_registrar_cambio_estado_operacion
  Future<Map<String, dynamic>> updateOrderStatusInSupabase(
    int operationId,
    OrderStatus newStatus,
  ) async {
    try {
      final userPrefs = UserPreferencesService();
      final userData = await userPrefs.getUserData();
      final userId = userData['userId'];

      if (userId == null) {
        throw Exception('Usuario no encontrado en preferencias');
      }

      // Mapear OrderStatus a valores numéricos de Supabase
      final statusNumber = _mapOrderStatusToSupabaseNumber(newStatus);

      print('=== DEBUG CAMBIO ESTADO ORDEN ===');
      print('operationId: $operationId');
      print('newStatus: $newStatus');
      print('statusNumber: $statusNumber');
      print('userId: $userId');
      print('================================');

      final estadoUuid = _estadoUuidPorOperacion.putIfAbsent(
        '$operationId:$statusNumber',
        UuidGenerator.v4,
      );
      final paramsEstado = <String, dynamic>{
        'p_id_operacion': operationId,
        'p_nuevo_estado': statusNumber,
        'p_uuid_usuario': userId,
      };
      dynamic response;
      try {
        response = await RpcM01.call(
          'fn_registrar_cambio_estado_offline',
          params: {'p_client_uuid': estadoUuid, ...paramsEstado},
        );
      } catch (e) {
        if (!_isRpcUnavailable(e, 'fn_registrar_cambio_estado_offline')) {
          rethrow;
        }
        print(
          '⚠️ fn_registrar_cambio_estado_offline no disponible ($e). '
          'Fallback a fn_registrar_cambio_estado_operacion.',
        );
        response = await Supabase.instance.client.rpc(
          'fn_registrar_cambio_estado_operacion',
          params: paramsEstado,
        );
      }

      print('Respuesta cambio de estado: $response');
      if (response is Map && response['status']?.toString() == 'error') {
        return {
          'success': false,
          'error': response['message']?.toString() ?? 'El servidor rechazó el cambio',
        };
      }

      return {
        'success': true,
        'message': 'Estado actualizado en Supabase',
        'data': response,
        'client_uuid': estadoUuid,
      };
    } catch (e) {
      print('Error en updateOrderStatusInSupabase: $e');
      return {'success': false, 'error': e.toString()};
    }
  }

  // Mapear OrderStatus a valores numéricos de Supabase
  int _mapOrderStatusToSupabaseNumber(OrderStatus status) {
    switch (status) {
      case OrderStatus.enviada:
      case OrderStatus.procesando:
        return 1; // Pendiente
      case OrderStatus.pagoConfirmado:
      case OrderStatus.completada:
        return 2; // Completado
      case OrderStatus.devuelta:
        return 3; // Devuelta
      case OrderStatus.cancelada:
        return 4; // Cancelada
      default:
        return 1; // Por defecto pendiente
    }
  }

  // Limpiar todas las órdenes (para testing y logout)
  void clearAllOrders() {
    _orders.clear();
    _currentOrder = null;
    print('OrderService: Todas las órdenes han sido limpiadas');
  }

  // Obtener desglose de pagos de una venta específica
  Future<List<Map<String, dynamic>>> getSalePayments(int operationId) async {
    // En modo offline/full-offline la RPC get_sale_payments2 fallaría por DNS
    // tras el timeout: al abrir el detalle de una orden se congelaba la
    // pantalla. Devolvemos vacío y el caller conserva los pagos que ya tenga
    // la orden en cache.
    if (await UserPreferencesService().shouldUseLocalData()) {
      print('🔌 Modo offline - getSalePayments omite la RPC');
      return [];
    }
    try {
      print('=== DEBUG GET SALE PAYMENTS ===');
      print('operationId: $operationId');

      final response = await Supabase.instance.client.rpc(
        'get_sale_payments2',
        params: {'p_operacion_venta_id': operationId},
      );

      print('Respuesta get_sale_payments2: $response');

      if (response is List) {
        return PriceUtils.normalizePayments(response);
      } else {
        print('Respuesta no es una lista: ${response.runtimeType}');
        return [];
      }
    } catch (e) {
      print('Error en getSalePayments: $e');
      return [];
    }
  }

  /// `true` si la orden quedó (total o parcialmente) como cuenta por cobrar
  /// ("Pago Pendiente"). Para órdenes ya sincronizadas consulta
  /// `es_pagada` en el servidor; para órdenes locales/offline lo deduce del
  /// desglose de pagos guardado (id_medio_pago sentinel 998).
  ///
  /// En producto-v1 `es_pagada=false` no basta: una pendiente de cobro no es
  /// cartera. Hace falta la selección 998, el cliente CxC o el rótulo local.
  bool ordenEsCxcLocal(Order order) {
    final method = (order.paymentMethod ?? '').toLowerCase();
    if (method.contains('cuenta por cobrar') || method.contains('pendiente')) {
      return true;
    }
    if (order.items.any(
      (item) =>
          item.cantidad > 0 &&
          (item.seleccion?.tipoCobro == 'pendiente' ||
              (item.paymentMethod?.esPagoPendiente ?? false)),
    )) {
      return true;
    }
    final rawPayments = order.pagos;
    if (rawPayments == null) return false;
    return rawPayments.any((raw) {
      final pago = PriceUtils.asPaymentMap(raw);
      return pago != null && PriceUtils.paymentIsPending(pago);
    });
  }

  Future<bool> isVentaPendienteDePago(Order order) async {
    if (ordenEsCxcLocal(order)) return true;

    final esV1 = order.versionMonetaria == ProductCurrencySeleccion.version;
    final operationId = order.operationId;
    final userPrefs = UserPreferencesService();
    final useLocal = await userPrefs.shouldUseLocalData();

    if (operationId != null && !useLocal) {
      try {
        final response =
            await Supabase.instance.client
                .from('app_dat_operacion_venta')
                .select('es_pagada, id_cliente_cxc')
                .eq('id_operacion', operationId)
                .maybeSingle();
        if (response != null) {
          final clienteCxc = response['id_cliente_cxc'];
          if (clienteCxc != null && response['es_pagada'] != true) {
            return true;
          }
          // Legacy: una venta no cobrada sigue siendo cuenta por cobrar.
          // producto-v1 pendiente de cobro no entra por esta vía.
          if (!esV1 && response['es_pagada'] == false) return true;
          return false;
        }
      } catch (e) {
        print(
          '⚠️ Error verificando es_pagada de la operación $operationId: $e',
        );
      }
    }

    return false;
  }

  /// Tras aprobar la CxC la venta deja de bloquear el cierre. El cobro
  /// sigue en administración (`es_pagada=false`).
  Future<Map<String, dynamic>> completarOrdenCxcAprobada(int operationId) {
    return updateOrderStatus('ORD-$operationId', OrderStatus.completada);
  }

  /// La venta nueva sale antes del registro anterior. Sin version sigue igual.
  Future<Map<String, dynamic>?> _rutaProductoV1({
    required String orderId,
    required String? version,
    required Map<String, dynamic> orderData,
    required bool mesa,
    required List<Map<String, dynamic>?> selecciones,
  }) async {
    final politica = await PoliticaMonedaStore.leer();
    final origen = EnvioV1.origenDe(orderData, mesa: mesa);
    final completas = version != 'producto-v1' ||
        (selecciones.isNotEmpty && selecciones.every((s) => s != null));
    final decision = EnvioV1.decidir(
      version: version,
      modoActivo: politica.modoActivo,
      bloqueaOrdenNueva: politica.bloqueaOrdenNueva,
      tieneTasa: !completas
          ? true
          : VentaV1Lineas.todasConTasa(
              selecciones.whereType<Map<String, dynamic>>().toList(),
            ),
      lineasCompletas: completas,
      origen: origen,
    );
    if (decision.ruta == RutaEnvio.legacy) return null;
    if (decision.ruta != RutaEnvio.productoV1) {
      return {
        'success': false,
        'retenida': decision.ruta == RutaEnvio.retener,
        'error': decision.motivo,
      };
    }
    final prefs = UserPreferencesService();
    final idTienda = await prefs.getIdTienda();
    final idTpv = await prefs.getIdTpv();
    final idVendedor = await prefs.getIdSeller();
    if (idTienda == null || idTpv == null || idVendedor == null) {
      return {
        'success': false,
        'retenida': true,
        'error': 'Faltan tienda, TPV o vendedor. La orden se conserva.',
      };
    }
    return VentaV1Cliente.enviar(
      orderId: orderId,
      prefs: prefs,
      orderData: orderData,
      lineas: selecciones.whereType<Map<String, dynamic>>().toList(),
      idTienda: idTienda,
      idTpv: idTpv,
      idVendedor: idVendedor,
      origen: origen,
    );
  }

  // Registrar venta en Supabase usando fn_registrar_venta
  Future<Map<String, dynamic>> _registerSaleInSupabase(
    Order order,
    Map<String, dynamic> orderData,
  ) async {
    try {
      // First, validate that there's an open shift
      final turnoAbierto = await TurnoService.getTurnoAbierto();

      if (turnoAbierto == null) {
        return {
          'success': false,
          'error':
              'No se puede crear una operación sin un turno abierto. Debe abrir un turno primero.',
        };
      }

      // Una venta online se apoya en lo que ya tiene el servidor (turno,
      // stock, estados): lo registrado offline sube antes y, si algo no sube,
      // la venta no se hace.
      final faltan = await AutoSyncService().asegurarSubidaPendientes();
      if (!faltan.vacio) {
        return {
          'success': false,
          'error':
              'No se puede registrar la venta online: quedan ${faltan.describir()} '
              'sin sincronizar. Revisa la conexión y los datos pendientes en '
              'Ajustes > Almacenamiento.',
        };
      }

      final userPrefs = UserPreferencesService();
      final userData = await userPrefs.getUserData();

      // Obtener IDs por separado usando los nuevos métodos
      final idTienda =
          await userPrefs.getIdTienda(); // Desde app_dat_trabajadores
      final idTpv = await userPrefs.getIdTpv(); // Desde app_dat_vendedor
      final userId = userData['userId'];

      print('=== DEBUG PARAMETROS SUPABASE (IDs SEPARADOS) ===');
      print('userData completo: $userData');
      print('idTienda (app_dat_trabajadores): $idTienda');
      print('idTpv (app_dat_vendedor): $idTpv');
      print('userId: $userId');
      print('Turno abierto ID: ${turnoAbierto['id']}');
      print('================================================');

      if (idTpv == null || idTienda == null || userId == null) {
        throw Exception(
          'Datos de usuario incompletos - idTpv: $idTpv, idTienda: $idTienda, userId: $userId',
        );
      }

      final ordenV1 = ContratoVentaOperacion.sincronizarMedios(order);
      final rutaV1 = await _rutaProductoV1(
        orderId: ordenV1.id,
        version: ordenV1.versionMonetaria,
        orderData: orderData,
        mesa: ordenV1.idMesa != null,
        selecciones: [
          for (final item in ordenV1.items) item.seleccion?.toJson(),
        ],
      );
      if (rutaV1 != null) return rutaV1;

      // Preparar productos para fn_registrar_venta
      final productos = <Map<String, dynamic>>[];

      // F7: la línea clásica también guarda de dónde salió el precio. Antes solo
      // lo hacía producto-v1 y los reportes no distinguían una venta de lista.
      // Se lee una vez la caché del TPV (no por línea).
      PriceListCache? cacheListaVenta;
      try {
        cacheListaVenta = await PriceListCacheService().leer();
      } catch (e) {
        debugPrint('⚠️ Venta: sin caché de lista de precios: $e');
      }

      for (final item in order.items) {
        final inventoryData = item.inventoryData ?? {};
        final decompositionData =
            inventoryData['decomposition_data'] as Map<String, dynamic>?;

        print('ID del producto: ${item.producto.id}');
        print('ID de la variante (si aplica): ${inventoryData['id_variante']}');
        print('ID de la ubicación: ${inventoryData['id_ubicacion']}');
        print('Cantidad a descontar: ${item.cantidad}');

        // Use the correct price based on payment method
        double correctPrice = item.displayPrice;

        print('🏷️ Item: ${item.nombre}');
        print(
          '💰 Payment Method: ${item.paymentMethod?.displayName ?? 'None'} (ID: ${item.paymentMethod?.id})',
        );
        print('💵 Precio Base: ${item.precioBase}');
        print('💸 Precio Unitario (con descuento): ${item.precioUnitario}');
        print('✅ Precio Final Enviado: $correctPrice');

        // Add the main product (for sales record)
        final mainProduct = {
          'id_producto': item.producto.id,
          'id_variante': inventoryData['id_variante'],
          'id_opcion_variante': inventoryData['id_opcion_variante'],
          'id_ubicacion': inventoryData['id_ubicacion'],
          'id_presentacion': inventoryData['id_presentacion'],
          'cantidad': item.cantidad,
          'precio_unitario': correctPrice,
          'sku_producto':
              inventoryData['sku_producto'] ?? item.producto.id.toString(),
          'sku_ubicacion': inventoryData['sku_ubicacion'],
          // Snapshot para los reportes (F7) y para reconstruir la línea: origen,
          // lista, tasa y método con los que se cobró.
          'snapshot_precio': () {
            final enLista =
                (cacheListaVenta?.tieneListaActiva ?? false)
                    ? cacheListaVenta!.itemDe(item.producto.id)
                    : null;
            final origen =
                item.producto.origenPrecio ??
                (enLista != null ? 'lista' : 'general');
            return <String, dynamic>{
              'origen_precio': origen,
              'id_lista': item.producto.idLista ?? cacheListaVenta?.idLista,
              'tasa_lista': item.producto.tasaLista ?? cacheListaVenta?.tasa,
              'metodo_redondeo':
                  item.producto.metodoRedondeoLista ??
                  cacheListaVenta?.metodoRedondeo,
              'precio_lista_cup': enLista?.cup,
              'precio_base': item.precioBase,
              'precio_cobrado': correctPrice,
            };
          }(),
          'es_producto_venta': true, // Mark as sales product
        };

        productos.add(mainProduct);

        // If this is an elaborated product, add its ingredients for inventory deduction
        // if (decompositionData != null && decompositionData['es_elaborado'] == true) {
        //   print('🍽️ Producto elaborado detectado: ${item.nombre}');

        //   final ingredientes = decompositionData['ingredientes_descompuestos'] as List<dynamic>? ?? [];
        //   print('📦 Agregando ${ingredientes.length} ingredientes para rebaja de inventario');

        //   for (final ingrediente in ingredientes) {
        //     final ingredientProduct = {
        //       'id_producto': ingrediente['id_producto'],
        //       'id_variante': null, // Ingredients typically don't have variants
        //       'id_opcion_variante': null,
        //       'id_ubicacion': inventoryData['id_ubicacion'], // Use same location as main product
        //       'id_presentacion': null, // Will be handled by base presentation logic
        //       'cantidad': ingrediente['cantidad'],
        //       'precio_unitario': 0.0, // Ingredients don't have individual prices
        //       'sku_producto': ingrediente['id_producto'].toString(),
        //       'sku_ubicacion': inventoryData['sku_ubicacion'],
        //       'es_ingrediente_elaborado': true, // Mark as ingredient for inventory
        //       'producto_elaborado_id': item.producto.id, // Reference to parent product
        //     };

        //     productos.add(ingredientProduct);
        //     print('📦 Ingrediente agregado: ID=${ingrediente['id_producto']}, Cantidad=${ingrediente['cantidad']}');
        //   }
        // }
      }

      // Preparar parámetros base. Si la orden está asociada a una mesa,
      // usamos `fn_registrar_venta_mesa` (que acepta p_id_mesa); si no,
      // mantenemos el flujo original con `fn_registrar_venta`.
      final int? idMesa =
          (orderData['idMesa'] is num)
              ? (orderData['idMesa'] as num).toInt()
              : null;
      final bool useMesaRpc = idMesa != null;

      // En `fn_registrar_venta_mesa` el `id_variante` que viaja desde la app
      // suele ser basura (los items de mesa cargan ProductVariant con IDs
      // secuenciales `i+1`, no IDs reales de DB). El inventario real tiene
      // `id_variante=null`, por lo que enviar el valor sintético hace que la
      // RPC falle al ubicar el lote. Forzamos null para todos los productos
      // antes de invocar la RPC de mesa.
      if (useMesaRpc) {
        for (final p in productos) {
          p['id_variante'] = null;
        }
      }

      // Denominación: en mesa la armamos como "Mesa X - Zona Y" para que la
      // operación de venta sea identificable en reportes. Si no tenemos zona,
      // sólo "Mesa X". Para ventas normales mantenemos el patrón anterior.
      String denominacion;
      if (useMesaRpc) {
        final cuentaSvc = MesaCuentaService();
        final numero =
            order.mesaNumero ??
            cuentaSvc.activeMesaNumero ??
            _activeMesaNumero ??
            idMesa.toString();
        final zona = cuentaSvc.activeMesaZona;
        denominacion =
            (zona != null && zona.trim().isNotEmpty)
                ? 'Mesa $numero - Zona $zona'
                : 'Mesa $numero';
      } else {
        denominacion = 'Venta Inventtia Caja - ${order.id}';
      }

      final rpcParams = <String, dynamic>{
        'p_codigo_promocion': orderData['promoCode'],
        'p_denominacion': denominacion,
        'p_estado_inicial': 1,
        'p_id_tpv': idTpv,
        'p_observaciones':
            orderData['notas'] ?? 'Venta realizada desde app móvil',
        'p_productos': productos,
        'p_uuid': userId,
        'p_id_cliente': orderData['idCliente'],
        if (useMesaRpc) 'p_id_mesa': idMesa,
      };

      // La venta online usa la cadena `_v3`. Si no está, no se llama
      // `fn_registrar_venta`: esa función consume ingredientes mal.
      final rpcNameV3 =
          useMesaRpc ? 'fn_registrar_venta_mesa_v3' : 'fn_registrar_venta_v3';
      final rpcName = rpcNameV3;

      print('=== PARAMETROS RPC $rpcNameV3 ===');
      print('p_codigo_promocion: ${rpcParams['p_codigo_promocion']}');
      print('p_denominacion: ${rpcParams['p_denominacion']}');
      print('p_estado_inicial: ${rpcParams['p_estado_inicial']}');
      print('p_id_tpv: ${rpcParams['p_id_tpv']}');
      print('p_observaciones: ${rpcParams['p_observaciones']}');
      print('p_uuid: ${rpcParams['p_uuid']}');
      print('p_productos (${productos.length} items): $productos');
      print('p_id_cliente: ${rpcParams['p_id_cliente']}');
      if (useMesaRpc) print('p_id_mesa: ${rpcParams['p_id_mesa']}');
      print('========================================');

      dynamic response;
      try {
        response = await Supabase.instance.client.rpc(
          rpcNameV3,
          params: rpcParams,
        );
      } catch (e) {
        if (!_isRpcUnavailable(e, rpcNameV3)) rethrow;
        debugPrint(
          '⚠️ $rpcNameV3 no disponible ($e). '
          'No se registra con la función sin clave.',
        );
        return {
          'success': false,
          'error': '$rpcNameV3 no está disponible. La venta no se registró.',
        };
      }
      debugPrint('✅ RPC de venta usada: $rpcName');

      print('Respuesta $rpcName: $response');

      if (response != null && response['status'] == 'success') {
        // After successful order creation, register payments
        final operationId = response['id_operacion'] as int?;
        if (operationId == null) {
          return {
            'success': false,
            'error': 'No se recibió ID de operación válido del servidor',
          };
        }
        final fotoOperacionUrl = orderData['fotoOperacionUrl'] as String?;
        if (fotoOperacionUrl != null && fotoOperacionUrl.isNotEmpty) {
          try {
            await Supabase.instance.client.rpc(
              'fn_m01_adjuntar_foto_operacion',
              params: {
                'p_client_uuid': UuidGenerator.v4(),
                'p_id_operacion': operationId,
                'p_url': fotoOperacionUrl,
              },
            );
          } catch (e) {
            if (!_isRpcUnavailable(e, 'fn_m01_adjuntar_foto_operacion')) {
              rethrow;
            }
            await Supabase.instance.client
                .from('app_dat_operacion_venta')
                .update({'foto_operacion_url': fotoOperacionUrl})
                .eq('id_operacion', operationId);
          }
        }

        final hayCxc = order.items.any(
          (item) => item.paymentMethod?.esPagoPendiente ?? false,
        );
        if (hayCxc) {
          try {
            await Supabase.instance.client.rpc(
              'fn_m01_marcar_venta_cxc',
              params: {
                'p_client_uuid': UuidGenerator.v4(),
                'p_id_operacion': operationId,
                'p_id_cliente_cxc': null,
              },
            );
          } catch (e) {
            if (!_isRpcUnavailable(e, 'fn_m01_marcar_venta_cxc')) rethrow;
            await Supabase.instance.client
                .from('app_dat_operacion_venta')
                .update({'es_pagada': false})
                .eq('id_operacion', operationId);
          }
        }

        final paymentResult = await _registerPaymentsInSupabase(
          order,
          operationId,
        );

        if (paymentResult['success'] == true) {
          return {
            'success': true,
            'operationId': operationId,
            'data': response,
            'paymentData': paymentResult['data'],
          };
        } else {
          // Order was created but payment registration failed
          print(
            'Warning: Order created but payment registration failed: ${paymentResult['error']}',
          );
          return {
            'success': true,
            'operationId': operationId,
            'data': response,
            'paymentWarning':
                'Orden creada pero falló el registro de pagos: ${paymentResult['error']}',
          };
        }
      } else {
        // 55P03 = lock_timeout: otra caja está vendiendo el mismo producto en
        // la misma ubicación. La venta se revirtió completa; se puede reintentar.
        final isLockTimeout = response?['sqlstate'] == '55P03';
        return {
          'success': false,
          'error': isLockTimeout
              ? 'Otra caja está registrando una venta del mismo producto. '
                  'Intenta de nuevo en unos segundos.'
              : response?['message'] ?? 'Error en el registro de venta',
        };
      }
    } catch (e) {
      print('Error en _registerSaleInSupabase: $e');
      return {'success': false, 'error': e.toString()};
    }
  }

  // Registrar pagos en Supabase usando fn_registrar_pago_venta
  Future<Map<String, dynamic>> _registerPaymentsInSupabase(
    Order order,
    int operationId,
  ) async {
    try {
      print('=== DEBUG REGISTRO DE PAGOS ===');
      print('operationId: $operationId');
      print('order.items.length: ${order.items.length}');
      // Agrupar por (método, MONEDA).
      //
      // Un mismo método puede cobrarse en varias monedas en la misma venta
      // (decisión D1), así que la clave NO puede ser solo el id del método:
      // con `Map<int, double>` la segunda moneda PISABA a la primera y solo se
      // registraba una línea.
      final lineas = <String, Map<String, dynamic>>{};
      final paymentTypeByMethod = <int, int>{};

      void agregarLinea({
        required int methodId,
        required String moneda,
        required double monto,
        required int tipoPago,
        double? tasa,
      }) {
        if (monto <= 0) return;
        final key = '$methodId|$moneda';
        final existente = lineas[key];
        if (existente == null) {
          lineas[key] = {
            'id_medio_pago': methodId,
            'monto': monto,
            'tipo_pago': tipoPago,
            'moneda': moneda,
            'tasa_cambio': (tasa != null && tasa > 0) ? tasa : null,
          };
        } else {
          existente['monto'] = (existente['monto'] as double) + monto;
        }
        paymentTypeByMethod[methodId] = tipoPago;
      }

      for (final rawPayment in order.pagos ?? const <dynamic>[]) {
        if (rawPayment is! Map) continue;
        final payment = Map<String, dynamic>.from(rawPayment);
        final methodId = (payment['id_medio_pago'] as num?)?.toInt();
        if (methodId == null || methodId == PaymentMethod.pagoPendienteId) {
          continue;
        }
        final amount = PriceUtils.paymentAmount(payment);
        if (amount <= 0) continue;

        final tipoPago =
            (payment['tipo_pago'] as num?)?.toInt() ?? (methodId == 1 ? 1 : 2);

        agregarLinea(
          methodId: methodId,
          moneda: PriceUtils.paymentCurrency(payment),
          monto: amount,
          tipoPago: tipoPago,
          tasa: PriceUtils.paymentRate(payment),
        );
      }

      for (final item in lineas.isEmpty ? order.items : <OrderItem>[]) {
        if (item.paymentMethod != null) {
          // "Pago Pendiente" (cuenta por cobrar, solo en órdenes legacy):
          // no genera fila en app_dat_pago_venta.
          if (item.paymentMethod!.esPagoPendiente) {
            print(
              'Item: ${item.nombre} -> Pago Pendiente (CxC), no se registra como pago',
            );
            continue;
          }

          // Todos los métodos existen en app_nom_medio_pago (incluido 999
          // "Pago Regular Efectivo"); se envía el id real.
          // tipo_pago: 1 = efectivo oferta (id 1), 2 = resto.
          final actualMethodId = item.paymentMethod!.id;
          final tipoPago = actualMethodId == 1 ? 1 : 2;

          print('Item: ${item.nombre}');
          print(
            'Payment Method: ${item.paymentMethod!.denominacion} (ID: $actualMethodId, Tipo Pago: $tipoPago)',
          );
          print('Item Total: \$${item.subtotal.toStringAsFixed(2)}');

          // Los precios de catálogo están en CUP: la línea derivada de ítems es
          // CUP por definición.
          agregarLinea(
            methodId: actualMethodId,
            moneda: PriceUtils.baseCurrency,
            monto: item.subtotal,
            tipoPago: tipoPago,
          );
        } else {
          print('Warning: Item ${item.nombre} has no payment method assigned');
        }
      }

      print('Líneas de pago: $lineas');
      print('Payment types by method: $paymentTypeByMethod');

      final hayItemsPagoPendiente = order.items.any(
        (item) => item.paymentMethod?.esPagoPendiente ?? false,
      );

      if (lineas.isEmpty) {
        final hayItemsConMonto = order.items.any((item) => item.subtotal > 0);
        if (hayItemsPagoPendiente || !hayItemsConMonto) {
          // Toda la venta quedó como pago pendiente (CxC) o todos los
          // productos tienen precio 0 (orden con total 0): no hay pagos
          // que registrar, es un resultado válido (no un error).
          return {'success': true, 'data': true, 'paymentsRegistered': 0};
        }
        return {
          'success': false,
          'error':
              'No se encontraron métodos de pago asignados a los productos',
        };
      }

      // Preparar array de pagos para la función RPC.
      final pagos = <Map<String, dynamic>>[];
      final referenciaPago =
          'Pago Inventtia Caja - ${DateTime.now().millisecondsSinceEpoch}';

      for (final linea in lineas.values) {
        final moneda = linea['moneda'].toString().toUpperCase();
        final tasa = (linea['tasa_cambio'] as num?)?.toDouble();

        pagos.add({
          'id_medio_pago': linea['id_medio_pago'],
          'monto': linea['monto'],
          'tipo_pago': linea['tipo_pago'],
          'moneda': moneda,
          // `tasa_cambio` es la columna genérica (sirve para cualquier divisa).
          'tasa_cambio': tasa,
          // `tasa_usd` se mantiene para las RPC antiguas, que solo la entienden.
          'tasa_usd': moneda == 'USD' ? tasa : null,
          'referencia_pago': referenciaPago,
        });
      }

      print('Pagos array: $pagos');

      // La venta ya está creada, pero el registro de pagos es una segunda
      // llamada NO atómica. Un fallo transitorio (red/timeout) dejaba la venta
      // sin fila en app_dat_pago_venta ("en ocasiones no registra el pago").
      // Estrategia: reintentar con guarda idempotente + verificación final.
      //  - Antes de cada intento se comprueba si ya existen pagos para la
      //    operación; si existen, se considera hecho (evita duplicar cuando un
      //    intento previo sí insertó pero se perdió la respuesta).
      //  - fn_registrar_venta ya inserta el pago cuando el total es 0, así que
      //    la guarda también cubre ese caso sin duplicar.
      const maxAttempts = 3;
      Object? lastError;

      for (var attempt = 1; attempt <= maxAttempts; attempt++) {
        if (await _pagosCoincidenConEsperado(operationId, pagos)) {
          print(
            '♻️ Pagos ya registrados para operación $operationId (idempotente, intento $attempt)',
          );
          return {
            'success': true,
            'data': true,
            'paymentsRegistered': pagos.length,
          };
        }

        try {
          // Cadena de RPC: _v3 y, si PostgREST confirma que no existe, _v2.
          // No se llama fn_registrar_pago_venta: no tiene clave de idempotencia.
          //
          // IMPORTANTE: si alguna línea NO está en CUP/USD, NO se cae a `_v2`
          // ni a `_v1`. Esas funciones solo entienden CUP/USD y, hasta la Fase
          // 3.1c, coaccionaban cualquier otra divisa a CUP en silencio. Mejor
          // fallar con un mensaje claro que guardar una fila corrupta.
          final monedasNoSoportadas = pagos
              .map((p) => p['moneda'].toString().toUpperCase())
              .where((m) => m != 'CUP' && m != 'USD')
              .toSet();

          dynamic response;
          try {
            response = await Supabase.instance.client.rpc(
              'fn_registrar_pago_venta_v3',
              params: {'p_id_operacion_venta': operationId, 'p_pagos': pagos},
            );
          } catch (e) {
            if (!_isRpcUnavailable(e, 'fn_registrar_pago_venta_v3')) rethrow;

            if (monedasNoSoportadas.isNotEmpty) {
              return {
                'success': false,
                'error':
                    'El servidor no soporta cobros en '
                    '${monedasNoSoportadas.join(", ")}: falta desplegar '
                    'fn_registrar_pago_venta_v3. No se registró el pago para '
                    'no guardar una moneda incorrecta.',
              };
            }

            try {
              response = await Supabase.instance.client.rpc(
                'fn_registrar_pago_venta_v2',
                params: {'p_id_operacion_venta': operationId, 'p_pagos': pagos},
              );
            } catch (e2) {
              if (!_isRpcUnavailable(e2, 'fn_registrar_pago_venta_v2')) {
                rethrow;
              }
              throw Exception(
                'fn_registrar_pago_venta_v2 no está disponible. '
                'No se registra el cobro sin clave de idempotencia.',
              );
            }
          }

          print('Respuesta registro pagos (intento $attempt): $response');

          if (response == true) {
            return {
              'success': true,
              'data': response,
              'paymentsRegistered': pagos.length,
            };
          }
          lastError = 'La función fn_registrar_pago_venta retornó: $response';
        } catch (e) {
          lastError = e;
          print('⚠️ Intento $attempt de registro de pagos falló: $e');
        }

        if (attempt < maxAttempts) {
          await Future.delayed(Duration(milliseconds: 400 * attempt));
        }
      }

      // Verificación final: quizá el último intento sí insertó pero la
      // respuesta no llegó (error de red al confirmar).
      if (await _pagosCoincidenConEsperado(operationId, pagos)) {
        print(
          '✅ Verificación final: pagos presentes para operación $operationId',
        );
        return {
          'success': true,
          'data': true,
          'paymentsRegistered': pagos.length,
        };
      }

      return {
        'success': false,
        'error':
            'Error al registrar pagos tras $maxAttempts intentos: $lastError',
      };
    } catch (e) {
      print('Error en _registerPaymentsInSupabase: $e');
      return {
        'success': false,
        'error': 'Error al registrar pagos: ${e.toString()}',
      };
    }
  }

  /// Detecta el error de PostgREST cuando una función RPC no existe en la
  /// base (PGRST202 / "could not find the function"), para poder caer a la
  /// versión anterior sin tratarlo como fallo de negocio.
  bool _isRpcUnavailable(Object error, String functionName) {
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

  /// Verifica si los pagos esperados ya están registrados exactamente en
  /// `app_dat_pago_venta` para una operación. Usado como guarda idempotente
  /// para no duplicar pagos al reintentar.
  ///
  /// Compara por (id_medio_pago, moneda) y suma de montos. Si hay un pago
  /// parcial o un desglose distinto, devuelve false para permitir la
  /// reparación (el RPC correspondiente debe ser idempotente).
  Future<bool> _pagosCoincidenConEsperado(
    int operationId,
    List<Map<String, dynamic>> expectedPagos,
  ) async {
    try {
      final existingResponse = await Supabase.instance.client
          .from('app_dat_pago_venta')
          .select('id_medio_pago, moneda, monto')
          .eq('id_operacion_venta', operationId);

      if (existingResponse.isEmpty) {
        return false;
      }

      final existing = <String, double>{};
      for (final raw in existingResponse) {
        final p = Map<String, dynamic>.from(raw);
        final id = (p['id_medio_pago'] as num?)?.toInt();
        if (id == null) continue;
        // Código REAL de la moneda. Antes se colapsaba a CUP/USD, así que un
        // pago en EUR se agrupaba como CUP: nunca coincidía con lo esperado y
        // la venta se reintentaba en cada sincronización.
        final key = '$id|${PriceUtils.paymentCurrency(p)}';
        existing[key] =
            (existing[key] ?? 0.0) + PriceUtils.paymentAmount(p);
      }

      final expected = <String, double>{};
      for (final raw in expectedPagos) {
        final p = Map<String, dynamic>.from(raw);
        final id = (p['id_medio_pago'] as num?)?.toInt();
        if (id == null) continue;
        final key = '$id|${PriceUtils.paymentCurrency(p)}';
        expected[key] =
            (expected[key] ?? 0.0) + PriceUtils.paymentAmount(p);
      }

      if (existing.length != expected.length) return false;

      const tolerance = 0.0001;
      for (final entry in expected.entries) {
        final actual = existing[entry.key];
        if (actual == null) return false;
        if ((actual - entry.value).abs() > tolerance) return false;
      }

      return true;
    } catch (e) {
      // Ante un error de verificación, asumimos que NO coinciden para permitir
      // el intento de registro (mejor reintentar que dejar la venta sin pago).
      print('⚠️ No se pudo verificar pagos existentes de op $operationId: $e');
      return false;
    }
  }

  // Listar órdenes desde Supabase (solo del turno abierto del vendedor).
  Future<void> listOrdersFromSupabase() async {
    try {
      final turnoAbierto = await TurnoService.getTurnoAbierto();
      if (turnoAbierto == null) {
        print('📭 Sin turno abierto — no se listan órdenes del vendedor');
        _orders.clear();
        return;
      }

      final userPrefs = UserPreferencesService();
      final userData = await userPrefs.getUserData();

      // Obtener IDs necesarios
      final idTienda = await userPrefs.getIdTienda();
      final idTpv = await userPrefs.getIdTpv();
      final userId = userData['userId'];

      final fechaApertura = _parseOrderDateTime(turnoAbierto['fecha_apertura']);
      final fechaDesdeParam =
          fechaApertura != null ? _toDateParam(fechaApertura) : null;

      print('=== DEBUG PARAMETROS LISTAR ORDENES ===');
      print('idTienda: $idTienda');
      print('idTpv: $idTpv');
      print('userId: $userId');
      print('turno abierto: ${turnoAbierto['id']}');
      print('fecha_apertura: $fechaApertura');
      print('======================================');

      // Preparar parámetros: acotar por día de apertura; filtro fino por hora abajo.
      final rpcParams = {
        'con_inventario_param':
            true, // ✅ Activar para obtener datos de inventario
        'fecha_desde_param': fechaDesdeParam,
        'fecha_hasta_param': null,
        'id_estado_param': null, // Todos los estados
        'id_tienda_param': idTienda,
        'id_tipo_operacion_param': null, // Todas las operaciones
        'id_tpv_param': idTpv,
        'id_usuario_param': userId,
        'limite_param': null, // 0 para traer todas
        'pagina_param': null,
        'solo_pendientes_param': false,
      };

      print('=== PARAMETROS RPC listar_ordenes ===');
      print('con_inventario_param: ${rpcParams['con_inventario_param']}');
      print('fecha_desde_param: ${rpcParams['fecha_desde_param']}');
      print('fecha_hasta_param: ${rpcParams['fecha_hasta_param']}');
      print('id_estado_param: ${rpcParams['id_estado_param']}');
      print('id_tienda_param: ${rpcParams['id_tienda_param']}');
      print('id_tipo_operacion_param: ${rpcParams['id_tipo_operacion_param']}');
      print('id_tpv_param: ${rpcParams['id_tpv_param']}');
      print('id_usuario_param: ${rpcParams['id_usuario_param']}');
      print('limite_param: ${rpcParams['limite_param']}');
      print('pagina_param: ${rpcParams['pagina_param']}');
      print('solo_pendientes_param: ${rpcParams['solo_pendientes_param']}');
      print('==========================================');

      // Llamar a listar_ordenes
      final response = await RpcM01.call(
        'fn_listar_ordenes',
        params: rpcParams,
      );

      print('=== RESPUESTA listar_ordenes ===');
      print('Tipo de respuesta: ${response.runtimeType}');
      print(
        'Cantidad de órdenes: ${response is List ? response.length : 'No es lista'}',
      );
      print('===============================');

      if (response is List && response.isNotEmpty) {
        final filtered = _filterRawOrdersToOpenTurno(
          List<dynamic>.from(response),
          turnoAbierto,
        );
        print(
          '📅 Órdenes del turno abierto: ${filtered.length}/${response.length}',
        );
        _transformSupabaseToOrders(
          filtered,
          await UserPreferencesService().mapaPagosVenta(),
        );
      } else {
        _orders.clear();
      }
    } catch (e, stackTrace) {
      print('Error en listOrdersFromSupabase: $e');
      print('Stack trace: $stackTrace');
      rethrow;
    }
  }

  String? _toDateParam(DateTime dt) {
    final local = dt.toLocal();
    final y = local.year.toString().padLeft(4, '0');
    final m = local.month.toString().padLeft(2, '0');
    final d = local.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  DateTime? _parseOrderDateTime(dynamic raw) {
    if (raw == null) return null;
    if (raw is DateTime) return raw.toUtc();
    return DateTime.tryParse(raw.toString())?.toUtc();
  }

  /// Filtra filas crudas de listar_ordenes / cache al turno abierto.
  List<dynamic> _filterRawOrdersToOpenTurno(
    List<dynamic> orders,
    Map<String, dynamic> turnoAbierto,
  ) {
    final from = _parseOrderDateTime(turnoAbierto['fecha_apertura']);
    final openLocalId =
        turnoAbierto['local_id']?.toString() ??
        turnoAbierto['local_turno_id']?.toString();
    final openServerId = () {
      final raw = turnoAbierto['server_id_turno'] ?? turnoAbierto['id'];
      if (raw is int) return raw;
      if (raw is num) return raw.toInt();
      return int.tryParse('$raw');
    }();

    return orders.where((raw) {
      if (raw is! Map) return false;
      final row = Map<String, dynamic>.from(raw);

      final lid = row['local_turno_id']?.toString();
      if (lid != null &&
          lid.isNotEmpty &&
          openLocalId != null &&
          openLocalId.isNotEmpty) {
        return lid == openLocalId;
      }

      final rowTurno = row['id_turno'];
      final rowTurnoId =
          rowTurno is int
              ? rowTurno
              : (rowTurno is num
                  ? rowTurno.toInt()
                  : int.tryParse('$rowTurno'));
      if (rowTurnoId != null && openServerId != null) {
        // Si el id parece UUID local (no int server), no comparar aquí.
        if (rowTurno is! String || int.tryParse(rowTurno) != null) {
          return rowTurnoId == openServerId;
        }
      }

      if (from == null) return false;
      final fo = _parseOrderDateTime(
        row['fecha_operacion'] ??
            row['fecha_creacion'] ??
            row['created_at'] ??
            row['created_offline_at'] ??
            row['fecha'],
      );
      if (fo == null) return false;
      return !fo.isBefore(from);
    }).toList();
  }

  /// Carga las órdenes del turno abierto combinando TODAS las fuentes
  /// disponibles: cache offline (órdenes ya vistas, sincronizadas o no),
  /// pendientes de sincronización aún no confirmadas por el servidor y,
  /// si hay conectividad real, datos frescos del servidor.
  ///
  /// Esto evita que al pasar a modo offline habiendo ya ventas hechas en
  /// línea (antes de perder conexión), esas órdenes "desaparezcan" de los
  /// totales sólo por no estar en la última foto de cache. La sincronización
  /// real de pendientes hacia el servidor la sigue manejando por separado
  /// `auto_sync_service`; este método sólo lee/combina para totales y no
  /// dispara ningún push.
  Future<void> loadOrdersForOpenTurnoUnified() async {
    final turnoAbierto = await TurnoService.getTurnoAbierto();
    _orders.clear();
    if (turnoAbierto == null) {
      print('📭 Sin turno abierto — no se listan órdenes del vendedor');
      return;
    }

    final userPrefs = UserPreferencesService();

    // En modo offline/full-offline no consultar el servidor aunque haya Wi-Fi:
    // pisaría cambios locales (completar/cancelar una orden creada online).
    final useLocalOnly = await userPrefs.shouldUseLocalData();

    // 1) Base: cache offline (última foto conocida, incluye ya sincronizadas).
    final offlineData = await userPrefs.getOfflineData();
    if (offlineData != null && offlineData['orders'] != null) {
      final ordersData = List<dynamic>.from(offlineData['orders'] as List);
      final filtered = _filterRawOrdersToOpenTurno(ordersData, turnoAbierto);
      if (filtered.isNotEmpty) {
        _transformSupabaseToOrders(
          filtered,
          await UserPreferencesService().mapaPagosVenta(),
        );
      }
    }
    final cachedOrders = List<Order>.from(_orders);

    // 2) Pendientes de sincronización (aún no confirmadas por el servidor).
    _orders.clear();
    final pending = await userPrefs.getSellerVisiblePendingOrders();
    if (pending.isNotEmpty) {
      addPendingOrdersToList(
        pending,
        nombresMedios: await _nombresMediosPagoOffline(),
      );
    }
    final pendingOrders = List<Order>.from(_orders);

    List<Order> serverOrders = [];
    if (!useLocalOnly) {
      try {
        final hasConnection = await ConnectivityService().checkConnectivity();
        if (hasConnection) {
          final userData = await userPrefs.getUserData();
          final idTienda = await userPrefs.getIdTienda();
          final idTpv = await userPrefs.getIdTpv();
          final fechaApertura = _parseOrderDateTime(
            turnoAbierto['fecha_apertura'],
          );
          final fechaDesdeParam =
              fechaApertura != null ? _toDateParam(fechaApertura) : null;

          final response = await RpcM01.call(
            'fn_listar_ordenes',
            params: {
              'con_inventario_param': true,
              'fecha_desde_param': fechaDesdeParam,
              'fecha_hasta_param': null,
              'id_estado_param': null,
              'id_tienda_param': idTienda,
              'id_tipo_operacion_param': null,
              'id_tpv_param': idTpv,
              'id_usuario_param': userData['userId'],
              'limite_param': null,
              'pagina_param': null,
              'solo_pendientes_param': false,
            },
          );
          if (response is List && response.isNotEmpty) {
            final filtered = _filterRawOrdersToOpenTurno(
              List<dynamic>.from(response),
              turnoAbierto,
            );
            _transformSupabaseToOrders(
              filtered,
              await UserPreferencesService().mapaPagosVenta(),
            );
            serverOrders = List<Order>.from(_orders);
          }
        }
      } catch (e) {
        print('⚠️ No se pudo refrescar órdenes online para combinar: $e');
      }
    } else {
      print('🔌 Órdenes unificadas: solo cache/pendientes (modo offline)');
    }

    // 4) Combinar con prioridad: servidor (más fresco) > cache > pendientes.
    final merged = <String, Order>{};
    for (final o in pendingOrders) merged[o.id] = o;
    for (final o in cachedOrders) merged[o.id] = o;
    for (final o in serverOrders) merged[o.id] = o;

    _orders
      ..clear()
      ..addAll(merged.values);

    print(
      '📦 Órdenes combinadas del turno: ${_orders.length} '
      '(cache=${cachedOrders.length}, servidor=${serverOrders.length}, '
      'pendientes=${pendingOrders.length})',
    );
  }

  /// Carga órdenes del vendedor solo si hay turno abierto (cache local).
  Future<void> loadOrdersFromLocalCacheForOpenTurno() async {
    final turnoAbierto = await TurnoService.getTurnoAbierto();
    _orders.clear();
    if (turnoAbierto == null) {
      print('📭 Sin turno abierto — cache de órdenes vacío para el vendedor');
      return;
    }

    final userPrefs = UserPreferencesService();
    final offlineData = await userPrefs.getOfflineData();
    if (offlineData != null && offlineData['orders'] != null) {
      final ordersData = List<dynamic>.from(offlineData['orders'] as List);
      final filtered = _filterRawOrdersToOpenTurno(ordersData, turnoAbierto);
      print(
        '📅 Cache local filtrado al turno: ${filtered.length}/${ordersData.length}',
      );
      if (filtered.isNotEmpty) {
        _transformSupabaseToOrders(
          filtered,
          await UserPreferencesService().mapaPagosVenta(),
        );
      }
    }

    final pending = await userPrefs.getSellerVisiblePendingOrders();
    // Las copias locales ya sincronizadas se conservan hasta el cierre: no
    // repetir las que ya vinieron del servidor en el cache (ORD-{id}).
    final yaListadas = _orders.map((o) => o.id).toSet();
    final nuevas =
        pending.where((p) {
          final op = p['id_operacion'];
          return op is! num || !yaListadas.contains('ORD-${op.toInt()}');
        }).toList();
    if (nuevas.isNotEmpty) {
      addPendingOrdersToList(
        nuevas,
        nombresMedios: await _nombresMediosPagoOffline(),
      );
      print('⏳ Pendientes del turno abierto: ${nuevas.length}');
    }
  }

  /// Nombres de medios de pago desde el cache offline, para que el desglose
  /// de una orden pendiente v1 etiquete igual que el listado del servidor.
  Future<Map<int, String>> _nombresMediosPagoOffline() async {
    try {
      final metodos =
          await UserPreferencesService().getPaymentMethodsOffline();
      return {
        for (final m in metodos)
          if (m['id'] is num)
            (m['id'] as num).toInt(): m['denominacion']?.toString() ?? '',
      };
    } catch (_) {
      return const {};
    }
  }

  /// Lista órdenes asociadas a una mesa específica usando `listar_ordenes_mesa`.
  ///
  /// A diferencia de [listOrdersFromSupabase], **no muta** la lista interna
  /// `_orders` — retorna las órdenes transformadas para que la vista de mesa
  /// las muestre sin afectar la pantalla general de órdenes.
  Future<List<Order>> listOrdersForMesa(int idMesa) async {
    try {
      final userPrefs = UserPreferencesService();
      final idTienda = await userPrefs.getIdTienda();
      final idTpv = await userPrefs.getIdTpv();

      print('=== LISTAR ORDENES POR MESA ===');
      print('idTienda: $idTienda, idTpv: $idTpv, idMesa: $idMesa');

      final response = await Supabase.instance.client.rpc(
        'listar_ordenes_mesa',
        params: {
          'con_inventario_param': true,
          'fecha_desde_param': null,
          'fecha_hasta_param': null,
          'id_estado_param': null,
          'id_tienda_param': idTienda,
          'id_tipo_operacion_param': null,
          'id_tpv_param': idTpv,
          'id_usuario_param': null, // todos los vendedores de la mesa
          'limite_param': 0,
          'pagina_param': 1,
          'solo_pendientes_param': false,
          'id_mesa_param': idMesa,
        },
      );

      if (response is! List || response.isEmpty) {
        print('Sin órdenes para mesa $idMesa');
        return <Order>[];
      }

      // Hacemos un snapshot de `_orders`, ejecutamos la transformación para que
      // construya entidades Order completas, copiamos el resultado y restauramos
      // la lista original. Así reutilizamos toda la lógica sin duplicarla.
      final List<Order> snapshot = List<Order>.from(_orders);
      _transformSupabaseToOrders(
        response,
        await UserPreferencesService().mapaPagosVenta(),
      );
      final List<Order> result = List<Order>.from(_orders);
      _orders
        ..clear()
        ..addAll(snapshot);
      return result;
    } catch (e, stackTrace) {
      print('❌ Error listando órdenes de mesa $idMesa: $e');
      print(stackTrace);
      return <Order>[];
    }
  }

  // Obtener estado de orden de Carnaval
  Future<String?> getCarnavalOrderStatus(String carnavalOrderId) async {
    try {
      print('🔍 Buscando estado de orden Carnaval ID: $carnavalOrderId');
      final response =
          await Supabase.instance.client
              .schema('carnavalapp')
              .from('Orders')
              .select('status')
              .eq('id', carnavalOrderId)
              .maybeSingle();

      if (response != null && response['status'] != null) {
        print('✅ Estado encontrado: ${response['status']}');
        return response['status'] as String;
      }
      return null;
    } catch (e) {
      print('❌ Error al obtener estado de orden Carnaval: $e');
      return null;
    }
  }

  // Transformar datos de Supabase al modelo Order existente
  void _transformSupabaseToOrders(
    List<dynamic> supabaseOrders, [
    Map<String, dynamic> pagosGuardados = const {},
  ]) {
    try {
      print('=== TRANSFORMANDO ORDENES DE SUPABASE ===');
      print('Órdenes recibidas: ${supabaseOrders.length}');

      // SIEMPRE limpiar órdenes existentes al cargar desde Supabase
      // Esto evita que se mezclen órdenes de usuarios anteriores
      _orders.clear();
      print('Órdenes locales limpiadas');

      // Si no hay órdenes, simplemente retornar con la lista vacía
      if (supabaseOrders.isEmpty) {
        print('No hay órdenes para mostrar - lista queda vacía');
        print('===========================================');
        return;
      }

      for (var supabaseOrder in supabaseOrders) {
        // Extraer items de la respuesta
        List<OrderItem> orderItems = [];
        final detalles = supabaseOrder['detalles'];
        final especificos =
            detalles is Map ? detalles['detalles_especificos'] : null;
        final idClienteCxc = especificos is Map
            ? especificos['id_cliente_cxc']
            : (detalles is Map ? detalles['id_cliente_cxc'] : null);
        final esCxcServidor = idClienteCxc != null &&
            '$idClienteCxc'.trim().isNotEmpty &&
            '$idClienteCxc' != 'null';
        if (detalles != null && detalles['items'] != null) {
          final items = detalles['items'] as List<dynamic>;

          // Quitar filas repetidas de una misma extracción
          Map<String, Map<String, dynamic>> groupedItems = {};

          for (var item in items) {
            if (detalles['version_monetaria'] == 'producto-v1' &&
                num.tryParse('${item['cantidad']}') == 0)
              continue;
            final key = claveLineaServidor(Map<String, dynamic>.from(item));

            if (!groupedItems.containsKey(key)) {
              // Primera vez que vemos este producto/variante
              groupedItems[key] = Map<String, dynamic>.from(item);

              // Inicializar lista de ingredientes si existen
              if (item['ingredientes'] != null) {
                groupedItems[key]!['ingredientes'] = List<dynamic>.from(
                  item['ingredientes'],
                );
              }
            } else {
              // Ya existe este producto/variante, consolidar ingredientes
              if (item['ingredientes'] != null) {
                final existingIngredientes =
                    groupedItems[key]!['ingredientes'] as List<dynamic>? ?? [];
                final newIngredientes = item['ingredientes'] as List<dynamic>;

                // Agregar ingredientes que no estén ya en la lista
                for (var newIngrediente in newIngredientes) {
                  final exists = existingIngredientes.any(
                    (existing) =>
                        existing['id_ingrediente'] ==
                        newIngrediente['id_ingrediente'],
                  );

                  if (!exists) {
                    existingIngredientes.add(newIngrediente);
                  }
                }

                groupedItems[key]!['ingredientes'] = existingIngredientes;
              }
            }
          }

          // Crear OrderItems desde los items agrupados
          for (var item in groupedItems.values) {
            // Crear producto desde los datos de Supabase
            final product = Product(
              id: item['id_producto'],
              denominacion: item['producto_nombre'] ?? 'Producto',
              sku: item['sku_producto'],
              precio: (item['precio_unitario'] ?? 0.0).toDouble(),
              cantidad: (item['cantidad'] ?? 1).toDouble(),
              esRefrigerado: false,
              esFragil: false,
              esPeligroso: false,
              esVendible: true,
              esComprable: true,
              esInventariable: true,
              esPorLotes: false,
              esElaborado:
                  item['es_elaborado'] ??
                  false, // Default value for order items
              esServicio: false, // Default value for order items
              categoria: 'General',
              descripcion: item['descripcion'] ?? item['presentacion'] ?? '',
              foto: item['imagen'] ?? item['foto'],
            );

            // Crear variante si existe
            ProductVariant? variant;
            if (item['variante'] != null) {
              final variantData = item['variante'];
              variant = ProductVariant(
                id: variantData['id'],
                nombre:
                    '(' +
                    (variantData['atributo'] ?? '') +
                    ' : ' +
                    (variantData['opcion'] ?? '') +
                    ')',
                precio: (item['precio_unitario'] ?? 0.0).toDouble(),
                cantidad: (item['cantidad'] ?? 1).toDouble(),
                descripcion: variantData['opcion'],
              );
            }

            // Extraer ingredientes consolidados
            List<dynamic>? ingredientes;
            if (item['ingredientes'] != null) {
              ingredientes = item['ingredientes'] as List<dynamic>;
            }

            // Reconstruir la seleccion v1 si la linea viene versionada
            // (script 52). Los importes viajan como texto decimal; sin
            // seleccion valida la linea queda como legacy.
            ProductCurrencySeleccion? seleccion;
            if (item['version_monetaria'] == 'producto-v1') {
              try {
                final pendiente = item['seleccion_pendiente'] == true;
                final medio = item['id_medio_pago_seleccionado'];
                final descuentos = item['snapshot_descuentos'];
                seleccion = ProductCurrencySeleccion.fromJson({
                  'id_linea_cliente': item['id_linea_cliente']?.toString(),
                  'id_producto': '${item['id_producto']}',
                  'cantidad': '${item['cantidad']}',
                  'moneda_venta': item['moneda_venta'],
                  'seleccion_cobro': {
                    'tipo': pendiente ? 'pendiente' : 'medio_pago',
                    'id_medio_pago':
                        pendiente ? null : (medio as num?)?.toInt(),
                  },
                  'precio_unitario_nativo':
                      '${item['precio_unitario_nativo']}',
                  'descuento_manual_unitario_nativo':
                      '${item['descuento_manual_unitario_nativo'] ?? '0'}',
                  'snapshot_precio': item['snapshot_precio'],
                  'snapshot_tasa': item['snapshot_tasa'],
                  'snapshot_ajustes_automaticos':
                      descuentos is Map
                          ? (descuentos['automaticos'] ?? const [])
                          : const [],
                });
              } catch (e) {
                print('⚠️ Linea v1 sin seleccion reconstruible: $e');
              }
            }

            // Crear OrderItem. En lineas v1 `precio_unitario` legacy es NULL
            // (los montos viven en las columnas nativas): el unitario que la
            // UI usa para `subtotal` debe ser el neto nativo de su moneda.
            final cantidadLinea = (item['cantidad'] ?? 1).toDouble();
            double? precioUnitarioNativo;
            if (seleccion != null) {
              precioUnitarioNativo = double.tryParse(
                '${item['precio_unitario_neto_nativo']}',
              );
              precioUnitarioNativo ??=
                  cantidadLinea > 0
                      ? (double.tryParse('${item['importe_neto_nativo']}') ??
                              0.0) /
                          cantidadLinea
                      : null;
            }
            final orderItem = OrderItem(
              id:
                  'ITEM-${item['id_producto']}-${item['id_extraccion'] ?? DateTime.now().microsecondsSinceEpoch}',
              producto: product,
              variante: variant,
              cantidad: cantidadLinea,
              precioUnitario:
                  precioUnitarioNativo ??
                  (item['precio_unitario'] ?? 0.0).toDouble(),
              ubicacionAlmacen:
                  item['nombre_ubicacion'] as String? ?? 'Principal',
              // Guardar id_extraccion para permitir edición de órdenes pendientes.
              // id_extraccion llega desde listar_ordenes cuando el parche está aplicado.
              inventoryData: {
                'id_extraccion':
                    item['id_extraccion'], // null si el parche aún no se aplicó
                'id_variante': item['variante']?['id'],
                'id_ubicacion': item['id_ubicacion'],
                'id_presentacion': item['id_presentacion'],
                'sku_producto': item['sku_producto'],
                'sku_ubicacion': item['sku_ubicacion'],
              },
              // Mapear nuevos campos de inventario desde la función SQL
              cantidadInicial: item['cantidad_inicial']?.toDouble(),
              cantidadFinal: item['cantidad_final']?.toDouble(),
              entradasProducto: item['entradas_producto']?.toDouble(),
              // Mapear ingredientes consolidados
              ingredientes: ingredientes,
              // FASE 4: la presentación de la línea, tal como la devuelve
              // `listar_ordenes`. `presentacion_nombre` y `presentacion_factor`
              // solo llegan si la RPC los expone; si no, quedan null y el ítem
              // se comporta como antes de Fase 4.
              idPresentacion: (item['id_presentacion'] as num?)?.toInt(),
              // `presentacion` es la clave que emite hoy `fn_listar_ordenes`;
              // `presentacion_nombre` la agrega el patch para uniformar con
              // las órdenes pendientes locales.
              presentacionNombre:
                  (item['presentacion_nombre'] ?? item['presentacion'])
                      as String?,
              presentacionFactor:
                  (item['presentacion_factor'] as num?)?.toDouble(),
              paymentMethod: seleccion?.tipoCobro == 'pendiente'
                  ? PaymentMethod.pagoPendiente()
                  : null,
              seleccion: seleccion,
            );

            orderItems.add(orderItem);
          }
        }

        // Extraer información del cliente
        final clienteData = supabaseOrder['detalles']?['cliente'];
        final clienteNombre =
            clienteData?['nombre_completo'] ??
            supabaseOrder['usuario_nombre'] ??
            'Cliente';
        final clienteTelefono = clienteData?['telefono']?.toString() ?? '';

        // ✅ Debug: Verificar datos de pagos
        print(
          '🔍 Datos de pagos para orden ${supabaseOrder['id_operacion']}: ${supabaseOrder['detalles']['pagos']}',
        );

        final descuento =
            supabaseOrder['detalles']?['descuento'] as Map<String, dynamic>?;
        double baseTotal = (supabaseOrder['total_operacion'] ?? 0.0).toDouble();
        double finalTotal = baseTotal;
        if (descuento != null) {
          final double montoReal =
              ((descuento['monto_real'] ?? baseTotal) as num).toDouble();
          final double montoDescontado =
              ((descuento['monto_descontado'] ?? 0) as num).toDouble();
          baseTotal = montoReal;
          finalTotal = (montoReal - montoDescontado).clamp(0, double.maxFinite);
        }

        // Extraer datos de mesa (sólo presente en respuestas de listar_ordenes_mesa)
        final mesaData = supabaseOrder['detalles']?['mesa'];
        int? idMesa;
        String? mesaNumero;
        if (mesaData is Map<String, dynamic>) {
          final rawId = mesaData['id_mesa'];
          if (rawId is num) {
            idMesa = rawId.toInt();
          } else if (rawId != null) {
            idMesa = int.tryParse(rawId.toString());
          }
          mesaNumero = mesaData['numero']?.toString();
        }

        // La version de la operacion no depende de que la lectura de las
        // selecciones este completa; una lectura parcial nunca es legacy.
        final esV1 =
            supabaseOrder['detalles']?['version_monetaria'] == 'producto-v1';
        var pagos = PriceUtils.normalizePayments(
          supabaseOrder['detalles']?['pagos'],
        );
        // Sin cobro recibido, el desglose es el pago de la venta guardado al
        // generarla. No se reconstruye desde el medio de cada producto.
        if (pagos.isEmpty && pagosGuardados.isNotEmpty) {
          final uuid =
              supabaseOrder['client_uuid']?.toString() ??
              (supabaseOrder['detalles'] is Map
                  ? supabaseOrder['detalles']['client_uuid']?.toString()
                  : null);
          pagos = UserPreferencesService.pagosDeMapa(
            pagosGuardados,
            orderId:
                supabaseOrder['id_operacion'] == null
                    ? null
                    : 'ORD-${supabaseOrder['id_operacion']}',
            operationId:
                supabaseOrder['id_operacion'] is int
                    ? supabaseOrder['id_operacion'] as int
                    : (supabaseOrder['id_operacion'] is num
                        ? (supabaseOrder['id_operacion'] as num).toInt()
                        : int.tryParse(
                          '${supabaseOrder['id_operacion'] ?? ''}',
                        )),
            clientUuid: uuid,
          );
        }

        // Crear orden desde los datos de Supabase
        final order = Order(
          id: 'ORD-${supabaseOrder['id_operacion']}',
          fechaCreacion: DateTime.parse(supabaseOrder['fecha_operacion']),
          status: _mapSupabaseStatusToOrderStatus(supabaseOrder['estado']),
          total: finalTotal,
          items: orderItems,
          buyerName: clienteNombre,
          buyerPhone: clienteTelefono,
          extraContacts: '', // String vacío por defecto
          paymentMethod: esCxcServidor ? 'Cuenta por cobrar' : 'Efectivo',
          notas: supabaseOrder['observaciones'] ?? '',
          operationId: supabaseOrder['id_operacion'],
          pagos: pagos,
          descuento: descuento,
          sellerName: supabaseOrder['usuario_nombre']?.toString(),
          tpvName: supabaseOrder['tpv_nombre']?.toString(),
          paqueteria:
              supabaseOrder['detalles']?['paqueteria'] as Map<String, dynamic>?,
          idMesa: idMesa,
          mesaNumero: mesaNumero,
          versionMonetaria: esV1 ? ProductCurrencySeleccion.version : null,
          clientUuid: supabaseOrder['detalles']?['client_uuid']?.toString(),
        );

        _orders.add(order);
      }

      print('Transformadas ${_orders.length} órdenes de Supabase');
      print('===========================================');
    } catch (e) {
      print('Error transformando órdenes de Supabase: $e');
    }
  }

  // Mapear estado numérico de Supabase a OrderStatus
  OrderStatus _mapSupabaseStatusToOrderStatus(int? estado) {
    switch (estado) {
      case 1:
        return OrderStatus
            .enviada; // Pendiente -> enviada para agrupar como pendiente
      case 2:
        return OrderStatus.completada;
      case 3:
        return OrderStatus.devuelta;
      case 4:
        return OrderStatus.cancelada;
      default:
        return OrderStatus.enviada;
    }
  }

  // Extraer nombre del comprador (por ahora no disponible en respuesta)

  // Estadísticas rápidas
  int get totalOrders => _orders.length;
  int get currentOrderItemCount => _currentOrder?.distinctItemCount ?? 0;
  double get currentOrderTotal => _currentOrder?.total ?? 0.0;

  // ==================== MÉTODOS PARA MODO OFFLINE ====================

  /// Hacer público el método de transformación para uso en orders_screen
  void transformSupabaseToOrdersPublic(List<dynamic> supabaseOrders) {
    _transformSupabaseToOrders(supabaseOrders);
  }

  /// Agregar órdenes pendientes de sincronización a la lista
  void addPendingOrdersToList(
    List<Map<String, dynamic>> pendingOrders, {
    Map<int, String> nombresMedios = const {},
  }) {
    try {
      print(
        '📋 Agregando ${pendingOrders.length} órdenes pendientes a la lista...',
      );

      for (var orderData in pendingOrders) {
        // Nombres de medio de pago guardados en la propia orden: el cache de
        // medios puede no tener el id (o estar vacío) y el desglose caía a
        // la etiqueta genérica «Pago».
        final nombresOrden = <int, String>{...nombresMedios};
        for (final raw in (orderData['items'] as List<dynamic>)) {
          if (raw is! Map) continue;
          final idMedio = (raw['id_medio_pago'] as num?)?.toInt();
          final nombre = raw['metodo_pago']?.toString().trim();
          if (idMedio != null && nombre != null && nombre.isNotEmpty) {
            nombresOrden.putIfAbsent(idMedio, () => nombre);
          }
        }
        // Crear items de la orden
        final items =
            (orderData['items'] as List<dynamic>)
                .where(
                  (itemData) =>
                      orderData['version_monetaria'] != 'producto-v1' ||
                      num.tryParse('${itemData['cantidad']}') != 0,
                )
                .map((itemData) {
                  // Crear producto básico
                  final product = Product(
                    id: itemData['id_producto'] as int,
                    denominacion: itemData['denominacion'] as String,
                    precio: (itemData['precio_unitario'] as num).toDouble(),
                    cantidad: (itemData['cantidad'] as num).toDouble(),
                    esRefrigerado: false,
                    esFragil: false,
                    esPeligroso: false,
                    esVendible: true,
                    esComprable: true,
                    esInventariable: true,
                    esPorLotes: false,
                    esElaborado: itemData['es_elaborado'] == true,
                    esServicio: itemData['es_servicio'] == true,
                    categoria: 'General',
                    descripcion: null,
                    foto: itemData['imagen'] ?? itemData['foto'],
                  );

              // Extraer ubicación del almacén desde inventory_metadata
              final inventoryMetadata =
                  itemData['inventory_metadata'] as Map<String, dynamic>?;
              final ubicacion =
                  inventoryMetadata?['ubicacion_nombre'] as String? ??
                  'Sin ubicación';
              final almacen =
                  inventoryMetadata?['almacen_nombre'] as String? ??
                  'Sin almacén';
              final ubicacionAlmacen = '$almacen - $ubicacion';

              List<dynamic>? ingredientes;
              final rawIngs = itemData['ingredientes'];
              if (rawIngs is List && rawIngs.isNotEmpty) {
                ingredientes = List<dynamic>.from(rawIngs);
              }

              // Contrato v1 guardado por ContratoPendiente: la línea conserva
              // su selección; si no se puede reconstruir queda como legacy.
              ProductCurrencySeleccion? seleccion;
              final rawSeleccion = itemData['seleccion'];
              if (rawSeleccion is Map) {
                try {
                  seleccion = ProductCurrencySeleccion.fromJson(
                    Map<String, dynamic>.from(rawSeleccion),
                  );
                } catch (e) {
                  print('⚠️ Selección v1 ilegible en orden pendiente: $e');
                }
              }

                  // En lineas v1 el unitario debe ser el neto nativo de su moneda
                  // (los importes CUP/USD no se mezclan en `subtotal`).
                  double? precioNativo;
                  if (seleccion != null) {
                    final bruto = double.tryParse(seleccion.precioUnitarioNativo);
                    final manual = double.tryParse(seleccion.descuentoManualUnitario);
                    if (bruto != null) {
                      precioNativo = bruto - (manual ?? 0);
                    }
                  }
                  // El medio de pago elegido en el checkout: sin él el detalle
                  // offline no sabe cómo se cobró la línea. Una CxC v1 deja
                  // el medio vacío y marca la selección como pendiente.
                  final idMedioLinea =
                      seleccion?.tipoCobro == 'pendiente'
                          ? PaymentMethod.pagoPendienteId
                          : ((itemData['id_medio_pago'] as num?)?.toInt() ??
                              seleccion?.idMedioPago);
                  PaymentMethod? medioLinea;
                  if (idMedioLinea == PaymentMethod.pagoPendienteId) {
                    medioLinea = PaymentMethod.pagoPendiente();
                  } else if (idMedioLinea != null) {
                    final nombreMedio = nombresOrden[idMedioLinea];
                    if (nombreMedio != null) {
                      medioLinea = PaymentMethod(
                        id: idMedioLinea,
                        denominacion: nombreMedio,
                        esDigital: itemData['medio_pago_es_digital'] == true,
                        esEfectivo: itemData['medio_pago_es_efectivo'] == true || idMedioLinea == 1,
                        esActivo: true,
                      );
                    }
                  }
                  // Crear OrderItem
                  return OrderItem(
                    id: '${orderData['id']}_${itemData['id_producto']}',
                    producto: product,
                    variante: null,
                    cantidad: (itemData['cantidad'] as num).toDouble(),
                    precioUnitario:
                        precioNativo ?? (itemData['precio_unitario'] as num?)?.toDouble() ?? 0.0,
                    ubicacionAlmacen: ubicacionAlmacen,
                    inventoryData: inventoryMetadata,
                    paymentMethod: medioLinea,
                    ingredientes: ingredientes,
                    seleccion: seleccion,
                    // FASE 4: reconstruir la presentación al releer la orden
                    // pendiente. Sin esto, `cantidadFormateada` y
                    // `equivalenteBase` mienten en el resumen de cierre de una
                    // orden que quedó guardada offline.
                    idPresentacion: (itemData['id_presentacion'] as num?)?.toInt(),
                    presentacionNombre: itemData['presentacion_nombre'] as String?,
                    presentacionFactor: (itemData['presentacion_factor'] as num?)?.toDouble(),
                  );
                })
                .toList();

        // Determinar estado almacenado (si existe) para no sobreescribirlo.
        // Si la orden YA fue sincronizada con el servidor pero su estado seguía
        // siendo 'pendiente_sincronizacion', se considera 'enviada' (activa) en
        // vez de pendiente, para que se muestre correctamente y no parezca que
        // sigue sin sincronizar.
        final bool yaSincronizada = orderData['synced'] == true;
        var storedStatusString =
            orderData['estado'] ?? orderData['status'] as String?;
        if (yaSincronizada &&
            (storedStatusString == null ||
                storedStatusString == 'pendiente_sincronizacion')) {
          storedStatusString = 'enviada';
        }
        final storedStatus =
            storedStatusString != null
                ? _stringToOrderStatus(storedStatusString) ??
                    OrderStatus.pendienteDeSincronizacion
                : OrderStatus.pendienteDeSincronizacion;

        // Crear orden respetando el estado guardado.
        // Tras sync, mostrar ORD-{id_operacion} como en el flujo online.
        final rawOpId = orderData['id_operacion'];
        final int? opId =
            rawOpId is int
                ? rawOpId
                : (rawOpId is num ? rawOpId.toInt() : null);
        final localId = orderData['id']?.toString() ?? '';
        final displayId = opId != null ? 'ORD-$opId' : localId;

        // La orden pendiente v1 se marca como tal solo si TODAS sus líneas
        // conservan selección reconstruible (misma regla que el listado).
        final versionPendiente = orderData['version_monetaria']?.toString();
        final esV1 =
            versionPendiente == ProductCurrencySeleccion.version &&
            items.isNotEmpty &&
            items.every((it) => it.seleccion != null);

        final order = Order(
          id: displayId.isNotEmpty ? displayId : localId,
          fechaCreacion: DateTime.parse(orderData['fecha_creacion'] as String),
          items: items,
          total: (orderData['total'] as num).toDouble(),
          status: storedStatus,
          buyerName:
              orderData['buyer_name']?.toString() ??
              orderData['buyerName']?.toString(),
          buyerPhone:
              orderData['buyer_phone']?.toString() ??
              orderData['buyerPhone']?.toString(),
          notas: orderData['notas']?.toString(),
          operationId: opId,
          versionMonetaria: esV1 ? ProductCurrencySeleccion.version : null,
          clientUuid: orderData['client_uuid']?.toString(),
          paymentMethod: items.any(
                (item) =>
                    item.seleccion?.tipoCobro == 'pendiente' ||
                    (item.paymentMethod?.esPagoPendiente ?? false),
              )
              ? 'Cuenta por cobrar'
              : orderData['paymentMethod']?.toString(),
          pagos: PriceUtils.normalizePayments(
            orderData['pagos'] ?? orderData['desglose_pagos'],
          ),
        );

        _orders.add(order);
      }
    } catch (e, stackTrace) {
      print('❌ Error agregando órdenes pendientes: $e');
      print('Stack trace: $stackTrace');
    }
  }

  Future<void> _restoreOrderInventoryOffline(
    Order order,
    UserPreferencesService userPrefs,
  ) async {
    for (final item in order.items) {
      if (item.producto.esElaborado || item.producto.esServicio) continue;
      final metadata = item.inventoryData;
      await userPrefs.updateProductInventoryInCache(
        item.producto.id,
        (metadata?['id_variante'] as num?)?.toInt(),
        -item.cantidad,
        inventoryId: (metadata?['id_inventario'] as num?)?.toInt(),
        locationId: (metadata?['id_ubicacion'] as num?)?.toInt(),
        presentationId:
            item.idPresentacion ??
            (metadata?['id_presentacion'] as num?)?.toInt(),
      );
    }
  }

  /// Actualizar estado de orden en modo offline
  Future<Map<String, dynamic>> _updateOrderStatusOffline(
    String orderId,
    OrderStatus newStatus,
  ) async {
    try {
      final userPrefs = UserPreferencesService();

      // 1. Actualizar estado local inmediatamente
      final orderIndex = _orders.indexWhere((order) => order.id == orderId);
      if (orderIndex != -1) {
        final currentOrder = _orders[orderIndex];
        final restoresInventory =
            newStatus == OrderStatus.cancelada ||
            newStatus == OrderStatus.devuelta;
        final inventoryAlreadyRestored =
            currentOrder.status == OrderStatus.cancelada ||
            currentOrder.status == OrderStatus.devuelta;
        if (restoresInventory && !inventoryAlreadyRestored) {
          await _restoreOrderInventoryOffline(currentOrder, userPrefs);
        }
        final updatedOrder = currentOrder.copyWith(status: newStatus);
        _orders[orderIndex] = updatedOrder;
        print(
          '✅ Estado local actualizado: $orderId -> ${newStatus.toString()}',
        );
      } else {
        print('⚠️ Orden no encontrada localmente: $orderId');
      }

      // 2. Verificar si la orden está en órdenes pendientes de sincronización
      final pendingOrders = await userPrefs.getPendingOrders();
      bool isOrderPending = false;
      // Tras sync el UI muestra ORD-{id_operacion}; en prefs sigue el id local.
      var pendingLocalId = orderId;

      for (var pendingOrder in pendingOrders) {
        final pendingId = pendingOrder['id']?.toString();
        final pendingOp = pendingOrder['id_operacion'];
        final pendingDisplay =
            pendingOp is int
                ? 'ORD-$pendingOp'
                : (pendingOp is num ? 'ORD-${pendingOp.toInt()}' : null);
        if (pendingId == orderId || pendingDisplay == orderId) {
          isOrderPending = true;
          pendingLocalId = pendingId ?? orderId;
          break;
        }
      }

      if (isOrderPending) {
        // 3. Si es una orden pendiente, actualizar su estado en las órdenes pendientes
        await userPrefs.updatePendingOrderStatus(
          pendingLocalId,
          _orderStatusToString(newStatus),
          {
            'updated_offline_at': DateTime.now().toIso8601String(),
            'operation_type': 'status_change',
          },
        );
        await userPrefs.savePendingOperation({
          'type': 'order_status_change',
          'order_id': pendingLocalId,
          'new_status': _orderStatusToString(newStatus),
          'timestamp': DateTime.now().toIso8601String(),
        });

        print(
          '📝 Estado actualizado en órdenes pendientes: $pendingLocalId -> ${newStatus.toString()}',
        );
      } else {
        // 4. Orden creada online: persistir estado en cache + cola de sync
        final operationId = int.tryParse(orderId.replaceFirst('ORD-', ''));
        await userPrefs.savePendingOperation({
          'type': 'order_status_change',
          'order_id': orderId,
          'id_operacion': operationId,
          'new_status': _orderStatusToString(newStatus),
          'timestamp': DateTime.now().toIso8601String(),
        });
        await userPrefs.updateCachedOrderEstado(
          orderId: orderId,
          operationId: operationId,
          estado: _mapOrderStatusToSupabaseNumber(newStatus),
        );

        print(
          '💾 Cambio de estado offline (orden online): $orderId -> ${newStatus.toString()}',
        );
      }

      return {
        'success': true,
        'message':
            'Estado actualizado offline. Se sincronizará cuando tengas conexión.',
        'offline': true,
      };
    } catch (e, stackTrace) {
      print('❌ Error actualizando estado offline: $e');
      print('Stack trace: $stackTrace');

      return {
        'success': false,
        'error': 'Error actualizando estado offline: ${e.toString()}',
      };
    }
  }

  /// Convertir OrderStatus a string para almacenamiento
  String _orderStatusToString(OrderStatus status) {
    switch (status) {
      case OrderStatus.borrador:
        return 'borrador';
      case OrderStatus.enviada:
        return 'enviada';
      case OrderStatus.procesando:
        return 'procesando';
      case OrderStatus.pagoConfirmado:
        return 'pago_confirmado';
      case OrderStatus.completada:
        return 'completada';
      case OrderStatus.cancelada:
        return 'cancelada';
      case OrderStatus.devuelta:
        return 'devuelta';
      case OrderStatus.pendienteDeSincronizacion:
        return 'pendiente_sincronizacion';
    }
  }

  /// Convertir string a OrderStatus (para restaurar estado offline)
  OrderStatus? _stringToOrderStatus(String? status) {
    switch (status) {
      case 'borrador':
        return OrderStatus.borrador;
      case 'enviada':
      case 'pendiente':
        return OrderStatus.enviada;
      case 'procesando':
        return OrderStatus.procesando;
      case 'pago_confirmado':
        return OrderStatus.pagoConfirmado;
      case 'completada':
        return OrderStatus.completada;
      case 'cancelada':
        return OrderStatus.cancelada;
      case 'devuelta':
        return OrderStatus.devuelta;
      case 'pendiente_sincronizacion':
      case 'pendiente_sinc':
        return OrderStatus.pendienteDeSincronizacion;
      default:
        return null;
    }
  }

  // ==================== PERSISTENCIA DE PREORDEN ====================

  /// Guardar preorden actual en persistencia
  Future<void> _savePersistentPreorder() async {
    final hasRealItems =
        _currentOrder != null &&
        _currentOrder!.items.any((i) => i.cantidad > 0);
    if (!hasRealItems) {
      // Si no hay orden o todos los ítems tienen cantidad 0, limpiar persistencia
      await UserPreferencesService().clearPersistentPreorder();
      return;
    }

    try {
      final orderData = _currentOrder!.toJson();
      await UserPreferencesService().savePersistentPreorder(orderData);
      print('💾 Preorden guardada automáticamente en persistencia');
    } catch (e) {
      print('❌ Error guardando preorden en persistencia: $e');
    }
  }

  /// Cargar preorden desde persistencia
  Future<void> loadPersistentPreorder() async {
    try {
      final orderData = await UserPreferencesService().getPersistentPreorder();

      if (orderData != null) {
        _currentOrder = Order.fromJson(orderData);
        _sanearUbicacionesInventadas(_currentOrder!);
        print('📱 Preorden cargada desde persistencia');
        print('📦 Items restaurados: ${_currentOrder!.items.length}');
      } else {
        print('📱 No hay preorden persistente para cargar');
      }
    } on ProductCurrencyException catch (e) {
      print('⚠️ Preorden persistida con contrato incompatible, se descarta: $e');
      _currentOrder = null;
      await UserPreferencesService().clearPersistentPreorder();
    } catch (e) {
      print('❌ Error cargando preorden desde persistencia: $e');
      _currentOrder = null;
    }
    notifyListeners();
  }

  /// Ubicaciones que versiones anteriores **inventaban** cuando el detalle no
  /// traía almacén/ubicación (`Almacén A-1`, `Almacén B-<letra>`).
  ///
  /// Quedaron persistidas en preórdenes abiertas. Al restaurarlas se corrigen,
  /// para que el carrito y el ticket no sigan mostrando un almacén inexistente.
  /// En la base no existe ningún almacén con ese patrón (verificado).
  static final RegExp _ubicacionInventada = RegExp(r'^Almac[eé]n [AB]-.{1}$');

  void _sanearUbicacionesInventadas(Order order) {
    var corregidos = 0;
    for (var i = 0; i < order.items.length; i++) {
      final item = order.items[i];
      if (item.ubicacionAlmacen.trim().isEmpty) continue;
      if (!_ubicacionInventada.hasMatch(item.ubicacionAlmacen.trim())) continue;
      order.items[i] = item.copyWith(
        ubicacionAlmacen: 'Sin ubicación registrada',
      );
      corregidos++;
    }
    if (corregidos > 0) {
      print('🧹 Ubicaciones inventadas corregidas en la preorden: $corregidos');
    }
  }

  /// Limpiar preorden persistente
  Future<void> clearPersistentPreorder() async {
    try {
      await UserPreferencesService().clearPersistentPreorder();
      print('🗑️ Preorden persistente limpiada');
    } catch (e) {
      print('❌ Error limpiando preorden persistente: $e');
    }
  }

  /// Verificar si hay preorden persistente
  Future<bool> hasPersistentPreorder() async {
    try {
      return await UserPreferencesService().hasPersistentPreorder();
    } catch (e) {
      print('❌ Error verificando preorden persistente: $e');
      return false;
    }
  }

  // ==================== EDICIÓN DE ÓRDENES PENDIENTES ====================

  Future<Map<int, String>> loadOrderProductPhotos(
    Iterable<int> productIds, {
    UserPreferencesService? preferences,
  }) async {
    final ids = productIds.toSet();
    final photos = <int, String>{};
    if (ids.isEmpty) return photos;
    final prefs = preferences ?? UserPreferencesService();
    final offline = await prefs.getOfflineData();
    final products = offline?['products'];
    if (products is Map) {
      for (final category in products.values.whereType<List>()) {
        for (final product in category.whereType<Map>()) {
          final id = int.tryParse('${product['id']}');
          final photo = product['foto']?.toString().trim();
          if (id != null && ids.contains(id) && photo != null && photo.isNotEmpty) {
            photos[id] = photo;
          }
        }
      }
    }
    if (!await prefs.shouldUseLocalData()) {
      final missing = ids.difference(photos.keys.toSet());
      if (missing.isNotEmpty) {
        try {
          final rows = await Supabase.instance.client
              .from('app_dat_producto')
              .select('id, imagen')
              .inFilter('id', missing.toList());
          for (final row in rows) {
            final id = (row['id'] as num).toInt();
            final photo = row['imagen']?.toString().trim();
            if (photo != null && photo.isNotEmpty) {
              photos.putIfAbsent(id, () => photo);
            }
          }
        } catch (e) {
          debugPrint('No se pudieron cargar imágenes de la orden: $e');
        }
      }
    }
    return photos;
  }

  Future<Map<String, dynamic>> editPendingOrderV1(Map<String, dynamic> request) async {
    if (request['version_monetaria'] != 'producto-v1') {
      return {'success': false, 'error': 'La edición requiere una orden producto-v1.'};
    }
    try {
      final response = await Supabase.instance.client.rpc(
        'fn_m01_editar_orden_pendiente_v1',
        params: {'p_solicitud': request},
      );
      final result = Map<String, dynamic>.from(response as Map);
      return {
        ...result,
        'success': result['status'] == 'success',
        if (result['status'] != 'success')
          'error': result['message'] ?? 'No se pudo editar la orden.',
      };
    } catch (error) {
      return {
        'success': false,
        'error':
            _isRpcUnavailable(error, 'fn_m01_editar_orden_pendiente_v1')
                ? 'Falta desplegar la edición producto-v1 en el servidor. No se usó la edición anterior.'
                : error.toString(),
      };
    }
  }

  Future<Map<String, dynamic>> editPendingOrderV2({
    required int operationId,
    required List<Map<String, dynamic>> operations,
  }) async {
    try {
      final userId = await UserPreferencesService().getUserId();
      if (userId == null) {
        return {'success': false, 'error': 'Usuario no encontrado'};
      }

      final response = await Supabase.instance.client.rpc(
        'fn_editar_orden_pendiente_v2',
        params: {
          'p_id_operacion': operationId,
          'p_operaciones': operations,
          'p_uuid_usuario': userId,
        },
      );
      final result = Map<String, dynamic>.from(response as Map);
      if (result['status'] != 'success') {
        return {
          'success': false,
          'error': result['message'] ?? 'No se pudo editar la orden',
        };
      }

      return {'success': true, ...result};
    } catch (e) {
      return {'success': false, 'error': e.toString()};
    }
  }

  /// Actualiza la cantidad de un producto en una orden pendiente.
  /// [idExtraccion]: ID en app_dat_extraccion_productos
  /// [nuevaCantidad]: nueva cantidad deseada (> 0)
  Future<Map<String, dynamic>> updatePendingOrderItemQuantity({
    required int idExtraccion,
    required double nuevaCantidad,
  }) async {
    try {
      final userPrefs = UserPreferencesService();
      final userId = await userPrefs.getUserId();
      if (userId == null) {
        return {'success': false, 'error': 'Usuario no encontrado'};
      }

      // `_v2` convierte la cantidad a equivalente base. Si no está, no se
      // llama la función anterior: esa pierde la conversión.
      final params = <String, dynamic>{
        'p_id_extraccion': idExtraccion,
        'p_nueva_cantidad': nuevaCantidad,
        'p_uuid_usuario': userId,
      };
      dynamic response;
      try {
        response = await Supabase.instance.client.rpc(
          'fn_actualizar_cantidad_producto_orden_v2',
          params: params,
        );
      } catch (e) {
        if (!_isRpcUnavailable(e, 'fn_actualizar_cantidad_producto_orden_v2')) {
          rethrow;
        }
        debugPrint(
          '⚠️ fn_actualizar_cantidad_producto_orden_v2 no disponible ($e). '
          'No se usa la función sin conversión a base.',
        );
        return {
          'success': false,
          'error':
              'fn_actualizar_cantidad_producto_orden_v2 no está disponible. '
              'No se cambió la cantidad.',
        };
      }

      if (response != null && response['status'] == 'success') {
        return {
          'success': true,
          'totalOrden': (response['total_orden'] as num?)?.toDouble(),
          'importeNuevo': (response['importe_nuevo'] as num?)?.toDouble(),
        };
      } else {
        return {
          'success': false,
          'error': response?['message'] ?? 'Error al actualizar cantidad',
        };
      }
    } catch (e) {
      return {'success': false, 'error': e.toString()};
    }
  }

  /// Elimina un producto de una orden pendiente y restaura el stock.
  /// [idExtraccion]: ID en app_dat_extraccion_productos
  Future<Map<String, dynamic>> removePendingOrderItem({
    required int idExtraccion,
  }) async {
    try {
      final userPrefs = UserPreferencesService();
      final userId = await userPrefs.getUserId();
      if (userId == null) {
        return {'success': false, 'error': 'Usuario no encontrado'};
      }

      // `_v2` devuelve el stock a la presentación base. Si no está, no se
      // llama la función anterior.
      final params = <String, dynamic>{
        'p_id_extraccion': idExtraccion,
        'p_uuid_usuario': userId,
      };
      dynamic response;
      try {
        response = await Supabase.instance.client.rpc(
          'fn_eliminar_producto_orden_v2',
          params: params,
        );
      } catch (e) {
        if (!_isRpcUnavailable(e, 'fn_eliminar_producto_orden_v2')) rethrow;
        debugPrint(
          '⚠️ fn_eliminar_producto_orden_v2 no disponible ($e). '
          'No se usa la función sin conversión a base.',
        );
        return {
          'success': false,
          'error':
              'fn_eliminar_producto_orden_v2 no está disponible. '
              'No se quitó el producto.',
        };
      }

      if (response != null && response['status'] == 'success') {
        return {
          'success': true,
          'totalOrden': (response['total_orden'] as num?)?.toDouble(),
        };
      } else {
        return {
          'success': false,
          'error': response?['message'] ?? 'Error al eliminar producto',
        };
      }
    } catch (e) {
      return {'success': false, 'error': e.toString()};
    }
  }

  /// Agrega un producto nuevo a una orden pendiente existente.
  /// [operationId]: id_operacion de la orden
  /// [producto]: mapa con los campos requeridos por fn_agregar_producto_orden_pendiente
  Future<Map<String, dynamic>> addProductToPendingOrder({
    required int operationId,
    required Map<String, dynamic> producto,
  }) async {
    try {
      final userPrefs = UserPreferencesService();
      final userId = await userPrefs.getUserId();
      if (userId == null) {
        return {'success': false, 'error': 'Usuario no encontrado'};
      }

      // `_v2` convierte la cantidad a equivalente base. Si no está, no se
      // llama la función anterior.
      final params = <String, dynamic>{
        'p_id_operacion': operationId,
        'p_producto': producto,
        'p_uuid_usuario': userId,
      };
      dynamic response;
      try {
        response = await Supabase.instance.client.rpc(
          'fn_agregar_producto_orden_pendiente_v2',
          params: params,
        );
      } catch (e) {
        if (!_isRpcUnavailable(e, 'fn_agregar_producto_orden_pendiente_v2')) {
          rethrow;
        }
        debugPrint(
          '⚠️ fn_agregar_producto_orden_pendiente_v2 no disponible ($e). '
          'No se usa la función sin conversión a base.',
        );
        return {
          'success': false,
          'error':
              'fn_agregar_producto_orden_pendiente_v2 no está disponible. '
              'No se agregó el producto.',
        };
      }

      if (response != null && response['status'] == 'success') {
        return {
          'success': true,
          'idExtraccion': response['id_extraccion'],
          'totalOrden': (response['total_orden'] as num?)?.toDouble(),
          'importe': (response['importe'] as num?)?.toDouble(),
        };
      } else {
        return {
          'success': false,
          'error': response?['message'] ?? 'Error al agregar producto',
        };
      }
    } catch (e) {
      return {'success': false, 'error': e.toString()};
    }
  }
}
