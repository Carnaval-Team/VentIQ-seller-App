import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato de 11: crédito del proveedor → aportes por % de inversor.
void main() {
  const path =
      'lib/sql/devolucion_capital/11_credito_aportes_inversores.sql';
  final sql = File(path).readAsStringSync();

  test('reparte crédito en aportes credito_proveedor', () {
    expect(sql, contains('_fdi_compra_aportar_credito'));
    expect(sql, contains("'credito_proveedor'"));
    expect(sql, contains('fn_fdi_compra_usar_credito_proveedor'));
    expect(sql, contains('credito_aplicado'));
    expect(sql, contains('aportado_efectivo'));
  });

  test('pagar no duplica pagos de crédito y anular revierte consumo', () {
    expect(sql, contains('credito_proveedor'));
    expect(sql, contains('wallet_proveedor'));
    expect(sql, contains("tipo = ''consumo''"));
    expect(sql, contains('DELETE FROM public.fdi_dat_proveedor_credito'));
  });

  test('12 permite DELETE de consumo al anular', () {
    final sql12 = File(
      'lib/sql/devolucion_capital/12_credito_anular_delete_consumo.sql',
    ).readAsStringSync();
    expect(sql12, contains("OLD.tipo <> 'consumo'"));
    expect(sql12, contains('TG_OP = \'DELETE\''));
  });
}
