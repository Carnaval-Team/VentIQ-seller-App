import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_app/models/order.dart';
import 'package:ventiq_app/money/detalle_moneda.dart';
import 'package:ventiq_app/money/pending_order_edit_v1.dart';
import 'preorder_totales_moneda_test.dart' as fixtures;

void main() {
  final selection = DetalleMoneda.seleccion(
    idProducto: 101,
    cantidad: 1,
    moneda: 'USD',
    precio: '10.00',
    tasa: '1010.00',
    idMedioPago: 1,
  );
  final original = fixtures
      .item(idProducto: 101, precio: 10, cantidad: 1, sel: selection)
      .copyWith(inventoryData: {'id_extraccion': 7});
  final order = fixtures
      .orden(items: [original], version: 'producto-v1')
      .copyWith(operationId: 123);

  test('edición v1 conserva snapshot histórico al cambiar cantidad', () {
    final changed = original.copyWith(cantidad: 2);
    final request = PendingOrderEditV1.solicitud(
      order: order,
      items: [changed],
      clientUuid: 'intento-1',
      operations: [
        {'op': 'update', 'id_extraccion': 7, 'nueva_cantidad': 2.0},
      ],
    );
    expect(request['version_monetaria'], 'producto-v1');
    expect(request['id_operacion'], '123');
    expect(request['base'], [
      {'id_extraccion': '7', 'cantidad': '1'},
    ]);
    expect(changed.seleccion!.snapshotTasa, selection.snapshotTasa);
    expect(PendingOrderEditV1.equivalenteCup([changed]), 20200);
    expect(PendingOrderEditV1.totales([changed]), {'USD': 20});
  });

  test('nuevo producto lleva moneda y tasa propia sin mezclar las líneas', () {
    final added = original.copyWith(
      id: 'ITEM-NEW-2',
      cantidad: 2,
      inventoryData: {'id_presentacion': 9},
      seleccion: DetalleMoneda.seleccion(
        idProducto: 101,
        cantidad: 2,
        moneda: 'USD',
        precio: '12.00',
        tasa: '1100.00',
        idMedioPago: 1,
      ),
      precioUnitario: 12,
    );
    final request = PendingOrderEditV1.solicitud(
      order: order,
      items: [original, added],
      clientUuid: 'intento-2',
      operations: [
        {
          'op': 'add',
          'item_id': added.id,
          'payload': {
            'id_producto': 101,
            'cantidad': 2.0,
            'id_presentacion': 9,
          },
        },
      ],
    );
    final payload = (request['operaciones'] as List).single['payload'];
    expect(payload['seleccion']['moneda_venta'], 'USD');
    expect(payload['seleccion']['cantidad'], '2');
    expect(payload['seleccion']['snapshot_tasa']['valor_publicado'], '1100.00');
    expect(PendingOrderEditV1.equivalenteCup([original, added]), 36500);
    expect(request.toString(), isNot(contains('fn_editar_orden_pendiente_v2')));
  });

  test(
    'la base usa la cantidad persistida del item y no una selección desactualizada',
    () {
      final restored = original.copyWith(cantidad: 2);
      final request = PendingOrderEditV1.solicitud(
        order: order.copyWith(items: [restored]),
        items: [restored],
        clientUuid: 'restaurada',
        operations: [],
      );
      expect(request['base'], [
        {'id_extraccion': '7', 'cantidad': '2'},
      ]);
    },
  );

  test(
    'rechaza cantidades no finitas y negativas en vez de ocultarlas del total',
    () {
      for (final quantity in [double.nan, double.infinity, -1.0]) {
        expect(
          () => PendingOrderEditV1.totales([
            original.copyWith(cantidad: quantity),
          ]),
          throwsStateError,
        );
      }
    },
  );

  test('rechaza operaciones desconocidas antes de enviar la solicitud', () {
    expect(
      () => PendingOrderEditV1.solicitud(
        order: order,
        items: [original],
        clientUuid: 'desconocida',
        operations: [
          {'op': 'redistribuir_pagos'},
        ],
      ),
      throwsStateError,
    );
  });

  test('los totales nativos CUP y USD no se suman entre sí', () {
    final cup = original.copyWith(
      id: 'cup',
      seleccion: DetalleMoneda.seleccion(
        idProducto: 101,
        cantidad: 1,
        moneda: 'CUP',
        precio: '100.00',
        tasa: '1.00',
        idMedioPago: 1,
      ),
    );
    expect(PendingOrderEditV1.totales([original, cup]), {
      'USD': 10,
      'CUP': 100,
    });
    expect(PendingOrderEditV1.equivalenteCup([original, cup]), 10200);
  });

  test('los productos por defecto no incluidos no suman al total', () {
    final ghost = original.copyWith(id: 'ITEM-DEFAULT-101', cantidad: 5);
    expect(PendingOrderEditV1.totales([original, ghost]), {'USD': 10});
    expect(PendingOrderEditV1.equivalenteCup([original, ghost]), 10100);
  });

  test(
    'no convierte órdenes antiguas ni acepta líneas nuevas sin selección',
    () {
      expect(
        () => PendingOrderEditV1.solicitud(
          order: order.copyWith(versionMonetaria: 'legacy'),
          items: [original],
          operations: [],
          clientUuid: 'intento',
        ),
        throwsStateError,
      );
      final missing = fixtures
          .item(idProducto: 2, precio: 100, cantidad: 1)
          .copyWith(id: 'ITEM-NEW-3');
      expect(
        () => PendingOrderEditV1.solicitud(
          order: order,
          items: [original, missing],
          operations: [],
          clientUuid: 'intento',
        ),
        throwsStateError,
      );
    },
  );
}
