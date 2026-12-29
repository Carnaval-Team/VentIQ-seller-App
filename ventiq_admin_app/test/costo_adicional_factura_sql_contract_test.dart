import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _leer(String ruta) =>
    File(ruta).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  test('26 guarda el costo del detalle como adicional de la factura', () {
    final sql = _leer('lib/sql/compra/26_costo_adicional_factura.sql');
    expect(sql, contains('fn_fdi_compra_ajuste_agregar'));
    expect(sql, contains("'declarado'"));
    expect(sql, contains('p_aportes'));
    expect(sql, contains('p_fuentes'));
    expect(sql, contains('total_financiado'));
    expect(sql, contains('fdi.costo_factura_posterior'));
    expect(sql, contains('Los aportes del costo deben cubrir'));
    expect(sql, isNot(contains('queda por financiar')));
    expect(sql, contains('NEW.total_financiado < OLD.total_financiado'));
  });

  test('el rollback de 26 restaura el alta posterior de main', () {
    final sql = _leer('lib/sql/compra/26_costo_adicional_factura_rollback.sql');
    expect(sql, contains('fn_fdi_compra_ajuste_agregar'));
    expect(sql, contains('queda por financiar'));
    expect(sql, contains("Sólo se aporta a una compra en estado creada"));
  });

  test('el detalle trata el costo nuevo como adicional de la factura', () {
    final src = _leer('lib/screens/compras/compra_detail_screen.dart');
    final service = _leer('lib/services/compra_service.dart');
    expect(src, contains('Agregar costo adicional'));
    expect(src, contains('Registrar aporte'));
    expect(src, contains('Inversor *'));
    expect(src, contains('Costo adicional agregado a la factura.'));
    expect(src, isNot(contains('Agregar costo posterior')));
    expect(src, isNot(contains('queda por financiar')));
    expect(src, isNot(contains('_repartirIgual')));
    expect(src, isNot(contains('partes iguales')));
    expect(src, contains('aportes:'));
    expect(service, contains("'p_aportes'"));
    expect(service, contains("'p_fuentes'"));
  });
}
