import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

/// Clase de red percibida por la app.
///
/// No se deduce del tipo de enlace (Android solo dice "móvil"), sino de lo que
/// se mide: un RTT alto o un caudal bajo son la firma real de una 2G. El tipo de
/// enlace solo sirve para distinguir "no hay red" de "hay red".
enum ClaseRed {
  /// Aún no hay medidas suficientes para decidir.
  desconocida,

  wifi,

  movil4g,

  movil3g,

  movil2g,

  sinRed,
}

extension ClaseRedTexto on ClaseRed {
  String get etiqueta => switch (this) {
    ClaseRed.desconocida => 'midiendo',
    ClaseRed.wifi => 'wifi',
    ClaseRed.movil4g => '4G',
    ClaseRed.movil3g => '3G',
    ClaseRed.movil2g => '2G',
    ClaseRed.sinRed => 'sin red',
  };
}

/// Tiempos máximos que se toleran por clase de red.
///
/// No son "cuánto tarda": son "cuánto se espera antes de dar la petición por
/// perdida". En 2G el suelo lo pone el viaje (~2 s medidos), así que el TTFB se
/// deja holgado; el total es más generoso porque un catálogo grande puede tardar
/// minutos a 5 KB/s y cortarlo antes solo rompe lo que hoy funciona.
class DeadlinesRed {
  const DeadlinesRed({required this.ttfb, required this.total});

  final Duration ttfb;
  final Duration total;

  static const DeadlinesRed wifi = DeadlinesRed(
    ttfb: Duration(seconds: 8),
    total: Duration(seconds: 30),
  );
  static const DeadlinesRed movil4g = DeadlinesRed(
    ttfb: Duration(seconds: 10),
    total: Duration(seconds: 40),
  );
  static const DeadlinesRed movil3g = DeadlinesRed(
    ttfb: Duration(seconds: 15),
    total: Duration(seconds: 60),
  );
  static const DeadlinesRed movil2g = DeadlinesRed(
    ttfb: Duration(seconds: 25),
    total: Duration(seconds: 90),
  );
  static const DeadlinesRed desconocida = DeadlinesRed(
    ttfb: Duration(seconds: 20),
    total: Duration(seconds: 70),
  );
  static const DeadlinesRed sinRed = DeadlinesRed(
    ttfb: Duration(seconds: 5),
    total: Duration(seconds: 10),
  );

  static DeadlinesRed para(ClaseRed clase) => switch (clase) {
    ClaseRed.wifi => wifi,
    ClaseRed.movil4g => movil4g,
    ClaseRed.movil3g => movil3g,
    ClaseRed.movil2g => movil2g,
    ClaseRed.sinRed => sinRed,
    ClaseRed.desconocida => desconocida,
  };

  @override
  String toString() => 'ttfb ${ttfb.inSeconds}s / total ${total.inSeconds}s';
}

/// Política de red: clasifica el enlace a partir de las mediciones reales.
///
/// Fase 0: solo clasifica y expone la clase para etiquetar la telemetría.
/// Fase 1: de aquí saldrán los deadlines por clase de red.
class NetPolicy {
  NetPolicy._();

  static final NetPolicy instance = NetPolicy._();

  /// RTT por encima del cual el enlace se considera 2G.
  static const Duration umbralRtt2g = Duration(milliseconds: 1000);

  /// RTT por encima del cual el enlace se considera 3G.
  static const Duration umbralRtt3g = Duration(milliseconds: 350);

  /// Caudal por debajo del cual, con una respuesta grande, el enlace es 2G.
  static const double umbralCaudal2gBytesPorSegundo = 15 * 1024;

  /// Caudal por encima del cual el enlace se considera bueno (wifi/4G).
  static const double umbralCaudalBuenoBytesPorSegundo = 200 * 1024;

  /// Tamaño por encima del cual tiene sentido mirar el caudal medido.
  static const int tamanoMinimoParaCaudal = 8 * 1024;

  static const int muestrasMinimas = 3;
  static const double _alfa = 0.4;

  double _rttEwmaMs = 0;
  double _caudalEwma = 0;
  int _muestras = 0;
  bool _hayEnlace = true;
  ClaseRed _clase = ClaseRed.desconocida;

  StreamSubscription<List<ConnectivityResult>>? _suscripcion;
  bool _iniciado = false;

  final ValueNotifier<ClaseRed> clase = ValueNotifier<ClaseRed>(
    ClaseRed.desconocida,
  );

  /// RTT suavizado de las últimas mediciones.
  Duration get rttEstimado => Duration(milliseconds: _rttEwmaMs.round());

  /// Caudal suavizado de las últimas mediciones, en bytes por segundo.
  double get caudalEstimado => _caudalEwma;

  int get muestras => _muestras;

  ClaseRed get claseActual => _clase;

  /// Deadlines vigentes según la clase de red medida.
  DeadlinesRed get deadlines => DeadlinesRed.para(_clase);

