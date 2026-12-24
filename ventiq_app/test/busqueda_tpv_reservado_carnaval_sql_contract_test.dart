import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato del parche de reservas de Carnaval en la búsqueda global del TPV.
///
/// Una reserva de Carnaval solo puede descontar stock del almacén del TPV al
/// que está ligada su ubicación. La búsqueda sumaba todos los carritos del
/// producto, aunque `relation_products_carnaval.id_ubicacion` apuntara a otro
/// almacén (el detalle sí filtra por ubicación).
///
/// Esto no ejecuta PostgreSQL: comprueba el script que reemplaza el cuerpo vivo
/// con `pg_get_functiondef`. La ejecución real se valida en newa.
void main() {
  const String rutaParche =
      '../sql_updates/fix_busqueda_tpv_reservado_carnaval_por_almacen.sql';
  const String rutaRollback =
      '../sql_updates/fix_busqueda_tpv_reservado_carnaval_por_almacen_rollback.sql';

  String leer(String ruta) {
    final File f = File(ruta);
    expect(f.existsSync(), isTrue, reason: 'falta $ruta');
    return f.readAsStringSync();
  }

  late String sql;
  late String rollback;

  setUpAll(() {
    sql = leer(rutaParche).toLowerCase();
    rollback = leer(rutaRollback).toLowerCase();
  });

  test('parchea las dos RPC vivas de la búsqueda, no el detalle', () {
    expect(
      sql,
      contains('get_productos_by_categoria_tpv_search_meta_v4'),
      reason: 'la búsqueda del TPV llama primero a la v4',
    );
    expect(
      sql,
      contains('get_productos_by_categoria_tpv_search_meta_v3'),
      reason: 'la v3 es el fallback de la búsqueda',
    );
    expect(
      sql,
      isNot(contains('create or replace function public.get_detalle_producto')),
      reason: 'el detalle ya filtra por ubicación; no hay que tocarlo',
    );
    expect(
      sql,
      isNot(contains('drop function')),
      reason: 'se reemplaza el cuerpo sin cambiar firma ni permisos',
    );
  });

  test('la reserva se acota a las ubicaciones del almacén del TPV', () {
    // El join nuevo va dentro de la subconsulta de reservado_carnaval, que es
    // el único lugar del cuerpo con este join de Carrito.
    expect(
      sql,
      contains(
        'join carnavalapp."carrito" cart on cart.product_id = rpc.id_producto_carnaval',
      ),
    );
    expect(
      sql,
      contains(
        'join public.app_dat_layout_almacen la_carnaval '
        'on la_carnaval.id = rpc.id_ubicacion '
        'and la_carnaval.id_almacen = v_id_almacen',
      ),
    );

    // Si el cuerpo vivo cambiara y el ancla no apareciera exactamente una vez,
    // el script debe abortar en vez de reemplazar otra parte de la función.
    expect(sql, contains('if v_anclas <> 1 then'));
    expect(sql, contains('raise exception'));
    expect(sql, contains('la_carnaval'));
    expect(sql, contains('v_id_almacen'));
  });

  test('es idempotente al reaplicar y tolera CRLF', () {
    expect(sql, contains("replace(pg_get_functiondef"));
    expect(sql, contains("e'\\r\\n'"));
    expect(sql, contains("e'\\n'"));
    expect(
      sql,
      contains(
        "if position('la_carnaval.id_almacen = v_id_almacen' in d) > 0 then",
      ),
      reason: 'si la función ya está parcheada se salta sin volver a cambiar',
    );
    expect(sql, contains('continue;'));
  });

  test('el rollback quita exactamente el join agregado', () {
    expect(rollback, contains('get_productos_by_categoria_tpv_search_meta_v4'));
    expect(rollback, contains('get_productos_by_categoria_tpv_search_meta_v3'));
    expect(
      rollback,
      contains(
        'join public.app_dat_layout_almacen la_carnaval '
        'on la_carnaval.id = rpc.id_ubicacion '
        'and la_carnaval.id_almacen = v_id_almacen',
      ),
    );
    expect(rollback, contains('replace('));
    expect(rollback, contains('if position('));
    expect(rollback, isNot(contains('drop function')));
  });
}
