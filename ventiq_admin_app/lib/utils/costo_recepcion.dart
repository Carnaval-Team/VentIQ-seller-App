/// Cifras del costo aterrizado de una recepción en la app de admin.
///
/// La fuente es `app_dat_recepcion_productos.costo_real`, que el servidor
/// guarda al recibir (factura + costos capitalizados de la compra y de la
/// recepción). `precio_unitario` es solo el costo de factura: no debe usarse
/// como importe final cuando la línea ya tiene `costo_real`.
library;

double _numero(dynamic v) {
  if (v == null) return 0;
  if (v is num) return v.toDouble();
  return double.tryParse(v.toString()) ?? 0;
}

/// Costo final unitario de una línea de recepción.
///
/// Sin `costo_real` (datos antiguos o una recepción sin costos) cae al precio
/// de factura para no inventar un importe.
double costoUnitarioRecepcion(Map<String, dynamic> item) {
  final real = _numero(item['costo_real']);
  if (real > 0) return real;
  return _numero(item['precio_unitario'] ?? item['costo_unitario']);
}

/// Importe de la línea de recepción a costo aterrizado: `cantidad × costo_real`.
///
/// La cantidad es la de la presentación recibida, la misma base con la que el
/// servidor guarda `costo_real` (no se vuelve a escalar por `equivalente_base`).
double importeLineaRecepcion(Map<String, dynamic> item) {
  final cantidad = _numero(item['cantidad'] ?? item['cantidad_fisica']);
  final unitario = costoUnitarioRecepcion(item);
  if (cantidad <= 0 || unitario <= 0) return 0;
  return cantidad * unitario;
}

/// Total aterrizado de las líneas de una recepción.
double totalRecepcionAterrizado(Iterable<dynamic> items) {
  var total = 0.0;
  for (final raw in items) {
    if (raw is Map) {
      total += importeLineaRecepcion(Map<String, dynamic>.from(raw));
    }
  }
  return total;
}

/// Valor de factura de una fila del panel de recepciones de la compra.
double valorRecepcionFactura(Map<String, dynamic> r) {
  final recibido = _numero(r['valor_recibido']);
  if (recibido > 0) return recibido;
  return _numero(r['monto_valorizado']);
}

/// Valor aterrizado de una fila del panel de recepciones de la compra.
///
/// Prefiere `valor_aterrizado` (lo calcula `fn_fdi_compra_detalle` sumando los
/// `costo_real` de las líneas). Si la base aún no manda ese campo, usa el
/// valor de factura para no quedarse en blanco.
double valorRecepcionAterrizado(Map<String, dynamic> r) {
  final aterrizado = _numero(r['valor_aterrizado']);
  if (aterrizado > 0) return aterrizado;
  return valorRecepcionFactura(r);
}
