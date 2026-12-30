import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Regresión de HL35: el ingreso del estado de resultados financiero debe
/// salir de las mismas ventas completadas y pagadas que el costo de ventas, no
/// de `app_dat_operacion_venta.importe_total` (nulo en algunas ventas).
void main() {
  final sql = File(
    'lib/sql/finanzas/08_fin_ingresos_ventas_tpv.sql',
  ).readAsStringSync();
  final verify = File(
    'lib/sql/finanzas/verify/08_fin_ingresos_ventas_rollback.sql',
  ).readAsStringSync();

  test('el fix conserva la base anterior y envuelve fn_fin_*', () {
    expect(sql, contains('rename to _fin_resumen_base_ingresos_ov'));
    expect(sql, contains('create or replace function public._fin_resumen_base'));
    expect(
      sql,
      contains('public._fin_resumen_base_ingresos_ov(p_id_tienda, v_desde, v_hasta)'),
    );
  });

  test('el ingreso sale de las ventas completadas y pagadas', () {
    expect(sql, contains('fn_reporte_ventas_gananciasv5'));
    expect(sql, contains('sum(r.ingresos_totales)'));
    expect(sql, contains("'ingresos', v_ingresos"));
    expect(sql, contains('v_ub := v_ingresos - v_costo - v_gastos_cv'));
    expect(sql, contains("'utilidad_bruta', v_ub"));
    expect(sql, contains("'margen_bruto_pct', v_mb"));
    expect(sql, contains('ov.es_pagada = true'));
  });

  test('la verificación de newa cubre ingresos, utilidades y tendencia', () {
    expect(verify.toLowerCase(), contains('rollback;'));
    expect(verify, contains('ingresos del resumen = ingresos de ventas completadas y pagadas'));
    expect(verify, contains('utilidad bruta = ingresos - costo de ventas - gastos función costo de ventas'));
    expect(verify, contains('tendencia del mes = resumen (ventas y utilidad)'));
  });
}
