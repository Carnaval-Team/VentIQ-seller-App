import 'sales.dart';

/// Tarjeta del tab TPVs: una persona y los turnos del período que la componen.
///
/// La RPC sigue devolviendo una fila por turno. Con un solo turno [resumen] es
/// ese turno. Con varios, [resumen] suma importes dentro de cada divisa y no
/// representa un turno concreto (`idTurno` queda vacío): los botones del
/// resumen tienen que usar [turnos] y [ordenCaeEnAlgunTurno], nunca un rango
/// estirado de la primera apertura al último cierre.
class ResumenTpvUsuario {
  final List<SalesVendorReport> turnos;
  final SalesVendorReport resumen;

  const ResumenTpvUsuario({required this.turnos, required this.resumen});

  bool get variosTurnos => turnos.length > 1;

  int get turnosAbiertos => turnos.where((turno) => turno.turnoAbierto).length;

  /// TPV distintos, en el orden en que aparecen los turnos.
  List<String> get nombresTpv {
    final nombres = <String>[];
    for (final turno in turnos) {
      final propio = (turno.tpvNombre ?? '').trim();
      final etiqueta = propio.isNotEmpty
          ? propio
          : (turno.idTpv != null ? 'TPV #${turno.idTpv}' : '');
      if (etiqueta.isEmpty || nombres.contains(etiqueta)) continue;
      nombres.add(etiqueta);
    }
    return nombres;
  }
}

/// Agrupa por `uuid_usuario` conservando el orden de la primera aparición.
/// Dentro de cada persona los turnos quedan de la apertura más antigua a la
/// más reciente.
List<ResumenTpvUsuario> agruparReportesTpvPorUsuario(
  List<SalesVendorReport> reportes,
) {
  final orden = <String>[];
  final grupos = <String, List<SalesVendorReport>>{};
  for (final reporte in reportes) {
    final lista = grupos.putIfAbsent(reporte.uuidUsuario, () {
      orden.add(reporte.uuidUsuario);
      return <SalesVendorReport>[];
    });
    lista.add(reporte);
  }

  return [for (final uuid in orden) _resumenDe(uuid, grupos[uuid]!)];
}

ResumenTpvUsuario _resumenDe(String uuid, List<SalesVendorReport> turnos) {
  final ordenados = [...turnos]
    ..sort((a, b) => _marcaApertura(a).compareTo(_marcaApertura(b)));
  if (ordenados.length == 1) {
    return ResumenTpvUsuario(turnos: ordenados, resumen: ordenados.single);
  }
  return ResumenTpvUsuario(
    turnos: ordenados,
    resumen: _sumarTurnos(uuid, ordenados),
  );
}

DateTime _marcaApertura(SalesVendorReport turno) =>
    turno.fechaApertura ?? turno.primeraVenta;

SalesVendorReport _sumarTurnos(String uuid, List<SalesVendorReport> turnos) {
  final primero = turnos.first;
  final conVentas = turnos.where((turno) => turno.totalVentas > 0).toList();
  final fechasVenta = conVentas.isEmpty ? turnos : conVentas;
  final algunoAbierto = turnos.any((turno) => turno.turnoAbierto);
  final aperturas = turnos.map(_marcaApertura);
  final apertura = aperturas.reduce((a, b) => a.isBefore(b) ? a : b);
  final DateTime? cierre = algunoAbierto
      ? null
      : turnos
            .map((turno) => turno.fechaCierre ?? turno.ultimaVenta)
            .reduce((a, b) => a.isAfter(b) ? a : b);

  double suma(double Function(SalesVendorReport turno) campo) =>
      turnos.fold<double>(0, (total, turno) => total + campo(turno));

  double? totalBase;
  if (turnos.every((turno) => turno.totalBase != null)) {
    totalBase = suma((turno) => turno.totalBase!);
  }

  return SalesVendorReport(
    uuidUsuario: uuid,
    nombres: primero.nombres,
    apellidos: primero.apellidos,
    nombreCompleto: primero.nombreCompleto,
    totalVentas: turnos.fold<int>(
      0,
      (total, turno) => total + turno.totalVentas,
    ),
    totalProductosVendidos: suma((turno) => turno.totalProductosVendidos),
    totalDineroEfectivo: suma((turno) => turno.totalDineroEfectivo),
    totalDineroTransferencia: suma((turno) => turno.totalDineroTransferencia),
    totalDineroGeneral: suma((turno) => turno.totalDineroGeneral),
    totalImporteVentas: suma((turno) => turno.totalImporteVentas),
    // El mismo producto en dos turnos cuenta dos veces. El dato exacto vive
    // en cada turno; el resumen no tiene el conjunto de productos.
    productosDiferentesVendidos: turnos.fold<int>(
      0,
      (total, turno) => total + turno.productosDiferentesVendidos,
    ),
    primeraVenta: fechasVenta
        .map((turno) => turno.primeraVenta)
        .reduce((a, b) => a.isBefore(b) ? a : b),
    ultimaVenta: fechasVenta
        .map((turno) => turno.ultimaVenta)
        .reduce((a, b) => a.isAfter(b) ? a : b),
    totalEgresos: suma((turno) => turno.totalEgresos),
    egresosPorMoneda: _sumarImportes(
      turnos.map((turno) => turno.egresosPorMoneda),
    ),
    estadoTurno: algunoAbierto ? 1 : primero.estadoTurno,
    fechaApertura: apertura,
    fechaCierre: cierre,
    desgloseMonedas: _sumarDesglose(
      turnos.expand((turno) => turno.desgloseMonedas),
    ),
    totalBase: totalBase,
  );
}

