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

  test('una venta producto-v1 con 998 tambien es CxC', () {
    expect(
      CxcSolicitudService.ordenTieneCxc(
        versionMonetaria: 'producto-v1',
        methods: [PaymentMethod.pagoPendiente()],
      ),
      isTrue,
    );
  });

  test('el detalle dice que la CxC espera confirmacion de administracion', () {
    expect(
      CxcSolicitudService.textoEstado('pendiente'),
      'Esperando confirmación de administración',
    );
    expect(
      CxcSolicitudService.mensajeDetalle(esCxc: true),
      'Esta venta es una cuenta por cobrar y todavía no tiene solicitud de aprobación.',
    );
    expect(
      CxcSolicitudService.mensajeDetalle(
        esCxc: true,
        solicitud: {'estado': 'pendiente'},
      ),
      'Esta venta es una cuenta por cobrar y está esperando confirmación de administración.',
    );
    expect(
      CxcSolicitudService.mensajeDetalle(
        esCxc: true,
        solicitud: {'estado': 'aprobada'},
      ),
      'Cuenta por cobrar aprobada.',
    );
  });

  test('el padron CxC solo reconoce al cliente que esta en cache', () {
    final clientes = [
      {'id': 1, 'nombre_completo': 'yoelvis', 'bloqueado_cxc': false},
      {'id': 2, 'nombre_completo': 'bloqueado', 'bloqueado_cxc': true},
    ];
    expect(CxcSolicitudService.clienteEnCache(clientes, 1)?['nombre_completo'],
        'yoelvis');
    expect(CxcSolicitudService.clienteEnCache(clientes, 9), isNull);
    expect(
      CxcSolicitudService.clienteEnCache(clientes, 2)?['bloqueado_cxc'],
      isTrue,
    );
  });
}
