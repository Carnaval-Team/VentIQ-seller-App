// Contrato entre el TPV y el servidor de puntos.
//
// No ejecuta PostgreSQL ni monta widgets: inspecciona archivos. Sirve para que
// un cambio futuro no rompa en runtime cosas que CI sí puede ver — por ejemplo,
// que la calculadora local deje de mirar el mínimo de unidades que aplica el
// servidor, o que se llame una RPC sin su fachada pública.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory raiz;

  String leer(String relativo) =>
      File('${raiz.path}/$relativo').readAsStringSync();

  setUpAll(() {
    var dir = Directory.current;
    while (!Directory('${dir.path}/sql_updates/puntos_globales').existsSync()) {
      final padre = dir.parent;
      if (padre.path == dir.path) break;
      dir = padre;
    }
    raiz = dir;
  });

  group('la calculadora local replica al servidor', () {
    late String sql;
    late String dart;

    setUp(() {
      sql = leer('sql_updates/puntos_globales/02_rpc_wallet_reclamo.sql');
      dart = leer('ventiq_app/lib/utils/puntos_calculadora.dart');
    });

    test('ambos aplican el mínimo de unidades', () {
      expect(sql, contains('minimo_unidades'));
      expect(dart, contains('minimoUnidades'));
    });

    test('ambos truncan hacia abajo en las reglas proporcionales', () {
      expect(sql, contains('floor(coalesce(v_linea.cantidad'));
      expect(dart, contains('.floor()'));
    });

    test('ambos prefieren la regla de la presentación', () {
      // El SQL ordena por "es de presentación" descendente.
      expect(sql, contains('order by (r.id_presentacion is not null) desc'));
      // Y el Dart devuelve la de presentación antes que la del producto.
      expect(dart, contains('r.idPresentacion == idPresentacion'));
    });

    test('ambos respetan el tope por venta', () {
      expect(sql, contains('max_puntos_por_venta'));
      expect(dart, contains('topePorVenta'));
    });

    test('el Dart documenta el épsilon de coma flotante', () {
      // Sin esta nota, alguien "limpiará" el +1e-9 y 10×0.7 dará 6 puntos.
      expect(dart, contains('_epsilon'));
      expect(dart, contains('1e-9'));
    });
  });

  group('RPC del TPV', () {
    test('lo que llama el servicio está publicado en public', () {
      final servicio = leer('ventiq_app/lib/services/puntos_local_service.dart');
      final llamadas = RegExp(r"_supabase\.rpc\(\s*'([a-z0-9_]+)'")
          .allMatches(servicio)
          .map((m) => m.group(1)!)
          .toSet();

      expect(llamadas, isNotEmpty);
      expect(llamadas, contains('fn_pts_registrar_reclamo'));
      expect(llamadas, contains('fn_pts_reglas_tienda'));

      final tpv = leer('sql_updates/puntos_globales/09_rpc_tpv.sql');
      final api = leer('sql_updates/puntos_globales/08_public_api.sql');
      // El canje y el catálogo viven en sus propios archivos.
      final canje = leer('sql_updates/puntos_globales/04_rpc_canje.sql');
      final catalogo = leer('sql_updates/puntos_globales/10_catalogo_canje.sql');
      final juntos = '$tpv\n$api\n$canje\n$catalogo';

      for (final fn in llamadas) {
        expect(juntos, contains('function public.$fn('),
            reason: 'falta la fachada public.$fn');
      }
    });

    test('la lectura del TPV no exige ser administrador de la tienda', () {
      final tpv = leer('sql_updates/puntos_globales/09_rpc_tpv.sql');
      // El vendedor tiene acceso a la tienda, no permiso de administrarla.
      expect(tpv, contains('check_user_has_access_to_tienda'));
      // El comentario de cabecera puede nombrarla; lo que no puede haber es una
      // LLAMADA al permiso de administración, que dejaría al vendedor sin datos.
      expect(tpv, isNot(contains('perform pts._puede_administrar_tienda')));
      expect(tpv, isNot(contains('pts._puede_administrar_tienda(p_id_tienda)')));
    });
  });

  group('código de reclamo', () {
    test('el QR lleva el prefijo PTS1 y ninguna cantidad de puntos', () {
      final sheet = leer('ventiq_app/lib/widgets/puntos_reclamo_sheet.dart');
      expect(sheet, contains('QrImageView'));
      // El payload se construye en el servicio, no en el widget.
      final servicio = leer('ventiq_app/lib/services/puntos_local_service.dart');
      expect(servicio, contains(r"'PTS1:$token'"));
      // El servidor tiene que entender ese prefijo.
      final sql = leer('sql_updates/puntos_globales/02_rpc_wallet_reclamo.sql');
      expect(sql, contains("'^PTS1:'"));
    });

    test('el sincronizador registra el reclamo cuando la venta sube', () {
      final sync = leer('ventiq_app/lib/services/auto_sync_service.dart');
      expect(sync, contains('registrarPendiente'));
      expect(sync, contains("orderData['client_uuid']"));
      // Debe ir después de conocer el id de operación.
      final posId = sync.indexOf("orderData['_operation_id'] = operationId");
      final posRegistro = sync.indexOf('registrarPendiente(');
      expect(posId, greaterThan(0));
      expect(posRegistro, greaterThan(posId));
    });
  });

  group('regresiones del TPV', () {
    test('el camino de puntos no usa la tabla de líneas vacía', () {
      // `app_dat_control_productos` está vacía en la base y NO es donde se
      // guardan las líneas de venta (esas van a `app_dat_extraccion_productos`;
      // `apertura_screen` sí la usa para el conteo de apertura, y eso es otro
      // uso legítimo). Confundirlas haría que ninguna venta otorgara puntos, y
      // "0 puntos" es un valor válido: el bug pasaría inadvertido.
      for (final relativo in [
        'ventiq_app/lib/services/puntos_local_service.dart',
        'ventiq_app/lib/utils/puntos_calculadora.dart',
        'ventiq_app/lib/services/order_service.dart',
      ]) {
        expect(leer(relativo), isNot(contains('app_dat_control_productos')),
            reason: '$relativo referencia la tabla de líneas equivocada');
      }
    });

    test('la venta no puede fallar por puntos', () {
      final order = leer('ventiq_app/lib/services/order_service.dart');
      // El bloque de puntos va dentro de un try/catch propio.
      expect(order, contains('No se pudieron emitir los puntos'));

      final servicio = leer('ventiq_app/lib/services/puntos_local_service.dart');
      // Y el servicio se traga los fallos de red.
      expect(servicio, contains('debugPrint'));
      expect(servicio, contains('catch (e)'));
    });
  });
}
