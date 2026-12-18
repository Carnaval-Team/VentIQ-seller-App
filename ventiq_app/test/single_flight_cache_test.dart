import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_app/services/single_flight_cache.dart';

/// La caché que ataca el gasto medido: 36 lecturas de la misma fila de
/// configuración y 20 peticiones duplicadas a menos de 1 s de su gemela.
void main() {
  group('SingleFlightCache', () {
    test('dos llamadas simultáneas comparten una sola carga', () async {
      final SingleFlightCache cache = SingleFlightCache();
      int cargasReales = 0;

      Future<String> cargar() async {
        cargasReales++;
        await Future<void>.delayed(const Duration(milliseconds: 30));
        return 'config';
      }

      final List<String> resultados = await Future.wait(<Future<String>>[
        cache.obtener<String>('k', cargar),
        cache.obtener<String>('k', cargar),
      ]);

      expect(resultados, <String>['config', 'config']);
      expect(cargasReales, 1, reason: 'la segunda debe sumarse a la primera');
      expect(cache.fusiones, 1);
      expect(cache.cargas, 1);
    });

    test('dentro del TTL se sirve de memoria sin tocar la carga', () async {
      final SingleFlightCache cache = SingleFlightCache(
        ttlPorDefecto: const Duration(minutes: 5),
      );
      int cargasReales = 0;
      Future<int> cargar() async {
        cargasReales++;
        return cargasReales;
      }

      expect(await cache.obtener<int>('k', cargar), 1);
      expect(await cache.obtener<int>('k', cargar), 1);
      expect(await cache.obtener<int>('k', cargar), 1);
      expect(cargasReales, 1);
      expect(cache.aciertos, 2);
    });

    test('al vencer el TTL se vuelve a cargar', () async {
      final SingleFlightCache cache = SingleFlightCache();
      int cargasReales = 0;
      Future<int> cargar() async => ++cargasReales;

      expect(
        await cache.obtener<int>(
          'k',
          cargar,
          ttl: const Duration(milliseconds: 40),
        ),
        1,
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(
        await cache.obtener<int>(
          'k',
          cargar,
          ttl: const Duration(milliseconds: 40),
        ),
        2,
      );
    });

    test('un fallo no se cachea ni bloquea el siguiente intento', () async {
      final SingleFlightCache cache = SingleFlightCache();
      int intentos = 0;

      Future<String> inestable() async {
        intentos++;
        if (intentos == 1) throw StateError('la red se cayó');
        return 'ok';
      }

      await expectLater(
        cache.obtener<String>('k', inestable),
        throwsA(isA<StateError>()),
      );
      expect(await cache.obtener<String>('k', inestable), 'ok');
      expect(intentos, 2);
    });

    test('invalidar fuerza la recarga; fuerza: true la salta', () async {
      final SingleFlightCache cache = SingleFlightCache();
      int cargasReales = 0;
      Future<int> cargar() async => ++cargasReales;

      expect(await cache.obtener<int>('k', cargar), 1);
      cache.invalidar('k');
      expect(await cache.obtener<int>('k', cargar), 2);
      expect(await cache.obtener<int>('k', cargar, fuerza: true), 3);
    });

    test('claves distintas no se pisan', () async {
      final SingleFlightCache cache = SingleFlightCache();
      expect(await cache.obtener<int>('a', () async => 1), 1);
      expect(await cache.obtener<int>('b', () async => 2), 2);
      expect(await cache.obtener<int>('a', () async => 99), 1);
    });

    test('tieneVigente refleja el estado real', () async {
      final SingleFlightCache cache = SingleFlightCache();
      expect(cache.tieneVigente('k'), isFalse);
      await cache.obtener<int>('k', () async => 1);
      expect(cache.tieneVigente('k'), isTrue);
      cache.limpiarMetricas();
      expect(cache.aciertos, 0);
    });
  });
}
