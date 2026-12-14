import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/product.dart';
import '../utils/precio_efectivo.dart';
import '../utils/rpc_disponible.dart';
import 'price_list_cache_service.dart';
import 'user_preferences_service.dart';
import 'supabase_retry_helper.dart';
import 'offline_database_service.dart';
import 'product_detail_service.dart';

class ProductService {
  static final ProductService _instance = ProductService._internal();
  factory ProductService() => _instance;
  ProductService._internal();

  final SupabaseClient _supabase = Supabase.instance.client;
  final UserPreferencesService _preferencesService = UserPreferencesService();

  /// Fetch products by category from Supabase and group them by subcategory.
  /// [forceLocal]: UI full-offline / offline debe forzar SQLite aunque el flag
  /// `offline_mode` esté temporalmente en false durante un sync explícito.
  Future<Map<String, List<Product>>> getProductsByCategory(
    int categoryId, {
    bool forceLocal = false,
  }) async {
    final useLocal =
        forceLocal || await _preferencesService.isOfflineModeEnabled();
    if (useLocal) {
      return _getProductsByCategoryLocal(categoryId);
    }

    try {
      // Get store ID from preferences
      final workerProfile = await _preferencesService.getWorkerProfile();
      final idTienda = workerProfile['idTienda'] as int?;
      final idTpv = workerProfile['idTpv'] as int?;

      if (idTienda == null) {
        throw Exception(
          'No se encontró el ID de la tienda en las preferencias',
        );
      }

      debugPrint(
        '🏪 Obteniendo productos para categoría ID: $categoryId, tienda ID: $idTienda tpv: $idTpv',
      );

      // Call the RPC function to get products by category
      // F2: la v4 devuelve `origen_precio`/`precio_lista_cup` del TPV, así que la
      // tarjeta no depende de la caché. Si el proyecto no tiene la v4, se usa la
      // v3 (y `aplicarListaAProducto` resuelve con la caché como antes).
      final response = await withNetworkRetry(
        () async {
          try {
            return await _supabase.rpc(
              'get_productos_by_categoria_tpv_search_meta_v4',
              params: {
                'id_categoria_param': categoryId,
                'id_tienda_param': idTienda,
                'id_tpv_param': idTpv,
                'solo_disponibles_param': false,
                'text_search': null,
              },
            );
          } catch (e) {
            if (!esRpcNoDisponible(e)) rethrow;
            debugPrint(
              '⚠️ catálogo v4 no disponible ($e). Se usa la v3.',
            );
            return await _supabase.rpc(
              'get_productos_by_categoria_tpv_search_meta_v3',
              params: {
                'id_categoria_param': categoryId,
                'id_tienda_param': idTienda,
                'id_tpv_param': idTpv,
                'solo_disponibles_param': false,
                'text_search': null,
              },
            );
          }
        },
        description: 'Cargar productos por categoría',
      );

      if (response == null) {
        throw Exception('No se recibieron datos de productos');
      }

      // Catálogo dual: a los productos de barra se suman los platos de las
      // cocinas ligadas a este TPV. Un plato que se cocina en la "Cocina
      // caliente" no tiene inventario en el almacén de la barra, así que la
      // consulta de arriba no lo ve.
      final productosCocina = await _fetchProductosCocina(
        categoryId: categoryId,
        idTienda: idTienda,
        idTpv: idTpv,
      );

      final List<dynamic> todos = _unirCatalogos(response, productosCocina);

      debugPrint(
        '📦 Respuesta de productos: ${response.length} de barra + '
        '${productosCocina.length} de cocina = ${todos.length} '
        '(${response.length + productosCocina.length - todos.length} deduplicados)',
      );

      // Check if response is empty
      if (todos.isEmpty) {
        debugPrint('📭 No hay productos en esta categoría');
        throw Exception('No hay productos disponibles en esta categoría');
      }

      debugPrint('🔍 Estructura de respuesta: ${todos[0]}');

      // Lista de precios del TPV: una sola lectura local por carga de
      // catálogo (nunca una consulta por producto). El CUP ya viene del
      // servidor; aquí solo se sustituye la base.
      final listaTpv = await PriceListCacheService().leer();

      // Group products by subcategory_nombre
      final Map<String, List<Product>> productsBySubcategory = {};

      for (final item in todos) {
        final productData = item as Map<String, dynamic>;
        debugPrint('📝 Procesando producto: ${productData['denominacion']}');

        // Extract subcategory name
        final subcategoryName =
            productData['subcategoria_nombre'] as String? ?? 'General';

        // Convert Supabase response to Product model
        final product = aplicarListaAProducto(
          _convertSupabaseToProduct(productData),
          listaTpv,
        );
        if (!product.disponibleParaVenta) continue;

        // Group by subcategory
        if (!productsBySubcategory.containsKey(subcategoryName)) {
          productsBySubcategory[subcategoryName] = [];
        }
        productsBySubcategory[subcategoryName]!.add(product);
      }

      debugPrint('✅ Productos agrupados por subcategoría:');
      productsBySubcategory.forEach((subcategory, products) {
        debugPrint('   📂 $subcategory: ${products.length} productos');
      });

      return productsBySubcategory;
    } catch (e, stackTrace) {
      debugPrint('❌ Error obteniendo productos: $e');
      debugPrint('❌ Stack trace: $stackTrace');
      rethrow;
    }
  }

