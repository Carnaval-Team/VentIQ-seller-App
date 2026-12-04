import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato de la fase 3: la devolución de capital del isotanque queda
/// declarada en SQL, con sus vistas de lectura. No ejecuta la migración.
void main() {
  const dir = 'lib/sql/devolucion_capital';
  final sql = File('$dir/03_devolucion_combustible.sql').readAsStringSync();
  final verify = File(
    '$dir/verify/03_devolucion_combustible.sql',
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

  test('el dato y las dos vistas nacen juntos', () {
    expect(sql, contains('CREATE TABLE IF NOT EXISTS public.fdi_dat_inversor_devolucion'));
    expect(sql, contains('ENABLE ROW LEVEL SECURITY'));
    expect(sql, contains('CREATE POLICY fdi_devolucion_select'));
    expect(sql, contains("destino IN ('efectivo', 'cuenta')"));
    expect(sql, contains("'devolucion_capital'"));
    expect(sql, isNot(contains("'reparto_ganancia'")));
    expect(sql, contains('CREATE VIEW public.fdi_v_capital_pendiente'));
    expect(sql, contains('CREATE VIEW public.fdi_v_devolucion_capital'));
    expect(sql, contains('security_invoker = true'));
    expect(sql, contains('pendiente'));
  });

  test('la liquidación no cambia de firma y el preview no escribe', () {
    expect(sql, contains('fn_fdi_registrar_devolucion_capital'));
    expect(sql, contains('fn_fdi_capital_a_devolver'));
    expect(sql, contains('capital_a_devolver'));
    expect(sql, contains('destinos_capital'));
    expect(sql, contains('v_args <> 11'));
    expect(sql, contains("El preview quedaría escribiendo"));
  });

  test('verify es de solo lectura', () {
    final cuerpo = sentencias(verify);
    expect(cuerpo, isNot(contains('DELETE')));
    expect(cuerpo, isNot(contains('UPDATE')));
    expect(cuerpo, isNot(contains('INSERT')));
    expect(verify, contains('fdi_v_capital_pendiente'));
    expect(verify, contains('fdi_v_devolucion_capital'));
  });
}
