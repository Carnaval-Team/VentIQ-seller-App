/// Vista previa del costo que tendrá una línea al recibirla.
///
/// Es solo pantalla: al guardar manda el servidor. Al vincular la recepción con
/// la compra, `fn_fdi_compra_repartir_aterrizaje` reparte los ajustes
/// capitalizables y el cargo de importadora, y `fn_fdi_recepcion_actualizar_costo_real`
/// deja `costo_real` por línea.
///
/// Vive fuera de la pantalla para poder probarlo sin Flutter.
library;

import '../models/compra.dart';

/// Reglas de la vista previa del costo aterrizado de una recepción.
class RecepcionCostoPrevisto {
  const RecepcionCostoPrevisto._();

  /// Ajustes de la compra que capitalizará la recepción.
  ///
  /// Misma condición que `fn_fdi_compra_repartir_aterrizaje`: afectan al
  /// inventario y tienen un monto capitalizado. El estado del ajuste no
  /// interviene.
  static double ajustesCapitalizables(CompraDetalle? detalle) {
    if (detalle == null) return 0;
    var total = 0.0;
    for (final ajuste in detalle.ajustes) {
      if (ajuste.afectaInventario && ajuste.montoCapitalizado > 0) {
        total += ajuste.montoCapitalizado;
      }
    }
    return total;
  }

  /// Cantidad total comprada: la base con la que el servidor prorratea el
  /// ajuste entre lo recibido (`cantidad_recibida / cantidad comprada`).
  static double cantidadComprada(CompraDetalle? detalle) {
    if (detalle == null) return 0;
    var total = 0.0;
    for (final linea in detalle.lineas) {
      total += linea.cantidad;
    }
    return total;
  }

  /// Ajuste de la compra por unidad recibida, en la moneda de la factura.
  ///
  /// El servidor capitaliza `monto × recibido / comprado` y lo reparte entre
  /// las líneas recibidas. La recepción de compra no cambia la presentación
  /// (la cantidad base es la misma que la recibida), así que el resultado por
  /// unidad es `Σ ajustes / cantidad comprada`.
  static double ajustePorUnidad(CompraDetalle? detalle) {
    final cantidad = cantidadComprada(detalle);
    if (cantidad <= 0) return 0;
    return ajustesCapitalizables(detalle) / cantidad;
  }

  /// Parte de los ajustes de la compra que corresponde a lo que se recibe
  /// ahora: `Σ ajustes × recibido / comprado`.
  static double ajusteSeleccionado({
    CompraDetalle? detalle,
    required double cantidadSeleccionada,
  }) {
    final cantidad = cantidadComprada(detalle);
    if (cantidad <= 0 || cantidadSeleccionada <= 0) return 0;
    return ajustesCapitalizables(detalle) * cantidadSeleccionada / cantidad;
  }

  /// Costo unitario aterrizado estimado de una línea, en la moneda de la
  /// factura.
  ///
  /// [precioUnitario] es el de factura: no se toca el que viaja a la RPC.
  /// - [cargoImportadora] se reparte por valor (`cantidad × precio`), igual
  ///   que el servidor.
  /// - [adicionalesRecepcionUsd] y [propiosLineaUsd] se convierten con
  ///   [tasaCup] solo si la factura es CUP; para USD van tal cual, como ya
  ///   hacía la pantalla.
  /// - [ajusteCompraUnidad] es [ajustePorUnidad].
  static double costoUnitario({
    required double precioUnitario,
    required double cantidad,
    required double totalFacturaSeleccionada,
    required double cargoImportadora,
    required double adicionalesRecepcionUsd,
    required double propiosLineaUsd,
    required String monedaFactura,
    required double tasaCup,
    required double ajusteCompraUnidad,
  }) {
    if (cantidad <= 0) return precioUnitario + ajusteCompraUnidad;
    final esCup = monedaFactura == 'CUP';
    final tasa = esCup ? (tasaCup > 0 ? tasaCup : 0.0) : 1.0;
    final valorLinea = precioUnitario * cantidad;
    final cargo = totalFacturaSeleccionada > 0
        ? cargoImportadora * valorLinea / totalFacturaSeleccionada
        : 0.0;
    final adicionales = (adicionalesRecepcionUsd + propiosLineaUsd) * tasa;
    return precioUnitario +
        ajusteCompraUnidad +
        (cargo + adicionales) / cantidad;
  }
}
