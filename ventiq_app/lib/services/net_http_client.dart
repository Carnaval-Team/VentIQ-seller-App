import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../config/net_policy.dart';
import 'net_platform_client.dart';
import 'net_telemetry.dart';
import 'net_timeout.dart';

/// Cliente HTTP de la app: mide cada petición y deja el enganche para los
/// deadlines.
///
/// Se inyecta una sola vez en `Supabase.initialize(httpClient: ...)`, de modo
/// que auth, PostgREST y storage pasan todos por aquí. Es el único punto donde
/// se pueden contar bytes y tiempos sin parchear cada `rpc()`.
///
/// Fase 0: solo observa. La fase 1 añade el deadline por clase de red en
/// [_deadlineDe]: es el hueco marcado con TODO.
class NetHttpClient extends http.BaseClient {
  NetHttpClient({
    http.Client? interno,
    NetTelemetry? telemetria,
    NetPolicy? politica,
    String? proxy,
    DeadlinesRed? deadlinesFijos,
  }) : _interno = interno ?? crearClientePlataforma(proxy: proxy),
       _telemetria = telemetria ?? NetTelemetry.instance,
       _politica = politica ?? NetPolicy.instance,
       _deadlinesFijos = deadlinesFijos;

  /// Proxy de medición, definido al compilar:
  /// `flutter run --dart-define=NET_PROXY=http://10.0.2.2:8888`
  static const String proxyConfigurado = String.fromEnvironment('NET_PROXY');

  static NetHttpClient? _instancia;

  /// Instancia única que se pasa a Supabase.
  static NetHttpClient get instance =>
      _instancia ??= NetHttpClient(proxy: proxyConfigurado);

  final http.Client _interno;
  final NetTelemetry _telemetria;
  final NetPolicy _politica;

  /// Solo para pruebas: sustituye los deadlines que salen de la clase de red.
  final DeadlinesRed? _deadlinesFijos;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final Stopwatch reloj = Stopwatch()..start();
    final Uri uri = request.url;
    final String host = uri.host;
    final String ruta = _rutaSegura(uri);
    final String clave = '${request.method} $host$ruta';
    final int intento = _telemetria.intentoPara(clave);
    final int bytesOut = request.contentLength ?? 0;

    // Deadlines por clase de red. Sin esto una petición a un servidor mudo se
    // queda colgada hasta el timeout del sistema operativo (>100 s en Android)
    // y la pantalla no falla: se queda muda.
    final DeadlinesRed dl = _deadlinesFijos ?? _politica.deadlines;

    int bytesIn = 0;
    int ttfbMs = 0;
    bool cerrado = false;
    String? encoding;

    void cerrar({int? status, String? error}) {
      if (cerrado) return;
      cerrado = true;
      reloj.stop();
      _telemetria.registrar(
        RegistroRed(
          ts: DateTime.now(),
          metodo: request.method,
          host: host,
          ruta: ruta,
          status: status,
          ttfbMs: ttfbMs,
          totalMs: reloj.elapsedMilliseconds,
          bytesIn: bytesIn,
          bytesOut: bytesOut,
          contentEncoding: encoding,
          clase: _politica.claseActual,
          intento: intento,
          error: error,
        ),
      );
      if (status != null && status < 500) {
        _politica.registrarMedicion(
          ttfb: Duration(milliseconds: ttfbMs),
          total: reloj.elapsed,
          bytesIn: bytesIn,
        );
      }
    }

