// Cálculo de puntos del TPV.
//
// Esta es la parte que TIENE que coincidir con `pts._puntos_de_venta` en
// PostgreSQL. Si divergen, el vendedor enseña una cifra y el cliente recibe
// otra: el bug más caro posible en este módulo.
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_app/utils/puntos_calculadora.dart';

void main() {
  ReglaPuntos regla({
    int producto = 17,
    int? presentacion,
    double? porUnidad,
    int? fijos,
    double? minimo,
  }) {
    return ReglaPuntos(
      idProducto: producto,
      idPresentacion: presentacion,
      puntosPorUnidad: porUnidad,
      puntosFijos: fijos,
      minimoUnidades: minimo,
    );
  }

  LineaPuntos linea({
    int producto = 17,
    int? presentacion,
    double cantidad = 1,
  }) {
    return LineaPuntos(
      idProducto: producto,
      idPresentacion: presentacion,
      cantidad: cantidad,
    );
  }

  group('caso del negocio', () {
    test('5 litros con «1 punto cada 5» dan 1 punto', () {
      final puntos = PuntosCalculadora.calcular(
        lineas: [linea(cantidad: 5)],
        reglas: [regla(porUnidad: 0.2)],
      );
      expect(puntos, 1);
    });

    test('4 litros con «1 punto cada 5» dan 0: no se regalan fracciones', () {
      final puntos = PuntosCalculadora.calcular(
        lineas: [linea(cantidad: 4)],
        reglas: [regla(porUnidad: 0.2)],
      );
      expect(puntos, 0);
    });

    test('12 litros dan 2 puntos (no 3)', () {
      final puntos = PuntosCalculadora.calcular(
        lineas: [linea(cantidad: 12)],
        reglas: [regla(porUnidad: 0.2)],
      );
      expect(puntos, 2);
    });
  });

  group('precedencia de reglas', () {
    test('la regla de la presentación gana sobre la del producto', () {
      final puntos = PuntosCalculadora.calcular(
        lineas: [linea(presentacion: 9, cantidad: 1)],
        reglas: [
          regla(porUnidad: 0.2), // producto: 0 puntos por 1 unidad
          regla(presentacion: 9, fijos: 25),
        ],
      );
      expect(puntos, 25);
    });

    test('sin regla para el producto, no otorga', () {
      final puntos = PuntosCalculadora.calcular(
        lineas: [linea(producto: 99)],
        reglas: [regla(porUnidad: 0.2)],
      );
      expect(puntos, 0);
    });

    test('una regla de presentación no aplica a otra presentación', () {
      final puntos = PuntosCalculadora.calcular(
        lineas: [linea(presentacion: 3)],
        reglas: [regla(presentacion: 9, fijos: 25)],
      );
      expect(puntos, 0);
    });
  });

  group('mínimo de unidades', () {
    test('por debajo del mínimo no otorga', () {
      final puntos = PuntosCalculadora.calcular(
        lineas: [linea(cantidad: 3)],
        reglas: [regla(porUnidad: 0.2, minimo: 5)],
      );
      expect(puntos, 0);
    });

    test('justo en el mínimo sí otorga', () {
      final puntos = PuntosCalculadora.calcular(
        lineas: [linea(cantidad: 5)],
        reglas: [regla(porUnidad: 0.2, minimo: 5)],
      );
      expect(puntos, 1);
    });
  });

  group('coma flotante', () {
    test('10 × 0.7 da 7 puntos, no 6', () {
      // 10 * 0.7 = 6.999999999999999 en double; sin el épsilon, floor daría 6.
      final puntos = PuntosCalculadora.calcular(
        lineas: [linea(cantidad: 10)],
        reglas: [regla(porUnidad: 0.7)],
      );
      expect(puntos, 7);
    });

    test('2.5 × 0.4 da 1 punto', () {
      final puntos = PuntosCalculadora.calcular(
        lineas: [linea(cantidad: 2.5)],
        reglas: [regla(porUnidad: 0.4)],
      );
      expect(puntos, 1);
    });
  });

  group('varias líneas y topes', () {
    test('una línea a precio 0 no da puntos (canje/regalo)', () {
      // Mismo criterio que el servidor: pagar con puntos no puede devolver
      // puntos. Sin esta guarda, el cliente acumularía solo.
      final puntos = PuntosCalculadora.calcular(
        lineas: [
          LineaPuntos(idProducto: 17, cantidad: 5, precioUnitario: 0),
          LineaPuntos(idProducto: 17, cantidad: 5, precioUnitario: 2.5),
        ],
        reglas: [regla(porUnidad: 0.2)],
      );
      expect(puntos, 1, reason: 'solo la línea con precio real acumula');
    });

    test('sin precio informado no se filtra (compatibilidad)', () {
      final puntos = PuntosCalculadora.calcular(
        lineas: [linea(cantidad: 5)],
        reglas: [regla(porUnidad: 0.2)],
      );
      expect(puntos, 1);
    });

    test('suma las líneas que sí dan puntos', () {
      final puntos = PuntosCalculadora.calcular(
        lineas: [
          linea(cantidad: 5), // 5 × 0.2 → 1 punto
          linea(producto: 20, cantidad: 2), // 10 fijos
          linea(producto: 99, cantidad: 100), // sin regla
        ],
        reglas: [
          regla(porUnidad: 0.2),
          regla(producto: 20, fijos: 10),
        ],
      );
      expect(puntos, 11);
    });

    test('el tope por venta recorta el total', () {
      final puntos = PuntosCalculadora.calcular(
        lineas: [linea(cantidad: 1000)],
        reglas: [regla(porUnidad: 0.2)],
        topePorVenta: 50,
      );
      expect(puntos, 50);
    });

    test('una línea con cantidad negativa no resta', () {
      final puntos = PuntosCalculadora.calcular(
        lineas: [linea(cantidad: -5)],
        reglas: [regla(porUnidad: 0.2)],
      );
      expect(puntos, 0);
    });

    test('sin reglas ni líneas devuelve 0', () {
      expect(
        PuntosCalculadora.calcular(lineas: const [], reglas: const []),
        0,
      );
    });
  });

  group('ReglaPuntos.fromJson', () {
    test('parsea lo que devuelve fn_pts_reglas_tienda', () {
      final r = ReglaPuntos.fromJson({
        'id': 5,
        'id_producto': 17,
        'id_presentacion': null,
        'puntos_por_unidad': 0.2,
        'puntos_fijos': null,
        'minimo_unidades': 5,
      });
      expect(r.idProducto, 17);
      expect(r.puntosPorUnidad, 0.2);
      expect(r.minimoUnidades, 5);
    });
  });
}
