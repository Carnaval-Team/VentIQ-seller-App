import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/utils/recepcion_detalle_costos.dart';

/// El desglose lo manda el servidor en `detalles.items[].costos` (migración 19).
/// Aquí se prueba solo la interpretación: ningún test toca la red.
void main() {
  group('costosAdicionalesDesde', () {
    test('parsea el caso real de la compra 113', () {
      final costos = costosAdicionalesDesde([
        {
          'denominacion': 'Importadora',
          'monto_usd': 5000,
          'monto_unitario': 0.2,
        },
      ]);
      expect(costos, hasLength(1));
      expect(costos.first.concepto, 'Importadora');
      expect(costos.first.monto, 5000);
      expect(costos.first.unitario, 0.2);
    });

    test('sin costos devuelve lista vacía', () {
      expect(costosAdicionalesDesde(null), isEmpty);
      expect(costosAdicionalesDesde([]), isEmpty);
      expect(costosAdicionalesDesde({'x': 1}), isEmpty);
    });

    test('ignora entradas sin concepto y no rompe con basura', () {
      final costos = costosAdicionalesDesde([
        {'monto_usd': 10},
        {'denominacion': '   ', 'monto_usd': 10},
        'no soy un mapa',
        {
          'denominacion': 'Flete',
          'monto_usd': '100.50',
          'monto_unitario': 0.25,
        },
      ]);
      expect(costos, hasLength(1));
      expect(costos.first.concepto, 'Flete');
      expect(costos.first.monto, 100.5);
    });

    test('sin unitario declarado no divide por cero ni inventa', () {
      final costos = costosAdicionalesDesde([
        {'denominacion': 'Aduana', 'monto_usd': 30},
      ]);
      expect(costos.single.unitario, 30);
    });
  });

  group('textoCostosAdicionales', () {
    test('formatea importe con separador de miles y unitario a 2', () {
      final costos = costosAdicionalesDesde([
        {
          'denominacion': 'Importadora',
          'monto_usd': 5000,
          'monto_unitario': 0.2,
        },
      ]);
      expect(
        textoCostosAdicionales(costos),
        'Importadora: 5,000.00 USD (0.20/u)',
      );
    });

    test('varios conceptos se separan con ·', () {
      final costos = costosAdicionalesDesde([
        {'denominacion': 'Flete', 'monto_usd': 100, 'monto_unitario': 0.04},
        {'denominacion': 'Aduana', 'monto_usd': 1234.5, 'monto_unitario': 0.49},
      ]);
      final texto = textoCostosAdicionales(costos);
      expect(
        texto,
        'Flete: 100.00 USD (0.04/u) · Aduana: 1,234.50 USD (0.49/u)',
      );
    });

    test('un concepto en cero no aparece', () {
      final costos = costosAdicionalesDesde([
        {'denominacion': 'Flete', 'monto_usd': 0, 'monto_unitario': 0},
      ]);
      expect(textoCostosAdicionales(costos), isEmpty);
    });

    test('con cantidad el unitario reconstruye el importe del flete', () {
      final costos = costosAdicionalesDesde([
        {
          'denominacion': 'Flete',
          'monto_usd': 5000,
          'monto_unitario': 5000 / 23500,
        },
      ]);
      final texto = textoCostosAdicionales(costos, cantidad: 23500);
      expect(texto, contains('Flete: 5,000.00 USD ('));
      expect(texto, isNot(contains('(0.21/u)')));
      final unitario = texto.split('(').last.split('/u').first;
      expect((23500 * double.parse(unitario)).toStringAsFixed(2), '5000.00');
    });
  });

  test('totalCostosAdicionales suma las líneas', () {
    final costos = costosAdicionalesDesde([
      {'denominacion': 'Flete', 'monto_usd': 100, 'monto_unitario': 1},
      {'denominacion': 'Aduana', 'monto_usd': 25.5, 'monto_unitario': 0.25},
    ]);
    expect(totalCostosAdicionales(costos), 125.5);
    expect(totalCostosAdicionales(const []), 0);
  });

  group('numeroCompraDesde', () {
    test('lee el bloque compra del detalle', () {
      expect(
        numeroCompraDesde({
          'compra': {'numero_compra': 1},
        }),
        1,
      );
    });

    test('acepta el bloque compra ya extraído', () {
      expect(numeroCompraDesde({'numero_compra': '113'}), 113);
    });

    test('sin vínculo devuelve null', () {
      expect(numeroCompraDesde(null), isNull);
      expect(numeroCompraDesde({}), isNull);
      expect(numeroCompraDesde({'compra': {}}), isNull);
      expect(
        numeroCompraDesde({
          'compra': {'numero_compra': 'x'},
        }),
        isNull,
      );
    });
  });
}
