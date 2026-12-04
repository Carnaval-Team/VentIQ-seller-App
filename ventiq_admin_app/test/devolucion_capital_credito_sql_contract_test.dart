import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato de la fase 5: crédito del proveedor. No ejecuta la migración.
void main() {
  const dir = 'lib/sql/devolucion_capital';
  final sql = File('$dir/05_credito_proveedor.sql').readAsStringSync();
  final verify = File(
    '$dir/verify/05_credito_proveedor.sql',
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

  test('el libro, la vista y el cierre nacen juntos', () {
    expect(sql, contains('CREATE TABLE IF NOT EXISTS public.fdi_dat_proveedor_credito'));
    expect(sql, contains('ENABLE ROW LEVEL SECURITY'));
    expect(sql, contains('CREATE POLICY fdi_proveedor_credito_select'));
    expect(sql, contains('CREATE VIEW public.fdi_v_proveedor_credito'));
    expect(sql, contains('security_invoker = true'));
    expect(sql, contains("'wallet_proveedor'"));
    expect(sql, contains('cierre_credito'));
    expect(sql, contains('fn_fdi_declarar_credito_proveedor'));
    expect(sql, contains('fn_fdi_compra_usar_credito_proveedor'));
    expect(sql, contains('fn_fdi_recepcion_cierre_credito'));
  });

  test('la reserva y el pago conservan la firma', () {
    expect(sql, contains('fn_fdi_compra_reservar(bigint,jsonb,uuid)'));
    expect(sql, contains('fn_fdi_compra_pagar(bigint,numeric)'));
    expect(sql, contains('No encontré el cierre de la reserva'));
    expect(sql, contains('No encontré la cobertura del pago'));
  });

  test('verify es de solo lectura', () {
    final cuerpo = sentencias(verify);
    expect(cuerpo, isNot(contains('DELETE')));
    expect(cuerpo, isNot(contains('UPDATE')));
    expect(cuerpo, isNot(contains('INSERT')));
    expect(verify, contains('fdi_v_proveedor_credito'));
    expect(verify, contains('wallet_proveedor'));
  });
}
