import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/utils/operation_payment_currency.dart';

Map<String, dynamic> pago({
  required String medio,
  required num monto,
  int tipo = 1,
  String? moneda,
  num? equivalente,
  num? tasa,
}) => {
  'monto': monto,
  'tipo_pago': tipo,
  'moneda': moneda,
  'monto_cup_equivalente': equivalente,
  'tasa_usd': tasa,
  'app_nom_medio_pago': {'denominacion': medio},
};

void main() {
  test('pago USD muestra nativo, equivalente y tasa', () {
    final p = pago(
      medio: 'Efectivo',
      monto: 10,
      moneda: 'usd',
      equivalente: 3600,
      tasa: 360,
    );
    expect(monedaDePago(p['moneda']), 'USD');
    expect(formatMontoPago(p), 'USD 10.00 (≈ CUP 3600.00)');
    expect(tasaCupPago(p), 360);
  });

  test('pago histórico sin moneda ni equivalente es CUP', () {
    final p = pago(medio: 'Efectivo', monto: 500);
    expect(formatMontoPago(p), 'CUP 500.00');
    expect(equivalenteCupPago(p), 500);
    expect(tasaCupPago(p), isNull);
  });

  test('moneda sin tasa_usd deduce la tasa del equivalente', () {
    final p = pago(medio: 'Zelle', monto: 20, tipo: 2, moneda: 'EUR',
        equivalente: 8000);
    expect(tasaCupPago(p), 400);
  });

  test('pago v1 con tipo_pago NULL toma el tipo del medio y usa tasa_cambio',
      () {
    // Forma real de newa (op 209): tipo_pago NULL, medio en efectivo.
    final p = {
      'monto': 5,
      'tipo_pago': null,
      'moneda': 'USD',
      'tasa_usd': null,
      'tasa_cambio': 950,
      'monto_cup_equivalente': 4750,
      'app_nom_medio_pago': {
        'denominacion': 'Pago oferta(Efectivo)',
        'es_efectivo': true,
      },
    };
    expect(tipoDePago(p), 'Efectivo');
    expect(tasaCupPago(p), 950);
    expect(formatMontoPago(p), 'USD 5.00 (≈ CUP 4750.00)');
  });

  group('totales por moneda de la operación', () {
    test('usa totales_moneda del servidor (op 209 de newa)', () {
      final op = {
        'total': 0,
        'detalles': {
          'detalles_especificos': {
            'totales_moneda': [
              {'moneda': 'CUP', 'total': 7125, 'equivalente_cup': 7125},
              {'moneda': 'USD', 'total': 5, 'equivalente_cup': 4750},
            ],
          },
          'items': [],
        },
      };
      final totales = totalesPorMonedaOperacion(op)!;
      expect(formatTotalesMoneda(totales), 'CUP 7125.00 · USD 5.00');
      expect(equivalenteCupTotales(totales), 11875);
    });

    test('sin servidor agrupa líneas v1 por moneda con su importe nativo', () {
      final op = {
        'detalles': {
          'detalles_especificos': {'total': null},
          'items': [
            {
              'cantidad': 5,
              'precio_unitario': null,
              'importe': 4750,
              'moneda_venta': 'USD',
              'importe_neto_nativo': 5,
            },
            {
              'cantidad': 3,
              'precio_unitario': 2375,
              'importe': 7125,
              'moneda_venta': 'CUP',
              'importe_neto_nativo': 7125,
            },
          ],
        },
      };
      final totales = totalesPorMonedaOperacion(op)!;
      expect(totales.map((t) => t.texto).toList(), ['CUP 7125.00', 'USD 5.00']);
      final usd = (op['detalles'] as Map)['items'][0] as Map<String, dynamic>;
      expect(precioNativoLinea(usd), 1);
    });

    test('venta anterior solo en CUP conserva el total de siempre', () {
      final op = {
        'total': 500,
        'detalles': {
          'detalles_especificos': {'total': 500, 'totales_moneda': null},
          'items': [
            {'cantidad': 1, 'precio_unitario': 500, 'importe': 500},
          ],
        },
      };
      expect(totalesPorMonedaOperacion(op), isNull);
    });

    test('totales_moneda en texto legible, una línea por moneda', () {
      final totales = totalesMonedaDesdeJson([
        {'moneda': 'CUP', 'total': 7125, 'equivalente_cup': 7125},
        {'moneda': 'USD', 'total': 5, 'equivalente_cup': 4750},
      ])!;
      expect(totales.map((t) => t.textoConEquivalente).join('\n'),
          'CUP 7125.00\nUSD 5.00 (≈ CUP 4750.00)');
      expect(totalesMonedaDesdeJson(null), isNull);
      expect(totalesMonedaDesdeJson([]), isNull);
    });

    test('solo CUP v1 no muestra equivalente', () {
      final totales = [const TotalMoneda('CUP', 100, 100)];
      expect(equivalenteCupTotales(totales), isNull);
    });
  });

  test('resumen separa el mismo medio por moneda y no mezcla nativos', () {
    final pagos = [
      pago(medio: 'Efectivo', monto: 1000, moneda: 'CUP', equivalente: 1000),
      pago(medio: 'Efectivo', monto: 5, moneda: 'USD', equivalente: 1800),
      pago(medio: 'Efectivo', monto: 5, moneda: 'USD', equivalente: 1800),
      pago(medio: 'Transferencia', monto: 200, tipo: 2, moneda: 'CUP'),
    ];
    final resumen = resumirPagosPorMedioYMoneda(pagos);

    expect(resumen.map((r) => r.etiqueta).toList(), [
      'Efectivo · CUP',
      'Efectivo · USD',
      'Transferencia · CUP',
    ]);
    expect(resumen[1].montoNativo, 10);
    expect(resumen[1].importe, 'USD 10.00 (≈ CUP 3600.00)');
    expect(resumen[2].tipo, 'Digital');
    expect(totalEquivalenteCup(pagos), 4800);
  });
}
