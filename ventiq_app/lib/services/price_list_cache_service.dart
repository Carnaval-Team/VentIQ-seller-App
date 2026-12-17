import 'package:flutter/foundation.dart';

import '../models/price_list_cache.dart';
import 'offline_database_service.dart';
import 'user_preferences_service.dart';

/// Lectura y persistencia de la carga de `fn_lista_precio_tpv`.
///
/// Se guarda en la sección de offline data existente (`offline_sections`, clave
/// [PriceListCache.claveOffline]) para que el TPV la siga teniendo cuando no
/// hay red. El cableado al sync lo hace `AutoSyncService`; aquí solo queda la
/// API.
///
/// El CUP nunca se recalcula en el cliente: se devuelve el que mandó el
/// servidor (D2 / D21).
class PriceListCacheService {
  PriceListCacheService._(this._db);

  static final PriceListCacheService _instance = PriceListCacheService._(
    OfflineDatabaseService(),
  );

  factory PriceListCacheService() => _instance;

  /// Para pruebas: mismo servicio con otro almacenamiento.
  PriceListCacheService.conAlmacen(OfflineDatabaseService db) : _db = db;

  final OfflineDatabaseService _db;

  PriceListCache? _memoria;
  bool _cargada = false;

  /// Guarda la respuesta de `fn_lista_precio_tpv`.
  ///
  /// La memoria se actualiza siempre; un fallo de disco se registra pero no
  /// tumba la venta. Si el disco falla de verdad, al reiniciar la caché estará
  /// vacía y el bloqueo de D11 hará su trabajo.
  Future<void> guardar(Map<String, dynamic> payload) async {
    final cache = PriceListCache.fromRpc(payload, fecha: DateTime.now());
    await guardarCache(cache);
  }

  /// Igual que [guardar] pero con la carga ya parseada.
  Future<void> guardarCache(PriceListCache cache) async {
    _memoria = cache;
    _cargada = true;
    try {
      await _db.mergeSections(<String, dynamic>{
        PriceListCache.claveOffline: cache.toJson(),
      });
    } catch (e) {
      debugPrint('⚠️ PriceListCache: no se pudo persistir la lista: $e');
    }
  }

  /// Carga guardada, o null si no hay (TPV sin lista o sin sync todavía).
  ///
  /// La primera lectura va al disco; después se sirve la copia en memoria para
  /// no pagar una lectura de SQLite por cada producto del catálogo.
  Future<PriceListCache?> leer({bool forzarRecarga = false}) async {
    if (!forzarRecarga && _cargada) {
      if (!await _esDelTpvActual(_memoria)) {
        _memoria = null;
        _cargada = false;
        return null;
      }
      return _memoria;
    }
    _cargada = true;
    try {
      final raw = await _db.getSection(PriceListCache.claveOffline);
      if (raw is! Map) {
        _memoria = null;
        return null;
      }
      final cache = PriceListCache.fromJson(Map<String, dynamic>.from(raw));
      if (!await _esDelTpvActual(cache)) {
        _memoria = null;
        return null;
      }
      _memoria = cache;
      return _memoria;
    } catch (e) {
      // En web/escritorio sin BD disponible (o en una prueba) no hay caché.
      debugPrint('⚠️ PriceListCache: no se pudo leer la lista: $e');
      _memoria = null;
      return null;
    }
  }

  /// La caché pertenece al TPV que la sincronizó. Con otro TPV (otro vendedor,
  /// otra caja, otra tienda) **no se aplica**: si no, el precio del vendedor
  /// anterior se colaba en el siguiente aunque entrara a un TPV sin lista.
  ///
  /// Medido el 2026-12-17: tras cambiar de usuario, el nuevo seguía viendo los
  /// precios de la lista del anterior.
  Future<bool> _esDelTpvActual(PriceListCache? cache) async {
    if (cache == null) return true;
    final int? actual = await UserPreferencesService().getIdTpv();
    if (actual == null || cache.idTpv == null) return true;
    return cache.idTpv == actual;
  }

  /// Ítem de la lista para un producto. Null si la lista no lo tiene o no hay
  /// lista activa.
  Future<PriceListItem?> precioDe(int idProducto) async {
    final cache = await leer();
    if (cache == null || !cache.tieneListaActiva) return null;
    return cache.itemDe(idProducto);
  }

  /// True si la caché corresponde exactamente a [version].
  ///
  /// Una `version` distinta significa que el TPV debe sincronizar antes de
  /// vender (D11); lista sin `version` nunca está fresca.
  Future<bool> estaFresco({required String version}) async {
    final cache = await leer();
    return cache != null && cache.version != null && cache.version == version;
  }

  /// Marca la copia en memoria como caducada: la próxima lectura vuelve al
  /// disco. Se usa cuando la sección la escribe el sync por otra vía (el
  /// `guardar` de este servicio ya refresca la memoria).
  void invalidarMemoria() {
    _cargada = false;
  }

  /// Borra la caché (memoria y disco).
  Future<void> limpiar() async {
    _memoria = null;
    _cargada = true;
    try {
      await _db.removeSection(PriceListCache.claveOffline);
    } catch (e) {
      debugPrint('⚠️ PriceListCache: no se pudo limpiar la lista: $e');
    }
  }
}
