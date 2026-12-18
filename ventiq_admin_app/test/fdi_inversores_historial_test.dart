import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/widgets/fdi_inversores_section.dart';

void main() {
  test('historial: pendientes primero, luego de más viejo a más nuevo', () {
    final filas = [
      {
        'id': 3,
        'fecha_desde': '2026-03-01',
        'pagado_at': '2026-03-10',
      },
      {
        'id': 1,
        'fecha_desde': '2026-01-01',
        'pagado_at': null,
      },
      {
        'id': 4,
        'fecha_desde': '2026-02-01',
        'pagado_at': '2026-02-15',
      },
      {
        'id': 2,
        'fecha_desde': '2026-02-01',
        'pagado_at': null,
      },
    ];

    final orden = ordenarHistorialInversores(filas)
        .map((r) => (r['id'] as num).toInt())
        .toList();

    expect(orden, [1, 2, 4, 3]);
  });
}
