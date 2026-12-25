/// Rotación real por producto en unidades
/// (`fn_analytics_rotation_by_product`): unidades vendidas en ventas
/// completadas del período ÷ stock actual, anualizado. No depende de tasas
/// de cambio ni de costos.
class ProductRotation {
  final int idProducto;
  final String denominacion;
  final String? sku;
  final String categoria;
  final String? um;
  final double stockActual;
  final double unidadesVendidas;
  final int operaciones;
  final DateTime? ultimaVenta;

  /// Veces/año anualizado. `null` cuando no hay stock o no hubo ventas: no
  /// hay rotación medible, y se pinta «—», no un cero que parezca medición.
  final double? rotacionAnual;

  /// Días que cubre el stock al ritmo de ventas del período. `null` si no
  /// hubo ventas; 0 si se vendió y ya no queda stock.
  final double? diasCobertura;

  /// Alta · Buena · Regular · Lenta · Sin movimiento · Sin stock · Agotado.
  final String clasificacion;

  const ProductRotation({
    required this.idProducto,
    required this.denominacion,
    this.sku,
    required this.categoria,
    this.um,
    required this.stockActual,
    required this.unidadesVendidas,
    required this.operaciones,
    this.ultimaVenta,
    this.rotacionAnual,
    this.diasCobertura,
    required this.clasificacion,
  });

  static double _num(dynamic v) =>
      v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '') ?? 0;

  static double? _numOrNull(dynamic v) => v == null
      ? null
      : (v is num ? v.toDouble() : double.tryParse(v.toString()));

  factory ProductRotation.fromJson(Map<String, dynamic> json) {
    return ProductRotation(
      idProducto: (json['id_producto'] as num?)?.toInt() ?? 0,
      denominacion: json['denominacion']?.toString() ?? 'Producto',
      sku: json['sku']?.toString(),
      categoria: json['categoria']?.toString() ?? 'Sin categoría',
      um: json['um']?.toString(),
      stockActual: _num(json['stock_actual']),
      unidadesVendidas: _num(json['unidades_vendidas']),
      operaciones: (json['operaciones'] as num?)?.toInt() ?? 0,
      ultimaVenta: DateTime.tryParse(json['ultima_venta']?.toString() ?? ''),
      rotacionAnual: _numOrNull(json['rotacion_anual']),
      diasCobertura: _numOrNull(json['dias_cobertura']),
      clasificacion: json['clasificacion']?.toString() ?? '',
    );
  }

  /// Veces que se vendió el stock actual dentro del período (`vendidas ÷ stock`).
  /// `null` cuando no hay stock o no hubo ventas.
  double? get rotacionPeriodo =>
      (stockActual > 0 && unidadesVendidas > 0)
          ? unidadesVendidas / stockActual
          : null;

  /// Fila para exportar (Excel/PDF): claves estables de `ExportService`.
  Map<String, dynamic> toExportRow() => {
    'denominacion': denominacion,
    'sku': sku ?? '',
    'categoria': categoria,
    'stock_actual': stockActual,
    'unidades_vendidas': unidadesVendidas,
    'operaciones': operaciones,
    'ultima_venta': ultimaVenta,
    'rotacion_periodo': rotacionPeriodo,
    'rotacion_anual': rotacionAnual,
    'dias_cobertura': diasCobertura,
    'clasificacion': clasificacion,
  };
}

/// Resumen + detalle de la rotación de un período (ver
/// [ProductRotation]). `resumen` vacío si la RPC no trajo el bloque.
class RotationReport {
  final int dias;
  final DateTime? desde;
  final int totalProductos;
  final int conStock;
  final int sinStock;
  final int sinMovimiento;
  final int alta;
  final int buena;
  final int regular;
  final int lenta;
  final int agotados;
  final double unidadesVendidas;
  final double stockTotal;

  /// Rotación ponderada de la tienda: total vendidas ÷ stock total × 365/días.
  final double? rotacionPromedio;
  final List<ProductRotation> productos;

  const RotationReport({
    required this.dias,
    this.desde,
    required this.totalProductos,
    required this.conStock,
    required this.sinStock,
    required this.sinMovimiento,
    required this.alta,
    required this.buena,
    required this.regular,
    required this.lenta,
    required this.agotados,
    required this.unidadesVendidas,
    required this.stockTotal,
    this.rotacionPromedio,
    required this.productos,
  });

  factory RotationReport.fromJson(Map<String, dynamic> json) {
    final resumen =
        (json['resumen'] as Map?)?.cast<String, dynamic>() ?? const {};
    int entero(String k) => (resumen[k] as num?)?.toInt() ?? 0;
    double numero(String k) => resumen[k] is num
        ? (resumen[k] as num).toDouble()
        : double.tryParse(resumen[k]?.toString() ?? '') ?? 0;
    final productosJson = (json['productos'] as List?) ?? const [];
    return RotationReport(
      dias: (json['dias'] as num?)?.toInt() ?? 90,
      desde: DateTime.tryParse(json['desde']?.toString() ?? ''),
      totalProductos: entero('total_productos'),
      conStock: entero('con_stock'),
      sinStock: entero('sin_stock'),
      sinMovimiento: entero('sin_movimiento'),
      alta: entero('alta'),
      buena: entero('buena'),
      regular: entero('regular'),
      lenta: entero('lenta'),
      agotados: entero('agotados'),
      unidadesVendidas: numero('unidades_vendidas'),
      stockTotal: numero('stock_total'),
      rotacionPromedio: resumen['rotacion_promedio'] == null
          ? null
          : numero('rotacion_promedio'),
      productos: productosJson
          .whereType<Map>()
          .map((e) => ProductRotation.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
    );
  }
}
