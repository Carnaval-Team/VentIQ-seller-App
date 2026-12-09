import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_app/utils/elaborado_recipe_expand.dart';

void main() {
  Map<String, dynamic> fila(
    int id,
    double cantidad, {
    String? nombre,
    String? unidad,
    double? base,
  }) => {
    'producto_id': id,
    'cantidad_necesaria': cantidad,
    if (base != null) 'cantidad_en_base': base,
    if (nombre != null) 'producto_nombre': nombre,
    if (unidad != null) 'unidad_medida': unidad,
  };

  test('sin receta del producto raíz queda incompleto', () {
    final r = expandirReceta(
      idProducto: 1,
      cantidad: 1,
      recetas: {},
      idsElaborados: {1},
    );
    expect(r.incompleto, isTrue);
    expect(r.hojas, isEmpty);
    expect(r.motivo, contains('Sin receta'));
  });

  test('receta plana: hojas = ingredientes físicos', () {
    final r = expandirReceta(
      idProducto: 10,
      cantidad: 2,
      recetas: {
        10: [
          fila(100, 0.3, nombre: 'carne', unidad: 'Kilogramo'),
          fila(101, 2, nombre: 'jugo', unidad: 'Bolsa'),
        ],
      },
      idsElaborados: {10},
    );
    expect(r.incompleto, isFalse);
    expect(r.hojas, hasLength(2));
    expect(r.hojas[0].idIngrediente, 100);
    expect(r.hojas[0].cantidad, closeTo(0.6, 1e-9));
    expect(r.hojas[1].idIngrediente, 101);
    expect(r.hojas[1].cantidad, closeTo(4, 1e-9));
  });

  test('elaborado → elaborado: solo quedan hojas físicas multiplicadas', () {
    // Plato (1) = 2× Salsa (2); Salsa = 3× Tomate (3) + 1× Sal (4)
    final r = expandirReceta(
      idProducto: 1,
      cantidad: 2,
      recetas: {
        1: [fila(2, 2, nombre: 'Salsa')],
        2: [
          fila(3, 3, nombre: 'Tomate'),
          fila(4, 1, nombre: 'Sal'),
        ],
      },
      idsElaborados: {1, 2},
    );
    expect(r.incompleto, isFalse);
    expect(r.hojas, hasLength(2));
    // 2 platos × 2 salsa × 3 tomate = 12
    expect(
      r.hojas.firstWhere((h) => h.idIngrediente == 3).cantidad,
      closeTo(12, 1e-9),
    );
    // 2 × 2 × 1 sal = 4
    expect(
      r.hojas.firstWhere((h) => h.idIngrediente == 4).cantidad,
      closeTo(4, 1e-9),
    );
    // La salsa elaborada no aparece como hoja
    expect(r.hojas.any((h) => h.idIngrediente == 2), isFalse);
  });

  test('servicio → elaborado: el servicio raíz también se expande', () {
    // Servicio 50 (no en idsElaborados) usa elaborado 2
    final r = expandirReceta(
      idProducto: 50,
      cantidad: 1,
      recetas: {
        50: [fila(2, 1, nombre: 'Salsa')],
        2: [fila(3, 5, nombre: 'Tomate')],
      },
      idsElaborados: {2},
    );
    expect(r.incompleto, isFalse);
    expect(r.hojas.single.idIngrediente, 3);
    expect(r.hojas.single.cantidad, closeTo(5, 1e-9));
  });

  test('elaborado anidado sin receta marca incompleto', () {
    final r = expandirReceta(
      idProducto: 1,
      cantidad: 1,
      recetas: {
        1: [fila(2, 1, nombre: 'Salsa')],
        // falta receta de 2
      },
      idsElaborados: {1, 2},
    );
    expect(r.incompleto, isTrue);
    expect(r.motivo, contains('2'));
    expect(r.hojas, isEmpty);
  });

  test('ciclo en la receta marca incompleto', () {
    final r = expandirReceta(
      idProducto: 1,
      cantidad: 1,
      recetas: {
        1: [fila(2, 1)],
        2: [fila(1, 1)],
      },
      idsElaborados: {1, 2},
    );
    expect(r.incompleto, isTrue);
    expect(r.motivo!.toLowerCase(), contains('ciclo'));
  });

  test('servicio como ingrediente con receta: se expande hasta las hojas', () {
    // Plato (1) = 1× Servicio barra (5) + 1× Pan (6);
    // Servicio barra = 2× Vaso (7)
    final r = expandirReceta(
      idProducto: 1,
      cantidad: 3,
      recetas: {
        1: [
          fila(5, 1, nombre: 'Servicio barra'),
          fila(6, 1, nombre: 'Pan'),
        ],
        5: [fila(7, 2, nombre: 'Vaso')],
      },
      idsElaborados: {1},
      idsServicios: {5},
    );
    expect(r.incompleto, isFalse);
    expect(r.hojas, hasLength(2));
    // 3 platos × 1 servicio × 2 vasos = 6
    expect(
      r.hojas.firstWhere((h) => h.idIngrediente == 7).cantidad,
      closeTo(6, 1e-9),
    );
    expect(
      r.hojas.firstWhere((h) => h.idIngrediente == 6).cantidad,
      closeTo(3, 1e-9),
    );
    // El servicio no aparece como hoja aunque su stock simbólico sea 1
    expect(r.hojas.any((h) => h.idIngrediente == 5), isFalse);
  });

  test('servicio como ingrediente sin receta: no consume ni bloquea', () {
    // Plato (1) = 1× Servicio mesa (8) + 1× Arroz (9); el servicio no
    // tiene receta: no es hoja (no se descuenta su stock simbólico) ni
    // marca incompleto.
    final r = expandirReceta(
      idProducto: 1,
      cantidad: 5,
      recetas: {
        1: [
          fila(8, 1, nombre: 'Servicio mesa'),
          fila(9, 1, nombre: 'Arroz'),
        ],
      },
      idsElaborados: {1},
      idsServicios: {8},
    );
    expect(r.incompleto, isFalse);
    expect(r.hojas.single.idIngrediente, 9);
    expect(r.hojas.single.cantidad, closeTo(5, 1e-9));
  });

  test('agrega el mismo físico si aparece por dos ramas', () {
    final r = expandirReceta(
      idProducto: 1,
      cantidad: 1,
      recetas: {
        1: [
          fila(2, 1),
          fila(3, 2, nombre: 'Harina'),
        ],
        2: [fila(3, 4, nombre: 'Harina')],
      },
      idsElaborados: {1, 2},
    );
    expect(r.incompleto, isFalse);
    expect(r.hojas.single.idIngrediente, 3);
    expect(r.hojas.single.cantidad, closeTo(6, 1e-9)); // 4 + 2
  });

  // ── Receta capturada en una presentación (fase 4-bis) ─────────────────────
  // `cantidad_necesaria` se queda como la capturó el usuario (para mostrar
  // «30 Gramo»), y `cantidad_en_base` es lo que descuenta el inventario.

  test('la hoja separa la cantidad capturada de la cantidad en base', () {
    final r = expandirReceta(
      idProducto: 1,
      cantidad: 2, // 2 panes con jamón
      recetas: {
        1: [
          fila(100, 1, nombre: 'Pan', unidad: 'Unidad'),
          fila(101, 30, nombre: 'Jamón', unidad: 'Gramo', base: 0.075),
        ],
      },
      idsElaborados: {1},
    );
    expect(r.incompleto, isFalse);

    final jamon = r.hojas.firstWhere((h) => h.idIngrediente == 101);
    // Lo que se muestra al vendedor: 30 g × 2 panes.
    expect(jamon.cantidad, closeTo(60, 1e-9));
    expect(jamon.unidad, 'Gramo');
    // Lo que descuenta el inventario: 0.075 unidades base × 2.
    expect(jamon.cantidadEnBase, closeTo(0.15, 1e-9));

    final pan = r.hojas.firstWhere((h) => h.idIngrediente == 100);
    // Sin presentación, ambas coinciden: no cambia nada para las heredadas.
    expect(pan.cantidadEnBase, closeTo(pan.cantidad, 1e-9));
  });

  test('un sub-elaborado se expande con la cantidad en base, no con la cruda', () {
    // Plato = 1× «Salsa» en Bolsas; 1 bolsa = 0.5 unidades base de salsa.
    // Salsa = 10× Tomate. Con la cruda se multiplicaría 1×10 (el doble).
    final r = expandirReceta(
      idProducto: 1,
      cantidad: 1,
      recetas: {
        1: [fila(2, 1, nombre: 'Salsa', unidad: 'Bolsa', base: 0.5)],
        2: [fila(3, 10, nombre: 'Tomate')],
      },
      idsElaborados: {1, 2},
    );
    expect(r.incompleto, isFalse);
    expect(r.hojas.single.idIngrediente, 3);
    expect(r.hojas.single.cantidadEnBase, closeTo(5, 1e-9));
    // `cantidad` (pantalla) en una hoja ANIDADA también sale en base: la cadena
    // se multiplica con la cantidad ya convertida del padre. Es solo presentación;
    // lo que se compara y descuenta es `cantidadEnBase`, que aquí coincide.
    expect(r.hojas.single.cantidad, closeTo(5, 1e-9));
  });
}
