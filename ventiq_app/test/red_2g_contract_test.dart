import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato del plan red-2g: las piezas que sostienen el ahorro.
///
/// Los tests de este archivo **no ejecutan red ni base**. Leen el código y
/// fallan si alguien deshace una decisión sin darse cuenta. Es el mismo patrón
/// que usan los contract tests de SQL del repo.
void main() {
  String leer(String ruta) {
    final File archivo = File(ruta);
    expect(archivo.existsSync(), isTrue, reason: 'falta $ruta');
    return archivo.readAsStringSync();
  }

  group('instrumentación (fase 0)', () {
    test('Supabase arranca con el cliente medido y el clasificador', () {
      final String auth = leer('lib/services/auth_service.dart');
      expect(auth, contains('httpClient: NetHttpClient.instance'));
      expect(auth, contains('NetPolicy.instance.iniciar()'));
    });

    test('toda petición pasa por la telemetría', () {
      final String cliente = leer('lib/services/net_http_client.dart');
      expect(cliente, contains('NetTelemetry.instance'));
      expect(cliente, contains('RegistroRed('));
    });
  });

  group('deadlines y conectividad (fase 1)', () {
    test('la sonda de conectividad tiene plazo por clase de red', () {
      final String conectividad = leer('lib/services/connectivity_service.dart');
      expect(conectividad, contains('NetPolicy.instance.timeoutSonda'));
      expect(conectividad, contains('EvaluadorEnlace'));
      // El corte fijo de 8 s es justo lo que fallaba con la red viva.
      expect(conectividad, isNot(contains('Duration(seconds: 8)')));
    });

    test('el refresco de token se adelanta en red lenta', () {
      final String refresco = leer('lib/services/session_refresh_service.dart');
      expect(refresco, contains('_refreshMarginLenta'));
    });

    test('el websocket de notificaciones se cambia por sondeo en 2G', () {
      final String notificaciones = leer('lib/services/notification_service.dart');
      expect(notificaciones, contains('_aplicarEstrategiaNotificaciones'));
      expect(notificaciones, contains('_intervaloSondeo2g'));
    });
  });

  group('menos viajes (fase 2)', () {
    test('la configuración de tienda se cachea y no se sondea la red antes', () {
      final String config = leer('lib/services/store_config_service.dart');
      expect(config, contains('SingleFlightCache'));
      expect(config, contains('_cacheConfig'));
      // La sonda previa a cada lectura era el segundo viaje por lectura.
      expect(config, isNot(contains('connectivityService.checkConnectivity')));
    });

    test('el turno abierto se cachea solo por fila', () {
      final String turno = leer('lib/services/turno_service.dart');
      expect(turno, contains('_turnoAbiertoRemoto'));
      expect(turno, contains('invalidarCacheTurnoAbierto'));
    });

    test('el Home intenta el bundle y sabe volver a las RPC antiguas', () {
      final String home = leer('lib/services/home_catalog_service.dart');
      // Se comparan las *llamadas* dentro de `productos()`: las definiciones
      // pueden estar en cualquier orden en el archivo.
      final int bundle = home.indexOf('_productosDesdeBundle(');
      final int legado = home.indexOf('_productosLegado(');

      expect(bundle, greaterThan(-1));
      expect(legado, greaterThan(-1));
      expect(
        bundle,
        lessThan(legado),
        reason: 'el camino nuevo va primero; el viejo es el fallback',
      );
      expect(home, contains('get_home_bundle_tpv_v1'));
      expect(home, contains('esRpcNoDisponible'));
    });
  });

  group('imágenes (fase 3)', () {
    test('las listas no descargan fotos por su cuenta', () {
      // Estas cuatro pintan una foto por fila: son las que multiplican bytes.
      for (final String ruta in <String>[
        'lib/widgets/home/producto_tile.dart',
        'lib/widgets/order_product_summary.dart',
        'lib/screens/products_screen.dart',
      ]) {
        expect(
          leer(ruta),
          isNot(contains('Image.network')),
          reason: '$ruta debe pasar por ProductThumb',
        );
      }
    });

    test('la puerta del ahorro es una sola y es síncrona', () {
      final String saver = leer('lib/services/data_saver_service.dart');
      expect(saver, contains('permiteImagenesSync'));
      expect(saver, contains('isLimitDataUsageEnabled'));

      final String thumb = leer('lib/widgets/common/product_thumb.dart');
      expect(thumb, contains('urlMiniatura'));
    });

    test('el aviso de ahorro va después del tutorial, no en paralelo', () {
      final String home = leer('lib/screens/home_shell_screen.dart');
      final int tutorial = home.indexOf('await _quizasTutorial()');
      final int aviso = home.indexOf('await _quizasAvisarAhorroDatos()');

      expect(tutorial, greaterThan(-1));
      expect(aviso, greaterThan(-1));
      expect(
        aviso,
        greaterThan(tutorial),
        reason:
            'lanzarlo con unawaited en paralelo hacía que el tutorial se '
            'montara encima y el diálogo se cerrara solo',
      );
      expect(
        home,
        isNot(contains('unawaited(_quizasAvisarAhorroDatos())')),
      );
    });
  });

  group('escrituras (fase 4)', () {
    test('la venta y el cobro van con plazo', () {
      final String venta = leer('lib/services/venta_v1_cliente.dart');
      expect('conPlazo('.allMatches(venta).length, 2);
      expect(venta, contains('NetPolicy.instance.deadlineEscritura'));
    });

    test('el cobro tiene prioridad sobre el sync de fondo', () {
      final String venta = leer('lib/services/venta_v1_cliente.dart');
      expect(venta, contains('EscriturasEnVuelo.conPrioridad'));

      final String sync = leer('lib/services/auto_sync_service.dart');
      expect(sync, contains('EscriturasEnVuelo.hayEscritura'));
      // El ritmo del sync depende de la red medida.
      expect(sync, contains('NetPolicy.instance.esLenta'));
      expect(sync, contains('_jitterFraccion'));
      // Sigue siendo un temporizador único: no debe volver a `Timer.periodic`
      // para el sync de fondo (el jitter exige reagendar).
      expect(sync, isNot(contains('Timer.periodic(_syncInterval')));
    });
  });
}
