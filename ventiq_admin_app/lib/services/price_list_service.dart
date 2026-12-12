import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/price_list.dart';
import '../utils/price_list_calculos.dart';
import 'inventory_service.dart';
import 'tpv_service.dart';
import 'user_preferences_service.dart';

/// Error tipado de «Listas de precios por TPV».
///
/// Se lanza siempre que una RPC falla o no confirma el cambio. **No hay
/// fallback**: si el servidor no responde, la pantalla muestra este mensaje y
/// no se escribe nada por otra vía (contrato §6 y `no_mock_data_contract_test`).
class PriceListException implements Exception {
  final String operacion;
  final String mensaje;
  final String? codigo;

  const PriceListException(this.operacion, this.mensaje, {this.codigo});

  @override
  String toString() => '$operacion: $mensaje';
}

/// Servicio de listas de precios (F3 del admin).
///
/// Lecturas: `select` a `app_dat_lista_precio*` (RLS ya lo permite) y las RPC
/// de lectura del contrato §4 (`fn_lista_precio_tasa`, `..._metodo`,
/// `..._por_producto`, `..._historial`, `..._listar`).
///
/// Escrituras: **solo** por RPC (`fn_lista_precio_guardar`,
/// `fn_lista_precio_items_guardar`, `fn_lista_precio_agregar_categoria`,
/// `fn_lista_precio_ajuste_porcentaje`, `fn_lista_precio_asignar_tpv`,
/// `fn_lista_precio_eliminar`). Nunca `insert`/`update`/`delete` a tablas.
class PriceListService {
  static final SupabaseClient _supabase = Supabase.instance.client;

  // ==================== CONTEXTO ====================

  /// Tienda seleccionada. Sin tienda no hay lista que leer ni escribir.
  static Future<int> idTiendaActual() async {
    final idTienda = await UserPreferencesService().getIdTienda();
    if (idTienda == null) {
      throw const PriceListException(
        'Sesión',
        'No hay una tienda seleccionada.',
      );
    }
    return idTienda;
  }

  /// UUID v4 para la idempotencia de la RPC (columna `client_uuid`).
  static String nuevoClientUuid() =>
      InventoryService.createClientRequestUuid();

  // ==================== ERRORES ====================

  static PriceListException _error(String operacion, Object error) {
    if (error is PriceListException) return error;
    if (error is PostgrestException) {
      final mensaje = error.message;
      if (error.code == '42501' ||
          mensaje.contains('Solicitud no autorizada') ||
          mensaje.contains('Sesion requerida')) {
        return PriceListException(
          operacion,
          'No tienes permiso para esta operación sobre listas de precios.',
          codigo: error.code,
        );
      }
      if (error.code == 'PGRST202' ||
          mensaje.contains('Could not find the function') ||
          mensaje.contains('could not find the function')) {
        return PriceListException(
          operacion,
          'La función de listas de precios no está desplegada en el servidor.',
          codigo: error.code,
        );
      }
      return PriceListException(operacion, mensaje, codigo: error.code);
    }
    return PriceListException(operacion, error.toString());
  }

  static Map<String, dynamic> _mapa(Object? respuesta) {
    if (respuesta is Map) return Map<String, dynamic>.from(respuesta);
    return <String, dynamic>{};
  }

  static Map<String, dynamic> _ok(String operacion, Object? respuesta) {
    final mapa = _mapa(respuesta);
    if (mapa['success'] == false) {
      throw PriceListException(
        operacion,
        (mapa['message'] ?? mapa['mensaje'] ?? 'La operación no se completó.')
            .toString(),
      );
    }
    return mapa;
  }

  static double? _double(Object? valor) {
    if (valor == null) return null;
    if (valor is num) return valor.toDouble();
    return double.tryParse(valor.toString());
  }

  static int _int(Object? valor, {int porDefecto = 0}) {
    if (valor is int) return valor;
    if (valor is num) return valor.toInt();
    return int.tryParse('$valor') ?? porDefecto;
  }

  static List<int> _ids(Object? valor) {
    if (valor is! List) return const [];
    return valor
        .map((item) => _int(item, porDefecto: 0))
        .where((id) => id > 0)
        .toList(growable: false);
  }

  // ==================== LECTURAS ====================

