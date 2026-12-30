import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato de la Fase 5 sobre el SQL de `lib/sql/finanzas/06_...`.
/// Inspecciona el texto de la migración; la ejecución real en PostgreSQL se
/// prueba en newa con `verify/06_dashboard_reportes_presupuesto_rollback.sql`.
void main() {
  final sql = File(
    'lib/sql/finanzas/06_dashboard_reportes_presupuesto.sql',
  ).readAsStringSync();
  final verify = File(
    'lib/sql/finanzas/verify/06_dashboard_reportes_presupuesto_rollback.sql',
  ).readAsStringSync();

  String bloque(String nombreFuncion) {
    final inicio = sql.indexOf(
      'create or replace function public.$nombreFuncion',
    );
    expect(inicio, greaterThanOrEqualTo(0), reason: 'Falta $nombreFuncion');
    final fin = sql.indexOf(r'$function$;', inicio);
    expect(fin, greaterThan(inicio), reason: 'Sin cierre de $nombreFuncion');
    return sql.substring(inicio, fin);
  }

  group('Fase 5 · SQL', () {
    test('fn_fin_guardia alinea los roles con la ruta financiera (R10)', () {
      final guardia = bloque('fn_fin_guardia');
      expect(guardia, contains('public.app_dat_dueno'));
      expect(guardia, contains('public.app_dat_gerente'));
      expect(guardia, contains('public.auditor'));
      expect(guardia, contains('public.app_dat_superadmin'));
      expect(guardia, isNot(contains('app_dat_supervisor')));
      expect(guardia, isNot(contains('app_dat_almacenero')));
      expect(guardia, contains('security definer'));
    });

    test('el resumen devuelve las cuatro dimensiones y utilidades (R1/R9)', () {
      final base = bloque('_fin_resumen_base');
      expect(base, contains('gastos_por_naturaleza'));
      expect(base, contains('gastos_por_funcion'));
      expect(base, contains('gastos_por_comportamiento'));
      expect(base, contains('gastos_por_relacion'));
      expect(base, contains('gastos_operativos'));
      expect(base, contains('gastos_no_operativos'));
      expect(base, contains('gastos_fijos'));
      expect(base, contains('gastos_variables'));
      expect(base, contains('utilidad_operativa'));
      expect(base, contains('margen_bruto_pct'));
      expect(base, contains('margen_operativo_pct'));
      expect(base, contains("'margen_pct'"));
      // La utilidad bruta resta costo de ventas y gastos de función costo ventas.
      expect(base, contains('v_ub := v_ingresos - v_costo - v_cv'));
    });

    test('el resumen conserva inventario real y no inventa rotación (R2)', () {
      final resumen = bloque('fn_fin_resumen');
      expect(resumen, contains('_fin_resumen_base'));
      expect(resumen, contains('inventario'));
      expect(resumen, isNot(contains('rotacion')));
    });

    test('las tendencias descuentan costo de ventas (R7)', () {
      final tendencias = bloque('fn_fin_tendencias');
      expect(tendencias, contains("'costo_ventas'"));
      expect(tendencias, contains("'utilidad_neta'"));
      expect(tendencias, contains('_fin_resumen_base'));
      final flujo = bloque('fn_fin_flujo_caja');
      expect(flujo, contains('_fin_resumen_base'));
      expect(flujo, contains("'utilidad_neta'"));
    });

    test(
      'el presupuesto es por categoría con RPC y sin escritura directa (R4)',
      () {
        expect(sql, contains('id_subcategoria_gasto'));
        expect(sql, contains('fn_fin_presupuesto_guardar'));
        expect(sql, contains('fn_fin_presupuesto_copiar'));
        expect(sql, contains('app_cont_presupuesto_categoria_unico'));
        expect(sql, contains('sin_presupuesto'));
        expect(sql, contains('total_real_presupuestado'));
        expect(
          sql,
          contains(
            'revoke insert, update, delete, truncate on public.app_cont_presupuesto from authenticated',
          ),
        );
        expect(sql, contains('create policy app_cont_presupuesto_select'));
        final vsReal = bloque('fn_fin_presupuesto_vs_real');
        expect(vsReal, contains('total_real'));
        expect(vsReal, contains('desviacion'));
      },
    );

    test('la verificación de newa usa ROLLBACK y cubre permisos y copia', () {
      expect(verify.toLowerCase(), contains('rollback;'));
      expect(verify, contains('fn_fin_presupuesto_guardar'));
      expect(verify, contains('fn_fin_presupuesto_copiar'));
      expect(verify, contains('PRESUPUESTO_SIN_PERMISO'));
      expect(verify, contains('supervisor'));
      expect(verify, contains('gastos_por_naturaleza'));
    });
  });
}
