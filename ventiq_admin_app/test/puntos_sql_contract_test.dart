// Contrato entre el cliente de admin y el SQL del programa de puntos.
//
// Estos tests NO ejecutan PostgreSQL: inspeccionan los archivos de migración y
// el servicio Dart. Sirven para que un cambio futuro no rompa la pareja
// silenciosamente (por ejemplo, añadir una llamada `_rpc('fn_pts_x')` y olvidar
// su fachada en `08_public_api.sql`, que fallaría en runtime y no en CI).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory raiz;

  String leer(String relativo) =>
      File('${raiz.path}/$relativo').readAsStringSync();

  String sql(String archivo) =>
      leer('sql_updates/puntos_globales/$archivo');

  setUpAll(() {
    var dir = Directory.current;
    while (!Directory('${dir.path}/sql_updates/puntos_globales').existsSync()) {
      final padre = dir.parent;
      if (padre.path == dir.path) break;
      dir = padre;
    }
    raiz = dir;
  });

  group('núcleo', () {
    test('crea el schema y las siete tablas', () {
      final t = sql('01_nucleo.sql');
      expect(t, contains('create schema if not exists pts'));
      for (final tabla in [
        'pts_config',
        'pts_regla',
        'pts_precio',
        'pts_movimiento',
        'pts_reclamo',
        'pts_canje',
        'pts_entidad_config',
      ]) {
        expect(t, contains('create table if not exists pts.$tabla'),
            reason: 'falta $tabla');
      }
    });

    test('el saldo no se guarda en una columna', () {
      final t = sql('01_nucleo.sql');
      // Debe existir la función que deriva el saldo...
      expect(t, contains('function pts.fn_saldo'));
      // ...y ninguna columna `saldo` en el libro.
      final libro = t.substring(t.indexOf('create table if not exists pts.pts_movimiento'));
      final bloque = libro.substring(0, libro.indexOf('create unique index'));
      expect(bloque, isNot(contains('saldo')));
    });

    test('hay idempotencia por venta y por clave', () {
      final t = sql('01_nucleo.sql');
      expect(t, contains('pts_movimiento_idem_uidx'));
      expect(t, contains('pts_movimiento_origen_uidx'));
      expect(t, contains('pts_reclamo_operacion_uidx'));
    });
  });

  group('resolutor de puntos', () {
    test('lee las líneas de app_dat_extraccion_productos', () {
      final t = sql('02_rpc_wallet_reclamo.sql');
      expect(t, contains('app_dat_extraccion_productos'));
    });

    test('no vuelve a leer app_dat_control_productos', () {
      // Esa tabla está vacía en la base: usarla haría que ninguna venta
      // otorgara puntos, y el bug sería invisible (0 puntos es un valor válido).
      for (final archivo in [
        '01_nucleo.sql',
        '02_rpc_wallet_reclamo.sql',
        '03_rpc_config_admin.sql',
      ]) {
        expect(sql(archivo), isNot(contains('app_dat_control_productos')),
            reason: '$archivo referencia la tabla vacía');
      }
    });

    test('el QR no lleva puntos: el valor lo calcula el servidor', () {
      final t = sql('02_rpc_wallet_reclamo.sql');
      // `fn_reclamar` solo acepta el código, no una cantidad.
      expect(t, contains('function pts.fn_reclamar(p_codigo text)'));
      expect(t, isNot(contains('fn_reclamar(p_codigo text, p_puntos')));
    });

    test('una venta acredita una sola vez', () {
      final t = sql('02_rpc_wallet_reclamo.sql');
      expect(t, contains("'venta:' || v_rec.id_operacion"));
      expect(t, contains('on conflict (idempotency_key) do nothing'));
    });
  });

  group('API pública', () {
    test('cada RPC que llama el servicio tiene su fachada en public', () {
      final servicio = leer('ventiq_admin_app/lib/services/puntos_admin_service.dart');
      final llamadas = RegExp(r"_rpc\(\s*'([a-z0-9_]+)'")
          .allMatches(servicio)
          .map((m) => m.group(1)!)
          .toSet();

      expect(llamadas, isNotEmpty,
          reason: 'el regex no encontró llamadas: revisa el formato de _rpc');

      final fachadas = sql('08_public_api.sql');
      for (final fn in llamadas) {
        expect(fachadas, contains('function public.$fn('),
            reason: 'falta la fachada public.$fn en 08_public_api.sql');
      }
    });

    test('las fachadas no quedan abiertas a anon', () {
      final t = sql('08_public_api.sql');
      expect(t, contains('revoke all on function'));
      expect(t, contains('from public, anon'));
      expect(t, contains('to authenticated, service_role'));
    });
  });

  group('permisos', () {
    test('la administración de tienda valida dueño/gerente o superadmin', () {
      final t = sql('03_rpc_config_admin.sql');
      expect(t, contains('function pts._puede_administrar_tienda'));
      expect(t, contains('app_dat_dueno'));
      expect(t, contains('app_dat_gerente'));
      expect(t, contains('fn_is_superadmin_full_access'));
    });

    test('configuración y ajustes son solo del superadmin', () {
      final t = sql('03_rpc_config_admin.sql');
      expect(t, contains("'solo_superadmin'"));
      // El ajuste manual de puntos no puede dejar saldo negativo.
      expect(t, contains("'saldo_insuficiente'"));
    });

    test('el libro es de solo lectura para authenticated', () {
      final t = sql('01_nucleo.sql');
      expect(t, contains('revoke all on all tables in schema pts from anon'));
      expect(t, contains('grant select on pts.pts_config'));
      expect(t, isNot(contains('grant insert on pts.pts_movimiento')));
      expect(t, isNot(contains('grant update on pts.pts_movimiento')));
    });
  });

  group('caducidad', () {
    test('el vencimiento copia el valor congelado del lote', () {
      final t = sql('05_vencimientos_cron.sql');
      expect(t, contains('valor_punto_usd'));
      // Si se dejara nulo, el pasivo en USD no restaría el valor vencido.
      expect(t, contains('v_lote.valor_punto_usd'));
    });

    test('el asiento es idempotente y el cron queda programado', () {
      final t = sql('05_vencimientos_cron.sql');
      expect(t, contains("'venc:' || v_lote.id"));
      expect(t, contains("pts_vencimientos"));
      expect(t, contains('0 3 * * *'));
    });
  });

  group('documentación', () {
    test('el plan y la guía de aplicación existen', () {
      expect(
        File('${raiz.path}/docs/planes/puntos-globales/PLAN.md').existsSync(),
        isTrue,
      );
      expect(
        File('${raiz.path}/docs/planes/puntos-globales/APLICAR.md').existsSync(),
        isTrue,
      );
    });
  });
}
