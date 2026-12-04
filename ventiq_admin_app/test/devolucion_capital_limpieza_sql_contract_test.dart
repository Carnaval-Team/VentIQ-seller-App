import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato de la fase 0: el reset de datos FDI en newa es reversible,
/// no toca el esquema ni el inventario, y el verify es de solo lectura.
///
/// No ejecuta SQL. La corrida real es `lib/sql/devolucion_capital/verify/00_limpieza.sql`
/// en newa, después de `00_limpieza_newa.sql`.
void main() {
  const dir = 'lib/sql/devolucion_capital';
  final limpieza = File('$dir/00_limpieza_newa.sql').readAsStringSync();
  final rollback = File('$dir/00_limpieza_newa_rollback.sql').readAsStringSync();
  final verify = File('$dir/verify/00_limpieza.sql').readAsStringSync();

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

  test('limpieza y rollback abren y cierran transacción', () {
    for (final sql in [limpieza, rollback]) {
      expect(RegExp(r'(^|\n)BEGIN;').hasMatch(sql), isTrue);
      expect(RegExp(r'(^|\n)COMMIT;').hasMatch(sql), isTrue);
      final despues = sentencias(sql).split('COMMIT;').last;
      expect(despues, isNot(contains('DELETE')));
      expect(despues, isNot(contains('UPDATE')));
      expect(despues, isNot(contains('INSERT')));
    }
  });

  test('el respaldo se niega a pisar una copia ya hecha', () {
    expect(limpieza, contains('CREATE SCHEMA fdi_bak_d14'));
    expect(limpieza, contains('fdi_bak_d14'));
    expect(
      limpieza,
      contains('Ya existe el esquema fdi_bak_d14'),
    );
    expect(rollback, contains('No está fdi_bak_d14._manifest'));
    expect(rollback, contains('INSERT INTO public.%I'));
  });

  test('apaga los triggers de usuario y los vuelve a encender', () {
    for (final sql in [limpieza, rollback]) {
      expect(sql, contains('DISABLE TRIGGER USER'));
      expect(sql, contains('ENABLE TRIGGER USER'));
      expect(sql, isNot(contains('session_replication_role')));
      expect(sentencias(sql), isNot(contains('TRUNCATE')));
    }
  });

  test('no borra esquema, productos, inventario ni operaciones', () {
    final cuerpo = sentencias(limpieza);
    expect(cuerpo, isNot(contains('DROP TABLE')));
    expect(cuerpo, isNot(contains('DROP FUNCTION')));
    expect(cuerpo, isNot(contains('DROP SCHEMA public')));
    expect(cuerpo, isNot(contains('DELETE FROM public.app_dat_producto')));
    expect(
      cuerpo,
      isNot(contains('DELETE FROM public.app_dat_inventario_productos')),
    );
    expect(cuerpo, isNot(contains('DELETE FROM public.app_dat_operaciones')));
    expect(cuerpo, isNot(contains('UPDATE public.app_dat_producto')));
    expect(
      cuerpo,
      contains('DELETE FROM public.app_dat_recepcion_producto_costo'),
    );
  });

  test('verify es de solo lectura y cubre el respaldo', () {
    final cuerpo = sentencias(verify);
    expect(cuerpo, isNot(contains('DELETE')));
    expect(cuerpo, isNot(contains('UPDATE')));
    expect(cuerpo, isNot(contains('INSERT')));
    expect(cuerpo, isNot(contains('DROP TABLE public')));
    expect(cuerpo, isNot(contains('ALTER TABLE')));
    expect(verify, contains('fdi_bak_d14'));
    expect(verify, contains('fn_fdi_crear_liquidacion'));
    expect(verify, contains('tablas FDI vacías'));
  });
}
