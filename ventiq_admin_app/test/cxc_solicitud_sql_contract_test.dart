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
  });

  test('la cartera solo cuenta CxC aprobada o legado sin solicitud', () {
    final sql = _leer('../sql_updates/cxc_solicitud_aprobacion.sql');
    expect(sql, contains('fn_cxc_venta_en_cartera'));
    expect(sql, contains('fn_cxc_listar_clientes'));
    expect(sql, contains("s.estado IS DISTINCT FROM 'aprobada'"));
  });
}
