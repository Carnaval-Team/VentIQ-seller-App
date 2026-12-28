// Costo aterrizado de una recepción en las pantallas del admin.
//
// Caso medido en newa: compra 129, gasolina 23.500 × 2,00 (47.000) con ajuste
// de 2.540 y flete de 3.000 → costo_real 2,2357 y total 52.540. La recepción
// debe mostrar 52.540, no 47.000. Caso actual (compra 134 / recepción 62):
// 23.500 × 1,70 = 39.950 de factura + 5.000 de importadora → 44.950.
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/utils/costo_recepcion.dart';

Map<String, dynamic> linea({
  double cantidad = 23500,
  double precio = 2.00,
  double? costoReal,
}) => {
  'cantidad': cantidad,
  'precio_unitario': precio,
  if (costoReal != null) 'costo_real': costoReal,
};

void main() {
  group('costoUnitarioRecepcion', () {
    test('usa costo_real cuando existe', () {
      expect(
        costoUnitarioRecepcion(linea(costoReal: 52540 / 23500)),
        closeTo(52540 / 23500, 1e-12),
      );
    });

    test('sin costo_real cae a la factura (no inventa)', () {
      expect(costoUnitarioRecepcion(linea()), 2.0);
      expect(costoUnitarioRecepcion(linea(costoReal: 0)), 2.0);
    });

    test('lee strings numéricos de jsonb', () {
      expect(
        costoUnitarioRecepcion({
          'cantidad': '10',
          'precio_unitario': '2.5',
          'costo_real': '2.625',
        }),
        2.625,
      );
    });
  });

  group('importeLineaRecepcion', () {
    test('caso 129: 23.500 × 2,2357 = 52.540, no 47.000', () {
      final item = linea(costoReal: 52540 / 23500);
      expect(importeLineaRecepcion(item), closeTo(52540, 1e-6));
      expect(importeLineaRecepcion(item), isNot(closeTo(47000, 0.01)));
    });

    test('caso 134 / recepción 62: 23.500 × 1,912766 = 44.950', () {
      final item = linea(precio: 1.7, costoReal: 44950 / 23500);
      expect(importeLineaRecepcion(item), closeTo(44950, 1e-6));
      expect(importeLineaRecepcion(item), isNot(closeTo(39950, 0.01)));
    });

    test('fallback a factura si la línea no tiene costo_real', () {
      expect(importeLineaRecepcion(linea()), closeTo(47000, 1e-6));
    });

    test('cantidad cero no produce importe', () {
      expect(importeLineaRecepcion(linea(cantidad: 0, costoReal: 2)), 0);
    });
  });

  group('totalRecepcionAterrizado', () {
    test('suma las líneas a costo_real e ignora basura', () {
      final total = totalRecepcionAterrizado([
        linea(costoReal: 52540 / 23500),
        {'cantidad': 10, 'precio_unitario': 1, 'costo_real': 1.5},
        'no es un mapa',
        null,
      ]);
      expect(total, closeTo(52540 + 15, 1e-6));
    });
  });

  group('panel de recepciones de la compra', () {
    test('prefiere valor_aterrizado sobre el valor de factura', () {
      final r = {
        'valor_recibido': 39950,
        'monto_valorizado': 39950,
        'valor_aterrizado': 44950,
      };
      expect(valorRecepcionAterrizado(r), 44950);
      expect(valorRecepcionFactura(r), 39950);
    });

    test('sin valor_aterrizado (base vieja) no queda en blanco', () {
      final r = {'valor_recibido': 39950, 'monto_valorizado': 39950};
      expect(valorRecepcionAterrizado(r), 39950);
    });

    test('usa monto_valorizado si no hay valor_recibido', () {
      expect(valorRecepcionFactura({'monto_valorizado': 1234}), 1234);
      expect(
        valorRecepcionAterrizado({
          'valor_aterrizado': 0,
          'monto_valorizado': 1234,
        }),
        1234,
      );
    });
  });

  group('formatCostoUnitario', () {
    test('un unitario exacto se queda en 2 decimales', () {
      expect(formatCostoUnitario(1.7, cantidad: 23500), '1.70');
      expect(formatCostoUnitario(2, cantidad: 10), '2.00');
    });

    test('recepción 441: el unitario reconstruye 44.950, no 1.91', () {
      final unitario = 44950 / 23500;
      final texto = formatCostoUnitario(
        unitario,
        cantidad: 23500,
        importe: 44950,
      );
      expect(texto, isNot('1.91'));
      expect((23500 * double.parse(texto)).toStringAsFixed(2), '44950.00');
      expect((23500 * 1.91).toStringAsFixed(2), '44885.00');
    });

    test('el flete 5.000 / 23.500 no se queda en 0.21', () {
      final texto = formatCostoUnitario(
        5000 / 23500,
        cantidad: 23500,
        importe: 5000,
      );
      expect(texto, isNot('0.21'));
      expect((23500 * double.parse(texto)).toStringAsFixed(2), '5000.00');
    });
  });
}
