import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// El parche de devolución repone la traza real de la extracción.
/// Inspecciona el archivo; no sustituye ejecutarlo en PostgreSQL.
void main() {
  final sql = File(
    '../sql_updates/fix_devolucion_inventario_por_traza.sql',
  ).readAsStringSync();

  test('parchea las tres funciones que devuelven inventario', () {
    for (final firma in <String>[
      'public.fn_registrar_cambio_estado_operacion(bigint,smallint,uuid)',
      'public.fn_registrar_cambio_estado_operacion_mejorado(bigint,smallint,uuid)',
      'public.cambiar_estado_operacion(bigint,integer,uuid)',
    ]) {
      expect(sql, contains(firma));
    }
  });

  test('repone el neto en la zona de la traza y no duplica la receta', () {
    expect(sql, contains('restituye por la traza de la extraccion'));
    expect(sql, contains('ip.id_extraccion = v_productos_extraidos.id'));
    expect(sql, contains('ip.id_ubicacion IS NOT NULL'));
    expect(sql, contains('sum(ip.cantidad_inicial - COALESCE(ip.cantidad_final, 0))'));
    expect(sql, contains('ip_traza.id_extraccion = ep.id'));
    expect(sql, contains('CONTINUE;'));
  });

  test('aborta si el cuerpo vivo no es el esperado y no se duplica', () {
    expect(sql, contains('no se parchea'));
    expect(sql, contains('restituye por la traza de la extraccion'));
    expect(sql, contains('CONTINUE;'));
    expect(sql, contains('cobro_diferido'));
    expect(sql, contains('v_es_recepcion'));
  });
}
