/// Cálculo de los puntos que otorga una venta, en el TPV y sin red.
///
/// TIENE QUE DAR LO MISMO QUE `pts._puntos_de_venta` EN EL SERVIDOR.
/// Si divergen, el TPV enseña una cifra y el cliente recibe otra. Las reglas
/// son las mismas:
///
///  1. Por cada línea, se busca la regla activa del producto. Si hay una regla
///     específica de la presentación, gana sobre la del producto.
///  2. Si la línea no llega al mínimo de unidades de la regla, no otorga.
///  3. `puntos_fijos` se suma tal cual; `puntos_por_unidad` se multiplica por
///     la cantidad y se redondea HACIA ABAJO (nunca se regalan fracciones).
///  4. El total se recorta al tope por venta.
///
/// DIFERENCIA CON EL SERVIDOR: Postgres usa `numeric` (decimal exacto); aquí se
/// usa `double`. Multiplicar 10 × 0.7 da 6.999999999999999 en coma flotante, y
/// `floor` devolvería 6 donde el servidor devuelve 7. Por eso se suma un épsilon
/// antes de truncar. Ver `puntos_calculadora_test.dart`.
library;

/// Regla tal como la entrega `fn_pts_reglas_tienda`.
class ReglaPuntos {
  const ReglaPuntos({
    required this.idProducto,
    this.idPresentacion,
    this.puntosPorUnidad,
    this.puntosFijos,
    this.minimoUnidades,
  });

  final int idProducto;
  final int? idPresentacion;
  final double? puntosPorUnidad;
  final int? puntosFijos;
  final double? minimoUnidades;

  factory ReglaPuntos.fromJson(Map<String, dynamic> json) {
    return ReglaPuntos(
      idProducto: (json['id_producto'] as num).toInt(),
      idPresentacion: (json['id_presentacion'] as num?)?.toInt(),
      puntosPorUnidad: (json['puntos_por_unidad'] as num?)?.toDouble(),
      puntosFijos: (json['puntos_fijos'] as num?)?.toInt(),
      minimoUnidades: (json['minimo_unidades'] as num?)?.toDouble(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id_producto': idProducto,
        'id_presentacion': idPresentacion,
        'puntos_por_unidad': puntosPorUnidad,
        'puntos_fijos': puntosFijos,
        'minimo_unidades': minimoUnidades,
      };
}

/// Una línea de la venta, reducida a lo que importa para los puntos.
class LineaPuntos {
  const LineaPuntos({
    required this.idProducto,
    this.idPresentacion,
    required this.cantidad,
    this.precioUnitario,
  });

  final int idProducto;
  final int? idPresentacion;
  final double cantidad;

  /// Precio de la línea. Se usa para NO otorgar puntos sobre lo que no se pagó
  /// (canje con puntos, regalo, promoción al 100 %). `null` = no se filtra.
  final double? precioUnitario;
}

class PuntosCalculadora {
  /// Épsilon para que `floor` no se coma un punto por la representación binaria.
  static const double _epsilon = 1e-9;

  /// Puntos de la venta completa. `topePorVenta` recorta el total.
  static int calcular({
    required List<LineaPuntos> lineas,
    required List<ReglaPuntos> reglas,
    int? topePorVenta,
  }) {
    var total = 0;

    for (final linea in lineas) {
      // Mismo criterio que el servidor: una línea sin precio (canje con puntos,
      // regalo, promoción al 100 %) no acumula. Sin esto, pagar con puntos
      // devolvería puntos y el saldo crecería solo.
      final precio = linea.precioUnitario;
      if (precio != null && precio <= 0) continue;

      final regla = resolverRegla(
        idProducto: linea.idProducto,
        idPresentacion: linea.idPresentacion,
        reglas: reglas,
      );
      if (regla == null) continue;

      final puntos = puntosDeLinea(linea, regla);
      if (puntos > 0) total += puntos;
    }

    if (topePorVenta != null && topePorVenta >= 0 && total > topePorVenta) {
      return topePorVenta;
    }
    return total;
  }

  /// Regla aplicable a un producto/presentación.
  ///
  /// Misma precedencia que el servidor: la de la presentación exacta gana sobre
  /// la del producto.
  static ReglaPuntos? resolverRegla({
    required int idProducto,
    int? idPresentacion,
    required List<ReglaPuntos> reglas,
  }) {
    ReglaPuntos? delProducto;

    for (final r in reglas) {
      if (r.idProducto != idProducto) continue;

      if (r.idPresentacion != null) {
        if (idPresentacion != null && r.idPresentacion == idPresentacion) {
          return r;
        }
        continue;
      }

      // Varias reglas del producto no deberían existir (el servidor mantiene
      // una activa), pero si llegan, se queda la primera: el orden que manda el
      // servidor es por id descendente.
      delProducto ??= r;
    }

    return delProducto;
  }

  /// Puntos que aporta una línea con su regla.
  static int puntosDeLinea(LineaPuntos linea, ReglaPuntos regla) {
    final minimo = regla.minimoUnidades;
    if (minimo != null && linea.cantidad < minimo) return 0;

    final fijos = regla.puntosFijos;
    if (fijos != null) return fijos > 0 ? fijos : 0;

    final porUnidad = regla.puntosPorUnidad;
    if (porUnidad == null || porUnidad <= 0) return 0;

    // Nunca negativo: una línea con cantidad 0 no resta puntos.
    final cantidad = linea.cantidad < 0 ? 0.0 : linea.cantidad;
    return (cantidad * porUnidad + _epsilon).floor();
  }
}
