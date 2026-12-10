import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/services/drawer_menu_service.dart';
import 'package:ventiq_admin_app/widgets/admin_drawer.dart';

/// Fase 3 del dashboard de Fondo de Inversión: las cuatro entradas que el
/// resumen ya ofrece se ocultan del menú **solo** a quien puede ver el fondo.
void main() {
  const rutasResumen = [
    '/compras',
    '/compras/pendientes',
    '/compras/facturas',
    '/reportes',
  ];

  group('ocultaEnDrawer', () {
    test('oculta las cuatro rutas al dueño/gerente', () {
      for (final ruta in rutasResumen) {
        expect(
          ocultaEnDrawer(ruta, fondoVisible: true),
          isTrue,
          reason: '$ruta debería ocultarse cuando el fondo es visible',
        );
      }
    });

    test('el almacenero conserva pendientes y facturas', () {
      // El almacenero no ve /fondo-inversion: si se le ocultaran, no tendría
      // otra puerta a las pantallas que usa para recibir.
      for (final ruta in rutasResumen) {
        expect(
          ocultaEnDrawer(ruta, fondoVisible: false),
          isFalse,
          reason: '$ruta no debe ocultarse sin fondo visible',
        );
      }
    });

    test('sin visibilidad cargada falla abierta', () {
      // `DrawerMenuService.visible` devuelve false hasta que `prepare()` corre:
      // el menú debe mostrar las entradas, no quedarse mudo.
      expect(ocultaEnDrawer('/compras', fondoVisible: false), isFalse);
    });

    test('no oculta el propio fondo ni el resto del menú', () {
      for (final ruta in const [
        '/fondo-inversion',
        '/products',
        '/sales',
        '/inventario',
        '/settings',
        '/workers',
      ]) {
        expect(
          ocultaEnDrawer(ruta, fondoVisible: true),
          isFalse,
          reason: '$ruta no forma parte del resumen del fondo',
        );
      }
    });
  });

  group('AdminDrawer', () {
    final fuente = File('lib/widgets/admin_drawer.dart').readAsStringSync();

    test('condiciona los cuatro bloques sin borrar sus rutas', () {
      for (final ruta in rutasResumen) {
        expect(
          fuente.contains("if (!_oculta('$ruta'))"),
          isTrue,
          reason: 'el bloque de $ruta debe quedar condicionado',
        );
        // La ruta sigue montada dentro del bloque: ocultar, no eliminar.
        expect(
          fuente.contains("'$ruta'"),
          isTrue,
          reason: 'la ruta $ruta no debe borrarse del drawer',
        );
      }
    });

    test('la condición depende de la visibilidad del fondo', () {
      expect(
        fuente,
        contains("DrawerMenuService.visible('/fondo-inversion')"),
      );
    });

    test('la caché de visibilidad no se entera: las rutas siguen en el menú', () {
      // `DrawerMenuService.routes` alimenta `prepare()`; si se quitara la ruta,
      // el deep link seguiría vivo pero el guard perdería la decisión cacheada.
      for (final ruta in rutasResumen) {
        expect(
          DrawerMenuService.routes,
          contains(ruta),
          reason: '$ruta debe seguir en DrawerMenuService.routes',
        );
      }
    });
  });
}
