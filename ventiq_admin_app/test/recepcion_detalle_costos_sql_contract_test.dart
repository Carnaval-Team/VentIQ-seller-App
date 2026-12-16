import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato estático de `lib/sql/compra/19_recepcion_detalle_costos.sql`.
///
/// Inspecciona el TEXTO: no ejecuta PL/pgSQL. Aplicado y verificado en newa
/// sobre la recepción 378 (Importadora 5.000 · 0,20/u · compra #1).
const _dir = 'lib/sql/compra';
const _script = '19_recepcion_detalle_costos.sql';
const _rollback = '19_recepcion_detalle_costos_rollback.sql';

String _leer(String archivo) =>
    File('$_dir/$archivo').readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  late String sql;
  late String rollback;

  setUpAll(() {
    sql = _leer(_script);
    rollback = _leer(_rollback);
  });

  group('19_recepcion_detalle_costos.sql', () {
    test('normaliza CRLF para servir en newa y en main', () {
      expect(sql, contains(r"E'\r\n', E'\n'"));
    });

    test('es idempotente: si ya está, sale sin tocar nada', () {
      expect(sql, contains("IF position('''monto_unitario''' in n) > 0 THEN"));
      expect(sql, contains('RETURN; -- ya aplicado'));
    });

    test('parchea las dos sangrías de línea de recepción', () {
      expect(sql, contains('ancla_a text'));
      expect(sql, contains('ancla_b text'));
      expect(sql, contains('n := replace(n, ancla_a, costos_a);'));
      expect(sql, contains('n := replace(n, ancla_b, costos_b);'));
    });

    test('el desglose lleva concepto, total y unitario, sin revertidos', () {
      expect(sql, contains("''monto_usd'', c.monto_usd"));
      expect(sql, contains("''monto_unitario''"));
      expect(sql, contains('round(c.monto_usd / rp.cantidad, 6)'));
      expect(sql, contains('AND c.revertido_at IS NULL'));
      // D1: monto_usd es el importe TOTAL de la línea; el unitario se deriva.
      expect(sql, contains("''denominacion'', COALESCE(t.denominacion"));
    });

    test('añade la compra vinculada al objeto detalles', () {
      expect(sql, contains("''compra'', ("));
      expect(sql, contains('cr.id_operacion = ops.op_id'));
      expect(sql, contains("''numero_compra'', cc.numero_compra"));
    });

    test('aborta si falta la función o las tablas', () {
      expect(sql, contains('RAISE EXCEPTION'));
      expect(sql, contains('fn_listar_operaciones_inventario_new'));
    });
  });

  group('19_recepcion_detalle_costos_rollback.sql', () {
    test('quita las dos sangrías y el bloque compra', () {
      expect(rollback, contains('con_a text'));
      expect(rollback, contains('con_b text'));
      expect(rollback, contains('con_det text'));
      expect(rollback, contains('RETURN; -- no hay parche que revertir'));
    });

    test('falla si el parche sigue puesto', () {
      expect(
        rollback,
        contains('rollback 19: quedó monto_unitario en la función'),
      );
    });
  });
}
