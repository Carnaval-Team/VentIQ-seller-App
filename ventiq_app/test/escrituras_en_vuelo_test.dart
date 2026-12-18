import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_app/services/escrituras_en_vuelo.dart';

/// Prioridad del cobro sobre el sync de fondo.
///
/// Lo único que hace falta garantizar: mientras una escritura corre, el flag
/// está arriba; y una excepción **no** puede dejarlo arriba para siempre (eso
/// apagaría el sync hasta reiniciar la app).
void main() {
  setUp(() => EscriturasEnVuelo.reiniciarParaPruebas());

  test('sin escrituras no hay prioridad', () {
    expect(EscriturasEnVuelo.hayEscritura, isFalse);
    expect(EscriturasEnVuelo.enVuelo, 0);
  });

  test('mientras corre una escritura el flag está arriba', () async {
    final Future<int> futura = EscriturasEnVuelo.conPrioridad(() async {
      expect(EscriturasEnVuelo.hayEscritura, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      return 1;
    });

    // Antes de esperarla, ya está marcada.
    expect(EscriturasEnVuelo.hayEscritura, isTrue);
    expect(await futura, 1);
    expect(EscriturasEnVuelo.hayEscritura, isFalse);
  });

  test('una excepción libera el flag igualmente', () async {
    await expectLater(
      EscriturasEnVuelo.conPrioridad<void>(
        () async => throw StateError('la venta falló'),
      ),
      throwsA(isA<StateError>()),
    );

    expect(EscriturasEnVuelo.hayEscritura, isFalse);
    expect(EscriturasEnVuelo.enVuelo, 0);
  });

  test('dos escrituras simultáneas no se pisan', () async {
    final Future<void> a = EscriturasEnVuelo.conPrioridad<void>(() async {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    final Future<void> b = EscriturasEnVuelo.conPrioridad<void>(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });

    expect(EscriturasEnVuelo.enVuelo, 2);
    expect(EscriturasEnVuelo.maximoObservado, 2);

    await b;
    expect(EscriturasEnVuelo.hayEscritura, isTrue);
    await a;
    expect(EscriturasEnVuelo.hayEscritura, isFalse);
  });

  test('el valor de retorno se propaga', () async {
    final String r = await EscriturasEnVuelo.conPrioridad<String>(
      () async => 'ok',
    );
    expect(r, 'ok');
  });
}
