import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/product.dart';
import '../utils/precio_efectivo.dart';
import '../utils/rpc_disponible.dart';
import 'price_list_cache_service.dart';
import 'user_preferences_service.dart';

/// Resultado de búsqueda por código de barras.
/// Contiene el producto exacto (si existe), el desglose del código,
/// y productos similares del mismo fabricante.
class BarcodeSearchResult {
  final bool encontrado;
  final String codigoBarras;
  final Product? producto;
  final Map<String, String?> desglose;
  final List<Map<String, dynamic>> similares;

  BarcodeSearchResult({
    required this.encontrado,
    required this.codigoBarras,
    this.producto,
    required this.desglose,
    required this.similares,
  });
}

class BarcodeService {
  final SupabaseClient _supabase = Supabase.instance.client;

  /// Busca un producto por código de barras usando la RPC v3.
  /// Retorna el producto completo con stock, precio, categoría,
  /// además de productos similares del mismo fabricante.
  Future<BarcodeSearchResult?> searchProductByBarcode(String barcode) async {
    try {
      print('🔍 Buscando producto con código de barras: $barcode');

      // F2: la v4 resuelve el precio del TPV en el servidor. La v3 sigue como
      // respaldo para proyectos sin la migración.
      final int? idTpv = await UserPreferencesService().getIdTpv();
      dynamic response;
      try {
        response = await _supabase.rpc(
          'buscar_producto_por_codigo_barras_v4',
          params: {'p_barcode': barcode, 'p_id_tpv': idTpv},
        );
      } catch (e) {
        if (!esRpcNoDisponible(e)) rethrow;
        print('⚠️ barcode v4 no disponible ($e). Se usa la v3.');
        response = await _supabase.rpc(
          'buscar_producto_por_codigo_barras_v3',
          params: {'p_barcode': barcode},
        );
      }

      print('📦 Respuesta RPC v3: $response');

      if (response == null) {
        print('⚠️ Respuesta nula del RPC');
        return null;
      }

      final data = response as Map<String, dynamic>;
      final encontrado = data['encontrado'] == true;

      // Parsear desglose
      final desgloseRaw = data['desglose'] as Map<String, dynamic>? ?? {};
      final desglose = <String, String?>{
        'prefijo_pais': desgloseRaw['prefijo_pais']?.toString(),
        'codigo_fabricante': desgloseRaw['codigo_fabricante']?.toString(),
        'codigo_producto': desgloseRaw['codigo_producto']?.toString(),
        'digito_control': desgloseRaw['digito_control']?.toString(),
      };

      // Parsear producto exacto
      Product? producto;
      if (encontrado && data['producto'] != null) {
        // La lista de precios del TPV se aplica con la caché local (el CUP ya
        // lo calculó el servidor). Una sola lectura por búsqueda.
        final listaTpv = await PriceListCacheService().leer();
        producto = aplicarListaAProducto(
          _mapProductFromV3(data['producto'] as Map<String, dynamic>),
          listaTpv,
        );
      }

      // Parsear similares
      final similaresRaw = data['similares'] as List<dynamic>? ?? [];
      final similares = similaresRaw
          .map((s) => Map<String, dynamic>.from(s as Map))
          .toList();

      print('✅ Encontrado: $encontrado | Similares: ${similares.length}');
      if (desglose['codigo_fabricante'] != null) {
        print('📊 Fabricante: ${desglose['codigo_fabricante']} | País: ${desglose['prefijo_pais']}');
      }

      return BarcodeSearchResult(
        encontrado: encontrado,
        codigoBarras: barcode,
        producto: producto,
        desglose: desglose,
        similares: similares,
      );
    } catch (e) {
      print('❌ Error al buscar producto por código de barras: $e');
      return null;
    }
  }

  /// Mapea la respuesta del RPC v3 a un objeto Product completo.
  Product _mapProductFromV3(Map<String, dynamic> data) {
    // Extraer categoría
    final categoriaData = data['categoria'] as Map<String, dynamic>?;
    final categoriaNombre = categoriaData?['denominacion'] ?? '';

    // F2: precio de la lista del TPV ya resuelto por el servidor.
    final origenServidor = data['origen_precio']?.toString();
    final precioListaCup = _numPositivo(data['precio_lista_cup']);
    final precioListaUsd = _numPositivo(data['precio_lista_usd']);
    final usaLista = origenServidor == 'lista' && precioListaCup != null;
    final precioGeneral = (data['precio_venta'] as num?)?.toDouble() ?? 0.0;

    // Extraer variantes
    final variantesRaw = data['variantes'] as List<dynamic>? ?? [];
    final variantes = variantesRaw.map((v) {
      final vMap = v as Map<String, dynamic>;
      final opcion = vMap['opcion'] as Map<String, dynamic>?;
      final atributo = vMap['atributo'] as Map<String, dynamic>?;
      return ProductVariant(
        id: vMap['id'] ?? 0,
        nombre: '${atributo?['label'] ?? ''}: ${opcion?['valor'] ?? ''}',
        precio: (vMap['precio'] as num?)?.toDouble() ?? 0.0,
        cantidad: vMap['stock'] ?? 0,
      );
    }).toList();

    return Product(
      id: data['id'] ?? 0,
      denominacion: data['denominacion'] ?? '',
      descripcion: data['descripcion'] ?? data['descripcion_corta'] ?? '',
      sku: data['sku'],
      foto: data['imagen'],
      precio: usaLista ? precioListaCup! : precioGeneral,
      precioUsd: usaLista ? precioListaUsd : null,
      precioGeneralCup: precioGeneral > 0 ? precioGeneral : null,
      precioCup: usaLista ? precioListaCup : null,
      origenPrecio: usaLista ? 'lista' : origenServidor,
      idLista: usaLista ? _entero(data['id_lista']) : null,
      cantidad: data['stock_disponible'] ?? 0,
      categoria: categoriaNombre,
      variantes: variantes,
      esRefrigerado: data['es_refrigerado'] ?? false,
      esFragil: data['es_fragil'] ?? false,
      esPeligroso: data['es_peligroso'] ?? false,
      esVendible: data['es_vendible'] ?? true,
      esComprable: data['es_comprable'] ?? true,
      esInventariable: data['es_inventariable'] ?? true,
      esPorLotes: data['es_por_lotes'] ?? false,
      esElaborado: data['es_elaborado'] ?? false,
      esServicio: data['es_servicio'] ?? false,
      esPaquete: data['es_paquete'] ?? false,
    );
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
}
