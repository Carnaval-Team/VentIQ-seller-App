import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_app/models/home_catalogo.dart';
import 'package:ventiq_app/services/home_catalog_service.dart';

/// Lectura del bundle del Home (`get_home_bundle_tpv_v1`).
///
/// La forma del JSON es la que devolvió newa al medirlo (tienda 4 / TPV 3), con
/// las claves ya alineadas con `HomeProducto.fromJson`.
Map<String, dynamic> _bundle({
  List<Map<String, dynamic>>? productos,
  bool hayMas = true,
  Object? siguiente = 5,
}) {
  final List<Map<String, dynamic>> filas =
      productos ??
      <Map<String, dynamic>>[
        <String, dynamic>{
          'id_producto': 2,
          'sku': 'BEB-RE-13093',
          'denominacion': 'Agua Pura',
          'um': 'un',
          'id_categoria': 2,
          'categoria_nombre': 'Bebidas',
          'id_subcategoria': 2,
          'subcategoria_nombre': 'Refresco',
          'precio_venta': 8000.0,
          'precio_lista_cup': 8000.0,
          'precio_usd': 9.41,
          'origen_precio': 'general',
          'id_lista': null,
          'stock_disponible': 21066.0,
          'tiene_stock': true,
          'imagen': '',
          'codigo_barras': '',
          'es_vendible': true,
          'es_refrigerado': false,
          'es_fragil': false,
          'metadata': <String, dynamic>{
            'es_elaborado': false,
            'es_servicio': false,
            'es_paquete': false,
          },
        },
        <String, dynamic>{
          'id_producto': 5,
          'sku': 'PLA-AR-08992',
          'denominacion': 'Arroz Moro',
          'id_categoria': 4,
          'categoria_nombre': 'Platos Principales',
          'precio_venta': 858.50,
          'precio_lista_cup': 900.0,
          'origen_precio': 'lista',
          'stock_disponible': 1,
          'tiene_stock': true,
          'metadata': <String, dynamic>{'es_elaborado': true},
        },
      ];

  return <String, dynamic>{
    'generado_en': '2026-12-18T00:00:00Z',
    'categorias': <dynamic>[],
    'subcategorias': <dynamic>[],
    'productos': filas,
    'hay_mas': hayMas,
    'siguiente_id': siguiente,
    'limite': 50,
  };
}

void main() {
  group('parsearBundle', () {
    test('lee los productos con las claves del modelo', () {
      final ({List<HomeProducto> productos, PaginaProductos pagina}) leido =
          HomeCatalogService.parsearBundle(_bundle());

      expect(leido.productos.length, 2);

      final HomeProducto agua = leido.productos.first;
      expect(agua.id, 2);
      expect(agua.nombre, 'Agua Pura');
      expect(agua.sku, 'BEB-RE-13093');
      // `stock_disponible` es la clave que ya leía el modelo.
      expect(agua.stock, 21066);
      expect(agua.tieneStock, isTrue);
      expect(agua.categoriaNombre, 'Bebidas');
      expect(agua.subcategoriaNombre, 'Refresco');
      expect(agua.esElaborado, isFalse);
    });

    test('respeta el precio de lista del TPV cuando `origen_precio` es lista', () {
      final ({List<HomeProducto> productos, PaginaProductos pagina}) leido =
          HomeCatalogService.parsearBundle(_bundle());
      final HomeProducto arroz = leido.productos.last;

      expect(arroz.precio, 900.0, reason: 'debe usar precio_lista_cup');
      expect(arroz.esElaborado, isTrue);
    });

    test('la paginación viene de hay_mas y siguiente_id', () {
      final ({List<HomeProducto> productos, PaginaProductos pagina}) leido =
          HomeCatalogService.parsearBundle(_bundle());

      expect(leido.pagina.hayMas, isTrue);
      expect(leido.pagina.siguienteId, 5);
    });

    test('sin siguiente_id no hay página aunque diga hay_mas', () {
      final ({List<HomeProducto> productos, PaginaProductos pagina}) leido =
          HomeCatalogService.parsearBundle(
            _bundle(hayMas: true, siguiente: null),
          );

      expect(leido.pagina.hayMas, isFalse);
      expect(leido.pagina.siguienteId, isNull);
    });

    test('un bundle vacío no rompe nada', () {
      final ({List<HomeProducto> productos, PaginaProductos pagina}) leido =
          HomeCatalogService.parsearBundle(
            _bundle(productos: <Map<String, dynamic>>[], hayMas: false),
          );

      expect(leido.productos, isEmpty);
      expect(leido.pagina.hayMas, isFalse);
    });

    test('una fila incompleta no revienta el nivel', () {
      final ({List<HomeProducto> productos, PaginaProductos pagina}) leido =
          HomeCatalogService.parsearBundle(
            _bundle(
              productos: <Map<String, dynamic>>[
                <String, dynamic>{'id_producto': 9},
              ],
              hayMas: false,
            ),
          );

      expect(leido.productos.single.id, 9);
      expect(leido.productos.single.nombre, 'Sin nombre');
      expect(leido.productos.single.tieneStock, isFalse);
    });
  });
}
