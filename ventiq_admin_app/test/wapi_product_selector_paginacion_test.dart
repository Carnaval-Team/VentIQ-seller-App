// Paginación y selección del selector WAPI de productos, sin red.
//
// La fuente es `fn_wapi_catalogo_tienda`, que SÍ devuelve `total_count`: la
// señal de "quedan páginas" pasa a ser "lo cargado no alcanza el total" (ya no
// "la página vino completa"). Estas pruebas fijan esa lógica (fusionar sin
// duplicar, `hayMas`, offset, reinicio), la selección masiva con los topes D9 y
// la limpieza del alcance.

import 'package:flutter_test/flutter_test.dart';

import 'package:ventiq_admin_app/models/wapi_catalogo_producto.dart';
import 'package:ventiq_admin_app/screens/wapi_product_selector_screen.dart';
import 'package:ventiq_admin_app/services/wapi_catalogo_service.dart';

WapiCatalogoProducto _prod(
  int id, {
  double? precio = 10,
  String imagen = 'https://ejemplo/x.png',
  bool stockConocido = true,
  bool tieneStock = true,
  double? cantidadBase = 5,
}) =>
    WapiCatalogoProducto(
      idProducto: id,
      denominacion: 'Producto $id',
      categoriaNombre: 'Categoría',
      imagen: imagen,
      precioCup: precio,
      stockConocido: stockConocido,
      tieneStock: tieneStock,
      cantidadBase: cantidadBase,
    );

