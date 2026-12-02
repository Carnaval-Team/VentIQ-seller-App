import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_app/money/product_currency_order.dart';
import 'package:ventiq_app/money/ticket_v1.dart';
import 'preorder_totales_moneda_test.dart' as fixtures;

void main() {
  test('1000 mas 200 del mismo medio quedan en un pago de 1200', () {
    final order = fixtures.orden(
      version: 'producto-v1',
      items: [
        fixtures.item(
          idProducto: 1,
          precio: 1000,
          cantidad: 1,
          sel: fixtures.seleccion(moneda: 'CUP', precio: '1000'),
        ),
        fixtures.item(
          idProducto: 2,
          precio: 200,
          cantidad: 1,
          sel: fixtures.seleccion(moneda: 'CUP', precio: '200'),
        ),
      ],
    );

    final pagos = TicketV1.pagosDesdeLineas(order.items);

    expect(pagos, hasLength(1));
    expect(pagos.single['monto'], 1200);
    expect(pagos.single['moneda'], 'CUP');
    expect(pagos.single['id_medio_pago'], 1);
    expect(pagos.single['es_efectivo'], true);
    expect(pagos.single['origen'], 'linea');
    expect(TicketV1.planDeLineas(pagos), true);
    expect(TicketV1.equivalenteCupOrden(order), 1200);
  });

  test('quitar un producto baja el pago y USD no se mezcla con CUP', () {
    final base = fixtures.seleccion(moneda: 'CUP', precio: '1000');
    final usd = fixtures.seleccion(moneda: 'USD', precio: '5', tasa: '400');
    final conDos = fixtures.orden(
      version: 'producto-v1',
      items: [
        fixtures.item(idProducto: 1, precio: 1000, cantidad: 1, sel: base),
        fixtures.item(idProducto: 2, precio: 5, cantidad: 1, sel: usd),
      ],
    );
    final sinUsd = fixtures.orden(
      version: 'producto-v1',
      items: [
        fixtures.item(idProducto: 1, precio: 1000, cantidad: 1, sel: base),
      ],
    );

    final juntos = TicketV1.pagosDesdeLineas(conDos.items);
    expect(juntos.map((p) => p['moneda']), containsAll(['CUP', 'USD']));
    expect(juntos.firstWhere((p) => p['moneda'] == 'USD')['monto'], 5);
    expect(
      juntos.firstWhere((p) => p['moneda'] == 'USD')['monto_cup_equivalente'],
      2000,
    );
    expect(TicketV1.pagosDesdeLineas(sinUsd.items).single['monto'], 1000);
  });

  test('el editor usa la tasa de la orden y el pago nativo cuadra', () {
    final order = fixtures.orden(
      version: 'producto-v1',
      items: [
        fixtures.item(
          idProducto: 1,
          precio: 65500,
          cantidad: 1,
          sel: fixtures.seleccion(moneda: 'CUP', precio: '65500'),
        ),
        fixtures.item(
          idProducto: 2,
          precio: 77.05,
          cantidad: 1,
          sel: fixtures.seleccion(moneda: 'USD', precio: '77.05', tasa: '850'),
        ),
      ],
    );
    final tasas = TicketV1.tasasSnapshot(order.items);
    expect(tasas['USD'], 850);
    final pagos = TicketV1.pagosDesdeLineas(order.items);
    final usd = pagos.firstWhere((p) => p['moneda'] == 'USD');
    final cup = pagos.firstWhere((p) => p['moneda'] == 'CUP');
    final equivalente =
        (cup['monto'] as num) + (usd['monto'] as num) * tasas['USD']!;
    expect(equivalente, closeTo(TicketV1.equivalenteCupOrden(order), 0.01));
  });

  test('la cuenta por cobrar no entra al efectivo', () {
    final sel = fixtures
        .seleccion(moneda: 'CUP', precio: '300')
        .copyWith(tipoCobro: 'pendiente', limpiarMedio: true);
    final pagos = TicketV1.pagosDesdeLineas([
      fixtures.item(idProducto: 3, precio: 300, cantidad: 1, sel: sel),
    ]);

    expect(pagos.single['id_medio_pago'], 998);
    expect(pagos.single['es_efectivo'], false);
    expect(pagos.single['monto'], 300);
  });
}
