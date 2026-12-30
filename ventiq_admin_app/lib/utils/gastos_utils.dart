import 'package:intl/intl.dart';

/// Plan y cálculo del módulo de Gastos (fase 2 del plan de Finanzas).
/// Funciones puras para poder probarlas sin Supabase.

enum GastosPeriodoPreset {
  todo,
  hoy,
  semana,
  mes,
  trimestre,
  semestre,
  anio,
  personalizado,
}

String etiquetaPreset(GastosPeriodoPreset preset) {
  switch (preset) {
    case GastosPeriodoPreset.todo:
      return 'Todo el historial';
    case GastosPeriodoPreset.hoy:
      return 'Hoy';
    case GastosPeriodoPreset.semana:
      return 'Esta semana';
    case GastosPeriodoPreset.mes:
      return 'Este mes';
    case GastosPeriodoPreset.trimestre:
      return 'Este trimestre';
    case GastosPeriodoPreset.semestre:
      return 'Este semestre';
    case GastosPeriodoPreset.anio:
      return 'Este año';
    case GastosPeriodoPreset.personalizado:
      return 'Personalizado';
  }
}

class GastosRango {
  final DateTime? desde;
  final DateTime? hasta;

  const GastosRango({this.desde, this.hasta});

  bool get valido =>
      (desde == null && hasta == null) ||
      (desde != null && hasta != null && !desde!.isAfter(hasta!));
}

DateTime soloFecha(DateTime d) => DateTime(d.year, d.month, d.day);

/// Rango inclusivo de fechas para el filtro. Los presets van del inicio del
/// periodo hasta hoy, para no ocultar el día en curso.
GastosRango rangoGastos(
  GastosPeriodoPreset preset,
  DateTime ahora, {
  DateTime? desde,
  DateTime? hasta,
}) {
  final hoy = soloFecha(ahora);
  switch (preset) {
    case GastosPeriodoPreset.todo:
      return const GastosRango();
    case GastosPeriodoPreset.hoy:
      return GastosRango(desde: hoy, hasta: hoy);
    case GastosPeriodoPreset.semana:
      final lunes = hoy.subtract(Duration(days: hoy.weekday - 1));
      return GastosRango(desde: lunes, hasta: hoy);
    case GastosPeriodoPreset.mes:
      return GastosRango(desde: DateTime(hoy.year, hoy.month, 1), hasta: hoy);
    case GastosPeriodoPreset.trimestre:
      final primerMes = ((hoy.month - 1) ~/ 3) * 3 + 1;
      return GastosRango(
        desde: DateTime(hoy.year, primerMes, 1),
        hasta: hoy,
      );
    case GastosPeriodoPreset.semestre:
      final primerMes = hoy.month <= 6 ? 1 : 7;
      return GastosRango(
        desde: DateTime(hoy.year, primerMes, 1),
        hasta: hoy,
      );
    case GastosPeriodoPreset.anio:
      return GastosRango(desde: DateTime(hoy.year, 1, 1), hasta: hoy);
    case GastosPeriodoPreset.personalizado:
      final d = desde == null ? null : soloFecha(desde);
      final h = hasta == null ? null : soloFecha(hasta);
      return GastosRango(desde: d, hasta: h);
  }
}

