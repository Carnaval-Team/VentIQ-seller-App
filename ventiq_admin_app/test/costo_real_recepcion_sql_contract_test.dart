import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato estático de `lib/sql/compra/18_costo_real_en_recepcion.sql`.
///
/// Inspecciona el TEXTO: no ejecuta PL/pgSQL ni sustituye aplicarlo en newa
/// (ya está aplicado allí y verificado sobre la compra 113 / recepción 378).
/// Lo que fija: el costo adicional deja de ser «se calcula después de la
/// recepción» y el reparto deja de borrar lo que no escribió.
const _dir = 'lib/sql/compra';
const _script = '18_costo_real_en_recepcion.sql';
const _rollback = '18_costo_real_en_recepcion_rollback.sql';

String _leer(String archivo) =>
    File('$_dir/$archivo').readAsStringSync().replaceAll('\r\n', '\n');

/// Texto sin comentarios: un `--` que mencione algo no debe contar como código.
String _codigo(String sql) => sql
    .split('\n')
    .where((l) => !l.trimLeft().startsWith('--'))
    .join('\n');

void main() {
  late String sql;
  late String rollback;
  late String cuerpo;

  setUpAll(() {
    sql = _leer(_script);
    rollback = _leer(_rollback);
    cuerpo = _codigo(sql);
  });

  group('18_costo_real_en_recepcion.sql', () {
    test('crea el helper que deriva el unitario aterrizado', () {
      expect(
        cuerpo,
        contains(
          'FUNCTION public.fn_fdi_recepcion_actualizar_costo_real(p_id_operacion bigint)',
        ),
      );
      // costo_real = factura + adicionales / cantidad, sin contar revertidos.
      expect(cuerpo, contains('SET costo_real = calc.costo'));
      expect(cuerpo, contains('AND c.revertido_at IS NULL'));
      // No toca precio_promedio: eso es del completar.
      expect(
        cuerpo,
        isNot(contains('SET precio_promedio')),
      );
    });

    test('repartir_aterrizaje escribe costo_real y no exige lo que no usa', () {
      expect(
        cuerpo,
        contains(
          'PERFORM public.fn_fdi_recepcion_actualizar_costo_real(v_link.id_operacion);',
        ),
      );
      expect(cuerpo, contains('IF v_cargo_usd > 0 AND v_id_tipo IS NULL THEN'));
      expect(
        cuerpo,
        contains('IF COALESCE(v_link.monto_importadora, 0) > 0'),
      );
    });

    test('sin nada que repartir no borra filas (el 2,20 se perdía)', () {
      // Dentro del literal `E'...'` las comillas van duplicadas.
      expect(cuerpo, contains('omitido_por_vacio'));
      // La guarda va antes del DELETE dentro del reemplazo, y el DELETE queda
      // acotado a lo que la función escribió.
      expect(
        cuerpo.indexOf('omitido_por_vacio'),
        lessThan(
          cuerpo.lastIndexOf(
            'DELETE FROM public.app_dat_recepcion_producto_costo c',
          ),
        ),
      );
      expect(
        cuerpo,
        contains(
          'AND (c.id_ajuste IS NOT NULL OR (v_cargo_usd > 0 AND c.id_tipo_costo = v_id_tipo));',
        ),
      );
    });

    test('la recepción con costos escribe costo_real en el alta', () {
      expect(
        cuerpo,
        contains(
          'PERFORM public.fn_fdi_recepcion_actualizar_costo_real(v_operacion);',
        ),
      );
    });

    test('el vínculo aterriza en la misma llamada y devuelve el resultado', () {
      expect(
        cuerpo,
        contains('v_aterrizaje := public.fn_fdi_compra_repartir_aterrizaje(v_link);'),
      );
      expect(cuerpo, contains("''aterrizaje'',v_aterrizaje"));
      // Un fallo no deshace el vínculo, pero viaja en la respuesta.
      expect(cuerpo, contains('EXCEPTION WHEN OTHERS THEN'));
    });

    test('el resumen de la compra cuenta el cargo capitalizado', () {
      expect(
        cuerpo,
        contains('SELECT COALESCE(sum(c.monto_usd), 0) INTO v_cargo'),
      );
      expect(cuerpo, contains('AND c.id_ajuste IS NULL'));
      expect(cuerpo, contains('IF v_cargo = 0 THEN'));
    });

    test('aborta si falta una tabla o una función de la que depende', () {
      expect(cuerpo, contains('RAISE EXCEPTION'));
      expect(cuerpo, contains('app_dat_recepcion_producto_costo'));
      expect(cuerpo, contains('fn_fdi_compra_repartir_aterrizaje'));
    });

    test('deja el helper fuera del alcance de anon', () {
      expect(
        cuerpo,
        contains(
          'REVOKE ALL ON FUNCTION public.fn_fdi_recepcion_actualizar_costo_real(bigint) FROM PUBLIC, anon;',
        ),
      );
      expect(cuerpo, contains('TO authenticated, service_role;'));
    });
  });

  group('18_costo_real_en_recepcion_rollback.sql', () {
    test('dropea el helper y revierte por anclas', () {
      expect(
        rollback,
        contains('DROP FUNCTION IF EXISTS public.fn_fdi_recepcion_actualizar_costo_real(bigint);'),
      );
      expect(rollback, contains("'omitido_por_vacio' in n"));
      expect(
        rollback,
        contains("''status'',''ok'',''id_compra'',p_id_compra,"),
      );
    });

    test('no revierte datos: explica que costo_real se queda', () {
      expect(rollback.toLowerCase(), contains('no revierte datos'));
      expect(rollback, contains('costo_real'));
    });
  });

  test('no hay datos inventados en los scripts', () {
    for (final texto in [sql, rollback]) {
      expect(texto.contains('_getMock'), isFalse);
      expect(texto.contains('// Mock data'), isFalse);
    }
  });
}
