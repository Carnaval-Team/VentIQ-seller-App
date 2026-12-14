import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/product.dart';
// FASE 7 P0: cascada de presentaciones local (replica `fn_presentaciones_producto`)
// para resolver el equivalente base de cada ingrediente. Ver
// `getProductIngredients` y `docs/PLAN_CONSUMO_INGREDIENTES_ELABORADOS_PRESENTACIONES.md`.
import '../utils/elaborado_recipe_expand.dart';
import '../utils/precio_efectivo.dart';
import '../utils/presentacion_cadena_local.dart';
import '../utils/rpc_disponible.dart';
import '../utils/ttl_cache.dart';
import 'price_list_cache_service.dart';
import 'product_recipe_cache_service.dart';
import 'user_preferences_service.dart';

/// `es_elaborado` y `es_servicio` como están en `app_dat_producto`.
///
/// `get_detalle_producto` mete el OR en `es_elaborado` y no devuelve
/// `es_servicio`. El servidor no usa ese OR para decidir: un servicio puro
/// (`es_servicio` y no `es_elaborado`) sale por la ruta 1 de
/// `fn_resolver_origen_venta` con `descontar = nada` — ni stock propio ni receta.
class FlagsProductoVenta {
  const FlagsProductoVenta({
    required this.esElaborado,
    required this.esServicio,
  });

  final bool esElaborado;
  final bool esServicio;

  /// Servicio que no es elaborado: el servidor no mueve su inventario.
  bool get esServicioPuro => esServicio && !esElaborado;

  /// Elaborado o servicio: el stock del SKU no es el límite de la venta.
  bool get omiteStockPropio => esElaborado || esServicio;
}

class ProductDetailService {
  static final ProductDetailService _instance =
      ProductDetailService._internal();
  factory ProductDetailService() => _instance;
  ProductDetailService._internal();

  final SupabaseClient _supabase = Supabase.instance.client;
  final UserPreferencesService _userPrefs = UserPreferencesService();
  int _revisionDetalle = 0;

  /// Caché de detalle con TTL 60 s (R13 del plan).
  ///
  /// El listado entrega `variantes: []` a propósito, así que cerrar y reabrir el
  /// mismo producto pagaba `get_detalle_producto` + presentaciones otra vez. La
  /// clave incluye el `fallbackStock` porque el resultado puede diferir cuando
  /// el inventario viene vacío (offline/sin almacén).
  static const Duration _ttlDetalle = Duration(seconds: 60);
  final TtlCache<String, Product> _cacheDetalle = TtlCache<String, Product>(
    ttl: _ttlDetalle,
  );

  /// Tira la caché de un producto (p. ej. tras vender, porque cambió el stock).
  void invalidarDetalle(int idProducto) {
    _revisionDetalle++;
    _cacheDetalle.removeWhere(
      (String clave, Product _) => clave.startsWith('$idProducto|'),
    );
  }

  /// Tira toda la caché de detalle.
  void limpiarCacheDetalle() {
    _revisionDetalle++;
    _cacheDetalle.clear();
  }

  /// Alcance con el que `getProductIngredients` midió el stock.
  ///
  /// FASE 7 P1 (task-12): el servidor valida con UN almacén
  /// (`fn_validar_ingredientes_elaborado(..., p_id_almacen)`), así que el
  /// cliente debe medir con el mismo. Estos valores viajan en el mapa de cada
  /// ingrediente bajo `alcance_stock` para que la UI no mienta.
  ///
  /// - [alcanceAlmacenTpv]: se midió con el almacén que la venta va a usar, el
  ///   que resuelve `fn_resolver_origen_venta(elaborado, tpv)`: normalmente el
  ///   del TPV y el de la cocina en las rutas de cocina. Es el caso bueno.
  /// - [alcanceTodosLosAlmacenes]: no se pudo resolver el almacén, se midió con
  ///   `p_id_almacen = NULL`. Puede SOBREESTIMAR respecto al servidor.
  /// - [alcanceDesconocido]: fallback (sin cadena de presentaciones o RPC no
  ///   disponible): una sola fila, sin alcance de almacén.
  /// - [alcanceCacheOffline]: dato del cache offline, no del servidor.
  /// - [alcanceTienda]: RESERVADO. Si la decisión pendiente del plan (Fase 5,
  ///   «alcance del consumo») pasa a tienda, `p_alcance` deberá propagarse aquí:
  ///   el punto de cambio es `_disponibleBaseIngrediente`, que hoy llama
  ///   `fn_stock_producto_almacen_detalle` (p_id_almacen). Mientras esa decisión
  ///   no exista, NO se usa.
  static const String alcanceAlmacenTpv = 'almacen_tpv';
  static const String alcanceTodosLosAlmacenes = 'todos_los_almacenes';
  static const String alcanceDesconocido = 'desconocido';
  static const String alcanceCacheOffline = 'cache_offline';
  static const String alcanceTienda = 'tienda_reservado';

  /// Fetch detailed product information.
  ///
  /// Offline-aware: si el modo offline está activado, NO llama a Supabase;
  /// reconstruye el producto desde `detalles_completos` ya sincronizado en
  /// `offline_data['products']` (misma forma que get_detalle_producto), usando
  /// el mismo parser `_transformToProduct`. Así los flujos de venta (Fluido,
  /// paquetería, órdenes) funcionan sin conexión con variantes/inventario.
  Future<Product> getProductDetail(
    int productId, {
    double? fallbackStock,
  }) async {
    final isOffline = await _userPrefs.shouldUseLocalData();
    final userId = _supabase.auth.currentUser?.id ?? await _userPrefs.getUserId();
    final storeId = await _userPrefs.getIdTienda();
    final String claveCache =
        '${_claveCache(productId, fallbackStock)}|$storeId|$userId|$isOffline|${_supabase.auth.currentUser != null}';
    final revision = _revisionDetalle;
    final Product? enCache = _cacheDetalle.get(claveCache);
    if (enCache != null) {
      debugPrint('⚡ Detalle del producto $productId desde caché (TTL 60 s)');
      return enCache;
    }

    try {
      if (isOffline) {
        final offlineDetail = await _getProductDetailOffline(productId);
        if (offlineDetail != null) {
          debugPrint('🔌 Detalles del producto $productId desde cache offline');
          if (revision == _revisionDetalle) {
            _cacheDetalle.put(claveCache, offlineDetail);
          }
          return offlineDetail;
        }
        // Sin detalles completos en cache: lanzar para que el llamador caiga a
        // su fallback (producto básico) en vez de intentar la red.
        throw Exception('Sin detalles offline para el producto $productId');
      }
      debugPrint('🔍 Obteniendo detalles del producto ID: $productId');

      final session = _supabase.auth.currentSession;
      final cachedUserId = await _userPrefs.getUserId();
      debugPrint(jsonEncode({
        'event': 'product_detail_auth_context',
        'product_id': productId,
        'host': Uri.parse(_supabase.rest.url).host,
        'session_user_id': session?.user.id,
        'cached_user_id': cachedUserId,
        'has_session': session != null,
        'session_expired': session?.isExpired,
        'expires_at': session?.expiresAt,
      }));
      // F2: la `_v2` resuelve el precio del TPV en el servidor
      // (`origen_precio` + `precio_lista_cup/usd`), así que el detalle y la
      // vista rápida no dependen de que la caché de la lista esté fresca ni de
      // que el almacenamiento offline funcione (web incluida). Si la base aún
      // no tiene la v2, se usa la v1 como antes.
      final idTpv = await _userPrefs.getIdTpv();
      dynamic response;
      try {
        response = await _supabase.rpc(
          'get_detalle_producto_v2',
          params: {'id_producto_param': productId, 'p_id_tpv': idTpv},
        );
      } catch (e) {
        if (!_esRpcNoDisponible(e)) rethrow;
        debugPrint(
          '⚠️ get_detalle_producto_v2 no disponible ($e). Fallback a la v1.',
        );
        response = await _supabase.rpc(
          'get_detalle_producto',
          params: {'id_producto_param': productId},
        );
      }

      if (response == null) {
        throw Exception('No se recibieron datos del producto');
      }

      debugPrint('📦 Respuesta de detalles recibida');

      // Transform Supabase response to Product model. Las columnas reales
      // sustituyen el OR de get_detalle_producto: si no, un servicio puro
      // queda como elaborado y la preorden lo bloquea por no tener receta.
      final Product producto = await _aplicarFlagsDeTabla(
        await _unirPreciosVigentes(
          _transformToProduct(response, fallbackStock: fallbackStock),
        ),
      );
      // Lista de precios del TPV: el CUP ya viene calculado por el servidor.
      final Product conLista = aplicarListaAProducto(
        producto,
        await PriceListCacheService().leer(),
      );
      if (revision == _revisionDetalle) {
        _cacheDetalle.put(claveCache, conLista);
      }
      return conLista;
    } catch (e, stackTrace) {
      debugPrint('❌ Error obteniendo detalles del producto: $e');
      debugPrint('📍 Stack trace completo:\n$stackTrace');
      rethrow;
    }
  }

