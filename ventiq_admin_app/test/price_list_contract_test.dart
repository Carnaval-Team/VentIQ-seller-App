// Contrato de la fase F3 (admin) de «Listas de precios por TPV».
//
// Congela lo que el plan §4.1 y el contrato §6 exigen y que un refactor podría
// romper sin que ningún test de UI lo note:
//  1. El servicio solo escribe por RPC: nada de insert/update/delete a tablas.
//  2. El módulo viejo de precios por TPV ya no existe ni se referencia.
//  3. Permisos: solo gerente (el dueño tiene bypass); el supervisor no entra.
//  4. La ruta y la entrada del menú están registradas y precargadas.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _leer(String ruta) =>
    File(ruta).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  test('el servicio de listas escribe solo por RPC', () {
    final servicio = _leer('lib/services/price_list_service.dart');

    for (final rpc in [
      'fn_lista_precio_guardar',
      'fn_lista_precio_items_guardar',
      'fn_lista_precio_agregar_categoria',
      'fn_lista_precio_ajuste_porcentaje',
      'fn_lista_precio_asignar_tpv',
      'fn_lista_precio_eliminar',
      'fn_lista_precio_historial',
      'fn_lista_precio_por_producto',
    ]) {
      expect(servicio, contains("'$rpc'"), reason: rpc);
    }

    // Sin escritura directa a tablas: ni insert, ni update, ni delete, ni
    // upsert. El contrato prohíbe el fallback (§6 y no_mock_data_contract).
    final escrituras = RegExp(r'\.(insert|update|delete|upsert)\(');
    expect(
      escrituras.hasMatch(servicio),
      isFalse,
      reason: 'PriceListService no puede escribir tablas directamente',
    );
  });

  test('el módulo viejo de precios por TPV está eliminado', () {
    for (final ruta in [
      'lib/services/tpv_price_service.dart',
      'lib/models/tpv_price.dart',
      'lib/models/tpv_price_money.dart',
      'lib/screens/tpv_prices_screen.dart',
      'lib/widgets/tpv_managements/add_price_tpv_product.dart',
      'lib/widgets/tpv_managements/tpv_price.dart',
      'test/tpv_price_money_test.dart',
    ]) {
      expect(File(ruta).existsSync(), isFalse, reason: ruta);
    }

    // Ningún archivo de lib/ consulta la tabla retirada ni su ruta.
    for (final archivo in Directory('lib').listSync(recursive: true)) {
      if (archivo is! File || !archivo.path.endsWith('.dart')) continue;
      final fuente = archivo.readAsStringSync();
      for (final prohibido in [
        'app_dat_precio_tpv',
        '/tpv-prices',
        'tpv_price.',
      ]) {
        expect(
          fuente.contains(prohibido),
          isFalse,
          reason: '${archivo.path} todavía menciona $prohibido',
        );
      }
    }
  });

  test('permisos: price_list solo para gerente y dueño (D8)', () {
    final permisos = _leer('lib/services/permissions_service.dart');
    for (final accion in [
      'price_list.view',
      'price_list.edit',
      'price_list.import',
    ]) {
      expect(
        permisos,
        contains("'$accion': [UserRole.gerente],"),
        reason: accion,
      );
    }
    // El supervisor no gestiona listas: no puede estar en la pantalla.
    final bloque = permisos.substring(
      permisos.indexOf("'/price-lists'"),
      permisos.indexOf('],', permisos.indexOf("'/price-lists'")),
    );
    expect(bloque, contains('UserRole.gerente'));
    expect(bloque, isNot(contains('UserRole.supervisor')));
    expect(permisos, isNot(contains('tpv_price')));
  });

  test('la ruta vive en Productos como pestaña y el menú la precarga', () {
    final main = _leer('lib/main.dart');
    expect(main, contains("'/price-lists': (context) => const PriceListsScreen()"));
    expect(main, isNot(contains("'/tpv-prices'")));

    // La ruta sigue registrada y precargada: es el proxy de permiso que usan la
    // ficha del TPV y el detalle del producto. Lo que desaparece es el ítem.
    final menu = _leer('lib/services/drawer_menu_service.dart');
    expect(menu, contains("'/price-lists'"));

    final drawer = _leer('lib/widgets/admin_drawer.dart');
    expect(drawer, isNot(contains("title: 'Listas de precios',")));

    // En Productos, como pestaña, y solo con permiso de listas.
    final productos = _leer('lib/screens/products_screen.dart');
    expect(productos, contains('PriceListsScreen(embedded: true)'));
    expect(productos, contains("canPerformAction('price_list.view')"));
    expect(productos, contains("Tab(text: 'Listas de precios')"));
    expect(productos, contains("Tab(text: 'Productos')"));

    // La pantalla de listas sabe montarse sin Scaffold.
    final listas = _leer('lib/screens/price_lists/price_lists_screen.dart');
    expect(listas, contains('final bool embedded;'));
    expect(listas, contains('_barraIncrustada'));

    // La ficha del TPV muestra la lista asignada, no la acción vieja.
    final fichaTpv = _leer('lib/widgets/tpv_managements/tpv.dart');
    expect(fichaTpv, isNot(contains("value: 'prices'")));
    expect(fichaTpv, contains('price_list_service.dart'));
    expect(fichaTpv, contains('Lista: '));

    // TpvService deja de leer/escribir el módulo retirado.
    final tpvService = _leer('lib/services/tpv_service.dart');
    expect(tpvService, isNot(contains('app_dat_precio_tpv')));
    expect(tpvService, contains('app_dat_lista_precio_tpv'));
    expect(tpvService, isNot(contains("'es_activo': false")));
    expect(tpvService, isNot(contains("'deleted_at'")));
  });

  test('el detalle del producto monta el bloque de listas (D29)', () {
    for (final pantalla in [
      'lib/screens/product_detail_screen.dart',
      'lib/screens/product_detail_web_screen.dart',
    ]) {
      final fuente = _leer(pantalla);
      expect(fuente, contains('ProductPriceListsBlock'), reason: pantalla);
    }
  });
}
