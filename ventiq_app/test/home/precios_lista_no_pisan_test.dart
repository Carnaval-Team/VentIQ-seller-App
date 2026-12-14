// Regresión del fallo medido en la tienda 44 (2026-12-14): la ficha y la vista
// rápida mostraban el precio general (2 550) en vez del de la lista (2 125)
// cuando el servidor ya lo resolvía.
//
// Causa: `ProductDetailService.aplicarPreciosVigentes` leía
// `app_v_precio_venta_vigente` (que NO conoce las listas) y **pisaba**
// `precio`/`precioUsd` con el general, dejando `origenPrecio: lista`. Como
// `aplicarListaAProducto` es idempotente con una lista ya resuelta, el precio
// general se quedaba hasta la venta.
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_app/models/home_catalogo.dart';
import 'package:ventiq_app/models/product.dart';
import 'package:ventiq_app/services/product_detail_service.dart';

Product _producto({
  required double precio,
  double? precioUsd,
  String? origenPrecio,
  int? idLista,
  double? precioCup,
  double? precioGeneralCup,
  double? precioGeneralUsd,
  List<ProductVariant> variantes = const [],
}) {
  return Product(
    id: 167,
    denominacion: 'Gasolina',
    precio: precio,
    precioUsd: precioUsd,
    origenPrecio: origenPrecio,
    idLista: idLista,
    precioCup: precioCup,
    precioGeneralCup: precioGeneralCup,
    precioGeneralUsd: precioGeneralUsd,
    cantidad: 100,
    esRefrigerado: false,
    esFragil: false,
    esPeligroso: false,
    esVendible: true,
    esComprable: true,
    esInventariable: true,
    esPorLotes: false,
    esElaborado: false,
    esServicio: false,
    categoria: 'Bebidas',
    variantes: variantes,
  );
}

void main() {
  final filasVigentesGenerales = <dynamic>[
    {'id_variante': null, 'precio_venta_cup': 2550, 'precio_venta_usd': 3},
  ];

  test('no pisa el precio de lista ya resuelto por el servidor', () {
    final producto = _producto(
      precio: 2125,
      precioUsd: 2.5,
      origenPrecio: 'lista',
      idLista: 11,
      precioCup: 2125,
      precioGeneralCup: 2550,
      precioGeneralUsd: 3,
      variantes: [
        ProductVariant(
          id: 1,
          nombre: 'Variante 1',
          precio: 2550,
          precioUsd: 3,
          cantidad: 100,
        ),
      ],
    );

    final resultado = ProductDetailService.aplicarPreciosVigentes(
      producto,
      filasVigentesGenerales,
    );

    expect(resultado.precio, 2125, reason: 'se cobra el de la lista');
    expect(resultado.precioUsd, 2.5);
    expect(resultado.origenPrecio, 'lista');
    // La referencia general sí se completa (D5).
    expect(resultado.precioGeneralCup, 2550);
    expect(resultado.precioGeneralUsd, 3);

    // D3b: la variante sin precio propio hereda la base, y por tanto la lista.
    expect(resultado.variantes.first.precio, 2125);
    expect(resultado.variantes.first.origenPrecio, 'lista');
    expect(resultado.variantes.first.precioGeneralCup, 2550);
  });

  test('un producto general sigue tomando el precio vigente', () {
    final producto = _producto(
      precio: 2000,
      precioUsd: 2,
      origenPrecio: 'general',
    );

    final resultado = ProductDetailService.aplicarPreciosVigentes(
      producto,
      filasVigentesGenerales,
    );

    expect(resultado.precio, 2550);
    expect(resultado.precioUsd, 3);
    expect(resultado.origenPrecio, 'general');
  });

  // La tarjeta del catálogo se construye desde el JSON de la RPC (v4): `precio`
  // sigue siendo el general, así que la tarjeta mostraba 2 550 aunque la ficha
  // ya cobrara 2 125. `fromJson` debe usar el precio de la lista como efectivo.
  group('Product.fromJson con origen lista', () {
    test('usa el CUP y el USD de la lista y guarda el general', () {
      final producto = Product.fromJson({
        'id': 167,
        'denominacion': 'Gasolina',
        'precio': 2550,
        'precio_venta_usd': 3,
        'precio_lista_cup': 2125,
        'precio_lista_usd': 2.5,
        'origen_precio': 'lista',
        'id_lista': 11,
        'tasa_lista': 850,
        'metodo_redondeo': 'REDONDEAR_A_MULT_5_POR_EXCESO',
        'cantidad': 100,
        'es_vendible': true,
        'categoria': 'Bebidas',
      });

      expect(producto.precio, 2125);
      expect(producto.precioUsd, 2.5);
      expect(producto.precioCup, 2125);
      expect(producto.origenPrecio, 'lista');
      expect(producto.precioGeneralCup, 2550);
      expect(producto.precioGeneralUsd, 3);
    });

    test('sin lista, `precio` manda (no se toca)', () {
      final producto = Product.fromJson({
        'id': 167,
        'denominacion': 'Gasolina',
        'precio': 2550,
        'precio_venta_usd': 3,
        'origen_precio': 'general',
        'cantidad': 1,
      });

      expect(producto.precio, 2550);
    });

    test('el ida y vuelta por toJson conserva el precio de lista', () {
      final original = Product.fromJson({
        'id': 167,
        'denominacion': 'Gasolina',
        'precio': 2550,
        'precio_venta_usd': 3,
        'precio_lista_cup': 2125,
        'precio_lista_usd': 2.5,
        'origen_precio': 'lista',
        'id_lista': 11,
        'cantidad': 1,
      });

      final reconstruido = Product.fromJson(original.toJson());

      expect(reconstruido.precio, 2125);
      expect(reconstruido.precioUsd, 2.5);
      expect(reconstruido.origenPrecio, 'lista');
      expect(reconstruido.precioGeneralCup, 2550);
    });

    test('la variante con origen lista toma su precio de lista', () {
      final variante = ProductVariant.fromJson({
        'id': 1,
        'nombre': 'Variante 1',
        'precio': 2550,
        'precio_lista_cup': 2125,
        'precio_lista_usd': 2.5,
        'origen_precio': 'lista',
        'cantidad': 10,
      });

      expect(variante.precio, 2125);
      expect(variante.precioUsd, 2.5);
      expect(variante.origenPrecio, 'lista');
    });
  });

  // Tercera ruta que pintaba el general: la tarjeta del Home y su drawer, que
  // salen de `get_productos_by_categoria_tpv_search_meta_v4` y se mapean a
  // `HomeProducto` (no a `Product`).
  group('HomeProducto.fromJson con origen lista', () {
    test('usa el CUP de la lista', () {
      final p = HomeProducto.fromJson({
        'id_producto': 167,
        'denominacion': 'Gasolina',
        'precio_venta': 2550,
        'precio_lista_cup': 2125,
        'origen_precio': 'lista',
        'stock_disponible': 10,
        'tiene_stock': true,
      });

      expect(p.precio, 2125);
      expect(p.nombre, 'Gasolina');
    });

    test('sin lista manda el precio general', () {
      final p = HomeProducto.fromJson({
        'id_producto': 167,
        'denominacion': 'Gasolina',
        'precio_venta': 2550,
        'origen_precio': 'general',
        'stock_disponible': 10,
        'tiene_stock': true,
      });

      expect(p.precio, 2550);
    });
  });
}
