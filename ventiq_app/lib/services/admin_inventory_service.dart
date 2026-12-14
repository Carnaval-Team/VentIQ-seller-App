import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../utils/precio_lista_referencia.dart';
import '../utils/uuid_generator.dart';
import 'connectivity_service.dart';
import 'offline_database_service.dart';
import 'user_preferences_service.dart';

/// Tipos de operaciones Admin Lite encolables offline.
class AdminOpType {
  static const priceUpdate = 'price_update';
  static const stockAdjustment = 'stock_adjustment';
  static const reception = 'reception';
  static const productCreate = 'product_create';
  static const extraction = 'extraction';
  static const transfer = 'transfer';
  static const saleByAgreement = 'sale_by_agreement';
  static const tpvCreate = 'tpv_create';
  static const tpvUpdate = 'tpv_update';
  static const vendorAssignTpv = 'vendor_assign_tpv';
  static const vendorUpdateFlags = 'vendor_update_flags';

  // Listas de precios (F6, D12). Todas llaman a las RPC del §3.2 del contrato
  // con `p_client_uuid` persistido antes de enviar y `p_origen = 'admin_lite'`.
  static const priceListSave = 'price_list_save';
  static const priceListItemsSave = 'price_list_items_save';
  static const priceListAddCategory = 'price_list_add_category';
  static const priceListAdjustPercent = 'price_list_adjust_percent';
  static const priceListAssignTpv = 'price_list_assign_tpv';
}

/// Servicio de gestión de inventario/productos desde Caja (online + cola offline).
class AdminInventoryService {
  static final AdminInventoryService _instance =
      AdminInventoryService._internal();
  factory AdminInventoryService() => _instance;
  AdminInventoryService._internal()
    : _supabase = Supabase.instance.client,
      _db = OfflineDatabaseService();

  @visibleForTesting
  AdminInventoryService.forTesting({
    required SupabaseClient client,
    required OfflineDatabaseService database,
  }) : _supabase = client,
       _db = database;

  final SupabaseClient _supabase;
  final OfflineDatabaseService _db;
  final UserPreferencesService _prefs = UserPreferencesService();
  final ConnectivityService _connectivity = ConnectivityService();

  /// Lista productos del cache offline (Admin Lite stock/productos).
  Future<List<Map<String, dynamic>>> listCachedProducts({String? query}) async {
    if (query != null && query.trim().isNotEmpty) {
      return _db.searchProducts(query.trim(), limit: 100);
    }
    final grouped = await _db.getProductsGroupedByCategory();
    final all = <Map<String, dynamic>>[];
    for (final list in grouped.values) {
      all.addAll(list);
    }
    all.sort(
      (a, b) => (a['denominacion']?.toString() ?? '').compareTo(
        b['denominacion']?.toString() ?? '',
      ),
    );
    return all;
  }

  Future<List<Map<String, dynamic>>> listCachedCategories() {
    return _db.getCategories();
  }

  /// Actualiza precio de venta y/o costo. Offline → cola; online → RPC/tablas.
  Future<void> updateProductPrices({
    required int productId,
    int? presentationId,
    double? precioVentaCup,
    double? precioCostoUsd,
  }) async {
    final clientUuid = UuidGenerator.v4();
    final payload = {
      'id_producto': productId,
      'id_presentacion': presentationId,
      'precio_venta_cup': precioVentaCup,
      'precio_costo_usd': precioCostoUsd,
    };

    await _applyPriceLocally(payload);

    if (_connectivity.isConnected) {
      try {
        await _syncPriceUpdate(clientUuid, payload);
        return;
      } catch (e) {
        print('⚠️ AdminInventory: fallo online precio, encolando: $e');
      }
    }

    await _db.enqueueAdminOp(
      clientUuid: clientUuid,
      opType: AdminOpType.priceUpdate,
      payload: await _stampPayload(payload),
    );
  }

  /// Ajuste de inventario (cantidad nueva absoluta).
  Future<void> adjustStock({
    required int productId,
    required int? presentationId,
    required int? locationId,
    required double cantidadAnterior,
    required double cantidadNueva,
    required String motivo,
    String observaciones = '',
  }) async {
    if (locationId == null) {
      throw Exception(
        'El producto no tiene ubicación de inventario en cache. '
        'Sincroniza productos online e intenta de nuevo.',
      );
    }

    final user = _supabase.auth.currentUser;
    final clientUuid = UuidGenerator.v4();
    final payload = {
      'id_producto': productId,
      'id_presentacion': presentationId,
      'id_ubicacion': locationId,
      'cantidad_anterior': cantidadAnterior,
      'cantidad_nueva': cantidadNueva,
      'motivo': motivo,
      'observaciones': observaciones,
      'uuid_usuario': user?.id,
    };

    await _applyStockDeltaLocally(
      productId: productId,
      delta: cantidadNueva - cantidadAnterior,
      presentationId: presentationId,
    );

    if (_connectivity.isConnected) {
      try {
        await _syncStockAdjustment(clientUuid, payload);
        return;
      } catch (e) {
        print('⚠️ AdminInventory: fallo online ajuste, encolando: $e');
      }
    }

    await _db.enqueueAdminOp(
      clientUuid: clientUuid,
      opType: AdminOpType.stockAdjustment,
      payload: await _stampPayload(payload),
    );
  }

  /// Recepción simple (uno o más productos).
  Future<void> registerReception({
    required List<Map<String, dynamic>> productos,
    required String entregadoPor,
    required String recibidoPor,
    String observaciones = '',
    String monedaFactura = 'USD',
    double montoTotal = 0,
    int? idProveedor,
  }) async {
    final storeId = await _prefs.getIdTienda();
    final userId = _supabase.auth.currentUser?.id ?? await _prefs.getUserId();
    if (storeId == null || userId == null) {
      throw Exception('Sin tienda o usuario autenticado');
    }

    final clientUuid = UuidGenerator.v4();
    final payload = {
      'id_tienda': storeId,
      'entregado_por': entregadoPor,
      'recibido_por': recibidoPor,
      'observaciones': observaciones,
      'moneda_factura': monedaFactura,
      'monto_total': montoTotal,
      'motivo': 1,
      'productos': productos,
      'uuid': userId,
      if (idProveedor != null) 'id_proveedor': idProveedor,
    };

    for (final p in productos) {
      final id = (p['id_producto'] as num?)?.toInt();
      final qty = (p['cantidad'] as num?)?.toDouble() ?? 0;
      // FASE 5: la linea ya trae su presentacion; el delta local debe usarla.
      final presId = (p['id_presentacion'] as num?)?.toInt();
      if (id != null && qty != 0) {
        await _applyStockDeltaLocally(
          productId: id,
          delta: qty,
          presentationId: presId,
        );
      }
    }

    if (_connectivity.isConnected && _supabase.auth.currentUser != null) {
      try {
        await _syncReception(clientUuid, payload);
        return;
      } catch (e) {
        print('⚠️ AdminInventory: fallo online recepción, encolando: $e');
      }
    }

    await _db.enqueueAdminOp(
      clientUuid: clientUuid,
      opType: AdminOpType.reception,
      payload: await _stampPayload(payload),
    );
  }

  /// Alta rápida de producto (datos básicos).
  Future<void> createProductQuick({
    required String denominacion,
    required double precioVentaCup,
    double precioCostoUsd = 0,
    int? idCategoria,
  }) async {
    final storeId = await _prefs.getIdTienda();
    final user = _supabase.auth.currentUser;
    if (storeId == null) throw Exception('Sin tienda');

    final clientUuid = UuidGenerator.v4();
    final payload = {
      'id_tienda': storeId,
      'denominacion': denominacion,
      'precio_venta_cup': precioVentaCup,
      'precio_costo_usd': precioCostoUsd,
      'id_categoria': idCategoria,
      'uuid': user?.id,
    };

    if (_connectivity.isConnected) {
      try {
        await _syncProductCreate(clientUuid, payload);
        return;
      } catch (e) {
        print('⚠️ AdminInventory: fallo online alta producto, encolando: $e');
      }
    }

    // Offline: producto temporal negativo en cache para poder venderlo después
    // de sync (el id real llegará al sincronizar catálogo).
    final tempId = -DateTime.now().millisecondsSinceEpoch;
    await _db.mergeSections({
      'products': {
        '_pending': [
          {
            'id': tempId,
            'denominacion': denominacion,
            'precio': precioVentaCup,
            'cantidad': 0,
            'pending_create_uuid': clientUuid,
          },
        ],
      },
    });

    await _db.enqueueAdminOp(
      clientUuid: clientUuid,
      opType: AdminOpType.productCreate,
      payload: await _stampPayload(payload),
    );
  }

