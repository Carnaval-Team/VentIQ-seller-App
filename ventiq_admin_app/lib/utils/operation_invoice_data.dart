/// Datos de cliente y descuento para la factura de operación.
library;

import 'operation_client_utils.dart';

/// Líneas del bloque «Cliente»: la ficha registrada en la venta
/// (`detalles_especificos.cliente_info`) y, si no hay, el nombre que quedó en
/// los detalles o en las observaciones (venta por acuerdo). Vacío si la
/// operación no tiene cliente.
List<(String, String)> operationInvoiceCustomerLines(
  Map<String, dynamic> operation,
) {
  String? text(dynamic v) {
    final s = v?.toString().trim();
    return s == null || s.isEmpty || s == 'N/A' ? null : s;
  }

  final info = extractDetallesEspecificos(operation)?['cliente_info'];
  final ficha = info is Map ? Map<String, dynamic>.from(info) : null;
  final nombre =
      text(ficha?['nombre_completo']) ??
      text(ficha?['nombre']) ??
      resolveOperationClienteNombre(operation);
  final lines = <(String, String)>[
    if (nombre != null) ('Nombre', nombre),
    if (text(ficha?['codigo_cliente']) case final v?) ('Código', v),
    if (text(ficha?['documento_identidad']) case final v?) ('Doc. Ident.', v),
    if (text(ficha?['telefono']) case final v?) ('Teléfono', v),
    if (text(ficha?['email']) case final v?) ('Email', v),
  ];
  return lines;
}

/// Descuento con que se cobró una venta, en CUP, a partir de sus pagos
/// (`app_dat_pago_venta`): lo que se habría cobrado (`importe_sin_descuento`)
/// menos lo cobrado (`monto`), igual que el resumen de la pantalla de Ventas.
/// Los pagos en otra moneda se pasan a CUP con su propio equivalente.
/// [subtotalCup] es el total de la tabla; devuelve `null` sin descuento.
({double subtotal, String label, double amount, double total})?
operationInvoiceDiscount(List<Map<String, dynamic>> payments, double subtotalCup) {
  double? num_(dynamic v) =>
      v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '');

  double cobrado = 0;
  double original = 0;
  for (final p in payments) {
    final monto = num_(p['monto']) ?? 0;
    final sinDescuento = num_(p['importe_sin_descuento']) ?? monto;
    final moneda = (p['moneda'] ?? 'CUP').toString().toUpperCase();
    double? factor;
    if (moneda == 'CUP') {
      factor = 1;
    } else {
      final equivalente = num_(p['monto_cup_equivalente']);
      if (equivalente != null && equivalente > 0 && monto > 0) {
        factor = equivalente / monto;
      } else {
        final tasa = num_(p['tasa_cambio']) ?? num_(p['tasa_usd']);
        if (tasa != null && tasa > 0) factor = tasa;
      }
    }
    if (factor == null) continue;
    cobrado += monto * factor;
    original += sinDescuento * factor;
  }
  final amount = double.parse((original - cobrado).toStringAsFixed(2));
  if (amount <= 0) return null;
  final pct = original > 0 ? amount / original * 100 : 0.0;
  final pctRedondo = (pct - pct.roundToDouble()).abs() < 0.01;
  return (
    subtotal: subtotalCup,
    label: pctRedondo && pct > 0
        ? 'Descuento ${pct.round()}%'
        : 'Descuento aplicado',
    amount: amount,
    total: (subtotalCup - amount).clamp(0, double.maxFinite).toDouble(),
  );
}
