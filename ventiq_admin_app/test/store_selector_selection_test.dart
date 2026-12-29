import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/services/store_selector_service.dart';

Store _tienda(int id, String nombre) => Store(
  id: id,
  denominacion: nombre,
  createdAt: DateTime.utc(2026, 1, 1),
);

void main() {
  final capiro = _tienda(235, 'Capiro');
  final chanas = _tienda(196, 'Los Chanas');
  final listaSinChanas = [
    capiro,
    _tienda(177, 'Carnaval Alimentos Surl RPT Escambray'),
    _tienda(174, 'El Descuento Central'),
  ];

  test('elige la tienda guardada aunque no sea la primera', () {
    final elegida = tiendaSeleccionada(
      tiendas: [...listaSinChanas, chanas],
      idGuardado: 196,
    );
    expect(elegida?.id, 196);
    expect(elegida?.denominacion, 'Los Chanas');
  });

  test('si la tienda guardada no está en la lista, no cae en Capiro', () {
    final elegida = tiendaSeleccionada(
      tiendas: listaSinChanas,
      idGuardado: 196,
    );
    expect(elegida?.id, 196);
    expect(elegida?.denominacion, isNot('Capiro'));
  });
}
