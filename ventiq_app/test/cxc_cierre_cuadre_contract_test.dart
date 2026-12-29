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
    expect(ventas, contains("e.key.startsWith('Cuenta por cobrar')"));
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
  });

  test('offline guarda nombre y hash de la llave CxC', () {
    final checkout = _leer('lib/screens/checkout_screen.dart');
    expect(checkout, contains("'cxc_autorizado_por_nombre'"));
    expect(checkout, contains("'cxc_llave_hash'"));
    expect(checkout, contains('pedirAutorizacionCxcOffline'));
    expect(checkout, contains('CxcSolicitudEsperaScreen'));
    final sync = _leer('lib/services/auto_sync_service.dart');
    expect(sync, contains('SyncModule.cxcTpv'));
    expect(sync, contains('registrarOffline'));
    expect(sync, contains('cxc_llave_hash'));
  });
}
