import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_app/config/net_policy.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DeadlinesRed', () {
    test('cada clase tiene un plazo y el total siempre es mayor que el TTFB', () {
      for (final ClaseRed clase in ClaseRed.values) {
        final DeadlinesRed d = DeadlinesRed.para(clase);
        expect(d.ttfb, greaterThan(Duration.zero), reason: clase.name);
        expect(
          d.total,
          greaterThan(d.ttfb),
          reason: 'en ${clase.name} el total debe dar tiempo a bajar el cuerpo',
        );
      }
    });

    test('2G es más tolerante que wifi', () {
      expect(
        DeadlinesRed.para(ClaseRed.movil2g).ttfb,
        greaterThan(DeadlinesRed.para(ClaseRed.wifi).ttfb),
      );
      expect(
        DeadlinesRed.para(ClaseRed.movil2g).total,
        greaterThan(DeadlinesRed.para(ClaseRed.wifi).total),
      );
    });

    test('sin red se falla rápido', () {
      expect(
        DeadlinesRed.para(ClaseRed.sinRed).ttfb.inSeconds,
        lessThanOrEqualTo(5),
      );
    });
  });

  group('NetPolicy.deadlines y esLenta', () {
    setUp(() {
      NetPolicy.instance.actualizarDesdeEnlace(<ConnectivityResult>[
        ConnectivityResult.wifi,
      ]);
      NetPolicy.instance.reiniciar();
    });

    test('mientras mide usa los plazos intermedios, no los de wifi', () {
      expect(NetPolicy.instance.claseActual, ClaseRed.desconocida);
      expect(
        NetPolicy.instance.deadlines.ttfb,
        DeadlinesRed.desconocida.ttfb,
      );
      expect(NetPolicy.instance.esLenta, isFalse);
    });

    test('con medidas lentas los plazos pasan a los de 2G y marca esLenta', () {
      for (int i = 0; i < 3; i++) {
        NetPolicy.instance.registrarMedicion(
          ttfb: const Duration(milliseconds: 1500),
          total: const Duration(seconds: 3),
          bytesIn: 3000,
        );
      }
      expect(NetPolicy.instance.claseActual, ClaseRed.movil2g);
      expect(NetPolicy.instance.deadlines.ttfb, DeadlinesRed.movil2g.ttfb);
      expect(NetPolicy.instance.esLenta, isTrue);
    });
  });

  group('NetPolicy.timeoutSonda', () {
    setUp(() {
      NetPolicy.instance.actualizarDesdeEnlace(<ConnectivityResult>[
        ConnectivityResult.wifi,
      ]);
      NetPolicy.instance.reiniciar();
    });

    test('en wifi la sonda corta a 8 s', () {
      expect(NetPolicy.instance.timeoutSonda, const Duration(seconds: 8));
    });

    test('en 2G la sonda espera 15 s: la red funciona, solo tarda', () {
      for (int i = 0; i < 3; i++) {
        NetPolicy.instance.registrarMedicion(
          ttfb: const Duration(milliseconds: 2200),
          total: const Duration(seconds: 3),
          bytesIn: 4000,
        );
      }
      expect(NetPolicy.instance.claseActual, ClaseRed.movil2g);
      expect(NetPolicy.instance.timeoutSonda, const Duration(seconds: 15));
    });

    test('el corte nunca pasa de 30 s aunque el RTT se dispare', () {
      for (int i = 0; i < 6; i++) {
        NetPolicy.instance.registrarMedicion(
          ttfb: const Duration(seconds: 12),
          total: const Duration(seconds: 20),
          bytesIn: 4000,
        );
      }
      expect(
        NetPolicy.instance.timeoutSonda,
        lessThanOrEqualTo(const Duration(seconds: 30)),
      );
    });
  });
}
