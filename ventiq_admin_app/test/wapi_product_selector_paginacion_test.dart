// Paginación del selector WAPI de productos, sin red.
//
// El RPC `get_productos_marketplace` devuelve una tabla paginada por
// `limit_param`/`offset_param` y NO devuelve un total: la única señal de que
// quedan filas es que la página venga completa. Estas pruebas fijan esa
// lógica (fusionar sin duplicar, `hayMas`, offset y reinicio por búsqueda).

import 'package:flutter_test/flutter_test.dart';

import '../lib/screens/wapi_product_selector_screen.dart';
// La pantalla importa pero no re-exporta el modelo, así que el test lo trae
// directamente.
import '../lib/services/marketplace_product_service.dart';

MarketplaceProduct _prod(int id) => MarketplaceProduct(
      idProducto: id,
      denominacion: 'Producto $id',
      categoriaNombre: 'Categoría',
      precioVenta: 10,
      imagen: 'https://ejemplo/$id.png',
      stockDisponible: 5,
      tieneStock: true,
    );

/// Productos con ids consecutivos, como los que devolvería una página del RPC.
List<MarketplaceProduct> _pagina(int desde, int cantidad) =>
    List<MarketplaceProduct>.generate(cantidad, (i) => _prod(desde + i));

void main() {
  group('wapiFusionarSinDuplicados', () {
    test('fusiona sin duplicar por id y conserva el orden del servidor', () {
      final actuales = [_prod(1), _prod(2), _prod(3)];
      final nuevas = [_prod(3), _prod(4), _prod(1), _prod(5)];

      final fusionados = wapiFusionarSinDuplicados(actuales, nuevas);

      expect(fusionados.map((p) => p.idProducto).toList(), [1, 2, 3, 4, 5]);
      expect(fusionados, hasLength(5));
    });

    test('deduplica también dentro de una misma página', () {
      // El join del RPC con subcategorías puede repetir el mismo producto.
      final pagina = [_prod(7), _prod(8), _prod(7), _prod(9)];

      final fusionados = wapiFusionarSinDuplicados(const [], pagina);

      expect(fusionados.map((p) => p.idProducto).toList(), [7, 8, 9]);
    });

    test('no muta las listas de entrada', () {
      final actuales = [_prod(1)];
      final nuevas = [_prod(1), _prod(2)];

      wapiFusionarSinDuplicados(actuales, nuevas);

      expect(actuales, hasLength(1));
      expect(nuevas, hasLength(2));
    });

    test('una página sin filas deja la lista como estaba', () {
      final actuales = [_prod(1), _prod(2)];

      final fusionados = wapiFusionarSinDuplicados(actuales, const []);

      expect(fusionados.map((p) => p.idProducto).toList(), [1, 2]);
    });
  });

  group('wapiHayMas', () {
    test('false cuando la página viene incompleta', () {
      expect(wapiHayMas(19, 20), isFalse);
      expect(wapiHayMas(7, 20), isFalse);
      expect(wapiHayMas(0, 20), isFalse);
    });

    test('true sólo si la página vino completa', () {
      expect(wapiHayMas(20, 20), isTrue);
      expect(wapiHayMas(21, 20), isTrue);
    });

    test('un pageSize inválido no inventa páginas', () {
      expect(wapiHayMas(20, 0), isFalse);
      expect(wapiHayMas(20, -1), isFalse);
    });
  });

  group('WapiPaginacion', () {
    test('offset correcto tras dos páginas', () {
      final pag = WapiPaginacion(pageSize: 20);
      expect(pag.offset, 0);
      expect(pag.hayMas, isTrue);
      expect(pag.items, isEmpty);

      pag.aplicarPagina(_pagina(1, 20));
      expect(pag.offset, 20);
      expect(pag.hayMas, isTrue);
      expect(pag.items, hasLength(20));

      pag.aplicarPagina(_pagina(21, 7));
      expect(pag.offset, 27);
      expect(pag.hayMas, isFalse);
      expect(pag.items.map((p) => p.idProducto).first, 1);
      expect(pag.items.map((p) => p.idProducto).last, 27);
      expect(pag.items, hasLength(27));
    });

    test('el offset avanza por filas del servidor, no por filas fusionadas', () {
      final pag = WapiPaginacion(pageSize: 3);

      // Tres filas del servidor, una repetida: la lista crece 2, el offset 3.
      pag.aplicarPagina([_prod(1), _prod(2), _prod(2)]);

      expect(pag.items.map((p) => p.idProducto).toList(), [1, 2]);
      expect(pag.offset, 3);
      expect(pag.hayMas, isTrue);

      // La página siguiente no repite lo ya visto gracias a la deduplicación.
      pag.aplicarPagina([_prod(2), _prod(3), _prod(4)]);
      expect(pag.items.map((p) => p.idProducto).toList(), [1, 2, 3, 4]);
      expect(pag.offset, 6);
      expect(pag.hayMas, isTrue);
    });

    test('reinicio tras nueva búsqueda: items, offset y hayMas a cero', () {
      final pag = WapiPaginacion(pageSize: 2);
      pag.aplicarPagina(_pagina(1, 2));
      pag.aplicarPagina(_pagina(3, 2));
      expect(pag.offset, 4);
      expect(pag.items, hasLength(4));

      // _reload() llama a reiniciar() antes de volver a consultar.
      pag.reiniciar();

      expect(pag.items, isEmpty);
      expect(pag.offset, 0);
      expect(pag.hayMas, isTrue);

      // La consulta nueva arranca desde cero y no arrastra ids viejos.
      pag.aplicarPagina(_pagina(9, 1));
      expect(pag.items.map((p) => p.idProducto).toList(), [9]);
      expect(pag.offset, 1);
      expect(pag.hayMas, isFalse);
    });

    test('página corta tras una completa cierra la paginación', () {
      final pag = WapiPaginacion(pageSize: 5);
      pag.aplicarPagina(_pagina(1, 5));
      expect(pag.hayMas, isTrue);

      pag.aplicarPagina(_pagina(6, 5));
      expect(pag.offset, 10);
      expect(pag.hayMas, isTrue);

      pag.aplicarPagina(_pagina(11, 2));
      expect(pag.offset, 12);
      expect(pag.hayMas, isFalse);
      expect(pag.items, hasLength(12));
    });
  });
}