  /// Listas de la tienda con conteo de productos, TPV asignados y la tasa de la
  /// tienda (fuente del aviso D15). RPC `fn_lista_precio_listar` (§3.9).
  static Future<PriceListOverview> listar({int? idTienda}) async {
    final tienda = idTienda ?? await idTiendaActual();
    try {
      final respuesta = await _supabase.rpc(
        'fn_lista_precio_listar',
        params: {'p_id_tienda': tienda},
      );
      return PriceListOverview.fromJson(
        _ok('Listar listas de precios', respuesta),
        idTienda: tienda,
      );
    } catch (error) {
      throw _error('Listar listas de precios', error);
    }
  }

  /// Filtro base de los productos de una lista, con el producto embebido para
  /// traer nombre y SKU en la misma consulta.
  static PostgrestFilterBuilder<List<Map<String, dynamic>>> _itemsQuery(
    int idLista,
    String? busqueda,
  ) {
    final texto = busqueda?.trim() ?? '';
    var query = _supabase
        .from('app_dat_lista_precio_producto')
        .select(
          'id_producto, precio_venta_usd, '
          'app_dat_producto!inner(id, denominacion, sku)',
        )
        .eq('id_lista', idLista);
    if (texto.isNotEmpty) {
      final patron = '%${texto.replaceAll(',', ' ')}%';
      query = query.or(
        'denominacion.ilike.$patron,sku.ilike.$patron',
        referencedTable: 'app_dat_producto',
      );
    }
    return query;
  }

  /// Página de productos de la lista.
  static Future<({List<PriceListItem> items, int total})> items(
    int idLista, {
    String? busqueda,
    int offset = 0,
    int limite = 50,
  }) async {
    try {
      final respuesta = await _itemsQuery(idLista, busqueda)
          .order('id_producto')
          .range(offset, offset + limite - 1)
          .count(CountOption.exact);
      final pagina = respuesta.data;
      return (
        items: pagina.map(PriceListItem.fromJson).toList(growable: false),
        total: respuesta.count ?? pagina.length,
      );
    } catch (error) {
      throw _error('Leer los productos de la lista', error);
    }
  }

  /// Todos los productos de la lista, paginando de 1000 en 1000.
  ///
  /// Solo para exportar: el editor siempre pagina.
  static Future<List<PriceListItem>> itemsCompletos(int idLista) async {
    const tamano = 1000;
    final todos = <PriceListItem>[];
    var offset = 0;
    while (true) {
      final pagina = await items(idLista, offset: offset, limite: tamano);
      todos.addAll(pagina.items);
      if (pagina.items.length < tamano) break;
      offset += tamano;
      if (offset > 200000) break; // tope defensivo, nunca oculta el error
    }
    return todos;
  }

  /// Buscador paginado de productos de la tienda para agregarlos a la lista.
  ///
  /// No se carga el catálogo completo: la pantalla pide páginas de 20.
  static Future<List<Map<String, dynamic>>> buscarProductos({
    String? busqueda,
    int offset = 0,
    int limite = 20,
    int? idTienda,
  }) async {
    final tienda = idTienda ?? await idTiendaActual();
    try {
      var query = _supabase
          .from('app_dat_producto')
          .select('id, denominacion, sku')
          .eq('id_tienda', tienda)
          .isFilter('deleted_at', null)
          .eq('es_vendible', true);
      final texto = busqueda?.trim() ?? '';
      if (texto.isNotEmpty) {
        final patron = '%${texto.replaceAll(',', ' ')}%';
        query = query.or('denominacion.ilike.$patron,sku.ilike.$patron');
      }
      final respuesta = await query
          .order('denominacion')
          .range(offset, offset + limite - 1);
      return List<Map<String, dynamic>>.from(respuesta);
    } catch (error) {
      throw _error('Buscar productos', error);
    }
  }

  /// Productos por id con su tienda y su estado de borrado, para validar la
  /// importación (id inexistente, de otra tienda, borrado).
  static Future<Map<int, Map<String, dynamic>>> productosPorIds(
    Iterable<int> ids,
  ) async {
    final lista = ids.toSet().toList(growable: false);
    final resultado = <int, Map<String, dynamic>>{};
    for (var i = 0; i < lista.length; i += 200) {
      final fin = i + 200 < lista.length ? i + 200 : lista.length;
      final lote = lista.sublist(i, fin);
      if (lote.isEmpty) continue;
      try {
        final respuesta = await _supabase
            .from('app_dat_producto')
            .select('id, denominacion, sku, id_tienda, deleted_at, es_vendible')
            .inFilter('id', lote);
        for (final fila in respuesta) {
          resultado[_int(fila['id'])] = Map<String, dynamic>.from(fila);
        }
      } catch (error) {
        throw _error('Leer los productos de la importación', error);
      }
    }
    return resultado;
  }

