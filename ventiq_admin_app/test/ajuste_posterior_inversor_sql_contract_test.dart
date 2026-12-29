import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _leer(String ruta) =>
    File(ruta).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  test('24 pide el inversor y guarda la fuente del costo posterior', () {
    final sql = _leer('lib/sql/compra/24_ajuste_posterior_inversor.sql');
    expect(sql, contains('ADD COLUMN IF NOT EXISTS id_inversor bigint'));
    expect(sql, contains('CREATE TABLE IF NOT EXISTS public.fdi_dat_compra_ajuste_fuente'));
    expect(sql, contains('ENABLE ROW LEVEL SECURITY'));
    expect(sql, contains('p_id_inversor'));
    expect(sql, contains('Indique el inversor que aportó el costo posterior'));
    expect(sql, contains("v_c.modo_liquidacion = 'inversores'"));
    expect(
      sql,
      contains('CREATE POLICY fdi_ajuste_fuente_select'),
    );
  });

  test('la verificación es de solo lectura y la reparación exige dos compras', () {
    final verify = _leer(
      'lib/sql/compra/verify/24_pagos_posteriores_sin_inversor.sql',
    );
    final reparar = _leer(
      'lib/sql/compra/24_reparar_pagos_posteriores_jorge_dayan.sql',
    );
    expect(verify.toLowerCase(), isNot(contains('insert ')));
    expect(verify.toLowerCase(), isNot(contains('update ')));
    expect(verify, contains('count(*) AS tiendas'));
    expect(verify, contains('t.denominacion AS tienda'));
    expect(verify, isNot(contains('t.nombre')));
    expect(verify, contains("to_jsonb(cu)->>'id_inversor'"));
    expect(verify, isNot(contains('aj.id_inversor')));
    expect(verify, isNot(contains('fdi_dat_compra_ajuste.id_inversor')));
    expect(reparar, contains('Se esperaban 2 compras'));
    expect(reparar, contains('id_jorge'));
    expect(reparar, contains('id_dayan'));
    expect(reparar, contains('round(p.monto_eq_total / 2, 2)'));
  });

  test('el detalle de compra pide quién pagó el costo de la factura', () {
    final src = _leer('lib/screens/compras/compra_detail_screen.dart');
    expect(src, contains('Registrar aporte'));
    expect(src, contains('Inversor *'));
    expect(src, contains('Agregar costo adicional'));
    expect(src, isNot(contains('_repartirIgual')));
  });
}
