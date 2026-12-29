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
}
