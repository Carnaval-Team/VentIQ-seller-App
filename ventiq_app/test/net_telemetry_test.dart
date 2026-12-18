import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:ventiq_app/config/net_policy.dart';
import 'package:ventiq_app/services/net_http_client.dart';
import 'package:ventiq_app/services/net_telemetry.dart';
import 'package:ventiq_app/services/net_timeout.dart';

/// Cliente falso: devuelve una respuesta en trozos, sin tocar la red.
class _ClienteFalso extends http.BaseClient {
  _ClienteFalso({
    this.trozos = const <String>['hola ', 'mundo'],
    this.status = 200,
    this.fallo,
  });

  final List<String> trozos;
  final int status;
  final Object? fallo;

  int llamadas = 0;
  http.BaseRequest? ultima;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    llamadas++;
    ultima = request;
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final Object? error = fallo;
    if (error != null) throw error;

    final Stream<List<int>> cuerpo = Stream<List<int>>.fromIterable(
      trozos.map(utf8.encode),
    );
    return http.StreamedResponse(
      cuerpo,
      status,
      request: request,
    );
  }
}

/// Cliente que no responde nunca (servidor mudo).
class _ClienteMudo extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    return Completer<http.StreamedResponse>().future;
  }
}

/// Cliente que manda cabecera y deja el cuerpo colgado.
class _ClienteCuerpoColgado extends http.BaseClient {
  final StreamController<List<int>> _cuerpo = StreamController<List<int>>();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    _cuerpo.add(utf8.encode('media '));
    // Nunca se cierra: el cuerpo se queda a medias a propósito.
    return http.StreamedResponse(_cuerpo.stream, 200, request: request);
  }
}

