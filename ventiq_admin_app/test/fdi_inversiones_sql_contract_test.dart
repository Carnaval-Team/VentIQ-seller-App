import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato estático de `lib/sql/compra/23_fdi_inversiones_resumen.sql`.
/// Inspecciona el texto; no sustituye aplicarlo en newa.
const _script = 'lib/sql/compra/23_fdi_inversiones_resumen.sql';
const _rollback = 'lib/sql/compra/23_fdi_inversiones_resumen_rollback.sql';

String _codigo(String sql) => sql
    .split('\n')
    .where((l) => !l.trimLeft().startsWith('--'))
    .join('\n');

void main() {
  late String sql;
  late String cuerpo;
  late String rollback;

  setUpAll(() {
    sql = File(_script).readAsStringSync().replaceAll('\r\n', '\n');
    rollback = File(_rollback).readAsStringSync().replaceAll('\r\n', '\n');
    cuerpo = _codigo(sql);
  });

  test('crea la lectura por tienda, sin tablas nuevas', () {
    expect(
      cuerpo,
      contains('FUNCTION public.fn_fdi_inversiones_resumen(p_id_tienda bigint)'),
    );
    expect(cuerpo, contains('SECURITY DEFINER'));
    expect(cuerpo, contains('fn_user_can_access_tienda(p_id_tienda)'));
    expect(cuerpo, isNot(contains('CREATE TABLE')));
    expect(cuerpo, contains('GRANT EXECUTE ON FUNCTION public.fn_fdi_inversiones_resumen(bigint) TO authenticated'));
  });

  test('compras usa el pendiente de las compras abiertas y el aporte de línea', () {
    expect(
      cuerpo,
      contains("ln.estado IN ('creada', 'reservada', 'pagada', 'entrega_parcial')"),
    );
    expect(cuerpo, contains('ln.pendiente_qty / ln.cantidad * al.aporte_linea'));
    expect(cuerpo, contains('fdi_v_aporte_linea'));
  });

  test('inventario valora el restante a costo_real y no mezcla monedas', () {
    expect(cuerpo, contains('NULLIF(rp.costo_real, 0), rp.precio_unitario'));
    expect(cuerpo, contains("'USD'::text AS moneda"));
    expect(cuerpo, contains('fn_combustible_asignacion_fifo'));
    expect(cuerpo, isNot(contains('fdi_v_capital_pendiente')));
  });

  test('el rollback solo borra la función', () {
    expect(
      rollback,
      contains('DROP FUNCTION IF EXISTS public.fn_fdi_inversiones_resumen(bigint);'),
    );
    expect(rollback, isNot(contains('DROP TABLE')));
  });
}
