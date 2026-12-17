import '../../models/fondo_inversion.dart';
import '../../models/pendientes.dart';

/// Único marcador de «sin dato» del resumen.
///
/// La UI lo pinta tal cual: un `0` fingiría una medida y un `—` dice la verdad
/// (no hay filas) sin confundirse con un error de carga, que se pinta aparte.
const String kSinDato = '—';

/// Normaliza la moneda que llega del servidor (`'usd'` → `'USD'`).
String monedaNormalizada(String? moneda) {
  final limpio = (moneda ?? '').trim();
  return limpio.isEmpty ? kSinDato : limpio.toUpperCase();
}

double? _num(dynamic valor) {
  if (valor is num) return valor.toDouble();
  if (valor is String) return double.tryParse(valor.trim());
  return null;
}

int _ent(dynamic valor) {
  if (valor is num) return valor.toInt();
  if (valor is String) return int.tryParse(valor.trim()) ?? 0;
  return 0;
}

/// Una cifra monetaria atada a su moneda.
///
/// Se transporta así, y no como `double`, para que nadie sume USD con CUP por
/// accidente: para agregar hay que decidir explícitamente por moneda.
class CifraMoneda {
  final String moneda;
  final double valor;

  const CifraMoneda(this.moneda, this.valor);

  @override
  String toString() => '$moneda $valor';
}

/// Columnas monetarias de un array `totales_por_moneda` del payload.
List<CifraMoneda> _totales(dynamic filas, String campo) {
  if (filas is! List) return const [];
  final out = <CifraMoneda>[];
  for (final fila in filas) {
    if (fila is! Map) continue;
    final valor = _num(fila[campo]);
    if (valor == null) continue;
    out.add(CifraMoneda(monedaNormalizada(fila['moneda']?.toString()), valor));
  }
  return out;
}

/// Agrega una columna de `claves[]` por moneda cuando el payload no trae los
/// totales. No inventa nada: suma lo que el servidor ya mandó.
List<CifraMoneda> _desdeClaves(dynamic claves, String campo) {
  if (claves is! List) return const [];
  final porMoneda = <String, double>{};
  for (final fila in claves) {
    if (fila is! Map) continue;
    final moneda = monedaNormalizada(fila['moneda']?.toString());
    porMoneda[moneda] = (porMoneda[moneda] ?? 0) + (_num(fila[campo]) ?? 0);
  }
  return [for (final e in porMoneda.entries) CifraMoneda(e.key, e.value)];
}

/// Disponible del fondo por moneda (`fn_fdi_reporte_caja`).
List<CifraMoneda> disponibleFondo(Map<String, dynamic>? caja) {
  if (caja == null) return const [];
  final totales = _totales(caja['totales_por_moneda'], 'disponible');
  if (totales.isNotEmpty) return totales;
  return _desdeClaves(caja['claves'], 'disponible');
}

/// Reservado del fondo por moneda (comprometido en compras abiertas).
List<CifraMoneda> reservadoFondo(Map<String, dynamic>? caja) {
  if (caja == null) return const [];
  final totales = _totales(caja['totales_por_moneda'], 'reservado');
  if (totales.isNotEmpty) return totales;
  return _desdeClaves(caja['claves'], 'reservado');
}

/// Ejecutado en la ventana del servidor, por moneda.
List<CifraMoneda> ejecutadoPeriodo(Map<String, dynamic>? caja) =>
    _totales(caja?['totales_por_moneda'], 'ejecutado_periodo');

/// Cuántas cuentas distintas tienen saldo (no filas medio×moneda).
///
/// Antes se contaban las filas de `claves[]` (CUP + USD de la misma cuenta
/// salían como «2 cuentas»). El KPI debe hablar de cuentas reales.
int cuentasFondo(Map<String, dynamic>? caja) {
  final claves = caja?['claves'];
  if (claves is! List) return 0;
  final ids = <int>{};
  for (final fila in claves) {
    if (fila is! Map) continue;
    final id = fila['id_cuenta'];
    if (id is num) ids.add(id.toInt());
  }
  return ids.length;
}

/// Movimientos registrados dentro de la ventana del servidor.
int movimientosPeriodo(Map<String, dynamic>? caja) {
  final claves = caja?['claves'];
  if (claves is! List) return 0;
  var total = 0;
  for (final fila in claves) {
    if (fila is! Map) continue;
    total += _ent(fila['n_movimientos_periodo']);
  }
  return total;
}

/// Pendiente de recibir por moneda (`fn_fdi_pendientes_panel`).
List<CifraMoneda> pendientePorMoneda(PendientesPanel? panel) {
  if (panel == null) return const [];
  return [
    for (final t in panel.totalesPorMoneda)
      CifraMoneda(monedaNormalizada(t.moneda), t.montoPendiente),
  ];
}

/// Facturado por estado (barras de la fase 2 y subtítulo de compras).
List<CifraMoneda> facturadoPorMoneda(Map<String, dynamic>? compras) =>
    _totales(compras?['totales_por_moneda'], 'facturado');