  /// ¿El error significa «esa RPC no existe en este proyecto»?
  ///
  /// Delega en el helper común: solo `PGRST202`/`42883` cuentan como ausencia.
  /// Un 42501 (permisos) o un timeout no deben caer a la versión sin precio de
  /// lista en silencio.
  static bool _esRpcNoDisponible(Object error) => esRpcNoDisponible(error);

  static String _claveCache(int productId, double? fallbackStock) =>
      '$productId|${fallbackStock?.toStringAsFixed(2) ?? ''}';

  /// Busca `detalles_completos` del producto en el cache offline y lo
  /// transforma a Product. Devuelve null si no hay datos completos guardados.
  Future<Product?> _getProductDetailOffline(int productId) async {
    final entrada = await _detalleCompletoOffline(productId);
    if (entrada == null) return null;
    var producto = _transformToProduct(
      entrada.detalle,
      fallbackStock: entrada.fallbackStock,
      esElaborado: entrada.flags?.esElaborado,
      esServicio: entrada.flags?.esServicio,
    );
    // Los precios vigentes (CUP/USD por variante) se cachearon en el sync:
    // sin ellos el detalle offline salía sin precio en las divisas.
    final filas = entrada.detalle['precios_vigentes'];
    if (filas is List && filas.isNotEmpty) {
      producto = aplicarPreciosVigentes(producto, filas);
    }
    // El CUP de la lista viene del servidor en la caché, no se recalcula con
    // la tasa local (D2/D21).
    return aplicarListaAProducto(
      producto,
      await PriceListCacheService().leer(),
    );
  }

  /// Lee `es_elaborado` y `es_servicio` de la tabla. Si falla, se queda el
  /// detalle: es el mismo dato de antes, no un bloqueo nuevo.
  Future<Product> _aplicarFlagsDeTabla(Product producto) async {
    try {
      final fila = await _supabase
          .from('app_dat_producto')
          .select('es_elaborado, es_servicio')
          .eq('id', producto.id)
          .maybeSingle();
      if (fila == null) return producto;
      return producto.copiar(
        esElaborado: fila['es_elaborado'] == true,
        esServicio: fila['es_servicio'] == true,
      );
    } catch (e) {
      debugPrint('⚠️ Flags de producto ${producto.id}: $e');
      return producto;
    }
  }

  /// Flags guardados en el cache offline. La fila manda sobre
  /// `detalles_completos`, donde `es_elaborado` es el OR y falta `es_servicio`.
  /// Si no hay `es_servicio` explícito, el id no entra: el OR no se puede separar.
  static Map<int, FlagsProductoVenta> flagsDesdeProductosCache(
    Map<dynamic, dynamic> products,
    Set<int> ids,
  ) {
    final out = <int, FlagsProductoVenta>{};
    if (ids.isEmpty) return out;
    for (final categoryProducts in products.values) {
      if (categoryProducts is! List) continue;
      for (final raw in categoryProducts) {
        if (raw is! Map) continue;
        final row = Map<String, dynamic>.from(raw);
        final pid = row['id'];
        final id = pid is int ? pid : (pid is num ? pid.toInt() : null);
        if (id == null || !ids.contains(id) || out.containsKey(id)) continue;
        final detalle = row['detalles_completos'];
        final producto =
            detalle is Map && detalle['producto'] is Map
                ? Map<String, dynamic>.from(detalle['producto'] as Map)
                : null;
        final esServicio = _flagExplicito(row, producto, 'es_servicio');
        if (esServicio == null) continue;
        out[id] = FlagsProductoVenta(
          esElaborado: _flagExplicito(row, producto, 'es_elaborado') ?? false,
          esServicio: esServicio,
        );
      }
    }
    return out;
  }

  static bool? _flagExplicito(
    Map<String, dynamic> row,
    Map<String, dynamic>? producto,
    String clave,
  ) {
    if (row.containsKey(clave)) return row[clave] == true;
    if (producto != null && producto.containsKey(clave)) {
      return producto[clave] == true;
    }
    return null;
  }

  /// Devuelve el `detalles_completos` crudo del producto en el cache offline
  /// (misma forma que la respuesta de `get_detalle_producto`) más la cantidad
  /// a nivel fila, o null si no está cacheado.
  Future<
    ({
      Map<String, dynamic> detalle,
      double? fallbackStock,
      FlagsProductoVenta? flags,
    })?
  >
  _detalleCompletoOffline(int productId) async {
    final offlineData = await _userPrefs.getOfflineData();
    final products = offlineData?['products'];
    if (products is! Map) return null;

    for (final categoryProducts in products.values) {
      if (categoryProducts is! List) continue;
      for (final prod in categoryProducts) {
        if (prod is! Map) continue;
        final map = Map<String, dynamic>.from(prod);
        final pid = map['id'];
        final id = pid is int ? pid : (pid is num ? pid.toInt() : null);
        if (id != productId) continue;

        final detalle = map['detalles_completos'];
        if (detalle is Map) {
          return (
            detalle: Map<String, dynamic>.from(detalle),
            fallbackStock: (map['cantidad'] as num?)?.toDouble(),
            flags: flagsDesdeProductosCache({
              '0': [map],
            }, {productId})[productId],
          );
        }
        return null; // producto encontrado pero sin detalles completos
      }
    }
    return null;
  }

  /// Receta del elaborado leída del cache offline
  /// (`detalles_completos['ingredientes']`, que el sync guarda con la misma
  /// forma que devuelve esta función online). El stock no se puede medir sin
  /// red: se etiqueta con [alcanceCacheOffline] y se conserva la
  /// `cantidad_disponible` que traiga el cache (si la trae).
  Future<List<Map<String, dynamic>>> _ingredientesDesdeCacheOffline(
    int productId,
  ) async {
    final entrada = await _detalleCompletoOffline(productId);
    final crudos = entrada?.detalle['ingredientes'];
    if (crudos is! List) {
      debugPrint('🔌 Producto $productId sin receta en cache offline');
      return const <Map<String, dynamic>>[];
    }
    final ingredientes = <Map<String, dynamic>>[];
    for (final raw in crudos) {
      if (raw is! Map) continue;
      final ing = Map<String, dynamic>.from(raw);
      ing['alcance_stock'] ??= alcanceCacheOffline;
      ingredientes.add(ing);
    }
    debugPrint(
      '🔌 Receta de $productId desde cache offline: '
      '${ingredientes.length} ingredientes',
    );
    return ingredientes;
  }

  /// Obtiene los detalles completos de MÚLTIPLES productos en UNA sola llamada
  /// (RPC batch get_detalles_productos_batch). Elimina el patrón N+1 al
  /// sincronizar el catálogo offline.
  ///
  /// Devuelve un mapa { id_producto : { 'producto': {...}, 'inventario': [...] } }
  /// con la MISMA forma que get_detalle_producto por producto.
  ///
  /// Si el RPC batch no existe aún en el servidor (no se ha subido el .sql),
  /// hace fallback automático a llamadas individuales para no romper la app.
  Future<Map<int, dynamic>> getProductDetailsBatch(List<int> productIds) async {
    final Map<int, dynamic> result = {};
    if (productIds.isEmpty) return result;

    // Igual que el detalle individual: primero la v2 con el TPV (precio de lista
    // resuelto en el servidor) y, si no existe, la cadena anterior.
    final idTpv = await _userPrefs.getIdTpv();
    dynamic response;
    try {
      response = await _supabase.rpc(
        'get_detalles_productos_batch_v2',
        params: {'ids_param': productIds, 'p_id_tpv': idTpv},
      );
    } catch (e) {
      debugPrint(
        '⚠️ RPC batch v2 no disponible ($e); se intenta la v1 y, si no, '
        'llamadas individuales.',
      );
      try {
        response = await _supabase.rpc(
          'get_detalles_productos_batch',
          params: {'ids_param': productIds},
        );
      } catch (e1) {
        debugPrint(
          '⚠️ RPC batch v1 tampoco disponible ($e1). '
          'Fallback a llamadas individuales.',
        );
      }
    }

    if (response is Map) {
      response.forEach((key, value) {
        final id = int.tryParse(key.toString());
        if (id != null) result[id] = value;
      });
      debugPrint(
        '✅ Batch detalles: ${result.length}/${productIds.length} productos en 1 RPC',
      );
      return result;
    }

    // Fallback: una llamada por producto (comportamiento previo).
    for (final id in productIds) {
      try {
        dynamic detail;
        try {
          detail = await _supabase.rpc(
            'get_detalle_producto_v2',
            params: {'id_producto_param': id, 'p_id_tpv': idTpv},
          );
        } catch (e) {
          if (!_esRpcNoDisponible(e)) rethrow;
          detail = await _supabase.rpc(
            'get_detalle_producto',
            params: {'id_producto_param': id},
          );
        }
        if (detail != null) result[id] = detail;
      } catch (e) {
        debugPrint('⚠️ Error detalle producto $id (fallback): $e');
      }
    }
    return result;
  }

