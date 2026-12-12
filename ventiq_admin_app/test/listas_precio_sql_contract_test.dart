import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato sobre los scripts SQL de listas de precios por TPV.
///
/// Estas pruebas solo inspeccionan el texto de los archivos: no sustituyen la
/// ejecución en PostgreSQL. La validación de ejecución vive en
/// `sql_updates/listas_precio_tpv/06_verificar_listas_precio.sql` (arnés con
/// ROLLBACK) y se corre en newa.
void main() {
  final raiz = Directory('../sql_updates/listas_precio_tpv');
  final dir = raiz.existsSync() ? raiz : Directory('sql_updates/listas_precio_tpv');

  String leer(String nombre) {
    final archivo = File('${dir.path}/$nombre');
    // No se puede usar expect() fuera de un test(): se lanza y el test falla
    // con un mensaje claro.
    if (!archivo.existsSync()) {
      throw StateError('falta ${archivo.path} (¿se movió la carpeta?)');
    }
    return archivo.readAsStringSync();
  }

  final tablas = leer('01_tablas_listas_precio.sql');
  final helpers = leer('02_helpers_listas_precio.sql');
  final gestion = leer('03_rpc_gestion_listas.sql');
  final lectura = leer('04_rpc_lectura_tpv.sql');
  final f0 = leer('08_f0_neutralizar_modulo_viejo.sql');
  final respaldo = leer('07_backup_app_dat_precio_tpv_main.sql');

  test('crea las cuatro tablas del plan con RLS forzada', () {
    for (final tabla in const [
      'app_dat_lista_precio',
      'app_dat_lista_precio_producto',
      'app_dat_lista_precio_tpv',
      'app_dat_lista_precio_evento',
    ]) {
      expect(tablas, contains('create table if not exists public.$tabla'));
    }
    // RLS habilitada Y forzada en las cuatro (regla del repo).
    expect(RegExp(r'enable row level security').allMatches(tablas).length, 4);
    expect(RegExp(r'force\s+row level security').allMatches(tablas).length, 4);
  });

  test('una sola lista por TPV y borrado lógico de la cabecera', () {
    // PK en id_tpv: garantiza D1.
    expect(tablas, contains('id_tpv      bigint primary key'));
    // La cabecera se borra lógicamente, no con DELETE.
    expect(tablas, contains('deleted_at  timestamptz'));
    expect(tablas, contains('app_dat_lista_precio_tienda_nombre_uq'));
  });

  test('el precio del producto en la lista no guarda CUP (D2)', () {
    final bloque = tablas.substring(
      tablas.indexOf('create table if not exists public.app_dat_lista_precio_producto'),
      tablas.indexOf('app_dat_lista_precio_producto_usd_chk'),
    );
    expect(bloque, contains('precio_venta_usd'));
    expect(bloque.toLowerCase(), isNot(contains('cup')));
  });

  test('el historial no admite escritura del cliente', () {
    final policies = tablas.substring(tablas.indexOf('7.4'));
    expect(policies, contains('app_dat_lista_precio_evento_select'));
    expect(policies, isNot(contains('app_dat_lista_precio_evento_insert')));
    expect(policies, isNot(contains('app_dat_lista_precio_evento_delete')));
  });

  test('redondeo: NO_REDONDEAR cae al entero más cercano (D20)', () {
    expect(helpers, contains("when 'REDONDEAR_POR_DEFECTO'"));
    expect(helpers, contains("when 'REDONDEAR_POR_EXCESO'"));
    expect(helpers, contains("when 'REDONDEAR_A_MULT_5_POR_DEFECTO'"));
    expect(helpers, contains("when 'REDONDEAR_A_MULT_5_POR_EXCESO'"));
    // El caso por defecto (NO_REDONDEAR y desconocidos) redondea a entero.
    expect(helpers, contains('else round(p_valor, 0)'));
    // El trigger del precio general no se toca en ningún script.
    expect(helpers, isNot(contains('trg_round_precio_venta_cup()')));
  });

  test('la version de la carga cambia con lista, asignación, tasa y método', () {
    expect(helpers, contains('fn_lista_precio_version'));
    final version = helpers.substring(
      helpers.indexOf('fn_lista_precio_version'),
      helpers.indexOf('fn_lista_precio_evento'),
    );
    expect(version, contains('fn_lista_precio_tasa'));
    expect(version, contains('fn_lista_precio_metodo'));
    expect(version, contains('md5('));
  });

  test('idempotencia: comprueba tipo y usuario, y devuelve el replay', () {
    expect(helpers, contains('pg_advisory_xact_lock'));
    expect(helpers, contains('client_uuid reutilizado con otro tipo'));
    expect(helpers, contains('client_uuid reutilizado por otro usuario'));
    expect(helpers, contains("jsonb_build_object('idempotent', true)"));
    // Índice único parcial solo para los tipos de listas de precios.
    expect(tablas, contains('app_dat_operacion_offline_idempotencia_lista_precio_uq'));
  });

  test('las RPC de escritura son DEFINER, con search_path y guarda 42501', () {
    for (final rpc in const [
      'fn_lista_precio_guardar',
      'fn_lista_precio_items_guardar',
      'fn_lista_precio_agregar_categoria',
      'fn_lista_precio_ajuste_porcentaje',
      'fn_lista_precio_asignar_tpv',
      'fn_lista_precio_eliminar',
    ]) {
      expect(gestion, contains('$rpc('), reason: 'falta $rpc');
    }
    expect(
      RegExp(r'security definer').allMatches(gestion).length,
      greaterThanOrEqualTo(6),
    );
    expect(
      RegExp(r"search_path to 'pg_catalog'").allMatches(gestion).length,
      greaterThanOrEqualTo(6),
    );
    expect(gestion, contains('fn_lista_precio_exigir_escritura'));
    expect(gestion, contains("using errcode = '22023'"));
  });

  test('items_guardar valida el lote antes de mutar y usa un id_lote', () {
    final cuerpo = gestion.substring(
      gestion.indexOf('fn_lista_precio_items_guardar'),
      gestion.indexOf('fn_lista_precio_agregar_categoria'),
    );
    expect(cuerpo, contains('Pasada 1'));
    expect(cuerpo, contains('Pasada 2'));
    expect(cuerpo, contains('gen_random_uuid()'));
    expect(cuerpo, contains("'quitar_producto'"));
    expect(cuerpo, contains("'cambiar_precio'"));
    expect(cuerpo, contains("p_origen = 'importar'"));
  });

  test('resolver: lista solo para la base sin precio propio (D3b) y cup null sin tasa (D15)', () {
    expect(lectura, contains('fn_resolver_precio_tpv'));
    expect(lectura, contains('coalesce(pv.id_variante, 0) <> 0'));
    expect(lectura, contains("'lista' else 'general'"));
    expect(lectura, contains('when f.usd is null or v_tasa is null then null'));
    // El resolvedor no reimplementa la regla en cada función de catálogo.
    expect(lectura, contains('app_v_precio_venta_base_vigente'));
  });

  test('la carga del TPV no entrega items si la lista está inactiva (D19)', () {
    final cuerpo = lectura.substring(
      lectura.indexOf('fn_lista_precio_tpv('),
      lectura.indexOf('fn_resolver_precio_tpv('),
    );
    expect(cuerpo, contains('coalesce(v_activa, false)'));
    expect(cuerpo, contains("v_items   jsonb := '[]'::jsonb"));
  });

  test('F0 neutraliza el módulo viejo conservando firma y defaults', () {
    expect(f0, contains('MODULO_RETIRADO'));
    expect(f0, contains("errcode = '0A000'"));
    expect(f0, contains('p_fecha_desde     date   default current_date'));
    expect(f0, contains('p_id_precio       bigint default null'));
    expect(f0, contains("search_path to 'pg_catalog, public'"));
    // No borra nada: el DROP pertenece a F8.
    expect(f0, isNot(contains('drop table')));
  });

  test('el respaldo conserva las cuatro filas de main', () {
    for (final id in const [4, 5, 6, 7]) {
      expect(RegExp(r'\(\s*' + '$id,').hasMatch(respaldo), isTrue,
          reason: 'falta la fila $id en el respaldo');
    }
    expect(respaldo, contains('overriding system value'));
  });
}
