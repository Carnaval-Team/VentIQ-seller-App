import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_app/config/link_state.dart';

/// Reglas de la histéresis de conectividad.
///
/// El caso que motivó todo esto: en 2G una sonda de 8 s falla con la red viva.
/// Declarar "sin conexión" por eso expulsa al vendedor al modo offline a media
/// venta.
void main() {
  const Duration intervalo = Duration(seconds: 30);
  final DateTime ahora = DateTime(2026, 12, 17, 12);

  group('EvaluadorEnlace', () {
    test('un fallo aislado no declara caída', () {
      final EvaluadorEnlace e = EvaluadorEnlace();

      final bool cambio = e.evaluar(
        hayEnlace: true,
        sondaOk: false,
        ahora: ahora,
        intervalo: intervalo,
      );

      expect(cambio, isFalse);
      expect(e.conectado, isTrue);
      expect(e.fallosConsecutivos, 1);
    });

    test('dos fallos seguidos sí declaran caída, y solo se avisa una vez', () {
      final EvaluadorEnlace e = EvaluadorEnlace();

      expect(
        e.evaluar(
          hayEnlace: true,
          sondaOk: false,
          ahora: ahora,
          intervalo: intervalo,
        ),
        isFalse,
      );
      expect(
        e.evaluar(
          hayEnlace: true,
          sondaOk: false,
          ahora: ahora,
          intervalo: intervalo,
        ),
        isTrue,
      );
      expect(e.conectado, isFalse);

      // Un tercer fallo no vuelve a "cambiar" el estado.
      expect(
        e.evaluar(
          hayEnlace: true,
          sondaOk: false,
          ahora: ahora,
          intervalo: intervalo,
        ),
        isFalse,
      );
    });

    test('sin interfaz de red cae de inmediato', () {
      final EvaluadorEnlace e = EvaluadorEnlace();

      final bool cambio = e.evaluar(
        hayEnlace: false,
        sondaOk: false,
        ahora: ahora,
        intervalo: intervalo,
      );

      expect(cambio, isTrue);
      expect(e.conectado, isFalse);
    });

    test('si la app tuvo éxito hace poco, la sonda no declara caída', () {
      final EvaluadorEnlace e = EvaluadorEnlace();

      // Cinco sondeos fallidos seguidos, pero la app habló con el servidor
      // hace 10 s (menos que 2 × intervalo).
      for (int i = 0; i < 5; i++) {
        e.evaluar(
          hayEnlace: true,
          sondaOk: false,
          ahora: ahora,
          intervalo: intervalo,
          ultimoExitoApp: ahora.subtract(const Duration(seconds: 10)),
        );
      }

      expect(e.conectado, isTrue);
    });

    test('un éxito viejo ya no protege', () {
      final EvaluadorEnlace e = EvaluadorEnlace();

      for (int i = 0; i < 2; i++) {
        e.evaluar(
          hayEnlace: true,
          sondaOk: false,
          ahora: ahora,
          intervalo: intervalo,
          ultimoExitoApp: ahora.subtract(const Duration(minutes: 5)),
        );
      }

      expect(e.conectado, isFalse);
    });

    test('al volver la sonda se recupera y se resetean los fallos', () {
      final EvaluadorEnlace e = EvaluadorEnlace();

      e.evaluar(
        hayEnlace: true,
        sondaOk: false,
        ahora: ahora,
        intervalo: intervalo,
      );
      e.evaluar(
        hayEnlace: true,
        sondaOk: false,
        ahora: ahora,
        intervalo: intervalo,
      );
      expect(e.conectado, isFalse);

      final bool cambio = e.evaluar(
        hayEnlace: true,
        sondaOk: true,
        ahora: ahora,
        intervalo: intervalo,
      );

      expect(cambio, isTrue);
      expect(e.conectado, isTrue);
      expect(e.fallosConsecutivos, 0);
    });

    test('un éxito con el estado ya arriba no genera evento', () {
      final EvaluadorEnlace e = EvaluadorEnlace();

      expect(
        e.evaluar(
          hayEnlace: true,
          sondaOk: true,
          ahora: ahora,
          intervalo: intervalo,
        ),
        isFalse,
      );
    });
  });
}