    try {
      final http.StreamedResponse respuesta = await _interno.send(request).timeout(
        dl.ttfb,
        onTimeout: () => throw NetTimeoutException('ttfb', dl.ttfb),
      );
      ttfbMs = reloj.elapsedMilliseconds;
      // Dart suele quitar `content-encoding` al descomprimir solo. Si llega,
      // es la prueba directa de que el servidor comprime; si no llega, la
      // relación bytes-de-cable / bytes-lógicos del proxy lo dirá igual.
      encoding = respuesta.headers['content-encoding'];

      final Stream<List<int>> contado = _conDeadlineTotal(
        respuesta.stream,
        dl.total - reloj.elapsed,
        dl.total,
      ).transform(
        StreamTransformer<List<int>, List<int>>.fromHandlers(
          handleData: (List<int> datos, EventSink<List<int>> sink) {
            bytesIn += datos.length;
            sink.add(datos);
          },
          handleError: (Object e, StackTrace st, EventSink<List<int>> sink) {
            cerrar(status: respuesta.statusCode, error: clasificarError(e));
            sink.addError(e, st);
          },
          handleDone: (EventSink<List<int>> sink) {
            cerrar(status: respuesta.statusCode);
            sink.close();
          },
        ),
      );

      return http.StreamedResponse(
        contado,
        respuesta.statusCode,
        contentLength: respuesta.contentLength,
        request: respuesta.request,
        headers: respuesta.headers,
        isRedirect: respuesta.isRedirect,
        persistentConnection: respuesta.persistentConnection,
        reasonPhrase: respuesta.reasonPhrase,
      );
    } catch (e) {
      cerrar(error: clasificarError(e));
      rethrow;
    }
  }

  @override
  void close() => _interno.close();

  /// Aplica el deadline **total**: si el cuerpo no termina a tiempo, la
  /// petición falla. `Stream.timeout` no sirve aquí porque mide silencios entre
  /// eventos, no el plazo completo.
  static Stream<List<int>> _conDeadlineTotal(
    Stream<List<int>> origen,
    Duration restante,
    Duration limite,
  ) {
    if (restante <= Duration.zero) {
      return Stream<List<int>>.error(NetTimeoutException('total', limite));
    }

    late final StreamSubscription<List<int>> sub;
    final StreamController<List<int>> ctrl = StreamController<List<int>>();
    final Timer vence = Timer(restante, () {
      sub.cancel();
      if (!ctrl.isClosed) {
        ctrl.addError(NetTimeoutException('total', limite));
        ctrl.close();
      }
    });

    sub = origen.listen(
      (List<int> datos) {
        if (!ctrl.isClosed) ctrl.add(datos);
      },
      onError: (Object e, StackTrace st) {
        if (!ctrl.isClosed) {
          ctrl.addError(e, st);
          ctrl.close();
        }
      },
      onDone: () {
        vence.cancel();
        if (!ctrl.isClosed) ctrl.close();
      },
      cancelOnError: true,
    );

    ctrl.onCancel = () {
      vence.cancel();
      return sub.cancel();
    };

    return ctrl.stream;
  }

  /// Camino sin query string ni fragmento: nunca se registran tokens.
  static String _rutaSegura(Uri uri) {
    if (uri.path.isEmpty) return '/';
    return uri.path;
  }

  /// Traduce la excepción de transporte a una etiqueta corta y estable.
  @visibleForTesting
  static String clasificarError(Object error) {
    if (error is TimeoutException) return 'timeout';
    final String texto = error.toString().toLowerCase();
    if (texto.contains('handshake') || texto.contains('certificate')) {
      return 'tls';
    }
    if (texto.contains('failed host lookup') ||
        texto.contains('nodename nor servname') ||
        texto.contains('no address associated')) {
      return 'dns';
    }
    if (texto.contains('connection refused')) return 'rechazada';
    if (texto.contains('connection reset') ||
        texto.contains('connection closed') ||
        texto.contains('broken pipe')) {
      return 'cortada';
    }
    // `SocketException` sin `dart:io` disponible (web) cae aquí por texto.
    if (texto.contains('network is unreachable') ||
        texto.contains('socketexception') ||
        texto.contains('os error') ||
        error.runtimeType.toString() == 'SocketException') {
      return 'socket';
    }
    if (error is http.ClientException) return 'cliente';
    return 'otro';
  }
}
