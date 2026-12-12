/// Cálculos puros de «Listas de precios por TPV» (fase F3 del admin).
///
/// Replica del lado del cliente **solo** lo que el servidor expone como
/// contrato:
///  - `fn_lista_precio_redondear(p_valor, p_metodo)` (contrato §2, D20), que se
///    usa para el **CUP de referencia** del editor mientras se teclea el USD;
///  - `round(usd * (1 + p/100), 2)` de `fn_lista_precio_ajuste_porcentaje`, para
///    la **vista previa** del ajuste masivo antes de confirmar (S14/S15).
///
/// El CUP que se cobra nunca sale de aquí: llega calculado por el servidor.
library;

import 'package:intl/intl.dart';

import '../models/price_list.dart';

/// Formato de importes usado en las pantallas nuevas (miles + 2 decimales).
final NumberFormat formatoMonto = NumberFormat('#,##0.00', 'en_US');

/// Redondeo a 2 decimales como `round(x, 2)` de PostgreSQL.
double redondear2(double valor) => (valor * 100).roundToDouble() / 100;

/// CUP de referencia de una lista (D20).
///
/// Réplica exacta de `public.fn_lista_precio_redondear`: con `NO_REDONDEAR`
/// (y con cualquier método desconocido) redondea al entero más cercano, a
/// diferencia del precio general. Devuelve `null` si la tienda no tiene tasa
/// vigente (D15): un CUP inventado sería peor que no mostrar nada.
double? cupListaReferencia({
  required double usd,
  required double? tasa,
  required String metodo,
}) {
  if (tasa == null) return null;
  if (usd <= 0) return null;

  final valor = usd * tasa;
  final switch_ = (metodo).trim().toUpperCase();
  final double redondeado;
  switch (switch_) {
    case 'REDONDEAR_POR_EXCESO':
      redondeado = valor.ceilToDouble();
    case 'REDONDEAR_A_MULT_5_POR_DEFECTO':
      redondeado = (valor / 5).round() * 5.0;
    case 'REDONDEAR_A_MULT_5_POR_EXCESO':
      redondeado = (valor / 5).ceil() * 5.0;
    case 'REDONDEAR_POR_DEFECTO':
    default:
      // `NO_REDONDEAR`, vacío y desconocidos: entero más cercano (D20).
      redondeado = valor.roundToDouble();
  }
  return redondear2(redondeado);
}

/// Etiqueta del método de redondeo para el editor y el historial.
String etiquetaMetodoRedondeo(String metodo) {
  switch (metodo.trim().toUpperCase()) {
    case 'REDONDEAR_POR_DEFECTO':
      return 'Entero más cercano';
    case 'REDONDEAR_POR_EXCESO':
      return 'Entero por exceso';
    case 'REDONDEAR_A_MULT_5_POR_DEFECTO':
      return 'Múltiplo de 5 más cercano';
    case 'REDONDEAR_A_MULT_5_POR_EXCESO':
      return 'Múltiplo de 5 por exceso';
    case 'NO_REDONDEAR':
    default:
      return 'Entero más cercano (lista)';
  }
}

/// Fila de la vista previa del ajuste porcentual.
class PriceListAjusteFila {
  final PriceListItem item;
  final double usdNuevo;

  const PriceListAjusteFila({required this.item, required this.usdNuevo});

  /// El servidor rechaza el lote completo si un precio queda `<= 0` (S15).
  bool get valido => usdNuevo > 0 && !usdNuevo.isNaN;

  double get diferencia => usdNuevo - item.usd;
}

/// Vista previa de `fn_lista_precio_ajuste_porcentaje` antes de confirmar.
class PriceListAjustePreview {
  final double porcentaje;
  final List<PriceListAjusteFila> filas;

  /// Motivo por el que el servidor rechazaría el lote completo.
  final String? error;

  const PriceListAjustePreview({
    required this.porcentaje,
    required this.filas,
    this.error,
  });

  bool get hayFilas => filas.isNotEmpty;
  bool get hayInvalidas => filas.any((fila) => !fila.valido);
  bool get puedeConfirmar => error == null && hayFilas && !hayInvalidas;
  int get afectados => filas.length;
  int get conCambio => filas.where((fila) => fila.diferencia.abs() > 0.000001).length;

  /// Solo se muestran las filas que cambian, para no pintar miles de iguales.
  List<PriceListAjusteFila> get filasVisibles => filas
      .where((fila) => fila.diferencia.abs() > 0.000001 || !fila.valido)
      .toList(growable: false);
}

/// Calcula la vista previa del ajuste sin tocar datos.
///
/// [porcentaje] puede ser negativo (descuento). Se rechaza `<= -100` igual que
/// la RPC: dejaría precios en cero o negativos.
PriceListAjustePreview previsualizarAjustePorcentaje(
  Iterable<PriceListItem> items,
  double porcentaje,
) {
  if (porcentaje.isNaN || porcentaje.isInfinite) {
    return PriceListAjustePreview(
      porcentaje: porcentaje,
      filas: const [],
      error: 'El porcentaje no es un número válido.',
    );
  }
  if (porcentaje <= -100) {
    return PriceListAjustePreview(
      porcentaje: porcentaje,
      filas: const [],
      error: 'Un ajuste de -100 % o menor dejaría los precios en cero.',
    );
  }
  final filas = <PriceListAjusteFila>[];
  for (final item in items) {
    filas.add(
      PriceListAjusteFila(
        item: item,
        usdNuevo: redondear2(item.usd * (1 + porcentaje / 100)),
      ),
    );
  }
  return PriceListAjustePreview(porcentaje: porcentaje, filas: filas);
}

/// Filtra los eventos de la página cargada por usuario y por TPV.
///
/// `fn_lista_precio_historial` no acepta `id_tpv` ni usuario, así que estos dos
/// filtros se aplican sobre la página ya traída; el producto y las fechas sí se
/// filtran en el servidor. La pantalla lo dice explícitamente.
List<PriceListEvent> filtrarEventos(
  Iterable<PriceListEvent> eventos, {
  String? uuidUsuario,
  int? idTpv,
}) {
  final usuario = (uuidUsuario ?? '').trim().toLowerCase();
  return eventos.where((evento) {
    if (usuario.isNotEmpty &&
        !(evento.uuidUsuario ?? '').toLowerCase().contains(usuario)) {
      return false;
    }
    if (idTpv != null && evento.idTpv != idTpv) return false;
    return true;
  }).toList(growable: false);
}

/// Agrupa los eventos del historial por `id_lote` conservando el orden de
/// llegada (que ya viene de más reciente a más antiguo).
///
/// Un evento sin lote queda como grupo propio con [PriceListEventLote.idLote]
/// nulo, para no perderlo ni mezclarlo con otros lotes.
List<PriceListEventLote> agruparEventosPorLote(
  Iterable<PriceListEvent> eventos,
) {
  final grupos = <String, List<PriceListEvent>>{};
  final orden = <String>[];
  final sinLote = <PriceListEvent>[];

  for (final evento in eventos) {
    final lote = evento.idLote;
    if (lote == null || lote.isEmpty) {
      sinLote.add(evento);
      continue;
    }
    if (!grupos.containsKey(lote)) {
      grupos[lote] = <PriceListEvent>[];
      orden.add(lote);
    }
    grupos[lote]!.add(evento);
  }

  final resultado = <PriceListEventLote>[
    for (final lote in orden)
      PriceListEventLote(idLote: lote, eventos: List.unmodifiable(grupos[lote]!)),
    for (final evento in sinLote)
      PriceListEventLote(idLote: null, eventos: [evento]),
  ];
  return List.unmodifiable(resultado);
}
