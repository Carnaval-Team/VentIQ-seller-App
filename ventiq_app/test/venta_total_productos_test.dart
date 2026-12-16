import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_app/models/order.dart';
import 'package:ventiq_app/models/product.dart';
import 'package:ventiq_app/utils/venta_ingredient_consumo.dart';
import 'package:ventiq_app/utils/venta_total_productos.dart';

Product _product({
  required int id,
  required String nombre,
  bool elaborado = false,
}) {
  return Product(
    id: id,
    denominacion: nombre,
    precio: 10,
    cantidad: 0,
    esRefrigerado: false,
    esFragil: false,
    esPeligroso: false,
    esVendible: true,
    esComprable: false,
    esInventariable: true,
    esPorLotes: false,
    esElaborado: elaborado,
    esServicio: false,
    categoria: 'test',
  );
}

OrderItem _item({
  required Product producto,
  required double cantidad,
  int? idPresentacion,
  String? presentacionNombre,
  double? presentacionFactor,
  List<dynamic>? ingredientes,
}) {
  return OrderItem(
    id: 'i-${producto.id}-$cantidad-${idPresentacion ?? 0}',
    producto: producto,
    cantidad: cantidad,
    precioUnitario: 10,
    ubicacionAlmacen: 'A1',
    idPresentacion: idPresentacion,
    presentacionNombre: presentacionNombre,
    presentacionFactor: presentacionFactor,
    ingredientes: ingredientes,
  );
}

