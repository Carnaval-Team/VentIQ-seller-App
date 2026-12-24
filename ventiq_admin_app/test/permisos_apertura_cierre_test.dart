// Guarda del diálogo «Detalles de Apertura / Cierre de Caja» de Inventario →
// Movimientos. Caso real: la tienda 242 (Damilka) es Dueña y Gerente; antes
// del 14-dic la guarda no incluía al Dueño y le mostraba «Acceso Denegado».
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/services/permissions_service.dart';

void main() {
  group('puedeVerDetallesAperturaCierre', () {
    test('Dueño, Gerente, Supervisor y Almacenero ven el detalle', () {
      for (final rol in [
        UserRole.dueno,
        UserRole.gerente,
        UserRole.supervisor,
        UserRole.almacenero,
      ]) {
        expect(
          PermissionsService.puedeVerDetallesAperturaCierre(rol),
          isTrue,
          reason: '$rol',
        );
      }
    });

    test('los demás roles no', () {
      for (final rol in [
        UserRole.auditor,
        UserRole.vendedor,
        UserRole.recursosHumanos,
        UserRole.none,
      ]) {
        expect(
          PermissionsService.puedeVerDetallesAperturaCierre(rol),
          isFalse,
          reason: '$rol',
        );
      }
    });

    test('el Dueño no depende del nombre en español del rol', () {
      expect(
        PermissionsService.puedeVerDetallesAperturaCierre(UserRole.dueno),
        isTrue,
      );
    });
  });
}
