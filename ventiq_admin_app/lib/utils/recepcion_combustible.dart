/// Reglas puras de la recepción de una compra con combustible.
///
/// Fase 4 de `docs/planes/combustibles/PLAN.md`: el isotanque se **hereda** de
/// la compra y se muestra en solo lectura; no viaja al RPC de recepción porque
/// la traza del sub-libro la escribe el vínculo (`fn_fdi_compra_vincular_recepcion`,
/// fase 2). Sin Flutter para poder probarlas sin montar la pantalla.
library;

import '../models/compra.dart' show LineaPendiente, normalizarIsotanque;

/// Etiqueta de solo lectura con el isotanque heredado de la compra.
const String prefijoEtiquetaIsotanque = 'Isotanque:';

/// Aviso de una compra anterior a la función: no bloquea la recepción.
const String textoSinIsotanque = 'Sin isotanque · compra anterior';

/// El combustible no se recibe suelto: la recepción tiene que salir de una
/// compra, y la compra ya exige el isotanque.
const String mensajeCombustibleRequiereCompra =
    'El combustible se recibe solo desde una compra. La compra ya trae el isotanque.';

/// Compra de combustible anterior a la función, sin isotanque: no se recibe
/// hasta corregir la línea.
const String mensajeCompraCombustibleSinIsotanque =
    'Esta línea de combustible no tiene isotanque. Corrígelo en la compra antes de recibirla.';

/// Null si la línea se puede recibir. Con compra, el isotanque ya viene en la
/// línea; sin compra, un combustible no entra.
String? motivoRecepcionCombustible({
  required bool conCompra,
  required bool esCombustible,
  String? isotanque,
}) {
  if (!esLineaDeCombustible(
    esCombustible: esCombustible,
    isotanque: isotanque,
  )) {
    return null;
  }
  if (!conCompra) return mensajeCombustibleRequiereCompra;
  if (normalizarIsotanque(isotanque) == null) {
    return mensajeCompraCombustibleSinIsotanque;
  }
  return null;
}

/// Claves del producto que solo existen en esta pantalla y no viajan a
/// `insertInventoryReception`. `id_compra_linea` sí viaja: el servidor lo
/// exige para dejar entrar un combustible.
const List<String> clavesSoloRecepcionCompra = [
  'id_compra_pendiente',
  'isotanque',
];

/// Qué se pinta bajo el nombre del producto en la línea de la compra.
enum TipoEtiquetaIsotanque { ninguna, isotanque, sinIsotanque }

/// Etiqueta de isotanque de una fila de recepción, ya decidida.
class EtiquetaIsotanque {
  const EtiquetaIsotanque._(this.tipo, this.texto);

  final TipoEtiquetaIsotanque tipo;

  /// Texto listo para pintar. Vacío cuando no se pinta nada.
  final String texto;

  /// La línea no es de combustible: no se pinta nada.
  static const EtiquetaIsotanque ninguna =
      EtiquetaIsotanque._(TipoEtiquetaIsotanque.ninguna, '');

  /// Compra anterior a la función: chip ámbar que informa, no bloquea.
  static const EtiquetaIsotanque sinIsotanque =
      EtiquetaIsotanque._(TipoEtiquetaIsotanque.sinIsotanque, textoSinIsotanque);

  /// Etiqueta `Isotanque: X`; [isotanque] llega ya normalizado y no vacío.
  factory EtiquetaIsotanque.conIsotanque(String isotanque) =>
      EtiquetaIsotanque._(
        TipoEtiquetaIsotanque.isotanque,
        '$prefijoEtiquetaIsotanque $isotanque',
      );

  /// Hay algo que pinta debajo del nombre del producto.
  bool get mostrar => tipo != TipoEtiquetaIsotanque.ninguna;

  /// Se pinta como chip ámbar («compra anterior»), no como etiqueta normal.
  bool get esAviso => tipo == TipoEtiquetaIsotanque.sinIsotanque;
}

/// ¿La línea es de un producto combustible?
///
/// `fn_fdi_compra_recepcion_pendiente` no devuelve `es_combustible` y ese RPC
/// no se amplía: la pantalla resuelve el flag por id. Como refuerzo, una línea
/// con isotanque es de combustible por definición (mismo criterio que el
/// formulario de compra), así que si falla esa lectura no se oculta el dato.
bool esLineaDeCombustible({
  required bool esCombustible,
  String? isotanque,
}) =>
    esCombustible || normalizarIsotanque(isotanque) != null;

/// Etiqueta de isotanque de una línea de compra en la pantalla de recepción.
///
/// - Combustible con isotanque → `Isotanque: X`.
/// - Combustible sin isotanque (compra anterior) → chip «Sin isotanque · compra anterior».
/// - Producto normal → [EtiquetaIsotanque.ninguna].
EtiquetaIsotanque etiquetaIsotanqueLinea({
  required bool esCombustible,
  String? isotanque,
}) {
  if (!esLineaDeCombustible(
    esCombustible: esCombustible,
    isotanque: isotanque,
  )) {
    return EtiquetaIsotanque.ninguna;
  }
  final valor = normalizarIsotanque(isotanque);
  return valor == null
      ? EtiquetaIsotanque.sinIsotanque
      : EtiquetaIsotanque.conIsotanque(valor);
}

/// Fila de producto que consume el resto de la pantalla (totales, conversión y
/// envío).
///
/// `isotanque` viaja aquí para que la pantalla conozca la traza de la línea,
/// pero [productoSinDatosDeCompra] lo quita antes de llamar a la RPC: el
/// sub-libro del tanque lo escribe el vínculo con la compra. `id_compra_linea`
/// se conserva: sin esa línea el servidor rechaza el combustible.
Map<String, dynamic> productoDeLineaCompra({
  required LineaPendiente linea,
  required double cantidad,
  required String moneda,
}) =>
    {
      'id': linea.idProducto,
      'id_producto': linea.idProducto,
      'denominacion': linea.producto,
      'sku_producto': '',
      'cantidad': cantidad,
      'precio_unitario': linea.costoUnitario,
      'moneda_precio': moneda,
      'precio_referencia': 0.0,
      'descuento_porcentaje': 0.0,
      'descuento_monto': 0.0,
      'bonificacion_cantidad': 0.0,
      // Solo de esta pantalla: no viajan al RPC de recepción y son la llave de
      // `p_lineas` en el vínculo con la compra.
      'id_compra_linea': linea.idLinea,
      'id_compra_pendiente': linea.pendiente,
      // Solo de esta pantalla: la traza del isotanque la escribe el vínculo.
      'isotanque': normalizarIsotanque(linea.isotanque),
    };

/// Copia del producto sin [clavesSoloRecepcionCompra], lista para
/// `insertInventoryReception`. No muta el `Map` original.
Map<String, dynamic> productoSinDatosDeCompra(Map<String, dynamic> producto) {
  final copia = Map<String, dynamic>.from(producto);
  for (final clave in clavesSoloRecepcionCompra) {
    copia.remove(clave);
  }
  return copia;
}