RegistroRed _registro({
  String ruta = '/rest/v1/rpc/get_home_catalogo_tpv',
  int totalMs = 100,
  int bytesIn = 1000,
  int? status = 200,
  String? error,
  DateTime? ts,
}) {
  return RegistroRed(
    ts: ts ?? DateTime.now(),
    metodo: 'POST',
    host: 'x.supabase.co',
    ruta: ruta,
    status: status,
    ttfbMs: totalMs,
    totalMs: totalMs,
    bytesIn: bytesIn,
    bytesOut: 10,
    clase: ClaseRed.movil2g,
    error: error,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('RegistroRed', () {
    test('serializa solo el camino, sin query ni tokens', () {
      final RegistroRed r = _registro();
      final Map<String, Object?> json = r.toJson();

      expect(json['ruta'], '/rest/v1/rpc/get_home_catalogo_tpv');
      expect(json['host'], 'x.supabase.co');
      expect(json['bytes_in'], 1000);
      expect(json['clase_red'], 'movil2g');
      expect(json.containsKey('token'), isFalse);
    });

    test('esError reconoce fallo de transporte y status 4xx/5xx', () {
      expect(_registro(status: 200).esError, isFalse);
      expect(_registro(status: 500).esError, isTrue);
      expect(_registro(status: null, error: 'timeout').esError, isTrue);
    });
  });

  group('NetTelemetry', () {
    test('el buffer circular conserva los últimos y no crece', () {
      final NetTelemetry t = NetTelemetry.instance..limpiar();
      for (int i = 0; i < NetTelemetry.capacidad + 120; i++) {
        t.registrar(_registro(bytesIn: i));
      }
      expect(t.totalRegistros, NetTelemetry.capacidad);
      expect(t.registros.last.bytesIn, NetTelemetry.capacidad + 119);
    });

    test('resumen agrupa por ruta y calcula p50/p95 y media de bytes', () {
      final NetTelemetry t = NetTelemetry.instance..limpiar();
      for (int i = 1; i <= 10; i++) {
        t.registrar(_registro(totalMs: i * 100, bytesIn: 100 * i));
      }
      t.registrar(_registro(ruta: '/rest/v1/rpc/otra', totalMs: 5));

      final List<ResumenRuta> resumen = t.resumen();
      expect(resumen.length, 2);

      final ResumenRuta catalogo = resumen.firstWhere(
        (ResumenRuta r) => r.clave.contains('get_home_catalogo_tpv'),
      );
      expect(catalogo.llamadas, 10);
      expect(catalogo.p50Ms, 500);
      expect(catalogo.p95Ms, 1000);
      expect(catalogo.bytesInMedios, 550);
    });

    test('intentoPara cuenta repeticiones de la misma ruta', () {
      final NetTelemetry t = NetTelemetry.instance..limpiar();
      const String clave = 'POST x.supabase.co/rest/v1/rpc/x';
      expect(t.intentoPara(clave), 1);
      t.registrar(_registro(ruta: '/rest/v1/rpc/x'));
      expect(t.intentoPara(clave), 2);
    });

    test('volcarJsonl escribe una línea JSON por registro', () async {
      final Directory dir = Directory.systemTemp.createTempSync('red2g_tel');
      addTearDown(() => dir.deleteSync(recursive: true));

      final NetTelemetry t = NetTelemetry.instance..limpiar();
      t.registrar(_registro(totalMs: 10));
      t.registrar(_registro(totalMs: 20));

      final ResultadoVolcado resultado = await t.volcarJsonl(
        directorio: dir.path,
        nombre: 'prueba',
      );
      expect(resultado.ok, isTrue, reason: resultado.error);

      final List<String> lineas = File(
        resultado.destino!,
      ).readAsLinesSync().where((String l) => l.trim().isNotEmpty).toList();
      expect(lineas.length, 2);
      expect((jsonDecode(lineas.first) as Map)['total_ms'], 10);
    });

    test('si no puede escribir, devuelve el motivo y no un "no se pudo"', () async {
      final Directory dir = Directory.systemTemp.createTempSync('red2g_tel2');
      addTearDown(() => dir.deleteSync(recursive: true));

      // Un archivo con el nombre del directorio: crear el directorio falla.
      final File ocupado = File('${dir.path}${Platform.pathSeparator}ocupado')
        ..writeAsStringSync('x');

      final NetTelemetry t = NetTelemetry.instance..limpiar();
      t.registrar(_registro());

      final ResultadoVolcado resultado = await t.volcarJsonl(
        directorio: ocupado.path,
      );

      expect(resultado.ok, isFalse);
      expect(resultado.error, isNotNull);
      expect(resultado.error!.trim(), isNotEmpty);
      expect(resultado.destino, isNull);
    });

    test('totales de bytes y errores', () {
      final NetTelemetry t = NetTelemetry.instance..limpiar();
      t.registrar(_registro(bytesIn: 300));
      t.registrar(_registro(bytesIn: 200, status: 503));

      expect(t.bytesInTotales, 500);
      expect(t.errores, 1);
    });
  });

  group('NetHttpClient', () {
    setUp(() {
      NetTelemetry.instance.limpiar();
      NetPolicy.instance.reiniciar();
    });

    test('cuenta bytes del cuerpo y mide el TTFB', () async {
      final _ClienteFalso falso = _ClienteFalso();
      final NetHttpClient cliente = NetHttpClient(interno: falso);

      final http.StreamedResponse respuesta = await cliente.send(
        http.Request('POST', Uri.parse('https://x.supabase.co/rest/v1/rpc/x'))
          ..body = '1234567890',
      );
      expect(respuesta.statusCode, 200);

      final String cuerpo = await respuesta.stream.bytesToString();
      expect(cuerpo, 'hola mundo');

      final RegistroRed r = NetTelemetry.instance.registros.single;
      expect(r.bytesIn, utf8.encode('hola mundo').length);
      expect(r.bytesOut, 10);
      expect(r.status, 200);
      expect(r.ttfbMs, greaterThanOrEqualTo(15));
      expect(r.ruta, '/rest/v1/rpc/x');
      expect(r.error, isNull);
    });

    test('registra el error de transporte y lo relanza', () async {
      final _ClienteFalso falso = _ClienteFalso(
        fallo: http.ClientException('Connection closed before full header'),
      );
      final NetHttpClient cliente = NetHttpClient(interno: falso);

      await expectLater(
        cliente.send(
          http.Request('GET', Uri.parse('https://x.supabase.co/rest/v1/y')),
        ),
        throwsA(isA<http.ClientException>()),
      );

      final RegistroRed r = NetTelemetry.instance.registros.single;
      expect(r.error, 'cortada');
      expect(r.status, isNull);
    });

    test('un status 5xx queda registrado como error', () async {
      final NetHttpClient cliente = NetHttpClient(
        interno: _ClienteFalso(status: 503, trozos: const <String>['mal']),
      );

      final http.StreamedResponse respuesta = await cliente.send(
        http.Request('GET', Uri.parse('https://x.supabase.co/rest/v1/z')),
      );
      await respuesta.stream.bytesToString();

      final RegistroRed r = NetTelemetry.instance.registros.single;
      expect(r.status, 503);
      expect(r.esError, isTrue);
    });

    test('clasifica los fallos de red que importan en 2G', () {
      expect(NetHttpClient.clasificarError(TimeoutException('x')), 'timeout');
      expect(
        NetHttpClient.clasificarError(
          http.ClientException('Failed host lookup: x.supabase.co'),
        ),
        'dns',
      );
      expect(
        NetHttpClient.clasificarError(
          http.ClientException('HandshakeException: timeout'),
        ),
        'tls',
      );
      expect(
        NetHttpClient.clasificarError(Exception('Connection reset by peer')),
        'cortada',
      );
    });

    test('un servidor mudo falla con NetTimeout, no se cuelga', () async {
      final NetHttpClient cliente = NetHttpClient(
        interno: _ClienteMudo(),
        deadlinesFijos: const DeadlinesRed(
          ttfb: Duration(milliseconds: 150),
          total: Duration(seconds: 2),
        ),
      );

      final Stopwatch reloj = Stopwatch()..start();
      await expectLater(
        cliente.send(
          http.Request('GET', Uri.parse('https://x.supabase.co/rest/v1/mudo')),
        ),
        throwsA(isA<NetTimeoutException>()),
      );
      reloj.stop();

      expect(reloj.elapsedMilliseconds, lessThan(2000));
      final RegistroRed r = NetTelemetry.instance.registros.single;
      expect(r.error, 'timeout');
    });

    test('un cuerpo que no termina falla por el deadline total', () async {
      final NetHttpClient cliente = NetHttpClient(
        interno: _ClienteCuerpoColgado(),
        deadlinesFijos: const DeadlinesRed(
          ttfb: Duration(seconds: 1),
          total: Duration(milliseconds: 200),
        ),
      );

      final http.StreamedResponse respuesta = await cliente.send(
        http.Request('GET', Uri.parse('https://x.supabase.co/rest/v1/cola')),
      );

      await expectLater(
        respuesta.stream.bytesToString(),
        throwsA(isA<TimeoutException>()),
      );

      final RegistroRed r = NetTelemetry.instance.registros.single;
      expect(r.error, 'timeout');
    });
  });

  group('NetPolicy', () {
    setUp(() {
      // El estado del enlace es global entre tests: se restaura explícitamente.
      NetPolicy.instance.actualizarDesdeEnlace(<ConnectivityResult>[
        ConnectivityResult.wifi,
      ]);
      NetPolicy.instance.reiniciar();
    });

    test('tres medidas lentas clasifican como 2G', () {
      final NetPolicy p = NetPolicy.instance;
      for (int i = 0; i < 3; i++) {
        p.registrarMedicion(
          ttfb: const Duration(milliseconds: 1400),
          total: const Duration(milliseconds: 3000),
          bytesIn: 20000,
        );
      }
      expect(p.claseActual, ClaseRed.movil2g);
    });

    test('tres medidas rápidas con caudal alto clasifican como wifi', () {
      final NetPolicy p = NetPolicy.instance;
      for (int i = 0; i < 3; i++) {
        p.registrarMedicion(
          ttfb: const Duration(milliseconds: 40),
          total: const Duration(milliseconds: 120),
          bytesIn: 60000,
        );
      }
      expect(p.claseActual, ClaseRed.wifi);
    });

    test('sin red reportada, la clase es sinRed', () {
      final NetPolicy p = NetPolicy.instance;
      p.actualizarDesdeEnlace(<ConnectivityResult>[
        ConnectivityResult.none,
      ]);
      expect(p.claseActual, ClaseRed.sinRed);
    });

    test('una sola muestra no clasifica todavía', () {
      final NetPolicy p = NetPolicy.instance;
      p.registrarMedicion(
        ttfb: const Duration(milliseconds: 1400),
        total: const Duration(seconds: 3),
        bytesIn: 1000,
      );
      expect(p.claseActual, ClaseRed.desconocida);
    });
  });
}
