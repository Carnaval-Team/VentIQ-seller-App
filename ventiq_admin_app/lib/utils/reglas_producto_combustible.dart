/// Reglas de exclusión del check «Es combustible» al dar de alta un producto.
///
/// Un combustible es un producto físico simple: no se elabora, no es un
/// servicio ni un paquete, y siempre se controla en inventario. Las reglas
/// viven aquí, puras, para poder probarlas sin montar la pantalla
/// (`add_product_screen.dart` solo las aplica dentro de su `setState`).
///
/// Referencia: decisión D10 del plan `docs/planes/combustibles/PLAN.md`.
library;

import 'package:flutter/foundation.dart';

/// Tipos de producto que no aplican a un combustible.
enum TipoProductoExcluido { elaborado, servicio, paquete }

/// Estado de los checks de tipo de producto tras aplicar una regla.
@immutable
class EstadoFlagsProducto {
  const EstadoFlagsProducto({
    required this.esCombustible,
    required this.esElaborado,
    required this.esServicio,
    required this.esPaquete,
    required this.esInventariable,
    this.limpiarIngredientes = false,
  });

  final bool esCombustible;
  final bool esElaborado;
  final bool esServicio;
  final bool esPaquete;
  final bool esInventariable;

  /// `true` cuando el llamador debe vaciar la receta (`_ingredientes`) y el
  /// costo de producción calculado.
  final bool limpiarIngredientes;

  @override
  bool operator ==(Object other) =>
      other is EstadoFlagsProducto &&
      other.esCombustible == esCombustible &&
      other.esElaborado == esElaborado &&
      other.esServicio == esServicio &&
      other.esPaquete == esPaquete &&
      other.esInventariable == esInventariable &&
      other.limpiarIngredientes == limpiarIngredientes;

  @override
  int get hashCode => Object.hash(
    esCombustible,
    esElaborado,
    esServicio,
    esPaquete,
    esInventariable,
    limpiarIngredientes,
  );

  @override
  String toString() =>
      'EstadoFlagsProducto(combustible: $esCombustible, elaborado: $esElaborado, '
      'servicio: $esServicio, paquete: $esPaquete, '
      'inventariable: $esInventariable, limpiarIngredientes: $limpiarIngredientes)';
}

/// Reglas puras del check «Es combustible».
abstract final class ReglasCombustible {
  /// Subtítulo de los checks bloqueados mientras el producto es combustible.
  static const String subtituloBloqueado = 'No aplica a combustibles';

  /// Si los checks de Elaborado/Servicio/Paquete quedan deshabilitados.
  static bool tipoBloqueado(bool esCombustible) => esCombustible;

  /// Aplica el cambio del check «Es combustible».
  ///
  /// Al marcarlo: apaga elaborado, servicio y paquete, pide limpiar la receta y
  /// fuerza inventariable. Al desmarcarlo no re-marca nada: los otros flags se
  /// quedan como estaban.
  static EstadoFlagsProducto aplicar({
    required bool esCombustible,
    required bool esElaborado,
    required bool esServicio,
    required bool esPaquete,
    required bool esInventariable,
  }) {
    if (!esCombustible) {
      return EstadoFlagsProducto(
        esCombustible: false,
        esElaborado: esElaborado,
        esServicio: esServicio,
        esPaquete: esPaquete,
        esInventariable: esInventariable,
      );
    }
    return const EstadoFlagsProducto(
      esCombustible: true,
      esElaborado: false,
      esServicio: false,
      esPaquete: false,
      esInventariable: true,
      limpiarIngredientes: true,
    );
  }

  /// Aplica el cambio de un check que no aplica a combustibles.
  ///
  /// Con el producto marcado como combustible la regla se ignora: el check está
  /// deshabilitado y no debe poder re-marcarse desde el estado. Sin combustible
  /// se comporta como siempre (al apagar elaborado o servicio se limpia la
  /// receta).
  static EstadoFlagsProducto aplicarTipo({
    required EstadoFlagsProducto actual,
    required TipoProductoExcluido tipo,
    required bool valor,
  }) {
    if (actual.esCombustible) return actual;
    final limpia = !valor;
    final estado = EstadoFlagsProducto(
      esCombustible: false,
      esElaborado: tipo == TipoProductoExcluido.elaborado
          ? valor
          : actual.esElaborado,
      esServicio: tipo == TipoProductoExcluido.servicio
          ? valor
          : actual.esServicio,
      esPaquete: tipo == TipoProductoExcluido.paquete
          ? valor
          : actual.esPaquete,
      esInventariable: actual.esInventariable,
      limpiarIngredientes:
          limpia && (tipo == TipoProductoExcluido.elaborado ||
              tipo == TipoProductoExcluido.servicio),
    );
    return estado;
  }
}