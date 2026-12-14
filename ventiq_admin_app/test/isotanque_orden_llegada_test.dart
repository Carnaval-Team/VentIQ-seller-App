import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/models/combustible.dart';

CombustibleIsotanque tanque(
  String nombre, {
  DateTime? llegada,
  int primerId = 0,
  double existencia = 0,
}) {
  return CombustibleIsotanque(
    isotanque: nombre,
    primeraRecepcion: llegada,
    primerId: primerId,
    existenciaTeorica: existencia,
  );
}

void main() {
  test('el más viejo queda primero aunque le quede menos existencia', () {
    final nuevo = tanque(
      'NUEVO',
      llegada: DateTime.utc(2026, 12, 10),
      existencia: 20000,
    );
    final viejo = tanque(
      'VIEJO',
      llegada: DateTime.utc(2026, 11, 1),
      existencia: 100,
    );
    final ordenados = [nuevo, viejo]..sort(compararIsotanquesPorLlegada);
    expect(ordenados.map((t) => t.isotanque), ['VIEJO', 'NUEVO']);
  });

  test('sin recepción va después de los que ya llegaron', () {
    final inicial = tanque('SOLO-INICIAL', primerId: 1);
    final recibido = tanque(
      'RECIBIDO',
      llegada: DateTime.utc(2026, 12, 1),
      primerId: 9,
    );
    final ordenados = [inicial, recibido]..sort(compararIsotanquesPorLlegada);
    expect(ordenados.map((t) => t.isotanque), ['RECIBIDO', 'SOLO-INICIAL']);
  });

  test('la misma llegada se desempata por el movimiento más antiguo', () {
    final mismoInstante = DateTime.utc(2026, 12, 1, 8);
    final segundo = tanque('B', llegada: mismoInstante, primerId: 20);
    final primero = tanque('A', llegada: mismoInstante, primerId: 4);
    final ordenados = [segundo, primero]..sort(compararIsotanquesPorLlegada);
    expect(ordenados.map((t) => t.isotanque), ['A', 'B']);
  });
}