  /// Convierte la respuesta de `get_detalle_producto` (o un `detalles_completos`
  /// cacheado offline, que tiene la misma forma) en [Product].
  ///
  /// Expuesto para que la pantalla de detalle no mantenga su propia copia del
  /// parser: antes reconstruía las variantes a mano (~140 líneas) y las dos
  /// implementaciones podían divergir.
  static Product productoDesdeRespuestaDetalle(
    Map<String, dynamic> respuesta, {
    double? fallbackStock,
    bool? esElaborado,
    bool? esServicio,
  }) {
    return _transformToProduct(
      respuesta,
      fallbackStock: fallbackStock,
      esElaborado: esElaborado,
      esServicio: esServicio,
    );
  }

  /// Transform Supabase response to Product model.
  /// [fallbackStock] se usa cuando inventario viene vacío (p.ej. sync admin
  /// sin almacenes de vendedor) para alinear con el stock del listado offline.
  Future<Product> _unirPreciosVigentes(Product producto) async {
    try {
      // Dynamic a propósito: mocks y clientes viejos pueden devolver un Map
      // de error donde el SDK declara List.
      final dynamic respuesta = await _supabase
          .from('app_v_precio_venta_vigente')
          .select('id_variante, precio_venta_cup, precio_venta_usd')
          .eq('id_producto', producto.id);
      if (respuesta is! List || respuesta.isEmpty) return producto;
      return aplicarPreciosVigentes(producto, respuesta);
    } catch (e) {
      debugPrint('⚠️ Precios vigentes del producto ${producto.id}: $e');
      return producto;
    }
  }

  /// Deja las filas de `app_v_precio_venta_vigente` en mapas planos con
  /// números. Así el JSON del cache offline no depende del tipo que devolvió
  /// el cliente, y el USD no se pierde al reabrir la app.
  static List<Map<String, dynamic>> normalizarFilasPrecioVigente(
    List<dynamic> filas,
  ) {
    final salida = <Map<String, dynamic>>[];
    for (final raw in filas) {
      if (raw is! Map) continue;
      final fila = Map<String, dynamic>.from(raw);
      final idProducto = _entero(fila['id_producto']);
      if (idProducto == null) continue;
      final idVariante = _entero(fila['id_variante']);
      salida.add({
        'id_producto': idProducto,
        'id_variante': idVariante == null || idVariante <= 0 ? null : idVariante,
        'precio_venta_cup': _precioPositivo(fila['precio_venta_cup']),
        'precio_venta_usd': _precioPositivo(fila['precio_venta_usd']),
      });
    }
    return salida;
  }

  /// USD de la variante base dentro de las filas vigentes.
  static double? precioUsdBase(List<dynamic> filas) {
    for (final raw in filas) {
      if (raw is! Map) continue;
      final id = _entero(raw['id_variante']);
      if (id != null && id > 0) continue;
      final usd = _precioPositivo(raw['precio_venta_usd']);
      if (usd != null) return usd;
    }
    return null;
  }

  /// Precio USD guardado en la fila de producto del cache offline.
  /// Primero el campo propio; si un sync viejo solo dejó las filas vigentes
  /// dentro del detalle, se leen de ahí.
  static double? precioUsdDeProductoCache(Map<String, dynamic> producto) {
    final directo = _precioPositivo(producto['precio_venta_usd']);
    if (directo != null) return directo;
    final detalles = producto['detalles_completos'];
    if (detalles is! Map) return null;
    final bloque = detalles['producto'];
    if (bloque is Map) {
      final anidado = _precioPositivo(bloque['precio_venta_usd']);
      if (anidado != null) return anidado;
    }
    final filas = detalles['precios_vigentes'];
    if (filas is List) return precioUsdBase(filas);
    return null;
  }

  static int? _entero(Object? raw) {
    if (raw == null) return null;
    if (raw is num) return raw.toInt();
    return int.tryParse(raw.toString());
  }

  /// Une las filas de `app_v_precio_venta_vigente` con el producto ya
  /// transformado. Puramente local: el mismo merge se usa online (filas de
  /// la vista) y offline (filas cacheadas en `detalles_completos`).
  ///
  /// No aplica la lista de precios del TPV: eso lo hace `aplicarListaAProducto`
  /// al final del camino async, para que este parser siga siendo síncrono y
  /// testeable. Aquí solo se marca qué variante tiene precio propio (D3b).
  static Product aplicarPreciosVigentes(Product producto, List<dynamic> respuesta) {
      Map<String, dynamic>? base;
      final porVariante = <int, Map<String, dynamic>>{};
      for (final raw in respuesta) {
        if (raw is! Map) continue;
        final fila = Map<String, dynamic>.from(raw);
        final id = _entero(fila['id_variante']) ?? 0;
        if (id <= 0) {
          base = fila;
        } else {
          porVariante[id] = fila;
        }
      }

      final variantes = producto.variantes.map((variante) {
        final id = _entero(variante.inventoryMetadata?['id_variante']) ?? 0;
        final fila = id > 0 ? porVariante[id] : null;
        if (fila == null) {
          // Sin precio propio: hereda la base (y por tanto la lista del TPV).
          return variante.copiar(tienePrecioPropio: false);
        }
        final cup = _precioPositivo(fila['precio_venta_cup']);
        final usd = _precioPositivo(fila['precio_venta_usd']);
        return ProductVariant(
          id: variante.id,
          nombre: variante.nombre,
          precio: cup ?? variante.precio,
          precioUsd: usd,
          cantidad: variante.cantidad,
          descripcion: variante.descripcion,
          inventoryMetadata: variante.inventoryMetadata,
          reservadoCarnaval: variante.reservadoCarnaval,
          enOrdenesCarnaval: variante.enOrdenesCarnaval,
          precioGeneralCup: cup,
          precioGeneralUsd: usd,
          // La variante con precio propio conserva el general (D3b); el
          // precio efectivo de una variante sin precio propio se resuelve
          // contra la base del producto.
          tienePrecioPropio: true,
        );
      }).toList();

      final cupBase = base == null
          ? null
          : _precioPositivo(base['precio_venta_cup']);
      final usdBase = base == null
          ? null
          : _precioPositivo(base['precio_venta_usd']);
      // Si F2 ya resolvió la lista (`origen_precio = 'lista'`), esta vista solo
      // trae el precio GENERAL. Pisar el efectivo aquí era el fallo: la ficha
      // quedaba con `origenPrecio: lista` y precio general (2 550 en vez de
      // 2 125), y `aplicarListaAProducto` ya no lo corregía por ser idempotente.
      final yaResueltoPorLista = producto.origenPrecio == 'lista';
      return producto.copiar(
        precio: yaResueltoPorLista ? null : cupBase,
        precioUsd: yaResueltoPorLista ? null : usdBase,
        origenPrecioUsd: yaResueltoPorLista
            ? producto.origenPrecioUsd
            : (usdBase == null ? null : 'general'),
        reemplazarUsd: !yaResueltoPorLista,
        precioGeneralCup: cupBase,
        reemplazarPrecioGeneralCup: cupBase != null,
        precioGeneralUsd: usdBase,
        reemplazarPrecioGeneralUsd: usdBase != null,
        variantes: yaResueltoPorLista
            ? variantesHeredandoBase(producto, variantes)
            : variantes,
      );
  }

  static double? _precioPositivo(Object? raw) {
    final valor = raw is num ? raw.toDouble() : double.tryParse('$raw');
    if (valor == null || valor <= 0 || valor.isNaN || valor.isInfinite) {
      return null;
    }
    return valor;
  }

