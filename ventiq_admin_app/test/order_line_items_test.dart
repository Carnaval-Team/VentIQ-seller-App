import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/utils/order_line_items.dart';

void main() {
  group('visibleOrderLineItems', () {
    test('conserva el mismo producto en monedas distintas', () {
      final items = visibleOrderLineItems([
        {
          'id_extraccion': 249,
          'id_producto': 167,
          'producto_nombre': 'Gasolina',
          'cantidad': 5,
          'precio_unitario': 2125.0,
          'importe': 10625.0,
          'moneda_venta': 'CUP',
          'id_medio_pago_seleccionado': 1,
          'medio_pago_seleccionado': 'Pago oferta(Efectivo)',
          'precio_unitario_nativo': 2125.0,
          'importe_neto_nativo': 10625.0,
        },
        {
          'id_extraccion': 250,
          'id_producto': 167,
          'producto_nombre': 'Gasolina',
          'cantidad': 5,
          // producto-v1 en USD: precio_unitario puede venir null
          'precio_unitario': null,
          'importe': 10625.0,
          'moneda_venta': 'USD',
          'id_medio_pago_seleccionado': 1,
          'medio_pago_seleccionado': 'Pago oferta(Efectivo)',
          'precio_unitario_nativo': 2.5,
          'importe_neto_nativo': 12.5,
        },
      ]);

      expect(items, hasLength(2));
      expect(orderLineCurrency(items[0]), 'CUP');
      expect(orderLineCurrency(items[1]), 'USD');
      expect(orderLineAmount(items[1]), 12.5);
      expect(orderLineUnitPrice(items[1]), 2.5);
      expect(orderLinePaymentLabel(items[0]), 'Pago oferta(Efectivo)');
    });

    test('no colapsa por medio de pago distinto', () {
      final items = visibleOrderLineItems([
        {
          'id_extraccion': 1,
          'id_producto': 10,
          'cantidad': 1,
          'importe': 100,
          'moneda_venta': 'CUP',
          'id_medio_pago_seleccionado': 1,
          'medio_pago_seleccionado': 'Efectivo',
        },
        {
          'id_extraccion': 2,
          'id_producto': 10,
          'cantidad': 1,
          'importe': 100,
          'moneda_venta': 'CUP',
          'id_medio_pago_seleccionado': 2,
          'medio_pago_seleccionado': 'Transferencia',
        },
      ]);

      expect(items, hasLength(2));
      expect(orderLinePaymentLabel(items[1]), 'Transferencia');
    });

    test('deduplica solo la misma extracción (JOIN inventario)', () {
      final items = visibleOrderLineItems([
        {
          'id_extraccion': 7,
          'id_producto': 3,
          'cantidad': 2,
          'importe': 50,
        },
        {
          'id_extraccion': 7,
          'id_producto': 3,
          'cantidad': 2,
          'importe': 50,
        },
      ]);

      expect(items, hasLength(1));
    });

    test('descarta filas sin cantidad ni importe', () {
      final items = visibleOrderLineItems([
        {
          'id_extraccion': 1,
          'id_producto': 1,
          'cantidad': 0,
          'importe': 0,
          'precio_unitario_nativo': 0,
        },
        {
          'id_extraccion': 2,
          'id_producto': 1,
          'cantidad': 1,
          'importe': 10,
        },
      ]);

      expect(items, hasLength(1));
      expect(items.first['id_extraccion'], 2);
    });
  });
}