  /// USD general vigente (`app_v_precio_venta_base_vigente`) por producto.
  static Future<Map<int, double>> usdGeneralPorIds(Iterable<int> ids) async {
    final lista = ids.toSet().toList(growable: false);
    final resultado = <int, double>{};
    for (var i = 0; i < lista.length; i += 200) {
      final fin = i + 200 < lista.length ? i + 200 : lista.length;
      final lote = lista.sublist(i, fin);
      if (lote.isEmpty) continue;
      try {
        final respuesta = await _supabase
            .from('app_v_precio_venta_base_vigente')
            .select('id_producto, precio_venta_usd')
            .inFilter('id_producto', lote);
        for (final fila in respuesta) {
          final usd = _double(fila['precio_venta_usd']);
          if (usd != null && usd > 0) {
            resultado[_int(fila['id_producto'])] = usd;
          }
        }
      } catch (error) {
        throw _error('Leer el USD general de los productos', error);
      }
    }
    return resultado;
  }

  /// USD que ya tiene la lista para esos productos.
  ///
  /// Es lo que distingue un **alta** de un **cambio** en la vista previa de la
  /// importación (contrato §6).
  static Future<Map<int, double>> usdEnLista(
    int idLista,
    Iterable<int> ids,
  ) async {
    final lista = ids.toSet().toList(growable: false);
    final resultado = <int, double>{};
    for (var i = 0; i < lista.length; i += 200) {
      final fin = i + 200 < lista.length ? i + 200 : lista.length;
      final lote = lista.sublist(i, fin);
      if (lote.isEmpty) continue;
      try {
        final respuesta = await _supabase
            .from('app_dat_lista_precio_producto')
            .select('id_producto, precio_venta_usd')
            .eq('id_lista', idLista)
            .inFilter('id_producto', lote);
        for (final fila in respuesta) {
          final usd = _double(fila['precio_venta_usd']);
          if (usd != null) resultado[_int(fila['id_producto'])] = usd;
        }
      } catch (error) {
        throw _error('Leer los precios actuales de la lista', error);
      }
    }
    return resultado;
  }

  /// Catálogo vendible de la tienda con su USD general: base de la plantilla.
  static Future<List<Map<String, dynamic>>> catalogoComoPlantilla({
    int? idTienda,
  }) async {
    final tienda = idTienda ?? await idTiendaActual();
    const tamano = 1000;
    final productos = <Map<String, dynamic>>[];
    var offset = 0;
    try {
      while (true) {
        final pagina = await _supabase
            .from('app_dat_producto')
            .select('id, denominacion, sku')
            .eq('id_tienda', tienda)
            .isFilter('deleted_at', null)
            .eq('es_vendible', true)
            .order('denominacion')
            .range(offset, offset + tamano - 1);
        productos.addAll(List<Map<String, dynamic>>.from(pagina));
        if (pagina.length < tamano) break;
        offset += tamano;
        if (offset > 200000) break; // tope defensivo
      }
      final usdGeneral = await usdGeneralPorIds(
        productos.map((fila) => _int(fila['id'])),
      );
      return [
        for (final fila in productos)
          {
            'id_producto': _int(fila['id']),
            'sku': (fila['sku'] ?? '').toString(),
            'nombre': (fila['denominacion'] ?? '').toString(),
            'precio_usd': usdGeneral[_int(fila['id'])],
          },
      ];
    } catch (error) {
      throw _error('Exportar el catálogo como plantilla', error);
    }
  }

