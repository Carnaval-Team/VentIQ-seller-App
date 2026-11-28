/// Desglose por medio de pago y moneda de los `app_dat_pago_venta` de una
/// operación de venta.
///
/// El importe nativo va siempre con su código: dos nativos de monedas
/// distintas no son sumables. El consolidable es `monto_cup_equivalente`; si
/// falta (filas históricas), el pago es CUP y vale su importe nativo.
const String monedaBasePago = 'CUP';

String monedaDePago(dynamic raw) {
  final code = raw?.toString().trim().toUpperCase() ?? '';
  return code.isEmpty ? monedaBasePago : code;
}

double _toDouble(dynamic value) {
  if (value is num) return value.toDouble();
  return double.tryParse(value?.toString() ?? '') ?? 0;
}

double montoNativoPago(Map<String, dynamic> pago) => _toDouble(pago['monto']);

double equivalenteCupPago(Map<String, dynamic> pago) {
  final equivalente = _toDouble(pago['monto_cup_equivalente']);
  if (equivalente > 0) return equivalente;
  return monedaDePago(pago['moneda']) == monedaBasePago
      ? montoNativoPago(pago)
      : 0;
}

/// Tasa a CUP por unidad de la moneda del pago, o null si es CUP o no se
/// puede deducir.
double? tasaCupPago(Map<String, dynamic> pago) {
  if (monedaDePago(pago['moneda']) == monedaBasePago) return null;
  for (final key in const ['tasa_cambio', 'tasa_usd']) {
    final tasa = _toDouble(pago[key]);
    if (tasa > 0) return tasa;
  }
  final nativo = montoNativoPago(pago);
  final equivalente = equivalenteCupPago(pago);
  return nativo > 0 && equivalente > 0 ? equivalente / nativo : null;
}

String medioDePago(Map<String, dynamic> pago) {
  final medio = pago['app_nom_medio_pago'];
  final nombre = medio is Map ? medio['denominacion']?.toString().trim() : null;
  return (nombre == null || nombre.isEmpty) ? 'Desconocido' : nombre;
}

/// `tipo_pago` llega NULL en los pagos producto-v1; entonces decide el medio.
String tipoDePago(Map<String, dynamic> pago) {
  final tipo = pago['tipo_pago'];
  if (tipo == 1) return 'Efectivo';
  if (tipo != null) return 'Digital';
  final medio = pago['app_nom_medio_pago'];
  return medio is Map && medio['es_efectivo'] == true ? 'Efectivo' : 'Digital';
}

String formatMontoMoneda(double monto, String moneda) =>
    '$moneda ${monto.toStringAsFixed(2)}';

/// `USD 10.00 (≈ CUP 3600.00)`; solo el nativo si es CUP o falta el
/// equivalente.
String formatMontoPago(Map<String, dynamic> pago) {
  final moneda = monedaDePago(pago['moneda']);
  final nativo = formatMontoMoneda(montoNativoPago(pago), moneda);
  if (moneda == monedaBasePago) return nativo;
  final equivalente = equivalenteCupPago(pago);
  if (equivalente <= 0) return nativo;
  return '$nativo (≈ ${formatMontoMoneda(equivalente, monedaBasePago)})';
}

class ResumenPagoMoneda {
  final String medio;
  final String tipo;
  final String moneda;
  final double montoNativo;
  final double equivalenteCup;

  const ResumenPagoMoneda({
    required this.medio,
    required this.tipo,
    required this.moneda,
    required this.montoNativo,
    required this.equivalenteCup,
  });

  String get etiqueta => '$medio · $moneda';

  String get importe {
    final nativo = formatMontoMoneda(montoNativo, moneda);
    if (moneda == monedaBasePago || equivalenteCup <= 0) return nativo;
    return '$nativo (≈ ${formatMontoMoneda(equivalenteCup, monedaBasePago)})';
  }
}

/// Agrupa por medio de pago y moneda, en el orden en que aparecen.
List<ResumenPagoMoneda> resumirPagosPorMedioYMoneda(
  List<Map<String, dynamic>> pagos,
) {
  final grupos = <String, ResumenPagoMoneda>{};
  for (final pago in pagos) {
    final medio = medioDePago(pago);
    final tipo = tipoDePago(pago);
    final moneda = monedaDePago(pago['moneda']);
    final key = '$medio|$tipo|$moneda';
    final previo = grupos[key];
    grupos[key] = ResumenPagoMoneda(
      medio: medio,
      tipo: tipo,
      moneda: moneda,
      montoNativo: (previo?.montoNativo ?? 0) + montoNativoPago(pago),
      equivalenteCup: (previo?.equivalenteCup ?? 0) + equivalenteCupPago(pago),
    );
  }
  return grupos.values.toList(growable: false);
}