/// Pagado por moneda (columna comparable contra `facturadoPorMoneda`).
List<CifraMoneda> pagadoPorMoneda(Map<String, dynamic>? compras) =>
    _totales(compras?['totales_por_moneda'], 'pagado');

/// Conteo de facturas por estado de recepción (`fn_fdi_facturas`).
class ConteoFacturas {
  final int total;
  final int sinRecibir;
  final int parciales;
  final int completas;

  const ConteoFacturas({
    this.total = 0,
    this.sinRecibir = 0,
    this.parciales = 0,
    this.completas = 0,
  });

  bool get vacio => total == 0;
}

ConteoFacturas conteoFacturas(FacturasVista? vista) {
  if (vista == null) return const ConteoFacturas();
  return ConteoFacturas(
    total: vista.total,
    sinRecibir: vista.sinRecibir,
    parciales: vista.parciales,
    completas: vista.completas,
  );
}

/// Ganancia liquidada del período, una cifra por moneda.
///
/// Sale del detalle (`monto_ganancia_retirada` por moneda). No se usa
/// `ganancia_reporte` (equivalente CUP del encabezado) salvo como respaldo
/// cuando una liquidación vieja no trae detalle.
class GananciaPeriodo {
  final List<CifraMoneda> porMoneda;
  final int liquidaciones;

  const GananciaPeriodo({
    this.porMoneda = const [],
    this.liquidaciones = 0,
  });

  bool get vacio => liquidaciones == 0 || porMoneda.isEmpty;
}

GananciaPeriodo gananciaPeriodo(List<FdiLiquidacion> liquidaciones) {
  final porMoneda = <String, double>{};
  for (final l in liquidaciones) {
    var conDetalle = false;
    for (final d in l.detalle) {
      final monto = _num(d['monto_ganancia_retirada']);
      if (monto == null || monto == 0) continue;
      conDetalle = true;
      final moneda = monedaNormalizada(d['moneda']?.toString());
      porMoneda[moneda] = (porMoneda[moneda] ?? 0) + monto;
    }
    // Legado: sin filas de detalle, el encabezado solo trae el total CUP.
    if (!conDetalle && l.gananciaReporte != 0) {
      porMoneda['CUP'] = (porMoneda['CUP'] ?? 0) + l.gananciaReporte;
    }
  }
  final cifras = [
    for (final e in porMoneda.entries) CifraMoneda(e.key, e.value),
  ]..sort((a, b) => a.moneda.compareTo(b.moneda));
  return GananciaPeriodo(
    porMoneda: cifras,
    liquidaciones: liquidaciones.length,
  );
}

/// Las [n] compras abiertas con más días sin movimiento, de mayor a menor.
///
/// No reordena el panel original: devuelve una copia ordenada para la tabla.
List<PendienteCompra> pendientesMasAntiguos(PendientesPanel? panel, {int n = 3}) {
  if (panel == null || panel.compras.isEmpty) return const [];
  final copia = [...panel.compras]
    ..sort((a, b) => b.diasSinMovimiento.compareTo(a.diasSinMovimiento));
  return copia.take(n).toList(growable: false);
}

/// Series de la fase 2: facturado y pagado por estado, listas para el gráfico.
class EstadoCompras {
  final String estado;
  final String moneda;
  final int compras;
  final double facturado;
  final double pagado;

  const EstadoCompras({
    required this.estado,
    required this.moneda,
    required this.compras,
    required this.facturado,
    required this.pagado,
  });

  /// Etiqueta para el eje: el servidor manda el estado en minúsculas.
  String get etiqueta {
    final limpio = estado.trim();
    if (limpio.isEmpty) return kSinDato;
    return '${limpio[0].toUpperCase()}${limpio.substring(1)}';
  }
}

/// `por_estado[]` de `fn_fdi_reporte_compras`, ya tipado.
List<EstadoCompras> estadosCompras(Map<String, dynamic>? compras) {
  final filas = compras?['por_estado'];
  if (filas is! List) return const [];
  final out = <EstadoCompras>[];
  for (final fila in filas) {
    if (fila is! Map) continue;
    out.add(
      EstadoCompras(
        estado: (fila['estado'] ?? '').toString(),
        moneda: monedaNormalizada(fila['moneda']?.toString()),
        compras: _ent(fila['compras']),
        facturado: _num(fila['facturado']) ?? 0,
        pagado: _num(fila['pagado']) ?? 0,
      ),
    );
  }
  return out;
}

// ===========================================================================
// Fase 2 — series de los gráficos
// ===========================================================================

/// Una porción de la dona: `Yoelvis · Principal · Efectivo` → 363.12.
class PorcionFondo {
  final String etiqueta;
  final String moneda;
  final double valor;

  const PorcionFondo({
    required this.etiqueta,
    required this.moneda,
    required this.valor,
  });
}

