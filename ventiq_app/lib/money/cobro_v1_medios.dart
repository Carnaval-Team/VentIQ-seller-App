import '../models/order.dart';
import '../utils/price_utils.dart';
import 'venta_v1_envio.dart';

/// Resultado de llevar el desglose editado a las líneas producto-v1.
class CobroV1Medios {
  final List<OrderItem>? items;
  final String? error;

  const CobroV1Medios._(this.items, this.error);

  /// En producto-v1 el cobro se arma desde `seleccion.idMedioPago` de cada
  /// línea y `fn_m01_registrar_pagos_v1` exige que el medio y la moneda del
  /// pago coincidan con los de la línea. Por eso el medio elegido en
  /// «Distribuir pagos» tiene que escribirse en las selecciones: guardarlo solo
  /// en `Order.pagos` hace que la venta salga con el medio por defecto.
  ///
  /// Cada línea se cobra con un único medio, en su propia moneda. Si una moneda
  /// tiene varios medios, sus importes deben poder formarse con productos
  /// completos; si no, se devuelve un error y no se envía nada.
  static CobroV1Medios aplicar(
    List<OrderItem> items,
    List<Map<String, dynamic>> pagos,
  ) {
    final pagosPorMoneda = <String, Map<int, int>>{};
    for (final pago in pagos) {
      final medio = (pago['id_medio_pago'] as num?)?.toInt();
      final centavos = (PriceUtils.paymentAmount(pago) * 100).round();
      if (medio == null || centavos <= 0) continue;
      final porMedio = pagosPorMoneda.putIfAbsent(
        PriceUtils.paymentCurrency(pago),
        () => <int, int>{},
      );
      porMedio[medio] = (porMedio[medio] ?? 0) + centavos;
    }
    if (pagosPorMoneda.isEmpty) return CobroV1Medios._(items, null);

    final lineasPorMoneda = <String, List<({int indice, int centavos})>>{};
    for (var i = 0; i < items.length; i++) {
      final sel = items[i].seleccion;
      if (sel == null || sel.tipoCobro == 'pendiente') continue;
      final linea = VentaV1Lineas.desdeMapa(sel.toJson());
      final centavos = ((double.tryParse(linea?.neto ?? '') ?? 0) * 100).round();
      if (centavos <= 0) continue;
      lineasPorMoneda
          .putIfAbsent(sel.monedaVenta, () => [])
          .add((indice: i, centavos: centavos));
    }

    for (final moneda in pagosPorMoneda.keys) {
      if (!lineasPorMoneda.containsKey(moneda)) {
        return CobroV1Medios._(
          null,
          'Ningún producto se vende en $moneda. Cada producto se cobra en su '
          'propia moneda: ajusta el desglose de pagos.',
        );
      }
    }

    final medioPorIndice = <int, int>{};
    for (final entrada in lineasPorMoneda.entries) {
      final moneda = entrada.key;
      final lineas = entrada.value;
      final porMedio = pagosPorMoneda[moneda];
      if (porMedio == null || porMedio.isEmpty) {
        return CobroV1Medios._(
          null,
          'Faltan pagos en $moneda para cubrir sus productos.',
        );
      }
      if (porMedio.length == 1) {
        for (final l in lineas) {
          medioPorIndice[l.indice] = porMedio.keys.single;
        }
        continue;
      }
      final asignacion = _repartir(lineas, porMedio);
      if (asignacion == null) {
        return CobroV1Medios._(
          null,
          'Cada producto se cobra con un solo medio de pago. Los importes en '
          '$moneda deben coincidir con productos completos.',
        );
      }
      medioPorIndice.addAll(asignacion);
    }

    return CobroV1Medios._([
      for (var i = 0; i < items.length; i++)
        medioPorIndice.containsKey(i)
            ? items[i].copyWith(
                seleccion: items[i].seleccion!.copyWith(
                  tipoCobro: 'medio_pago',
                  idMedioPago: medioPorIndice[i],
                ),
              )
            : items[i],
    ], null);
  }

  /// Reparte productos completos entre medios para igualar sus importes.
  /// Los pagos se escalan al total de las líneas (el descuento promocional
  /// se reparte como en el cobro) y se admite un centavo por línea de margen.
  static Map<int, int>? _repartir(
    List<({int indice, int centavos})> lineas,
    Map<int, int> porMedio,
  ) {
    final totalLineas = lineas.fold<int>(0, (s, l) => s + l.centavos);
    final totalPagos = porMedio.values.fold<int>(0, (s, v) => s + v);
    if (totalPagos <= 0) return null;
    final medios = porMedio.keys.toList();
    final restante = [
      for (final m in medios) (porMedio[m]! * totalLineas / totalPagos).round(),
    ];
    final tolerancia = lineas.length;
    final ordenadas = [...lineas]..sort((a, b) => b.centavos.compareTo(a.centavos));
    final elegido = List<int>.filled(ordenadas.length, -1);
    var pasos = 0;

    bool buscar(int k) {
      if (++pasos > 200000) return false;
      if (k == ordenadas.length) {
        return restante.every((r) => r.abs() <= tolerancia);
      }
      for (var j = 0; j < medios.length; j++) {
        if (restante[j] + tolerancia < ordenadas[k].centavos) continue;
        restante[j] -= ordenadas[k].centavos;
        elegido[k] = j;
        if (buscar(k + 1)) return true;
        restante[j] += ordenadas[k].centavos;
      }
      return false;
    }

    if (!buscar(0)) return null;
    return {
      for (var k = 0; k < ordenadas.length; k++)
        ordenadas[k].indice: medios[elegido[k]],
    };
  }
}
