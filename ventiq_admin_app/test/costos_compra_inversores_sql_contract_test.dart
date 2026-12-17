import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato estático de las migraciones 20 (regla) y 21 (reparación) de
/// `lib/sql/compra/`. Inspecciona el texto: no ejecuta PL/pgSQL. Aplicadas y
/// verificadas en newa sobre la compra 115 (Seguro 5.000, modo inversores).
const _dir = 'lib/sql/compra';

String _leer(String archivo) =>
    File('$_dir/$archivo').readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  late String regla;
  late String rollback20;
  late String reparar;
  late String rollback21;

  setUpAll(() {
    regla = _leer('20_ajustes_compra_financiados.sql');
    rollback20 = _leer('20_ajustes_compra_financiados_rollback.sql');
    reparar = _leer('21_reparar_ajustes_externos_inversores.sql');
    rollback21 = _leer('21_reparar_ajustes_externos_inversores_rollback.sql');
  });

  group('20 — el adicional de la compra se financia', () {
    test('normaliza CRLF e idempotencia', () {
      expect(regla, contains(r"E'\r\n', E'\n'"));
      expect(regla.toLowerCase(), contains('ya aplicado'));
    });

    test('R8 deja de bloquear el ajuste, pero no el cargo de la recepción', () {
      expect(regla, contains("TG_TABLE_NAME <> ''fdi_dat_compra_ajuste''"));
      // El cargo de la recepción conserva el rechazo dentro del IF.
      expect(regla, contains("IF TG_TABLE_NAME <> ''fdi_dat_compra_ajuste'' THEN"));
    });

    test('las tres altas de ajuste usan fondo, no externo para inversores', () {
      expect(
        (regla.split("n := replace(n, ancla, '''fondo''');").length - 1),
        3,
        reason: 'crear, editar y ajuste tardío',
      );
    });

    test('postflight impide que alguna función siga derivando externo', () {
      // Dentro de los literales `E'...'` las comillas van duplicadas.
      expect(regla, contains("''inversores'' THEN ''externo''"));
      expect(regla, contains('sigue derivando externo para inversores'));
    });

    test('el rollback restituye la expresión por modo', () {
      expect(
        rollback20,
        contains("CASE WHEN p_modo_liquidacion = 'inversores' THEN 'externo' ELSE 'fondo' END"),
      );
      expect(
        rollback20,
        contains("CASE WHEN v_c.modo_liquidacion = 'inversores' THEN 'externo' ELSE 'fondo' END"),
      );
      expect(rollback20, contains("IF position(con in n) = 0 THEN"));
    });
  });

  group('21 — reparación de datos', () {
    test('no inventa dinero: no crea aportes', () {
      expect(reparar, isNot(contains('INSERT INTO public.fdi_dat_compra_aporte')));
      expect(reparar.toLowerCase(), contains('no crea aportes'));
    });

    test('sólo devuelve a creada si no hay dinero del fondo comprometido', () {
      expect(reparar, contains("p.origen IS DISTINCT FROM 'aporte'"));
      expect(reparar, contains('revísela a mano'));
      expect(reparar, contains("SET estado = 'creada'"));
    });

    test('reclasifica el ajuste y recalcula la compra', () {
      expect(reparar, contains("SET origen_pago = 'fondo'"));
      expect(reparar, contains('PERFORM public.fn_fdi_compra_recalcular(v_c.id)'));
    });

    test('marca el historial con el texto que usa el rollback', () {
      expect(reparar, contains('Reparacion: los costos adicionales'));
      expect(rollback21, contains("h.motivo LIKE 'Reparacion: los costos adicionales%'"));
    });

    test('el rollback no recrea pagos ni el estado pagada', () {
      expect(rollback21, isNot(contains('INSERT INTO public.fdi_dat_compra_pago')));
      expect(rollback21, contains("SET origen_pago = 'externo'"));
      expect(rollback21.toLowerCase(), contains('no puede deshacer'));
    });
  });
}
