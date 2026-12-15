import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/utils/aterrizaje_recepcion.dart';

/// El aterrizaje del costo lo ejecuta el servidor dentro del vínculo
/// compra↔recepción (migración 18) y devuelve un jsonb. Aquí solo se prueba la
/// traducción a mensaje: ningún test toca la red.
void main() {
  group('interpretarAterrizaje', () {
    test('sin jsonb no se intentó aterrizar', () {
      final r = interpretarAterrizaje(null);
      expect(r.sinIntentar, isTrue);
      expect(r.texto, isEmpty);
      expect(r.esError, isFalse);
    });

    test('ok con cargo y ajustes nombra los dos importes', () {
      final r = interpretarAterrizaje({
        'status': 'ok',
        'cargo_suma': '5000.00',
        'ajustes_aplicados': '1000',
      });
      expect(r.esError, isFalse);
      expect(r.estado, 'ok');
      expect(r.texto, contains('cargo aterrizado: 5000.00 USD'));
      expect(r.texto, contains('ajustes aplicados: 1000.00 USD'));
      expect(r.texto, startsWith(' · '));
    });

    test('ok solo con cargo no inventa ajustes', () {
      final r = interpretarAterrizaje({
        'status': 'ok',
        'cargo_suma': 12.5,
        'ajustes_aplicados': 0,
      });
      expect(r.texto, contains('cargo aterrizado: 12.50 USD'));
      expect(r.texto, isNot(contains('ajustes')));
    });

    test('ok sin importes avisa que ya estaba aplicado', () {
      final r = interpretarAterrizaje({'status': 'ok'});
      expect(r.esError, isFalse);
      expect(r.texto, contains('ya estaba aplicado'));
    });

    test('sin_cargo no es un error', () {
      final r = interpretarAterrizaje({'status': 'sin_cargo'});
      expect(r.esError, isFalse);
      expect(r.texto, contains('sin cargo de importadora'));
    });

    test('omitido dice quién paga cuando el origen viaja', () {
      final r = interpretarAterrizaje({
        'status': 'omitido',
        'origen_pago': 'wallet_proveedor',
      });
      expect(r.esError, isFalse);
      expect(r.texto, contains('wallet_proveedor'));
      expect(r.texto, contains('no se toca el costo'));
    });

    test('error conserva el mensaje del servidor y manda a la compra', () {
      final r = interpretarAterrizaje({
        'status': 'error',
        'message':
            '13b: no hay tipo de costo Importadora (ni de la tienda 44 ni global).',
      });
      expect(r.esError, isTrue);
      expect(r.texto, contains('NO se aterrizó'));
      expect(r.texto, contains('no hay tipo de costo Importadora'));
      expect(r.texto, contains('Aterrizar cargo'));
    });

    test('error sin detalle no deja el texto vacío', () {
      final r = interpretarAterrizaje({'status': 'error'});
      expect(r.esError, isTrue);
      expect(r.texto, contains('error desconocido'));
    });

    test('estado desconocido se trata como fallo', () {
      final r = interpretarAterrizaje({'status': 'raro'});
      expect(r.esError, isTrue);
      expect(r.texto, contains('raro'));
    });

    test('acepta `estado` además de `status`', () {
      final r = interpretarAterrizaje({'estado': 'sin_cargo'});
      expect(r.estado, 'sin_cargo');
      expect(r.texto, contains('sin cargo'));
    });
  });
}
