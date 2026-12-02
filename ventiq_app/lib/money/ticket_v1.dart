import '../models/order.dart';
import 'venta_v1_envio.dart';

/// Ticket y caja de la venta nueva. CUP y USD no se suman.
class TicketV1 {
  /// Totales nativos por moneda para la UI (preorden, paneles de orden).
  /// No mezcla divisas ni descuenta líneas pendientes: es lo que la orden
  /// debe en cada moneda. Las líneas legacy cuentan como CUP.
  static Map<String, double> totalesNativos(Order order) {
    final grupos = <String, double>{};
    for (final item in order.items) {
      final moneda = item.seleccion?.monedaVenta ?? 'CUP';
      grupos[moneda] = (grupos[moneda] ?? 0.0) + item.subtotal;
    }
    return grupos;
  }

  /// El desglose salió de las líneas, no de un cobro ya registrado.
  static bool planDeLineas(List<dynamic>? pagos) {
    if (pagos == null || pagos.isEmpty) return false;
    return pagos.every((pago) => pago is Map && pago['origen'] == 'linea');
  }

  /// Pagos que el resumen y el detalle muestran mientras la operación no tiene
  /// filas cobradas. Cada grupo es medio + moneda. Añadir, cambiar o quitar un
  /// producto mueve ese importe porque se vuelve a leer de las líneas.
  static List<Map<String, dynamic>> pagosDesdeLineas(
    Iterable<OrderItem> items, {
    Map<int, String> nombres = const {},
  }) {
    final vivas = [
      for (final item in items)
        if (item.cantidad > 0 && item.seleccion != null) item,
    ];
    if (vivas.isEmpty) return const [];
    final cobros = VentaV1Lineas.desdeMapas([
      for (final item in vivas) item.seleccion!.toJson(),
    ]);
    final salida = <Map<String, dynamic>>[];
    for (final grupo in CheckoutV1.agrupar(cobros)) {
      final medio = grupo.medio;
      final neto = double.tryParse(grupo.neto) ?? 0;
      final cup = double.tryParse(grupo.cup) ?? 0;
      final nombre = _nombreMedio(vivas, grupo.moneda, medio, nombres);
      final efectivo = medio == 1 || _efectivo(vivas, grupo.moneda, medio);
      salida.add({
        'origen': 'linea',
        'id_medio_pago': medio,
        'moneda': grupo.moneda,
        'monto': neto,
        'monto_cup_equivalente': cup,
        if (grupo.moneda != 'CUP' && neto > 0) 'tasa_cambio': cup / neto,
        if (efectivo) 'es_efectivo': true,
        if (nombre != null) 'denominacion': nombre,
      });
    }
    final pendientes = <String, double>{};
    final pendientesCup = <String, double>{};
    for (final cobro in cobros) {
      if (!cobro.pendiente || cobro.neto == '0.00' || cobro.neto == '0') {
        continue;
      }
      pendientes[cobro.moneda] =
          (pendientes[cobro.moneda] ?? 0) + (double.tryParse(cobro.neto) ?? 0);
      pendientesCup[cobro.moneda] =
          (pendientesCup[cobro.moneda] ?? 0) + (double.tryParse(cobro.cup) ?? 0);
    }
    for (final moneda in pendientes.keys) {
      final neto = pendientes[moneda]!;
      final cup = pendientesCup[moneda] ?? 0;
      salida.add({
        'origen': 'linea',
        'id_medio_pago': 998,
        'moneda': moneda,
        'monto': neto,
        'monto_cup_equivalente': cup,
        if (moneda != 'CUP' && neto > 0) 'tasa_cambio': cup / neto,
        'es_efectivo': false,
        'denominacion': 'Cuenta por cobrar',
      });
    }
    return salida;
  }

  static String? _nombreMedio(
    List<OrderItem> items,
    String moneda,
    int? medio,
    Map<int, String> nombres,
  ) {
    for (final item in items) {
      final sel = item.seleccion;
      if (sel == null || sel.monedaVenta != moneda || sel.idMedioPago != medio) {
        continue;
      }
      final nombre = item.paymentMethod?.denominacion;
      if (nombre != null && nombre.isNotEmpty) return nombre;
    }
    if (medio != null) {
      final nombre = nombres[medio];
      if (nombre != null && nombre.isNotEmpty) return nombre;
    }
    return null;
  }

  static bool _efectivo(List<OrderItem> items, String moneda, int? medio) {
    for (final item in items) {
      final sel = item.seleccion;
      if (sel == null || sel.monedaVenta != moneda || sel.idMedioPago != medio) {
        continue;
      }
      if (item.paymentMethod?.esEfectivo == true) return true;
    }
    return false;
  }

  /// Tasa con la que se vendió cada moneda. El editor de pagos tiene que usar
  /// esta, no la tasa vigente de la tienda: si no, el mismo importe nativo
  /// deja de cubrir el equivalente de la orden.
  static Map<String, double> tasasSnapshot(Iterable<OrderItem> items) {
    final rates = <String, double>{'CUP': 1};
    for (final item in items) {
      final sel = item.seleccion;
      if (sel == null || sel.monedaVenta == 'CUP') continue;
      if (rates.containsKey(sel.monedaVenta)) continue;
      final raw = sel.snapshotTasa?['valor_publicado'];
      final tasa =
          raw is num ? raw.toDouble() : double.tryParse('${raw ?? ''}');
      if (tasa != null && tasa > 0) rates[sel.monedaVenta] = tasa;
    }
    return rates;
  }

