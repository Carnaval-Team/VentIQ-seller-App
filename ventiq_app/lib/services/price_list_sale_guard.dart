import 'package:flutter/foundation.dart';

import '../models/price_list_cache.dart';
import 'connectivity_service.dart';
import 'price_list_cache_service.dart';
import 'user_preferences_service.dart';

/// D11: aviso único del bloqueo por lista de precios sin sincronizar.
///
/// Es el texto exacto del plan (`tasks/plan_listas_precios_tpv.md` §4.3) y del
/// contrato (`sql_updates/listas_precio_tpv/00_contrato.md` §6).
const String mensajeSincronizaListaPrecios = 'Sincroniza la lista de precios';

/// Por qué la lista del TPV permite (o no) agregar productos.
enum MotivoBloqueoListaPrecios {
  /// Se puede vender: no hay lista, la lista está inactiva o la caché es la del
  /// TPV y está fresca.
  ninguno,

  /// Nunca se sincronizó la lista del TPV (o no queda en disco).
  sinCache,

  /// La caché es de otro TPV (cambio de vendedor/TPV sin sincronizar).
  cacheDeOtroTpv,

  /// La caché es de otra lista de la que el TPV tiene ahora.
  otraLista,

  /// La lista cambió en el servidor y esta caché ya no es la última conocida.
  versionCaducada,
}

/// Resultado de comprobar la lista de precios antes de agregar un producto.
@immutable
class PriceListSaleDecision {
  const PriceListSaleDecision(this.motivo, {this.detalle, this.cache});

  final MotivoBloqueoListaPrecios motivo;

  /// Explicación para el diagnóstico (log). El usuario ve [mensaje].
  final String? detalle;

  /// Caché leída, para que el llamador pueda reutilizarla. Null si no hay.
  final PriceListCache? cache;

  bool get bloqueado => motivo != MotivoBloqueoListaPrecios.ninguno;

  bool get permiteVenta => !bloqueado;

  /// Texto para la UI. El bloqueo siempre muestra el mismo aviso, tal como pide
  /// D11; el motivo concreto queda en [detalle] para el log.
  String get mensaje =>
      bloqueado ? mensajeSincronizaListaPrecios : 'Lista de precios al día';

  @override
  String toString() =>
      'PriceListSaleDecision($motivo, bloqueado: $bloqueado, $detalle)';
}

/// Excepción tipada del bloqueo. `toString()` devuelve solo el aviso: las
/// pantallas que muestran `e.toString()` enseñan «Sincroniza la lista de
/// precios» sin prefijos.
class PriceListSaleBlockedException implements Exception {
  PriceListSaleBlockedException(this.decision);

  final PriceListSaleDecision decision;

  String get mensaje => decision.mensaje;

  @override
  String toString() => decision.mensaje;
}

typedef LeerCacheListaPrecios = Future<PriceListCache?> Function();
typedef LeerIdTpvSesion = Future<int?> Function();
typedef DetectarSinConexion = Future<bool> Function();

/// Descarga la lista del TPV y devuelve `true` si la caché quedó utilizable.
typedef SincronizarListaPrecios = Future<bool> Function();

/// Bloqueo de venta por lista de precios (D11).
///
/// Reglas del plan §4.3, en este orden:
///  1. Sin TPV en sesión no hay lista que validar → no se bloquea (es el caso
///     de las pruebas de carrito y de la app antes del login de vendedor).
///  2. TPV con lista activa y caché **vacía** → bloqueado.
///  3. Caché de **otro TPV** → bloqueado (las líneas serían de la lista
///     equivocada).
///  4. Caché de **otra lista** o con **`version` distinta** de la última
///     conocida → bloqueado.
///  5. TPV **sin lista** o con la lista **inactiva** (D19) → sin bloqueo.
///
/// **Con el sincronizador inyectado** (ver [SincronizarListaPrecios]) puede
/// hacer una descarga puntual cuando hay red y la caché no sirve; sin él, solo
/// lee la caché local (`offline_sections`) y el estado de conectividad que ya
/// mantiene `ConnectivityService`. La comprobación vive en el camino de «agregar
/// al carrito», así que tiene que ser local y barata: se paga red únicamente
/// cuando de todos modos se iba a bloquear la venta.
/// **Con red no bloquea a la primera**: si la caché no sirve y hay conexión,
/// pide una sincronización (una sola vez) y vuelve a decidir. Solo bloquea si
/// aun así no hay caché utilizable, o si está offline. El sincronizador se
/// inyecta desde el llamador; este servicio no conoce `AutoSyncService`.
class PriceListSaleGuard {
  PriceListSaleGuard({
    LeerCacheListaPrecios? leerCache,
    LeerIdTpvSesion? leerIdTpv,
    DetectarSinConexion? sinConexion,
    SincronizarListaPrecios? sincronizar,
  }) : _leerCache = leerCache ?? PriceListCacheService().leer,
       _leerIdTpv = leerIdTpv ?? UserPreferencesService().getIdTpv,
       _sinConexion = sinConexion ?? _sinConexionReal,
       _sincronizar = sincronizar;

  final LeerCacheListaPrecios _leerCache;
  final LeerIdTpvSesion _leerIdTpv;
  final DetectarSinConexion _sinConexion;

  /// Opcional: cuando se pasa, un bloqueo con red se intenta resolver solo.
  final SincronizarListaPrecios? _sincronizar;

