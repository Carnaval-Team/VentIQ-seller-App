import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato de la fase 2: el prorrateo y la participación quedan declarados
/// en SQL. No ejecuta la migración.
void main() {
  const dir = 'lib/sql/devolucion_capital';
  final sql = File('$dir/02_participacion.sql').readAsStringSync();
  final rollback = File('$dir/02_participacion_rollback.sql').readAsStringSync();
  final verify = File('$dir/verify/02_participacion.sql').readAsStringSync();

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

  test('migración y rollback abren y cierran transacción', () {
    for (final cuerpo in [sql, rollback]) {
      expect(RegExp(r'(^|\n)BEGIN;').hasMatch(cuerpo), isTrue);
      expect(cuerpo.trimRight(), endsWith('COMMIT;'));
    }
  });

  test('el prorrateo es una vista y el centavo tiene dueño', () {
    expect(sql, contains('CREATE VIEW public.fdi_v_aporte_linea'));
    expect(sql, contains('security_invoker = true'));
    expect(sql, contains('remanente_centavos'));
    expect(sql, contains('es_aporte_mayor'));
    expect(sql, contains("origen = 'fondo'"));
    expect(sql, contains("estado = 'aportado'"));
    expect(sql, contains('fn_fdi_aplicar_remanente'));
    expect(sentencias(sql), isNot(contains('CREATE TABLE')));
  });

  test('la participación distingue isotanque y línea', () {
    expect(sql, contains('FUNCTION public.fn_fdi_participacion_producto('));
    expect(sql, contains('fn_combustible_asignacion_fifo'));
    expect(sql, contains('fn_user_can_read_tienda'));
    expect(sql, contains("'isotanque'"));
    expect(sql, contains("'linea'"));
  });

  test('el rollback solo suelta los objetos de la fase', () {
    expect(rollback, contains('DROP VIEW IF EXISTS public.fdi_v_aporte_linea'));
    expect(
      rollback,
      contains('DROP FUNCTION IF EXISTS public.fn_fdi_participacion_producto'),
    );
    expect(sentencias(rollback), isNot(contains('DELETE')));
  });

  test('verify es de solo lectura', () {
    final cuerpo = sentencias(verify);
    expect(cuerpo, isNot(contains('DELETE')));
    expect(cuerpo, isNot(contains('UPDATE')));
    expect(cuerpo, isNot(contains('INSERT')));
    expect(verify, contains('el centavo cae en el mayor'));
    expect(verify, contains('fdi_v_aporte_linea'));
  });
}
