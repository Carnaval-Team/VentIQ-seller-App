import 'package:flutter/foundation.dart';

import '../config/net_policy.dart';
import 'user_preferences_service.dart';

/// Decide si la app puede descargar fotos y si ya se avisó al usuario.
///
/// El interruptor no es nuevo: es `isLimitDataUsageEnabled()` (Ajustes → «Limitar
/// uso de datos»), que ya usaba el Home para no pintar fotos. Lo que faltaba era
/// una sola puerta para todas las pantallas y que el valor se pueda consultar de
/// forma **síncrona** durante el `build` (un `await` por celda de la rejilla es
/// inviable).
///
/// Reglas:
///  * ahorro activado ⇒ no se descarga ninguna foto (se puede pedir una a mano);
///  * red de 2G ⇒ tampoco, aunque el interruptor esté apagado;
///  * sin conexión ⇒ tampoco.
class DataSaverService {
  DataSaverService._();

  static final UserPreferencesService _prefs = UserPreferencesService();

  static const String _avisoKey = 'red_2g_aviso_ahorro_visto';

  static bool _ahorro = false;
  static bool _primed = false;

  /// Valor actual del interruptor. Solo es válido tras [prime].
  static bool get ahorroActivoSync => _ahorro;

  /// `true` si se puede descargar una foto sin preguntar.
  ///
  /// Se consulta en el `build` de las tarjetas, así que no puede ser async.
  static bool get permiteImagenesSync {
    if (_ahorro) return false;
    final ClaseRed clase = NetPolicy.instance.claseActual;
    return clase != ClaseRed.movil2g && clase != ClaseRed.sinRed;
  }

  /// Carga el valor persistido en memoria. Llamar al arrancar el Home/login.
  static Future<bool> prime({UserPreferencesService? prefs}) async {
    final UserPreferencesService servicio = prefs ?? _prefs;
    try {
      _ahorro = await servicio.isLimitDataUsageEnabled();
    } catch (e) {
      debugPrint('⚠️ DataSaver: no se pudo leer el ajuste: $e');
      _ahorro = false;
    }
    _primed = true;
    return _ahorro;
  }

  /// ¿Hace falta enseñar el aviso de ahorro de datos?
  ///
  /// Una sola vez: repetirlo cada vez que la red va mal es ruido, y el
  /// interruptor queda siempre en Ajustes.
  static Future<bool> debeAvisar({UserPreferencesService? prefs}) async {
    if (!_primed) await prime(prefs: prefs);
    try {
      final bool visto = await (prefs ?? _prefs).getAvisoAhorroVisto();
      return !visto;
    } catch (e) {
      debugPrint('⚠️ DataSaver: no se pudo leer el aviso: $e');
      return false;
    }
  }

  static Future<void> marcarAvisoMostrado({UserPreferencesService? prefs}) async {
    try {
      await (prefs ?? _prefs).setAvisoAhorroVisto();
    } catch (e) {
      debugPrint('⚠️ DataSaver: no se pudo guardar el aviso: $e');
    }
  }

  /// Cambia el interruptor y deja el valor en memoria al día.
  static Future<void> setAhorro(
    bool activo, {
    UserPreferencesService? prefs,
  }) async {
    _ahorro = activo;
    _primed = true;
    await (prefs ?? _prefs).setLimitDataUsage(activo);
  }

  /// Solo para pruebas: reinicia el estado en memoria.
  @visibleForTesting
  static void reiniciarParaPruebas({bool ahorro = false}) {
    _ahorro = ahorro;
    _primed = true;
  }

  /// Clave del aviso; expuesta para pruebas y migraciones.
  @visibleForTesting
  static String get claveAviso => _avisoKey;
}
