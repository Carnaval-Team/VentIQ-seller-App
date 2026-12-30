import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _leer(String ruta) =>
    File(ruta).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  test('la migración de solicitudes CxC crea tabla, RLS y RPCs', () {
    final sql = _leer('../sql_updates/cxc_solicitud_aprobacion.sql');
    expect(sql, contains('puede_crear_solicitud_cxc'));
    expect(sql, contains('llave_maestra_cxc'));
    expect(sql, contains('CREATE TABLE IF NOT EXISTS public.app_dat_cxc_solicitud'));
    expect(
      sql,
      contains('ALTER TABLE public.app_dat_cxc_solicitud ENABLE ROW LEVEL SECURITY'),
    );
    expect(sql, contains('CREATE POLICY app_dat_cxc_solicitud_select'));
    expect(sql, contains('fn_cxc_tpv_configurar'));
    expect(sql, contains('fn_cxc_solicitud_crear'));
    expect(sql, contains('fn_cxc_solicitud_aprobar'));
    expect(sql, contains('fn_cxc_solicitud_denegar'));
    expect(sql, contains('fn_cxc_solicitud_offline'));
    expect(sql, contains('fn_crear_notificacion'));
    expect(sql, contains('fn_registrar_cambio_estado_operacion_mejorado'));
    expect(sql, contains('extensions.digest'));
    expect(sql, contains('p_llave_hash'));
    expect(sql, contains('fn_cxc_solicitud_offline'));
    expect(sql, contains('fn_cxc_usuario_tpv_tienda'));
    expect(sql, contains('app_dat_vendedor'));
  });

  test('la cartera solo cuenta CxC aprobada o legado sin solicitud', () {
    final sql = _leer('../sql_updates/cxc_solicitud_aprobacion.sql');
    expect(sql, contains('fn_cxc_venta_en_cartera'));
    expect(sql, contains('fn_cxc_listar_clientes'));
    expect(sql, contains("s.estado IS DISTINCT FROM 'aprobada'"));
  });

  test('el vendedor del TPV puede crear y consultar la solicitud', () {
    final sql = _leer('../sql_updates/cxc_solicitud_aprobacion.sql');
    final parche = _leer('../sql_updates/cxc_solicitud_acceso_vendedor.sql');
    expect(sql, contains('fn_cxc_usuario_tpv_tienda'));
    expect(parche, contains('fn_cxc_usuario_tpv_tienda'));
    expect(parche, contains('fn_cxc_asegurar_cliente'));
    expect(parche, contains('fn_cxc_solicitud_crear'));
    expect(parche, contains('fn_cxc_usuario_tpv_tienda(p_id_tienda)'));
    expect(parche, contains('fn_cxc_usuario_tpv_tienda(v_tienda)'));
  });

  test('el aviso de CxC no ignora un fallo de notificacion', () {
    final sql = _leer('../sql_updates/cxc_solicitud_aprobacion.sql');
    final parche = _leer('../sql_updates/cxc_solicitud_notificacion.sql');
    expect(sql, contains('NO_SE_PUDO_NOTIFICAR_CXC'));
    expect(parche, contains('NO_SE_PUDO_NOTIFICAR_CXC'));
    expect(parche, contains('NO_HAY_DESTINATARIO_CXC'));
    expect(parche, isNot(contains('PERFORM public.fn_crear_notificacion')));
  });

  test('el monto CxC de producto-v1 sale de las lineas si importe_total es null', () {
    final sql = _leer('../sql_updates/cxc_solicitud_aprobacion.sql');
    final acceso = _leer('../sql_updates/cxc_solicitud_acceso_vendedor.sql');
    final parche = _leer('../sql_updates/cxc_solicitud_monto_v1.sql');
    expect(sql, contains('fn_cxc_importe_venta'));
    expect(sql, contains('importe_neto_cup_equivalente'));
    expect(acceso, contains('fn_cxc_importe_venta'));
    expect(parche, contains('fn_cxc_importe_venta'));
    expect(parche, contains('fn_cxc_solicitud_crear'));
    expect(parche, contains('fn_cxc_listar_clientes'));
    expect(parche, contains('fn_cxc_registrar_liquidacion'));
    expect(parche, isNot(contains('ov.importe_total INTO v_monto')));
  });

  test('al aprobar la CxC la operacion pasa a completada y sigue impaga', () {
    final sql = _leer('../sql_updates/cxc_solicitud_aprobacion.sql');
    final parche = _leer('../sql_updates/cxc_solicitud_completar_al_aprobar.sql');
    expect(sql, contains('fn_cxc_completar_operacion_aprobada'));
    expect(parche, contains('fn_cxc_completar_operacion_aprobada'));
    expect(parche, contains('2::smallint'));
    expect(parche, contains('es_pagada = false'));
    expect(parche, contains('fn_cxc_solicitud_aprobar'));
    expect(parche, contains('fn_cxc_solicitud_offline'));
  });
}
