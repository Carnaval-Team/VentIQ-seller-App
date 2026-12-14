import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato estático de la fase 2 de combustibles (motor SQL).
///
/// Lee las migraciones y comprueba DDL, firmas y nombres. NO sustituye la
/// ejecución real en PostgreSQL: eso lo cubre `lib/sql/combustible/verify.sql`
/// ejecutado en `newa`.
void main() {
  const dir = 'lib/sql/combustible';
  final esquema = File('$dir/01_esquema.sql').readAsStringSync();
  final funciones = File('$dir/02_funciones.sql').readAsStringSync();
  final compra = File('$dir/03_compra.sql').readAsStringSync();
  final acciones = File('$dir/04_acciones.sql').readAsStringSync();
  final liquidacion = File('$dir/05_liquidacion.sql').readAsStringSync();
  final verify = File('$dir/verify.sql').readAsStringSync();
  final rbEsquema = File('$dir/01_esquema_rollback.sql').readAsStringSync();
  final rbFunciones = File('$dir/02_funciones_rollback.sql').readAsStringSync();
  final rbCompra = File('$dir/03_compra_rollback.sql').readAsStringSync();
  final rbAcciones = File('$dir/04_acciones_rollback.sql').readAsStringSync();
  final rbLiquidacion = File('$dir/05_liquidacion_rollback.sql').readAsStringSync();

  /// Quita comentarios de línea y literales de cadena: quedan solo sentencias.
  String sentencias(String sql) {
    final sinComentarios = sql
        .split('\n')
        .map((l) {
          final i = l.indexOf('--');
          return i >= 0 ? l.substring(0, i) : l;
        })
        .join('\n');
    return sinComentarios.replaceAll(RegExp(r"'(?:[^']|'')*'"), "''");
  }

  /// Cuerpo de una función `$function$ ... $function$;`.
  String cuerpoDe(String sql, String nombre) {
    final inicio = sql.indexOf('FUNCTION public.$nombre(');
    expect(inicio, greaterThanOrEqualTo(0), reason: 'falta $nombre');
    final fin = sql.indexOf(r'$function$;', inicio);
    expect(fin, greaterThan(inicio), reason: 'no cierra el cuerpo de $nombre');
    return sql.substring(inicio, fin);
  }

  /// Lista de parámetros de la cabecera de una función.
  String firmaDe(String sql, String nombre) {
    final m = RegExp(
      'FUNCTION public\\.$nombre\\(([\\s\\S]*?)\\)\\s*\\n?RETURNS',
    ).firstMatch(sql);
    expect(m, isNotNull, reason: 'no se encontró la cabecera de $nombre');
    return m!.group(1)!.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  group('migraciones idempotentes con rollback al lado', () {
    for (final par in [
      [esquema, rbEsquema, '01_esquema.sql'],
      [funciones, rbFunciones, '02_funciones.sql'],
      [compra, rbCompra, '03_compra.sql'],
      [acciones, rbAcciones, '04_acciones.sql'],
      [liquidacion, rbLiquidacion, '05_liquidacion.sql'],
    ]) {
      test('${par[2]} abre y cierra transacción', () {
        // Cabecera de comentarios permitida: lo que importa es que TODA la
        // migración vaya en una transacción y termine en COMMIT.
        expect(RegExp(r'(^|\n)BEGIN;').hasMatch(par[0]), isTrue);
        expect(par[0].trimRight(), endsWith('COMMIT;'));
        expect(RegExp(r'(^|\n)BEGIN;').hasMatch(par[1]), isTrue);
        expect(par[1].trimRight(), endsWith('COMMIT;'));
      });
    }

    test('el DDL es aditivo e idempotente', () {
      expect(esquema, contains('ADD COLUMN IF NOT EXISTS isotanque text'));
      expect(esquema, contains('CREATE TABLE IF NOT EXISTS public.fdi_dat_combustible_movimiento'));
      expect(esquema, contains('CREATE TABLE IF NOT EXISTS public.fdi_dat_combustible_venta'));
      expect(esquema, contains('CREATE OR REPLACE FUNCTION public.fn_combustible_normalizar'));
      // Nada de borrar datos ajenos.
      expect(esquema, isNot(contains('DROP TABLE')));
      expect(esquema, isNot(contains('DELETE FROM public.app_dat_')));
    });
  });

  group('01 · esquema del sub-libro por isotanque (D1)', () {
    test('el ledger tiene las columnas y los CHECK del plan', () {
      final t = esquema.substring(
        esquema.indexOf('CREATE TABLE IF NOT EXISTS public.fdi_dat_combustible_movimiento'),
        esquema.indexOf('CREATE TABLE IF NOT EXISTS public.fdi_dat_combustible_venta'),
      );
      for (final col in [
        'id_tienda          bigint NOT NULL REFERENCES public.app_dat_tienda(id)',
        'id_producto        bigint NOT NULL REFERENCES public.app_dat_producto(id)',
        'isotanque          text   NOT NULL CHECK (btrim(isotanque) <> \'\')',
        'cantidad           numeric(14,4) NOT NULL CHECK (cantidad > 0)',
        'id_operacion       bigint',
        'id_compra_linea    bigint',
        'nota               text',
        'created_by         uuid',
        'idempotency_key    uuid UNIQUE',
        'created_at         timestamptz NOT NULL DEFAULT now()',
      ]) {
        expect(t, contains(col), reason: 'falta la columna: $col');
      }
      expect(
        t,
        contains(
          "tipo               text   NOT NULL CHECK (tipo IN ('inicial','recepcion','merma','ajuste'))",
        ),
      );
    });

    test('la asignación de venta tiene su UNIQUE y su índice', () {
      expect(
        esquema,
        contains('UNIQUE (id_operacion_venta, id_producto, isotanque)'),
      );
      expect(esquema, contains('id_operacion_venta  bigint NOT NULL'));
      expect(esquema, contains('id_liquidacion      bigint,'));
      expect(
        esquema,
        contains(
          'idx_combustible_venta_tienda_prod_tanque\n    ON public.fdi_dat_combustible_venta (id_tienda, id_producto, isotanque)',
        ),
      );
    });

    test('el normalizador recorta, colapsa espacios y pasa a mayúsculas', () {
      final cuerpo = cuerpoDe(esquema, 'fn_combustible_normalizar');
      expect(cuerpo, contains('regexp_replace'));
      expect(cuerpo, contains("'[[:space:]]+'"));
      expect(cuerpo, contains('upper('));
      expect(cuerpo, contains('NULLIF('));
      expect(cuerpo, contains('IMMUTABLE'));
    });

    test('RLS, policies y permisos en el mismo bloque', () {
      expect(esquema, contains('ENABLE ROW LEVEL SECURITY'));
      expect(esquema, contains('fn_user_can_read_tienda(id_tienda)'));
      expect(esquema, contains('fn_user_is_gerente_or_superadmin(id_tienda)'));
      expect(esquema, contains('REVOKE ALL ON public.%I FROM PUBLIC'));
      expect(esquema, contains('REVOKE ALL ON public.%I FROM anon'));
      expect(
        esquema,
        contains('GRANT SELECT, INSERT, UPDATE, DELETE ON public.%I TO authenticated'),
      );
      // Las dos tablas, no solo una.
      expect(
        esquema,
        contains(
          "ARRAY['fdi_dat_combustible_movimiento','fdi_dat_combustible_venta']",
        ),
      );
    });

    test('la semilla del motivo «Merma» es idempotente y sin id fijo', () {
      expect(
        esquema,
        contains('INSERT INTO public.app_nom_motivo_extraccion (denominacion, descripcion)'),
      );
      expect(esquema, contains('WHERE NOT EXISTS ('));
      expect(esquema, contains("IN ('merma', 'merma / daño')"));
      expect(esquema, isNot(contains('(1, \'Merma\')')));
    });

    test('el preflight exige las dependencias y aborta antes de tocar nada', () {
      expect(esquema, contains("to_regclass('public.fdi_dat_compra_linea') IS NULL"));
      expect(esquema, contains('es_combustible'));
      expect(
        esquema.indexOf("RAISE EXCEPTION 'Falta fdi_dat_compra_linea"),
        lessThan(esquema.indexOf('ADD COLUMN IF NOT EXISTS isotanque')),
      );
    });
  });

  group('02 · resumen, FIFO y detalle (reglas de cálculo)', () {
    test('el universo son los combustibles vivos de la tienda', () {
      final cuerpo = cuerpoDe(funciones, 'fn_combustible_resumen');
      expect(cuerpo, contains('COALESCE(p.es_combustible, false) = true'));
      expect(cuerpo, contains('p.deleted_at IS NULL'));
      expect(cuerpo, contains('p.id_tienda = p_id_tienda'));
    });

    test('recibido excluye operaciones con último estado 3 o 4', () {
      final cuerpo = cuerpoDe(funciones, 'fn_combustible_resumen');
      expect(cuerpo, contains("m.tipo = 'recepcion'"));
      expect(cuerpo, contains('NOT (COALESCE(e.ultimo_estado, 0) IN (3, 4))'));
      expect(cuerpo, contains('ORDER BY eo.id DESC'));
    });

    test('existencia, descuadre y valor siguen las reglas del plan', () {
      final cuerpo = cuerpoDe(funciones, 'fn_combustible_resumen');
      expect(
        cuerpo,
        contains(
          'b.inicial_total + b.recibido_total - b.mermado_total - b.vendido_total AS existencia_teorica',
        ),
      );
      expect(
        cuerpo,
        contains(
          'COALESCE(st.stock_real, 0) - COALESCE(ij.existencia_teorica, 0) AS descuadre',
        ),
      );
      expect(cuerpo, contains('round(i.existencia_teorica * p.precio_promedio, 2)'));
      // El valor usa la presentación base.
      expect(cuerpo, contains('pp.es_base = true'));
      // El stock real es la última fila del ledger por producto/ubicación.
      expect(cuerpo, contains('SELECT max(ip2.id)'));
      expect(cuerpo, contains('app_dat_inventario_productos'));
      expect(cuerpo, contains('al.id_tienda = p_id_tienda'));
    });

    test('el resumen lista los isotanques del más viejo al más nuevo', () {
      final cuerpo = cuerpoDe(funciones, 'fn_combustible_resumen');
      expect(
        cuerpo,
        contains(
          "min(m.created_at) FILTER (WHERE m.tipo = 'recepcion') AS primera_recepcion",
        ),
      );
      expect(cuerpo, contains('min(m.id) AS primer_id'));
      expect(
        cuerpo,
        contains(
          "ORDER BY COALESCE(i.primera_recepcion, 'infinity'::timestamptz), "
          'COALESCE(i.primer_id, 9223372036854775807), i.isotanque',
        ),
      );
    });

    test('el resumen Devuelve sin_asignar del remanente FIFO', () {
      final cuerpo = cuerpoDe(funciones, 'fn_combustible_resumen');
      expect(cuerpo, contains("fp.isotanque = 'SIN ASIGNAR'"));
      expect(cuerpo, contains("ft.isotanque = 'SIN ASIGNAR'"));
      expect(cuerpo, contains('sin_asignar_total'));
    });

    test('FIFO es STABLE y no escribe', () {
      final cuerpo = cuerpoDe(funciones, 'fn_combustible_asignacion_fifo');
      expect(cuerpo, contains('STABLE'));
      final limpio = sentencias(cuerpo);
      for (final verbo in ['INSERT INTO', 'DELETE FROM', 'TRUNCATE']) {
        expect(limpio, isNot(contains(verbo)), reason: 'FIFO no debe escribir');
      }
      expect(
        RegExp(r'\bUPDATE\b').hasMatch(limpio),
        isFalse,
        reason: 'FIFO no debe escribir',
      );
    });

    test('FIFO devuelve la tabla y usa SIN ASIGNAR', () {
      final cuerpo = cuerpoDe(funciones, 'fn_combustible_asignacion_fifo');
      for (final campo in [
        'id_operacion_venta bigint',
        'id_producto        bigint',
        'isotanque          text',
        'cantidad           numeric',
      ]) {
        expect(cuerpo, contains(campo));
      }
      expect(cuerpo, contains("'SIN ASIGNAR'::text"));
      expect(cuerpo, contains('ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW'));
    });

    test('las ventas se ordenan por created_at e id; los tanques por primera recepción', () {
      final cuerpo = cuerpoDe(funciones, 'fn_combustible_asignacion_fifo');
      expect(cuerpo, contains('ORDER BY v.created_at, v.id_op'));
      expect(
        cuerpo,
        contains(
          "ORDER BY COALESCE(s.primera_recepcion, 'infinity'::timestamptz), s.primer_id",
        ),
      );
      expect(cuerpo, contains("min(mv.created_at) FILTER (WHERE mv.tipo = 'recepcion')"));
    });

    test('las ventas FIFO son ventas pagadas, completadas y del producto', () {
      final cuerpo = cuerpoDe(funciones, 'fn_combustible_asignacion_fifo');
      expect(cuerpo, contains('ov.es_pagada = true'));
      expect(cuerpo, contains('e.estado = 2'));
      expect(cuerpo, contains('app_dat_extraccion_productos'));
      expect(cuerpo, contains("lower(t.denominacion) = 'venta'"));
    });

    test('el detalle une movimientos y ventas y marca las canceladas', () {
      final cuerpo = cuerpoDe(funciones, 'fn_combustible_detalle');
      expect(cuerpo, contains('fdi_dat_combustible_movimiento'));
      expect(cuerpo, contains('fn_combustible_asignacion_fifo'));
      expect(cuerpo, contains("COALESCE(e.ultimo_estado, 0) IN (3, 4)"));
      expect(cuerpo, contains('AS cancelada'));
      expect(cuerpo, contains('ORDER BY r.fecha DESC'));
      // El autor humano se resuelve por uuid, sin tabla nueva.
      expect(cuerpo, contains('app_dat_trabajadores'));
    });

    test('las tres funciones son STABLE, SECURITY DEFINER y cierran EXECUTE', () {
      for (final nombre in [
        'fn_combustible_resumen',
        'fn_combustible_asignacion_fifo',
        'fn_combustible_detalle',
      ]) {
        final cuerpo = cuerpoDe(funciones, nombre);
        expect(cuerpo, contains('STABLE'));
        expect(cuerpo, contains('SECURITY DEFINER'));
        expect(cuerpo, contains('fn_user_can_read_tienda'));
      }
      expect(
        funciones,
        contains('FROM PUBLIC, anon;'),
      );
      expect(funciones, contains('TO authenticated, service_role;'));
    });
  });

  group('03 · compra: isotanque obligatorio para combustible', () {
    test('las cinco firmas quedan idénticas', () {
      expect(
        firmaDe(compra, 'fn_fdi_compra_crear'),
        "p_id_tienda bigint, p_id_proveedor bigint, p_numero_factura text, "
        "p_fecha_factura date, p_moneda_total text, p_tasa_factura numeric, "
        "p_lineas jsonb, p_ajustes jsonb DEFAULT '[]'::jsonb, "
        "p_modo_liquidacion text DEFAULT 'fondo'::text, "
        "p_politica_pago text DEFAULT 'al_pagar'::text, "
        "p_observacion text DEFAULT NULL::text, "
        "p_idempotency_key uuid DEFAULT NULL::uuid",
      );
      expect(
        firmaDe(compra, 'fn_fdi_compra_editar'),
        "p_id_compra bigint, p_numero_factura text, p_fecha_factura date, "
        "p_moneda_total text, p_tasa_factura numeric, p_lineas jsonb, "
        "p_ajustes jsonb DEFAULT '[]'::jsonb, "
        "p_observacion text DEFAULT NULL::text",
      );
      expect(firmaDe(compra, 'fn_fdi_compra_detalle'), 'p_id_compra bigint');
      expect(
        firmaDe(compra, 'fn_fdi_compra_recepcion_pendiente'),
        'p_id_compra bigint',
      );
      expect(
        firmaDe(compra, 'fn_fdi_compra_vincular_recepcion'),
        'p_id_operacion bigint, p_id_compra bigint, p_lineas jsonb, '
        'p_confirmar_exceso boolean DEFAULT false, '
        'p_pct_importadora numeric DEFAULT 0, '
        'p_base_importadora numeric DEFAULT 0, '
        'p_reembolso_importadora numeric DEFAULT 0, '
        "p_origen_pago text DEFAULT 'wallet_importadora'::text",
      );
    });

    test('crear y editar normalizan, exigen y persisten el isotanque', () {
      for (final nombre in ['fn_fdi_compra_crear', 'fn_fdi_compra_editar']) {
        final cuerpo = cuerpoDe(compra, nombre);
        expect(
          cuerpo,
          contains("public.fn_combustible_normalizar(v_linea->>'isotanque')"),
        );
        expect(
          cuerpo,
          contains(
            'IF COALESCE(v_es_comb, false) AND v_iso IS NULL THEN',
          ),
        );
        expect(cuerpo, contains('SELECT p.es_combustible INTO v_es_comb'));
        expect(cuerpo, contains('isotanque)\n        VALUES'));
        expect(cuerpo, contains('v_iso);'));
      }
      expect(
        RegExp(r"RAISE EXCEPTION 'ISOTANQUE_REQUERIDO").allMatches(compra).length,
        2,
        reason: 'alta y edición exigen isotanque',
      );
      expect(
        RegExp(r"ISOTANQUE_REQUERIDO: la línea % .*?USING ERRCODE = '22023'")
            .hasMatch(compra.replaceAll(RegExp(r'\s+'), ' ')),
        isTrue,
      );
    });

    test('el detalle y el pendiente devuelven isotanque por línea', () {
      expect(
        cuerpoDe(compra, 'fn_fdi_compra_detalle'),
        contains("'isotanque',l.isotanque,"),
      );
      final pendiente = cuerpoDe(compra, 'fn_fdi_compra_recepcion_pendiente');
      expect(pendiente, contains("'isotanque', x.isotanque,"));
      expect(pendiente, contains('l.isotanque,'));
      // No se pierde el valor recibido que ya devolvía 13e.
      expect(
        cuerpoDe(compra, 'fn_fdi_compra_detalle'),
        contains('valor_recibido'),
      );
    });

    test('vincular escribe el sub-libro una sola vez', () {
      final cuerpo = cuerpoDe(compra, 'fn_fdi_compra_vincular_recepcion');
      expect(
        cuerpo,
        contains(
          'INSERT INTO public.fdi_dat_combustible_movimiento (\n'
          '                    id_tienda, id_producto, isotanque, tipo, cantidad,\n'
          '                    id_operacion, id_compra_linea, nota, created_by)',
        ),
      );
      expect(cuerpo, contains("'recepcion', v_recibido"));
      expect(cuerpo, contains('p_id_operacion, v_l.id'));
      expect(cuerpo, contains('WHERE NOT EXISTS ('));
      expect(cuerpo, contains('AND m.id_compra_linea = v_l.id'));
      expect(cuerpo, contains('COALESCE(v_es_comb, false)'));
    });

    test('una compra histórica sin isotanque no bloquea la recepción', () {
      final cuerpo = cuerpoDe(compra, 'fn_fdi_compra_vincular_recepcion');
      expect(cuerpo, contains('v_sin_iso := v_sin_iso + 1'));
      expect(cuerpo, contains("'combustible_sin_isotanque',v_sin_iso"));
    });

    test('no toca la liquidación ni inserta en el inventario real', () {
      expect(compra, isNot(contains('fn_fdi_crear_liquidacion')));
      expect(compra, isNot(contains('INSERT INTO public.app_dat_inventario_productos')));
      expect(compra, isNot(contains('INSERT INTO public.app_dat_recepcion_productos')));
      expect(compra, isNot(contains('UPDATE public.app_dat_recepcion_productos')));
      expect(compra, isNot(contains('fdi_dat_liquidacion')));
    });
  });

  group('04 · acciones del isotanque', () {
    test('las tres firmas de la fase 6 son las del plan', () {
      expect(
        firmaDe(acciones, 'fn_combustible_recibir_mas'),
        'p_id_tienda bigint, p_id_producto bigint, p_isotanque text, '
        'p_cantidad numeric, p_precio_unitario numeric DEFAULT NULL, '
        'p_id_ubicacion bigint DEFAULT NULL, '
        'p_nota text DEFAULT NULL, '
        'p_idempotency_key uuid DEFAULT NULL',
      );
      expect(
        firmaDe(acciones, 'fn_combustible_registrar_merma'),
        'p_id_tienda bigint, p_id_producto bigint, p_isotanque text, '
        'p_cantidad numeric, p_motivo text DEFAULT NULL, '
        'p_id_operacion bigint DEFAULT NULL, '
        'p_nota text DEFAULT NULL, '
        'p_idempotency_key uuid DEFAULT NULL',
      );
      expect(
        firmaDe(acciones, 'fn_combustible_asignar_inicial'),
        'p_id_tienda bigint, p_id_producto bigint, p_isotanque text, '
        'p_cantidad numeric, p_nota text DEFAULT NULL',
      );
    });

    test('el archivo documenta el camino implementado', () {
      expect(acciones, contains('CAMINO IMPLEMENTADO'));
      expect(acciones, contains('REUTILIZACIÓN TRANSACCIONAL'));
      // Queda escrito por qué no se usó el fallback.
      expect(
        acciones,
        contains('fn_registrar_recepcion_con_inventario'),
      );
      expect(acciones, contains('estado 1'));
    });

    test('las tres son SECURITY DEFINER con search_path y permiso de escritura', () {
      for (final nombre in [
        'fn_combustible_recibir_mas',
        'fn_combustible_registrar_merma',
        'fn_combustible_asignar_inicial',
      ]) {
        final cuerpo = cuerpoDe(acciones, nombre);
        expect(cuerpo, contains('SECURITY DEFINER'));
        expect(cuerpo, contains('SET search_path = public'));
        expect(cuerpo, contains('fn_user_is_gerente_or_superadmin'));
        // El dueño no está en fn_user_is_gerente_or_superadmin: se comprueba aparte.
        expect(cuerpo, contains('app_dat_dueno'));
        expect(cuerpo, contains('42501'));
      }
      expect(
        RegExp(r'REVOKE ALL ON FUNCTION public\.fn_combustible_').allMatches(acciones).length,
        3,
      );
      expect(acciones, contains('FROM PUBLIC, anon;'));
      expect(acciones, contains('TO authenticated, service_role;'));
    });

    test('recibir_mas reutiliza recepción + completado en una transacción', () {
      final cuerpo = cuerpoDe(acciones, 'fn_combustible_recibir_mas');
      expect(cuerpo, contains('fn_registrar_recepcion_con_inventario'));
      expect(cuerpo, contains('fn_completar_recepcion_operacion'));
      expect(RegExp(r"'tipo',\s+'recepcion'").hasMatch(cuerpo), isTrue);
      expect(cuerpo, contains('RECEPCION_INVENTARIO_FALLIDO'));
      // El orden importa: primero crea la recepción, después la completa.
      expect(
        cuerpo.indexOf('fn_registrar_recepcion_con_inventario'),
        lessThan(cuerpo.indexOf('fn_completar_recepcion_operacion')),
      );
      // Idempotencia por clave: replay antes de escribir nada.
      expect(cuerpo, contains('idempotent_replay'));
      expect(cuerpo, contains('IDEMPOTENCY_KEY_REQUERIDA'));
      expect(cuerpo, contains('IDEMPOTENCY_KEY_REUSED'));
      expect(cuerpo, contains('pg_advisory_xact_lock'));
    });

    test('merma resuelve el motivo por denominación y no por id fijo', () {
      final cuerpo = cuerpoDe(acciones, 'fn_combustible_registrar_merma');
      expect(cuerpo, contains('app_nom_motivo_extraccion'));
      expect(cuerpo, contains("IN ('merma', 'merma / daño')"));
      expect(cuerpo, contains('lower(btrim(m.denominacion))'));
      // Nunca un id fijo de motivo.
      expect(
        RegExp(r'p_id_motivo_operacion\s*:=\s*[0-9]').hasMatch(cuerpo),
        isFalse,
      );
      expect(cuerpo, contains('MOTIVO_NO_SOPORTADO'));
      expect(cuerpo, contains('MOTIVO_MERMA_NO_DISPONIBLE'));
    });

    test('merma crea la extracción existente, no el ajuste de motivo libre', () {
      final cuerpo = cuerpoDe(acciones, 'fn_combustible_registrar_merma');
      expect(cuerpo, contains('fn_crear_extraccion_con_movimiento_v2'));
      expect(cuerpo, contains('p_client_request_uuid := p_idempotency_key'));
      expect(cuerpo, isNot(contains('fn_insertar_ajuste_inventario2')));
      expect(cuerpo, contains('EXTRACCION_FALLIDA'));
    });

    test('merma rechaza dejar la existencia teórica en negativo', () {
      final cuerpo = cuerpoDe(acciones, 'fn_combustible_registrar_merma');
      expect(cuerpo, contains('MERMA_EXCEDE_EXISTENCIA'));
      expect(cuerpo, contains('GREATEST(v_existencia, 0)'));
      // Mismas reglas que fn_combustible_resumen: 3/4 fuera y FIFO para el vendido.
      expect(cuerpo, contains('COALESCE(e.ultimo_estado, 0) IN (3, 4)'));
      expect(cuerpo, contains('fn_combustible_asignacion_fifo'));
      expect(cuerpo, contains("WHEN 'inicial' THEN m.cantidad"));
      // Si el stock real no alcanza (descuadre) tampoco deja pasar.
      expect(cuerpo, contains('MERMA_EXCEDE_STOCK'));
      // Modo adjunto por p_id_operacion (reparación), validado.
      expect(cuerpo, contains('ID_OPERACION_INVALIDA'));
      expect(cuerpo, contains('MERMA_YA_REGISTRADA'));
    });

    test('la inicial es única por isotanque y no mueve stock real', () {
      final cuerpo = cuerpoDe(acciones, 'fn_combustible_asignar_inicial');
      expect(cuerpo, contains('INICIAL_YA_ASIGNADA'));
      expect(cuerpo, contains('WHEN unique_violation THEN'));
      expect(RegExp(r"'tipo',\s+'inicial'").hasMatch(cuerpo), isTrue);
      expect(RegExp(r"'stock_movido',\s+false").hasMatch(cuerpo), isTrue);
      final limpio = sentencias(cuerpo);
      expect(limpio, isNot(contains('app_dat_inventario_productos')));
      expect(limpio, isNot(contains('INSERT INTO public.app_dat_operaciones')));
      expect(acciones, isNot(contains('CREATE TABLE')));
    });

    test('el índice único parcial de la inicial es la garantía real', () {
      expect(
        acciones,
        contains('CREATE UNIQUE INDEX IF NOT EXISTS uq_combustible_mov_inicial'),
      );
      expect(
        acciones,
        contains(
          'ON public.fdi_dat_combustible_movimiento (id_tienda, id_producto, isotanque)\n'
          "    WHERE tipo = 'inicial';",
        ),
      );
      // El ledger ya admite el tipo desde la fase 2: no se toca el CHECK.
      expect(acciones, isNot(contains("CHECK (tipo IN")));
    });

    test('04 no toca liquidación, compra ni inventario real', () {
      final limpio = sentencias(acciones);
      expect(limpio, isNot(contains('fn_fdi_crear_liquidacion')));
      expect(limpio, isNot(contains('fn_fdi_compra_')));
      expect(limpio, isNot(contains('INSERT INTO public.app_dat_inventario_productos')));
      expect(limpio, isNot(contains('DELETE FROM')));
      expect(limpio, isNot(contains('TRUNCATE')));
      expect(limpio, isNot(contains('UPDATE public.app_dat_')));
    });
  });

  group('05 · liquidación por isotanque', () {
    test('el satélite cuelga de la liquidación con PK y ON DELETE CASCADE', () {
      final tabla = liquidacion.substring(
        liquidacion.indexOf(
          'CREATE TABLE IF NOT EXISTS public.fdi_dat_liquidacion_combustible',
        ),
        liquidacion.indexOf(
          'COMMENT ON TABLE public.fdi_dat_liquidacion_combustible',
        ),
      );
      expect(tabla, contains('id_liquidacion bigint PRIMARY KEY'));
      expect(
        tabla,
        contains('REFERENCES public.fdi_dat_liquidacion(id) ON DELETE CASCADE'),
      );
      expect(tabla, contains('id_tienda      bigint NOT NULL'));
      expect(tabla, contains('id_producto    bigint NOT NULL'));
      expect(
        tabla,
        contains("isotanque      text   NOT NULL CHECK (btrim(isotanque) <> '')"),
      );
      expect(tabla, contains('created_at     timestamptz NOT NULL DEFAULT now()'));
      // La liquidación NO se amplía: el alcance va en el satélite.
      expect(liquidacion, isNot(contains('ADD COLUMN')));
    });

    test('RLS + policy SELECT por fn_user_can_read_tienda, escritura solo por RPC', () {
      expect(
        liquidacion,
        contains(
          'ALTER TABLE public.fdi_dat_liquidacion_combustible ENABLE ROW LEVEL SECURITY;',
        ),
      );
      expect(
        liquidacion,
        contains('USING (public.fn_user_can_read_tienda(id_tienda))'),
      );
      expect(
        liquidacion,
        contains(
          'REVOKE ALL ON public.fdi_dat_liquidacion_combustible FROM PUBLIC, anon;',
        ),
      );
      expect(
        liquidacion,
        contains(
          'GRANT SELECT ON public.fdi_dat_liquidacion_combustible TO authenticated, service_role;',
        ),
      );
      // No se abre escritura al cliente: solo hay policy de SELECT.
      expect(RegExp(r'FOR INSERT TO authenticated').hasMatch(liquidacion), isFalse);
      expect(RegExp(r'FOR UPDATE TO authenticated').hasMatch(liquidacion), isFalse);
      expect(RegExp(r'FOR DELETE TO authenticated').hasMatch(liquidacion), isFalse);
    });

    test('las firmas son las del plan (helper 6, preview 6, RPC 11)', () {
      expect(
        firmaDe(liquidacion, '_fdi_combustible_ventas_elegibles'),
        'p_id_tienda bigint, p_id_producto bigint, p_isotanque text, '
        'p_desde date, p_hasta date, '
        "p_modo text DEFAULT 'creacion'",
      );
      expect(
        firmaDe(liquidacion, 'fn_fdi_liquidacion_combustible_preview'),
        'p_id_tienda bigint, p_id_producto bigint, p_isotanque text, '
        'p_desde date, p_hasta date, '
        "p_modo text DEFAULT 'creacion'",
      );
      expect(
        firmaDe(liquidacion, 'fn_fdi_crear_liquidacion_combustible'),
        'p_id_tienda bigint, p_id_producto bigint, p_isotanque text, '
        'p_desde date, p_hasta date, '
        "p_modo text DEFAULT 'creacion', "
        'p_id_cuenta_destino bigint DEFAULT NULL, '
        "p_detalle jsonb DEFAULT '[]'::jsonb, "
        'p_observacion text DEFAULT NULL, '
        'p_idempotency_key uuid DEFAULT NULL, '
        'p_repartir_igual boolean DEFAULT false',
      );
    });

    test('replica el cálculo de la global: venta por pagos, costo por líneas del producto', () {
      final helper = cuerpoDe(liquidacion, '_fdi_combustible_ventas_elegibles');
      // Base compartida: elegibilidad y FIFO, no una consulta propia.
      expect(helper, contains('_fdi_ops_elegibles'));
      expect(helper, contains('fn_combustible_asignacion_fifo'));
      // Venta: mismo equivalente CUP que fn_fdi_crear_liquidacion.
      expect(helper, contains('COALESCE(pv.monto_cup_equivalente, pv.monto)'));
      // Costo: cascada app_dat_precio_costo → precio_promedio → base → 0.
      expect(helper, contains('app_dat_precio_costo'));
      expect(helper, contains('pc.precio_costo_usd'));
      expect(helper, contains('pp.precio_promedio'));
      expect(helper, contains('pb.es_base = true'));
      expect(helper, contains('tasa_cambio_extraoficial'));
      // Solo las líneas de ese producto, y nunca la tasa en cero.
      expect(helper, contains('ep.id_producto = p_id_producto'));
      expect(helper, contains('LEFT JOIN LATERAL'));
      // El pago es por orden: la mixta se detecta aquí.
      expect(helper, contains('ep2.id_producto <> p_id_producto'));
      expect(helper, contains('es_mixta'));

      // La RPC y el preview usan el MISMO helper: no puede haber dos cifras.
      expect(
        cuerpoDe(liquidacion, 'fn_fdi_crear_liquidacion_combustible'),
        contains('_fdi_combustible_ventas_elegibles'),
      );
      expect(
        cuerpoDe(liquidacion, 'fn_fdi_liquidacion_combustible_preview'),
        contains('_fdi_combustible_ventas_elegibles'),
      );
    });

    test('el preview es STABLE, no escribe y devuelve los avisos del plan', () {
      final cuerpo = cuerpoDe(
        liquidacion,
        'fn_fdi_liquidacion_combustible_preview',
      );
      expect(cuerpo, contains('STABLE'));
      final limpio = sentencias(cuerpo);
      expect(limpio, isNot(contains('INSERT INTO')));
      expect(limpio, isNot(contains('UPDATE public.')));
      expect(limpio, isNot(contains('DELETE FROM')));
      for (final campo in [
        'ordenes',
        'venta_total',
        'costo_total',
        'ganancia',
        'ordenes_ya_liquidadas',
        'ventas_mixtas',
        'sin_asignar',
        'puede_liquidar',
      ]) {
        expect(cuerpo, contains("'$campo'"), reason: 'falta $campo en el preview');
      }
      // Sin acceso a la tienda no hay preview.
      expect(cuerpo, contains('42501'));
      expect(cuerpo, contains('fn_user_can_read_tienda'));
    });

    test('no-solape por la tabla existente y congelado de la asignación (D6)', () {
      final cuerpo = cuerpoDe(
        liquidacion,
        'fn_fdi_crear_liquidacion_combustible',
      );
      // Las órdenes entran en liquidacion_orden: la global las ignora sola.
      expect(cuerpo, contains('INSERT INTO public.fdi_dat_liquidacion_orden'));
      // Congelado: inserta si no existe, actualiza solo si no estaba liquidada.
      expect(cuerpo, contains('INSERT INTO public.fdi_dat_combustible_venta'));
      expect(
        cuerpo,
        contains(
          'ON CONFLICT (id_operacion_venta, id_producto, isotanque) DO UPDATE',
        ),
      );
      expect(
        cuerpo,
        contains('WHERE public.fdi_dat_combustible_venta.id_liquidacion IS NULL'),
      );
      expect(cuerpo, contains('CONGELADO_INCOMPLETO'));
      expect(cuerpo, contains("'ventas_congeladas'"));
      // La orden se atribuye entera → la mixta se rechaza.
      expect(cuerpo, contains('VENTA_MIXTA'));
      expect(cuerpo, contains('NO_HAY_ORDENES'));
      expect(cuerpo, contains('ya se liquidaron'));
      // Idempotencia por clave.
      expect(cuerpo, contains('IDEMPOTENCY_KEY_REQUERIDA'));
      expect(cuerpo, contains("'duplicada'"));
      expect(cuerpo, contains('pg_advisory_xact_lock'));
    });

    test('permisos: gerente/superadmin para liquidar, dueño para retirar (SOLO_DUENO)', () {
      final cuerpo = cuerpoDe(
        liquidacion,
        'fn_fdi_crear_liquidacion_combustible',
      );
      expect(cuerpo, contains('SECURITY DEFINER'));
      expect(cuerpo, contains('SET search_path = public'));
      expect(cuerpo, contains('fn_user_is_gerente_or_superadmin'));
      expect(cuerpo, contains('fn_user_is_dueno'));
      expect(cuerpo, contains('SOLO_DUENO'));
      expect(cuerpo, contains('42501'));
      // El dueño se exige ANTES de escribir la liquidación.
      expect(
        cuerpo.indexOf('SOLO_DUENO'),
        lessThan(cuerpo.indexOf('INSERT INTO public.fdi_dat_liquidacion (')),
      );
      // El dueño se exige por la retirada, no por liquidar.
      expect(cuerpo, contains('v_retirada_total > 0'));
      expect(
        RegExp(r'REVOKE ALL ON FUNCTION public\.fn_fdi_').allMatches(liquidacion).length,
        2,
      );
      expect(liquidacion, contains('FROM PUBLIC, anon, authenticated;'));
      expect(liquidacion, contains('TO authenticated, service_role;'));
    });

    test('05 no toca la global, la compra ni las acciones de la fase 6', () {
      final limpio = sentencias(liquidacion);
      expect(limpio, isNot(contains('FUNCTION public.fn_fdi_crear_liquidacion(')));
      expect(limpio, isNot(contains('FUNCTION public._fdi_ops_elegibles')));
      expect(limpio, isNot(contains('fn_fdi_compra_')));
      expect(limpio, isNot(contains('fn_combustible_recibir_mas')));
      expect(limpio, isNot(contains('fn_combustible_registrar_merma')));
      expect(limpio, isNot(contains('fn_combustible_asignar_inicial')));
      expect(limpio, isNot(contains('DELETE FROM public.')));
      expect(limpio, isNot(contains('TRUNCATE')));
      expect(limpio, isNot(contains('DROP TABLE')));
      expect(limpio, isNot(contains('ALTER TABLE public.fdi_dat_liquidacion ')));
      // La liquidación se apoya en el motor existente, no lo reescribe.
      expect(limpio, contains('_fdi_aplicar_movimiento'));
      expect(limpio, contains('fdi_dat_liquidacion_detalle'));
    });

    test('verify.sql cubre la fase 7', () {
      for (final comprobacion in [
        "'tabla fdi_dat_liquidacion_combustible'",
        "'columnas del satélite (5)'",
        "'RLS activo en fdi_dat_liquidacion_combustible'",
        "'policy SELECT del satélite por fn_user_can_read_tienda'",
        "'PK del satélite es id_liquidacion'",
        "'FK satélite → liquidación ON DELETE CASCADE'",
        "'el preview es STABLE'",
        "'el preview no escribe'",
        "'firma fn_fdi_crear_liquidacion_combustible (11 parámetros)'",
        "'inserta en fdi_dat_liquidacion_orden (no-solape)'",
        "'congela fdi_dat_combustible_venta con id_liquidacion'",
        "'la liquidación por tanque es idempotente (replay duplicada)'",
      ]) {
        expect(verify, contains(comprobacion));
      }
      // La global sigue con 11 parámetros.
      expect(
        verify,
        contains("'fn_fdi_crear_liquidacion sigue con 11 parámetros'"),
      );
    });
  });

  group('verify.sql', () {
    test('es solo lectura', () {
      final limpio = sentencias(verify).toUpperCase();
      for (final verbo in [
        'INSERT ',
        'UPDATE ',
        'DELETE ',
        'TRUNCATE ',
        'CREATE ',
        'DROP ',
        'ALTER ',
        'GRANT ',
        'REVOKE ',
        'COPY ',
      ]) {
        expect(limpio, isNot(contains(verbo)), reason: 'verify.sql no debe $verbo');
      }
      expect(verify, isNot(contains('BEGIN;')));
      expect(verify, isNot(contains('COMMIT;')));
    });

    test('cubre lo que pide la fase 2', () {
      for (final comprobacion in [
        "'columna fdi_dat_compra_linea.isotanque'",
        "'tabla fdi_dat_combustible_movimiento'",
        "'tabla fdi_dat_combustible_venta'",
        "'RLS activo en fdi_dat_combustible_movimiento'",
        "'4 policies en fdi_dat_combustible_movimiento'",
        "'UNIQUE idempotency_key en el ledger'",
        "'UNIQUE (id_operacion_venta, id_producto, isotanque)'",
        "'motivo de extracción «Merma»'",
      ]) {
        expect(verify, contains(comprobacion));
      }
      // normalizar + resumen + asignacion_fifo + detalle + las 3 acciones (fase 6).
      expect(
        RegExp(r"to_regprocedure\('public\.fn_combustible_").allMatches(verify).length,
        7,
      );
      // Una fila (check, ok) por comprobación: la primera lleva el alias y las
      // demás heredan del UNION.
      expect(verify, contains('AS "check"'));
      expect(
        RegExp(r'^UNION ALL', multiLine: true).allMatches(verify).length,
        greaterThan(30),
      );
    });
  });

  group('rollbacks', () {
    test('01 deshace solo lo creado aquí y no se lleva el stock real', () {
      expect(rbEsquema, contains('DROP TABLE IF EXISTS public.fdi_dat_combustible_venta'));
      expect(
        rbEsquema,
        contains('DROP TABLE IF EXISTS public.fdi_dat_combustible_movimiento'),
      );
      expect(
        rbEsquema,
        contains('DROP FUNCTION IF EXISTS public.fn_combustible_normalizar(text)'),
      );
      expect(rbEsquema, contains('DROP COLUMN IF EXISTS isotanque'));
      expect(rbEsquema, isNot(contains('DELETE FROM public.app_dat_inventario')));
      expect(rbEsquema, isNot(contains('UPDATE public.app_dat_inventario')));
      // El motivo solo se borra si no lo usa ninguna extracción.
      expect(rbEsquema, contains('app_dat_operacion_extraccion'));
      expect(rbEsquema, contains('NOT EXISTS ('));
    });

    test('02 elimina solo las tres funciones de lectura', () {
      expect(
        rbFunciones,
        contains('DROP FUNCTION IF EXISTS public.fn_combustible_detalle'),
      );
      expect(
        rbFunciones,
        contains('DROP FUNCTION IF EXISTS public.fn_combustible_resumen'),
      );
      expect(
        rbFunciones,
        contains(
          'DROP FUNCTION IF EXISTS public.fn_combustible_asignacion_fifo',
        ),
      );
      expect(rbFunciones, isNot(contains('DROP TABLE')));
    });

    test('03 restaura las RPC sin el contrato de isotanque', () {
      for (final nombre in [
        'fn_fdi_compra_crear',
        'fn_fdi_compra_editar',
        'fn_fdi_compra_detalle',
        'fn_fdi_compra_recepcion_pendiente',
        'fn_fdi_compra_vincular_recepcion',
      ]) {
        expect(rbCompra, contains('FUNCTION public.$nombre('));
      }
      expect(
        RegExp(r"RAISE EXCEPTION 'ISOTANQUE_REQUERIDO").allMatches(rbCompra).length,
        0,
      );
      expect(rbCompra, isNot(contains("'isotanque',l.isotanque")));
      expect(rbCompra, contains('valor_recibido'));
      expect(rbCompra, isNot(contains('DROP TABLE')));
    });

    test('04 elimina solo las acciones del isotanque y su índice', () {
      for (final firma in [
        'fn_combustible_recibir_mas(bigint,bigint,text,numeric,numeric,bigint,text,uuid)',
        'fn_combustible_registrar_merma(bigint,bigint,text,numeric,text,bigint,text,uuid)',
        'fn_combustible_asignar_inicial(bigint,bigint,text,numeric,text)',
      ]) {
        expect(rbAcciones, contains('DROP FUNCTION IF EXISTS public.$firma'));
      }
      expect(
        rbAcciones,
        contains('DROP INDEX IF EXISTS public.uq_combustible_mov_inicial'),
      );
      // No se lleva por delante el esquema de la fase 2 ni las filas ya escritas.
      expect(rbAcciones, isNot(contains('DROP TABLE')));
      expect(rbAcciones, isNot(contains('DELETE FROM')));
      expect(rbAcciones, isNot(contains('app_nom_motivo_extraccion')));
      expect(rbAcciones, isNot(contains('DROP COLUMN')));
    });

    test('05 elimina solo la fase 7 y conserva liquidadas y congeladas', () {
      for (final firma in [
        'fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)',
        'fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)',
        '_fdi_combustible_ventas_elegibles(bigint,bigint,text,date,date,text)',
      ]) {
        expect(rbLiquidacion, contains('DROP FUNCTION IF EXISTS public.$firma'));
      }
      expect(
        rbLiquidacion,
        contains('DROP TABLE IF EXISTS public.fdi_dat_liquidacion_combustible'),
      );
      // No se lleva por delante el motor FDI ni el sub-libro.
      expect(
        rbLiquidacion,
        isNot(contains('DROP TABLE IF EXISTS public.fdi_dat_combustible_venta')),
      );
      expect(
        rbLiquidacion,
        isNot(contains('FUNCTION public.fn_fdi_crear_liquidacion(')),
      );
      expect(rbLiquidacion, isNot(contains('DELETE FROM')));
      expect(rbLiquidacion, contains('NO borra datos de liquidación'));
    });
  });
}