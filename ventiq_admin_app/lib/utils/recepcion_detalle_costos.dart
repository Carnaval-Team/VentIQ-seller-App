/// Desglose de los costos adicionales de una operación de recepción.
///
/// El servidor los manda en `detalles.items[].costos` (migración 19) con el
/// importe TOTAL de la línea (`monto_usd`, D1) y su unitario. Aquí solo se
/// interpretan y se les da texto: es lo que explica «Costo final: 2.20»
/// cuando la factura era 2.00.
library;

import 'costo_recepcion.dart';

/// Un concepto cobrado en la recepción (importadora, flete, aduana…).
class CostoAdicionalDetalle {
  /// Denominación del tipo de costo; nunca vacía.
  final String concepto;

  /// Importe total de la línea, en la moneda de la operación.
  final double monto;

  /// Importe por unidad de la presentación recibida.
  final double unitario;

  const CostoAdicionalDetalle({
    required this.concepto,
    required this.monto,
    required this.unitario,
  });

  bool get conImporte => monto.abs() > 0.000001;
}

double _num(Object? v) {
  if (v == null) return 0;
  if (v is num) return v.toDouble();
  return double.tryParse(v.toString().replaceAll(',', '.')) ?? 0;
}

/// `1234.5` → `1,234.50`. Sin separador de miles dependería del locale del
/// dispositivo y el mismo importe saldría distinto en cada máquina.
String _grupo(double valor) {
  final texto = valor.toStringAsFixed(2);
  final negativo = texto.startsWith('-');
  final partes = (negativo ? texto.substring(1) : texto).split('.');
  final entero = partes.first;
  final buffer = StringBuffer();
  for (var i = 0; i < entero.length; i++) {
    if (i > 0 && (entero.length - i) % 3 == 0) buffer.write(',');
    buffer.write(entero[i]);
  }
  return '${negativo ? '-' : ''}${buffer.toString()}.${partes.last}';
}

/// Costos de una línea. Ignora entradas sin concepto o con importe 0 y
/// devuelve lista vacía si el JSON no trae `costos` (recepción sin extras).
List<CostoAdicionalDetalle> costosAdicionalesDesde(Object? raw) {
  if (raw is! List) return const [];
  final costos = <CostoAdicionalDetalle>[];
  for (final item in raw) {
    if (item is! Map) continue;
    final concepto = (item['denominacion'] ?? item['concepto'] ?? '')
        .toString()
        .trim();
    if (concepto.isEmpty) continue;
    final monto = _num(item['monto_usd'] ?? item['monto']);
    final unitario = item.containsKey('monto_unitario')
        ? _num(item['monto_unitario'])
        : (monto == 0
              ? 0.0
              : monto); // sin unidad declarada: se muestra el total
    if (!monto.isFinite) continue;
    costos.add(
      CostoAdicionalDetalle(
        concepto: concepto,
        monto: monto,
        unitario: unitario,
      ),
    );
  }
  return costos;
}

/// Suma de los costos de una línea (0 si no hay).
double totalCostosAdicionales(List<CostoAdicionalDetalle> costos) =>
    costos.fold<double>(0, (acc, c) => acc + c.monto);

/// `Importadora: 5,000.00 USD (0.20/u) · Flete: 100.00 USD (0.04/u)`.
///
/// Con [cantidad], el unitario usa los decimales justos para que
/// `cantidad × unitario` reconstruya el importe del concepto.
String textoCostosAdicionales(
  List<CostoAdicionalDetalle> costos, {
  double? cantidad,
}) => costos
    .where((c) => c.conImporte)
    .map(
      (c) =>
          '${c.concepto}: ${_grupo(c.monto)} USD '
          '(${formatCostoUnitario(c.unitario, cantidad: cantidad, importe: c.monto)}/u)',
    )
    .join(' · ');

/// Número de la compra vinculada, si la recepción viene de una compra.
///
/// Acepta el `detalles` de la operación (clave `compra`) o el bloque `compra`
/// ya extraído. Devuelve `null` si no hay vínculo o el número no es legible.
int? numeroCompraDesde(Object? detalles) {
  if (detalles is! Map) return null;
  final compra = detalles['compra'] is Map ? detalles['compra'] : detalles;
  if (compra is! Map) return null;
  final raw = compra['numero_compra'];
  if (raw == null) return null;
  return int.tryParse(raw.toString());
}
