import 'dart:async';

/// Marca las escrituras que no deben competir con la sincronización de fondo.
///
/// En 2G el enlace son ~5 KB/s: si el sync arranca una pasada de catálogo justo
/// cuando el cajero confirma una venta, la venta compite con la descarga y puede
/// llegar al plazo (60 s) con el cliente delante. No rompe nada —las claves de
/// idempotencia están—, pero es evitable.
///
/// No cancela una sincronización en curso: solo evita **empezar** otra mientras
/// hay una escritura en vuelo. Interrumpir una pasada a medias sería peor.
class EscriturasEnVuelo {
  EscriturasEnVuelo._();

  static int _enVuelo = 0;
  static int _maximoObservado = 0;

  /// `true` si hay al menos una escritura de dinero en curso.
  static bool get hayEscritura => _enVuelo > 0;

  static int get enVuelo => _enVuelo;

  /// Máximo de escrituras simultáneas vistas (diagnóstico).
  static int get maximoObservado => _maximoObservado;

  /// Ejecuta [operacion] marcándola como escritura en vuelo.
  ///
  /// El contador se libera en `finally`: una excepción no deja el sync
  /// bloqueado para siempre.
  static Future<T> conPrioridad<T>(Future<T> Function() operacion) async {
    _enVuelo++;
    if (_enVuelo > _maximoObservado) _maximoObservado = _enVuelo;
    try {
      return await operacion();
    } finally {
      _enVuelo--;
      if (_enVuelo < 0) _enVuelo = 0;
    }
  }

  /// Solo para pruebas.
  static void reiniciarParaPruebas() {
    _enVuelo = 0;
    _maximoObservado = 0;
  }
}