  /// Decide, en local, si este TPV puede agregar productos.
  ///
  /// [idListaEsperada] / [versionEsperada] solo se pasan cuando el llamador
  /// tiene un dato **más nuevo** que la caché (p. ej. una carga del servidor que
  /// trae la lista del TPV). Sin ellos, la última versión conocida es la de la
  /// propia caché: D21 dice que el TPV no ve los cambios hasta su siguiente
  /// sincronización.
  Future<PriceListSaleDecision> decidir({
    int? idListaEsperada,
    String? versionEsperada,
  }) async {
    final idTpv = await _leerIdTpv();
    // Sin TPV en sesión no hay lista que validar: no se toca la caché.
    if (idTpv == null) {
      return const PriceListSaleDecision(
        MotivoBloqueoListaPrecios.ninguno,
        detalle: 'Sin TPV en sesión',
      );
    }

    PriceListCache? cache;
    try {
      cache = await _leerCache();
    } catch (e) {
      // Un fallo de lectura no puede convertirse en una venta con precio
      // general silencioso: se trata como caché ausente.
      debugPrint('⚠️ PriceListSaleGuard: no se pudo leer la caché: $e');
      cache = null;
    }

    final sinConexion = await _sinConexion();
    var decision = evaluar(
      cache: cache,
      idTpvActual: idTpv,
      sinConexion: sinConexion,
      idListaEsperada: idListaEsperada,
      versionEsperada: versionEsperada,
    );

    // D11 en la práctica: con red, un bloqueo porque la caché no sirve se
    // intenta resolver solo. Así el vendedor online no tiene que pulsar
    // «sincronizar»: se descarga la lista del TPV y se vuelve a decidir con la
    // caché nueva. Un único intento por comprobación; si no basta, se bloquea.
    if (decision.bloqueado && !sinConexion && _sincronizar != null) {
      try {
        final sincronizado = await _sincronizar!();
        if (sincronizado) {
          cache = await _leerCache();
          decision = evaluar(
            cache: cache,
            idTpvActual: idTpv,
            sinConexion: false,
            idListaEsperada: idListaEsperada,
            versionEsperada: versionEsperada,
          );
        }
      } catch (e) {
        debugPrint('⚠️ PriceListSaleGuard: no se pudo sincronizar la lista: $e');
      }
    }

    return decision;
  }

  /// Igual que [decidir] pero lanza [PriceListSaleBlockedException] si el
  /// producto no se puede agregar.
  Future<PriceListSaleDecision> exigir({
    int? idListaEsperada,
    String? versionEsperada,
  }) async {
    final decision = await decidir(
      idListaEsperada: idListaEsperada,
      versionEsperada: versionEsperada,
    );
    if (decision.bloqueado) {
      debugPrint('⛔ Lista de precios: ${decision.detalle}');
      throw PriceListSaleBlockedException(decision);
    }
    return decision;
  }

  /// Regla pura, sin I/O: se puede probar sin SQLite ni Supabase.
  static PriceListSaleDecision evaluar({
    required PriceListCache? cache,
    required int? idTpvActual,
    bool sinConexion = false,
    int? idListaEsperada,
    String? versionEsperada,
  }) {
    if (idTpvActual == null) {
      return const PriceListSaleDecision(
        MotivoBloqueoListaPrecios.ninguno,
        detalle: 'Sin TPV en sesión',
      );
    }

    if (cache == null) {
      return PriceListSaleDecision(
        MotivoBloqueoListaPrecios.sinCache,
        detalle:
            sinConexion
                ? 'Sin conexión y sin lista de precios sincronizada'
                : 'La lista de precios del TPV no se ha sincronizado',
      );
    }

    final cacheTpv = cache.idTpv;
    if (cacheTpv != null && cacheTpv != idTpvActual) {
      return PriceListSaleDecision(
        MotivoBloqueoListaPrecios.cacheDeOtroTpv,
        detalle: 'La caché es del TPV $cacheTpv y la sesión del TPV $idTpvActual',
        cache: cache,
      );
    }

    // D19: sin lista (o lista inactiva) el TPV vende a precio general y no se
    // bloquea nada.
    if (cache.idLista == null) {
      return PriceListSaleDecision(
        MotivoBloqueoListaPrecios.ninguno,
        detalle: 'TPV sin lista de precios',
        cache: cache,
      );
    }
    if (!cache.esActiva) {
      return PriceListSaleDecision(
        MotivoBloqueoListaPrecios.ninguno,
        detalle: 'Lista ${cache.idLista} inactiva (D19)',
        cache: cache,
      );
    }

    if (idListaEsperada != null && cache.idLista != idListaEsperada) {
      return PriceListSaleDecision(
        MotivoBloqueoListaPrecios.otraLista,
        detalle:
            'La caché es de la lista ${cache.idLista} y el TPV tiene ahora '
            'la lista $idListaEsperada',
        cache: cache,
      );
    }

    if (versionEsperada != null && cache.version != versionEsperada) {
      return PriceListSaleDecision(
        MotivoBloqueoListaPrecios.versionCaducada,
        detalle:
            'Versión de la caché ${cache.version} distinta de la última '
            'conocida $versionEsperada',
        cache: cache,
      );
    }

    return PriceListSaleDecision(
      MotivoBloqueoListaPrecios.ninguno,
      detalle: 'Lista ${cache.idLista} sincronizada',
      cache: cache,
    );
  }

  static Future<bool> _sinConexionReal() async {
    try {
      if (await UserPreferencesService().shouldUseLocalData()) return true;
    } catch (_) {
      // Sin preferencias legibles se sigue con el estado del connectivity.
    }
    try {
      return !ConnectivityService().isConnected;
    } catch (_) {
      return false;
    }
  }
}