  /// TPV de la tienda con la lista que tienen asignada (D1, D29).
  ///
  /// Incluye los TPV **sin** lista: el selector de asignación los necesita.
  static Future<List<TpvPriceAssignment>> tpvsDeLaTienda({
    int? idTienda,
    PriceListOverview? overview,
  }) async {
    final tienda = idTienda ?? await idTiendaActual();
    final resumen = overview ?? await listar(idTienda: tienda);
    final asignadas = {for (final tpv in resumen.tpvs) tpv.idTpv: tpv};

    final tpvs = await TpvService.getTpvsByStoreId(tienda);
    final resultado = <TpvPriceAssignment>[];
    for (final fila in tpvs) {
      final idTpv = _int(fila['id']);
      if (idTpv == 0) continue;
      final asignada = asignadas[idTpv];
      resultado.add(
        TpvPriceAssignment(
          idTpv: idTpv,
          denominacion: (fila['denominacion'] ?? 'TPV sin nombre').toString(),
          idLista: asignada?.idLista,
          listaNombre: asignada?.listaNombre,
          listaActiva: asignada?.listaActiva ?? false,
          tasa: resumen.tasa,
        ),
      );
    }
    resultado.sort((a, b) => a.denominacion.compareTo(b.denominacion));
    return List.unmodifiable(resultado);
  }

  /// Historial paginado de una lista (D18, contrato §3.7).
  static Future<PriceListHistorial> historial(
    int idLista, {
    int? idProducto,
    DateTime? desde,
    DateTime? hasta,
    int limite = 50,
    int pagina = 1,
  }) async {
    try {
      final respuesta = await _supabase.rpc(
        'fn_lista_precio_historial',
        params: {
          'p_id_lista': idLista,
          'p_id_producto': idProducto,
          'p_desde': desde?.toUtc().toIso8601String(),
          'p_hasta': hasta?.toUtc().toIso8601String(),
          'p_limite': limite,
          'p_pagina': pagina,
        },
      );
      return PriceListHistorial.fromJson(
        _ok('Leer el historial de la lista', respuesta),
      );
    } catch (error) {
      throw _error('Leer el historial de la lista', error);
    }
  }

  /// Listas donde está un producto con su USD, su CUP y sus TPV (D29).
  static Future<List<PriceListProductEntry>> porProducto(int idProducto) async {
    try {
      final respuesta = await _supabase.rpc(
        'fn_lista_precio_por_producto',
        params: {'p_id_producto': idProducto},
      );
      final mapa = _ok('Leer las listas del producto', respuesta);
      final listas = mapa['listas'];
      if (listas is! List) return const [];
      return listas
          .whereType<Map>()
          .map((item) => PriceListProductEntry.fromJson(
                Map<String, dynamic>.from(item),
              ))
          .toList(growable: false);
    } catch (error) {
      throw _error('Leer las listas del producto', error);
    }
  }

  // ==================== ESCRITURAS (solo RPC) ====================

  /// Crea o edita la cabecera de una lista (`fn_lista_precio_guardar`).
  static Future<int> guardarLista({
    required String nombre,
    String? descripcion,
    required bool esActiva,
    int? idLista,
    int? idTienda,
    String? clientUuid,
  }) async {
    final tienda = idTienda ?? await idTiendaActual();
    try {
      final respuesta = await _supabase.rpc(
        'fn_lista_precio_guardar',
        params: {
          'p_client_uuid': clientUuid ?? nuevoClientUuid(),
          'p_id_lista': idLista,
          'p_id_tienda': tienda,
          'p_nombre': nombre,
          'p_descripcion': descripcion,
          'p_es_activa': esActiva,
          'p_origen': 'admin',
        },
      );
      final mapa = _ok('Guardar la lista', respuesta);
      final id = mapa['id_lista'];
      if (id is! num) {
        throw const PriceListException(
          'Guardar la lista',
          'El servidor no devolvió la lista guardada.',
        );
      }
      return id.toInt();
    } catch (error) {
      throw _error('Guardar la lista', error);
    }
  }

  /// Lote de altas, cambios y bajas (`fn_lista_precio_items_guardar`).
  ///
  /// `usd = null` quita el producto. El lote es atómico: si un producto no es
  /// de la tienda o está borrado, no cambia nada (S7).
  static Future<PriceListItemsResultado> guardarItems(
    int idLista,
    List<PriceListItemPatch> items, {
    String origen = 'admin',
    String? clientUuid,
  }) async {
    try {
      final respuesta = await _supabase.rpc(
        'fn_lista_precio_items_guardar',
        params: {
          'p_client_uuid': clientUuid ?? nuevoClientUuid(),
          'p_id_lista': idLista,
          'p_items': items.map((item) => item.toJson()).toList(growable: false),
          'p_origen': origen,
        },
      );
      final mapa = _ok('Guardar los productos de la lista', respuesta);
      return PriceListItemsResultado(
        altas: _int(mapa['altas']),
        cambios: _int(mapa['cambios']),
        bajas: _int(mapa['bajas']),
        idLote: mapa['id_lote']?.toString(),
      );
    } catch (error) {
      throw _error('Guardar los productos de la lista', error);
    }
  }

