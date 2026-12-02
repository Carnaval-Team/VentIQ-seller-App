// Modelos de la billetera global de puntos en Flow.
//
// El servidor decide saldos y permisos; aquí se prueba que el JSON que llega se
// lea sin inventar y que los estados del reclamo se traduzcan a algo que el
// cliente pueda entender.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inventtia_flow/services/puntos_service.dart';

void main() {
  group('MiBilletera.fromJson', () {
    test('parsea la respuesta de fn_pts_mi_wallet', () {
      final b = MiBilletera.fromJson(const {
        'con_sesion': true,
        'saldo': 12,
        'saldo_usd': 2.4,
        'valor_punto_usd': 0.2,
        'vigencia_dias': 365,
        'activo': true,
        'movimientos': [
          {
            'id': 1,
            'puntos': 12,
            'tipo': 'acumulacion',
            'origen': 'ventiq_venta',
            'vencido': false,
          },
        ],
      });

      expect(b.saldo, 12);
      expect(b.saldoUsd, 2.4);
      expect(b.valorPuntoUsd, 0.2);
      expect(b.vigenciaDias, 365);
      expect(b.movimientos, hasLength(1));
      expect(b.etiquetaPuntos, '12 puntos');
      expect(b.etiquetaValor, '≈ \$2.40 USD');
    });

    test('sin sesión no hay nada que enseñar', () {
      final b = MiBilletera.fromJson(const {
        'con_sesion': false,
        'saldo': 0,
      });
      expect(b.conSesion, isFalse);
      expect(b.hayAlgo, isFalse);
    });

    test('el programa apagado oculta la sección aunque haya saldo', () {
      final b = MiBilletera.fromJson(const {
        'con_sesion': true,
        'activo': false,
        'saldo': 99,
      });
      expect(b.hayAlgo, isFalse);
    });

    test('un saldo de 1 punto va en singular', () {
      expect(
        MiBilletera.fromJson(const {'con_sesion': true, 'saldo': 1})
            .etiquetaPuntos,
        '1 punto',
      );
    });

    test('una respuesta mínima no revienta', () {
      final b = MiBilletera.fromJson(const {});
      expect(b.saldo, 0);
      expect(b.movimientos, isEmpty);
      expect(b.hayAlgo, isFalse);
    });
  });

  group('MovimientoBilletera', () {
    test('una acumulación suma y su origen se traduce', () {
      final m = MovimientoBilletera.fromJson(const {
        'puntos': 3,
        'tipo': 'acumulacion',
        'origen': 'ventiq_venta',
      });
      expect(m.suma, isTrue);
      expect(m.etiquetaPuntos, '+3');
      expect(m.etiquetaOrigen, 'Compra en tienda');
    });

    test('un canje resta y se muestra con su signo', () {
      final m = MovimientoBilletera.fromJson(const {
        'puntos': -5,
        'tipo': 'canje',
        'origen': 'admin',
      });
      expect(m.suma, isFalse);
      expect(m.etiquetaPuntos, '-5');
    });

    test('un vencimiento se rotula como caducado', () {
      final m = MovimientoBilletera.fromJson(const {
        'puntos': -4,
        'tipo': 'vencimiento',
        'origen': 'admin',
      });
      expect(m.etiquetaOrigen, 'Caducados');
    });

    test('una fecha inválida no revienta', () {
      final m = MovimientoBilletera.fromJson(const {'vence_en': 123});
      expect(m.venceEn, isNull);
    });
  });

  group('ResultadoReclamo.mensaje', () {
    test('acreditado dice la cantidad', () {
      const r = ResultadoReclamo(estado: 'acreditado', puntos: 1);
      expect(r.acreditado, isTrue);
      expect(r.mensaje, contains('1 punto'));

      const r2 = ResultadoReclamo(estado: 'acreditado', puntos: 7);
      expect(r2.mensaje, contains('7 puntos'));
    });

    test('pendiente no es un error: explica que llegará al sincronizar', () {
      const r = ResultadoReclamo(estado: 'pendiente');
      expect(r.pendiente, isTrue);
      expect(r.mensaje.toLowerCase(), contains('sincronice'));
    });

    test('un código ya usado se dice tal cual', () {
      const r = ResultadoReclamo(estado: 'ya_reclamado');
      expect(r.mensaje, contains('otra cuenta'));
    });

    test('sin sesión lo pide en vez de fallar en silencio', () {
      const r = ResultadoReclamo(estado: 'sin_sesion');
      expect(r.mensaje.toLowerCase(), contains('sesión'));
    });

    test('un estado desconocido muestra el motivo del servidor', () {
      const r = ResultadoReclamo(estado: 'raro', motivo: 'detalle del servidor');
      expect(r.mensaje, 'detalle del servidor');
    });
  });
  group('unificación de Flow (fase 7)', () {
    test('el cliente ya no llama al schema flow, que PostgREST no expone', () {
      // `.schema('flow')` devuelve PGRST106: por eso el banner nunca pintaba
      // nada. Se llama la fachada pública.
      final servicio =
          File('lib/services/fidelidad_service.dart').readAsStringSync();
      expect(servicio, isNot(contains(".schema('flow')")));
      expect(servicio, contains('fn_flow_mi_fidelidad'));
    });

    test('el SQL conserva la fachada y deja de escribir en el libro viejo', () {
      final sql = File(
        '../sql_updates/puntos_globales/06_migracion_flow.sql',
      ).readAsStringSync();

      expect(sql, contains('function public.fn_flow_mi_fidelidad()'));
      // La acreditación escribe en el libro global...
      expect(sql, contains('insert into pts.pts_movimiento'));
      // ...y ya no inserta en el deprecado.
      expect(sql, isNot(contains('insert into flow.puntos_movimiento')));
      // El saldo de Flow delega: una sola verdad.
      expect(sql, contains('select pts.fn_saldo(p_uuid_usuario)'));
    });
  });
}
