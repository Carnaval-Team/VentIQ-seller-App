import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _leer(String ruta) =>
    File(ruta).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  test('el cierre muestra CxC y no la suma al efectivo', () {
    final cierre = _leer('lib/screens/cierre_screen.dart');
    expect(cierre, contains('double cxcBase = 0.0'));
    expect(cierre, contains('PriceUtils.paymentIsPending(pago)'));
    expect(cierre, contains("'Cuentas por cobrar:'"));
    expect(cierre, contains('_totalCxc = totals.cxcBase'));
    expect(cierre, contains("'total_cxc': _totalCxc"));
  });

  test('ventas totales muestra el monto CxC aparte', () {
    final ventas = _leer('lib/screens/venta_total_screen.dart');
    expect(ventas, contains("'Cuentas por cobrar'"));
    expect(ventas, contains('_cxcPorDivisa'));
    expect(ventas, contains('_showCxcOrders'));
    expect(ventas, contains('ordenEsCxcLocal'));
    expect(ventas, contains('PaymentFilter.cxc'));
  });

  test('el cuadre offline no mete 998 en efectivo', () {
    final prefs = _leer('lib/services/user_preferences_service.dart');
    expect(prefs, contains('cobro.pendiente || cobro.medio == 998'));
    expect(prefs, contains('PriceUtils.paymentIsPending(payment)'));
    expect(prefs, contains("'total_cxc': totalCxc"));
    expect(prefs, isNot(contains("'total_cxc': ventas - totalEfectivo")));
  });

  test('el detalle de orden muestra solicitud y autorizador', () {
    final orders = _leer('lib/screens/orders_screen.dart');
    expect(orders, contains('CxcSolicitudService.porOperacion'));
    expect(orders, contains("'Autorizó'"));
    expect(orders, contains('CxcSolicitudEsperaScreen'));
    expect(
      orders,
      contains('CxcSolicitudService.mensajeDetalle'),
    );
    expect(orders, contains("'CxC pendiente'"));
  });

  test('offline guarda nombre y hash de la llave CxC', () {
    final checkout = _leer('lib/screens/checkout_screen.dart');
    expect(checkout, contains("'cxc_autorizado_por_nombre'"));
    expect(checkout, contains("'cxc_llave_hash'"));
    expect(checkout, contains('pedirAutorizacionCxcOffline'));
    expect(checkout, contains('crearYEsperarSolicitudCxc'));
    final preorder = _leer('lib/screens/preorder_screen.dart');
    final styled = _leer('lib/screens/preorder_screen_styled.dart');
    expect(preorder, contains('crearYEsperarSolicitudCxc'));
    expect(styled, contains('crearYEsperarSolicitudCxc'));
    final sync = _leer('lib/services/auto_sync_service.dart');
    expect(sync, contains('SyncModule.cxcTpv'));
    expect(sync, contains('registrarOffline'));
    expect(sync, contains('cxc_llave_hash'));
    expect(sync, isNot(contains("if (version == 'producto-v1') return false;")));
  });

  test('producto-v1 ya no queda fuera de la solicitud CxC', () {
    final checkout = _leer('lib/screens/checkout_screen.dart');
    final preorder = _leer('lib/screens/preorder_screen.dart');
    final styled = _leer('lib/screens/preorder_screen_styled.dart');
    final service = _leer('lib/services/cxc_solicitud_service.dart');
    final order = _leer('lib/services/order_service.dart');
    expect(checkout, isNot(contains('tienePagoPendiente = !_esV1')));
    expect(preorder, isNot(contains("versionMonetaria != 'producto-v1'")));
    expect(styled, isNot(contains("versionMonetaria != 'producto-v1'")));
    expect(service, isNot(contains("versionMonetaria == 'producto-v1') return false")));
    expect(order, contains("tipoCobro: 'pendiente'"));
    expect(order, contains('ContratoVentaOperacion.sincronizarMedios'));
    expect(checkout, contains('ContratoVentaOperacion.sincronizarMedios'));
  });

  test('al confirmar la CxC la orden pasa a completada', () {
    final sql = _leer('../sql_updates/cxc_solicitud_completar_al_aprobar.sql');
    final orders = _leer('lib/screens/orders_screen.dart');
    final espera = _leer('lib/screens/cxc_solicitud_espera_screen.dart');
    final cierre = _leer('lib/screens/cierre_screen.dart');
    final order = _leer('lib/services/order_service.dart');
    expect(sql, contains('fn_cxc_completar_operacion_aprobada'));
    expect(sql, contains('fn_registrar_cambio_estado_operacion_mejorado'));
    expect(sql, contains('es_pagada = false'));
    expect(sql, contains("s.estado = 'aprobada'"));
    expect(order, contains('completarOrdenCxcAprobada'));
    expect(order, contains('ordenEsCxcLocal'));
    expect(espera, contains('completarOrdenCxcAprobada'));
    expect(orders, contains('completarOrdenCxcAprobada'));
    expect(cierre, contains('_completarCxcAprobadasDelTurno'));
  });

  test('una CxC aprobada no deja editar productos ni descontar', () {
    final orders = _leer('lib/screens/orders_screen.dart');
    expect(orders, contains('_ordenBloqueaCambiosCxc'));
    expect(orders, contains('!_ordenBloqueaCambiosCxc(order)'));
    expect(orders, contains('!esPagoPendiente'));
    expect(
      orders,
      contains('Esta cuenta por cobrar ya está aprobada. El cobro se registra en administración.'),
    );
    expect(
      orders,
      contains('Una cuenta por cobrar no se edita ni se descuenta desde el TPV.'),
    );
  });

  test('la CxC solo se hace a un cliente del padron sincronizado', () {
    final service = _leer('lib/services/cxc_solicitud_service.dart');
    final espera = _leer('lib/screens/cxc_solicitud_espera_screen.dart');
    final checkout = _leer('lib/screens/checkout_screen.dart');
    final preorder = _leer('lib/screens/preorder_screen.dart');
    final styled = _leer('lib/screens/preorder_screen_styled.dart');
    final orders = _leer('lib/screens/orders_screen.dart');
    final sync = _leer('lib/services/auto_sync_service.dart');
    final sql = _leer('../sql_updates/cxc_clientes_tpv.sql');
    expect(sql, contains('fn_cxc_listar_clientes_tpv'));
    expect(sql, contains('fn_cxc_usuario_tpv_tienda'));
    expect(service, contains('syncClientes'));
    expect(service, contains('cxc_clientes_tienda'));
    expect(service, contains('fn_cxc_listar_clientes_tpv'));
    expect(espera, contains('exigirClienteCxc'));
    expect(espera, contains('Crear cliente CxC'));
    expect(espera, isNot(contains('pedirNombreClienteCxc')));
    expect(checkout, contains('exigirClienteCxc'));
    expect(checkout, contains("'id_cliente_cxc'"));
    expect(preorder, contains('exigirClienteCxc'));
    expect(preorder, contains("'id_cliente_cxc'"));
    expect(styled, contains('exigirClienteCxc'));
    expect(styled, contains("'id_cliente_cxc'"));
    expect(orders, contains('exigirClienteCxc'));
    expect(sync, isNot(contains('asegurarCliente')));
    expect(sync, contains('fuera del padrón'));
  });
}
