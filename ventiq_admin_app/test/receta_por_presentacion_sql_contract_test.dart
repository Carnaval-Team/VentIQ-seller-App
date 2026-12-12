import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato estático de la fase 1 de «receta por presentación».
///
/// Lee las migraciones y el script de verificación y comprueba DDL, firmas,
/// orden de argumentos del conversor y la red de seguridad. NO sustituye la
/// ejecución real en PostgreSQL: eso lo cubre
/// `sql_updates/verificar_receta_por_presentacion.sql`, que el humano corre
/// contra el proyecto antes de pasar a la fase 2.
///
/// Plan: `docs/planes/recetas/receta-por-presentacion.md`.
void main() {
  final esquema = File(
    '../supabase/migrations/20261210100000_receta_id_presentacion.sql',
  ).readAsStringSync();
  final motor = File(
    '../supabase/migrations/20261210101000_receta_por_presentacion_motor.sql',
  ).readAsStringSync();
  final verificar = File(
    '../sql_updates/verificar_receta_por_presentacion.sql',
  ).readAsStringSync();
  final devoluciones = File(
    '../supabase/migrations/20261210102000_receta_por_presentacion_devoluciones_costos.sql',
  ).readAsStringSync();
  final verificarFase2 = File(
    '../sql_updates/verificar_devoluciones_costos.sql',
  ).readAsStringSync();
  final reportes = File(
    '../supabase/migrations/20261210103000_receta_por_presentacion_reportes.sql',
  ).readAsStringSync();
  final verificarFase3 = File(
    '../sql_updates/verificar_reportes_receta.sql',
  ).readAsStringSync();
  final cadena = File(
    '../supabase/migrations/20261210110000_cadena_base_no_ultima.sql',
  ).readAsStringSync();
  final verificarCadena = File(
    '../sql_updates/verificar_cadena_base_no_ultima.sql',
  ).readAsStringSync();
  final cadena2 = File(
    '../supabase/migrations/20261210111000_cadena_base_fraccionario.sql',
  ).readAsStringSync();

  /// Cuerpo de `create or replace function public.<nombre>( ... $function$;`.
  ///
  /// Sin `expect` a propósito: se evalúa al declarar el grupo, fuera de un test.
  String cuerpo(String sql, String nombre) {
    final inicio = sql.indexOf('function public.$nombre(');
    if (inicio < 0) {
      throw StateError('falta $nombre en la migración');
    }
    final fin = sql.indexOf(r'$function$;', inicio);
    if (fin <= inicio) {
      throw StateError('no cierra el cuerpo de $nombre');
    }
    return sql.substring(inicio, fin);
  }

  group('migración 1 · la columna', () {
    test('añade id_presentacion sin tocar unidad_medida', () {
      expect(
        esquema,
        contains('add column if not exists id_presentacion bigint'),
      );
      expect(
        esquema.replaceAll(RegExp(r'--.*'), ''),
        isNot(contains('drop column')),
        reason: 'unidad_medida se conserva para las recetas heredadas',
      );
    });

    test('la FK apunta a app_dat_producto_presentacion y cae a base', () {
      expect(
        esquema,
        contains('references public.app_dat_producto_presentacion(id)'),
      );
      expect(esquema, contains('on delete set null'));
    });

    test('el trigger impide una presentación de otro producto', () {
      expect(esquema, contains('fn_validar_presentacion_ingrediente'));
      expect(
        esquema,
        contains('trg_validar_presentacion_ingrediente'),
      );
      expect(esquema, contains('PRESENTACION_NO_PERTENECE_AL_INGREDIENTE'));
      expect(
        esquema,
        contains('pp.id_producto = new.id_ingrediente'),
        reason: 'la validación es por producto, no por nomenclador',
      );
    });

    test('el oráculo legacy es copia del motor viejo y no se expone', () {
      final legacy = cuerpo(
        esquema,
        'fn_obtener_ingredientes_recursivos_legacy',
      );
      expect(legacy, contains('pi.cantidad_necesaria * p_cantidad_producto'));
      expect(legacy, isNot(contains('fn_cantidad_en_base')));
      expect(
        esquema,
        contains(
          'revoke all on function public.fn_obtener_ingredientes_recursivos_legacy',
        ),
      );
    });
  });

  group('migración 2 · el motor', () {
    final recursivos = cuerpo(motor, 'fn_obtener_ingredientes_recursivos');
    final parada = cuerpo(motor, 'fn_ingredientes_con_parada_tanda');

    test('los dos brazos de cada recursión convierten a unidades base', () {
      for (final fn in <String, String>{
        'fn_obtener_ingredientes_recursivos': recursivos,
        'fn_ingredientes_con_parada_tanda': parada,
      }.entries) {
        final llamadas = RegExp(
          r'fn_cantidad_en_base\(pi\.id_presentacion, pi\.cantidad_necesaria\)',
        ).allMatches(fn.value).length;
        expect(
          llamadas,
          2,
          reason:
              '${fn.key}: debe convertir el brazo base y el recursivo '
              '(encontradas $llamadas)',
        );
      }
    });

    test('el conversor recibe el id PRIMERO', () {
      // Con los argumentos invertidos devuelve el id como si fuera la cantidad.
      expect(recursivos, isNot(contains('fn_cantidad_en_base(pi.cantidad_necesaria')));
      expect(parada, isNot(contains('fn_cantidad_en_base(pi.cantidad_necesaria')));
    });

    test('no queda la fórmula cruda multiplicando la receta', () {
      for (final fn in <String, String>{
        'fn_obtener_ingredientes_recursivos': recursivos,
        'fn_ingredientes_con_parada_tanda': parada,
      }.entries) {
        expect(
          fn.value,
          isNot(contains('pi.cantidad_necesaria * ')),
          reason: '${fn.key}: todavía multiplica la cantidad sin convertir',
        );
      }
    });

    test('se conservan firma, columnas de salida y search_path', () {
      expect(recursivos, contains('p_id_producto_elaborado bigint'));
      expect(
        recursivos,
        matches(RegExp(r'p_cantidad_producto\s+numeric default 1')),
      );
      // Las dos tienen default 1 en la viva: omitirlo en el `create or replace`
      // falla con 42P13 "cannot remove parameter defaults from existing function".
      expect(
        parada,
        matches(RegExp(r'p_cantidad_producto\s+numeric default 1')),
      );
      expect(
        recursivos,
        matches(
          RegExp(
            r'id_ingrediente\s+bigint,\s*'
            r'cantidad_total_necesaria\s+numeric,\s*'
            r'nivel_recursion\s+integer',
          ),
        ),
      );
      expect(
        parada,
        matches(
          RegExp(
            r'nivel_recursion\s+integer,\s*'
            r'es_por_tanda\s+boolean',
          ),
        ),
      );
      expect(recursivos, contains("set search_path to 'public', 'pg_catalog'"));
      expect(parada, contains("set search_path to 'public', 'pg_catalog'"));
    });

    test('se respeta la volatilidad de cada función', () {
      // `create or replace` NO conserva la volatilidad: hay que escribirla.
      // recursivos es VOLATILE (default) y no debe llevar `stable`.
      final cabeceraRecursivos = recursivos.split('as \$function\$').first;
      expect(cabeceraRecursivos.toLowerCase(), isNot(contains('stable')));
      expect(cabeceraRecursivos.toLowerCase(), isNot(contains('immutable')));
      // parada_tanda es STABLE.
      final cabeceraParada = parada.split('as \$function\$').first;
      expect(cabeceraParada.toLowerCase(), contains('stable'));
    });

    test('no toca los grants (create or replace los conserva)', () {
      expect(motor.toLowerCase(), isNot(contains('grant execute')));
      expect(motor.toLowerCase(), isNot(contains('revoke')));
    });
  });

  /// Quita comentarios de línea: el encabezado de la migración nombra el motor y
/// las funciones a propósito, y no es código.
  String sinComentarios(String sql) => sql
      .split('\n')
      .map((l) {
        final i = l.indexOf('--');
        return i >= 0 ? l.substring(0, i) : l;
      })
      .join('\n');

  group('fase 2 · devoluciones y costos', () {
    test('parchea los cuatro consumidores directos, no el motor', () {
      for (final fn in <String>[
        'fn_registrar_cambio_estado_operacion_mejorado',
        'fn_registrar_cambio_estado_operacion',
        'cambiar_estado_operacion',
        'fn_costo_ingredientes_producto',
      ]) {
        expect(
          devoluciones,
          contains("'$fn'"),
          reason: 'la migración debe nombrar $fn',
        );
      }
      // El motor es de la fase 1: aquí no se vuelve a tocar.
      expect(
        sinComentarios(devoluciones),
        isNot(contains('fn_obtener_ingredientes_recursivos')),
      );
    });

    test('aplica sobre la definición viva con aserciones, no copiando cuerpos', () {
      expect(devoluciones, contains('pg_get_functiondef'));
      expect(devoluciones, contains('execute v_nuevo'));
      // Sin la aserción, un cambio de cuerpo dejaría la función sin parchear en
      // silencio y la migración diría que fue bien.
      expect(devoluciones, contains('raise exception'));
      expect(devoluciones, contains('position('));
    });

    test('es idempotente', () {
      // Si ya tiene la conversión, no la vuelve a tocar.
      expect(devoluciones, contains('ya estaba convertida'));
      expect(devoluciones, contains('continue'));
    });

    test('convierte la devolución de estado y su SELECT', () {
      expect(
        devoluciones,
        contains(
          'public.fn_cantidad_en_base(v_ingrediente.id_presentacion, v_ingrediente.cantidad_necesaria) * v_productos_extraidos.cantidad',
        ),
      );
      expect(
        devoluciones,
        contains('cantidad_necesaria, id_presentacion'),
        reason: 'el bucle necesita la presentación de la línea',
      );
      expect(devoluciones, contains('regexp_replace'));
    });

    test('convierte los dos brazos de la recursión de costo', () {
      expect(
        devoluciones,
        contains(
          'public.fn_cantidad_en_base(i.id_presentacion, i.cantidad_necesaria)::numeric',
        ),
      );
      expect(
        devoluciones,
        contains(
          'r.cantidad * public.fn_cantidad_en_base(i2.id_presentacion, i2.cantidad_necesaria)::numeric',
        ),
      );
    });

    test('documenta el rollback y no toca grants', () {
      expect(devoluciones.toLowerCase(), contains('rollback'));
      expect(devoluciones.toLowerCase(), isNot(contains('grant execute')));
      expect(devoluciones.toLowerCase(), isNot(contains('revoke')));
    });

    test('la verificación cubre las cuatro funciones y la aritmética', () {
      for (final fn in <String>[
        'fn_registrar_cambio_estado_operacion_mejorado',
        'fn_registrar_cambio_estado_operacion',
        'cambiar_estado_operacion',
        'fn_costo_ingredientes_producto',
      ]) {
        expect(verificarFase2, contains(fn));
      }
      expect(verificarFase2, contains('se_devuelve_por_porcion'));
      expect(verificarFase2, contains('filas_con_presentacion'));
      // La fase 2 no debe haber roto la fase 1.
      expect(verificarFase2, contains('fn_ingredientes_con_parada_tanda'));
    });
  });

  group('fase 3 · reportes de consumo', () {
    const siete = <String>[
      'fn_reporte_ventas_con_proveedor4',
      'fn_reporte_ventas_con_proveedor_por_turno',
      'fn_reporte_ventas_con_proveedor_por_turno_v2',
      'fn_reporte_ventas_con_proveedor_precios_actuales',
      'fn_reporte_ventas_producto_por_moneda',
      'fn_vista_precios_productos3',
      'fn_reporte_cronologico_producto',
    ];

    test('parchea los siete que calculan costo de receta', () {
      for (final fn in siete) {
        expect(reportes, contains("'$fn'"), reason: 'falta $fn');
        expect(verificarFase3, contains(fn));
      }
    });

    test('convierte el patrón de costo exacto', () {
      expect(
        reportes,
        contains(
          'public.fn_cantidad_en_base(pi.id_presentacion, COALESCE(pi.cantidad_necesaria, 0)) *',
        ),
      );
      expect(reportes, contains("'COALESCE(pi.cantidad_necesaria, 0) *'"));
    });

    test('el kardex convierte también la cantidad materializada', () {
      expect(
        reportes,
        contains(
          'public.fn_cantidad_en_base(pi.id_presentacion, pi.cantidad_necesaria)::NUMERIC AS',
        ),
      );
      // Solo al kardex: el resto de reportes no materializa la cantidad.
      expect(reportes, contains("v_fn = 'fn_reporte_cronologico_producto'"));
    });

    test('el listado «quién usa este ingrediente» no se toca', () {
      // Devuelve la receta capturada junto a unidad_medida: convertirla la
      // dejaría diciendo «0.075 g».
      expect(
        sinComentarios(reportes),
        isNot(contains('obtener_productos_que_usan_ingrediente_detallado')),
      );
      expect(verificarFase3, contains('intacto_a_proposito'));
    });

    test('mismo método protegido que la fase 2', () {
      expect(reportes, contains('pg_get_functiondef'));
      expect(reportes, contains('execute v_nuevo'));
      expect(reportes, contains('raise exception'));
      expect(reportes, contains('ya estaba convertida'));
      expect(reportes.toLowerCase(), isNot(contains('grant execute')));
      expect(reportes.toLowerCase(), isNot(contains('revoke')));
    });

    test('la verificación comprueba que las fases 1 y 2 siguen', () {
      expect(verificarFase3, contains('fase1 · fn_obtener_ingredientes_recursivos'));
      expect(verificarFase3, contains('fase2 · fn_costo_ingredientes_producto'));
    });
  });

  group('cadena · la base no tiene que ser el último nivel', () {
    test('parchea los dos validadores con aserciones', () {
      expect(cadena, contains("'fn_ingrediente_base_alcanzable'"));
      expect(cadena, contains("'fn_planificar_entrega_fisica_v2'"));
      expect(cadena, contains('pg_get_functiondef'));
      expect(cadena, contains('execute v_nuevo'));
      expect(cadena, contains('raise exception'));
      expect(cadena, contains('ya estaba migrada'));
    });

    test('el kernel deja de exigir el factor 1 al final', () {
      // La regla nueva: hay una base con factor 1, esté donde esté.
      expect(cadena, contains('v_factores[v_base_idx] <> 1'));
      expect(cadena, contains('unnest(v_es_base)'));
      expect(
        cadena,
        contains(
          'IF v_base_idx IS NULL OR v_base_idx <> v_n THEN v_cadena_valida := false; END IF;',
        ),
        reason: 'se exige como texto esperado antes de sustituirlo',
      );
    });

    test('el planificador cambia sus tres reglas', () {
      // 1) existe un nivel con factor 1
      expect(cadena, contains('WHERE v_factores[g] = 1)'));
      // 2) fraccionario solo en la base
      expect(cadena, contains('AND v_factores[v_i] <> 1 AND v_s[v_i]'));
      // 3) empaques exactos sobre la base, no sobre «el último»
      expect(cadena, contains('IF v_factores[v_t] = 1 AND v_t > 1 THEN'));
    });

    test('la verificación cubre kernel, planificador y regresión', () {
      expect(verificarCadena, contains('fn_ingrediente_base_alcanzable'));
      expect(verificarCadena, contains('fn_planificar_entrega_fisica_v2'));
      // Ninguna otra función debe seguir asumiendo la base al final.
      expect(verificarCadena, contains('%v_factores[v_n]%'));
      expect(verificarCadena, contains('%v_t = v_n%'));
      expect(verificarCadena, contains('%v_i < v_n%'));
      // La cuarta forma: la cantidad fraccionaria se decidía por «el último».
      expect(verificarCadena, contains('%v_t < v_n%'));
      // Y la cadena del caso reportado no se toca: se arregla el validador.
      expect(verificarCadena, contains('12724, 12735, 12746, 12748, 12749'));
    });

    test('la cantidad fraccionaria se decide por la base', () {
      // Tercera aparición de la misma suposición: `v_t < v_n` en la cantidad
      // pedida. Sin este parche, pedir 0.1 Unidad se rechazaba como no
      // fraccionable aunque la receta esté en gramos.
      expect(cadena2, contains("'fn_planificar_entrega_fisica_v2'"));
      expect(
        cadena2,
        contains(
          'IF NOT v_fraccionable[v_t] AND v_t < v_n AND p_cantidad <> trunc(p_cantidad) THEN',
        ),
        reason: 'se exige como texto esperado antes de sustituirlo',
      );
      expect(
        cadena2,
        contains(
          'IF NOT v_fraccionable[v_t] AND v_factores[v_t] <> 1 AND p_cantidad <> trunc(p_cantidad) THEN',
        ),
      );
      expect(cadena2, contains('pg_get_functiondef'));
      expect(cadena2, contains('ya estaba migrada'));
    });
  });

  group('verificación en PostgreSQL', () {
    test('trae la prueba madre contra la fórmula vieja', () {
      expect(verificar, contains('fn_obtener_ingredientes_recursivos_legacy'));
      expect(verificar, contains('except'));
      expect(verificar, contains('solo_en_nuevo'));
      // La referencia en línea es una CTE recursiva: sin `with recursive`
      // PostgreSQL falla con «relation "rec" does not exist».
      expect(verificar, contains('with recursive q(qty)'));
    });

    test('trae los canarios del conversor y de la receta real', () {
      expect(verificar, contains('fn_cantidad_en_base(12996, 30)'));
      expect(verificar, contains('fn_cantidad_en_base(null, 30)'));
      // La receta se lee de la tabla: la función recursiva no expone la
      // presentación de cada línea.
      expect(verificar, contains('where pi.id_producto_elaborado = 12726'));
    });

    test('verifica que el oráculo no quedó expuesto a los clientes', () {
      expect(verificar, contains("has_function_privilege('authenticated'"));
      expect(verificar, contains("has_function_privilege('anon'"));
    });
  });
}