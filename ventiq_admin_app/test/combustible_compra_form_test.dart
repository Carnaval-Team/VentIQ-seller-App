// Validación de la línea de compra y contrato JSON del isotanque.
//
// Contrato: fase 3 de `docs/planes/combustibles/PLAN.md` — una línea de
// combustible exige isotanque; una línea normal guarda igual que antes y
// `CompraLinea.toJson` emite siempre la clave `isotanque`.
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/models/compra.dart';
import 'package:ventiq_admin_app/utils/validacion_compra_combustible.dart';

void main() {
  group('validarLineaCompra', () {
    test('combustible sin isotanque no deja guardar', () {
      final error = validarLineaCompra(
        numeroLinea: 2,
        producto: 'Gasolina Especial 95',
        esCombustible: true,
        isotanque: '',
      );

      expect(
        error,
        'Línea 2 (Gasolina Especial 95): indica el isotanque.',
      );
    });

    test('un isotanque en blanco no cuenta como escrito', () {
      final error = validarLineaCompra(
        numeroLinea: 1,
        producto: 'Diésel',
        esCombustible: true,
        isotanque: '   ',
      );

      expect(error, 'Línea 1 (Diésel): indica el isotanque.');
    });

    test('combustible con isotanque es válido', () {
      final error = validarLineaCompra(
        numeroLinea: 3,
        producto: 'Gasolina Regular',
        esCombustible: true,
        isotanque: ' T-01 ',
      );

      expect(error, isNull);
    });

    test('una línea que no es combustible no exige isotanque', () {
      final error = validarLineaCompra(
        numeroLinea: 1,
        producto: 'Arroz 1 kg',
        esCombustible: false,
        isotanque: null,
      );

      expect(error, isNull);
    });

    test('una línea normal con texto en el campo tampoco se bloquea', () {
      final error = validarLineaCompra(
        numeroLinea: 4,
        producto: 'Aceite',
        esCombustible: false,
        isotanque: 'lo que sea',
      );

      expect(error, isNull);
    });

    test('sin nombre de producto el mensaje sigue siendo legible', () {
      final error = validarLineaCompra(
        numeroLinea: 5,
        producto: '  ',
        esCombustible: true,
        isotanque: null,
      );

      expect(error, 'Línea 5 (producto 5): indica el isotanque.');
    });
  });

  group('normalizarIsotanque', () {
    test('recorta espacios y devuelve null cuando queda vacío', () {
      expect(normalizarIsotanque('  T-01  '), 'T-01');
      expect(normalizarIsotanque(''), isNull);
      expect(normalizarIsotanque('   '), isNull);
      expect(normalizarIsotanque(null), isNull);
    });
  });

  group('CompraLinea y el isotanque', () {
    CompraLinea lineaConIsotanque() => const CompraLinea(
      idProducto: 42,
      cantidad: 100,
      costoUnitario: 1.25,
      isotanque: 'T-01',
    );

    test('toJson emite la clave isotanque con su valor', () {
      final json = lineaConIsotanque().toJson();

      expect(json['isotanque'], 'T-01');
      expect(json['id_producto'], 42);
      expect(json['cantidad'], 100);
      expect(json['costo_unitario'], 1.25);
    });

    test('toJson emite la clave aunque no haya isotanque', () {
      const linea = CompraLinea(
        idProducto: 7,
        cantidad: 2,
        costoUnitario: 3,
      );
      final json = linea.toJson();

      expect(json.containsKey('isotanque'), isTrue);
      expect(json['isotanque'], isNull);
    });

    test('toJson no guarda un isotanque en blanco', () {
      const linea = CompraLinea(
        idProducto: 7,
        cantidad: 2,
        costoUnitario: 3,
        isotanque: '   ',
      );

      expect(linea.toJson()['isotanque'], isNull);
    });

    test('fromJson lee el isotanque que devuelve el detalle', () {
      final linea = CompraLinea.fromJson({
        'id': 9,
        'id_producto': 42,
        'cantidad': 100,
        'costo_unitario': 1.25,
        'isotanque': 'T-01',
        'producto': 'Gasolina Especial 95',
      });

      expect(linea.isotanque, 'T-01');
      expect(linea.producto, 'Gasolina Especial 95');
    });

    test('fromJson sin la clave deja el isotanque en null', () {
      final linea = CompraLinea.fromJson({
        'id': 9,
        'id_producto': 42,
        'cantidad': 1,
        'costo_unitario': 2,
      });

      expect(linea.isotanque, isNull);
    });

    test('ida y vuelta del JSON del isotanque', () {
      final original = lineaConIsotanque();
      final copia = CompraLinea.fromJson(original.toJson());

      expect(copia.isotanque, original.isotanque);
      expect(copia.idProducto, original.idProducto);
      expect(copia.cantidad, original.cantidad);
      expect(copia.costoUnitario, original.costoUnitario);
    });
  });

  group('LineaPendiente y el isotanque', () {
    test('lee el isotanque de la recepción pendiente', () {
      final pendiente = LineaPendiente.fromJson({
        'id_linea': 5,
        'id_producto': 42,
        'producto': 'Gasolina Especial 95',
        'cantidad': 100,
        'recibido': 60,
        'costo_unitario': 1.25,
        'isotanque': 'T-02',
      });

      expect(pendiente.isotanque, 'T-02');
      expect(pendiente.pendiente, 40);
      expect(pendiente.tienePendiente, isTrue);
    });

    test('una línea sin isotanque queda en null', () {
      final pendiente = LineaPendiente.fromJson({
        'id_linea': 6,
        'id_producto': 7,
        'producto': 'Arroz 1 kg',
        'cantidad': 10,
        'recibido': 10,
      });

      expect(pendiente.isotanque, isNull);
      expect(pendiente.tienePendiente, isFalse);
    });
  });
}