  /// Motivos de extracción (cache local; fallback fijo si vacío).
  Future<List<Map<String, dynamic>>> listExtractionMotives() async {
    final section = await _db.getSection('extraction_motives');
    if (section is List && section.isNotEmpty) {
      return section
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    return const [
      {'id': 1, 'denominacion': 'Merma / daño'},
      {'id': 2, 'denominacion': 'Uso interno'},
      {'id': 3, 'denominacion': 'Devolución a proveedor'},
      {'id': 4, 'denominacion': 'Otro'},
    ];
  }

  Future<List<Map<String, dynamic>>> listCachedLayouts() async {
    var layouts = await _db.getCachedLayouts();
    if (layouts.isEmpty && _connectivity.isConnected) {
      try {
        await syncLayoutsFromServer();
        layouts = await _db.getCachedLayouts();
      } catch (e) {
        print('⚠️ AdminInventory: no se pudieron bajar layouts: $e');
      }
    }
    return layouts;
  }

  /// Baja layouts/ubicaciones de la tienda al cache offline.
  Future<int> syncLayoutsFromServer() async {
    final storeId = await _prefs.getIdTienda();
    if (storeId == null) return 0;

    final almacenes = await _supabase
        .from('app_dat_almacen')
        .select('id, denominacion')
        .eq('id_tienda', storeId);

    final almacenIds = <int>[];
    final almacenNames = <int, String>{};
    for (final row in (almacenes as List)) {
      final map = Map<String, dynamic>.from(row as Map);
      final id = (map['id'] as num?)?.toInt();
      if (id == null) continue;
      almacenIds.add(id);
      almacenNames[id] = map['denominacion']?.toString() ?? 'Almacén $id';
    }

    if (almacenIds.isEmpty) {
      await _db.saveCachedLayouts([]);
      return 0;
    }

    final rows = await _supabase
        .from('app_dat_layout_almacen')
        .select('id, denominacion, id_almacen')
        .inFilter('id_almacen', almacenIds);

    final layouts = <Map<String, dynamic>>[];
    for (final row in (rows as List)) {
      final map = Map<String, dynamic>.from(row as Map);
      final almacenId = (map['id_almacen'] as num?)?.toInt();
      final almacenName = almacenId != null ? almacenNames[almacenId] : null;
      layouts.add({
        'id': map['id'],
        'denominacion': map['denominacion'],
        'id_almacen': almacenId,
        'almacen': almacenName,
        'label':
            '${almacenName ?? 'Almacén'} · ${map['denominacion'] ?? map['id']}',
      });
    }
    await _db.saveCachedLayouts(layouts);

    // Motivos de extracción (best-effort)
    try {
      final motives = await _supabase.rpc('fn_listar_motivos_extraccion');
      if (motives is List && motives.isNotEmpty) {
        await _db.mergeSections({
          'extraction_motives':
              motives
                  .whereType<Map>()
                  .map((e) => Map<String, dynamic>.from(e))
                  .toList(),
        });
      }
    } catch (e) {
      print('⚠️ AdminInventory: motivos extracción no disponibles: $e');
    }

    return layouts.length;
  }

  Future<List<Map<String, dynamic>>> listCachedSuppliers({
    String? query,
  }) async {
    final section = await _db.getSection('suppliers');
    var list = <Map<String, dynamic>>[];
    if (section is List) {
      list =
          section
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
    }
    if (list.isEmpty && _connectivity.isConnected) {
      try {
        await syncCrmCacheFromServer();
        final again = await _db.getSection('suppliers');
        if (again is List) {
          list =
              again
                  .whereType<Map>()
                  .map((e) => Map<String, dynamic>.from(e))
                  .toList();
        }
      } catch (e) {
        print('⚠️ AdminInventory: sync proveedores: $e');
      }
    }
    final q = query?.trim().toLowerCase();
    if (q != null && q.isNotEmpty) {
      list =
          list
              .where(
                (s) => (s['denominacion']?.toString().toLowerCase() ?? '')
                    .contains(q),
              )
              .toList();
    }
    list.sort(
      (a, b) => (a['denominacion']?.toString() ?? '').compareTo(
        b['denominacion']?.toString() ?? '',
      ),
    );
    return list;
  }

  Future<List<Map<String, dynamic>>> listCachedCustomers({
    String? query,
  }) async {
    final section = await _db.getSection('customers');
    var list = <Map<String, dynamic>>[];
    if (section is List) {
      list =
          section
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
    }
    if (list.isEmpty && _connectivity.isConnected) {
      try {
        await syncCrmCacheFromServer();
        final again = await _db.getSection('customers');
        if (again is List) {
          list =
              again
                  .whereType<Map>()
                  .map((e) => Map<String, dynamic>.from(e))
                  .toList();
        }
      } catch (e) {
        print('⚠️ AdminInventory: sync clientes: $e');
      }
    }
    final q = query?.trim().toLowerCase();
    if (q != null && q.isNotEmpty) {
      list =
          list.where((c) {
            final name = c['nombre_completo']?.toString().toLowerCase() ?? '';
            final phone = c['telefono']?.toString().toLowerCase() ?? '';
            final code = c['codigo_cliente']?.toString().toLowerCase() ?? '';
            return name.contains(q) || phone.contains(q) || code.contains(q);
          }).toList();
    }
    list.sort(
      (a, b) => (a['nombre_completo']?.toString() ?? '').compareTo(
        b['nombre_completo']?.toString() ?? '',
      ),
    );
    return list;
  }

  /// Cache local de proveedores + clientes para Admin Lite offline.
  Future<Map<String, int>> syncCrmCacheFromServer() async {
    final storeId = await _prefs.getIdTienda();
    if (storeId == null) return {'suppliers': 0, 'customers': 0};

    final suppliersRaw = await _supabase
        .from('app_dat_proveedor')
        .select('id, denominacion, direccion, sku_codigo, idtienda')
        .eq('idtienda', storeId)
        .order('denominacion');

    final suppliers =
        (suppliersRaw as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();

    // Clientes no tienen id_tienda: cachear activos recientes (tope).
    final customersRaw = await _supabase
        .from('app_dat_clientes')
        .select('id, codigo_cliente, nombre_completo, telefono, email, activo')
        .eq('activo', true)
        .order('nombre_completo')
        .limit(500);

    final customers =
        (customersRaw as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();

    await _db.mergeSections({'suppliers': suppliers, 'customers': customers});
    return {'suppliers': suppliers.length, 'customers': customers.length};
  }

  Future<List<Map<String, dynamic>>> listCachedTpvs() async {
    final section = await _db.getSection('tpvs');
    if (section is List && section.isNotEmpty) {
      return section
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    if (_connectivity.isConnected) {
      try {
        await syncTpvsVendorsAndWarehouses();
        final again = await _db.getSection('tpvs');
        if (again is List) {
          return again
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
      } catch (e) {
        print('⚠️ AdminInventory: sync TPVs: $e');
      }
    }
    return [];
  }

  // ---------------------------------------------------------------------------
  // Listas de precios (F6, D12) — Admin Lite
  //
  // Toda escritura pasa por la cola: `client_uuid` se genera y **se persiste
  // antes** de llamar a la RPC, y cada reintento reutiliza el mismo. La RPC es
  // la única vía: si falla no hay escritura directa de respaldo (el módulo
  // viejo de precios por TPV está retirado). Un SQLSTATE 42501 marca la
  // operación como rechazada y no reintentable.
  // ---------------------------------------------------------------------------
  static const String priceListsSection = 'price_lists';
  static const String priceListItemsSection = 'price_list_items';
  static const String priceListTpvsSection = 'price_list_tpvs';
  static const String priceListMetaSection = 'price_list_meta';
  static const String priceListIdMapSection = 'price_list_id_map';

  /// Metadatos de la caché de listas (`fn_lista_precio_listar`).
  Future<Map<String, dynamic>> priceListMeta() async {
    final raw = await _db.getSection(priceListMetaSection);
    if (raw is Map) return Map<String, dynamic>.from(raw);
    return const {};
  }

  /// Listas cacheadas (cabeceras), con su conteo y sus TPV.
  Future<List<Map<String, dynamic>>> listCachedPriceLists() async {
    return _leerSeccionLista(priceListsSection);
  }

  /// Ítems cacheados de una lista (`id_producto`, `usd`, nombre, SKU).
  Future<List<Map<String, dynamic>>> listCachedPriceListItems(
    int idLista,
  ) async {
    final items = await _leerSeccionLista(priceListItemsSection);
    final lista =
        items
            .where((i) => (i['id_lista'] as num?)?.toInt() == idLista)
            .toList();
    lista.sort((a, b) {
      final na = a['nombre']?.toString() ?? '';
      final nb = b['nombre']?.toString() ?? '';
      final c = na.compareTo(nb);
      if (c != 0) return c;
      return ((a['id_producto'] as num?)?.toInt() ?? 0).compareTo(
        (b['id_producto'] as num?)?.toInt() ?? 0,
      );
    });
    return lista;
  }

  /// `id_tpv → id_lista` según la caché local.
  Future<Map<int, int>> listCachedPriceListTpvAssignments() async {
    final rows = await _leerSeccionLista(priceListTpvsSection);
    final map = <int, int>{};
    for (final r in rows) {
      final idTpv = (r['id_tpv'] as num?)?.toInt();
      final idLista = (r['id_lista'] as num?)?.toInt();
      if (idTpv != null && idLista != null) map[idTpv] = idLista;
    }
    return map;
  }

  /// Recarga listas, ítems y asignaciones desde el servidor.
  ///
  /// Conserva las filas locales con `pending_local`: son cambios que todavía no
  /// subieron y no pueden desaparecer porque el servidor aún no los tiene.
  /// Devuelve cuántas listas quedaron cacheadas.
  Future<int> refreshPriceListsFromServer() async {
    final storeId = await _prefs.getIdTienda();
    if (storeId == null) throw StateError('Sin tienda para cargar listas');

    final response = await _supabase.rpc(
      'fn_lista_precio_listar',
      params: {'p_id_tienda': storeId},
    );
    final mapa =
        response is Map
            ? Map<String, dynamic>.from(response)
            : <String, dynamic>{};
    if (mapa['success'] != true) {
      throw StateError('fn_lista_precio_listar falló: $response');
    }

    final tasa = (mapa['tasa'] as num?)?.toDouble();
    final metodo = mapa['metodo_redondeo']?.toString();
    final listasRaw = mapa['listas'];
    final listas = listasRaw is List ? listasRaw : const [];

    final nombres = await _indiceNombresProductos();
    final headers = <Map<String, dynamic>>[];
    final items = <Map<String, dynamic>>[];
    final asignaciones = <Map<String, dynamic>>[];
    final ahora = DateTime.now().toIso8601String();

    for (final raw in listas) {
      if (raw is! Map) continue;
      final lista = Map<String, dynamic>.from(raw);
      final idLista = (lista['id_lista'] as num?)?.toInt();
      if (idLista == null) continue;
      final tpvsLista = lista['tpvs'];
      final tpvs = <Map<String, dynamic>>[];
      if (tpvsLista is List) {
        for (final t in tpvsLista) {
          if (t is! Map) continue;
          final idTpv = (t['id_tpv'] as num?)?.toInt();
          final denominacion = t['denominacion']?.toString();
          if (idTpv != null) {
            tpvs.add({'id_tpv': idTpv, 'denominacion': denominacion});
            asignaciones.add({
              'id_tpv': idTpv,
              'id_lista': idLista,
              'denominacion': denominacion,
              'pending_local': false,
            });
          }
        }
      }
      headers.add({
        'id_lista': idLista,
        'nombre': lista['nombre']?.toString() ?? '',
        'descripcion': lista['descripcion'],
        'es_activa': lista['es_activa'] == true,
        'productos': (lista['productos'] as num?)?.toInt() ?? 0,
        'tpvs': tpvs,
        'tasa': tasa,
        'metodo_redondeo': metodo,
        'pending_local': false,
        'updated_at': ahora,
      });

      if (idLista > 0) {
        final filas = await _supabase
            .from('app_dat_lista_precio_producto')
            .select('id_producto, precio_venta_usd')
            .eq('id_lista', idLista)
            .order('id_producto');
        for (final f in (filas as List)) {
          final map = Map<String, dynamic>.from(f as Map);
          final idProducto = (map['id_producto'] as num?)?.toInt();
          if (idProducto == null) continue;
          items.add({
            'id_lista': idLista,
            'id_producto': idProducto,
            'usd': (map['precio_venta_usd'] as num?)?.toDouble(),
            'nombre': nombres[idProducto]?['nombre'],
            'sku': nombres[idProducto]?['sku'],
            'pending_local': false,
            'updated_at': ahora,
          });
        }
      }
    }

    // Lo pendiente de subir gana: sigue en local hasta que la RPC lo confirme.
    final pendientesListas =
        (await _leerSeccionLista(priceListsSection))
            .where((l) => l['pending_local'] == true)
            .toList();
    final pendientesItems =
        (await _leerSeccionLista(priceListItemsSection))
            .where((i) => i['pending_local'] == true)
            .toList();
    final pendientesTpvs =
        (await _leerSeccionLista(priceListTpvsSection))
            .where((t) => t['pending_local'] == true)
            .toList();

    for (final p in pendientesListas) {
      final id = (p['id_lista'] as num?)?.toInt();
      headers.removeWhere((h) => (h['id_lista'] as num?)?.toInt() == id);
      headers.add(p);
    }
    for (final p in pendientesItems) {
      final idLista = (p['id_lista'] as num?)?.toInt();
      final idProducto = (p['id_producto'] as num?)?.toInt();
      items.removeWhere(
        (i) =>
            (i['id_lista'] as num?)?.toInt() == idLista &&
            (i['id_producto'] as num?)?.toInt() == idProducto,
      );
      items.add(p);
    }
    for (final p in pendientesTpvs) {
      final idTpv = (p['id_tpv'] as num?)?.toInt();
      asignaciones.removeWhere((a) => (a['id_tpv'] as num?)?.toInt() == idTpv);
      asignaciones.add(p);
    }

    await _db.mergeSections({
      priceListsSection: headers,
      priceListItemsSection: items,
      priceListTpvsSection: asignaciones,
      priceListMetaSection: {
        'id_tienda': storeId,
        'tasa': tasa,
        'metodo_redondeo': metodo,
        'actualizado': ahora,
      },
    });
    return headers.length;
  }

  /// Crea o edita la cabecera de una lista (y la activa o desactiva).
  ///
  /// [idLista] `null` = crear. Devuelve la respuesta del servidor, o
  /// `{success: true, pendiente: true}` si quedó en la cola.
  Future<Map<String, dynamic>> savePriceList({
    int? idLista,
    required String nombre,
    String? descripcion,
    required bool esActiva,
  }) async {
    final name = nombre.trim();
    if (name.isEmpty) throw Exception('Nombre de lista requerido');
    if (name.length > 120) {
      throw Exception('El nombre no puede pasar de 120 caracteres');
    }
    final storeId = await _prefs.getIdTienda();
    if (storeId == null) throw Exception('Sin tienda');

    final clientUuid = UuidGenerator.v4();
    final localId = idLista ?? -DateTime.now().millisecondsSinceEpoch;
    final desc = descripcion?.trim();
    final payload = <String, dynamic>{
      'id_lista': idLista,
      'local_id_lista': localId,
      'id_tienda': storeId,
      'nombre': name,
      'descripcion': (desc == null || desc.isEmpty) ? null : desc,
      'es_activa': esActiva,
    };

    await _aplicarCabeceraListaLocal(payload);
    return _encolarYSubirLista(
      clientUuid: clientUuid,
      opType: AdminOpType.priceListSave,
      payload: payload,
    );
  }

  /// Lote de altas/cambios/bajas de productos de la lista.
  ///
  /// `usd = null` quita el producto (base del «quitar en lote»). El lote es
  /// atómico en el servidor: si un producto no es de la tienda, la lista no
  /// cambia.
  ///
  /// Conflictos: **el último en llegar gana por producto**. Aquí se sobrescribe
  /// la fila local con el USD enviado y el servidor aplica el mismo criterio;
  /// el historial de quién cambió qué lo escribe la RPC (`fn_lista_precio_evento`)
  /// en la misma transacción. El cliente no fabrica un historial local.
  Future<Map<String, dynamic>> savePriceListItems({
    required int idLista,
    required List<Map<String, dynamic>> items,
  }) async {
    if (idLista == 0) throw Exception('Lista inválida');
    if (items.isEmpty) throw Exception('No hay productos que guardar');
    final normalizados = <Map<String, dynamic>>[];
    for (final raw in items) {
      final idProducto = (raw['id_producto'] as num?)?.toInt();
      if (idProducto == null || idProducto <= 0) {
        throw Exception('Producto inválido en el lote');
      }
      final usdRaw = raw['usd'];
      final usd = usdRaw == null ? null : (usdRaw as num).toDouble();
      if (usd != null && (usd <= 0 || usd.isNaN)) {
        throw Exception('USD inválido para el producto #$idProducto');
      }
      normalizados.add({'id_producto': idProducto, 'usd': usd});
    }

    final clientUuid = UuidGenerator.v4();
    final payload = <String, dynamic>{
      'id_lista': idLista,
      'items': normalizados,
    };
    await _aplicarItemsListaLocal(
      idLista: idLista,
      items: normalizados,
      marcarPendiente: true,
    );
    return _encolarYSubirLista(
      clientUuid: clientUuid,
      opType: AdminOpType.priceListItemsSave,
      payload: payload,
    );
  }

  /// Agrega por categoría (D27). USD inicial = USD general vigente del producto.
  ///
  /// Los productos sin USD general no se agregan; el servidor los devuelve en
  /// `sin_precio_usd` (S13). Localmente se aplican los que sí lo tienen para
  /// que la pantalla no espere la respuesta.
  ///
  /// Admin Lite agrega la **categoría completa** (no filtra subcategoría): el
  /// catálogo offline guarda el nombre de la subcategoría, no su id. El admin
  /// es quien ofrece el filtro fino por subcategoría.
  Future<Map<String, dynamic>> addPriceListCategory({
    required int idLista,
    required int idCategoria,
    int? idSubcategoria,
    bool soloNuevos = true,
  }) async {
    final candidatos = await _candidatosCategoria(
      idLista: idLista,
      idCategoria: idCategoria,
      idSubcategoria: idSubcategoria,
      soloNuevos: soloNuevos,
    );

    final clientUuid = UuidGenerator.v4();
    final payload = <String, dynamic>{
      'id_lista': idLista,
      'id_categoria': idCategoria,
      'id_subcategoria': idSubcategoria,
      'solo_nuevos': soloNuevos,
      'local_items': candidatos['items'],
    };
    await _aplicarItemsListaLocal(
      idLista: idLista,
      items: (candidatos['items'] as List).cast<Map<String, dynamic>>(),
      marcarPendiente: true,
    );
    final resultado = await _encolarYSubirLista(
      clientUuid: clientUuid,
      opType: AdminOpType.priceListAddCategory,
      payload: payload,
    );
    if (resultado['pendiente'] == true) {
      return {
        ...resultado,
        'agregados': (candidatos['items'] as List).length,
        'sin_precio_usd': candidatos['sin_precio_usd'],
      };
    }
    return resultado;
  }

  /// Ajuste porcentual masivo (D27) sobre toda la lista o la selección.
  ///
  /// Rechaza el lote completo si `porcentaje <= -100` o si algún USD quedaría
  /// `<= 0` (S15). El servidor lo vuelve a validar.
  Future<Map<String, dynamic>> adjustPriceListPercent({
    required int idLista,
    required double porcentaje,
    List<int>? idsProducto,
  }) async {
    final filtro = idsProducto?.toSet();
    final items = (await listCachedPriceListItems(idLista))
        .where(
          (i) =>
              filtro == null ||
              filtro.contains((i['id_producto'] as num?)?.toInt()),
        )
        .toList();
    if (items.isEmpty) throw Exception('La lista no tiene productos');
    final usds =
        items
            .map((i) => (i['usd'] as num?)?.toDouble())
            .whereType<double>()
            .toList();
    if (!ajustePorcentajeValido(porcentaje, usds)) {
      throw Exception(
        'El ajuste deja precios en cero o el porcentaje no es aplicable',
      );
    }

    final nuevos = <Map<String, dynamic>>[];
    for (final i in items) {
      final idProducto = (i['id_producto'] as num?)?.toInt();
      final usd = (i['usd'] as num?)?.toDouble();
      if (idProducto == null || usd == null) continue;
      nuevos.add({
        'id_producto': idProducto,
        'usd': ajusteUsdPorcentaje(usd, porcentaje),
      });
    }
    if (nuevos.isEmpty) throw Exception('No hay precios que ajustar');

    final clientUuid = UuidGenerator.v4();
    final payload = <String, dynamic>{
      'id_lista': idLista,
      'porcentaje': porcentaje,
      'ids_producto': idsProducto,
      'local_items': nuevos,
    };
    await _aplicarItemsListaLocal(
      idLista: idLista,
      items: nuevos,
      marcarPendiente: true,
    );
    final resultado = await _encolarYSubirLista(
      clientUuid: clientUuid,
      opType: AdminOpType.priceListAdjustPercent,
      payload: payload,
    );
    if (resultado['pendiente'] == true) {
      return {...resultado, 'afectados': nuevos.length};
    }
    return resultado;
  }

  /// Reemplaza el conjunto de TPV asignados a la lista.
  ///
  /// Un TPV con **otra** lista no se puede tomar desde aquí: el servidor lo
  /// rechaza (S9) y primero hay que desasignarlo desde la otra lista.
  Future<Map<String, dynamic>> assignPriceListTpvs({
    required int idLista,
    required List<int> idsTpv,
  }) async {
    final ids = idsTpv.map((e) => e).toSet().toList()..sort();
    for (final id in ids) {
      if (id <= 0) throw Exception('TPV pendiente de sync: $id');
    }

    final actuales = await listCachedPriceListTpvAssignments();
    if (actuales.isNotEmpty) {
      final ocupados = await _leerSeccionLista(priceListTpvsSection);
      for (final id in ids) {
        final otra = ocupados.firstWhere(
          (a) =>
              (a['id_tpv'] as num?)?.toInt() == id &&
              (a['id_lista'] as num?)?.toInt() != idLista,
          orElse: () => const {},
        );
        if (otra.isNotEmpty) {
          final nombre = otra['denominacion']?.toString() ?? 'TPV $id';
          throw Exception(
            '$nombre ya tiene otra lista asignada; '
            'desasígnalo desde esa lista primero',
          );
        }
      }
    }

    final clientUuid = UuidGenerator.v4();
    final payload = <String, dynamic>{'id_lista': idLista, 'ids_tpv': ids};
    await _aplicarAsignacionTpvsLocal(idLista: idLista, idsTpv: ids);
    final resultado = await _encolarYSubirLista(
      clientUuid: clientUuid,
      opType: AdminOpType.priceListAssignTpv,
      payload: payload,
    );
    if (resultado['pendiente'] == true) {
      return {
        ...resultado,
        'asignados': ids.length,
        'desasignados': 0,
      };
    }
    return resultado;
  }

  // --- Internos de listas de precios ---

  Future<List<Map<String, dynamic>>> _leerSeccionLista(String key) async {
    final raw = await _db.getSection(key);
    if (raw is! List) return [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  /// `id_producto → {nombre, sku}` desde el catálogo cacheado.
  Future<Map<int, Map<String, String?>>> _indiceNombresProductos() async {
    final agrupado = await _db.getProductsGroupedByCategory();
    final indice = <int, Map<String, String?>>{};
    for (final lista in agrupado.values) {
      for (final p in lista) {
        final id = (p['id'] as num?)?.toInt();
        if (id == null) continue;
        indice[id] = {
          'nombre': p['denominacion']?.toString(),
          'sku': p['sku']?.toString(),
        };
      }
    }
    return indice;
  }

  Future<int?> _idListaServidor(Object? raw) async {
    final id = (raw as num?)?.toInt();
    if (id == null) return null;
    if (id > 0) return id;
    final map = await _db.getSection(priceListIdMapSection);
    if (map is Map) {
      for (final e in map.entries) {
        if (e.key.toString() == '$id') {
          return (e.value as num?)?.toInt();
        }
      }
    }
    return null;
  }

  /// Id real de una lista creada offline; el mismo si ya es real o si aún no
  /// subió (en ese caso el editor sigue con el id local).
  Future<int> resolvePriceListId(int idLista) async {
    final real = await _idListaServidor(idLista);
    return real ?? idLista;
  }

  Future<int> _exigirIdListaServidor(Object? raw) async {
    final id = await _idListaServidor(raw);
    if (id == null) {
      throw StateError(
        'La cabecera de esta lista todavía no subió; '
        'se reintentará después de sincronizarla',
      );
    }
    return id;
  }

  /// Registra el id real de una lista creada offline y reescribe lo que apunte
  /// al id temporal (secciones locales y operaciones ya encoladas).
  Future<void> _registrarIdListaReal({
    required int idTemporal,
    required int idReal,
  }) async {
    if (idTemporal == idReal) return;
    final raw = await _db.getSection(priceListIdMapSection);
    final map =
        raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    map['$idTemporal'] = idReal;
    await _db.mergeSections({priceListIdMapSection: map});

    final listas = await _leerSeccionLista(priceListsSection);
    for (var i = 0; i < listas.length; i++) {
      if ((listas[i]['id_lista'] as num?)?.toInt() != idTemporal) continue;
      listas[i] = {...listas[i], 'id_lista': idReal};
    }
    final items = await _leerSeccionLista(priceListItemsSection);
    for (var i = 0; i < items.length; i++) {
      if ((items[i]['id_lista'] as num?)?.toInt() != idTemporal) continue;
      items[i] = {...items[i], 'id_lista': idReal};
    }
    final tpvs = await _leerSeccionLista(priceListTpvsSection);
    for (var i = 0; i < tpvs.length; i++) {
      if ((tpvs[i]['id_lista'] as num?)?.toInt() != idTemporal) continue;
      tpvs[i] = {...tpvs[i], 'id_lista': idReal};
    }
    await _db.mergeSections({
      priceListsSection: listas,
      priceListItemsSection: items,
      priceListTpvsSection: tpvs,
    });
    await _db.reemplazarIdListaEnOpsPendientes(
      idTemporal: idTemporal,
      idReal: idReal,
    );
  }

  Future<void> _aplicarCabeceraListaLocal(
    Map<String, dynamic> payload,
  ) async {
    final listas = await _leerSeccionLista(priceListsSection);
    final localId =
        (payload['local_id_lista'] as num?)?.toInt() ??
        (payload['id_lista'] as num?)?.toInt();
    if (localId == null) return;
    final fila = <String, dynamic>{
      'id_lista': localId,
      'nombre': payload['nombre'],
      'descripcion': payload['descripcion'],
      'es_activa': payload['es_activa'] == true,
      'pending_local': true,
      'updated_at': DateTime.now().toIso8601String(),
    };
    final idx = listas.indexWhere(
      (l) => (l['id_lista'] as num?)?.toInt() == localId,
    );
    if (idx >= 0) {
      listas[idx] = {
        ...listas[idx],
        ...fila,
        'productos': listas[idx]['productos'] ?? 0,
        'tpvs': listas[idx]['tpvs'] ?? const [],
      };
    } else {
      listas.add({...fila, 'productos': 0, 'tpvs': const []});
    }
    await _db.mergeSections({priceListsSection: listas});
  }

  Future<void> _aplicarItemsListaLocal({
    required int idLista,
    required List<Map<String, dynamic>> items,
    required bool marcarPendiente,
  }) async {
    final actuales = await _leerSeccionLista(priceListItemsSection);
    final indice = await _indiceNombresProductos();
    final ahora = DateTime.now().toIso8601String();
    for (final item in items) {
      final idProducto = (item['id_producto'] as num?)?.toInt();
      if (idProducto == null) continue;
      final usdRaw = item['usd'];
      final idx = actuales.indexWhere(
        (i) =>
            (i['id_lista'] as num?)?.toInt() == idLista &&
            (i['id_producto'] as num?)?.toInt() == idProducto,
      );
      if (usdRaw == null) {
        if (idx >= 0) actuales.removeAt(idx);
        continue;
      }
      final usd = (usdRaw as num).toDouble();
      if (usd <= 0) continue;
      final previo = idx >= 0 && idx < actuales.length ? actuales[idx] : null;
      final fila = <String, dynamic>{
        'id_lista': idLista,
        'id_producto': idProducto,
        'usd': usd,
        'nombre': indice[idProducto]?['nombre'] ?? previo?['nombre'],
        'sku': indice[idProducto]?['sku'] ?? previo?['sku'],
        'pending_local': marcarPendiente,
        'updated_at': ahora,
      };
      if (idx >= 0) {
        actuales[idx] = fila;
      } else {
        actuales.add(fila);
      }
    }
    await _db.mergeSections({priceListItemsSection: actuales});
    await _actualizarConteoLista(idLista);
  }

  Future<void> _actualizarConteoLista(int idLista) async {
    final listas = await _leerSeccionLista(priceListsSection);
    final items = await _leerSeccionLista(priceListItemsSection);
    final conteo =
        items.where((i) => (i['id_lista'] as num?)?.toInt() == idLista).length;
    for (var i = 0; i < listas.length; i++) {
      if ((listas[i]['id_lista'] as num?)?.toInt() != idLista) continue;
      listas[i] = {...listas[i], 'productos': conteo};
    }
    await _db.mergeSections({priceListsSection: listas});
  }

  Future<void> _aplicarAsignacionTpvsLocal({
    required int idLista,
    required List<int> idsTpv,
  }) async {
    final actuales = await _leerSeccionLista(priceListTpvsSection);
    final listas = await _leerSeccionLista(priceListsSection);
    final tpvsCache = await _leerSeccionLista('tpvs');
    final seleccionados = idsTpv.toSet();
    final denominaciones = <int, String?>{};
    for (final t in tpvsCache) {
      final id = (t['id'] as num?)?.toInt();
      if (id != null) denominaciones[id] = t['denominacion']?.toString();
    }
    for (final a in actuales) {
      final id = (a['id_tpv'] as num?)?.toInt();
      if (id != null) {
        denominaciones[id] ??= a['denominacion']?.toString();
      }
    }
    // Los TPV de esta lista que ya no vienen se desasignan.
    actuales.removeWhere(
      (a) =>
          (a['id_lista'] as num?)?.toInt() == idLista &&
          !seleccionados.contains((a['id_tpv'] as num?)?.toInt()),
    );
    // Los que ya estaban en esta lista se quedan; los nuevos entran pendientes.
    final yaEnLista =
        actuales
            .where((a) => (a['id_lista'] as num?)?.toInt() == idLista)
            .map((a) => (a['id_tpv'] as num?)?.toInt())
            .whereType<int>()
            .toSet();
    for (final idTpv in idsTpv) {
      if (yaEnLista.contains(idTpv)) continue;
      actuales.add({
        'id_tpv': idTpv,
        'id_lista': idLista,
        'denominacion': denominaciones[idTpv],
        'pending_local': true,
      });
    }
    await _db.mergeSections({priceListTpvsSection: actuales});

    final tpvsLista =
        idsTpv
            .map(
              (id) => {
                'id_tpv': id,
                'denominacion': denominaciones[id],
              },
            )
            .toList();
    for (var i = 0; i < listas.length; i++) {
      if ((listas[i]['id_lista'] as num?)?.toInt() != idLista) continue;
      listas[i] = {...listas[i], 'tpvs': tpvsLista};
    }
    await _db.mergeSections({priceListsSection: listas});
  }

  /// Productos de una categoría que pueden entrar en la lista ahora mismo.
  Future<Map<String, dynamic>> _candidatosCategoria({
    required int idLista,
    required int idCategoria,
    int? idSubcategoria,
    required bool soloNuevos,
  }) async {
    final productos = await _db.getProductsByCategory('$idCategoria');
    final actuales = await listCachedPriceListItems(idLista);
    final presentes =
        actuales
            .map((i) => (i['id_producto'] as num?)?.toInt())
            .whereType<int>()
            .toSet();
    final sub = idSubcategoria;
    final items = <Map<String, dynamic>>[];
    final sinPrecio = <int>[];
    for (final p in productos) {
      final id = (p['id'] as num?)?.toInt();
      if (id == null) continue;
      if (sub != null) {
        final idSub = (p['id_subcategoria'] as num?)?.toInt();
        if (idSub != null && idSub != sub) continue;
      }
      if (soloNuevos && presentes.contains(id)) continue;
      final usd = (p['precio_venta_usd'] as num?)?.toDouble();
      if (usd == null || usd <= 0) {
        sinPrecio.add(id);
        continue;
      }
      items.add({'id_producto': id, 'usd': usd});
    }
    return {'items': items, 'sin_precio_usd': sinPrecio};
  }

  /// Persiste la operación y, si hay red y sesión, la sube reutilizando el
  /// mismo `client_uuid`. Nunca hay una segunda vía de escritura.
  Future<Map<String, dynamic>> _encolarYSubirLista({
    required String clientUuid,
    required String opType,
    required Map<String, dynamic> payload,
  }) async {
    await _db.enqueueAdminOp(
      clientUuid: clientUuid,
      opType: opType,
      payload: await _stampPayload(payload),
    );

    if (_connectivity.isConnected && _supabase.auth.currentUser != null) {
      try {
        final respuesta = await _subirOpLista(opType, clientUuid, payload);
        await _db.markAdminOpSynced(clientUuid);
        await _aplicarRespuestaLista(opType, payload, respuesta);
        return {...respuesta, 'pendiente': false};
      } on AdminOpRechazada {
        rethrow;
      } catch (e) {
        debugPrint('⚠️ AdminInventory: lista de precios encolada: $e');
      }
    }
    return {
      'success': true,
      'pendiente': true,
      'idempotent': false,
      'id_lista': payload['local_id_lista'] ?? payload['id_lista'],
    };
  }

  /// Despacha y aplica la política de 42501 (rechazada, no reintentable).
  Future<Map<String, dynamic>> _subirOpLista(
    String opType,
    String clientUuid,
    Map<String, dynamic> payload,
  ) async {
    try {
      switch (opType) {
        case AdminOpType.priceListSave:
          return await _syncPriceListSave(clientUuid, payload);
        case AdminOpType.priceListItemsSave:
          return await _syncPriceListItemsSave(clientUuid, payload);
        case AdminOpType.priceListAddCategory:
          return await _syncPriceListAddCategory(clientUuid, payload);
        case AdminOpType.priceListAdjustPercent:
          return await _syncPriceListAdjustPercent(clientUuid, payload);
        case AdminOpType.priceListAssignTpv:
          return await _syncPriceListAssignTpv(clientUuid, payload);
      }
      throw StateError('Operación de lista desconocida: $opType');
    } catch (e) {
      final motivo = _motivoRechazoPermanente(e);
      if (motivo != null) {
        await _db.descartarAdminOp(
          clientUuid,
          motivo: motivo,
          tipo: 'rechazada',
        );
        await _marcarErrorLocalLista(opType, payload, motivo);
        throw AdminOpRechazada(motivo, opType);
      }
      rethrow;
    }
  }

  /// Motivo por el que una operación de lista **no se debe reintentar**.
  ///
  /// - `42501`: sin permisos de gerente/dueño en la tienda.
  /// - `22023` / `22P02`: datos rechazados de forma definitiva (producto de otra
  ///   tienda, lista inexistente, TPV con otra lista...). Reintentar el mismo
  ///   payload nunca va a funcionar; corregirlo desde la pantalla crea otra
  ///   operación con un `client_uuid` nuevo.
  ///
  /// El resto de errores (red, 5xx, timeouts) se quedan pendientes para el
  /// siguiente sync.
  String? _motivoRechazoPermanente(Object e) {
    String? codigo;
    var mensaje = '';
    if (e is PostgrestException) {
      codigo = e.code;
      mensaje = e.message;
    }
    final texto = mensaje.isNotEmpty ? mensaje : e.toString();
    if (codigo == '42501' || texto.contains('42501')) {
      return 'El servidor rechazó la operación (SQLSTATE 42501: sin permisos '
          'de gerente/dueño en esta tienda). No se reintenta.';
    }
    if (codigo == '22023' ||
        codigo == '22P02' ||
        texto.contains('22023') ||
        texto.contains('22P02')) {
      return 'El servidor rechazó los datos (SQLSTATE ${codigo ?? '22023'}): '
          '$texto. No se reintenta; corrige la lista y vuelve a guardar.';
    }
    return null;
  }

  /// Aplica lo que devolvió el servidor tras subir una operación de lista.
  Future<void> _aplicarRespuestaLista(
    String opType,
    Map<String, dynamic> payload,
    Map<String, dynamic> respuesta,
  ) async {
    if (opType == AdminOpType.priceListSave) {
      final localId =
          (payload['local_id_lista'] as num?)?.toInt() ??
          (payload['id_lista'] as num?)?.toInt();
      final realId = (respuesta['id_lista'] as num?)?.toInt();
      if (localId != null && realId != null) {
        await _registrarIdListaReal(idTemporal: localId, idReal: realId);
      }
    }
    if (opType == AdminOpType.priceListAddCategory ||
        opType == AdminOpType.priceListAdjustPercent) {
      final agregados = respuesta['agregados'] ?? respuesta['afectados'];
      if (agregados is num) {
        // El servidor ya contabilizó; refrescar conteos locales.
        final idLista = await _idListaServidor(payload['id_lista']);
        if (idLista != null) await _actualizarConteoLista(idLista);
      }
    }
    await _limpiarPendingLocalLista(opType, payload);
  }

  Future<void> _limpiarPendingLocalLista(
    String opType,
    Map<String, dynamic> payload,
  ) async {
    Future<void> limpiarEn(String seccion, bool Function(Map<String, dynamic>) filtro) async {
      final filas = await _leerSeccionLista(seccion);
      var cambio = false;
      for (var i = 0; i < filas.length; i++) {
        if (filas[i]['pending_local'] != true) continue;
        if (!filtro(filas[i])) continue;
        filas[i] = {...filas[i], 'pending_local': false, 'error_local': null};
        cambio = true;
      }
      if (cambio) await _db.mergeSections({seccion: filas});
    }

    final idLista = (payload['id_lista'] as num?)?.toInt();

    switch (opType) {
      case AdminOpType.priceListSave:
        final localId =
            (payload['local_id_lista'] as num?)?.toInt() ?? idLista;
        // Tras registrar el id real, la fila local ya vive en ese id: se
        // resuelve desde el id local para no dejarla «pendiente» para siempre.
        final real = await _idListaServidor(localId);
        await limpiarEn(
          priceListsSection,
          (l) =>
              (l['id_lista'] as num?)?.toInt() == localId ||
              (real != null && (l['id_lista'] as num?)?.toInt() == real),
        );
        break;
      case AdminOpType.priceListItemsSave:
        final ids =
            (payload['items'] as List? ?? const [])
                .whereType<Map>()
                .map((e) => (e['id_producto'] as num?)?.toInt())
                .whereType<int>()
                .toSet();
        final real = await _idListaServidor(idLista);
        await limpiarEn(
          priceListItemsSection,
          (i) =>
              (real != null && (i['id_lista'] as num?)?.toInt() == real) &&
              ids.contains((i['id_producto'] as num?)?.toInt()),
        );
        break;
      case AdminOpType.priceListAddCategory:
      case AdminOpType.priceListAdjustPercent:
        final ids =
            (payload['local_items'] as List? ?? const [])
                .whereType<Map>()
                .map((e) => (e['id_producto'] as num?)?.toInt())
                .whereType<int>()
                .toSet();
        final real = await _idListaServidor(idLista);
        await limpiarEn(
          priceListItemsSection,
          (i) =>
              (real != null && (i['id_lista'] as num?)?.toInt() == real) &&
              ids.contains((i['id_producto'] as num?)?.toInt()),
        );
        break;
      case AdminOpType.priceListAssignTpv:
        final ids =
            (payload['ids_tpv'] as List? ?? const [])
                .map((e) => (e as num?)?.toInt())
                .whereType<int>()
                .toSet();
        final real = await _idListaServidor(idLista);
        await limpiarEn(
          priceListTpvsSection,
          (a) => a['id_tpv'] != null &&
              ids.contains((a['id_tpv'] as num?)?.toInt()) &&
              (real == null ||
                  (a['id_lista'] as num?)?.toInt() == real ||
                  (a['id_lista'] as num?)?.toInt() == idLista),
        );
        break;
    }
  }

  /// Marca el resultado local como fallido para que no parezca sincronizado.
  ///
  /// Una operación rechazada no se reintenta: las filas optimistas dejan de
  /// mostrar «pendiente sync» y muestran el motivo. La caché se sobrescribe en
  /// la siguiente descarga del servidor.
  Future<void> _marcarErrorLocalLista(
    String opType,
    Map<String, dynamic> payload,
    String motivo,
  ) async {
    final idLista = (payload['id_lista'] as num?)?.toInt();

    Future<void> marcarEn(
      String seccion,
      bool Function(Map<String, dynamic>) filtro,
    ) async {
      final filas = await _leerSeccionLista(seccion);
      var cambio = false;
      for (var i = 0; i < filas.length; i++) {
        if (!filtro(filas[i])) continue;
        filas[i] = {
          ...filas[i],
          'pending_local': false,
          'error_local': motivo,
        };
        cambio = true;
      }
      if (cambio) await _db.mergeSections({seccion: filas});
    }

    final real = await _idListaServidor(idLista) ?? idLista;

    switch (opType) {
      case AdminOpType.priceListSave:
        await marcarEn(
          priceListsSection,
          (l) => (l['id_lista'] as num?)?.toInt() == real,
        );
        break;
      case AdminOpType.priceListItemsSave:
      case AdminOpType.priceListAddCategory:
      case AdminOpType.priceListAdjustPercent:
        final ids =
            (payload['items'] ?? payload['local_items'] ?? const [])
                .whereType<Map>()
                .map((e) => (e['id_producto'] as num?)?.toInt())
                .whereType<int>()
                .toSet();
        await marcarEn(
          priceListItemsSection,
          (i) =>
              (i['id_lista'] as num?)?.toInt() == real &&
              ids.contains((i['id_producto'] as num?)?.toInt()),
        );
        break;
      case AdminOpType.priceListAssignTpv:
        final ids =
            (payload['ids_tpv'] as List? ?? const [])
                .map((e) => (e as num?)?.toInt())
                .whereType<int>()
                .toSet();
        await marcarEn(
          priceListTpvsSection,
          (a) =>
              (a['id_lista'] as num?)?.toInt() == real &&
              ids.contains((a['id_tpv'] as num?)?.toInt()),
        );
        break;
    }
  }

  /// Sube la cabecera. `p_id_lista = null` crea la lista.
  Future<Map<String, dynamic>> _syncPriceListSave(
    String clientUuid,
    Map<String, dynamic> payload,
  ) async {
    final idLista = await _idListaServidor(payload['id_lista']);
    final response = await _supabase.rpc(
      'fn_lista_precio_guardar',
      params: {
        'p_client_uuid': clientUuid,
        'p_id_lista': idLista,
        'p_id_tienda': payload['id_tienda'],
        'p_nombre': payload['nombre'],
        'p_descripcion': payload['descripcion'],
        'p_es_activa': payload['es_activa'],
        'p_origen': 'admin_lite',
      },
    );
    return _exigirRespuestaLista(response, 'fn_lista_precio_guardar');
  }

  Future<Map<String, dynamic>> _syncPriceListItemsSave(
    String clientUuid,
    Map<String, dynamic> payload,
  ) async {
    final idLista = await _exigirIdListaServidor(payload['id_lista']);
    final items =
        (payload['items'] as List)
            .whereType<Map>()
            .map(
              (e) => {
                'id_producto': (e['id_producto'] as num?)?.toInt(),
                'usd': (e['usd'] as num?)?.toDouble(),
              },
            )
            .where((e) => e['id_producto'] != null)
            .toList();
    final response = await _supabase.rpc(
      'fn_lista_precio_items_guardar',
      params: {
        'p_client_uuid': clientUuid,
        'p_id_lista': idLista,
        'p_items': items,
        'p_origen': 'admin_lite',
      },
    );
    return _exigirRespuestaLista(response, 'fn_lista_precio_items_guardar');
  }

  Future<Map<String, dynamic>> _syncPriceListAddCategory(
    String clientUuid,
    Map<String, dynamic> payload,
  ) async {
    final idLista = await _exigirIdListaServidor(payload['id_lista']);
    final response = await _supabase.rpc(
      'fn_lista_precio_agregar_categoria',
      params: {
        'p_client_uuid': clientUuid,
        'p_id_lista': idLista,
        'p_id_categoria': payload['id_categoria'],
        'p_id_subcategoria': payload['id_subcategoria'],
        'p_solo_nuevos': payload['solo_nuevos'] ?? true,
        'p_origen': 'admin_lite',
      },
    );
    return _exigirRespuestaLista(response, 'fn_lista_precio_agregar_categoria');
  }

  Future<Map<String, dynamic>> _syncPriceListAdjustPercent(
    String clientUuid,
    Map<String, dynamic> payload,
  ) async {
    final idLista = await _exigirIdListaServidor(payload['id_lista']);
    final idsRaw = payload['ids_producto'];
    final ids =
        idsRaw is List
            ? idsRaw
                .map((e) => (e as num?)?.toInt())
                .whereType<int>()
                .toList()
            : null;
    final response = await _supabase.rpc(
      'fn_lista_precio_ajuste_porcentaje',
      params: {
        'p_client_uuid': clientUuid,
        'p_id_lista': idLista,
        'p_porcentaje': payload['porcentaje'],
        'p_ids_producto': ids,
        'p_origen': 'admin_lite',
      },
    );
    return _exigirRespuestaLista(response, 'fn_lista_precio_ajuste_porcentaje');
  }

  Future<Map<String, dynamic>> _syncPriceListAssignTpv(
    String clientUuid,
    Map<String, dynamic> payload,
  ) async {
    final idLista = await _exigirIdListaServidor(payload['id_lista']);
    final ids =
        (payload['ids_tpv'] as List)
            .map((e) => (e as num?)?.toInt())
            .whereType<int>()
            .toList();
    final response = await _supabase.rpc(
      'fn_lista_precio_asignar_tpv',
      params: {
        'p_client_uuid': clientUuid,
        'p_id_lista': idLista,
        'p_ids_tpv': ids,
        'p_origen': 'admin_lite',
      },
    );
    return _exigirRespuestaLista(response, 'fn_lista_precio_asignar_tpv');
  }

  Map<String, dynamic> _exigirRespuestaLista(dynamic response, String rpc) {
    if (response is! Map ||
        response['success'] != true ||
        response['idempotent'] is! bool) {
      throw StateError('Respuesta inválida de $rpc: $response');
    }
    return Map<String, dynamic>.from(response);
  }

  /// Cache TPVs de la tienda + vendedores + almacenes.
  ///
  /// Ya **no** lee `app_dat_precio_tpv` (módulo retirado, D10/F6): los precios
  /// por TPV viven en las listas de precios.
  Future<Map<String, int>> syncTpvsVendorsAndWarehouses() async {
    final storeId = await _prefs.getIdTienda();
    if (storeId == null) {
      return {'tpvs': 0, 'vendors': 0, 'warehouses': 0};
    }

    final almacenesRaw = await _supabase
        .from('app_dat_almacen')
        .select('id, denominacion, id_tienda')
        .eq('id_tienda', storeId)
        .order('denominacion');
    final warehouses =
        (almacenesRaw as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
    final warehouseNames = <int, String>{
      for (final w in warehouses)
        if ((w['id'] as num?) != null)
          (w['id'] as num).toInt(): w['denominacion']?.toString() ?? '',
    };

    final tpvsRaw = await _supabase
        .from('app_dat_tpv')
        .select('id, denominacion, id_almacen, id_tienda')
        .eq('id_tienda', storeId)
        .order('denominacion');

    final tpvs = <Map<String, dynamic>>[];
    for (final row in (tpvsRaw as List)) {
      final map = Map<String, dynamic>.from(row as Map);
      final idAlmacen = (map['id_almacen'] as num?)?.toInt();
      tpvs.add({
        ...map,
        'almacen': idAlmacen != null ? warehouseNames[idAlmacen] : null,
      });
    }
    final tpvNames = <int, String>{
      for (final t in tpvs)
        if ((t['id'] as num?) != null)
          (t['id'] as num).toInt(): t['denominacion']?.toString() ?? '',
    };

    // Vendedores de la tienda
    final trabajadores = await _supabase
        .from('app_dat_trabajadores')
        .select('id, nombres, apellidos, id_roll, id_tienda, user_mail, uuid')
        .eq('id_tienda', storeId);
    final trabajadorIds =
        (trabajadores as List)
            .map((t) => t['id'])
            .where((id) => id != null)
            .toList();

    final vendors = <Map<String, dynamic>>[];
    if (trabajadorIds.isNotEmpty) {
      final vendedores = await _supabase
          .from('app_dat_vendedor')
          .select('''
            id, uuid, id_tpv, id_trabajador, permitir_customizar_precio_venta,
            trabajador:app_dat_trabajadores(
              id, nombres, apellidos, id_roll, user_mail, uuid
            )
          ''')
          .inFilter('id_trabajador', trabajadorIds);

      final registered = await _prefs.getOfflineUsersForStore(storeId);
      final registeredEmails =
          registered
              .map((u) => u['email']?.toString().toLowerCase())
              .whereType<String>()
              .toSet();

      for (final raw in (vendedores as List)) {
        final v = Map<String, dynamic>.from(raw as Map);
        final trab =
            v['trabajador'] is Map
                ? Map<String, dynamic>.from(v['trabajador'] as Map)
                : <String, dynamic>{};
        final idTpv = (v['id_tpv'] as num?)?.toInt();
        final email = (trab['user_mail'] ?? '').toString().trim();
        vendors.add({
          'id': v['id'],
          'uuid': v['uuid'] ?? trab['uuid'],
          'id_tpv': idTpv,
          'id_trabajador': v['id_trabajador'] ?? trab['id'],
          'nombres': trab['nombres'] ?? '',
          'apellidos': trab['apellidos'] ?? '',
          'email': email,
          'permitir_customizar_precio_venta':
              v['permitir_customizar_precio_venta'] == true,
          'tpv_nombre': idTpv != null ? tpvNames[idTpv] : null,
          'registered_offline':
              email.isNotEmpty &&
              registeredEmails.contains(email.toLowerCase()),
        });
      }
    }

    await _db.mergeSections({
      'tpvs': tpvs,
      'vendors': vendors,
      'warehouses': warehouses,
    });
    return {
      'tpvs': tpvs.length,
      'vendors': vendors.length,
      'warehouses': warehouses.length,
    };
  }

  Future<List<Map<String, dynamic>>> listCachedVendors({String? query}) async {
    final section = await _db.getSection('vendors');
    var list = <Map<String, dynamic>>[];
    if (section is List) {
      list =
          section
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
    }
    if (list.isEmpty && _connectivity.isConnected) {
      try {
        await syncTpvsVendorsAndWarehouses();
        final again = await _db.getSection('vendors');
        if (again is List) {
          list =
              again
                  .whereType<Map>()
                  .map((e) => Map<String, dynamic>.from(e))
                  .toList();
        }
      } catch (e) {
        print('⚠️ AdminInventory: sync vendors: $e');
      }
    }
    final q = query?.trim().toLowerCase();
    if (q != null && q.isNotEmpty) {
      list =
          list.where((v) {
            final name =
                '${v['nombres'] ?? ''} ${v['apellidos'] ?? ''}'.toLowerCase();
            final email = v['email']?.toString().toLowerCase() ?? '';
            final tpv = v['tpv_nombre']?.toString().toLowerCase() ?? '';
            return name.contains(q) || email.contains(q) || tpv.contains(q);
          }).toList();
    }
    list.sort((a, b) {
      final na = '${a['nombres'] ?? ''} ${a['apellidos'] ?? ''}';
      final nb = '${b['nombres'] ?? ''} ${b['apellidos'] ?? ''}';
      return na.compareTo(nb);
    });
    return list;
  }

  Future<List<Map<String, dynamic>>> listCachedWarehouses() async {
    final section = await _db.getSection('warehouses');
    if (section is List && section.isNotEmpty) {
      return section
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    // Fallback: únicos desde layouts
    final layouts = await listCachedLayouts();
    final seen = <int>{};
    final out = <Map<String, dynamic>>[];
    for (final l in layouts) {
      final id = (l['id_almacen'] as num?)?.toInt();
      if (id == null || seen.contains(id)) continue;
      seen.add(id);
      out.add({'id': id, 'denominacion': l['almacen'] ?? 'Almacén $id'});
    }
    return out;
  }

  Future<void> createTpvOffline({
    required String denominacion,
    required int idAlmacen,
    String? almacenNombre,
  }) async {
    final storeId = await _prefs.getIdTienda();
    if (storeId == null) throw Exception('Sin tienda');
    final name = denominacion.trim();
    if (name.isEmpty) throw Exception('Nombre de TPV requerido');

    final clientUuid = UuidGenerator.v4();
    final tempId = -DateTime.now().millisecondsSinceEpoch;
    final payload = {
      'temp_id': tempId,
      'denominacion': name,
      'id_almacen': idAlmacen,
      'id_tienda': storeId,
      'almacen': almacenNombre,
    };

    final tpvs = await listCachedTpvs();
    tpvs.add({
      'id': tempId,
      'denominacion': name,
      'id_almacen': idAlmacen,
      'id_tienda': storeId,
      'almacen': almacenNombre,
      'pending_local': true,
    });
    await _db.mergeSections({'tpvs': tpvs});

    if (_connectivity.isConnected && _supabase.auth.currentUser != null) {
      try {
        await _syncTpvCreate(clientUuid, payload);
        await syncTpvsVendorsAndWarehouses();
        return;
      } catch (e) {
        print('⚠️ AdminInventory: fallo online create TPV, encolando: $e');
      }
    }

    await _db.enqueueAdminOp(
      clientUuid: clientUuid,
      opType: AdminOpType.tpvCreate,
      payload: await _stampPayload(payload),
    );
  }

  Future<void> updateTpvOffline({
    required int idTpv,
    required String denominacion,
  }) async {
    final name = denominacion.trim();
    if (name.isEmpty) throw Exception('Nombre de TPV requerido');
    if (idTpv < 0) {
      throw Exception('TPV pendiente de sync; espera a sincronizar');
    }

    final clientUuid = UuidGenerator.v4();
    final payload = {'id': idTpv, 'denominacion': name};

    final tpvs = await listCachedTpvs();
    for (var i = 0; i < tpvs.length; i++) {
      if ((tpvs[i]['id'] as num?)?.toInt() == idTpv) {
        tpvs[i] = {...tpvs[i], 'denominacion': name, 'pending_local': true};
      }
    }
    await _db.mergeSections({'tpvs': tpvs});

    if (_connectivity.isConnected && _supabase.auth.currentUser != null) {
      try {
        await _syncTpvUpdate(clientUuid, payload);
        return;
      } catch (e) {
        print('⚠️ AdminInventory: fallo online update TPV, encolando: $e');
      }
    }

    await _db.enqueueAdminOp(
      clientUuid: clientUuid,
      opType: AdminOpType.tpvUpdate,
      payload: await _stampPayload(payload),
    );
  }

  Future<void> assignVendorToTpvOffline({
    required int vendorId,
    required int idTpv,
    String? tpvNombre,
  }) async {
    if (vendorId < 0 || idTpv < 0) {
      throw Exception('IDs temporales: sincroniza primero');
    }
    final clientUuid = UuidGenerator.v4();
    final payload = {
      'id_vendedor': vendorId,
      'id_tpv': idTpv,
      'tpv_nombre': tpvNombre,
    };

    final vendors = await listCachedVendors();
    for (var i = 0; i < vendors.length; i++) {
      if ((vendors[i]['id'] as num?)?.toInt() == vendorId) {
        vendors[i] = {
          ...vendors[i],
          'id_tpv': idTpv,
          'tpv_nombre': tpvNombre,
          'pending_local': true,
        };
      }
    }
    await _db.mergeSections({'vendors': vendors});

    // Si el vendedor está registrado offline, actualizar su idTpv local.
    try {
      final storeId = await _prefs.getIdTienda();
      if (storeId != null) {
        final users = await _prefs.getOfflineUsersForStore(storeId);
        final vendor = vendors.cast<Map<String, dynamic>?>().firstWhere(
          (v) => (v?['id'] as num?)?.toInt() == vendorId,
          orElse: () => null,
        );
        final email = vendor?['email']?.toString().toLowerCase();
        if (email != null && email.isNotEmpty) {
          for (final u in users) {
            if ((u['email']?.toString().toLowerCase() ?? '') == email) {
              await _prefs.upsertOfflineUserProfile({...u, 'idTpv': idTpv});
            }
          }
        }
      }
    } catch (e) {
      print('⚠️ No se pudo actualizar offline user TPV: $e');
    }

    if (_connectivity.isConnected && _supabase.auth.currentUser != null) {
      try {
        await _syncVendorAssignTpv(clientUuid, payload);
        return;
      } catch (e) {
        print('⚠️ AdminInventory: fallo online assign TPV, encolando: $e');
      }
    }

    await _db.enqueueAdminOp(
      clientUuid: clientUuid,
      opType: AdminOpType.vendorAssignTpv,
      payload: await _stampPayload(payload),
    );
  }

  Future<void> updateVendorCustomizeFlagOffline({
    required int vendorId,
    required bool permitirCustomizar,
  }) async {
    if (vendorId < 0) throw Exception('Vendedor pendiente de sync');
    final clientUuid = UuidGenerator.v4();
    final payload = {
      'id_vendedor': vendorId,
      'permitir_customizar_precio_venta': permitirCustomizar,
    };

    final vendors = await listCachedVendors();
    for (var i = 0; i < vendors.length; i++) {
      if ((vendors[i]['id'] as num?)?.toInt() == vendorId) {
        vendors[i] = {
          ...vendors[i],
          'permitir_customizar_precio_venta': permitirCustomizar,
          'pending_local': true,
        };
      }
    }
    await _db.mergeSections({'vendors': vendors});

    if (_connectivity.isConnected && _supabase.auth.currentUser != null) {
      try {
        await _syncVendorUpdateFlags(clientUuid, payload);
        return;
      } catch (e) {
        print('⚠️ AdminInventory: fallo online vendor flags, encolando: $e');
      }
    }

    await _db.enqueueAdminOp(
      clientUuid: clientUuid,
      opType: AdminOpType.vendorUpdateFlags,
      payload: await _stampPayload(payload),
    );
  }

  /// Extracción de inventario (sale stock). Offline → cola.
  Future<void> registerExtraction({
    required List<Map<String, dynamic>> productos,
    required int idMotivoOperacion,
    required String autorizadoPor,
    String observaciones = '',
    int estadoInicial = 2,
  }) async {
    final storeId = await _prefs.getIdTienda();
    final userId = _supabase.auth.currentUser?.id ?? await _prefs.getUserId();
    if (storeId == null || userId == null) {
      throw Exception('Sin tienda o usuario autenticado');
    }
    if (productos.isEmpty) {
      throw Exception('Agrega al menos un producto');
    }

    final clientUuid = UuidGenerator.v4();
    final payload = {
      'id_tienda': storeId,
      'id_motivo_operacion': idMotivoOperacion,
      'autorizado_por': autorizadoPor,
      'observaciones': observaciones,
      'estado_inicial': estadoInicial,
      'productos': productos,
      'uuid': userId,
    };

    for (final p in productos) {
      final id = (p['id_producto'] as num?)?.toInt();
      final qty = (p['cantidad'] as num?)?.toDouble() ?? 0;
      // FASE 5: la linea ya trae su presentacion; el delta local debe usarla.
      final presId = (p['id_presentacion'] as num?)?.toInt();
      if (id != null && qty != 0) {
        await _applyStockDeltaLocally(
          productId: id,
          delta: -qty,
          presentationId: presId,
        );
      }
    }

    if (_connectivity.isConnected && _supabase.auth.currentUser != null) {
      try {
        await _syncExtraction(clientUuid, payload);
        return;
      } catch (e) {
        print('⚠️ AdminInventory: fallo online extracción, encolando: $e');
      }
    }

    await _db.enqueueAdminOp(
      clientUuid: clientUuid,
      opType: AdminOpType.extraction,
      payload: await _stampPayload(payload),
    );
  }

  /// Transferencia entre layouts. Offline → cola.
  /// Limitación: el cache de stock del vendedor es agregado; se resta del
  /// producto si el layout origen coincide con su `id_ubicacion` en cache.
  Future<void> registerTransfer({
    required int idLayoutOrigen,
    required int idLayoutDestino,
    required List<Map<String, dynamic>> productos,
    required String entregadoPor,
    required String transportadoPor,
    required String recibidoPor,
    String observaciones = '',
    bool completarOperaciones = true,
  }) async {
    final storeId = await _prefs.getIdTienda();
    final userId = _supabase.auth.currentUser?.id ?? await _prefs.getUserId();
    if (storeId == null || userId == null) {
      throw Exception('Sin tienda o usuario autenticado');
    }
    if (idLayoutOrigen == idLayoutDestino) {
      throw Exception('Origen y destino deben ser distintos');
    }
    if (productos.isEmpty) {
      throw Exception('Agrega al menos un producto');
    }

    final clientUuid = UuidGenerator.v4();
    final payload = {
      'id_tienda': storeId,
      'id_layout_origen': idLayoutOrigen,
      'id_layout_destino': idLayoutDestino,
      'productos': productos,
      'autorizado_por': entregadoPor,
      'entregado_por': entregadoPor,
      'transportado_por': transportadoPor,
      'recibido_por': recibidoPor,
      'observaciones': observaciones,
      'completar_operaciones': completarOperaciones,
      'uuid': userId,
      'moneda_factura': 'USD',
    };

    for (final p in productos) {
      final id = (p['id_producto'] as num?)?.toInt();
      final qty = (p['cantidad'] as num?)?.toDouble() ?? 0;
      // FASE 5: la linea ya trae su presentacion; el delta local debe usarla.
      final presId = (p['id_presentacion'] as num?)?.toInt();
      if (id == null || qty == 0) continue;
      final product = await _db.getProductById(id);
      int? productLayout;
      final detalles = product?['detalles_completos'];
      if (detalles is Map) {
        final inv = detalles['inventario'];
        if (inv is List && inv.isNotEmpty && inv.first is Map) {
          productLayout =
              (inv.first['id_ubicacion'] as num?)?.toInt() ??
              (inv.first['ubicacion'] is Map
                  ? (inv.first['ubicacion']['id'] as num?)?.toInt()
                  : null);
        }
      }
      // Solo ajustar cache visible si el stock cacheado es del layout origen.
      if (productLayout == null || productLayout == idLayoutOrigen) {
        await _applyStockDeltaLocally(
          productId: id,
          delta: -qty,
          presentationId: presId,
        );
      }
    }

    if (_connectivity.isConnected && _supabase.auth.currentUser != null) {
      try {
        await _syncTransfer(clientUuid, payload);
        return;
      } catch (e) {
        print('⚠️ AdminInventory: fallo online transferencia, encolando: $e');
      }
    }

    await _db.enqueueAdminOp(
      clientUuid: clientUuid,
      opType: AdminOpType.transfer,
      payload: await _stampPayload(payload),
    );
  }

  /// Venta por acuerdo (fn_registrar_venta + pago + completar). Offline → cola.
  Future<void> registerSaleByAgreement({
    required List<Map<String, dynamic>> productos,
    required int idTpv,
    required int idMedioPago,
    required double montoTotal,
    String cliente = '',
    String observaciones = '',
    int? idCliente,
  }) async {
    final userId = _supabase.auth.currentUser?.id ?? await _prefs.getUserId();
    if (userId == null) throw Exception('Sin usuario autenticado');
    if (productos.isEmpty) throw Exception('Agrega al menos un producto');
    if (montoTotal < 0) throw Exception('Monto inválido');

    final clientUuid = UuidGenerator.v4();
    final obs = StringBuffer();
    if (cliente.trim().isNotEmpty) {
      obs.write('Cliente: ${cliente.trim()}. ');
    }
    obs.write('Total: \$${montoTotal.toStringAsFixed(2)}. ');
    if (observaciones.trim().isNotEmpty) {
      obs.write(observaciones.trim());
    }

    final payload = {
      'id_tpv': idTpv,
      'id_medio_pago': idMedioPago,
      'monto_total': montoTotal,
      'cliente': cliente.trim(),
      'observaciones': obs.toString(),
      'productos': productos,
      'uuid': userId,
      'denominacion':
          'Venta por Acuerdo - ${DateTime.now().millisecondsSinceEpoch}',
      'estado_inicial': 1,
      if (idCliente != null) 'id_cliente': idCliente,
    };

    for (final p in productos) {
      final id = (p['id_producto'] as num?)?.toInt();
      final qty = (p['cantidad'] as num?)?.toDouble() ?? 0;
      // FASE 5: la linea ya trae su presentacion; el delta local debe usarla.
      final presId = (p['id_presentacion'] as num?)?.toInt();
      if (id != null && qty != 0) {
        await _applyStockDeltaLocally(
          productId: id,
          delta: -qty,
          presentationId: presId,
        );
      }
    }

    if (_connectivity.isConnected && _supabase.auth.currentUser != null) {
      try {
        await _syncSaleByAgreement(clientUuid, payload);
        return;
      } catch (e) {
        print('⚠️ AdminInventory: fallo online venta acuerdo, encolando: $e');
      }
    }

    await _db.enqueueAdminOp(
      clientUuid: clientUuid,
      opType: AdminOpType.saleByAgreement,
      payload: await _stampPayload(payload),
    );
  }

  /// Sube todas las ops admin pendientes. Retorna cuántas se sincronizaron.
  Future<int> syncPendingOps() async {
    // Primero, las operaciones de tipos ya retirados: se marcan descartadas
    // (no se borran ni se reintentan) para que la pantalla muestre el motivo.
    await _db.descartarOperacionesRetiradas();
    final pending = await _db.getPendingAdminOps();
    if (pending.isEmpty) return 0;

    var ok = 0;
    for (final op in pending) {
      final uuid = op['client_uuid'] as String;
      final type = op['op_type'] as String;
      final payload = Map<String, dynamic>.from(op['payload'] as Map);
      try {
        switch (type) {
          case AdminOpType.priceUpdate:
            await _syncPriceUpdate(uuid, payload);
            break;
          case AdminOpType.stockAdjustment:
            await _syncStockAdjustment(uuid, payload);
            break;
          case AdminOpType.reception:
            await _syncReception(uuid, payload);
            break;
          case AdminOpType.productCreate:
            await _syncProductCreate(uuid, payload);
            break;
          case AdminOpType.extraction:
            await _syncExtraction(uuid, payload);
            break;
          case AdminOpType.transfer:
            await _syncTransfer(uuid, payload);
            break;
          case AdminOpType.saleByAgreement:
            await _syncSaleByAgreement(uuid, payload);
            break;
          case AdminOpType.priceListSave:
          case AdminOpType.priceListItemsSave:
          case AdminOpType.priceListAddCategory:
          case AdminOpType.priceListAdjustPercent:
          case AdminOpType.priceListAssignTpv:
            final respuesta = await _subirOpLista(type, uuid, payload);
            await _aplicarRespuestaLista(type, payload, respuesta);
            break;
          case AdminOpType.tpvCreate:
            await _syncTpvCreate(uuid, payload);
            break;
          case AdminOpType.tpvUpdate:
            await _syncTpvUpdate(uuid, payload);
            break;
          case AdminOpType.vendorAssignTpv:
            await _syncVendorAssignTpv(uuid, payload);
            break;
          case AdminOpType.vendorUpdateFlags:
            await _syncVendorUpdateFlags(uuid, payload);
            break;
          default:
            if (type == OfflineDatabaseService.opTpvPriceRetirada) {
              // Carrera con la limpieza inicial: se descarta igual.
              await _db.descartarAdminOp(
                uuid,
                motivo: OfflineDatabaseService.motivoTpvPriceRetirada,
              );
              print('🗑️ AdminInventory: op retirada descartada ($type)');
              continue;
            }
            throw Exception('Tipo de op desconocido: $type');
        }
        await _db.markAdminOpSynced(uuid);
        ok++;
      } on AdminOpRechazada catch (e) {
        // Ya quedó descartada y marcada como rechazada: reintentarla no sirve.
        print('⛔ AdminInventory op rechazada ($type): ${e.motivo}');
      } catch (e) {
        await _db.markAdminOpError(uuid, e.toString());
        print('❌ AdminInventory sync $type ($uuid): $e');
      }
    }
    return ok;
  }

  Future<int> pendingCount() => _db.countPendingAdminOps();

  Future<Map<String, dynamic>> _stampPayload(
    Map<String, dynamic> payload,
  ) async {
    final stamped = Map<String, dynamic>.from(payload);
    stamped['offline_user_id'] ??= _supabase.auth.currentUser?.id;
    stamped['offline_store_id'] ??= await _prefs.getOfflineInventoryStoreId();
    return stamped;
  }

  // --- Local cache helpers ---

  Future<void> _applyPriceLocally(Map<String, dynamic> payload) async {
    final productId = (payload['id_producto'] as num).toInt();
    final venta = (payload['precio_venta_cup'] as num?)?.toDouble();
    final product = await _db.getProductById(productId);
    if (product == null) return;

    if (venta != null) {
      product['precio'] = venta;
      // Actualizar también en detalles si existen
      final detalles = product['detalles_completos'];
      if (detalles is Map) {
        final precios = detalles['precios'];
        if (precios is Map) {
          precios['precio_venta_cup'] = venta;
        }
      }
    }

    // Re-guardar producto en su categoría
    final grouped = await _db.getProductsGroupedByCategory();
    for (final entry in grouped.entries) {
      final list = entry.value;
      for (var i = 0; i < list.length; i++) {
        if (list[i]['id'] == productId) {
          list[i] = product;
          await _db.mergeSections({'products': grouped});
          return;
        }
      }
    }
  }

  /// FASE 5: el delta local va sobre la PRESENTACION movida.
  ///
  /// Antes no se pasaba presentacion y se truncaba con `.toInt()`: en un producto
  /// con Bultos y Bolsas el delta caia sobre la primera fila del cache (la base),
  /// y una recepcion/extraccion fraccionada (0,5) no movia nada.
  Future<void> _applyStockDeltaLocally({
    required int productId,
    required double delta,
    int? presentationId,
  }) async {
    await _prefs.updateProductInventoryInCache(
      productId,
      null,
      // updateProductInventoryInCache resta; para sumar pasamos negativo
      -delta,
      presentationId: presentationId,
    );
  }

  // --- Remote sync ---

  Future<void> _syncPriceUpdate(
    String clientUuid,
    Map<String, dynamic> payload,
  ) async {
    try {
      await _supabase.rpc(
        'fn_admin_caja_actualizar_precios_offline',
        params: {
          'p_client_uuid': clientUuid,
          'p_id_producto': payload['id_producto'],
          'p_id_presentacion': payload['id_presentacion'],
          'p_precio_venta_cup': payload['precio_venta_cup'],
          'p_precio_costo_usd': payload['precio_costo_usd'],
        },
      );
    } catch (e) {
      // Fallback directo a tablas si el RPC aún no está desplegado
      print('⚠️ fn_admin_caja_actualizar_precios_offline: $e — fallback');
      final productId = (payload['id_producto'] as num).toInt();
      final venta = (payload['precio_venta_cup'] as num?)?.toDouble();
      final costo = (payload['precio_costo_usd'] as num?)?.toDouble();
      final presentationId = (payload['id_presentacion'] as num?)?.toInt();

      if (venta != null) {
        final guardado = await _supabase.rpc(
          'fn_guardar_precio_venta_base',
          params: {
            'p_id_producto': productId,
            'p_precio_venta_cup': venta,
          },
        );
        if (guardado is! List || guardado.length != 1) {
          throw StateError('No se recibió el precio guardado');
        }
      }

      if (costo != null && presentationId != null) {
        await _supabase
            .from('app_dat_producto_presentacion')
            .update({'precio_promedio': costo})
            .eq('id', presentationId);
      } else if (costo != null) {
        await _supabase
            .from('app_dat_producto_presentacion')
            .update({'precio_promedio': costo})
            .eq('id_producto', productId)
            .eq('es_base', true);
      }
    }
  }

  Future<void> _syncStockAdjustment(
    String clientUuid,
    Map<String, dynamic> payload,
  ) async {
    try {
      await _supabase.rpc(
        'fn_admin_caja_ajuste_inventario_offline',
        params: {
          'p_client_uuid': clientUuid,
          'p_id_producto': payload['id_producto'],
          'p_id_ubicacion': payload['id_ubicacion'],
          'p_id_presentacion': payload['id_presentacion'],
          'p_cantidad_anterior': payload['cantidad_anterior'],
          'p_cantidad_nueva': payload['cantidad_nueva'],
          'p_motivo': payload['motivo'] ?? 'Ajuste desde Caja',
          'p_observaciones': payload['observaciones'] ?? '',
          'p_uuid_usuario': payload['uuid_usuario'],
        },
      );
    } catch (e) {
      print('⚠️ fn_admin_caja_ajuste_inventario_offline: $e — fallback');
      // Tipo operación ajuste: buscar id o usar 0 y dejar que falle con mensaje claro
      await _supabase.rpc(
        'fn_insertar_ajuste_inventario2',
        params: {
          'p_id_producto': payload['id_producto'],
          'p_id_ubicacion': payload['id_ubicacion'],
          'p_id_presentacion': payload['id_presentacion'],
          'p_cantidad_anterior': payload['cantidad_anterior'],
          'p_cantidad_nueva': payload['cantidad_nueva'],
          'p_motivo': payload['motivo'] ?? 'Ajuste desde Caja',
          'p_observaciones':
              '${payload['observaciones'] ?? ''} [caja:$clientUuid]',
          'p_uuid_usuario': payload['uuid_usuario'],
          'p_id_tipo_operacion': await _resolveAjusteTipoOperacionId(),
        },
      );
    }
  }

  Future<int> _resolveAjusteTipoOperacionId() async {
    try {
      final row =
          await _supabase
              .from('app_nom_tipo_operacion')
              .select('id')
              .ilike('denominacion', '%ajuste%')
              .limit(1)
              .maybeSingle();
      return (row?['id'] as num?)?.toInt() ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// Normaliza productos de recepción forzando id_ubicacion.
  ///
  /// FASE 1 presentaciones: ya NO resuelve id_presentacion. Antes elegia la base
  /// con `orElse: presentaciones.first`, que en los 9 productos sin fila
  /// es_base podia devolver la Caja y registrar cajas donde el usuario conto
  /// unidades. Ahora se deja null y lo resuelve la RPC con
  /// fn_presentaciones_producto, que aplica la cascada correcta.
  ///
  /// id_ubicacion si se sigue rellenando aqui: el ledger la necesita y el
  /// dispositivo offline es el unico que sabe con que layout esta trabajando.
  Future<List<Map<String, dynamic>>> _normalizeReceptionProducts(
    List<dynamic> productos,
  ) async {
    final layouts = await listCachedLayouts();
    final defaultLocation = layouts.cast<Map?>().firstWhere(
      (l) => true,
      orElse: () => null,
    );
    final defaultLocationId = (defaultLocation?['id'] as num?)?.toInt();

    final out = <Map<String, dynamic>>[];
    for (final p in productos) {
      if (p is! Map) continue;
      final normalized = Map<String, dynamic>.from(p);
      if (normalized['id_ubicacion'] == null && defaultLocationId != null) {
        normalized['id_ubicacion'] = defaultLocationId;
      }
      out.add(normalized);
    }
    return out;
  }

  Future<void> _syncReception(
    String clientUuid,
    Map<String, dynamic> payload,
  ) async {
    final productosRaw = payload['productos'];
    final productos =
        productosRaw is List
            ? await _normalizeReceptionProducts(productosRaw)
            : <Map<String, dynamic>>[];

    dynamic response;
    try {
      response = await _supabase.rpc(
        'fn_admin_caja_recepcion_offline',
        params: {
          'p_client_uuid': clientUuid,
          'p_entregado_por': payload['entregado_por'],
          'p_id_tienda': payload['id_tienda'],
          'p_monto_total': payload['monto_total'] ?? 0,
          'p_motivo': payload['motivo'] ?? 1,
          'p_observaciones': payload['observaciones'] ?? '',
          'p_productos': productos,
          'p_recibido_por': payload['recibido_por'],
          'p_uuid': payload['uuid'],
          'p_moneda_factura': payload['moneda_factura'] ?? 'USD',
        },
      );
    } catch (e) {
      print('⚠️ fn_admin_caja_recepcion_offline: $e — fallback');
      response = await _supabase.rpc(
        'fn_registrar_recepcion_con_inventario',
        params: {
          'p_entregado_por': payload['entregado_por'],
          'p_id_tienda': payload['id_tienda'],
          'p_monto_total': payload['monto_total'] ?? 0,
          'p_motivo': payload['motivo'] ?? 1,
          'p_observaciones':
              '${payload['observaciones'] ?? ''} [caja:$clientUuid]',
          'p_productos': productos,
          'p_recibido_por': payload['recibido_por'],
          'p_uuid': payload['uuid'],
          'p_moneda_factura': payload['moneda_factura'] ?? 'USD',
        },
      );
    }

    if (response is! Map) {
      throw Exception('La respuesta del servidor no es válida: $response');
    }
    if (response['id_operacion'] == null) {
      throw Exception('El servidor respondió sin id_operacion: $response');
    }

    final opId = (response['id_operacion'] as num?)?.toInt();
    if (opId == null) {
      throw Exception('id_operacion inválido en respuesta: $response');
    }

    // Completar la recepción vía RPC: contabiliza inventario, marca estado 2
    // y actualiza precio_promedio en la misma transacción (transferencias y
    // devoluciones de consignación quedan excluidas del costo por
    // fn_es_operacion_sin_actualizar_precio_costo).
    // Antes se insertaba estado=2 directo a la tabla: quedaba completada sin
    // contabilizar y sin costo.
    try {
      await _supabase.rpc(
        'fn_completar_recepcion_operacion',
        params: {
          'p_id_operacion': opId,
          'p_uuid_usuario': payload['uuid'],
          'p_comentario': 'Recepción completada desde Caja',
        },
      );
    } catch (e) {
      print('⚠️ Completar recepción $opId: $e');
    }

    final idProveedor = (payload['id_proveedor'] as num?)?.toInt();
    if (idProveedor == null) return;
    try {
      await _supabase
          .from('app_dat_recepcion_productos')
          .update({'id_proveedor': idProveedor})
          .eq('id_operacion', opId);
    } catch (e) {
      print('⚠️ Link proveedor recepción $opId: $e');
    }
  }

  Future<void> _syncProductCreate(
    String clientUuid,
    Map<String, dynamic> payload,
  ) async {
    try {
      await _supabase.rpc(
        'fn_admin_caja_crear_producto_offline',
        params: {
          'p_client_uuid': clientUuid,
          'p_id_tienda': payload['id_tienda'],
          'p_denominacion': payload['denominacion'],
          'p_precio_venta_cup': payload['precio_venta_cup'],
          'p_precio_costo_usd': payload['precio_costo_usd'] ?? 0,
          'p_id_categoria': payload['id_categoria'],
        },
      );
    } catch (e) {
      print('⚠️ fn_admin_caja_crear_producto_offline: $e — fallback insert');
      final insert =
          await _supabase
              .from('app_dat_producto')
              .insert({
                'denominacion': payload['denominacion'],
                'id_tienda': payload['id_tienda'],
              })
              .select('id')
              .single();
      final productId = insert['id'] as int;
      final today = DateTime.now().toIso8601String().substring(0, 10);
      await _supabase.from('app_dat_precio_venta').insert({
        'id_producto': productId,
        'precio_venta_cup': payload['precio_venta_cup'] ?? 0,
        'fecha_desde': today,
      });
      final costo = (payload['precio_costo_usd'] as num?)?.toDouble() ?? 0;
      await _supabase.from('app_dat_producto_presentacion').insert({
        'id_producto': productId,
        'id_presentacion': 1,
        'cantidad': 1,
        'es_base': true,
        'precio_promedio': costo,
      });
      // R16: aquí se escribía `id_categoria` como `id_sub_categoria`, que dejaba
      // el producto enlazado a una subcategoría inexistente/ajena. Si el payload
      // no trae subcategoría explícita, se resuelve la primera subcategoría real
      // de esa categoría; si no hay, no se crea el enlace (antes se silenciaba
      // con un `catch (_)`).
      final int? catId = (payload['id_categoria'] as num?)?.toInt();
      int? subcatId = (payload['id_subcategoria'] as num?)?.toInt();
      if ((subcatId == null || subcatId <= 0) && catId != null && catId > 0) {
        try {
          subcatId = await _firstSubcategoryIdForCategory(catId);
        } catch (e) {
          debugPrint(
            '⚠️ AdminInventory: no se pudo resolver subcategoría de $catId: $e',
          );
        }
      }
      if (subcatId != null && subcatId > 0) {
        try {
          await _supabase.from('app_dat_productos_subcategorias').insert({
            'id_producto': productId,
            'id_sub_categoria': subcatId,
          });
        } catch (e) {
          debugPrint(
            '⚠️ AdminInventory: no se pudo enlazar producto $productId '
            'con subcategoría $subcatId: $e',
          );
        }
      }
    }
  }

  /// Primera subcategoría de [catId] a la que se puede enlazar un producto.
  ///
  /// Regla única del fichero: primero las visibles, que son las de gestión. Si la
  /// categoría no tiene ninguna —categoría *especial*: un trigger de la base creó
  /// solo la «General» con `oculta = true`— se usa la oculta. Esa «General» es un
  /// cajón del sistema, no una subcategoría de gestión, así que no se ofrece en
  /// las pantallas; pero sí es un enlace válido, y sin este respaldo el alta
  /// desde el TPV dejaría al producto sin subcategoría.
  Future<int?> _firstSubcategoryIdForCategory(int catId) async {
    // `false` = visibles primero; `true` = la oculta del sistema como respaldo.
    for (final oculta in [false, true]) {
      final subcats = await _supabase
          .from('app_dat_subcategorias')
          .select('id')
          .eq('idcategoria', catId)
          .eq('oculta', oculta)
          .order('id')
          .limit(1);
      if (subcats.isNotEmpty) {
        return (subcats.first['id'] as num?)?.toInt();
      }
    }
    return null;
  }

  Future<void> _syncExtraction(
    String clientUuid,
    Map<String, dynamic> payload,
  ) async {
    try {
      await _supabase.rpc(
        'fn_admin_caja_extraccion_offline',
        params: {
          'p_client_uuid': clientUuid,
          'p_autorizado_por': payload['autorizado_por'],
          'p_estado_inicial': payload['estado_inicial'] ?? 2,
          'p_id_motivo_operacion': payload['id_motivo_operacion'],
          'p_id_tienda': payload['id_tienda'],
          'p_observaciones': payload['observaciones'] ?? '',
          'p_productos': payload['productos'],
          'p_uuid': payload['uuid'],
        },
      );
    } catch (e) {
      print('⚠️ fn_admin_caja_extraccion_offline: $e — fallback');
      await _supabase.rpc(
        'fn_crear_extraccion_con_movimiento',
        params: {
          'p_autorizado_por': payload['autorizado_por'],
          'p_estado_inicial': payload['estado_inicial'] ?? 2,
          'p_id_motivo_operacion': payload['id_motivo_operacion'],
          'p_id_tienda': payload['id_tienda'],
          'p_observaciones':
              '${payload['observaciones'] ?? ''} [caja:$clientUuid]',
          'p_productos': payload['productos'],
          'p_uuid': payload['uuid'],
        },
      );
    }
  }

  Future<void> _syncTransfer(
    String clientUuid,
    Map<String, dynamic> payload,
  ) async {
    try {
      await _supabase.rpc(
        'fn_admin_caja_transferencia_offline',
        params: {
          'p_client_uuid': clientUuid,
          'p_id_layout_origen': payload['id_layout_origen'],
          'p_id_layout_destino': payload['id_layout_destino'],
          'p_productos': payload['productos'],
          'p_autorizado_por': payload['autorizado_por'],
          'p_entregado_por': payload['entregado_por'],
          'p_transportado_por': payload['transportado_por'],
          'p_recibido_por': payload['recibido_por'],
          'p_observaciones': payload['observaciones'] ?? '',
          'p_id_tienda': payload['id_tienda'],
          'p_uuid': payload['uuid'],
          'p_completar_operaciones': payload['completar_operaciones'] ?? true,
          'p_moneda_factura': payload['moneda_factura'] ?? 'USD',
        },
      );
    } catch (e) {
      print('⚠️ fn_admin_caja_transferencia_offline: $e — fallback');
      await _supabase.rpc(
        'fn_transferir_inventario_entre_layouts',
        params: {
          'p_id_layout_origen': payload['id_layout_origen'],
          'p_id_layout_destino': payload['id_layout_destino'],
          'p_productos': payload['productos'],
          'p_autorizado_por': payload['autorizado_por'],
          'p_entregado_por': payload['entregado_por'],
          'p_transportado_por': payload['transportado_por'],
          'p_recibido_por': payload['recibido_por'],
          'p_observaciones':
              '${payload['observaciones'] ?? ''} [caja:$clientUuid]',
          'p_id_tienda': payload['id_tienda'],
          'p_uuid': payload['uuid'],
          'p_completar_operaciones': payload['completar_operaciones'] ?? true,
          'p_moneda_factura': payload['moneda_factura'] ?? 'USD',
        },
      );
    }
  }

  Future<void> _syncSaleByAgreement(
    String clientUuid,
    Map<String, dynamic> payload,
  ) async {
    try {
      await _supabase.rpc(
        'fn_admin_caja_venta_acuerdo_offline',
        params: {
          'p_client_uuid': clientUuid,
          'p_denominacion': payload['denominacion'],
          'p_estado_inicial': payload['estado_inicial'] ?? 1,
          'p_id_tpv': payload['id_tpv'],
          'p_observaciones': payload['observaciones'] ?? '',
          'p_productos': payload['productos'],
          'p_uuid': payload['uuid'],
          'p_id_medio_pago': payload['id_medio_pago'],
          'p_monto_total': payload['monto_total'],
          'p_id_cliente': payload['id_cliente'],
        },
      );
    } catch (e) {
      print('⚠️ fn_admin_caja_venta_acuerdo_offline: $e — fallback');
      final response = await _supabase.rpc(
        'fn_registrar_venta',
        params: {
          'p_codigo_promocion': null,
          'p_denominacion': payload['denominacion'],
          'p_estado_inicial': payload['estado_inicial'] ?? 1,
          'p_id_tpv': payload['id_tpv'],
          'p_observaciones':
              '${payload['observaciones'] ?? ''} [caja:$clientUuid]',
          'p_productos': payload['productos'],
          'p_uuid': payload['uuid'],
          'p_id_cliente': payload['id_cliente'],
        },
      );
      final map =
          response is Map
              ? Map<String, dynamic>.from(response)
              : <String, dynamic>{};
      final opId = (map['id_operacion'] as num?)?.toInt();
      if (opId == null) {
        throw Exception('Venta sin id_operacion: $response');
      }
      await _supabase.rpc(
        'fn_registrar_pago_venta',
        params: {
          'p_id_operacion_venta': opId,
          'p_pagos': [
            {
              'id_medio_pago': payload['id_medio_pago'],
              'monto': payload['monto_total'],
              'referencia_pago': 'Venta por Acuerdo - $clientUuid',
            },
          ],
        },
      );
      await _supabase.rpc(
        'fn_registrar_cambio_estado_operacion',
        params: {
          'p_id_operacion': opId,
          'p_nuevo_estado': 2,
          'p_uuid_usuario': payload['uuid'],
        },
      );
    }
  }

  Future<void> _syncTpvCreate(
    String clientUuid,
    Map<String, dynamic> payload,
  ) async {
    try {
      await _supabase.rpc(
        'fn_admin_caja_tpv_create_offline',
        params: {
          'p_client_uuid': clientUuid,
          'p_denominacion': payload['denominacion'],
          'p_id_tienda': payload['id_tienda'],
          'p_id_almacen': payload['id_almacen'],
        },
      );
    } catch (e) {
      print('⚠️ fn_admin_caja_tpv_create_offline: $e — fallback');
      await _supabase.from('app_dat_tpv').insert({
        'denominacion': payload['denominacion'],
        'id_tienda': payload['id_tienda'],
        'id_almacen': payload['id_almacen'],
      });
    }
  }

  Future<void> _syncTpvUpdate(
    String clientUuid,
    Map<String, dynamic> payload,
  ) async {
    try {
      await _supabase.rpc(
        'fn_admin_caja_tpv_update_offline',
        params: {
          'p_client_uuid': clientUuid,
          'p_id_tpv': payload['id'],
          'p_denominacion': payload['denominacion'],
        },
      );
    } catch (e) {
      print('⚠️ fn_admin_caja_tpv_update_offline: $e — fallback');
      await _supabase
          .from('app_dat_tpv')
          .update({'denominacion': payload['denominacion']})
          .eq('id', payload['id']);
    }
  }

  Future<void> _syncVendorAssignTpv(
    String clientUuid,
    Map<String, dynamic> payload,
  ) async {
    final response = await _supabase.rpc(
      'fn_admin_caja_vendor_assign_tpv_offline',
      params: {
        'p_client_uuid': clientUuid,
        'p_id_vendedor': payload['id_vendedor'],
        'p_id_tpv': payload['id_tpv'],
      },
    );
    _requireVendorSyncSuccess(response, payload['id_vendedor']);
  }

  Future<void> _syncVendorUpdateFlags(
    String clientUuid,
    Map<String, dynamic> payload,
  ) async {
    final response = await _supabase.rpc(
      'fn_admin_caja_vendor_flags_offline',
      params: {
        'p_client_uuid': clientUuid,
        'p_id_vendedor': payload['id_vendedor'],
        'p_permitir_customizar_precio_venta':
            payload['permitir_customizar_precio_venta'] == true,
      },
    );
    _requireVendorSyncSuccess(response, payload['id_vendedor']);
  }

  void _requireVendorSyncSuccess(dynamic response, Object? vendorId) {
    if (response is! Map ||
        response['success'] != true ||
        response['idempotent'] is! bool ||
        response['id_vendedor'] != vendorId) {
      throw StateError('Respuesta de sincronizacion de vendedor invalida');
    }
  }
}

/// Operación de lista de precios rechazada por el servidor y no reintentable.
///
/// Ocurre con SQLSTATE 42501 (sin permisos de gerente/dueño): la operación ya
/// quedó descartada en la cola con su motivo y el resultado local se marca como
/// fallido para que la pantalla no lo muestre como sincronizado.
class AdminOpRechazada implements Exception {
  const AdminOpRechazada(this.motivo, this.opType);

  final String motivo;
  final String opType;

  @override
  String toString() => 'Operación rechazada ($opType): $motivo';
}
