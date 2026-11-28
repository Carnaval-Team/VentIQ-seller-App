/// Decisiones puras de la liquidación por isotanque (fase 7).
///
/// Nada de red ni de widgets: aquí viven la agrupación de pagos, el payload de
/// `p_detalle` que espera `fn_fdi_crear_liquidacion_combustible`, la traducción
/// de los motivos con los que el preview rechaza un tanque y la decisión de
/// habilitar el botón. Así se prueba sin Supabase y la UI no repite reglas.
///
/// El importe de la liquidación por isotanque viaja en **CUP**: el preview
/// devuelve `venta_total`, `costo_total` y `ganancia` ya convertidos
/// (`venta_cup`/`costo_cup`).
library;

import '../models/combustible_liquidacion.dart';
import 'formato_combustible.dart';

/// Moneda de las cifras del preview y de la liquidación por isotanque.
const String monedaLiquidacionCombustible = 'CUP';

double _r2(double valor) => double.parse(valor.toStringAsFixed(2));

// ===========================================================================
// Pagos de las órdenes del isotanque
// ===========================================================================

/// Un medio de pago con su moneda y lo vendido en el tanque.
///
/// [monto] es el importe **nativo** (lo que exige el detalle del RPC);
/// [montoCup] su equivalente para repartir la ganancia, que el servidor calcula
/// en CUP.
class CombustiblePagoMedio {
  final int idMedioPago;
  final String moneda;
  final String medio;
  final double monto;
  final double montoCup;

  const CombustiblePagoMedio({
    required this.idMedioPago,
    required this.moneda,
    this.medio = '',
    required this.monto,
    required this.montoCup,
  });

  /// `Efectivo (CUP)`, sin inventar el nombre del medio si no se conoce.
  String get etiqueta {
    final nombre = medio.trim().isEmpty ? 'Medio $idMedioPago' : medio.trim();
    return moneda.trim().isEmpty ? nombre : '$nombre ($moneda)';
  }
}

/// Agrupa las filas crudas de `app_dat_pago_venta` por medio y moneda.
///
/// Es el mismo `GROUP BY pv.id_medio_pago, moneda` que hace el RPC antes de
/// insertar el detalle: si el cliente agrupara distinto, el servidor rechazaría
/// la fila («Detalle con medio/moneda sin ventas en el tanque»).
///
/// [medios] traduce `id_medio_pago` a su denominación (solo para mostrar).
List<CombustiblePagoMedio> agruparPagosLiquidacionCombustible(
  Iterable<Map<String, dynamic>> filas, {
  Map<int, String> medios = const {},
}) {
  final agrupados = <String, CombustiblePagoMedio>{};
  for (final fila in filas) {
    final idMedio = _entero(fila['id_medio_pago']);
    final moneda = _moneda(fila['moneda']);
    final monto = _num(fila['monto']);
    final montoCup = fila['monto_cup_equivalente'] == null
        ? monto
        : _num(fila['monto_cup_equivalente']);
    final clave = '$idMedio|$moneda';
    final existente = agrupados[clave];
    agrupados[clave] = existente == null
        ? CombustiblePagoMedio(
            idMedioPago: idMedio,
            moneda: moneda,
            medio: medios[idMedio] ?? '',
            monto: monto,
            montoCup: montoCup,
          )
        : CombustiblePagoMedio(
            idMedioPago: idMedio,
            moneda: moneda,
            medio: existente.medio,
            monto: existente.monto + monto,
            montoCup: existente.montoCup + montoCup,
          );
  }
  final lista = agrupados.values.toList(growable: false)
    ..sort((a, b) {
      final porMedio = a.idMedioPago.compareTo(b.idMedioPago);
      return porMedio != 0 ? porMedio : a.moneda.compareTo(b.moneda);
    });
  return List.unmodifiable(lista);
}

// ===========================================================================
// Destino del dinero
// ===========================================================================

/// Qué se hace con la ganancia del isotanque al liquidar.
enum RepartoLiquidacionCombustible {
  /// Todo el importe vendido se deposita en la cuenta del fondo.
  todoAlFondo,

  /// La ganancia se retira (se reparte a los inversores) y del resto se deposita
  /// el costo. Solo el dueño; el servidor responde `SOLO_DUENO` si no lo es.
  retirarGanancia,
}

