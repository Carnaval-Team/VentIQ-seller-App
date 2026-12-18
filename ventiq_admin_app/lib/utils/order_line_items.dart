/// Líneas de una orden para pintar o exportar en Admin (tab TPVs / PDF / Excel).
///
/// El mismo `id_producto` puede aparecer más de una vez cuando se vendió en
/// monedas o medios de pago distintos (contrato producto-v1). Colapsar por
/// producto ocultaba esas líneas. Tampoco se descartan por `precio_unitario`
/// nulo/0: en v1 el precio vive en `precio_unitario_nativo`.
library;

double _toDouble(dynamic value) {
  if (value == null) return 0;
  if (value is num) return value.toDouble();
  return double.tryParse(value.toString().replaceAll(',', '.')) ?? 0;
}

/// Clave estable de una línea: preferir `id_extraccion` / `id_linea_cliente`
/// (evita duplicados del JOIN a inventario) y, si faltan, el compuesto
/// producto + moneda + medio + importes.
String orderLineDisplayKey(Map<String, dynamic> item) {
  final extraccion = item['id_extraccion'] ?? item['id_linea_cliente'];
  if (extraccion != null && '$extraccion'.trim().isNotEmpty) {
    return 'e:$extraccion';
  }
  return [
    item['id_producto'] ?? item['producto_id'] ?? '',
    (item['moneda_venta'] ?? '').toString().trim().toUpperCase(),
    item['id_medio_pago_seleccionado'] ?? '',
    item['precio_unitario_nativo'] ?? item['precio_unitario'] ?? '',
    item['cantidad'] ?? '',
    item['importe'] ?? item['importe_neto_nativo'] ?? '',
  ].join('|');
}

/// Filtra basura (cantidad e importes en cero) y deduplica solo por identidad
/// de línea, no por producto.
List<Map<String, dynamic>> visibleOrderLineItems(Iterable<dynamic>? raw) {
  if (raw == null) return const [];
  final out = <Map<String, dynamic>>[];
  final seen = <String>{};
  for (final item in raw) {
    if (item is! Map) continue;
    final map = Map<String, dynamic>.from(item);
    final cantidad = _toDouble(map['cantidad']);
    final importe = _toDouble(map['importe']);
    final nativo = _toDouble(
      map['importe_neto_nativo'] ?? map['precio_unitario_nativo'],
    );
    if (cantidad == 0 && importe == 0 && nativo == 0) continue;

    final key = orderLineDisplayKey(map);
    if (!seen.add(key)) continue;
    out.add(map);
  }
  return out;
}

/// Moneda de venta de la línea; vacío si el payload aún no la trae.
String orderLineCurrency(Map<String, dynamic> item) {
  return (item['moneda_venta']?.toString() ?? '').trim().toUpperCase();
}

/// Medio de pago elegido en la línea (nombre si viene; si no, vacío).
String orderLinePaymentLabel(Map<String, dynamic> item) {
  final nombre =
      item['medio_pago_seleccionado']?.toString() ??
      item['medio_pago']?.toString() ??
      '';
  return nombre.trim();
}

/// Precio unitario a mostrar: nativo v1 si existe; si no, `precio_unitario`.
double orderLineUnitPrice(Map<String, dynamic> item) {
  final nativo = _toDouble(item['precio_unitario_nativo']);
  if (nativo > 0) return nativo;
  return _toDouble(item['precio_unitario']);
}

/// Importe de línea: nativo v1 si existe; si no, `importe` (CUP histórico).
double orderLineAmount(Map<String, dynamic> item) {
  final nativo = _toDouble(item['importe_neto_nativo']);
  if (nativo > 0) return nativo;
  return _toDouble(item['importe']);
}
