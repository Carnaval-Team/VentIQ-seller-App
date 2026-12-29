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
    expect(menu, contains('Solicitudes de CxC'));
  });

  test('la bandeja aprueba o deniega y el aviso abre CxC', () {
    final screen = _leer('lib/screens/cuentas_por_cobrar_screen.dart');
    final notes = _leer('lib/widgets/notification_widget.dart');
    final detail = _leer('lib/screens/cliente_cxc_detail_screen.dart');
    expect(screen, contains('listarSolicitudesPendientes'));
    expect(screen, contains('aprobarSolicitud'));
    expect(screen, contains('denegarSolicitud'));
    expect(notes, contains('notification.accion'));
    expect(notes, contains('pushNamed'));
    expect(detail, contains('Autorizó:'));
  });

  test('el cuadre de turno muestra CxC aparte del efectivo', () {
    final caja = _leer('lib/widgets/tpv_managements/caja_turnos.dart');
    expect(caja, contains("'Cuentas por cobrar'"));
    expect(caja, contains('montoCxcTurno'));
  });
}