/// `p_detalle` para `fn_fdi_crear_liquidacion_combustible`.
///
/// Una fila por `(id_medio_pago, moneda)` con los mismos importes nativos que
/// agrupa el servidor:
/// - **Todo al fondo**: `monto_ganancia_retirada = 0` y todo el vendido como
///   `monto_inversion` (queda depositado en la cuenta del fondo).
/// - **Retirar la ganancia**: la ganancia en CUP se reparte entre los medios en
///   proporción a su venta equivalente, se convierte a la moneda de cada medio
///   con su propia tasa (`monto_cup / monto`) y se acota a lo vendido en ese
///   medio, que es el máximo que acepta la RPC.
List<Map<String, dynamic>> construirDetalleLiquidacionCombustible({
  required RepartoLiquidacionCombustible reparto,
  required List<CombustiblePagoMedio> pagos,
  required double gananciaCup,
  required double ventaCup,
}) {
  if (pagos.isEmpty) return const [];

  final totalCup = ventaCup > 0
      ? ventaCup
      : pagos.fold<double>(0, (suma, pago) => suma + pago.montoCup);
  final todoAlFondo =
      reparto == RepartoLiquidacionCombustible.todoAlFondo || gananciaCup <= 0;

  final detalle = <Map<String, dynamic>>[];
  for (final pago in pagos) {
    if (todoAlFondo) {
      final inversion = _r2(pago.monto);
      detalle.add({
        'id_medio_pago': pago.idMedioPago,
        'moneda': pago.moneda,
        'monto_ganancia_retirada': 0.0,
        'monto_inversion': inversion,
        'depositar_inversion': inversion > 0,
      });
      continue;
    }

    final proporcion = totalCup > 0 ? pago.montoCup / totalCup : 0.0;
    final tasa = (pago.monto > 0 && pago.montoCup > 0)
        ? pago.montoCup / pago.monto
        : 1.0;
    var retirada = _r2((gananciaCup * proporcion) / tasa);
    if (retirada < 0) retirada = 0;
    if (retirada > pago.monto) retirada = _r2(pago.monto);
    final inversion = _r2(pago.monto - retirada);
    detalle.add({
      'id_medio_pago': pago.idMedioPago,
      'moneda': pago.moneda,
      'monto_ganancia_retirada': retirada,
      'monto_inversion': inversion,
      'depositar_inversion': inversion > 0,
    });
  }
  return List.unmodifiable(detalle);
}

/// Ganancia que se retiraría con este reparto y estos medios (para mostrarla
/// antes de confirmar). Se expresa en CUP, igual que el preview.
double gananciaRetiradaLiquidacion({
  required RepartoLiquidacionCombustible reparto,
  required List<CombustiblePagoMedio> pagos,
  required double gananciaCup,
}) {
  if (reparto == RepartoLiquidacionCombustible.todoAlFondo) return 0;
  return gananciaCup > 0 ? _r2(gananciaCup) : 0;
}

// ===========================================================================
// Estado del botón «Liquidar»
// ===========================================================================

/// Lo que se sabe de la liquidación de un isotanque concreto.
///
/// [preview] `null` con [error] significa «no se pudo comprobar»: no es lo mismo
/// que «no se puede liquidar», y la UI no debe presentarlo como un bloqueo
/// definitivo.
class EstadoLiquidacionIsotanque {
  const EstadoLiquidacionIsotanque({
    required this.isotanque,
    this.preview,
    this.error,
  });

  final String isotanque;
  final CombustibleLiquidacionPreview? preview;
  final String? error;

  bool get comprobado => preview != null;

  bool get puedeLiquidar => preview?.puedeLiquidar ?? false;

  int get yaLiquidadas => preview?.ordenesYaLiquidadas.length ?? 0;

  int get ventasMixtas => preview?.ventasMixtas.length ?? 0;
}

/// Resultado de decidir el botón «Liquidar» de una tarjeta de producto.
class DecisionLiquidacionCombustible {
  const DecisionLiquidacionCombustible({
    required this.habilitado,
    this.motivo,
    this.isotanques = const [],
  });

  /// Se puede abrir el diálogo (aunque al abrirlo el servidor vuelva a validar).
  final bool habilitado;

  /// Por qué no se puede, en lenguaje de cliente final. Nunca un código.
  final String? motivo;

  /// Isotanques que hoy tienen ventas pendientes de liquidar.
  final List<String> isotanques;
}

