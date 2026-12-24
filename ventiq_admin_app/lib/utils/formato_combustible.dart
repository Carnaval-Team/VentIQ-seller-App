/// Formato y periodos de la pestaña Combustibles.
///
/// Funciones puras: ni `build` ni la UI calculan cifras. Los formatos replican
/// los de `compras_widgets.dart` (`#,##0.####` para cantidades y `#,##0.00`
/// para importes) para que una cifra se lea igual en todo el módulo; la app no
/// fija `Intl.defaultLocale`, así que se mantiene el separador que ya usan las
/// demás pantallas.
library;

import 'package:intl/intl.dart';

/// Unidad de los combustibles cuando el producto no la declara.
const String unidadCombustiblePorDefecto = 'L';

/// `fn_combustible_resumen` valora con `precio_promedio` de la presentación
/// base, que en este repo se guarda en USD (ver `inventory_service.dart`
/// al convertir costo a CUP). La RPC no devuelve la divisa, así que se rotula
/// con la misma convención del resto del admin.
const String monedaValorCombustible = 'USD';

final NumberFormat _fmtCantidad = NumberFormat('#,##0.####');
final NumberFormat _fmtImporte = NumberFormat('#,##0.00');
final DateFormat _fmtFecha = DateFormat('dd/MM/yyyy');

/// Unidad a pintar junto a una cantidad de combustible.
String unidadCombustibleDe(String? um) {
  final limpio = (um ?? '').trim();
  return limpio.isEmpty ? unidadCombustiblePorDefecto : limpio;
}

/// `1 800 L` (o la unidad que declare el producto).
String formatearCantidadCombustible(
  num valor, [
  String unidad = unidadCombustiblePorDefecto,
]) {
  final u = unidad.trim();
  final numTexto = _fmtCantidad.format(valor).replaceAll(',', ' ');
  return u.isEmpty ? numTexto : '$numTexto $u';
}

/// `2 520.00 USD`.
String formatearValorCombustible(
  num valor, [
  String moneda = monedaValorCombustible,
]) => '${_fmtImporte.format(valor).replaceAll(',', ' ')} $moneda';

bool _esCero(num valor) => valor.abs() < 0.005;

/// Texto del recuadro ámbar de descuadre, o `null` si cuadra (no se pinta).
String? textoDescuadreCombustible({
  required num descuadre,
  required num stockReal,
  required num existenciaTeorica,
  String unidad = unidadCombustiblePorDefecto,
}) {
  if (_esCero(descuadre)) return null;
  final d = formatearCantidadCombustible(descuadre, unidad);
  final real = formatearCantidadCombustible(stockReal, unidad);
  final teorica = formatearCantidadCombustible(existenciaTeorica, unidad);
  return 'Descuadre de $d: la existencia real ($real) no coincide con la suma '
      'de los isotanques ($teorica).';
}

/// Texto del aviso de ventas sin isotanque, o `null` si no hay ninguna.
String? textoSinAsignarCombustible({
  required num periodo,
  required num total,
  String unidad = unidadCombustiblePorDefecto,
}) {
  if (_esCero(periodo) && _esCero(total)) return null;
  final enPeriodo = formatearCantidadCombustible(periodo, unidad);
  final historico = formatearCantidadCombustible(total, unidad);
  if (_esCero(periodo)) {
    return '$historico vendidos sin isotanque. No se pueden repartir entre '
        'los isotanques.';
  }
  return '$enPeriodo vendidos sin isotanque en el periodo · $historico en '
      'total. No se pueden repartir entre los isotanques.';
}

// ===========================================================================
// Periodo
// ===========================================================================

enum PeriodoCombustible { esteMes, mesAnterior, personalizado }

class RangoCombustible {
  const RangoCombustible({required this.desde, required this.hasta});

  final DateTime desde;
  final DateTime hasta;
}

/// Rango inclusivo por días. El mes en curso es el periodo por defecto.
RangoCombustible rangoDePeriodoCombustible({
  required PeriodoCombustible periodo,
  required DateTime ahora,
  DateTime? inicioPersonalizado,
  DateTime? finPersonalizado,
}) {
  switch (periodo) {
    case PeriodoCombustible.esteMes:
      return RangoCombustible(
        desde: DateTime(ahora.year, ahora.month, 1),
        hasta: DateTime(ahora.year, ahora.month + 1, 0),
      );
    case PeriodoCombustible.mesAnterior:
      return RangoCombustible(
        desde: DateTime(ahora.year, ahora.month - 1, 1),
        hasta: DateTime(ahora.year, ahora.month, 0),
      );
    case PeriodoCombustible.personalizado:
      if (inicioPersonalizado == null || finPersonalizado == null) {
        return rangoDePeriodoCombustible(
          periodo: PeriodoCombustible.esteMes,
          ahora: ahora,
        );
      }
      final desde = DateTime(
        inicioPersonalizado.year,
        inicioPersonalizado.month,
        inicioPersonalizado.day,
      );
      final hasta = DateTime(
        finPersonalizado.year,
        finPersonalizado.month,
        finPersonalizado.day,
      );
      // Un rango invertido no es un error del usuario visible: se normaliza.
      return desde.isAfter(hasta)
          ? RangoCombustible(desde: hasta, hasta: desde)
          : RangoCombustible(desde: desde, hasta: hasta);
  }
}

String etiquetaDePeriodoCombustible(
  PeriodoCombustible periodo, {
  DateTime? inicioPersonalizado,
  DateTime? finPersonalizado,
}) {
  switch (periodo) {
    case PeriodoCombustible.esteMes:
      return 'Este mes';
    case PeriodoCombustible.mesAnterior:
      return 'Mes anterior';
    case PeriodoCombustible.personalizado:
      if (inicioPersonalizado == null || finPersonalizado == null) {
        return 'Rango personalizado';
      }
      return '${_fmtFecha.format(inicioPersonalizado)} – '
          '${_fmtFecha.format(finPersonalizado)}';
  }
}