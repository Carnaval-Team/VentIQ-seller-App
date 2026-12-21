import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:ventiq_app/utils/operation_deadline.dart';

/// Plazo y clasificación de las escrituras.
///
/// La regla que protege el dinero: un timeout **no** significa "no se registró".
/// Significa "no lo sé", y por eso el llamante reenvía la misma solicitud con su
/// clave, nunca una nueva.
void main() {
  group('conPlazo', () {
    test('una operación que termina devuelve el valor', () async {
      final ResultadoOperacion<int> r = await conPlazo<int>(
        () async => 42,
        limite: const Duration(seconds: 1),
      );

      expect(r.estado, ResultadoEscritura.ok);
      expect(r.valor, 42);
      expect(r.pudoQuedarRegistrada, isFalse);
    });

    test('una operación que no responde vence en el plazo', () async {
      final Stopwatch reloj = Stopwatch()..start();
      final ResultadoOperacion<int> r = await conPlazo<int>(
        () => Completer<int>().future,
        limite: const Duration(milliseconds: 120),
      );
      reloj.stop();

      expect(r.estado, ResultadoEscritura.vencida);
      expect(r.valor, isNull);
      expect(reloj.elapsedMilliseconds, lessThan(2000));
      expect(r.pudoQuedarRegistrada, isTrue);
    });

    test('un fallo de transporte se clasifica como error de red', () async {
      final ResultadoOperacion<int> r = await conPlazo<int>(
        () => Future<int>.error(
          http.ClientException('Connection closed before full header'),
        ),
        limite: const Duration(seconds: 1),
      );

      expect(r.estado, ResultadoEscritura.errorRed);
      expect(r.pudoQuedarRegistrada, isTrue);
    });

    test('un error de negocio NO se confunde con un problema de red', () async {
      final ResultadoOperacion<int> r = await conPlazo<int>(
        () => Future<int>.error(StateError('falta la constancia')),
        limite: const Duration(seconds: 1),
      );

      expect(r.estado, ResultadoEscritura.errorNegocio);
      expect(r.pudoQuedarRegistrada, isFalse);
    });

    test('el tiempo transcurrido se informa en todos los casos', () async {
      final ResultadoOperacion<int> ok = await conPlazo<int>(
        () async => 1,
        limite: const Duration(seconds: 1),
      );
      final ResultadoOperacion<int> mal = await conPlazo<int>(
        () => Future<int>.error(StateError('x')),
        limite: const Duration(seconds: 1),
      );

      expect(ok.transcurrido, isNot(Duration.zero));
      expect(mal.transcurrido, isNot(Duration.zero));
    });
  });

  group('esFalloDeRed', () {
    test('reconoce los fallos de transporte de la app', () {
      expect(esFalloDeRed(TimeoutException('x')), isTrue);
      expect(
        esFalloDeRed(
          http.ClientException('Failed host lookup: x.supabase.co'),
        ),
        isTrue,
      );
      expect(esFalloDeRed(Exception('Connection reset by peer')), isTrue);
      expect(esFalloDeRed(Exception('HandshakeException')), isTrue);
      expect(esFalloDeRed(Exception('network is unreachable')), isTrue);
    });

    test('un error de servidor no es de red', () {
      expect(esFalloDeRed(Exception('42501 acceso denegado')), isFalse);
      expect(esFalloDeRed(StateError('pago no cuadra con las líneas')), isFalse);
    });
  });
}
