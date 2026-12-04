import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato de la fase 4: liquidación general, destino de la ganancia
/// y pendiente acumulado. No ejecuta la migración.
void main() {
  const dir = 'lib/sql/devolucion_capital';
  final sql = File('$dir/04_liquidacion_general.sql').readAsStringSync();
  final verify = File(
    '$dir/verify/04_liquidacion_general.sql',
  ).readAsStringSync();

  String sentencias(String fuente) {
    final sinComentarios = fuente
        .split('\n')
        .map((l) {
          final i = l.indexOf('--');
          return i >= 0 ? l.substring(0, i) : l;
        })
        .join('\n');
    return sinComentarios.replaceAll(RegExp(r"'(?:[^']|'')*'"), "''");
  }

  test('la migración abre y cierra transacción', () {
    expect(RegExp(r'(^|\n)BEGIN;').hasMatch(sql), isTrue);
    expect(sql.trimRight(), endsWith('COMMIT;'));
  });

  test('el FIFO, la vista y el destino de la ganancia nacen juntos', () {
    expect(sql, contains('CREATE TABLE IF NOT EXISTS public.fdi_dat_venta_linea'));
    expect(sql, contains('ENABLE ROW LEVEL SECURITY'));
    expect(sql, contains('CREATE POLICY fdi_venta_linea_select'));
    expect(sql, contains('CREATE VIEW public.fdi_v_pendiente_pagar'));
    expect(sql, contains('security_invoker = true'));
    expect(sql, contains("'reparto_ganancia'"));
    expect(sql, contains('destinos_ganancia'));
    expect(sql, contains('fn_fdi_registrar_devolucion_general'));
    expect(sql, contains('capital_a_devolver'));
    expect(sql, contains('pendiente_anterior'));
  });

  test('la liquidación general no cambia de firma y el preview no escribe', () {
    expect(sql, contains('v_args <> 1'));
    expect(sql, contains('El preview de la liquidación general quedaría escribiendo'));
    expect(
      sql.indexOf('fn_fdi_registrar_devolucion_general'),
      lessThan(sql.lastIndexOf('INSERT INTO public.fdi_dat_liquidacion_orden')),
    );
  });

  test('verify es de solo lectura', () {
    final cuerpo = sentencias(verify);
    expect(cuerpo, isNot(contains('DELETE')));
    expect(cuerpo, isNot(contains('UPDATE')));
    expect(cuerpo, isNot(contains('INSERT')));
    expect(verify, contains('fdi_v_pendiente_pagar'));
    expect(verify, contains('reparto_ganancia'));
  });
}