  /// `true` cuando el enlace es lo bastante lento para recortar extras
  /// (websocket, sondeos de hora, imágenes).
  bool get esLenta => _clase == ClaseRed.movil2g;

  /// Plazo máximo para una **escritura** (venta, cobro, cierre de turno).
  ///
  /// Más corto que [deadlines].total a propósito: una escritura que no confirma
  /// en este tiempo se devuelve al cajero como «pudo quedar registrada, reenvía
  /// la misma», en vez de dejar la pantalla esperando. Cortar es seguro porque
  /// estas solicitudes viajan con su clave de idempotencia.
  Duration get deadlineEscritura =>
      esLenta ? const Duration(seconds: 60) : const Duration(seconds: 30);

  /// Corte de una sonda de conectividad.
  ///
  /// En 2G se acepta esperar más: la red funciona, solo tarda. Con un corte fijo
  /// de 8 s la sonda falla con el enlace vivo y la app se declara sin conexión
  /// en mitad de una venta.
  Duration get timeoutSonda {
    final Duration base =
        esLenta ? const Duration(seconds: 15) : const Duration(seconds: 8);
    final Duration porRtt = rttEstimado * 3;
    final Duration elegido = porRtt > base ? porRtt : base;
    const Duration tope = Duration(seconds: 30);
    return elegido > tope ? tope : elegido;
  }

  /// Arranca la escucha del tipo de enlace. Idempotente.
  void iniciar() {
    if (_iniciado) return;
    _iniciado = true;

    try {
      _suscripcion ??= Connectivity().onConnectivityChanged.listen(
        actualizarDesdeEnlace,
        onError: (Object e) => debugPrint('⚠️ NetPolicy: enlace ilegible: $e'),
      );
    } catch (e) {
      // Sin soporte de conectividad (tests, escritorio raro): se sigue
      // clasificando solo por mediciones.
      debugPrint('⚠️ NetPolicy: sin observador de enlace: $e');
    }
  }

  /// `true` si el enlace de red reportado permite intentar una petición.
  void actualizarDesdeEnlace(List<ConnectivityResult> resultados) {
    final bool hay = resultados.any((r) => r != ConnectivityResult.none);
    if (hay == _hayEnlace) return;
    _hayEnlace = hay;
    _recalcular();
  }

  /// Registra una medición real de red. Es lo que alimenta la clasificación.
  void registrarMedicion({
    required Duration ttfb,
    required Duration total,
    required int bytesIn,
  }) {
    final double rtt = ttfb.inMilliseconds.toDouble();
    _rttEwmaMs = _muestras == 0 ? rtt : (_rttEwmaMs * (1 - _alfa) + rtt * _alfa);

    if (bytesIn >= tamanoMinimoParaCaudal && total.inMilliseconds > 0) {
      final double caudal = bytesIn / (total.inMilliseconds / 1000);
      _caudalEwma =
          _muestras == 0 ? caudal : (_caudalEwma * (1 - _alfa) + caudal * _alfa);
    }

    _muestras++;
    _recalcular();
  }

  void _recalcular() {
    final ClaseRed anterior = _clase;

    if (!_hayEnlace) {
      _clase = ClaseRed.sinRed;
    } else if (_muestras < muestrasMinimas) {
      _clase = ClaseRed.desconocida;
    } else if (_rttEwmaMs >= umbralRtt2g.inMilliseconds) {
      _clase = ClaseRed.movil2g;
    } else if (_rttEwmaMs >= umbralRtt3g.inMilliseconds) {
      _clase = ClaseRed.movil3g;
    } else if (_caudalEwma > 0 &&
        _caudalEwma < umbralCaudal2gBytesPorSegundo) {
      // RTT bueno pero caudal de 2G: pasa cuando el RTT medido es solo el TTFB
      // de una respuesta pequeña servida desde caché intermedia.
      _clase = ClaseRed.movil2g;
    } else if (_caudalEwma >= umbralCaudalBuenoBytesPorSegundo) {
      _clase = ClaseRed.wifi;
    } else {
      _clase = ClaseRed.movil4g;
    }

    if (_clase != anterior) {
      debugPrint(
        '📶 NetPolicy: ${anterior.etiqueta} → ${_clase.etiqueta} '
        '(rtt ${_rttEwmaMs.round()} ms, caudal '
        '${(_caudalEwma / 1024).toStringAsFixed(1)} KB/s, $_muestras muestras)',
      );
      clase.value = _clase;
    }
  }

  /// Solo para pruebas y para reiniciar la medición tras un cambio de red.
  @visibleForTesting
  void reiniciar() {
    _rttEwmaMs = 0;
    _caudalEwma = 0;
    _muestras = 0;
    _recalcular();
  }

  void detener() {
    _suscripcion?.cancel();
    _suscripcion = null;
    _iniciado = false;
  }
}