  static Product _transformToProduct(
    Map<String, dynamic> response, {
    double? fallbackStock,
    bool? esElaborado,
    bool? esServicio,
  }) {
    final productRaw = response['producto'];
    if (productRaw is! Map) {
      throw Exception('Detalle offline sin bloque producto');
    }
    final productData = Map<String, dynamic>.from(productRaw);
    final inventoryData = List<dynamic>.from(
      response['inventario'] as List? ?? [],
    );
    print('elaborado: ${productData['es_elaborado']}');
    debugPrint(
      '🔍 Transformando producto con ${inventoryData.length} items de inventario',
    );

    // Extract basic product information
    final id = productData['id'] as int;
    final denominacion = productData['denominacion'] as String? ?? 'Sin nombre';
    final descripcion = productData['descripcion'] as String?;
    final precioActual =
        (productData['precio_actual'] as num?)?.toDouble() ?? 0.0;
    final precioUsd = _precioPositivo(productData['precio_venta_usd']);
    // F2: cuando `get_detalle_producto` ya devuelve el precio de la lista del
    // TPV, manda el servidor (el CUP viene calculado y redondeado; D2).
    final origenServidor = productData['origen_precio']?.toString();
    final precioListaCup = _precioPositivo(productData['precio_lista_cup']);
    final precioListaUsd = _precioPositivo(productData['precio_lista_usd']);
    final idListaServidor = _entero(productData['id_lista']);
    final usaListaServidor =
        origenServidor == 'lista' && precioListaCup != null;
    final esRefrigerado = productData['es_refrigerado'] as bool? ?? false;
    final esFragil = productData['es_fragil'] as bool? ?? false;
    final esPeligroso = productData['es_peligroso'] as bool? ?? false;

    // Extract category information
    final categoria = productData['categoria'] as Map<String, dynamic>?;
    final categoryName =
        categoria?['denominacion'] as String? ?? 'Sin categoría';

    // Transform inventory data to variants
    final variants = _transformInventoryToVariants(inventoryData, precioActual);

    // Calculate total stock from all variants
    double totalStock = 0;
    double totalReservadoCarnaval = 0;
    double totalEnOrdenesCarnaval = 0;
    Map<String, dynamic>? productInventoryMetadata;

    if (variants.isNotEmpty) {
      totalStock = variants.fold<double>(
        0,
        (sum, variant) => sum + variant.cantidad.toDouble(),
      );
      totalReservadoCarnaval = variants.fold<double>(
        0,
        (sum, variant) => sum + variant.reservadoCarnaval.toDouble(),
      );
      totalEnOrdenesCarnaval = variants.fold<double>(
        0,
        (sum, variant) => sum + variant.enOrdenesCarnaval.toDouble(),
      );
    } else {
      // If no variants, use inventory data for the product itself
      Map<String, dynamic>? firstInventory;
      for (final e in inventoryData) {
        if (e is Map) {
          firstInventory = Map<String, dynamic>.from(e);
          break;
        }
      }
      if (firstInventory != null) {
        totalStock =
            (firstInventory['cantidad_disponible'] as num?)?.toDouble() ?? 0;

        // Store inventory metadata for products without variants
        productInventoryMetadata = _extractInventoryMetadata(firstInventory);
        debugPrint(
          '📦 Producto sin variantes - metadata: $productInventoryMetadata',
        );
      } else {
        totalStock = 0;
      }
    }

    // Alinear con stock del listado cuando el inventario filtrado viene vacío.
    if (totalStock <= 0 && fallbackStock != null && fallbackStock > 0) {
      debugPrint(
        '📦 Usando stock del listado ($fallbackStock) — inventario vacío/filtrado',
      );
      totalStock = fallbackStock;
    }

    // Generate product image URL from multimedias or fallback
    String? imageUrl;

    // Debug output for raw image data
    print('📸 Raw data from Supabase for product ${productData['id']}:');
    print('   - multimedias: ${productData['multimedias']}');
    print('   - foto: ${productData['foto']}');

    if (productData['multimedias'] != null &&
        productData['multimedias'] is List) {
      final multimedias = productData['multimedias'] as List;
      if (multimedias.isNotEmpty) {
        final firstMedia = multimedias[0];
        if (firstMedia is Map && firstMedia['url'] != null) {
          imageUrl = firstMedia['url'];
        }
      }
    }

    // Fallback to foto field if multimedias is empty or null
    if (imageUrl == null &&
        productData['foto'] != null &&
        productData['foto'].toString().isNotEmpty) {
      imageUrl = productData['foto'];
    }

    if (imageUrl == null && productData['imagen'] != null) {
      imageUrl = productData['imagen'];
    }

    // Final fallback to random image
    if (imageUrl == null) {
      final hash = denominacion.hashCode.abs();
      final imageId = 200 + (hash % 800); // Range 200-999
      imageUrl = 'https://picsum.photos/id/$imageId/400/400';
    }

    return Product(
      id: id,
      denominacion: denominacion,
      descripcion: descripcion,
      foto: imageUrl,
      precio: usaListaServidor ? precioListaCup! : precioActual,
      precioUsd: usaListaServidor ? (precioListaUsd ?? precioUsd) : precioUsd,
      origenPrecioUsd: precioUsd == null ? null : 'general',
      precioGeneralCup: _precioPositivo(precioActual),
      precioGeneralUsd: precioUsd,
      precioCup: usaListaServidor ? precioListaCup : null,
      origenPrecio: usaListaServidor ? 'lista' : origenServidor,
      idLista: usaListaServidor ? idListaServidor : null,
      cantidad: totalStock,
      esRefrigerado: esRefrigerado,
      esFragil: esFragil,
      esPeligroso: esPeligroso,
      esVendible: true, // Default value
      esComprable: true, // Default value
      esInventariable: true, // Default value
      esPorLotes: productData['es_por_lotes'] as bool? ?? false,
      esElaborado:
          esElaborado ?? (productData['es_elaborado'] as bool? ?? false),
      esServicio: esServicio ?? (productData['es_servicio'] as bool? ?? false),
      esPaquete: productData['es_paquete'] as bool? ?? false,
      categoria: categoryName,
      variantes: variants,
      inventoryMetadata: productInventoryMetadata,
      reservadoCarnaval: totalReservadoCarnaval,
      enOrdenesCarnaval: totalEnOrdenesCarnaval,
      // El alta rápida del Home decide con esto si puede añadir sin abrir el
      // detalle (1 presentación) o si tiene que mandar al detalle (>1).
      presentacionesCount:
          (productData['presentaciones'] as List<dynamic>?)?.length ?? 0,
    );
  }

  /// Transform inventory data to ProductVariant objects
  static List<ProductVariant> _transformInventoryToVariants(
    List<dynamic> inventoryData, [
    double? productPrice,
  ]) {
    final List<ProductVariant> variants = [];

    /// Fila de inventario ya vista: `get_detalle_producto` devuelve UNA fila
    /// vigente por (almacén, ubicación, variante, opción, presentación), pero un
    /// cache offline viejo puede traer la misma fila repetida. Repetirla crea
    /// variantes gemelas y el producto aparece dos veces en UBICACIONES.
    final vistos = <String>{};

    for (int i = 0; i < inventoryData.length; i++) {
      final raw = inventoryData[i];
      if (raw is! Map) continue;
      final item = Map<String, dynamic>.from(raw);

      // Extract variant information
      final variante =
          item['variante'] is Map
              ? Map<String, dynamic>.from(item['variante'] as Map)
              : null;
      final presentacion =
          item['presentacion'] is Map
              ? Map<String, dynamic>.from(item['presentacion'] as Map)
              : null;
      final cantidadDisponible =
          (item['cantidad_disponible'] as num?)?.toDouble() ?? 0;
      final reservadoCarnaval =
          (item['reservado_carnaval'] as num?)?.toDouble() ?? 0;
      final enOrdenesCarnaval =
          (item['en_ordenes_carnaval'] as num?)?.toDouble() ?? 0;

      String variantName = 'Variante ${i + 1}';
      String variantDescription = '';

      if (variante != null) {
        final opcion = variante['opcion'] as Map<String, dynamic>?;
        final atributo = variante['atributo'] as Map<String, dynamic>?;

        if (opcion != null && atributo != null) {
          final valor = opcion['valor'] as String? ?? '';
          final label = atributo['label'] as String? ?? '';
          variantName = '$label: $valor';
          variantDescription = 'Variante de $label con valor $valor';
        }
      }

      if (presentacion != null) {
        final presentacionNombre =
            presentacion['denominacion'] as String? ?? '';
        final cantidad = (presentacion['cantidad'] as num?)?.toInt() ?? 1;
        if (presentacionNombre.isNotEmpty) {
          variantName += ' - $presentacionNombre';
          if (cantidad > 1) {
            variantDescription += ' (Presentación: $cantidad unidades)';
          }
        }
      }

      // Extract variant price or use product price as fallback
      double precio = productPrice ?? 0.0;

      // Try to get variant-specific price from the data
      if (item['precio'] != null) {
        precio = (item['precio'] as num).toDouble();
      } else if (variante != null && variante['precio'] != null) {
        precio = (variante['precio'] as num).toDouble();
      } else if (presentacion != null && presentacion['precio'] != null) {
        precio = (presentacion['precio'] as num).toDouble();
      }

      // Extract inventory metadata for this variant
      final variantInventoryMetadata = _extractInventoryMetadata(item);
      debugPrint('🔧 Variante ${i + 1} - metadata: $variantInventoryMetadata');

      // Dos filas son la MISMA variante si coinciden almacén, ubicación,
      // variante, opción y presentación. Los ids nulos (cache viejo que no
      // guardaba ubicación) se desempatan con los nombres ya resueltos.
      final claveFila = [
        variantInventoryMetadata['id_almacen'],
        variantInventoryMetadata['id_ubicacion'],
        variantInventoryMetadata['id_variante'],
        variantInventoryMetadata['id_opcion_variante'],
        variantInventoryMetadata['id_presentacion'],
        variantInventoryMetadata['ubicacion_nombre'] ?? '',
        variantInventoryMetadata['almacen_nombre'] ?? '',
      ].join('|');
      if (!vistos.add(claveFila)) {
        debugPrint(
          '♻️ Fila de inventario repetida ignorada ($claveFila): la misma '
          'variante ya venía en el detalle',
        );
        continue;
      }

      variants.add(
        ProductVariant(
          id: i + 1, // Generate sequential IDs
          nombre: variantName,
          precio: precio,
          cantidad: cantidadDisponible,
          descripcion:
              variantDescription.isNotEmpty ? variantDescription : null,
          inventoryMetadata: variantInventoryMetadata,
          reservadoCarnaval: reservadoCarnaval,
          enOrdenesCarnaval: enOrdenesCarnaval,
        ),
      );
    }

    return variants;
  }

