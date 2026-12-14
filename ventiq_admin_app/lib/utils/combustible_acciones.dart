/// Decisiones puras de las acciones del isotanque (fase 6).
///
/// Nada de red ni de widgets: aquí viven las reglas que comparten la UI y las
/// pruebas — qué decir cuando el servidor rechaza, cuándo una cantidad es
/// válida, cuándo ofrecer «existencia inicial» y cómo presentar un replay
/// idempotente. Los textos son para el cliente final: dicen qué pasó y qué
/// hacer, nunca el código interno de la RPC.
library;

import 'formato_combustible.dart';

/// Motivo único con el que se registra una merma de combustible (decisión D3).
///
/// El servidor rechaza cualquier otro (`MOTIVO_NO_SOPORTADO`) porque solo
/// «Merma» es agregable; la UI no ofrece un campo libre para no prometer algo
/// que la RPC va a negar.
const String motivoMermaCombustible = 'Merma';

const String _errorGenerico =
    'No se pudo completar la operación. Inténtalo de nuevo.';

const String _errorPermiso =
    'Solo el dueño, un gerente o un superadministrador puede hacer esto. '
    'Pídeselo a un responsable de la tienda.';

// ===========================================================================
// Cantidades
// ===========================================================================

/// Cantidad tecleada por el usuario, o `null` si no es un número.
///
/// Acepta coma decimal (`12,5`) porque es lo que se teclea en el admin, y
/// descarta separadores de miles (`1,800.5` → 1800.5) para que copiar una cifra
/// de la tabla no la convierta en 1.8.
double? cantidadDeTextoCombustible(String texto) {
  var limpio = texto.trim().replaceAll(' ', '');
  if (limpio.isEmpty) return null;

  final tieneComa = limpio.contains(',');
  final tienePunto = limpio.contains('.');
  if (tieneComa && tienePunto) {
    // El último separador es el decimal; el otro es de miles.
    limpio = limpio.lastIndexOf(',') > limpio.lastIndexOf('.')
        ? limpio.replaceAll('.', '').replaceAll(',', '.')
        : limpio.replaceAll(',', '');
  } else if (tieneComa) {
    final partes = limpio.split(',');
    // `1,800` con tres decimales exactos se lee como miles; `12,5` como decimal.
    final pareceMiles = partes.length == 2 && partes.last.length == 3 && partes.first.length <= 3;
    limpio = pareceMiles ? limpio.replaceAll(',', '') : limpio.replaceAll(',', '.');
  }

  final valor = double.tryParse(limpio);
  if (valor == null || !valor.isFinite) return null;
  return valor;
}

/// Error a mostrar para la cantidad que se va a recibir o asignar.
///
/// [disponible] es el tope cuando existe (merma); para una entrada se omite.
/// Devuelve `null` cuando la cantidad es válida.
String? validarCantidadCombustible(
  String texto, {
  double? disponible,
  String unidad = unidadCombustiblePorDefecto,
}) {
  if (texto.trim().isEmpty) return 'Escribe la cantidad.';
  final cantidad = cantidadDeTextoCombustible(texto);
  if (cantidad == null) return 'Escribe una cantidad válida (solo números).';
  if (cantidad <= 0) return 'La cantidad debe ser mayor que cero.';
  if (disponible != null && cantidad > disponible) {
    return 'Solo hay ${formatearCantidadCombustible(disponible, unidad)} disponibles.';
  }
  return null;
}

/// Texto del botón «Registrar merma» cuando no se puede pulsar, o `null` si sí.
///
/// Misma puerta que la pestaña Combustibles: gerente o dueño, y el tanque
/// tiene que tener existencia. El servidor vuelve a comprobar el rol.
String? motivoBotonMermaIsotanque({
  required bool permisosListos,
  required bool puedeMermar,
  required double existenciaTeorica,
  bool delProducto = false,
}) {
  if (!permisosListos) return 'Comprobando permisos…';
  if (!puedeMermar) {
    return 'Registrar merma necesita rol de gerente o dueño.';
  }
  if (existenciaTeorica <= 0.005) {
    return delProducto
        ? 'No queda existencia en los isotanques para atribuir la merma.'
        : 'Este isotanque no tiene existencia disponible.';
  }
  return null;
}

