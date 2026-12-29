/// Capital invertido del Fondo: compras aún no recibidas e inventario a
/// costo real de la recepción. Lo calcula `fn_fdi_inversiones_resumen`.
/// Ningún total cruza monedas.
library;

double _num(dynamic v) {
  if (v is num) return v.toDouble();
  return double.tryParse(v?.toString() ?? '') ?? 0;
}

int? _id(dynamic v) {
  if (v is num) return v.toInt();
  return int.tryParse(v?.toString() ?? '');
}

String _txt(dynamic v) => (v ?? '').toString().trim();

List<Map<String, dynamic>> _mapas(dynamic v) {
  if (v is! List) return const [];
  return [
    for (final e in v)
      if (e is Map) Map<String, dynamic>.from(e),
  ];
}

class FdiInversionTotal {
  final String moneda;
  final double compras;
  final double inventario;
  final double total;

  const FdiInversionTotal({
    required this.moneda,
    required this.compras,
    required this.inventario,
    required this.total,
  });

  factory FdiInversionTotal.fromJson(Map<String, dynamic> j) => FdiInversionTotal(
    moneda: _txt(j['moneda']),
    compras: _num(j['compras']),
    inventario: _num(j['inventario']),
    total: _num(j['total']),
  );
}

class FdiInversionInversor {
  final int? idInversor;
  final String nombre;
  final String moneda;
  final double compras;
  final double inventario;
  final double total;

  const FdiInversionInversor({
    required this.idInversor,
    required this.nombre,
    required this.moneda,
    required this.compras,
    required this.inventario,
    required this.total,
  });

  factory FdiInversionInversor.fromJson(Map<String, dynamic> j) =>
      FdiInversionInversor(
        idInversor: _id(j['id_inversor']),
        nombre: _txt(j['nombre']).isEmpty ? 'Sin inversor' : _txt(j['nombre']),
        moneda: _txt(j['moneda']),
        compras: _num(j['compras']),
        inventario: _num(j['inventario']),
        total: _num(j['total']),
      );
}

class FdiInversionCompra {
  final String inversor;
  final int numeroCompra;
  final String proveedor;
  final String producto;
  final double cantidadPendiente;
  final String moneda;
  final double monto;

  const FdiInversionCompra({
    required this.inversor,
    required this.numeroCompra,
    required this.proveedor,
    required this.producto,
    required this.cantidadPendiente,
    required this.moneda,
    required this.monto,
  });

  factory FdiInversionCompra.fromJson(Map<String, dynamic> j) =>
      FdiInversionCompra(
        inversor: _txt(j['inversor']),
        numeroCompra: _id(j['numero_compra']) ?? 0,
        proveedor: _txt(j['proveedor']),
        producto: _txt(j['producto']),
        cantidadPendiente: _num(j['cantidad_pendiente']),
        moneda: _txt(j['moneda']),
        monto: _num(j['monto']),
      );
}

class FdiInversionInventario {
  final String inversor;
  final int numeroCompra;
  final String producto;
  final double cantidad;
  final double costoReal;
  final String moneda;
  final double monto;

  const FdiInversionInventario({
    required this.inversor,
    required this.numeroCompra,
    required this.producto,
    required this.cantidad,
    required this.costoReal,
    required this.moneda,
    required this.monto,
  });

  factory FdiInversionInventario.fromJson(Map<String, dynamic> j) =>
      FdiInversionInventario(
        inversor: _txt(j['inversor']),
        numeroCompra: _id(j['numero_compra']) ?? 0,
        producto: _txt(j['producto']),
        cantidad: _num(j['cantidad']),
        costoReal: _num(j['costo_real']),
        moneda: _txt(j['moneda']),
        monto: _num(j['monto']),
      );
}

class FdiInversionesResumen {
  final List<FdiInversionTotal> totales;
  final List<FdiInversionInversor> inversores;
  final List<FdiInversionCompra> compras;
  final List<FdiInversionInventario> inventario;

  const FdiInversionesResumen({
    this.totales = const [],
    this.inversores = const [],
    this.compras = const [],
    this.inventario = const [],
  });

  bool get vacio => totales.every((t) => t.total == 0);

  factory FdiInversionesResumen.fromJson(Map<String, dynamic> j) =>
      FdiInversionesResumen(
        totales: [for (final m in _mapas(j['totales'])) FdiInversionTotal.fromJson(m)],
        inversores: [
          for (final m in _mapas(j['inversores'])) FdiInversionInversor.fromJson(m),
        ],
        compras: [for (final m in _mapas(j['compras'])) FdiInversionCompra.fromJson(m)],
        inventario: [
          for (final m in _mapas(j['inventario'])) FdiInversionInventario.fromJson(m),
        ],
      );
}