  /// Extract inventory metadata from inventory item
  static Map<String, dynamic> _extractInventoryMetadata(
    Map<String, dynamic> inventoryItem,
  ) {
    final variante =
        inventoryItem['variante'] is Map
            ? Map<String, dynamic>.from(inventoryItem['variante'] as Map)
            : null;
    final presentacion =
        inventoryItem['presentacion'] is Map
            ? Map<String, dynamic>.from(inventoryItem['presentacion'] as Map)
            : null;
    final ubicacion =
        inventoryItem['ubicacion'] is Map
            ? Map<String, dynamic>.from(inventoryItem['ubicacion'] as Map)
            : null;

    /// `ubicacion` llegó a guardarse como String en caches offline viejos
    /// (y `_normalizeInventarioUbicaciones` documenta ese caso). Sin esto la
    /// fila se quedaba sin nombre de ubicación y la UI inventaba un almacén.
    final ubicacionTexto =
        inventoryItem['ubicacion'] is String
            ? (inventoryItem['ubicacion'] as String).trim()
            : null;
    final almacenTexto =
        inventoryItem['almacen'] is String
            ? (inventoryItem['almacen'] as String).trim()
            : null;

    return {
      'id_inventario': inventoryItem['id_inventario'],
      'id_variante': variante?['id'],
      'id_opcion_variante': variante?['opcion']?['id'],
      'id_presentacion': presentacion?['id'],
      'id_ubicacion': inventoryItem['id_ubicacion'] ?? ubicacion?['id'],
      'id_almacen': ubicacion?['almacen']?['id'],
      'sku_producto': inventoryItem['sku_producto'],
      'sku_ubicacion':
          inventoryItem['sku_ubicacion'] ?? ubicacion?['sku_codigo'],
      'cantidad_disponible': inventoryItem['cantidad_disponible'],
      'presentacion_nombre': presentacion?['denominacion']?.toString(),
      // En get_detalle_producto, `presentacion.cantidad` es el factor de la
      // presentación respecto a la unidad base (misma idea que factor_rel).
      'presentacion_factor_rel':
          (presentacion?['cantidad'] as num?)?.toDouble() ?? 1.0,
      'ubicacion_nombre':
          (() {
            for (final v in [
              inventoryItem['ubicacion_nombre'],
              inventoryItem['denominacion_ubicacion'],
              inventoryItem['ubicacion_label'],
              ubicacion?['denominacion'],
              ubicacionTexto,
            ]) {
              final s = v?.toString();
              if (s != null && s.isNotEmpty) return s;
            }
            return null;
          })(),
      'almacen_nombre':
          (() {
            for (final v in [
              inventoryItem['almacen_nombre'],
              inventoryItem['denominacion_almacen'],
              ubicacion?['almacen']?['denominacion'],
              almacenTexto,
            ]) {
              final s = v?.toString();
              if (s != null && s.isNotEmpty) return s;
            }
            return null;
          })(),
    };
  }

  /// Verifica si un producto es elaborado o servicio.
  ///
  /// Offline-aware: si el modo offline/full-offline está activo, no llama a
  /// Supabase (fallaría con `Failed host lookup` sin conexión); usa el
  /// mismo cache de `detalles_completos` que [getProductDetail].
  Future<bool> isProductElaborated(int productId) async {
    if (await _userPrefs.shouldUseLocalData()) {
      final offlineDetail = await _getProductDetailOffline(productId);
      return (offlineDetail?.esElaborado ?? false) ||
          (offlineDetail?.esServicio ?? false);
    }

    try {
      debugPrint(
        '🔍 Verificando si producto $productId es elaborado o servicio...',
      );

      final response =
          await _supabase
              .from('app_dat_producto')
              .select('es_elaborado,es_servicio')
              .eq('id', productId)
              .single();

      final isElaborated = response['es_elaborado'] ?? false;
      final isServicio = response['es_servicio'] ?? false;
      debugPrint(
        '🔍 Producto $productId - es_elaborado: $isElaborated, es_servicio: $isServicio',
      );
      debugPrint('🔍 Respuesta completa: $response');

      return isElaborated || isServicio;
    } catch (e) {
      debugPrint(
        '❌ Error verificando si producto $productId es elaborado/servicio: $e',
      );
      return false;
    }
  }

  /// Verifica si un producto es servicio (para diferenciar chip visual).
  /// Offline-aware: ver [isProductElaborated].
  Future<bool> isProductServicio(int productId) async {
    if (await _userPrefs.shouldUseLocalData()) {
      final offlineDetail = await _getProductDetailOffline(productId);
      return offlineDetail?.esServicio ?? false;
    }

    try {
      final response =
          await _supabase
              .from('app_dat_producto')
              .select('es_servicio')
              .eq('id', productId)
              .single();

      return response['es_servicio'] ?? false;
    } catch (e) {
      debugPrint('❌ Error verificando si producto $productId es servicio: $e');
      return false;
    }
  }

