import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato estático de:
///  - lib/sql/compra/22_costo_aterrizado_en_movimientos.sql
///  - sql_updates/fix_accesos_inventario_dueno.sql
///
/// Inspecciona el TEXTO. No ejecuta PL/pgSQL.
const _compra = 'lib/sql/compra';
const _sql = '22_costo_aterrizado_en_movimientos.sql';
const _rollback = '22_costo_aterrizado_en_movimientos_rollback.sql';
const _accesos = '../sql_updates/fix_accesos_inventario_dueno.sql';
const _accesosRb = '../sql_updates/fix_accesos_inventario_dueno_rollback.sql';

String _leer(String ruta) =>
    File(ruta).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  late String costo;
  late String costoRb;
  late String accesos;
  late String accesosRb;

  setUpAll(() {
    costo = _leer('$_compra/$_sql');
    costoRb = _leer('$_compra/$_rollback');
    accesos = _leer(_accesos);
    accesosRb = _leer(_accesosRb);
  });

  group('22_costo_aterrizado_en_movimientos.sql', () {
    test('normaliza CRLF y es idempotente', () {
      expect(costo, contains(r"E'\r\n', E'\n'"));
      expect(costo, contains('ya aplicado'));
      expect(costo, contains('IF n = d THEN'));
    });

    test('el total de la recepción en Movimientos usa costo_real', () {
      expect(costo, contains('COALESCE((SELECT SUM(rp.cantidad * COALESCE(NULLIF(rp.costo_real, 0), rp.precio_unitario, 0))'));
      expect(costo, contains('WHERE rp.id_operacion = o.id), orec.monto_total, 0)::NUMERIC'));
      // No deja como total final la factura sola.
      expect(costo, contains(r'COALESCE\(orec\.monto_total, 0\)::NUMERIC,'));
    });

    test('fn_fdi_compra_detalle expone valor_aterrizado por recepción', () {
      expect(costo, contains('valor_aterrizado'));
      expect(costo, contains('valor_recibido'));
      expect(costo, contains('WHERE rp.id_operacion = r.id_operacion), 0)'));
      expect(costo, contains('fn_fdi_compra_detalle'));
    });

    test('get_product_movements_v5 devuelve importe_real aterrizado', () {
      expect(costo, contains('COALESCE(t.ep_importe_real, t.rp_cantidad * t.rp_costo_real)::NUMERIC,'));
      expect(costo, contains('get_product_movements_v5'));
    });

    test('aborta si falta una función y avisa a PostgREST', () {
      expect(costo, contains('RAISE EXCEPTION'));
      expect(costo, contains('fn_listar_operaciones_inventario_new'));
      expect(costo, contains("NOTIFY pgrst, 'reload schema'"));
    });

    test('el rollback revierte las tres fuentes', () {
      expect(costoRb, contains('COALESCE(orec.monto_total, 0)::NUMERIC,'));
      expect(costoRb, contains('valor_aterrizado'));
      expect(costoRb, contains('t.ep_importe_real::NUMERIC'));
      expect(costoRb, contains('RETURN;'));
    });
  });

  group('fix_accesos_inventario_dueno.sql', () {
    test('helper de tiendas accesibles incluye dueño y superadmin', () {
      expect(accesos, contains('CREATE OR REPLACE FUNCTION public.fn_tiendas_accesibles_inventario()'));
      expect(accesos, contains('FROM public.app_dat_dueno d WHERE d.uuid = auth.uid()'));
      expect(accesos, contains('FROM public.app_dat_gerente g WHERE g.uuid = auth.uid()'));
      expect(accesos, contains('app_dat_superadmin'));
      expect(accesos, contains('REVOKE ALL ON FUNCTION public.fn_tiendas_accesibles_inventario() FROM PUBLIC'));
      expect(accesos, contains('GRANT EXECUTE ON FUNCTION public.fn_tiendas_accesibles_inventario() TO authenticated'));
    });

    test('el CTE accesos deja de repetir la lista a mano', () {
      expect(accesos, contains('v_ini := position(E\'    accesos AS (\\n\' in d)'));
      expect(accesos, contains('SELECT public.fn_tiendas_accesibles_inventario() AS id_tienda'));
      expect(accesos, contains('fn_listar_operaciones_inventario_new'));
      expect(accesos, contains('ya aplicado'));
      expect(accesos, isNot(contains('FROM app_dat_almacenero  al')));
    });

    test('el rollback restaura el CTE original y quita el helper', () {
      expect(accesosRb, contains('SELECT g.id_tienda  FROM app_dat_gerente'));
      expect(accesosRb, contains('DROP FUNCTION IF EXISTS public.fn_tiendas_accesibles_inventario()'));
    });
  });
}