/// Productos con ids consecutivos, como los que devolvería una página del RPC.
List<WapiCatalogoProducto> _pagina(int desde, int cantidad) =>
    List<WapiCatalogoProducto>.generate(cantidad, (i) => _prod(desde + i));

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

  group('wapiHayMas (total_count)', () {
    test('false cuando no hay total o ya se cargó todo', () {
      expect(wapiHayMas(0, 0), isFalse);
      expect(wapiHayMas(20, 20), isFalse);
      expect(wapiHayMas(27, 27), isFalse);
      expect(wapiHayMas(30, 27), isFalse);
    });

    test('true sólo si lo cargado no alcanza el total', () {
      expect(wapiHayMas(0, 27), isTrue);
      expect(wapiHayMas(20, 27), isTrue);
      expect(wapiHayMas(26, 27), isTrue);
    });

    test('un total negativo no inventa páginas', () {
      expect(wapiHayMas(5, -1), isFalse);
    });
  });

  group('WapiPaginacion', () {
    test('dos páginas: total exacto cierra la paginación', () {
      final pag = WapiPaginacion(pageSize: 20);
      expect(pag.offset, 0);
      expect(pag.hayMas, isFalse);
      expect(pag.items, isEmpty);

      pag.aplicarPagina(_pagina(1, 20), total: 27);
      expect(pag.offset, 20);
      expect(pag.totalCount, 27);
      expect(pag.hayMas, isTrue);
      expect(pag.items, hasLength(20));

      pag.aplicarPagina(_pagina(21, 7), total: 27);
      expect(pag.offset, 27);
      expect(pag.hayMas, isFalse);
      expect(pag.items.map((p) => p.idProducto).first, 1);
      expect(pag.items.map((p) => p.idProducto).last, 27);
      expect(pag.items, hasLength(27));
    });

    test('una página corta NO cierra la paginación si el total es mayor', () {
      // Cambio de contrato: antes "página incompleta = última". Con
      // `total_count` manda el total del servidor (p. ej. el backend devolvió
      // menos filas que el límite por lo que sea).
      final pag = WapiPaginacion(pageSize: 20);

      pag.aplicarPagina(_pagina(1, 2), total: 10);

      expect(pag.offset, 2);
      expect(pag.totalCount, 10);
      expect(pag.hayMas, isTrue);
    });

    test('sin total en la página usa el que ya conocía', () {
      final pag = WapiPaginacion(pageSize: 20);
      pag.aplicarPagina(_pagina(1, 20), total: 40);

      pag.aplicarPagina(_pagina(21, 5));

      expect(pag.totalCount, 40);
      expect(pag.hayMas, isTrue);
      expect(pag.items, hasLength(25));
    });

    test('el offset avanza por filas del servidor, no por filas fusionadas', () {
      final pag = WapiPaginacion(pageSize: 3);

      // Tres filas del servidor, una repetida: la lista crece 2, el offset 3.
      pag.aplicarPagina([_prod(1), _prod(2), _prod(2)], total: 6);

      expect(pag.items.map((p) => p.idProducto).toList(), [1, 2]);
      expect(pag.offset, 3);
      expect(pag.hayMas, isTrue);
    });

    test('reinicio tras nueva búsqueda: items, offset, total y hayMas a cero',
        () {
      final pag = WapiPaginacion(pageSize: 2);
      pag.aplicarPagina(_pagina(1, 2), total: 4);
      pag.aplicarPagina(_pagina(3, 2), total: 4);
      expect(pag.offset, 4);
      expect(pag.items, hasLength(4));

      // _reload() llama a reiniciar() antes de volver a consultar.
      pag.reiniciar();

      expect(pag.items, isEmpty);
      expect(pag.offset, 0);
      expect(pag.totalCount, 0);
      expect(pag.hayMas, isFalse);

      // La consulta nueva arranca desde cero y no arrastra ids viejos.
      pag.aplicarPagina(_pagina(9, 1), total: 1);
      expect(pag.items.map((p) => p.idProducto).toList(), [9]);
      expect(pag.offset, 1);
      expect(pag.hayMas, isFalse);
    });
  });

  group('selección total y topes D9', () {
    test('sólo selecciona productos publicables', () {
      final productos = [
        _prod(1),
        _prod(2, precio: 0), // sin precio vigente
        _prod(3, imagen: ''), // sin imagen
        _prod(4),
      ];

      final ids = wapiIdsSeleccionables(productos, tope: 10);

      expect(ids, [1, 4]);
    });

    test('respeta el tope y no repite ids', () {
      final ids = wapiIdsSeleccionables(
        [_prod(1), _prod(1), _prod(2), _prod(3)],
        tope: 2,
      );
      expect(ids, [1, 2]);
    });

    test('los umbrales de D9 son 150 (aviso) y 300 (bloqueo)', () {
      expect(seleccionarTodoTope(0), WapiTopeSeleccion.permite);
      expect(seleccionarTodoTope(149), WapiTopeSeleccion.permite);
      expect(seleccionarTodoTope(kAvisoProductosDifusion),
          WapiTopeSeleccion.aviso);
      expect(seleccionarTodoTope(299), WapiTopeSeleccion.aviso);
      expect(seleccionarTodoTope(kMaxProductosDifusion),
          WapiTopeSeleccion.bloqueo);
      expect(seleccionarTodoTope(301), WapiTopeSeleccion.bloqueo);
    });
  });

  group('alcance normalizado', () {
    test('mismo almacén conserva la ubicación elegida', () {
      final r = wapiAlcanceNormalizado(
        idAlmacenActual: 7,
        idAlmacenNuevo: 7,
        idUbicacionNueva: 12,
      );
      expect(r.idAlmacen, 7);
      expect(r.idUbicacion, 12);
    });

    test('cambiar de almacén descarta la ubicación del anterior', () {
      final r = wapiAlcanceNormalizado(
        idAlmacenActual: 7,
        idAlmacenNuevo: 8,
        idUbicacionNueva: 12,
      );
      expect(r.idAlmacen, 8);
      expect(r.idUbicacion, isNull);
    });

    test('volver a "Toda la tienda" limpia almacén y ubicación', () {
      final r = wapiAlcanceNormalizado(
        idAlmacenActual: 7,
        idAlmacenNuevo: null,
        idUbicacionNueva: 12,
      );
      expect(r.idAlmacen, isNull);
      expect(r.idUbicacion, isNull);
    });
  });

  test('la selección devuelta al padre lleva el alcance', () {
    final sel = WapiProductSelection(
      ids: const [1, 2],
      soloDisponibles: true,
      idAlmacen: 7,
      idUbicacion: 12,
    );
    expect(sel.ids, [1, 2]);
    expect(sel.soloDisponibles, isTrue);
    expect(sel.idAlmacen, 7);
    expect(sel.idUbicacion, 12);
  });
}