  /// Obtiene los ingredientes de un producto elaborado con su cantidad
  /// disponible actual **en unidades base**.
  ///
  /// FASE 7 P0 de `docs/PLAN_CONSUMO_INGREDIENTES_ELABORADOS_PRESENTACIONES.md`
  /// (§0 y §2-bis).
  ///
  /// Defecto que corrige: antes se leía UNA sola fila
  /// (`created_at DESC LIMIT 1`) y su `cantidad_final` cruda se devolvía como si
  /// fuera el total. Con Arroz (Unidad 2000 + Kilogramo 2000) eso da 2000 y el
  /// preorden bloquea una venta que necesita 6000 base, mientras el servidor
  /// (`fn_validar_ingredientes_elaborado`) la aprueba con 2.002.000.
  ///
  /// Ahora:
  ///  - `cantidad_disponible` = equivalente base =
  ///    Σ (cantidad_final × factor_rel) de las filas **vigentes** por
  ///    ubicación/variante/opción/presentación. Es lo que se compara contra
  ///    `cantidad_necesaria` (la receta viene en unidades base).
  ///  - `cantidad_disponible_fisica` = Σ cantidad_final sin factor (informativo).
  ///  - `desglose_presentaciones` = detalle por presentación para la UI.
  ///  - `unidad_medida` se rellena con el nombre de la presentación base cuando
  ///    la receta lo trae nulo (caso real: la receta de Arroz Moro).
  ///
  /// Las filas vigentes se piden al servidor con
  /// `fn_stock_producto_almacen_detalle` —la MISMA fuente que usa
  /// `fn_stock_producto_almacen` y con ella la validación del servidor— en vez
  /// de bajar el ledger completo: `app_dat_inventario_productos` tiene ~402k
  /// filas y hay productos con más de 7.900. El factor se aplica con
  /// `PresentacionCadenaLocal`, que replica `fn_presentaciones_producto`.
  ///
  /// Alcance: `idAlmacen` es el **almacén del TPV activo** (mismo origen que
  /// usa la venta: `app_dat_tpv.id_almacen` / `UserPreferencesService.getIdAlmacen()`).
  /// Se pasa tal cual a `fn_stock_producto_almacen_detalle(p_id_almacen)`, que
  /// es lo que hace el servidor al validar. Si es `null` (no se pudo resolver),
  /// se mide con todos los almacenes y cada ingrediente se etiqueta con
  /// [alcanceTodosLosAlmacenes] para no mentir. Parámetro opcional: la firma
  /// pública previa (`getProductIngredients(id)`) sigue funcionando.
  ///
  /// FALLBACK (no empeorar): si el ingrediente no tiene cadena de
  /// presentaciones o si la RPC falla, se devuelve el comportamiento anterior
  /// (una sola fila, la más reciente por `created_at`) etiquetado como
  /// [alcanceDesconocido].
  ///
  /// ⚠️ GATE DE RELEASE — NO PUBLICAR este cambio sin las Fases 0.5 + 1 + 3
  /// aplicadas en AMBOS proyectos. Con el descuento SQL actual
  /// (`fn_descontar_ingredientes_elaborado` con el `LEAST` mixto y
  /// `fn_registrar_venta` que RETORNA el error sin `RAISE`) permitir esta venta
  /// descuenta 2500 u + 2500 kg de Frijoles y deja el almacén saqueado (§0).
  /// Primero el SQL, después este APK.
  Future<List<Map<String, dynamic>>> getProductIngredients(
    int productId, {
    int? idAlmacen,
    bool exigirAlmacen = false,
  }) async {
    if (exigirAlmacen && idAlmacen == null) {
      throw StateError('No se pudo resolver el almacén del vendedor');
    }

    // Offline: misma regla que online — expandir elaborados anidados y
    // exigir receta completa. Sin receta / sin anidados sincronizados → bloqueo
    // (AGENTS.md). El stock se mide contra el cache local etiquetado.
    if (await _userPrefs.shouldUseLocalData()) {
      return _getProductIngredientsOfflineExpanded(
        productId,
        idAlmacen: idAlmacen,
        exigirAlmacen: exigirAlmacen,
      );
    }

    try {
      debugPrint(
        '🍽️ Obteniendo ingredientes (expandido) para producto: $productId',
      );

      final index = await _cargarRecetasOnlineParaExpandir(productId);
      // Raíz sin filas = servicio/elaborado sin BOM. El caller decide si
      // bloquear (elaborado) u omitir (servicio puro). No es lo mismo que
      // un anidado faltante.
      final raiz = index.recetas[productId];
      if (raiz == null || raiz.isEmpty) {
        debugPrint(
          '⚠️ No se encontraron ingredientes para el producto $productId',
        );
        return [];
      }
      final expand = expandirReceta(
        idProducto: productId,
        cantidad: 1,
        recetas: index.recetas,
        idsElaborados: index.elaborados,
        idsServicios: index.servicios,
      );
      if (expand.incompleto) {
        if (exigirAlmacen) {
          throw StateError(expand.motivo ?? 'Receta incompleta');
        }
        debugPrint('⚠️ Receta incompleta de $productId: ${expand.motivo}');
        return [];
      }
      if (expand.hojas.isEmpty) {
        debugPrint('⚠️ Sin hojas de receta para el producto $productId');
        return [];
      }

      final idsIngredientes =
          expand.hojas.map((h) => h.idIngrediente).toList(growable: false);
      final cadenas = await _cadenasDePresentaciones(idsIngredientes);
      final ingredients = <Map<String, dynamic>>[];

      for (final hoja in expand.hojas) {
        final idIngrediente = hoja.idIngrediente;
        double? cantidadDisponible;
        double? cantidadFisica;
        var desglose = const <Map<String, dynamic>>[];
        var unidadDePresentacion = '';
        var disponibleResuelto = false;
        var alcanceStock = ProductDetailService.alcanceDesconocido;
        int? almacenMedido;
        final meta = index.metaHojas[idIngrediente];
        final nombre =
            hoja.nombre ?? meta?['denominacion'] ?? 'Ingrediente desconocido';

        final cadena = cadenas[idIngrediente] ?? const <PresentacionLocal>[];
        unidadDePresentacion =
            PresentacionCadenaLocal.base(cadena)?.nombre ?? '';

        if (cadena.isNotEmpty) {
          final resuelto = await _disponibleBaseIngrediente(
            idIngrediente,
            cadena,
            idAlmacen,
          );
          if (resuelto != null) {
            disponibleResuelto = true;
            cantidadDisponible = resuelto.totalBase;
            cantidadFisica = resuelto.totalFisica;
            desglose = resuelto.desglose;
            almacenMedido = idAlmacen;
            alcanceStock =
                idAlmacen == null
                    ? ProductDetailService.alcanceTodosLosAlmacenes
                    : ProductDetailService.alcanceAlmacenTpv;
          }
        }

        if (!disponibleResuelto && exigirAlmacen) {
          throw StateError(
            'No se pudo verificar el ingrediente $nombre en el almacén $idAlmacen',
          );
        }
        if (!disponibleResuelto) {
          try {
            final inventoryResponse = await _supabase
                .from('app_dat_inventario_productos')
                .select('cantidad_final')
                .eq('id_producto', idIngrediente)
                .order('created_at', ascending: false)
                .limit(1);
            if (inventoryResponse.isNotEmpty) {
              cantidadDisponible =
                  (inventoryResponse.first['cantidad_final'] as num?)
                      ?.toDouble();
            }
          } catch (e) {
            debugPrint(
              '⚠️ Error inventario fallback ingrediente $idIngrediente: $e',
            );
          }
        }

        final unidadReceta = (hoja.unidad ?? '').trim();
        final unidadMostrada =
            unidadReceta.isNotEmpty ? unidadReceta : unidadDePresentacion;

        ingredients.add({
          'producto_id': idIngrediente,
          'producto_nombre': nombre,
          'cantidad_necesaria': hoja.cantidad,
          'cantidad_en_base': hoja.cantidadEnBase,
          'unidad_medida': unidadMostrada,
          'sku': meta?['sku'] ?? '',
          'imagen': meta?['imagen'],
          'cantidad_disponible': cantidadDisponible,
          'cantidad_disponible_fisica': cantidadFisica,
          'presentacion_base': unidadDePresentacion,
          'desglose_presentaciones': desglose,
          'id_almacen': almacenMedido,
          'alcance_stock': alcanceStock,
          'nivel_recursion': hoja.nivel,
        });
      }

      debugPrint(
        '✅ Receta expandida de $productId: ${ingredients.length} hoja(s)',
      );
      return ingredients;
    } catch (e) {
      debugPrint('❌ Error obteniendo ingredientes del producto $productId: $e');
      if (exigirAlmacen) rethrow;
      return [];
    }
  }

  /// Offline: expande BOM (elaborado→elaborado y servicio→elaborado) y mide
  /// stock contra el cache. Sin receta o anidado faltante → error si
  /// [exigirAlmacen], lista vacía si no.
  Future<List<Map<String, dynamic>>> _getProductIngredientsOfflineExpanded(
    int productId, {
    int? idAlmacen,
    required bool exigirAlmacen,
  }) async {
    final index = await _cargarRecetasOfflineParaExpandir(productId);
    final raiz = index.recetas[productId];
    if (raiz == null || raiz.isEmpty) {
      if (exigirAlmacen) {
        throw StateError(
          'No hay receta sincronizada para verificar el producto $productId',
        );
      }
      return const [];
    }
    final expand = expandirReceta(
      idProducto: productId,
      cantidad: 1,
      recetas: index.recetas,
      idsElaborados: index.elaborados,
      idsServicios: index.servicios,
    );
    if (expand.incompleto) {
      if (exigirAlmacen) {
        throw StateError(expand.motivo ?? 'Receta incompleta offline');
      }
      return const [];
    }
    if (expand.hojas.isEmpty) {
      if (exigirAlmacen) {
        throw StateError(
          'No hay receta sincronizada para verificar el producto $productId',
        );
      }
      return const [];
    }

    final out = <Map<String, dynamic>>[];
    for (final hoja in expand.hojas) {
      final stock = await _stockIngredienteOffline(hoja.idIngrediente);
      out.add({
        'producto_id': hoja.idIngrediente,
        'producto_nombre':
            hoja.nombre ??
            index.metaHojas[hoja.idIngrediente]?['denominacion'] ??
            'Ingrediente desconocido',
        'cantidad_necesaria': hoja.cantidad,
        'cantidad_en_base': hoja.cantidadEnBase,
        'unidad_medida': hoja.unidad ?? '',
        'sku': index.metaHojas[hoja.idIngrediente]?['sku'] ?? '',
        'cantidad_disponible': stock ?? 0.0,
        'presentacion_base': hoja.unidad ?? '',
        'desglose_presentaciones': const <Map<String, dynamic>>[],
        'id_almacen': idAlmacen,
        'alcance_stock': ProductDetailService.alcanceCacheOffline,
        'nivel_recursion': hoja.nivel,
      });
    }
    return out;
  }

  Future<double?> _stockIngredienteOffline(int idProducto) async {
    final entrada = await _detalleCompletoOffline(idProducto);
    if (entrada != null) {
      final inv = entrada.detalle['inventario'];
      if (inv is List && inv.isNotEmpty) {
        var sum = 0.0;
        for (final raw in inv) {
          if (raw is! Map) continue;
          sum += (raw['cantidad_disponible'] as num?)?.toDouble() ?? 0.0;
        }
        return sum;
      }
      if (entrada.fallbackStock != null) return entrada.fallbackStock;
    }
    // Fallback: cantidad del listado en catálogo offline.
    final offline = await _userPrefs.getOfflineData();
    final products = offline?['products'];
    if (products is! Map) return null;
    for (final categoryProducts in products.values) {
      if (categoryProducts is! List) continue;
      for (final prod in categoryProducts) {
        if (prod is! Map) continue;
        final id = (prod['id'] as num?)?.toInt();
        if (id != idProducto) continue;
        return (prod['cantidad'] as num?)?.toDouble();
      }
    }
    return null;
  }

