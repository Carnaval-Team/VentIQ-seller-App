import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato de la fase 1: la cuenta pasa al inversor y el retiro queda
/// declarado en SQL. No ejecuta la migración.
void main() {
  const dir = 'lib/sql/devolucion_capital';
  final cuentas = File('$dir/01_cuentas.sql').readAsStringSync();
  final rollback = File('$dir/01_cuentas_rollback.sql').readAsStringSync();
  final verify = File('$dir/verify/01_cuentas.sql').readAsStringSync();

  String sentencias(String sql) {
    final sinComentarios = sql
        .split('\n')
        .map((l) {
          final i = l.indexOf('--');
          return i >= 0 ? l.substring(0, i) : l;
        })
        .join('\n');
    return sinComentarios.replaceAll(RegExp(r"'(?:[^']|'')*'"), "''");
  }

  test('migración y rollback abren y cierran transacción', () {
    for (final sql in [cuentas, rollback]) {
      expect(RegExp(r'(^|\n)BEGIN;').hasMatch(sql), isTrue);
      expect(sql.trimRight(), endsWith('COMMIT;'));
    }
  });

  test('la cuenta queda del inversor y suelta el concepto', () {
    expect(cuentas, contains('ADD COLUMN IF NOT EXISTS id_inversor bigint'));
    expect(cuentas, contains('ALTER COLUMN id_inversor SET NOT NULL'));
    expect(cuentas, contains('UNIQUE (id_inversor, nombre)'));
    expect(
      cuentas,
      contains('REFERENCES public.fdi_dat_inversor (id, id_tienda)'),
    );
    expect(cuentas, contains('DROP COLUMN IF EXISTS id_concepto'));
    expect(cuentas, isNot(contains('DROP TABLE public.fdi_dat_concepto')));
    expect(sentencias(cuentas), isNot(contains('DROP TABLE')));
  });

  test('el retiro exige motivo y descripción y lo ejecuta el dueño', () {
    expect(cuentas, contains("'abono_inversor'"));
    expect(cuentas, contains("'retiro'"));
    expect(cuentas, contains('trg_fdi_retiro_texto'));
    expect(cuentas, contains('fn_fdi_retiro_exige_texto'));
    expect(cuentas, contains('DEFERRABLE INITIALLY IMMEDIATE'));
    expect(cuentas, contains('FUNCTION public.fn_fdi_extraer('));
    expect(cuentas, contains('fn_user_is_dueno'));
    expect(cuentas, contains('SOLO_DUENO'));
    expect(sentencias(cuentas), isNot(contains('CREATE TABLE')));
  });

  test('el rollback no borra cuentas con datos', () {
    expect(rollback, contains('Hay cuentas. El rollback de la fase 1 no las borra'));
    expect(rollback, contains('DROP FUNCTION IF EXISTS public.fn_fdi_extraer'));
    expect(rollback, contains('ADD COLUMN IF NOT EXISTS id_concepto bigint'));
    expect(rollback, contains('DROP COLUMN IF EXISTS id_inversor'));
  });

  test('verify es de solo lectura', () {
    final cuerpo = sentencias(verify);
    expect(cuerpo, isNot(contains('DELETE')));
    expect(cuerpo, isNot(contains('UPDATE')));
    expect(cuerpo, isNot(contains('INSERT')));
    expect(cuerpo, isNot(contains('DROP TABLE public')));
    expect(verify, contains('fn_fdi_extraer'));
    expect(verify, contains('id_inversor NOT NULL'));
  });
}
