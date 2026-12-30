import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato de texto de `lib/sql/finanzas/`. No sustituye la ejecución en
/// PostgreSQL: esa está en `verify/02_pruebas_newa_rollback.sql`.
void main() {
  String leer(String nombre) => File(
    'lib/sql/finanzas/$nombre',
  ).readAsStringSync().replaceAll('\r\n', '\n');

  String funcion(String sql, String nombre) {
    final inicio = sql.indexOf('CREATE OR REPLACE FUNCTION public.$nombre(');
    expect(inicio, isNonNegative, reason: 'falta $nombre');
    final fin = sql.indexOf('\nEND \$\$;', inicio);
    return sql.substring(inicio, fin < 0 ? sql.length : fin);
  }

  final estructura = leer('01_gastos_estructura.sql');
  final funciones = leer('02_gastos_funciones.sql');
  final fdi = leer('04_salidas_fdi.sql');
  final aprobaciones = leer('05_aprobaciones.sql');
  final rollback = leer('99_rollback.sql');

  test('un gasto no se borra: ni desde el cliente ni en las funciones', () {
    expect(funciones, isNot(contains('DELETE FROM public.app_cont_gastos')));
    expect(
      estructura,
      contains(
        'REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.app_cont_gastos',
      ),
    );
  });

  test('clasificar un egreso no mueve saldos', () {
    final cuerpo = funcion(funciones, 'fn_gasto_clasificar_egresos');
    expect(cuerpo, isNot(contains('dep_crear_extraccion_atomica')));
    expect(cuerpo, isNot(contains('_fdi_aplicar_movimiento')));
    expect(cuerpo, isNot(contains('dep_dat_saldo')));
  });

  test('toda escritura comprueba el rol en el servidor', () {
    for (final nombre in [
      'fn_gasto_registrar',
      'fn_gasto_clasificar_egresos',
      'fn_gasto_editar',
      'fn_gasto_anular',
    ]) {
      expect(
        funcion(funciones, nombre),
        contains('fn_gasto_puede_escribir('),
        reason: nombre,
      );
    }
  });

  test('importe, moneda, cuenta y fecha no son editables', () {
    final cuerpo = funcion(funciones, 'fn_gasto_editar');
    final campos = RegExp(r'ARRAY\[(.*?)\]', dotAll: true)
        .firstMatch(cuerpo)!
        .group(1)!;
    for (final campo in ['monto', 'moneda', 'fecha', 'id_banco']) {
      expect(campos, isNot(contains("'$campo'")), reason: campo);
    }
  });

  test('las políticas de gastos no abren todas las tiendas', () {
    expect(estructura, isNot(matches(RegExp(r'USING \(true\)'))));
  });

  test('el Fondo de Inversión respeta el plan de la tienda', () {
    expect(
      funciones,
      contains('CREATE OR REPLACE FUNCTION public._gasto_plan_avanzado('),
    );
    expect(funcion(funciones, 'fn_gasto_cuentas'), contains('_gasto_plan_avanzado'));
    expect(funcion(funciones, 'fn_gasto_registrar'), contains('GASTO_PLAN_SIN_FONDO'));
  });

  test('la reversión guarda los cuerpos originales y el trigger', () {
    expect(
      rollback,
      contains('CREATE OR REPLACE FUNCTION public.fn_registrar_asignaciones_gasto'),
    );
    expect(
      rollback,
      contains('CREATE OR REPLACE FUNCTION public.fn_count_pending_operations_optimized'),
    );
    expect(rollback, contains('trg_registrar_gasto_post_recepcion'));
    expect(rollback, contains('DROP VIEW IF EXISTS public.app_v_gasto_confirmado'));
  });

  test('la bandeja incluye los gastos del Fondo sin volver a mover saldo', () {
    expect(
      funcion(fdi, '_gasto_egresos'),
      contains('fdi_dat_movimiento'),
    );
    expect(funcion(fdi, '_gasto_egresos'), contains("'Fondo de Inversión'"));
    expect(
      funcion(fdi, 'fn_gasto_clasificar_egresos'),
      contains('_gasto_anular_sin_devolucion'),
    );
    expect(fdi, contains('id_movimiento_fdi IS NOT NULL AND estado <> \'anulado\''));
  });

  test('límite y aprobaciones: solo dueño/superadmin y sin doble descuento', () {
    expect(aprobaciones, contains('CREATE TABLE IF NOT EXISTS public.app_cont_config_financiera'));
    expect(
      funcion(aprobaciones, 'fn_fin_resolver_aprobacion'),
      contains('fn_gasto_puede_aprobar'),
    );
    expect(aprobaciones, contains('GASTO_APROBACION_SIN_PERMISO'));
    expect(
      funcion(aprobaciones, 'fn_gasto_registrar'),
      contains('pendiente_aprobacion'),
    );
    expect(
      funcion(aprobaciones, 'fn_gasto_registrar'),
      contains('app_cont_aprobacion_gastos'),
    );
    expect(
      funcion(aprobaciones, 'fn_gasto_clasificar_egresos'),
      contains('_gasto_limite_cup'),
    );
    expect(
      funcion(aprobaciones, '_gasto_anular'),
      contains('client_uuid IS NOT NULL'),
    );
    expect(
      funcion(aprobaciones, 'fn_fin_resolver_aprobacion'),
      contains('_gasto_anular'),
    );
  });
}