  /// Factor (cantidad en unidades base) de cada presentación pedida.
  ///
  /// `app_dat_producto_presentacion.id` → `cantidad`. Es lo que convierte una
  /// cantidad de receta capturada en gramos a unidades base del ingrediente.
  /// Sin presentación no hay consulta: devuelve vacío y el llamador mide en base.
  Future<Map<int, double>> _factoresDePresentacion(
    Iterable<int?> idsPresentacion,
  ) async {
    final ids = idsPresentacion.whereType<int>().toSet();
    if (ids.isEmpty) return const {};

    try {
      final rows = await _supabase
          .from('app_dat_producto_presentacion')
          .select('id, cantidad')
          .inFilter('id', ids.toList());

      final factores = <int, double>{};
      for (final row in rows) {
        final id = (row['id'] as num?)?.toInt();
        final cantidad = (row['cantidad'] as num?)?.toDouble();
        if (id != null && cantidad != null) factores[id] = cantidad;
      }
      return factores;
    } catch (e) {
      // Sin factores la receta se mide en base: es el comportamiento anterior,
      // no se rompe la venta por un fallo de esta consulta.
      debugPrint('⚠️ No se pudieron leer los factores de presentación: $e');
      return const {};
    }
  }

  Future<({
    Map<int, List<Map<String, dynamic>>> recetas,
    Set<int> elaborados,
    Set<int> servicios,
    Map<int, Map<String, dynamic>> metaHojas,
  })> _cargarRecetasOnlineParaExpandir(int rootId) async {
    final recetas = <int, List<Map<String, dynamic>>>{};
    final elaborados = <int>{};
    final servicios = <int>{};
    final metaHojas = <int, Map<String, dynamic>>{};
    final pendientes = <int>{rootId};

    while (pendientes.isNotEmpty) {
      final id = pendientes.first;
      pendientes.remove(id);
      if (recetas.containsKey(id)) continue;

      final response = await _supabase
          .from('app_dat_producto_ingredientes')
          .select('''
            cantidad_necesaria,
            unidad_medida,
            id_presentacion,
            id_ingrediente,
            app_dat_producto!app_dat_producto_ingredientes_ingrediente_fkey(
              id,
              denominacion,
              sku,
              imagen,
              es_elaborado,
              es_servicio
            )
          ''')
          .eq('id_producto_elaborado', id);

      // Factor de la presentación de cada línea: la receta puede estar capturada
      // en gramos y el inventario se mide en unidades base del ingrediente.
      final factoresPres = await _factoresDePresentacion([
        for (final item in response)
          (item['id_presentacion'] as num?)?.toInt(),
      ]);

      final filas = <Map<String, dynamic>>[];
      for (final item in response) {
        final producto =
            item['app_dat_producto'] as Map<String, dynamic>? ?? {};
        final idIng = (item['id_ingrediente'] as num?)?.toInt();
        if (idIng == null) continue;
        final esElab = producto['es_elaborado'] == true;
        final esServ = producto['es_servicio'] == true;
        if (esElab) {
          elaborados.add(idIng);
          if (!recetas.containsKey(idIng)) pendientes.add(idIng);
        } else if (esServ) {
          // Servicio como ingrediente: se expande solo si tiene receta;
          // se encola para averiguarlo. Sin receta no consume nada.
          servicios.add(idIng);
          if (!recetas.containsKey(idIng)) pendientes.add(idIng);
        } else {
          metaHojas[idIng] = {
            'denominacion': producto['denominacion'],
            'sku': producto['sku'],
            'imagen': producto['imagen'],
          };
        }
        final idPres = (item['id_presentacion'] as num?)?.toInt();
        final cantidadReceta =
            (item['cantidad_necesaria'] as num?)?.toDouble() ?? 0.0;
        filas.add({
          'producto_id': idIng,
          'id_ingrediente': idIng,
          'cantidad_necesaria': cantidadReceta,
          'unidad_medida': item['unidad_medida'],
          'id_presentacion': idPres,
          'cantidad_en_base': cantidadReceta * (factoresPres[idPres] ?? 1.0),
          'producto_nombre': producto['denominacion'],
          'es_elaborado': esElab,
        });
      }
      recetas[id] = filas;
    }

    return (
      recetas: recetas,
      elaborados: elaborados,
      servicios: servicios,
      metaHojas: metaHojas,
    );
  }

  Future<({
    Map<int, List<Map<String, dynamic>>> recetas,
    Set<int> elaborados,
    Set<int> servicios,
    Map<int, Map<String, dynamic>> metaHojas,
  })> _cargarRecetasOfflineParaExpandir(int rootId) async {
    final recetas = <int, List<Map<String, dynamic>>>{};
    final elaborados = <int>{};
    final servicios = <int>{};
    final metaHojas = <int, Map<String, dynamic>>{};

    final offline = await _userPrefs.getOfflineData();
    final products = offline?['products'];
    final catalogFlags = <int, bool>{}; // id → es_elaborado
    final catalogRecipes = <int, List<Map<String, dynamic>>>{};

    if (products is Map) {
      for (final categoryProducts in products.values) {
        if (categoryProducts is! List) continue;
        for (final prod in categoryProducts) {
          if (prod is! Map) continue;
          final id = (prod['id'] as num?)?.toInt();
          if (id == null) continue;
          final esElab = prod['es_elaborado'] == true;
          if (prod['es_servicio'] == true) servicios.add(id);
          catalogFlags[id] = esElab;
          if (esElab) elaborados.add(id);
          final detalle = prod['detalles_completos'];
          if (detalle is Map && detalle['ingredientes'] is List) {
            final filas = <Map<String, dynamic>>[];
            for (final raw in detalle['ingredientes'] as List) {
              if (raw is! Map) continue;
              final ing = Map<String, dynamic>.from(raw);
              final idIng =
                  (ing['producto_id'] as num?)?.toInt() ??
                  (ing['id_ingrediente'] as num?)?.toInt();
              if (idIng == null) continue;
              filas.add({
                'producto_id': idIng,
                'id_ingrediente': idIng,
                'cantidad_necesaria': ing['cantidad_necesaria'] ?? 0,
                // El snapshot offline lo trae cuando la receta tiene
                // presentación; si no, la cantidad se mide en base.
                'cantidad_en_base':
                    ing['cantidad_en_base'] ?? ing['cantidad_necesaria'],
                'unidad_medida':
                    ing['unidad_medida'] ?? ing['presentacion_base'],
                'producto_nombre':
                    ing['producto_nombre'] ?? ing['nombre_ingrediente'],
              });
              metaHojas[idIng] = {
                'denominacion':
                    ing['producto_nombre'] ?? ing['nombre_ingrediente'],
                'sku': ing['sku'],
              };
            }
            if (filas.isNotEmpty) catalogRecipes[id] = filas;
          }
        }
      }
    }

    final cachedRecipes = await ProductRecipeCacheService().loadRecipes({
      rootId,
      ...elaborados,
      ...servicios,
    });
    for (final e in cachedRecipes.entries) {
      catalogRecipes.putIfAbsent(e.key, () => e.value);
      elaborados.add(e.key);
    }

    // BFS: asegurar recetas de elaborados y servicios anidados referenciados.
    final pendientes = <int>{rootId};
    final vistos = <int>{};
    while (pendientes.isNotEmpty) {
      final id = pendientes.first;
      pendientes.remove(id);
      if (!vistos.add(id)) continue;
      final filas = catalogRecipes[id];
      if (filas == null) continue;
      recetas[id] = filas;
      for (final fila in filas) {
        final idIng =
            (fila['producto_id'] as num?)?.toInt() ??
            (fila['id_ingrediente'] as num?)?.toInt();
        if (idIng == null) continue;
        final esElab =
            catalogFlags[idIng] == true || elaborados.contains(idIng);
        if (esElab) {
          elaborados.add(idIng);
          if (!vistos.contains(idIng)) pendientes.add(idIng);
        } else if (servicios.contains(idIng) &&
            !vistos.contains(idIng) &&
            catalogRecipes.containsKey(idIng)) {
          // Servicio como ingrediente: solo se expande si el catálogo
          // offline tiene su receta; sin ella no consume nada.
          pendientes.add(idIng);
        }
      }
    }

    // Si el raíz solo está en recipe cache:
    if (!recetas.containsKey(rootId) && catalogRecipes.containsKey(rootId)) {
      recetas[rootId] = catalogRecipes[rootId]!;
    }

    return (
      recetas: recetas,
      elaborados: elaborados,
      servicios: servicios,
      metaHojas: metaHojas,
    );
  }