/// Texto de los tanques a los que el servidor atribuyó una merma.
String textoAtribucionMerma(Object? atribucion) {
  if (atribucion is! List || atribucion.isEmpty) {
    return 'Merma registrada en el producto.';
  }
  final partes = <String>[];
  for (final fila in atribucion) {
    if (fila is! Map) continue;
    final tanque = fila['isotanque']?.toString().trim() ?? '';
    if (tanque.isEmpty) continue;
    partes.add(tanque);
  }
  if (partes.isEmpty) return 'Merma registrada en el producto.';
  return 'Merma atribuida a ${partes.join(' y ')}.';
}

/// Error a mostrar para la cantidad de una merma, o `null` si se puede enviar.
///
/// Se compara contra las dos existencias que valida el servidor: la teórica del
/// isotanque (`MERMA_EXCEDE_EXISTENCIA`) y el stock real de los almacenes
/// (`MERMA_EXCEDE_STOCK`). Bloquear aquí con el motivo escrito evita el viaje
/// y deja claro de qué cifra se está hablando.
String? validarMermaCombustible(
  String texto, {
  required double existenciaTeorica,
  required double stockReal,
  String unidad = unidadCombustiblePorDefecto,
}) {
  final base = validarCantidadCombustible(texto, unidad: unidad);
  if (base != null) return base;

  final cantidad = cantidadDeTextoCombustible(texto)!;
  if (cantidad > existenciaTeorica) {
    return 'No puedes retirar más de lo que hay en el isotanque: quedan '
        '${formatearCantidadCombustible(existenciaTeorica < 0 ? 0 : existenciaTeorica, unidad)}.';
  }
  if (cantidad > stockReal) {
    return 'No puedes retirar más de lo que hay en los almacenes: el stock real '
        'es ${formatearCantidadCombustible(stockReal < 0 ? 0 : stockReal, unidad)}. '
        'Revisa el descuadre entre la existencia real y los isotanques.';
  }
  return null;
}

// ===========================================================================
// Existencia inicial
// ===========================================================================

/// ¿Ofrecer «Asignar existencia inicial» para este producto?
///
/// Solo cuando hay stock real que atribuir y ningún isotanque tiene ya una
/// inicial: el servidor admite una sola por `(tienda, producto, isotanque)`
/// (`INICIAL_YA_ASIGNADA`) y, si ya hay inicial, corregir se hace con merma.
///
/// [inicialesPorIsotanque] son los acumulados históricos (`inicial_total`), no
/// los del periodo: una inicial de hace meses sigue impidiendo otra.
bool mostrarExistenciaInicialCombustible({
  required num stockReal,
  required Iterable<num> inicialesPorIsotanque,
}) {
  if (!stockReal.isFinite || stockReal <= 0) return false;
  return !inicialesPorIsotanque.any((inicial) => inicial > 0);
}

// ===========================================================================
// Errores del RPC → mensajes de cliente final
// ===========================================================================

/// Código interno con el que el servidor etiqueta el error, o `null`.
///
/// Las RPC de la fase 6 lanzan `CODIGO: explicación`; las heredadas del motor
/// (`Solo el dueño...`, `Se requiere un usuario autenticado`) no llevan código y
/// se reconocen por texto.
String? codigoErrorCombustible(String crudo) {
  final texto = _limpiarError(crudo);
  final match = RegExp(r'^([A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+)\s*:').firstMatch(texto);
  return match?.group(1);
}

