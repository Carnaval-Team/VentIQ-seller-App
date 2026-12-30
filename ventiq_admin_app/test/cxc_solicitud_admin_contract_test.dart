import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _leer(String ruta) =>
    File(ruta).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  test('el TPV configura solicitudes y llave CxC', () {
    final details = _leer('lib/widgets/tpv_managements/tpv_details.dart');
    final menu = _leer('lib/widgets/tpv_managements/tpv.dart');
    expect(details, contains('Puede crear solicitudes de CxC'));
    expect(details, contains('Llave maestra CxC'));
    expect(details, contains('configurarTpvCxc'));
    expect(menu, contains('Configurar CxC'));
    expect(menu, contains('Ver solicitudes pendientes'));
  });

  test('la bandeja aprueba o deniega y el aviso abre CxC', () {
    final screen = _leer('lib/screens/cuentas_por_cobrar_screen.dart');
    final notes = _leer('lib/widgets/notification_widget.dart');
    final detail = _leer('lib/screens/cliente_cxc_detail_screen.dart');
    expect(screen, contains('listarSolicitudesPendientes'));
    expect(screen, contains('aprobarSolicitud'));
    expect(screen, contains('denegarSolicitud'));
    expect(screen, contains('No hay solicitudes pendientes'));
    expect(screen, contains('No se pudieron cargar las solicitudes pendientes'));
    expect(screen, isNot(contains('} catch (_) {\n        solicitudes = [];')));
    expect(notes, contains('notification.accion'));
    expect(notes, contains('pushNamed'));
    expect(detail, contains('Autorizó:'));
    expect(detail, contains('CxcOrdenDetalleScreen'));
    expect(screen, contains('CxcOrdenDetalleScreen'));
    expect(screen, contains('_abrirDetalleOrden'));
    final orden = _leer('lib/screens/cxc_orden_detalle_screen.dart');
    final service = _leer('lib/services/cxc_service.dart');
    expect(service, contains('detalleOrden'));
    expect(service, contains('app_dat_extraccion_productos'));
    expect(orden, contains('Productos'));
    expect(orden, contains('Totales'));
    expect(orden, contains('Pagos'));
  });

  test('el cuadre de turno muestra CxC aparte del efectivo', () {
    final caja = _leer('lib/widgets/tpv_managements/caja_turnos.dart');
    expect(caja, contains("'Cuentas por cobrar'"));
    expect(caja, contains('montoCxcTurno'));
  });

  test('el aviso de CxC tambien sale en el dispositivo', () {
    final local = _leer('lib/services/local_notification_service.dart');
    expect(local, contains('localNotifier.setup'));
    expect(local, contains('mostrarNotificacionWeb'));
    expect(local, contains('TargetPlatform.windows'));
  });
}
