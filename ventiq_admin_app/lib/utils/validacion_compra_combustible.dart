/// Reglas de validación de una línea de compra cuando el producto es
/// combustible: el isotanque es obligatorio y se escribe a mano.
///
/// Puras y sin Flutter para poder probarlas sin montar la pantalla. El
/// formulario (`compra_form_screen.dart`) solo pinta el mensaje que devuelven.
library;

import '../models/compra.dart' show normalizarIsotanque;

/// Mensaje corto que se muestra bajo el campo «Isotanque».
const String mensajeIsotanqueFaltante = 'Indica el isotanque.';

/// Texto que se muestra en el resumen de errores del formulario: va después de
/// dos puntos, así que la frase continúa en minúscula.
const String _isotanqueEnFrase = 'indica el isotanque.';

/// Valida la línea `numeroLinea` (1-based, el mismo número que ven los errores
/// de cantidad y costo).
///
/// Devuelve el mensaje para el usuario o `null` si la línea es válida. Una
/// línea de un producto que no es combustible nunca exige isotanque, aunque el
/// campo traiga texto.
String? validarLineaCompra({
  required int numeroLinea,
  required String producto,
  required bool esCombustible,
  required String? isotanque,
}) {
  if (!esCombustible) return null;
  if (normalizarIsotanque(isotanque) != null) return null;
  final nombre = producto.trim().isEmpty
      ? 'producto $numeroLinea'
      : producto.trim();
  return 'Línea $numeroLinea ($nombre): $_isotanqueEnFrase';
}