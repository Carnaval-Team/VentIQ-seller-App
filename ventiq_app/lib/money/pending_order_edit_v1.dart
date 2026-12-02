import '../models/order.dart';
import 'product_currency_order.dart';
import 'exact_money.dart';
import 'venta_v1_envio.dart';

class PendingOrderEditV1 {
  static bool incluida(OrderItem item) {
    if (item.id.startsWith('ITEM-DEFAULT-')) return false;
    if (!item.cantidad.isFinite || item.cantidad < 0) {
      throw StateError('La cantidad de una línea no es válida.');
    }
    return item.cantidad > 0;
  }

  static Map<String, double> totales(Iterable<OrderItem> items) {
    final totals = <String, ExactMoney>{};
    for (final item in items.where(incluida)) {
      final line = _linea(item);
      totals[line.moneda] =
          (totals[line.moneda] ?? ExactMoney.cero) +
          ExactMoney.parse(line.neto);
    }
    return totals.map(
      (currency, amount) => MapEntry(currency, double.parse(amount.toFixed(2))),
    );
  }

  static double equivalenteCup(Iterable<OrderItem> items) => double.parse(
    items
        .where(incluida)
        .fold(
          ExactMoney.cero,
          (sum, item) => sum + ExactMoney.parse(_linea(item).cup),
        )
        .toFixed(2),
  );

  static Map<String, dynamic> solicitud({
    required Order order,
    required List<OrderItem> items,
    required List<Map<String, dynamic>> operations,
    required String clientUuid,
  }) {
    if (order.versionMonetaria != ProductCurrencySeleccion.version ||
        order.operationId == null) {
      throw StateError(
        'Esta edición requiere una orden producto-v1 del servidor.',
      );
    }
    if (clientUuid.isEmpty || items.where(incluida).isEmpty) {
      throw StateError('La edición requiere una clave y al menos un producto.');
    }
    if (operations.any(
      (op) => !const ['add', 'update', 'remove'].contains(op['op']),
    )) {
      throw StateError('Operación de edición no admitida.');
    }
    for (final item in items.where(incluida)) {
      _linea(item);
    }
    final base = <Map<String, dynamic>>[];
    for (final item in order.items.where(incluida)) {
      _linea(item);
      final id = item.inventoryData?['id_extraccion'];
      if (id == null) {
        throw StateError('Falta la identidad de una línea guardada.');
      }
      base.add({'id_extraccion': '$id', 'cantidad': item.seleccion!.cantidad});
    }
    return {
      'accion': 'editar',
      'version_monetaria': ProductCurrencySeleccion.version,
      'id_operacion': '${order.operationId}',
      'client_uuid': clientUuid,
      'base': base,
      'operaciones': [
        for (final operation in operations)
          if (operation['op'] == 'add')
            _adicion(operation, items)
          else
            Map<String, dynamic>.from(operation),
      ],
    };
  }

  static Map<String, dynamic> _adicion(
    Map<String, dynamic> operation,
    List<OrderItem> items,
  ) {
    final item = items.where((item) => item.id == operation['item_id']).single;
    _linea(item);
    return {
      'op': 'add',
      'payload': {
        for (final key in const [
          'id_variante',
          'id_opcion_variante',
          'id_ubicacion',
          'id_presentacion',
          'sku_producto',
          'sku_ubicacion',
        ])
          if ((operation['payload'] as Map).containsKey(key))
            key: (operation['payload'] as Map)[key],
        'seleccion': item.seleccion!.conCantidad(item.cantidad).toJson(),
      },
    };
  }

  static LineaCobro _linea(OrderItem item) {
    final selection = item.seleccion?.conCantidad(item.cantidad);
    final line =
        selection == null ? null : VentaV1Lineas.desdeMapa(selection.toJson());
    if (line == null || !line.tasaDisponible) {
      throw StateError('Falta la moneda, precio o tasa guardada de una línea.');
    }
    return line;
  }
}