Map<String, double> _sumarImportes(Iterable<Map<String, double>> mapas) {
  final totales = <String, double>{};
  for (final mapa in mapas) {
    for (final entrada in mapa.entries) {
      final moneda = entrada.key.trim().toUpperCase();
      if (moneda.isEmpty) continue;
      totales[moneda] = (totales[moneda] ?? 0) + entrada.value;
    }
  }
  return totales;
}

/// Suma filas de la misma divisa. El nativo no se mezcla con otra moneda;
/// `importeConsolidado` sí, porque ya está en la divisa de consolidación.
List<VentasPorMoneda> _sumarDesglose(Iterable<VentasPorMoneda> filas) {
  final porMoneda = <String, _AcumuladoMoneda>{};
  final orden = <String>[];
  for (final fila in filas) {
    final moneda = fila.moneda.trim().toUpperCase();
    if (moneda.isEmpty) continue;
    final acumulado = porMoneda.putIfAbsent(moneda, () {
      orden.add(moneda);
      return _AcumuladoMoneda(fila.monedaConsolidacion);
    });
    acumulado.sumar(fila);
  }
  return [for (final moneda in orden) porMoneda[moneda]!.fila(moneda)];
}

class _AcumuladoMoneda {
  String monedaConsolidacion;
  int operaciones = 0;
  double importeNativo = 0;
  double importeBase = 0;
  double efectivoNativo = 0;
  double digitalNativo = 0;
  double importeConsolidado = 0;

  _AcumuladoMoneda(this.monedaConsolidacion);

  void sumar(VentasPorMoneda fila) {
    final consolidacion = fila.monedaConsolidacion.trim().toUpperCase();
    if (monedaConsolidacion.trim().isEmpty && consolidacion.isNotEmpty) {
      monedaConsolidacion = consolidacion;
    }
    operaciones += fila.operaciones;
    importeNativo += fila.importeNativo;
    importeBase += fila.importeBase;
    efectivoNativo += fila.efectivoNativo;
    digitalNativo += fila.digitalNativo;
    importeConsolidado += fila.importeConsolidado;
  }

  VentasPorMoneda fila(String moneda) {
    final tasa = importeNativo > 0 ? importeBase / importeNativo : 0.0;
    return VentasPorMoneda(
      moneda: moneda,
      operaciones: operaciones,
      importeNativo: importeNativo,
      importeBase: importeBase,
      efectivoNativo: efectivoNativo,
      digitalNativo: digitalNativo,
      tasaPromedio: tasa,
      monedaConsolidacion: monedaConsolidacion.trim().toUpperCase(),
      importeConsolidado: importeConsolidado,
    );
  }
}

/// ¿La orden cae en alguno de [turnos]? Cada turno se juzga con su propio
/// rango. Un id entre el cierre de uno y la apertura del siguiente no entra.
bool ordenCaeEnAlgunTurno({
  required int idOperacion,
  required DateTime fechaOperacion,
  required int idTpv,
  required List<SalesVendorReport> turnos,
  Map<int, RangoOperacionesTurno?> rangosPorTurno = const {},
}) {
  for (final turno in turnos) {
    final idTurno = turno.idTurno;
    final rango = idTurno == null ? null : rangosPorTurno[idTurno];
    final pertenece = ordenPerteneceATurno(
      idOperacion: idOperacion,
      fechaOperacion: fechaOperacion,
      inicio: turno.periodoInicio,
      fin: turno.periodoFin,
      turnoAbierto: turno.turnoAbierto,
      rango: rango,
    );
    if (!pertenece) continue;
    final tpv = turno.idTpv;
    if (tpv != null && tpv > 0 && idTpv != tpv) continue;
    return true;
  }
  return false;
}

/// Une las entregas ya cargadas por turno. Un mismo id no se repite.
List<CashDelivery> unirEntregasDeTurnos(Iterable<CashDelivery> entregas) {
  final vistos = <int>{};
  final salida = <CashDelivery>[];
  for (final entrega in entregas) {
    if (entrega.id != 0 && !vistos.add(entrega.id)) continue;
    salida.add(entrega);
  }
  return salida;
}
