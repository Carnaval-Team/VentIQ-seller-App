// Modelos y contrato del programa de puntos en el superadmin.
//
// El servidor es la autoridad (valores, permisos, cálculo del pasivo). Aquí se
// prueba que el JSON se lea sin inventar y que cada RPC que llama el servicio
// tenga su fachada pública en el SQL: si falta, el fallo aparece en runtime y no
// en CI.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_superadmin/services/puntos_admin_service.dart';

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

  group('PuntosConfig', () {
    test('parsea la fila de pts_config', () {
      final c = PuntosConfig.fromJson(const {
        'activo': true,
        'valor_punto_usd': 0.2,
        'vigencia_dias': 365,
        'max_puntos_por_venta': 5000,
        'reclamo_vigencia_horas': 72,
        'canje_token_segundos': 120,
      });

      expect(c.activo, isTrue);
      expect(c.valorPuntoUsd, 0.2);
      expect(c.vigenciaDias, 365);
      expect(c.toPayload()['valor_punto_usd'], 0.2);
    });

    test('copyWith no pierde el resto de campos', () {
      const base = PuntosConfig(
        activo: true,
        valorPuntoUsd: 0.2,
        vigenciaDias: 365,
        maxPuntosPorVenta: 5000,
        reclamoVigenciaHoras: 72,
        canjeTokenSegundos: 120,
      );
      final nuevo = base.copyWith(valorPuntoUsd: 0.5);
      expect(nuevo.valorPuntoUsd, 0.5);
      expect(nuevo.vigenciaDias, 365);
      expect(nuevo.activo, isTrue);
    });
  });

  group('Trazabilidad', () {
    test('parsea totales, tiendas y orígenes', () {
      final t = Trazabilidad.fromJson(const {
        'ok': true,
        'totales': {
          'emitidos': 80,
          'canjeados': 20,
          'vencidos': 0,
          'ajustes': 0,
          'saldo_vivo': 60,
          'valor_usd_vivo': 12,
          'valor_punto_usd': 0.2,
          'activo': true,
        },
        'por_tienda': [
          {
            'id_tienda': 4,
            'tienda': 'NewStore',
            'emitidos': 50,
            'canjeados': 20,
            'saldo': 30,
          },
        ],
        'por_origen': [
          {'origen': 'flow_reserva', 'puntos': 50},
          {'origen': 'ventiq_venta', 'puntos': 30},
        ],
      });

      expect(t.ok, isTrue);
      expect(t.emitidos, 80);
      expect(t.saldoVivo, 60);
      expect(t.valorUsdVivo, 12);
      expect(t.porTienda.single.tienda, 'NewStore');
      expect(t.porTienda.single.idTienda, 4);
      expect(t.porOrigen.first.etiqueta, 'Flow (reservas)');
    });

    test('sin permiso conserva el motivo y no inventa cifras', () {
      final t = Trazabilidad.fromJson(const {
        'ok': false,
        'motivo': 'solo_superadmin',
      });
      expect(t.ok, isFalse);
      expect(t.emitidos, 0);
      expect(t.porTienda, isEmpty);
    });

    test('una respuesta vacía no revienta', () {
      final t = Trazabilidad.fromJson(const {});
      expect(t.ok, isFalse);
      expect(t.porOrigen, isEmpty);
    });
  });

  group('ResultadoPuntos.mensaje', () {
    test('traduce los motivos del servidor', () {
      expect(
        const ResultadoPuntos(ok: false, motivo: 'solo_superadmin').mensaje,
        contains('superadmin'),
      );
      expect(
        const ResultadoPuntos(ok: false, motivo: 'valores_fuera_de_rango')
            .mensaje,
        contains('rango'),
      );
    });
  });

  group('contrato con el SQL', () {
    test('cada RPC del servicio tiene su fachada en public', () {
      final servicio = leer('ventiq_superadmin/lib/services/puntos_admin_service.dart');
      final llamadas = RegExp(r"_supabase\.rpc\(\s*'([a-z0-9_]+)'")
          .allMatches(servicio)
          .map((m) => m.group(1)!)
          .toSet();

      expect(llamadas, isNotEmpty);
      expect(llamadas, contains('fn_pts_trazabilidad'));

      // Las fachadas viven repartidas en varios archivos: se leen todos.
      final borradores = Directory('${raiz.path}/sql_updates/puntos_globales')
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.sql'))
          .map((f) => f.readAsStringSync())
          .join('\n');

      for (final fn in llamadas) {
        expect(borradores, contains('function public.$fn('),
            reason: 'falta la fachada public.$fn');
      }
    });

    test('la trazabilidad solo la puede pedir el superadmin', () {
      final sql = leer(
        'sql_updates/puntos_globales/11_trazabilidad_superadmin.sql',
      );
      expect(sql, contains('fn_is_superadmin_full_access'));
      expect(sql, contains("'solo_superadmin'"));
    });
  });
}
