import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_app/models/payment_method.dart';
import 'package:ventiq_app/services/cxc_solicitud_service.dart';

void main() {
  test('el hash de la llave es SHA-256 hex estable', () {
    expect(
      CxcSolicitudService.hashLlave('  clave  '),
      CxcSolicitudService.hashLlave('clave'),
    );
    expect(CxcSolicitudService.hashLlave('clave').length, 64);
  });

  test('el medio 998 solo se ofrece si el TPV puede crear solicitudes', () {
    final base = [
      PaymentMethod(
        id: 1,
        denominacion: 'Efectivo',
        esDigital: false,
        esEfectivo: true,
        esActivo: true,
      ),
    ];
    expect(
      CxcSolicitudService.conMedioCxc(base, puedeCrear: false)
          .any((m) => m.esPagoPendiente),
      isFalse,
    );
    expect(
      CxcSolicitudService.conMedioCxc(base, puedeCrear: true)
          .any((m) => m.esPagoPendiente),
      isTrue,
    );
  });
}