  /// Agrega los productos de una categoría con su USD general vigente
  /// (`fn_lista_precio_agregar_categoria`, D27/S13).
  static Future<PriceListCategoriaResultado> agregarCategoria(
    int idLista, {
    required int idCategoria,
    int? idSubcategoria,
    bool soloNuevos = true,
    String? clientUuid,
  }) async {
    try {
      final respuesta = await _supabase.rpc(
        'fn_lista_precio_agregar_categoria',
        params: {
          'p_client_uuid': clientUuid ?? nuevoClientUuid(),
          'p_id_lista': idLista,
          'p_id_categoria': idCategoria,
          'p_id_subcategoria': idSubcategoria,
          'p_solo_nuevos': soloNuevos,
          'p_origen': 'admin',
        },
      );
      final mapa = _ok('Agregar productos por categoría', respuesta);
      return PriceListCategoriaResultado(
        agregados: _int(mapa['agregados']),
        yaPresentes: _int(mapa['ya_presentes']),
        sinPrecioUsd: _ids(mapa['sin_precio_usd']),
        idLote: mapa['id_lote']?.toString(),
      );
    } catch (error) {
      throw _error('Agregar productos por categoría', error);
    }
  }

  /// Ajuste porcentual masivo (`fn_lista_precio_ajuste_porcentaje`, D27).
  ///
  /// [idsProducto] nulo aplica a toda la lista; si viene, solo a esa selección.
  static Future<PriceListAjusteResultado> ajustePorcentaje(
    int idLista, {
    required double porcentaje,
    List<int>? idsProducto,
    String? clientUuid,
  }) async {
    if (porcentaje <= -100) {
      throw const PriceListException(
        'Ajuste porcentual',
        'Un ajuste de -100 % o menor dejaría los precios en cero.',
      );
    }
    try {
      final respuesta = await _supabase.rpc(
        'fn_lista_precio_ajuste_porcentaje',
        params: {
          'p_client_uuid': clientUuid ?? nuevoClientUuid(),
          'p_id_lista': idLista,
          'p_porcentaje': porcentaje,
          'p_ids_producto': idsProducto,
          'p_origen': 'admin',
        },
      );
      final mapa = _ok('Ajuste porcentual', respuesta);
      return PriceListAjusteResultado(
        afectados: _int(mapa['afectados']),
        idLote: mapa['id_lote']?.toString(),
      );
    } catch (error) {
      throw _error('Ajuste porcentual', error);
    }
  }

  /// Reemplaza el conjunto de TPV de una lista (`fn_lista_precio_asignar_tpv`).
  ///
  /// La RPC rechaza un TPV de otra tienda o ya asignado a otra lista (S8/S9).
  static Future<PriceListAsignacionResultado> asignarTpv(
    int idLista,
    List<int> idsTpv, {
    String? clientUuid,
  }) async {
    try {
      final respuesta = await _supabase.rpc(
        'fn_lista_precio_asignar_tpv',
        params: {
          'p_client_uuid': clientUuid ?? nuevoClientUuid(),
          'p_id_lista': idLista,
          'p_ids_tpv': idsTpv,
          'p_origen': 'admin',
        },
      );
      final mapa = _ok('Asignar TPV', respuesta);
      return PriceListAsignacionResultado(
        asignados: _int(mapa['asignados']),
        desasignados: _int(mapa['desasignados']),
      );
    } catch (error) {
      throw _error('Asignar TPV', error);
    }
  }

  /// Borrado lógico de la lista y desasignación de sus TPV
  /// (`fn_lista_precio_eliminar`).
  static Future<void> eliminarLista(int idLista, {String? clientUuid}) async {
    try {
      await _supabase.rpc(
        'fn_lista_precio_eliminar',
        params: {
          'p_client_uuid': clientUuid ?? nuevoClientUuid(),
          'p_id_lista': idLista,
          'p_origen': 'admin',
        },
      );
    } catch (error) {
      throw _error('Eliminar la lista', error);
    }
  }
}