  /// Productos de una categoría desde SQLite (sin cargar todo el catálogo).
  Future<Map<String, List<Product>>> _getProductsByCategoryLocal(
    int categoryId,
  ) async {
    final rows = await OfflineDatabaseService().getProductsByCategory(
      categoryId.toString(),
    );

    if (rows.isEmpty) {
      // Fallback: mapa completo por si category_id no coincide en filas antiguas
      final offlineData = await _preferencesService.getOfflineData();
      final productsData = offlineData?['products'];
      if (productsData is Map) {
        final categoryProducts = productsData[categoryId.toString()];
        if (categoryProducts is List && categoryProducts.isNotEmpty) {
          return _groupOfflineProductMaps(
            categoryProducts
                .map((e) => Map<String, dynamic>.from(e as Map))
                .toList(),
          );
        }
      }
      debugPrint('⚠️ No hay productos locales para categoría $categoryId');
      return {};
    }

    return _groupOfflineProductMaps(rows);
  }

  Future<Map<String, List<Product>>> _groupOfflineProductMaps(
    List<Map<String, dynamic>> categoryProducts,
  ) async {
    final listaTpv = await PriceListCacheService().leer();
    final products = <String, List<Product>>{};
    for (final prodData in categoryProducts) {
      final subcategory = prodData['subcategoria'] as String? ?? 'General';
      final precioUsd = ProductDetailService.precioUsdDeProductoCache(prodData);
      final product = aplicarListaAProducto(
        Product(
        id: (prodData['id'] as num?)?.toInt() ?? 0,
        denominacion: prodData['denominacion'] as String? ?? 'Sin nombre',
        descripcion: prodData['descripcion'] as String?,
        sku: prodData['sku'] as String?,
        foto: prodData['foto'] as String?,
        precio: (prodData['precio'] as num?)?.toDouble() ?? 0.0,
        precioUsd: precioUsd,
        origenPrecioUsd: precioUsd == null ? null : 'general',
        cantidad: prodData['cantidad'] as num? ?? 0,
        categoria: prodData['categoria'] as String? ?? '',
        esRefrigerado: prodData['es_refrigerado'] as bool? ?? false,
        esFragil: prodData['es_fragil'] as bool? ?? false,
        esPeligroso: prodData['es_peligroso'] as bool? ?? false,
        esVendible: prodData['es_vendible'] as bool? ?? true,
        esComprable: prodData['es_comprable'] as bool? ?? true,
        esInventariable: prodData['es_inventariable'] as bool? ?? true,
        esPorLotes: prodData['es_por_lotes'] as bool? ?? false,
        esElaborado: prodData['es_elaborado'] as bool? ?? false,
        esServicio: prodData['es_servicio'] as bool? ?? false,
        esPaquete: prodData['es_paquete'] as bool? ?? false,
        reservadoCarnaval: prodData['reservado_carnaval'] as num? ?? 0,
        ilimitado: prodData['ilimitado'] as bool? ?? false,
        idCocina: (prodData['id_cocina'] as num?)?.toInt(),
        modoElaboracion: prodData['modo_elaboracion'] as String?,
        stockEquivalenteBase: prodData['stock_equivalente_base'] as num?,
        variantes: [],
        ),
        listaTpv,
      );
      if (product.disponibleParaVenta) {
        products.putIfAbsent(subcategory, () => []).add(product);
      }
    }
    return products;
  }