void main() {
  test('suma fracciones sin truncar (como el cierre)', () {
    final arroz = _product(id: 1, nombre: 'Arroz');
    final total = sumCantidadProductosVendidos([
      _item(producto: arroz, cantidad: 0.5),
      _item(producto: arroz, cantidad: 0.5),
      _item(producto: arroz, cantidad: 0.5),
    ]);
    expect(total, 1.5);
  });

  test('agrupa por presentación, no solo por nombre', () {
    final aceite = _product(id: 7, nombre: 'Aceite');
    final filas = agruparProductosVentaTotal([
      _item(
        producto: aceite,
        cantidad: 2,
        idPresentacion: 10,
        presentacionNombre: 'Bulto',
        presentacionFactor: 12,
      ),
      _item(
        producto: aceite,
        cantidad: 3,
        idPresentacion: 11,
        presentacionNombre: 'Unidad',
        presentacionFactor: 1,
      ),
      _item(
        producto: aceite,
        cantidad: 1,
        idPresentacion: 10,
        presentacionNombre: 'Bulto',
        presentacionFactor: 12,
      ),
    ]);

    expect(filas.length, 2);
    final bulto = filas.firstWhere((f) => f.nombre.contains('Bulto'));
    final unidad = filas.firstWhere((f) => f.nombre.contains('Unidad'));
    expect(bulto.cantidad, 3);
    expect(unidad.cantidad, 3);
    expect(bulto.cantidadVendidaTexto, '3');
  });

  test('elaborado con ingredientes sigue contando como producto vendido', () {
    final pizza = _product(id: 9, nombre: 'Pizza', elaborado: true);
    final filas = agruparProductosVentaTotal([
      _item(
        producto: pizza,
        cantidad: 2,
        ingredientes: [
          {'nombre_ingrediente': 'Harina', 'cantidad_vendida': 400},
        ],
      ),
    ]);

    expect(filas.length, 1);
    expect(filas.single.nombre, 'Pizza');
    expect(filas.single.cantidad, 2);
    expect(filas.single.esElaborado, isTrue);
    expect(filas.single.cantidadInicialTexto, '-');
  });

  test('combina ventas del turno con movimientos inventario (Disp. y Extrac.)', () {
    final filas = combinarVentasYMovimientos(
      ventasTurno: [
        {
          'id_producto': 7,
          'producto_nombre': 'Aceite',
          'id_variante': null,
          'id_presentacion': 10,
          'presentacion_denominacion': 'Bulto',
          'cantidad_total': 3,
          'precio_unitario_promedio': 120,
          'total_general': 360,
        },
      ],
      movimientos: [
        {
          'id_producto': 7,
          'id_variante': 0,
          'id_presentacion': 10,
          'cantidad_inicial': 10,
          'entradas_periodo': 5,
          'extracciones_periodo': 2,
          'cantidad_final': 10,
          'es_elaborado': false,
          'nombre_producto': 'Aceite',
          'presentacion': 'Bulto',
        },
      ],
    );

    expect(filas.length, 1);
    final f = filas.single;
    expect(f.cantidadVendida, 3);
    expect(f.montoTotal, 360);
    expect(f.precioUnitario, 120);
    expect(f.cantidadInicial, 10);
    expect(f.entradas, 5);
    expect(f.disponible, 15); // inicial + entradas
    expect(f.extracciones, 2); // no ventas
    expect(f.cantidadFinal, 10);
    expect(f.disponibleTexto, '15');
    expect(f.extraccionesTexto, '2');
  });

  test('Gasolina: Disp - Extrac - Vend = Final cuando el período es el del turno', () {
    // Datos reales tienda 44 / turno 34 con fecha de apertura correcta
    // (Inicial 23500 al abrir; no 23100 por el bug UTC→TIMESTAMP).
    final filas = combinarVentasYMovimientos(
      ventasTurno: [
        {
          'id_producto': 167,
          'producto_nombre': 'Gasolina',
          'id_variante': null,
          'id_presentacion': 169,
          'presentacion_denominacion': 'Unidad',
          'cantidad_total': 326,
          'precio_unitario_promedio': 2040,
          'total_general': 665125,
        },
      ],
      movimientos: [
        {
          'id_producto': 167,
          'id_variante': null,
          'id_presentacion': 169,
          'cantidad_inicial': 23500,
          'entradas_periodo': 28500,
          'extracciones_periodo': 0,
          'cantidad_final': 51674,
          'es_elaborado': false,
        },
      ],
    );

    final f = filas.single;
    expect(f.disponible, 52000);
    expect(f.disponible! - (f.extracciones ?? 0) - f.cantidadVendida, f.cantidadFinal);
    expect(f.precioUnitario, closeTo(665125 / 326, 0.01));
  });

  test('formatTimestampForInventarioExport usa hora de pared Havana, no Z', () {
    final apertura = DateTime.parse('2026-12-03 11:21:27.830234-05:00');
    final txt = formatTimestampForInventarioExport(apertura);
    expect(txt.startsWith('2026-12-03 11:21:27'), isTrue);
    expect(txt.contains('Z'), isFalse);
    expect(txt.startsWith('2026-12-03 16:'), isFalse);
  });

  test('monto de línea usa precio unitario × cantidad, no subtotal display', () {
    final arroz = _product(id: 1, nombre: 'Arroz');
    final item = _item(producto: arroz, cantidad: 2.5);
    // precioUnitario del helper es 10 → 25
    expect(montoVentaLinea(item), 25);
  });

  test('print breakdown separa presentaciones y conserva el elaborado', () async {
    final aceite = _product(id: 7, nombre: 'Aceite');
    final pizza = _product(id: 9, nombre: 'Pizza', elaborado: true);

    final breakdown = await buildVentaPrintBreakdown([
      _item(
        producto: aceite,
        cantidad: 2,
        idPresentacion: 10,
        presentacionNombre: 'Bulto',
      ),
      _item(
        producto: aceite,
        cantidad: 3,
        idPresentacion: 11,
        presentacionNombre: 'Unidad',
      ),
      _item(
        producto: pizza,
        cantidad: 1,
        ingredientes: [
          {'nombre_ingrediente': 'Harina', 'cantidad_vendida': 200},
        ],
      ),
    ]);

    expect(breakdown.productosPorNombre['Aceite · Bulto'], 2);
    expect(breakdown.productosPorNombre['Aceite · Unidad'], 3);
    expect(breakdown.productosPorNombre['Pizza'], 1);
    expect(breakdown.ingredientesConsumo.single.nombre, 'Harina');
  });
}