/// ¿Se habilita «Liquidar» para este producto y por qué no?
///
/// Reglas, en orden:
/// 1. Sin permisos resueltos o sin rol de liquidación: deshabilitado con motivo.
/// 2. Sin isotanques: no hay nada que liquidar.
/// 3. Algún isotanque con `puede_liquidar`: habilitado (el diálogo preguntará
///    cuál si hay varios).
/// 4. Previews aún cargando: deshabilitado («comprobando»), no un botón muerto.
/// 5. Algún preview falló: habilitado para que el diálogo explique el fallo real.
/// 6. Todos comprobados y ninguno liquidable: deshabilitado con el motivo
///    traducido de cada isotanque.
DecisionLiquidacionCombustible decidirLiquidacionCombustible({
  required bool permisosListos,
  required bool puedeLiquidarRol,
  required List<EstadoLiquidacionIsotanque> estados,
  bool comprobando = false,
}) {
  if (!permisosListos) {
    return const DecisionLiquidacionCombustible(
      habilitado: false,
      motivo: 'Comprobando tus permisos para liquidar...',
    );
  }
  if (!puedeLiquidarRol) {
    return const DecisionLiquidacionCombustible(
      habilitado: false,
      motivo: 'Liquidar necesita rol de gerente, dueño o superadministrador.',
    );
  }
  if (estados.isEmpty) {
    return const DecisionLiquidacionCombustible(
      habilitado: false,
      motivo: 'Este combustible todavía no tiene operaciones en un isotanque.',
    );
  }

  final liquidables = [
    for (final estado in estados)
      if (estado.puedeLiquidar) estado.isotanque,
  ];
  if (liquidables.isNotEmpty) {
    return DecisionLiquidacionCombustible(
      habilitado: true,
      isotanques: List.unmodifiable(liquidables),
    );
  }

  if (comprobando && !estados.any((estado) => estado.comprobado)) {
    return const DecisionLiquidacionCombustible(
      habilitado: false,
      motivo: 'Comprobando si hay ventas por liquidar en el periodo...',
    );
  }

  if (estados.any((estado) => !estado.comprobado)) {
    // No sabemos si hay ventas: el diálogo lo vuelve a pedir al servidor y
    // muestra el error real. Mejor eso que un botón muerto sin explicación.
    return const DecisionLiquidacionCombustible(habilitado: true);
  }

  final motivos = <String>[
    for (final estado in estados)
      estados.length > 1
          ? '${estado.isotanque}: '
                '${mensajeMotivoNoLiquidable(
                  motivo: estado.preview?.motivoNoLiquidable,
                  yaLiquidadas: estado.yaLiquidadas,
                  ventasMixtas: estado.ventasMixtas,
                )}'
          : mensajeMotivoNoLiquidable(
              motivo: estado.preview?.motivoNoLiquidable,
              yaLiquidadas: estado.yaLiquidadas,
              ventasMixtas: estado.ventasMixtas,
            ),
  ];
  return DecisionLiquidacionCombustible(
    habilitado: false,
    motivo: motivos.join(' · '),
  );
}

/// Traduce `motivo_no_liquidable` a una frase de cliente final.
String mensajeMotivoNoLiquidable({
  required String? motivo,
  int yaLiquidadas = 0,
  int ventasMixtas = 0,
}) {
  switch (motivo) {
    case 'YA_LIQUIDADAS':
      if (yaLiquidadas <= 0) {
        return 'Las ventas de este isotanque en el periodo ya se liquidaron.';
      }
      return 'Ya se liquidaron $yaLiquidadas '
          '${yaLiquidadas == 1 ? 'venta' : 'ventas'} de este isotanque en el '
          'periodo.';
    case 'NO_HAY_ORDENES':
      return 'No hay ventas de este isotanque por liquidar en el periodo.';
    case 'VENTA_MIXTA':
      if (ventasMixtas <= 0) {
        return 'Las ventas de este isotanque incluyen otros productos: no se '
            'pueden liquidar por tanque. Usa la liquidación general.';
      }
      return '$ventasMixtas ${ventasMixtas == 1 ? 'venta' : 'ventas'} de este '
          'isotanque incluyen otros productos: no se pueden liquidar por '
          'tanque. Usa la liquidación general.';
    case null:
      return 'No se puede liquidar este isotanque en el periodo.';
    default:
      return 'No se puede liquidar este isotanque en el periodo.';
  }
}

// ===========================================================================
// Resultado
// ===========================================================================

/// Texto del aviso de éxito con lo que devolvió el servidor.
///
/// Un replay (`duplicada: true`) se cuenta como «ya se había registrado»: el
/// usuario reintentó y no se duplicó nada.
String mensajeResultadoLiquidacionCombustible(
  CombustibleLiquidacionResultado resultado,
) {
  if (resultado.duplicada) {
    return 'Esa liquidación ya se había registrado: no se duplicó nada.';
  }
  final venta = formatearValorCombustible(
    resultado.ventaTotal,
    monedaLiquidacionCombustible,
  );
  final ganancia = formatearValorCombustible(
    resultado.ganancia,
    monedaLiquidacionCombustible,
  );
  final ordenes = resultado.cantidadOrdenes;
  final detalleOrdenes = ordenes > 0
      ? ' ($ordenes ${ordenes == 1 ? 'venta' : 'ventas'})'
      : '';
  return 'Liquidación registrada$detalleOrdenes: venta $venta · ganancia '
      '$ganancia.';
}

// ===========================================================================
// Internos
// ===========================================================================

double _num(Object? valor) {
  if (valor is num) return valor.toDouble();
  if (valor is String) return double.tryParse(valor) ?? 0;
  return 0;
}

int _entero(Object? valor) {
  if (valor is num) return valor.toInt();
  if (valor is String) return int.tryParse(valor) ?? 0;
  return 0;
}

/// El servidor hace `COALESCE(NULLIF(TRIM(moneda), ''), 'CUP')`.
String _moneda(Object? valor) {
  final texto = valor?.toString().trim() ?? '';
  return texto.isEmpty ? monedaLiquidacionCombustible : texto;
}