  /// Global product search by text (denominacion/descripcion) with optional category filter.
  Future<List<Product>> searchProducts({
    required String query,
    int? categoryId,
    bool soloDisponibles = false,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return [];

    try {
      final workerProfile = await _preferencesService.getWorkerProfile();
      final idTienda = workerProfile['idTienda'] as int?;
      final idTpv = workerProfile['idTpv'] as int?;

      if (idTienda == null || idTpv == null) {
        throw Exception('No se encontraron IDs de tienda/TPV en preferencias');
      }

      debugPrint(
        '🔎 Buscando productos: "$trimmed" tienda: $idTienda tpv: $idTpv cat: $categoryId',
      );

      final response = await withNetworkRetry(
        () async {
          try {
            return await _supabase.rpc(
              'get_productos_by_categoria_tpv_search_meta_v4',
              params: {
                'id_categoria_param': categoryId,
                'id_tienda_param': idTienda,
                'id_tpv_param': idTpv,
                'solo_disponibles_param': soloDisponibles,
                'text_search': trimmed,
              },
            );
          } catch (e) {
            if (!esRpcNoDisponible(e)) rethrow;
            debugPrint('⚠️ búsqueda v4 no disponible ($e). Se usa la v3.');
            return await _supabase.rpc(
              'get_productos_by_categoria_tpv_search_meta_v3',
              params: {
                'id_categoria_param': categoryId,
                'id_tienda_param': idTienda,
                'id_tpv_param': idTpv,
                'solo_disponibles_param': soloDisponibles,
                'text_search': trimmed,
              },
            );
          }
        },
        description: 'Buscar productos',
      );

      if (response == null) return [];

      // Catálogo dual también en la búsqueda: si el vendedor busca "bistec"
      // debe encontrarlo aunque se cocine en otra estación.
      final productosCocina = await _fetchProductosCocina(
        categoryId: categoryId,
        idTienda: idTienda,
        idTpv: idTpv,
        textSearch: trimmed,
        soloDisponibles: soloDisponibles,
      );

      final listaTpv = await PriceListCacheService().leer();
      final results =
          _unirCatalogos(response as List, productosCocina)
              .map(
                (item) => aplicarListaAProducto(
                  _convertSupabaseToProduct(item as Map<String, dynamic>),
                  listaTpv,
                ),
              )
              .where((product) => product.disponibleParaVenta)
              .toList();

      debugPrint('✅ Resultados búsqueda: ${results.length}');
      return results;
    } catch (e, stack) {
      debugPrint('❌ Error en búsqueda global: $e');
      debugPrint('❌ Stack trace: $stack');
      rethrow;
    }
  }

  /// Une el catálogo de barra con el de cocina, sin duplicados.
  ///
  /// Las dos RPC pueden devolver el MISMO producto: la de barra lista todo lo
  /// que tiene ficha de inventario en el almacén del TPV (aunque su stock sea
  /// 0), y la de cocina lista los platos cuyo stock de barra es 0. Un plato que
  /// pasó por la barra y se agotó cumple las dos condiciones.
  ///
  /// Gana la versión de COCINA: si el plato se puede cocinar, lo que importa es
  /// su disponibilidad por receta, no el cero de la barra. Al revés el vendedor
  /// vería el plato como agotado teniendo materia prima de sobra.
  List<dynamic> _unirCatalogos(List<dynamic> barra, List<dynamic> cocina) {
    final idsCocina = <int>{};
    for (final item in cocina) {
      final id = (item as Map)['id_producto'];
      if (id is int) idsCocina.add(id);
    }

    final resultado = <dynamic>[];
    for (final item in barra) {
      final id = (item as Map)['id_producto'];
      if (id is int && idsCocina.contains(id)) continue;
      resultado.add(item);
    }
    resultado.addAll(cocina);
    return resultado;
  }

  /// Platos que este TPV puede vender por vía de cocina.
  ///
  /// Llama a `fn_productos_cocina_tpv`, que devuelve las mismas columnas que el
  /// catálogo de barra para poder concatenar sin transformar nada.
  ///
  /// Ante cualquier error devuelve lista vacía en lugar de propagar: si la
  /// tienda no usa cocinas o el `09` todavía no está aplicado, el catálogo de
  /// barra debe seguir funcionando igual.
  Future<List<dynamic>> _fetchProductosCocina({
    required int? categoryId,
    required int idTienda,
    required int? idTpv,
    String? textSearch,
    bool soloDisponibles = false,
  }) async {
    if (idTpv == null) return const [];

    try {
      final response = await _supabase.rpc(
        'fn_productos_cocina_tpv',
        params: {
          'id_categoria_param': categoryId,
          'id_tienda_param': idTienda,
          'id_tpv_param': idTpv,
          'text_search': textSearch,
          'solo_disponibles_param': soloDisponibles,
        },
      );

      if (response is List) return response;
      return const [];
    } catch (e) {
      debugPrint('⚠️ Catálogo de cocina no disponible: $e');
      return const [];
    }
  }

  /// Convert Supabase product response to Product model
  Product _convertSupabaseToProduct(Map<String, dynamic> data) {
    final metadata = data['metadata'] as Map<String, dynamic>?;
    final reservadoCarnaval =
        (metadata?['reservado_carnaval'] as num?) ??
        (data['reservado_carnaval'] as num?) ??
        0;
    final stockDisponible = (data['stock_disponible'] as num?) ?? 0;
    final enOrdenesCarnaval =
        (metadata?['en_ordenes_carnaval'] as num?) ??
        (data['en_ordenes_carnaval'] as num?) ??
        0;

    // F2 puede devolver ya el precio de la lista del TPV. Si viene, manda el
    // servidor; si no, `aplicarListaAProducto` lo resuelve desde la caché.
    final origenServidor =
        (data['origen_precio'] ?? metadata?['origen_precio'])?.toString();
    final precioListaCup = _numPositivo(
      data['precio_lista_cup'] ?? metadata?['precio_lista_cup'],
    );
    final precioListaUsd = _numPositivo(
      data['precio_lista_usd'] ?? metadata?['precio_lista_usd'],
    );
    final idLista = _entero(
      data['id_lista'] ?? metadata?['id_lista'],
    );
    final precioGeneralCup =
        ((data['precio_actual'] as num?) ?? (data['precio_venta'] as num?))
            ?.toDouble();
    final usaLista = origenServidor == 'lista' && precioListaCup != null;

    return Product(
      id: data['id_producto'] as int? ?? 0,
      denominacion: data['denominacion'] as String? ?? 'Sin nombre',
      descripcion: data['descripcion'] as String?,
      sku: data['sku'] as String?,
      foto:
          data['imagen'] ??
          _generateProductImage(data['denominacion'] as String? ?? 'producto'),
      precio: usaLista
          ? precioListaCup!
          : (precioGeneralCup ?? 0.0),
      precioUsd: usaLista ? precioListaUsd : null,
      precioGeneralCup: precioGeneralCup,
      precioCup: usaLista ? precioListaCup : null,
      origenPrecio: usaLista ? 'lista' : origenServidor,
      idLista: usaLista ? idLista : null,
      cantidad:
          data['tiene_stock']
              ? stockDisponible
              : 0, // Preserve original type (int or double)
      esRefrigerado: data['es_refrigerado'] as bool? ?? false,
      esFragil: data['es_fragil'] as bool? ?? false,
      esPeligroso: false, // Default value
      esVendible: data['es_vendible'] as bool? ?? true,
      esComprable: true, // Default value
      esInventariable: true, // Default value
      esPorLotes: data['es_por_lotes'] as bool? ?? false,
      esElaborado:
          (metadata != null && metadata['es_elaborado'] != null)
              ? metadata['es_elaborado'] as bool
              : data['es_elaborado'] as bool? ?? false,
      esServicio:
          (metadata != null && metadata['es_servicio'] != null)
              ? metadata['es_servicio'] as bool
              : data['es_servicio'] as bool? ?? false,
      esPaquete:
          (metadata != null && metadata['es_paquete'] != null)
              ? metadata['es_paquete'] as bool
              : data['es_paquete'] as bool? ?? false,
      categoria: data['categoria_nombre'] as String? ?? 'Sin categoría',
      variantes: [], // Empty variants for now
      reservadoCarnaval: reservadoCarnaval,
      enOrdenesCarnaval: enOrdenesCarnaval,
      // Datos de cocina: solo vienen de fn_productos_cocina_tpv. Un producto
      // de barra los deja en null y se comporta igual que siempre.
      idCocina: (metadata?['id_cocina'] as num?)?.toInt(),
      cocina: metadata?['cocina'] as String?,
      idAlmacenCocina: (metadata?['id_almacen_cocina'] as num?)?.toInt(),
      impresoraCocina: metadata?['impresora'] as String?,
      modoElaboracion: metadata?['modo_elaboracion'] as String?,
      ilimitado: metadata?['ilimitado'] as bool? ?? false,
      // Stock mixto (fn_catalogo_stock_mixto_v3): el metadata ahora lleva
      // `stock_texto`, `stock_equivalente_base` y `stock_filas`.
      // `cantidad` sigue siendo la suma cruda (153 en la cerveza); para
      // mostrar el stock real al vendedor usen `stockEquivalenteBase`.
      stockTexto: metadata?['stock_texto'] as String?,
      stockEquivalenteBase: metadata?['stock_equivalente_base'] as num?,
      // `stock_filas` en el metadata puede venir como jsonb array (varias filas)
      // o como object escalar (una sola fila → postgrest lo deserializa a
      // `Map`), y como entero 0 cuando la v3 devuelve `v_filas` vacío en otros
      // productos. Normalizamos los tres casos a siempre List<Map>.
      stockMixto: _asListMap(metadata?['stock_filas']),
    );
  }

  /// Normaliza `stock_filas` (jsonb array | object | int 0) a List<Map>.
  List<Map<String, dynamic>> _asListMap(dynamic raw) {
    if (raw is List) {
      return raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    }
    if (raw is Map) {
      return [Map<String, dynamic>.from(raw)];
    }
    return [];
  }

  static double? _numPositivo(Object? raw) {
    if (raw == null) return null;
    final valor = raw is num ? raw.toDouble() : double.tryParse(raw.toString());
    if (valor == null || valor <= 0 || valor.isNaN || !valor.isFinite) {
      return null;
    }
    return valor;
  }

  static int? _entero(Object? raw) {
    if (raw == null) return null;
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return int.tryParse(raw.toString());
  }

  /// Generate a random product image from Unsplash based on product name
  String _generateProductImage(String productName) {
    // Create a hash from the product name for consistency
    final hash = productName.toLowerCase().hashCode.abs();
    final imageId = 300 + (hash % 700); // Range from 300 to 999

    return 'https://images.unsplash.com/photo-${imageId.toString().padLeft(10, '0')}?w=300&h=300&fit=crop&auto=format&q=80&ixlib=rb-4.0.3&ixid=M3wxMjA3fDB8MHxwaG90by1wYWdlfHx8fGVufDB8fHx8fA%3D%3D';
  }
}