/// Todas las monedas presentes en `claves[]`, de mayor a menor saldo.
///
/// Sirve para que los gráficos nunca mezclen monedas: se elige una y se dice
/// cuál. La moneda dominante es la de mayor saldo absoluto.
List<CifraMoneda> saldoPorMoneda(Map<String, dynamic>? caja) {
  final claves = caja?['claves'];
  if (claves is! List) return const [];
  final porMoneda = <String, double>{};
  for (final fila in claves) {
    if (fila is! Map) continue;
    final moneda = monedaNormalizada(fila['moneda']?.toString());
    porMoneda[moneda] = (porMoneda[moneda] ?? 0) + (_num(fila['saldo']) ?? 0);
  }
  final lista = [for (final e in porMoneda.entries) CifraMoneda(e.key, e.value)];
  lista.sort((a, b) => b.valor.abs().compareTo(a.valor.abs()));
  return lista;
}

/// Porciones de la dona para la moneda [moneda], sólo con saldo distinto de 0.
///
/// La etiqueta prioriza el inversor (`inversor` / `concepto`); sin él se cae a
/// la cuenta. Así tres «Principal» dejan de verse iguales.
List<PorcionFondo> porcionesFondo(
  Map<String, dynamic>? caja, {
  required String moneda,
}) {
  final claves = caja?['claves'];
  if (claves is! List) return const [];
  final out = <PorcionFondo>[];
  for (final fila in claves) {
    if (fila is! Map) continue;
    if (monedaNormalizada(fila['moneda']?.toString()) != moneda) continue;
    final saldo = _num(fila['saldo']) ?? 0;
    if (saldo == 0) continue;
    final inversor = (fila['inversor'] ?? fila['concepto'] ?? '')
        .toString()
        .trim();
    final cuenta = (fila['cuenta'] ?? '').toString().trim();
    final medio = (fila['medio_pago'] ?? '').toString().trim();
    final etiqueta = [
      if (inversor.isNotEmpty) inversor,
      if (cuenta.isNotEmpty && cuenta != inversor) cuenta,
      if (medio.isNotEmpty) medio,
    ];
    out.add(
      PorcionFondo(
        etiqueta: etiqueta.isEmpty ? kSinDato : etiqueta.join(' · '),
        moneda: moneda,
        valor: saldo,
      ),
    );
  }
  out.sort((a, b) => b.valor.compareTo(a.valor));
  return out;
}

/// Un punto del flujo neto diario.
class PuntoFlujo {
  final DateTime dia;
  final double neto;

  const PuntoFlujo(this.dia, this.neto);
}

/// Moneda dominante del reporte de movimientos (la de más registros).
String? monedaDominanteMovimientos(Map<String, dynamic>? movimientos) {
  final filas = movimientos?['por_dia_usuario'];
  if (filas is! List) return null;
  final conteo = <String, int>{};
  for (final fila in filas) {
    if (fila is! Map) continue;
    final moneda = monedaNormalizada(fila['moneda']?.toString());
    conteo[moneda] = (conteo[moneda] ?? 0) + _ent(fila['n']);
  }
  if (conteo.isEmpty) return null;
  final ordenado = conteo.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  return ordenado.first.key;
}

/// Flujo neto agregado **por día** en la moneda indicada.
///
/// `por_dia_usuario[]` trae una fila por día, moneda y usuario: se suman los
/// usuarios del mismo día y se descartan las demás monedas.
List<PuntoFlujo> flujoPorDia(
  Map<String, dynamic>? movimientos, {
  required String moneda,
}) {
  final filas = movimientos?['por_dia_usuario'];
  if (filas is! List) return const [];
  final porDia = <DateTime, double>{};
  for (final fila in filas) {
    if (fila is! Map) continue;
    if (monedaNormalizada(fila['moneda']?.toString()) != moneda) continue;
    final dia = DateTime.tryParse((fila['dia'] ?? '').toString().trim());
    if (dia == null) continue;
    final clave = DateTime(dia.year, dia.month, dia.day);
    porDia[clave] = (porDia[clave] ?? 0) + (_num(fila['neto']) ?? 0);
  }
  final dias = porDia.keys.toList()..sort();
  return [for (final d in dias) PuntoFlujo(d, porDia[d]!)];
}

/// Total de entradas y salidas de la ventana, por moneda.
class FlujoTotal {
  final String moneda;
  final double entradas;
  final double salidas;

  const FlujoTotal({
    required this.moneda,
    this.entradas = 0,
    this.salidas = 0,
  });

  double get neto => entradas - salidas;
}

FlujoTotal flujoTotal(Map<String, dynamic>? movimientos, {required String moneda}) {
  final filas = movimientos?['por_dia_usuario'];
  if (filas is! List) return FlujoTotal(moneda: moneda);
  var entradas = 0.0;
  var salidas = 0.0;
  for (final fila in filas) {
    if (fila is! Map) continue;
    if (monedaNormalizada(fila['moneda']?.toString()) != moneda) continue;
    entradas += _num(fila['entradas']) ?? 0;
    salidas += _num(fila['salidas']) ?? 0;
  }
  return FlujoTotal(moneda: moneda, entradas: entradas, salidas: salidas);
}

