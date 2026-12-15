import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/models/estudio_inversion.dart';
import 'package:ventiq_admin_app/models/estudio_isotanque.dart';

void main() {
  final recepcion = DateTime(2026, 12, 3, 11);
  final venta = DateTime(2026, 12, 3, 12);

  AporteRecepcion entrada({int id = 356, double unidades = 23500, double total = 940}) {
    return AporteRecepcion(
      idOperacion: id,
      fecha: recepcion,
      unidadesBase: unidades,
      totalUsd: total,
    );
  }

  AporteVenta cobro({int id = 364, double unidades = 200, double importe = 480}) {
    return AporteVenta(
      idOperacion: id,
      fecha: venta,
      unidadesBase: unidades,
      moneda: 'USD',
      importeNativo: importe,
    );
  }

  group('estudio de un isotanque', () {
    test('usa el costo y el cobro de lo que pasó por ese tanque', () {
      final estudio = estudioDeIsotanque(
        recepciones: [entrada()],
        ventas: [cobro()],
        movimientos: [
          MovimientoTanque(fecha: recepcion, tipo: 'recepcion', cantidad: 23500, idOperacion: 356),
          MovimientoTanque(fecha: venta, tipo: 'venta', cantidad: 200, idOperacion: 364),
        ],
        precioUsd: 2.4,
      );

      final tramo = estudio.tramos.single;
      expect(tramo.meta, 940);
      expect(tramo.recaudado, 480);
      expect(estudio.existenciasBase, 23300);
      final marca = marcaRecuperacionDe(estudio)!;
      expect(marca.limite, 940);
      expect(marca.recaudado, 480);
      expect(marca.totalVenta, closeTo(23500 * 2.4, 0.001));
    });

    test('una venta repartida solo aporta la fracción de este tanque', () {
      final estudio = estudioDeIsotanque(
        recepciones: [entrada(unidades: 1000, total: 400)],
        ventas: [cobro(unidades: 200, importe: 480)],
        movimientos: [
          MovimientoTanque(fecha: recepcion, tipo: 'recepcion', cantidad: 1000, idOperacion: 356),
          MovimientoTanque(fecha: venta, tipo: 'venta', cantidad: 50, idOperacion: 364),
        ],
      );

      final tramo = estudio.tramos.single;
      expect(tramo.meta, 400);
      expect(tramo.recaudado, 120);
      expect(tramo.unidadesVendidas, 50);
      expect(estudio.existenciasBase, 950);
    });

    test('la merma baja lo disponible y no recauda', () {
      final estudio = estudioDeIsotanque(
        recepciones: [entrada(unidades: 1000, total: 400)],
        ventas: const [],
        movimientos: [
          MovimientoTanque(fecha: recepcion, tipo: 'recepcion', cantidad: 1000, idOperacion: 356),
          MovimientoTanque(fecha: venta, tipo: 'merma', cantidad: 30),
        ],
      );

      expect(estudio.tramos.single.recaudado, 0);
      expect(estudio.existenciasBase, 970);
      expect(estudio.tramos.single.unidadesMermadas, 30);
      final flujo = flujoCantidadDe(
        estudio.tramos.single,
        existencias: estudio.existenciasBase,
      );
      expect(flujo.merma, 30);
      expect(flujo.vendido, 0);
      expect(flujo.falta, 970);
    });

    test('una merma cancelada no baja lo disponible', () {
      final estudio = estudioDeIsotanque(
        recepciones: [entrada(unidades: 1000, total: 400)],
        ventas: const [],
        movimientos: [
          MovimientoTanque(fecha: recepcion, tipo: 'recepcion', cantidad: 1000, idOperacion: 356),
          MovimientoTanque(fecha: venta, tipo: 'merma', cantidad: 30, cancelada: true),
        ],
      );

      expect(estudio.existenciasBase, 1000);
    });

    test('ignora la recepción cancelada y la de otro tanque', () {
      final estudio = estudioDeIsotanque(
        recepciones: [
          entrada(),
          entrada(id: 999, unidades: 100, total: 80),
        ],
        ventas: [cobro(id: 999, unidades: 10, importe: 40)],
        movimientos: [
          MovimientoTanque(
            fecha: recepcion,
            tipo: 'recepcion',
            cantidad: 23500,
            idOperacion: 356,
            cancelada: true,
          ),
        ],
      );

      expect(estudio.tramos, isEmpty);
    });
  });
}
