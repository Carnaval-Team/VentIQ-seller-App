import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato esquema/vistas/escritura de mermas + costos de recepción.
/// No ejecuta la migración.
void main() {
  const dir = 'lib/sql/devolucion_capital';
  final sql06 = File('$dir/06_merma_y_costos_recepcion.sql').readAsStringSync();
  final sql06b =
      File('$dir/06b_vistas_merma_costos_recepcion.sql').readAsStringSync();
  final sql07 =
      File('$dir/07_registrar_costo_fuente.sql').readAsStringSync();
  final sql08 =
      File('$dir/08_merma_liquidacion_combustible.sql').readAsStringSync();
  final sql09 = File(
    '$dir/09_participacion_y_capital_recepcion.sql',
  ).readAsStringSync();
  final sql10 = File('$dir/10_liquidacion_sin_merma.sql').readAsStringSync();
  final verify06 =
      File('$dir/verify/06_merma_y_costos_recepcion.sql').readAsStringSync();
  final verify07 =
      File('$dir/verify/07_registrar_costo_fuente.sql').readAsStringSync();
  final verify08 = File(
    '$dir/verify/08_merma_liquidacion_combustible.sql',
  ).readAsStringSync();
  final verify09 = File(
    '$dir/verify/09_participacion_y_capital_recepcion.sql',
  ).readAsStringSync();
  final verify10 =
      File('$dir/verify/10_liquidacion_sin_merma.sql').readAsStringSync();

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

  test('06 crea tipo_origen, tabla de fuente y RLS', () {
    expect(sql06, contains("ADD COLUMN IF NOT EXISTS tipo_origen"));
    expect(sql06, contains("'venta', 'merma', 'costo_recepcion'"));
    expect(
      sql06,
      contains('CREATE TABLE IF NOT EXISTS public.fdi_dat_recepcion_costo_fuente'),
    );
    expect(sql06, contains('ENABLE ROW LEVEL SECURITY'));
    expect(sql06, contains('CREATE POLICY fdi_recepcion_costo_fuente_select'));
  });

  test('06b expone vistas de pendiente y tipo_origen', () {
    expect(sql06b, contains('d.tipo_origen'));
    expect(sql06b, contains("tipo_origen IN ('venta', 'merma')"));
    expect(
      sql06b,
      contains('CREATE VIEW public.fdi_v_recepcion_costo_pendiente'),
    );
    expect(
      sql06b,
      contains('CREATE VIEW public.fdi_v_merma_capital_pendiente'),
    );
    expect(sql06b, contains('security_invoker = true'));
  });

  test('07 exige pagador y escribe fuentes', () {
    expect(
      sql07,
      contains('fn_fdi_registrar_recepcion_costo_fuentes'),
    );
    expect(sql07, contains('COSTO_RECEPCION_PAGADOR_REQUERIDO'));
    expect(sql07, contains('fdi_dat_recepcion_costo_fuente'));
  });

  test('08 cubre merma en liquidación sin tocar firma de 11 args', () {
    expect(sql08, contains('fn_fdi_capital_merma_a_devolver'));
    expect(sql08, contains('fn_fdi_registrar_devolucion_merma'));
    expect(sql08, contains("tipo_origen = 'merma'"));
    expect(sql08, contains('capital_merma_a_devolver'));
    expect(sql08, contains('ganancia_neta'));
    expect(
      sql08,
      contains(
        'fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)',
      ),
    );
  });

  test('09 suma costos de recepción a participación y capital', () {
    expect(sql09, contains('id_recepcion_costo_fuente'));
    expect(sql09, contains('equivalente_recepcion'));
    expect(sql09, contains('equivalentes_compra'));
    expect(sql09, contains("tipo_origen', 'costo_recepcion'"));
    expect(sql09, contains('fdi_dat_inversor_devolucion_fuente_check'));
  });

  test('10 saca merma de preview y crear liquidación', () {
    expect(sql10, contains('10_liquidacion_sin_merma'));
    expect(sql10, contains('capital_merma_a_devolver'));
    expect(sql10, contains('fn_fdi_registrar_devolucion_merma'));
    expect(sql10, contains('preview sigue exponiendo merma'));
    expect(sql10, contains('crear sigue registrando merma'));
  });

  test('verify 06/07/08/09/10 son de solo lectura', () {
    for (final v in [verify06, verify07, verify08, verify09, verify10]) {
      final cuerpo = sentencias(v);
      expect(cuerpo, isNot(contains('DELETE')));
      expect(cuerpo, isNot(contains('UPDATE')));
      expect(cuerpo, isNot(contains('INSERT')));
    }
    expect(verify06, contains('fdi_v_recepcion_costo_pendiente'));
    expect(verify07, contains('fn_fdi_registrar_recepcion_costo_fuentes'));
    expect(verify08, contains('fn_fdi_registrar_devolucion_merma'));
    expect(verify09, contains('equivalente_recepcion'));
    expect(verify10, contains('preview_sin_merma'));
    expect(verify10, contains('crear_sin_merma'));
  });
}