/// Mensaje para el usuario final a partir de lo que devolvió el RPC.
///
/// Nunca expone el código ni jerga de base de datos: dice qué pasó y qué hacer.
String mensajeErrorCombustible(
  String crudo, {
  String unidad = unidadCombustiblePorDefecto,
}) {
  final texto = _limpiarError(crudo);
  if (texto.isEmpty) return _errorGenerico;

  switch (codigoErrorCombustible(texto)) {
    case 'MERMA_EXCEDE_EXISTENCIA':
      final quedan = _numeroTras(texto, 'disponible de');
      return 'No puedes retirar más de lo que hay en el isotanque: quedan '
          '${formatearCantidadCombustible(quedan ?? 0, unidad)}.';
    case 'MERMA_EXCEDE_STOCK':
      final hay = _numeroTras(texto, 'disponible de');
      return 'No puedes retirar más de lo que hay en los almacenes: el stock '
          'real permite ${formatearCantidadCombustible(hay ?? 0, unidad)}. '
          'Revisa el descuadre entre la existencia real y los isotanques.';
    case 'MERMA_YA_REGISTRADA':
      return 'Esa operación ya tiene una merma registrada en este isotanque.';
    case 'INICIAL_YA_ASIGNADA':
      return 'Este isotanque ya tiene una existencia inicial asignada. Para '
          'corregirla usa «Mermar» o un ajuste de inventario.';
    case 'CANTIDAD_INVALIDA':
      return 'La cantidad debe ser mayor que cero.';
    case 'ISOTANQUE_REQUERIDO':
      return 'Indica el isotanque.';
    case 'ISOTANQUE_INVALIDO':
      return 'Ese nombre de isotanque no se puede usar: escribe el de un tanque '
          'real del negocio.';
    case 'PRODUCTO_NO_ENCONTRADO':
      return 'El producto ya no existe en esta tienda. Actualiza la pestaña.';
    case 'PRODUCTO_NO_ES_COMBUSTIBLE':
      return 'Ese producto no está marcado como combustible.';
    case 'PRECIO_INVALIDO':
      return 'El precio unitario no puede ser negativo.';
    case 'UBICACION_INVALIDA':
      return 'La zona de almacén elegida no es válida para esta tienda. Elige '
          'otra.';
    case 'PRODUCTO_SIN_PRESENTACION':
      return 'El producto no tiene presentación base configurada. Corrígelo en '
          'el catálogo antes de mover combustible.';
    case 'MOTIVO_RECEPCION_NO_DISPONIBLE':
      return 'No hay un motivo de recepción configurado en esta tienda.';
    case 'MOTIVO_MERMA_NO_DISPONIBLE':
      return 'No está configurado el motivo «Merma» en esta tienda.';
    case 'MOTIVO_NO_SOPORTADO':
      return 'La merma de combustible solo se registra con el motivo «Merma».';
    case 'RECEPCION_FALLIDA':
    case 'RECEPCION_INVENTARIO_FALLIDO':
      return 'No se pudo registrar la recepción y no se guardó nada. '
          'Inténtalo de nuevo.';
    case 'EXTRACCION_FALLIDA':
      return 'No se pudo registrar la extracción de la merma y no se guardó '
          'nada. Inténtalo de nuevo.';
    case 'ID_OPERACION_INVALIDA':
      return 'La operación indicada no sirve para registrar esta merma.';
    case 'NO_HAY_ORDENES':
      return 'Este isotanque no tiene ventas por liquidar en el periodo. Si la '
          'tienda ya se liquidó antes, esas ventas se contaron en esa '
          'liquidación.';
    case 'VENTA_MIXTA':
      return 'Alguna venta de este isotanque lleva otros productos y no se '
          'puede atribuir entera al tanque. Esas ventas se liquidan en la '
          'liquidación general.';
    case 'SOLO_DUENO':
      return 'Solo el dueño puede retirar la ganancia. Puedes liquidar con todo '
          'el importe al fondo.';
    case 'CUENTA_DESTINO_REQUERIDA':
      return 'Elige la cuenta del fondo donde registrar la liquidación.';
    case 'PERIODO_INVALIDO':
      return 'El periodo elegido no es válido. Cámbialo en la pestaña y '
          'reintenta.';
    case 'MODO_INVALIDO':
      return 'La forma de liquidar no es válida. Cierra esta ventana y vuelve a '
          'abrirla.';
    case 'CONGELADO_INCOMPLETO':
      return 'No se pudo fijar la asignación de las ventas del isotanque y no se '
          'guardó nada. Inténtalo de nuevo.';
    case 'IDEMPOTENCY_KEY_REQUERIDA':
      return 'La operación se envió sin su clave de seguridad. Cierra esta '
          'ventana y vuelve a intentarlo.';
    case 'IDEMPOTENCY_KEY_REUSED':
      return 'Esta operación ya se envió antes con otros datos. Cierra esta '
          'ventana y vuelve a empezar.';
  }

  if (texto.contains('Solo el dueño') ||
      texto.contains('Sin acceso a la tienda')) {
    return _errorPermiso;
  }
  if (texto.contains('Se requiere un usuario autenticado')) {
    return 'Tu sesión no está activa. Vuelve a entrar y reintenta.';
  }
  if (texto.contains('Indique el isotanque')) return 'Indica el isotanque.';
  if (texto.contains('no encontrado')) {
    return 'No se encontró lo que se intentaba mover. Actualiza la pestaña.';
  }
  return _errorGenerico;
}

