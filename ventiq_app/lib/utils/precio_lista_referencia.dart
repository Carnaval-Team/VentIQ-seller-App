/// Cálculos **de referencia** de una lista de precios, para Admin Lite.
///
/// El precio que se cobra lo calcula siempre el servidor (D2, D21): el TPV usa
/// el CUP que llega en `fn_lista_precio_tpv`, nunca uno recalculado en el
/// cliente. Lo de aquí es solo para que el editor muestre una referencia y para
/// aplicar el cambio optimista mientras la operación espera en la cola.
///
/// `fn_lista_precio_redondear` (SQL) es la fuente de verdad del redondeo D20;
/// esta función replica sus ramas, incluido el `else` —cualquier método
/// desconocido cae en el entero más cercano, igual que el `case` del SQL—.
library;

const String metodoRedondeoPorDefecto = 'NO_REDONDEAR';

/// Normaliza el método de redondeo de la tienda igual que
/// `fn_lista_precio_metodo`: vacío/NULL → `NO_REDONDEAR`.
String metodoRedondeoLista(String? raw) {
  final limpio = (raw ?? '').trim();
  if (limpio.isEmpty) return metodoRedondeoPorDefecto;
  return limpio.toUpperCase();
}

/// CUP de referencia de un USD de lista (D20).
///
/// Sin tasa devuelve `null`: la tienda no puede vender CUP con precio de lista
/// (D15) y el editor muestra el CUP vacío, no el precio general.
double? cupReferenciaLista({
  required double usd,
  required double? tasa,
  required String? metodo,
}) {
  if (tasa == null || tasa <= 0 || usd <= 0) return null;
  final valor = usd * tasa;
  final m = metodoRedondeoLista(metodo);
  final redondeado = switch (m) {
    'REDONDEAR_POR_DEFECTO' => valor.roundToDouble(),
    'REDONDEAR_POR_EXCESO' => _ceil(valor),
    'REDONDEAR_A_MULT_5_POR_DEFECTO' => (valor / 5).roundToDouble() * 5,
    'REDONDEAR_A_MULT_5_POR_EXCESO' => _ceil(valor / 5) * 5,
    // NO_REDONDEAR y desconocidos: entero más cercano (D20).
    _ => valor.roundToDouble(),
  };
  return _redondear2(redondeado);
}

/// USD nuevo de un ajuste porcentual: `round(usd * (1 + p/100), 2)`.
///
/// Es la misma fórmula de `fn_lista_precio_ajuste_porcentaje`; el servidor
/// vuelve a validar el lote completo y rechaza cualquier resultado `<= 0`.
double? ajusteUsdPorcentaje(double? usd, double porcentaje) {
  if (usd == null) return null;
  if (porcentaje.isNaN || porcentaje.isInfinite) return null;
  return _redondear2(usd * (1 + porcentaje / 100));
}

/// `true` si el ajuste es aplicable sin que el lote quede inválido.
///
/// El servidor rechaza `p <= -100` o cualquier resultado `<= 0` (S15). El
/// cliente lo comprueba antes de encolar para no dejar una operación que va a
/// fallar siempre.
bool ajustePorcentajeValido(double porcentaje, Iterable<double> usds) {
  if (porcentaje.isNaN || porcentaje.isInfinite) return false;
  if (porcentaje <= -100) return false;
  if (usds.isEmpty) return false;
  for (final usd in usds) {
    final nuevo = ajusteUsdPorcentaje(usd, porcentaje);
    if (nuevo == null || nuevo <= 0) return false;
  }
  return true;
}

double _ceil(double v) {
  final truncado = v.truncateToDouble();
  return v > truncado ? truncado + 1 : truncado;
}

double _redondear2(double v) => (v * 100).roundToDouble() / 100;
