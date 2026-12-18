import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/models/fondo_inversion.dart';
import 'package:ventiq_admin_app/models/pendientes.dart';
import 'package:ventiq_admin_app/screens/fondo_inversion/resumen_calculos.dart';

/// Payload real de `fn_fdi_reporte_caja` recortado a dos monedas.
void main() {
  group('disponibleFondo', () {
    test('no suma monedas distintas: devuelve una cifra por moneda', () {
      final caja = <String, dynamic>{
        'ventana_dias': 30,
        'totales_por_moneda': [
          {
            'moneda': 'usd',
            'saldo': 500,
            'reservado': 12.5,
            'disponible': 487.5,
            'ejecutado_periodo': 300,
          },
          {
            'moneda': 'CUP',
            'saldo': 10000,
            'reservado': 0,
            'disponible': 10000,
            'ejecutado_periodo': 4000,
          },
        ],
        'claves': [
          {'moneda': 'USD', 'disponible': 487.5, 'reservado': 12.5},
          {'moneda': 'CUP', 'disponible': 10000, 'reservado': 0},
        ],
      };

      final disponible = disponibleFondo(caja);

      expect(disponible.length, 2);
      expect(disponible[0].moneda, 'USD');
      expect(disponible[0].valor, 487.5);
      expect(disponible[1].moneda, 'CUP');
      expect(disponible[1].valor, 10000);
      // La suma cruzada sería 10487.5: el contrato prohíbe ese número.
      expect(disponible.map((c) => c.valor).fold<double>(0, (a, b) => a + b),
          10487.5,
          reason: 'la suma existe pero nadie debe usarla como total');
    });

    test('sin totales agrega claves reales, no inventa', () {
      final caja = {
        'claves': [
          {'moneda': 'USD', 'disponible': 100, 'reservado': 0},
          {'moneda': 'USD', 'disponible': 23.5, 'reservado': 0},
        ],
      };

      final disponible = disponibleFondo(caja);

      expect(disponible.length, 1);
      expect(disponible.first.moneda, 'USD');
      expect(disponible.first.valor, 123.5);
    });

    test('caja nula o vacía da lista vacía (la UI pinta «—»)', () {
      expect(disponibleFondo(null), isEmpty);
      expect(disponibleFondo(const {}), isEmpty);
      expect(reservadoFondo(null), isEmpty);
    });

    test('cuentasFondo cuenta id_cuenta distintos, no filas medio×moneda', () {
      final caja = {
        'claves': [
          {'id_cuenta': 32, 'moneda': 'USD', 'n_movimientos_periodo': 2},
          {'id_cuenta': 32, 'moneda': 'CUP', 'n_movimientos_periodo': 3},
          {'id_cuenta': 33, 'moneda': 'CUP', 'n_movimientos_periodo': 1},
        ],
      };

      // Dos cuentas reales aunque haya tres claves.
      expect(cuentasFondo(caja), 2);
      expect(movimientosPeriodo(caja), 6);
      expect(cuentasFondo(null), 0);
    });
  });

  group('panel de pendientes', () {
    PendientesPanel panel() => PendientesPanel.fromJson({
      'id_tienda': 44,
      'orden': 'antiguedad',
      'compras': [
        {
          'id_compra': 1,
          'numero_compra': 1042,
          'proveedor': 'Proveedor A',
          'moneda': 'USD',
          'dias_antiguedad': 20,
          'dias_sin_movimiento': 18,
          'pedido': 100,
          'recibido': 40,
          'monto_total': 1000,
          'monto_pendiente': 600,
        },
        {
          'id_compra': 2,
          'numero_compra': 1043,
          'proveedor': 'Proveedor B',
          'moneda': 'USD',
          'dias_antiguedad': 5,
          'dias_sin_movimiento': 3,
          'pedido': 10,
          'recibido': 0,
          'monto_total': 200,
          'monto_pendiente': 200,
        },
      ],
      'totales_por_moneda': [
        {
          'moneda': 'USD',
          'compras': 2,
          'monto_total': 1200,
          'monto_pendiente': 800,
        },
      ],
    });

    test('pendientePorMoneda conserva la moneda del servidor', () {
      final pendientes = pendientePorMoneda(panel());

      expect(pendientes.length, 1);
      expect(pendientes.first.moneda, 'USD');
      expect(pendientes.first.valor, 800);
    });

    test('pendientesMasAntiguos ordena por días sin movimiento', () {
      final filas = pendientesMasAntiguos(panel(), n: 5);

      expect(filas.map((c) => c.numeroCompra).toList(), [1042, 1043]);
      expect(filas.first.diasSinMovimiento, 18);
    });

    test('panel nulo o vacío devuelve listas vacías', () {
      expect(pendientePorMoneda(null), isEmpty);
      expect(pendientesMasAntiguos(null), isEmpty);
      expect(pendientesMasAntiguos(const PendientesPanel(idTienda: 1)), isEmpty);
    });
  });

  group('facturas', () {
    FacturasVista vista() => FacturasVista.fromJson({
      'id_tienda': 44,
      'facturas': [
        {
          'id_compra': 1,
          'numero_compra': 1,
          'estado_recepcion': 'sin recibir',
        },
        {
          'id_compra': 2,
          'numero_compra': 2,
          'estado_recepcion': 'parcial',
        },
        {
          'id_compra': 3,
          'numero_compra': 3,
          'estado_recepcion': 'completa',
        },
      ],
      'totales_por_moneda': [],
    });

    test('conteoFacturas separa sin recibir, parciales y completas', () {
      final conteo = conteoFacturas(vista());

      expect(conteo.total, 3);
      expect(conteo.sinRecibir, 1);
      expect(conteo.parciales, 1);
      expect(conteo.completas, 1);
      expect(conteo.vacio, isFalse);
    });

    test('vista nula no finge un cero medido: queda vacía', () {
      final conteo = conteoFacturas(null);

      expect(conteo.total, 0);
      expect(conteo.vacio, isTrue);
    });
  });

  group('gananciaPeriodo', () {
    test('agrega ganancia retirada por moneda, no un total CUP cruzado', () {
      final liquidaciones = [
        FdiLiquidacion.fromJson({
          'id': 1,
          'ganancia_reporte': 99999, // no se usa si hay detalle
          'detalle': [
            {
              'moneda': 'USD',
              'monto_ganancia_retirada': 120.5,
            },
            {
              'moneda': 'CUP',
              'monto_ganancia_retirada': 5000,
            },
            {
              'moneda': 'usd',
              'monto_ganancia_retirada': 30,
            },
          ],
        }),
        FdiLiquidacion.fromJson({
          'id': 2,
          'ganancia_reporte': 200,
          'detalle': [
            {'moneda': 'CUP', 'monto_ganancia_retirada': 800},
          ],
        }),
      ];

      final ganancia = gananciaPeriodo(liquidaciones);

      expect(ganancia.liquidaciones, 2);
      expect(ganancia.vacio, isFalse);
      expect(ganancia.porMoneda.map((c) => c.moneda).toList(), ['CUP', 'USD']);
      expect(ganancia.porMoneda[0].valor, closeTo(5800, 0.001));
      expect(ganancia.porMoneda[1].valor, closeTo(150.5, 0.001));
    });

    test('sin detalle usa ganancia_reporte como CUP legado', () {
      final ganancia = gananciaPeriodo([
        FdiLiquidacion.fromJson({
          'id': 1,
          'ganancia_reporte': 3214.30,
        }),
      ]);

      expect(ganancia.porMoneda.single.moneda, 'CUP');
      expect(ganancia.porMoneda.single.valor, closeTo(3214.30, 0.001));
    });

    test('sin liquidaciones queda vacío, no 0.00', () {
      final ganancia = gananciaPeriodo(const []);

      expect(ganancia.vacio, isTrue);
      expect(ganancia.liquidaciones, 0);
      expect(ganancia.porMoneda, isEmpty);
    });
  });

  group('estadosCompras', () {
    test('etiqueta capitalizada y cifras del payload', () {
      final estados = estadosCompras({
        'por_estado': [
          {
            'estado': 'completada',
            'moneda': 'usd',
            'compras': 2,
            'facturado': 57000,
            'pagado': 47000,
          },
        ],
      });

      expect(estados.length, 1);
      expect(estados.first.etiqueta, 'Completada');
      expect(estados.first.moneda, 'USD');
      expect(estados.first.facturado, 57000);
      expect(estados.first.pagado, 47000);
    });

    test('payload ausente no revienta', () {
      expect(estadosCompras(null), isEmpty);
      expect(estadosCompras(const {}), isEmpty);
    });
  });

  group('monedaNormalizada', () {
    test('vacía se lee como sin dato', () {
      expect(monedaNormalizada(null), kSinDato);
      expect(monedaNormalizada('  '), kSinDato);
      expect(monedaNormalizada('usd'), 'USD');
    });
  });

  group('porcionesFondo', () {
    test('etiqueta incluye inversor y filtra por moneda', () {
      final caja = {
        'claves': [
          {
            'inversor': 'Yoelvis',
            'cuenta': 'Principal',
            'medio_pago': 'Efectivo',
            'moneda': 'CUP',
            'saldo': 11220,
          },
          {
            'inversor': 'Cesar',
            'cuenta': 'Principal',
            'medio_pago': 'Efectivo',
            'moneda': 'CUP',
            'saldo': 5610,
          },
          {
            'inversor': 'Yoelvis',
            'cuenta': 'Principal',
            'medio_pago': 'Efectivo',
            'moneda': 'USD',
            'saldo': 8803.52,
          },
        ],
      };

      final cup = porcionesFondo(caja, moneda: 'CUP');
      expect(cup.length, 2);
      expect(cup.first.etiqueta, contains('Yoelvis'));
      expect(cup.first.etiqueta, contains('Principal'));
      expect(cup.first.moneda, 'CUP');
      expect(cup.map((p) => p.etiqueta).toList(), isNot(contains(contains('USD'))));

      final usd = porcionesFondo(caja, moneda: 'USD');
      expect(usd.length, 1);
      expect(usd.single.etiqueta, startsWith('Yoelvis'));
      expect(usd.single.valor, 8803.52);
    });
  });
}