// ===========================================================================
// Resultado
// ===========================================================================

/// ¿El servidor respondió con el replay de una operación ya registrada?
bool esReplayIdempotenteCombustible(Object? respuesta) {
  if (respuesta is Map) return respuesta['idempotent_replay'] == true;
  return false;
}

/// Texto de éxito con la cifra real que devolvió el servidor.
///
/// Si es un replay lo dice («ya se había registrado») en vez de presentarlo
/// como una operación nueva: el usuario reintentó y no se duplicó nada.
String mensajeResultadoCombustible(
  Map<String, dynamic> respuesta, {
  String unidad = unidadCombustiblePorDefecto,
}) {
  final tipo = (respuesta['tipo'] ?? '').toString().trim();
  final isotanque = (respuesta['isotanque'] ?? '').toString().trim();
  final cantidad = respuesta['cantidad'] is num
      ? (respuesta['cantidad'] as num).toDouble()
      : double.tryParse('${respuesta['cantidad'] ?? ''}') ?? 0;
  final cifra = formatearCantidadCombustible(cantidad, unidad);
  final donde = isotanque.isEmpty ? '' : ' en $isotanque';

  if (esReplayIdempotenteCombustible(respuesta)) {
    final que = tipo == 'merma'
        ? 'Esa merma ya se había registrado'
        : 'Esa recepción ya se había registrado';
    return '$que: no se duplicó nada ($cifra$donde).';
  }

  switch (tipo) {
    case 'recepcion':
      return 'Recepción registrada$donde: +$cifra. La existencia del isotanque y '
          'el stock real ya se actualizaron.';
    case 'merma':
      return 'Merma registrada$donde: −$cifra. La extracción descontó el stock '
          'real.';
    case 'inicial':
      return 'Existencia inicial de $cifra asignada$donde. No movió stock: '
          'ahora el histórico está atribuido al isotanque.';
    default:
      return 'Operación registrada${donde.isEmpty ? '' : ' $donde'}: $cifra.';
  }
}

// ===========================================================================
// Internos
// ===========================================================================

/// Quita el envoltorio `PostgrestException(...)` y el prefijo `Exception:`.
String _limpiarError(String crudo) {
  var texto = crudo.trim();
  final inicio = texto.indexOf('PostgrestException(');
  if (inicio >= 0) {
    texto = texto.substring(inicio + 'PostgrestException('.length);
    final mensaje = RegExp(
      r'message:\s*(.*?)(?:,\s*(?:code|details|hint):|\)\s*$)',
      dotAll: true,
    ).firstMatch(texto);
    if (mensaje != null) texto = mensaje.group(1) ?? texto;
  }
  texto = texto.replaceFirst(RegExp(r'^Exception:\s*'), '');
  return texto.trim();
}

/// Primer número que aparece después de [ancla] (`disponible de 3 en ...`).
double? _numeroTras(String texto, String ancla) {
  final indice = texto.indexOf(ancla);
  if (indice < 0) return null;
  final resto = texto.substring(indice + ancla.length);
  final match = RegExp(r'-?\d+(?:[.,]\d+)?').firstMatch(resto);
  if (match == null) return null;
  return cantidadDeTextoCombustible(match.group(0)!);
}