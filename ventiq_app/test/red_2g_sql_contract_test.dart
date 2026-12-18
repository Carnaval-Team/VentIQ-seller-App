import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato del SQL de la fase 2b.
///
/// Igual que los demás contract tests de SQL del repo: esto **no** ejecuta
/// PostgreSQL, solo comprueba que el archivo conserva las propiedades que
/// sostienen el ahorro. La ejecución real se verificó en newa (ver
/// `linea-base.md`): tienda 4/TPV 3, 10 productos → 12 705 B hoy con 3
/// llamadas, 7 479 B con el bundle en 1 llamada.
void main() {
  String leer(String ruta) {
    final File f = File(ruta);
    expect(f.existsSync(), isTrue, reason: 'falta $ruta');
    return f.readAsStringSync();
  }

  group('01_home_bundle.sql', () {
    late String sql;
    late String cuerpo;

    setUpAll(() {
      sql = leer('sql_updates/red_2g/01_home_bundle.sql').toLowerCase();
      // Sin comentarios: las palabras "offset" o "descripcion" pueden aparecer
      // explicando por qué NO se usan.
      cuerpo = sql
          .split('\n')
          .where((String linea) => !linea.trimLeft().startsWith('--'))
          .join('\n');
    });

    test('es aditiva: crea la función, no reemplaza las existentes', () {
      expect(
        sql,
        contains('create or replace function public.get_home_bundle_tpv_v1('),
      );
      // El único `drop` permitido es el de su propia firma anterior (cambiar la
      // firma exige drop: `create or replace` no añade parámetros).
      final Iterable<String> drops = cuerpo
          .split('\n')
          .where((String linea) => linea.trimLeft().startsWith('drop '));
      for (final String drop in drops) {
        expect(
          drop,
          contains('public.get_home_bundle_tpv_v1'),
          reason: 'solo se permite dropear la propia función: $drop',
        );
      }
      expect(cuerpo, isNot(contains('drop table')));
      expect(cuerpo, isNot(contains('drop view')));
      // No redefine las RPC que envuelve.
      expect(
        cuerpo,
        isNot(contains('create or replace function public.get_home_catalogo_tpv')),
      );
      expect(
        cuerpo,
        isNot(
          contains(
            'create or replace function public.get_productos_by_categoria_tpv_search_meta_v4',
          ),
        ),
      );
    });

    test('pide página + 1 para saber si hay más', () {
      expect(sql, contains('limit v_limite + 1'));
      expect(sql, contains('filter (where rn <= v_limite)'));
      expect(sql, contains("'hay_mas'"));
      expect(sql, contains("'siguiente_id'"));
    });

    test('pagina por keyset (id producto), nunca por offset', () {
      expect(cuerpo, contains('p_after_id is null'));
      expect(cuerpo, contains('id_producto > p_after_id'));
      expect(cuerpo, contains('order by id_producto'));
      expect(cuerpo, isNot(contains('offset')));
    });

    test('la proyección no devuelve descripción ni el metadata completo', () {
      expect(cuerpo, contains('jsonb_build_object('));
      // `descripcion` es la columna más pesada de la fila y la tarjeta no la usa.
      expect(cuerpo, isNot(contains("'descripcion'")));
      expect(cuerpo, isNot(contains('descripcion,')));
      // Solo se sacan tres claves del metadata, no el jsonb entero.
      expect(cuerpo, contains("metadata ->> 'es_elaborado'"));
      expect(cuerpo, isNot(contains('to_jsonb(public.app_dat_producto')));
    });

    test('el límite está acotado para que nadie pida 5 000 de golpe', () {
      expect(sql, contains('least(coalesce(p_limit, 50), 200)'));
    });

    test('el rollback borra exactamente la misma firma', () {
      final String rollback = leer(
        'sql_updates/red_2g/01_home_bundle_rollback.sql',
      ).toLowerCase();
      expect(rollback, contains('drop function if exists'));
      expect(rollback, contains('public.get_home_bundle_tpv_v1'));
      expect(
        rollback,
        contains('bigint, bigint, bigint, text, boolean, integer, bigint'),
      );
    });
  });
}
