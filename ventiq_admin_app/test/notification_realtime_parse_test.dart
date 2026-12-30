import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/models/notification_model.dart';

void main() {
  test('el payload de realtime de una CxC se puede leer', () {
    final notification = NotificationModel.fromJson({
      'id': 10,
      'user_id': '78e9c146-bf58-4e50-829b-9e2706812a81',
      'tipo': 'venta',
      'titulo': 'Solicitud de cuenta por cobrar',
      'mensaje': 'Hay una solicitud de CxC de yoelvis por 10625.00.',
      'data': <dynamic, dynamic>{
        'id_tienda': 44,
        'id_operacion': 447,
        'id_solicitud': 1,
      },
      'prioridad': 'alta',
      'leida': false,
      'archivada': false,
      'accion': '/cuentas-por-cobrar',
      'created_at': '2026-12-29T18:51:38.26647+00:00',
      'updated_at': '2026-12-29T18:51:38.26647+00:00',
    });
    expect(notification.id, 10);
    expect(notification.data?['id_operacion'], 447);
    expect(notification.accion, '/cuentas-por-cobrar');
  });
}