  /// Cadena de presentaciones de cada ingrediente, en UNA sola consulta.
  ///
  /// Devuelve solo los ingredientes con cadena utilizable; los que falten usan
  /// el fallback de [getProductIngredients].
  Future<Map<int, List<PresentacionLocal>>> _cadenasDePresentaciones(
    List<int> idsIngredientes,
  ) async {
    final out = <int, List<PresentacionLocal>>{};
    if (idsIngredientes.isEmpty) return out;

    try {
      final response = await _supabase
          .from('app_dat_producto_presentacion')
          .select('''
            id,
            id_producto,
            cantidad,
            es_base,
            presentacion:app_nom_presentacion!inner(
              id,
              denominacion,
              sku_codigo
            )
          ''')
          .inFilter('id_producto', idsIngredientes);

      final crudasPorProducto = <int, List<Map<String, dynamic>>>{};
      for (final raw in response) {
        final fila = Map<String, dynamic>.from(raw);
        final idProducto = (fila['id_producto'] as num?)?.toInt();
        if (idProducto == null) continue;
        (crudasPorProducto[idProducto] ??= []).add(fila);
      }

      for (final entry in crudasPorProducto.entries) {
        // Misma cascada que `fn_presentaciones_producto` (base, orden y
        // factor_rel), sin duplicarla aquí.
        final cadena = PresentacionCadenaLocal.resolverDesdeCrudas(entry.value);
        if (cadena.isNotEmpty) out[entry.key] = cadena;
      }
    } catch (e) {
      debugPrint('⚠️ Error obteniendo cadenas de presentaciones: $e');
    }
    return out;
  }

  /// Equivalente base de un ingrediente = Σ (cantidad_final × factor_rel).
  ///
  /// Las filas vigentes (una por ubicación/variante/opción/presentación, la de
  /// mayor `id`, con `cantidad_final > 0`) las devuelve
  /// `fn_stock_producto_almacen_detalle`, la misma fuente que
  /// `fn_stock_producto_almacen` usa para validar.
  ///
  /// [idAlmacen] acota al almacén del TPV (lo mismo que valida el servidor); si
  /// es `null`, la RPC suma todos los almacenes.
  ///
  /// Punto de cambio reservado: si la Fase 5 decide alcance «tienda», `p_alcance`
  /// debe propagarse aquí (hoy la RPC solo acepta `p_id_almacen`).
  ///
  /// Devuelve `null` si la RPC falla; el llamador cae al comportamiento previo.
  Future<
    ({
      double totalBase,
      double totalFisica,
      List<Map<String, dynamic>> desglose,
    })?
  >
  _disponibleBaseIngrediente(
    int idIngrediente,
    List<PresentacionLocal> cadena,
    int? idAlmacen,
  ) async {
    try {
      final response = await _supabase.rpc(
        'fn_stock_producto_almacen_detalle',
        params: {'p_id_producto': idIngrediente, 'p_id_almacen': idAlmacen},
      );

      final filas =
          response is List
              ? response
                  .whereType<Map>()
                  .map((e) => Map<String, dynamic>.from(e))
                  .toList()
              : <Map<String, dynamic>>[];

      final factorPorPresentacion = <int, double>{
        for (final p in cadena) p.idPresentacion: p.factorRel,
      };

      var totalBase = 0.0;
      var totalFisica = 0.0;
      final desglose = <Map<String, dynamic>>[];

      for (final fila in filas) {
        final cantidad = (fila['cantidad_final'] as num?)?.toDouble() ?? 0.0;
        // La RPC ya filtra `> 0`; defensivo, igual que el SQL.
        if (cantidad <= 0) continue;

        final idPresentacion = (fila['id_presentacion'] as num?)?.toInt();
        // Igual que el SQL: COALESCE(factor_rel, 1) si la presentación no
        // aparece en la cadena conocida.
        final factor =
            idPresentacion == null
                ? 1.0
                : (factorPorPresentacion[idPresentacion] ?? 1.0);

        totalFisica += cantidad;
        totalBase += cantidad * factor;

        desglose.add({
          'id_presentacion': idPresentacion,
          'presentacion': _nombrePresentacion(cadena, idPresentacion),
          'cantidad_final': cantidad,
          'factor_rel': factor,
          'equivalente_base': FormatoPresentacion.redondear(cantidad * factor),
        });
      }

      return (
        totalBase: FormatoPresentacion.redondear(totalBase),
        totalFisica: FormatoPresentacion.redondear(totalFisica),
        desglose: desglose,
      );
    } catch (e) {
      debugPrint(
        '⚠️ fn_stock_producto_almacen_detalle falló para ingrediente '
        '$idIngrediente: $e',
      );
      return null;
    }
  }

  /// Nombre de la presentación de la cadena por el id de la fila de inventario.
  String _nombrePresentacion(
    List<PresentacionLocal> cadena,
    int? idPresentacion,
  ) {
    if (idPresentacion == null) return '';
    for (final p in cadena) {
      if (p.idPresentacion == idPresentacion) return p.nombre;
    }
    return '';
  }

  /// Muestra un diálogo con los ingredientes del producto elaborado
  static void showIngredientsPreview(
    BuildContext context,
    List<Map<String, dynamic>> ingredients,
    String productName,
  ) {
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: Row(
            children: [
              Icon(Icons.restaurant_menu, color: Colors.orange[600], size: 24),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Ingredientes - $productName',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: double.maxFinite,
            child:
                ingredients.isEmpty
                    ? const Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.info_outline, size: 48, color: Colors.grey),
                        SizedBox(height: 16),
                        Text(
                          'No se encontraron ingredientes para este producto',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.grey),
                        ),
                      ],
                    )
                    : ListView.builder(
                      shrinkWrap: true,
                      itemCount: ingredients.length,
                      itemBuilder: (context, index) {
                        final ingredient = ingredients[index];
                        final nombre =
                            ingredient['producto_nombre'] ??
                            'Ingrediente desconocido';
                        final cantidadNecesaria =
                            (ingredient['cantidad_necesaria'] as num?)?.toDouble() ??
                            0.0;
                        // Para comparar con el stock: unidades base, no la
                        // unidad capturada (30 g son 0.075 unidades base).
                        final cantidadNecesariaBase =
                            (ingredient['cantidad_en_base'] as num?)?.toDouble() ??
                            cantidadNecesaria;
                        final unidadReceta =
                            (ingredient['unidad_medida'] as String?)?.trim();
                        final unidad =
                            (unidadReceta == null || unidadReceta.isEmpty)
                                ? (ingredient['presentacion_base'] as String? ??
                                    '')
                                : unidadReceta;
                        final cantidadDisponible =
                            (ingredient['cantidad_disponible'] as num?)
                                ?.toDouble();

                        // FASE 7 P0 + fase 4-bis: la comparación es base vs base
                        // (`cantidad_disponible` es el equivalente base y
                        // `cantidadNecesariaBase` es la receta convertida).
                        final bool tieneSuficiente =
                            cantidadDisponible != null &&
                            cantidadDisponible >= cantidadNecesariaBase;
                        final Color statusColor =
                            cantidadDisponible == null
                                ? Colors.grey
                                : (tieneSuficiente ? Colors.green : Colors.red);

                        return Card(
                          margin: const EdgeInsets.symmetric(vertical: 4),
                          child: ListTile(
                            leading: CircleAvatar(
                              backgroundColor: statusColor.withOpacity(0.2),
                              child: Icon(
                                Icons.inventory_2,
                                color: statusColor,
                                size: 20,
                              ),
                            ),
                            title: Text(
                              nombre,
                              style: const TextStyle(
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Necesario: $cantidadNecesaria $unidad',
                                  style: TextStyle(color: Colors.grey[600]),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  cantidadDisponible != null
                                      ? 'Disponible: ${cantidadDisponible.toStringAsFixed(2)} $unidad'
                                      : 'Disponible: Sin datos',
                                  style: TextStyle(
                                    color: statusColor,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                            trailing:
                                cantidadDisponible != null
                                    ? Icon(
                                      tieneSuficiente
                                          ? Icons.check_circle
                                          : Icons.warning,
                                      color: statusColor,
                                      size: 20,
                                    )
                                    : null,
                          ),
                        );
                      },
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

  /// Obtener presentaciones de un producto específico
  Future<List<ProductPresentation>> getProductPresentations(
    int productId,
  ) async {
    try {
      debugPrint('🔍 Obteniendo presentaciones para producto ID: $productId');

      final response = await _supabase
          .from('app_dat_producto_presentacion')
          .select('''
            id,
            id_producto,
            id_presentacion,
            cantidad,
            es_base,
            presentacion:app_nom_presentacion!inner(
              id,
              denominacion,
              descripcion,
              sku_codigo,
              es_fraccionable
            )
          ''')
          .eq('id_producto', productId)
          .order('es_base', ascending: false); // Presentación base primero

      debugPrint('📦 Respuesta presentaciones: $response');

      if (response.isEmpty) {
        debugPrint(
          '⚠️ No se encontraron presentaciones para el producto $productId',
        );
        return [];
      }

      final presentations =
          response.map((item) {
            debugPrint('🔄 Procesando presentación: $item');
            return ProductPresentation.fromJson(item);
          }).toList();

      debugPrint('✅ Se cargaron ${presentations.length} presentaciones');
      for (var presentation in presentations) {
        debugPrint(
          '📋 Presentación: ${presentation.presentacion.denominacion}, Cantidad: ${presentation.cantidad}, Es Base: ${presentation.esBase}',
        );
      }

      return presentations;
    } catch (e, stackTrace) {
      debugPrint('❌ Error obteniendo presentaciones: $e');
      debugPrint('📍 Stack trace: $stackTrace');
      return [];
    }
  }
}
