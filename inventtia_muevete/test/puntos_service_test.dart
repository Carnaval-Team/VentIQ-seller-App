// Modelos de la billetera global de puntos en Muevete.
//
// Misma API que en Flow (`public.fn_pts_*`): lo que se prueba aquí es que el
// saldo y los estados del reclamo se lean sin inventar cifras.
import 'package:flutter_test/flutter_test.dart';
import 'package:inventtia_muevete/services/puntos_service.dart';

void main() {
  group('MiBilletera.fromJson', () {
    test('parsea la respuesta de fn_pts_mi_wallet', () {
      final b = MiBilletera.fromJson(const {
        'con_sesion': true,
        'saldo': 40,
        'saldo_usd': 8.0,
        'valor_punto_usd': 0.2,
        'vigencia_dias': 365,
        'activo': true,
        'movimientos': [
          {'puntos': 40, 'tipo': 'acumulacion', 'origen': 'muevete_viaje'},
        ],
      });

      expect(b.saldo, 40);
      expect(b.saldoUsd, 8.0);
      expect(b.etiquetaPuntos, '40 puntos');
      expect(b.etiquetaValor, '≈ \$8.00 USD');
      expect(b.movimientos.single.etiquetaOrigen, 'Viaje');
    });

    test('sin sesión no hay nada que enseñar', () {
      expect(
        MiBilletera.fromJson(const {'con_sesion': false}).hayAlgo,
        isFalse,
      );
    });

    test('el programa apagado oculta la tarjeta aunque haya saldo', () {
      expect(
        MiBilletera.fromJson(const {
          'con_sesion': true,
          'activo': false,
          'saldo': 10,
        }).hayAlgo,
        isFalse,
      );
    });

    test('una respuesta mínima no revienta', () {
      final b = MiBilletera.fromJson(const {});
      expect(b.saldo, 0);
      expect(b.movimientos, isEmpty);
    });
  });

  group('MovimientoBilletera', () {
    test('acumulación y canje llevan signo explícito', () {
      expect(
        MovimientoBilletera.fromJson(const {'puntos': 3}).etiquetaPuntos,
        '+3',
      );
      expect(
        MovimientoBilletera.fromJson(const {'puntos': -3}).etiquetaPuntos,
        '-3',
      );
    });

    test('un vencimiento se rotula como caducado', () {
      expect(
        MovimientoBilletera.fromJson(const {
          'tipo': 'vencimiento',
          'origen': 'admin',
        }).etiquetaOrigen,
        'Caducados',
      );
    });
  });

  group('ResultadoReclamo.mensaje', () {
    test('acreditado dice la cantidad', () {
      expect(
        const ResultadoReclamo(estado: 'acreditado', puntos: 5).mensaje,
        contains('5 puntos'),
      );
    });

    test('pendiente explica que llegará al sincronizar', () {
      expect(
        const ResultadoReclamo(estado: 'pendiente')
            .mensaje
            .toLowerCase(),
        contains('sincronice'),
      );
    });

    test('ya reclamado lo dice sin rodeos', () {
      expect(
        const ResultadoReclamo(estado: 'ya_reclamado').mensaje,
        contains('otra cuenta'),
      );
    });

    test('un estado desconocido muestra el motivo del servidor', () {
      expect(
        const ResultadoReclamo(estado: 'raro', motivo: 'detalle').mensaje,
        'detalle',
      );
    });
  });
}