String fechaIso(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

final NumberFormat _numero = NumberFormat('#,##0.00', 'en_US');
final DateFormat _fecha = DateFormat('dd/MM/yyyy');

String formatoNumero(num? valor) => _numero.format(valor ?? 0);

String formatoMonto(num? valor, String? moneda) {
  final m = (moneda ?? '').trim();
  final n = formatoNumero(valor);
  return m.isEmpty ? n : '$m $n';
}

String formatoFechaGasto(String? valor) {
  final texto = (valor ?? '').trim();
  if (texto.isEmpty) return '';
  final d = DateTime.tryParse(texto);
  if (d == null) return texto;
  return _fecha.format(d);
}

const Map<String, String> kEtiquetasNaturaleza = {
  'depreciacion': 'Depreciación y amortización',
  'materiales': 'Materias primas y materiales',
  'personal': 'Personal',
  'transporte': 'Transporte',
  'publicidad': 'Publicidad',
  'otros': 'Otros',
};

const Map<String, String> kEtiquetasFuncion = {
  'costo_ventas': 'Costo de ventas',
  'venta': 'Distribución y venta',
  'administracion': 'Administración',
  'otros': 'Otros',
};

const Map<String, String> kEtiquetasRelacion = {
  'operativo': 'Operativo',
  'no_operativo': 'No operativo',
};

const Map<String, String> kEtiquetasComportamiento = {
  'fijo': 'Fijo',
  'variable': 'Variable',
};

const Map<String, String> kEtiquetasOrigen = {
  'egreso_tpv': 'Egreso del TPV',
  'fondo_caja': 'Fondo de Caja',
  'fondo_inversion': 'Fondo de Inversión',
  'sin_salida': 'Sin salida de dinero',
};

const Map<String, String> kEtiquetasEstado = {
  'confirmado': 'Confirmado',
  'pendiente_aprobacion': 'Pendiente de aprobación',
  'anulado': 'Anulado',
};

const Map<String, String> kEtiquetasClasificacionSalida = {
  'gasto': 'Gasto',
  'traslado': 'Traslado de dinero',
  'divisa': 'Compra de divisa',
  'mercancia': 'Compra de mercancía',
  'ajuste_cobro': 'Ajuste de cobro',
  'otro': 'Otro',
  'pendiente': 'Pendiente',
};

String etiquetaNaturaleza(String? v) =>
    kEtiquetasNaturaleza[v] ?? '—';
String etiquetaFuncion(String? v) => kEtiquetasFuncion[v] ?? '—';
String etiquetaRelacion(String? v) => kEtiquetasRelacion[v] ?? '—';
String etiquetaComportamiento(String? v) =>
    kEtiquetasComportamiento[v] ?? '—';
String etiquetaOrigen(String? v) => kEtiquetasOrigen[v] ?? '—';
String etiquetaEstado(String? v) => kEtiquetasEstado[v] ?? '—';
String etiquetaClasificacionSalida(String? v) =>
    kEtiquetasClasificacionSalida[v] ?? '—';

/// Solo subcategorías: la categoría principal nunca es un valor seleccionable
/// (G6: el alta antigua guardaba la subcategoría 1 al elegir `cat_N`).
Map<String, dynamic> dimensionesDeSubcategoria(Map<String, dynamic> sub) {
  final dims = <String, dynamic>{};
  for (final k in const [
    'naturaleza',
    'funcion',
    'relacion_operacion',
    'comportamiento',
  ]) {
    final v = sub[k];
    if (v is String && v.isNotEmpty) dims[k] = v;
  }
  return dims;
}

Map<String, dynamic>? construirDimensionesFiltro({
  String? naturaleza,
  String? funcion,
  String? relacionOperacion,
  String? comportamiento,
}) {
  final dims = <String, dynamic>{};
  if (naturaleza != null && naturaleza.isNotEmpty) {
    dims['naturaleza'] = naturaleza;
  }
  if (funcion != null && funcion.isNotEmpty) dims['funcion'] = funcion;
  if (relacionOperacion != null && relacionOperacion.isNotEmpty) {
    dims['relacion_operacion'] = relacionOperacion;
  }
  if (comportamiento != null && comportamiento.isNotEmpty) {
    dims['comportamiento'] = comportamiento;
  }
  return dims.isEmpty ? null : dims;
}

class ImporteParseado {
  final num? valor;
  final String? error;

  const ImporteParseado.ok(this.valor) : error = null;
  const ImporteParseado.error(this.error) : valor = null;
}

/// Acepta coma o punto como separador decimal y como máximo dos decimales.
ImporteParseado parsearImporte(String texto) {
  var t = texto.trim();
  if (t.isEmpty) return const ImporteParseado.error('Indique el importe');
  if (t.contains(',') && t.contains('.')) {
    return const ImporteParseado.error(
      'Use un solo separador decimal (punto o coma)',
    );
  }
  t = t.replaceAll(',', '.');
  if (!RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(t)) {
    return const ImporteParseado.error(
      'Importe inválido: use un número positivo con hasta dos decimales',
    );
  }
  final valor = num.tryParse(t);
  if (valor == null || valor <= 0) {
    return const ImporteParseado.error('El importe debe ser mayor que cero');
  }
  if (valor > 999999999999.99) {
    return const ImporteParseado.error('El importe es demasiado grande');
  }
  return ImporteParseado.ok(valor);
}

String? validarDescripcion(String texto) =>
    texto.trim().isEmpty ? 'La descripción es obligatoria' : null;

String? validarMotivoAnulacion(String texto) =>
    texto.trim().length < 3
        ? 'Indique el motivo de la anulación (mínimo 3 caracteres)'
        : null;

/// Suma el equivalente CUP de los totales que devuelve `fn_gasto_listar`.
num totalCupDeRespuesta(Map<String, dynamic> respuesta) {
  final v = respuesta['total_cup'];
  if (v is num) return v;
  if (v is String) return num.tryParse(v) ?? 0;
  return 0;
}

List<Map<String, dynamic>> porMonedaDeRespuesta(
  Map<String, dynamic> respuesta,
) {
  final raw = respuesta['por_moneda'];
  if (raw is! List) return const [];
  return raw
      .whereType<Map>()
      .map((e) => Map<String, dynamic>.from(e))
      .toList(growable: false);
}

List<Map<String, dynamic>> itemsDeRespuesta(Map<String, dynamic> respuesta) {
  final raw = respuesta['items'];
  if (raw is! List) return const [];
  return raw
      .whereType<Map>()
      .map((e) => Map<String, dynamic>.from(e))
      .toList(growable: false);
}