double totalEquivalenteCup(List<Map<String, dynamic>> pagos) =>
    pagos.fold(0, (sum, pago) => sum + equivalenteCupPago(pago));

class TotalMoneda {
  final String moneda;
  final double total;
  final double equivalenteCup;

  const TotalMoneda(this.moneda, this.total, this.equivalenteCup);

  String get texto => formatMontoMoneda(total, moneda);

  /// `USD 5.00 (≈ CUP 4750.00)`; en CUP solo el importe.
  String get textoConEquivalente {
    if (moneda == monedaBasePago || equivalenteCup <= 0) return texto;
    return '$texto (≈ ${formatMontoMoneda(equivalenteCup, monedaBasePago)})';
  }
}

/// Lee `totales_moneda` tal como lo emite `fn_venta_totales_por_moneda`.
List<TotalMoneda>? totalesMonedaDesdeJson(dynamic raw) {
  if (raw is! List || raw.isEmpty) return null;
  return raw
      .whereType<Map>()
      .map(
        (t) => TotalMoneda(
          monedaDePago(t['moneda']),
          _toDouble(t['total']),
          _toDouble(t['equivalente_cup']),
        ),
      )
      .toList(growable: false);
}

/// Moneda de una línea de venta producto-v1, o null en líneas anteriores.
String? monedaLineaVenta(Map<String, dynamic> item) {
  final raw = item['moneda_venta']?.toString().trim() ?? '';
  return raw.isEmpty ? null : raw.toUpperCase();
}

double importeNativoLinea(Map<String, dynamic> item) {
  final nativo = item['importe_neto_nativo'];
  return nativo == null ? _toDouble(item['importe']) : _toDouble(nativo);
}

double precioNativoLinea(Map<String, dynamic> item) {
  final precio = _toDouble(item['precio_unitario_neto_nativo']);
  if (precio > 0) return precio;
  final cantidad = _toDouble(item['cantidad']);
  return cantidad > 0 ? importeNativoLinea(item) / cantidad : 0;
}

/// Totales por moneda de una operación de venta.
///
/// Fuente: `detalles_especificos.totales_moneda` del listado (H17) o, si no
/// viene, las líneas con `moneda_venta`. Null = venta en una sola moneda base:
/// el llamador conserva su total de siempre.
List<TotalMoneda>? totalesPorMonedaOperacion(Map<String, dynamic> operation) {
  final detalles = operation['detalles'];
  if (detalles is! Map) return null;

  final especificos = detalles['detalles_especificos'];
  final servidor = totalesMonedaDesdeJson(
    especificos is Map ? especificos['totales_moneda'] : null,
  );
  if (servidor != null) return servidor;

  final items = detalles['items'];
  if (items is! List) return null;
  final grupos = <String, TotalMoneda>{};
  for (final item in items.whereType<Map<String, dynamic>>()) {
    final moneda = monedaLineaVenta(item);
    if (moneda == null) continue;
    final previo = grupos[moneda];
    grupos[moneda] = TotalMoneda(
      moneda,
      (previo?.total ?? 0) + importeNativoLinea(item),
      (previo?.equivalenteCup ?? 0) + _toDouble(item['importe']),
    );
  }
  if (grupos.isEmpty) return null;
  final lista = grupos.values.toList()
    ..sort((a, b) {
      if (a.moneda == monedaBasePago) return -1;
      if (b.moneda == monedaBasePago) return 1;
      return a.moneda.compareTo(b.moneda);
    });
  return lista;
}

String formatTotalesMoneda(List<TotalMoneda> totales) =>
    totales.map((t) => t.texto).join(' · ');

/// Equivalente CUP solo si hay alguna moneda distinta de CUP.
double? equivalenteCupTotales(List<TotalMoneda> totales) {
  if (totales.every((t) => t.moneda == monedaBasePago)) return null;
  return totales.fold<double>(0, (sum, t) => sum + t.equivalenteCup);
}