  /// Equivalente CUP de una línea según la tasa de su snapshot (arqueo,
  /// contar billetes, total escalar en contabilidad CUP).
  static double equivalenteCupItem(OrderItem item) {
    final seleccion = item.seleccion;
    if (seleccion == null) return item.subtotal;
    final cobro = VentaV1Lineas.desdeMapa(seleccion.toJson());
    if (cobro == null) return item.subtotal;
    return double.tryParse(cobro.cup) ?? item.subtotal;
  }

  /// Equivalente CUP de toda la orden.
  static double equivalenteCupOrden(Order order) {
    return order.items.fold(0.0, (sum, item) => sum + equivalenteCupItem(item));
  }

  /// Una entrada por línea de la orden, en su moneda nativa. El ticket imprime
  /// «cantidad x nombre» a la izquierda y [subtotal] debajo, a la derecha.
  static List<({String cantidad, String nombre, String subtotal})> detalle(
    Order order,
  ) {
    if (order.versionMonetaria != 'producto-v1') return const [];
    final salida = <({String cantidad, String nombre, String subtotal})>[];
    for (final item in order.items) {
      final seleccion = item.seleccion;
      if (seleccion == null) {
        throw StateError('La linea nueva no tiene moneda');
      }
      final cobro = VentaV1Lineas.desdeMapa(seleccion.toJson());
      if (cobro == null || !cobro.tasaDisponible) {
        throw StateError('Falta la tasa de la linea');
      }
      final marca = cobro.pendiente ? ' pendiente' : '';
      salida.add((
        cantidad: seleccion.cantidad,
        nombre: item.producto.denominacion,
        subtotal: '${cobro.neto} ${cobro.moneda}$marca',
      ));
    }
    return salida;
  }

  static List<String> lineas(Order order) => [
    for (final l in detalle(order))
      '${l.cantidad}x ${l.nombre}  ${l.subtotal}',
  ];

  /// Total por moneda, sin mezclar divisas ni contar líneas pendientes.
  static List<({String moneda, String monto})> totalesPorMoneda(Order order) {
    final grupos = <String, String>{};
    for (final item in order.items) {
      final cobro = item.seleccion == null
          ? null
          : VentaV1Lineas.desdeMapa(item.seleccion!.toJson());
      if (cobro == null || cobro.pendiente || cobro.neto == '0.00') continue;
      grupos[cobro.moneda] = _sumar(grupos[cobro.moneda], cobro.neto);
    }
    return [
      for (final moneda in grupos.keys) (moneda: moneda, monto: grupos[moneda]!),
    ];
  }

  static List<String> totales(Order order) => [
    for (final t in totalesPorMoneda(order)) 'TOTAL ${t.moneda} ${t.monto}',
  ];

  static String _sumar(String? actual, String neto) {
    final lineas = [
      if (actual != null)
        LineaCobro(
          idLinea: 'a',
          moneda: 'CUP',
          medio: null,
          pendiente: false,
          neto: actual,
          cup: actual,
          tasaDisponible: true,
        ),
      LineaCobro(
        idLinea: 'b',
        moneda: 'CUP',
        medio: null,
        pendiente: false,
        neto: neto,
        cup: neto,
        tasaDisponible: true,
      ),
    ];
    return CheckoutV1.agrupar(lineas).single.neto;
  }
}

class CajaV1 {
  static String sumar(String? actual, String neto) => _sumar(actual, neto);

  /// El total escalar de una orden nueva no entra en el cuadre CUP.
  static Map<String, String> porMoneda(Map<String, dynamic> order) {
    if (order['version_monetaria'] != 'producto-v1') return const {};
    final items = order['items'];
    if (items is! List) return const {};
    final grupos = <String, String>{};
    for (final raw in items) {
      if (raw is! Map || raw['seleccion'] is! Map) continue;
      final cobro = VentaV1Lineas.desdeMapa(
        Map<String, dynamic>.from(raw['seleccion'] as Map),
      );
      if (cobro == null || cobro.pendiente || !cobro.tasaDisponible) continue;
      if (cobro.neto == '0.00') continue;
      grupos[cobro.moneda] = _sumar(grupos[cobro.moneda], cobro.neto);
    }
    return grupos;
  }

  static String _sumar(String? actual, String neto) {
    if (actual == null) return neto;
    final grupos = CheckoutV1.agrupar([
      LineaCobro(
        idLinea: 'a',
        moneda: 'CUP',
        medio: 1,
        pendiente: false,
        neto: actual,
        cup: actual,
        tasaDisponible: true,
      ),
      LineaCobro(
        idLinea: 'b',
        moneda: 'CUP',
        medio: 1,
        pendiente: false,
        neto: neto,
        cup: neto,
        tasaDisponible: true,
      ),
    ]);
    return grupos.single.neto;
  }
}
