// Recepción contra una compra con combustible.
//
// Contrato: fase 4 de `docs/planes/combustibles/PLAN.md` — el isotanque viaja
// desde la línea pendiente a la fila de producto de la pantalla, se pinta en
// solo lectura y **no** viaja al RPC de recepción (la traza la escribe el
// vínculo con la compra). Una compra anterior sin isotanque se avisa sin
// bloquear.
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/models/compra.dart';
import 'package:ventiq_admin_app/utils/recepcion_combustible.dart';

LineaPendiente lineaCombustible({String? isotanque}) => LineaPendiente(
  idLinea: 7,
  idProducto: 42,
  producto: 'Gasolina Especial 95',
  cantidad: 100,
  costoUnitario: 1.25,
  recibido: 40,
  pendiente: 60,
  isotanque: isotanque,
);

void main() {
  group('productoDeLineaCompra', () {
    test('propaga el isotanque de una línea de combustible', () {
      final producto = productoDeLineaCompra(
        linea: lineaCombustible(isotanque: 'T-01'),
        cantidad: 60,
        moneda: 'USD',
      );

      expect(producto['isotanque'], 'T-01');
      expect(producto['id_producto'], 42);
      expect(producto['denominacion'], 'Gasolina Especial 95');
      expect(producto['cantidad'], 60);
      expect(producto['precio_unitario'], 1.25);
      expect(producto['moneda_precio'], 'USD');
      expect(producto['id_compra_linea'], 7);
      expect(producto['id_compra_pendiente'], 60);
    });

    test('un combustible sin isotanque deja la clave en null', () {
      final producto = productoDeLineaCompra(
        linea: lineaCombustible(),
        cantidad: 60,
        moneda: 'CUP',
      );

      expect(producto.containsKey('isotanque'), isTrue);
      expect(producto['isotanque'], isNull);
      expect(producto['moneda_precio'], 'CUP');
    });

    test('un producto normal no lleva isotanque', () {
      const linea = LineaPendiente(
        idLinea: 9,
        idProducto: 5,
        producto: 'Arroz 1 kg',
        cantidad: 10,
        costoUnitario: 2,
        pendiente: 10,
      );

      final producto = productoDeLineaCompra(
        linea: linea,
        cantidad: 10,
        moneda: 'USD',
      );

      expect(producto['isotanque'], isNull);
      expect(producto['id_producto'], 5);
    });
  });

  group('etiquetaIsotanqueLinea', () {
    test('combustible con isotanque muestra «Isotanque: X»', () {
      final etiqueta = etiquetaIsotanqueLinea(
        esCombustible: true,
        isotanque: '  T-01  ',
      );

      expect(etiqueta.texto, 'Isotanque: T-01');
      expect(etiqueta.esAviso, isFalse);
      expect(etiqueta.mostrar, isTrue);
    });

    test('una compra anterior sin isotanque muestra el chip ámbar', () {
      final etiqueta = etiquetaIsotanqueLinea(
        esCombustible: true,
        isotanque: null,
      );

      expect(etiqueta.texto, 'Sin isotanque · compra anterior');
      expect(etiqueta.esAviso, isTrue);
      expect(etiqueta.mostrar, isTrue);
    });

    test('un isotanque en blanco cuenta como ausente', () {
      final etiqueta = etiquetaIsotanqueLinea(
        esCombustible: true,
        isotanque: '   ',
      );

      expect(etiqueta.texto, 'Sin isotanque · compra anterior');
      expect(etiqueta.esAviso, isTrue);
    });

    test('un producto normal no pinta etiqueta', () {
      final etiqueta = etiquetaIsotanqueLinea(
        esCombustible: false,
        isotanque: null,
      );

      expect(etiqueta.mostrar, isFalse);
      expect(etiqueta.esAviso, isFalse);
      expect(etiqueta.texto, isEmpty);
    });

    test('una línea con isotanque es de combustible aunque falte el flag', () {
      // El pendiente no devuelve `es_combustible`: si la lectura del flag
      // falla, el isotanque de la línea sigue siendo la prueba.
      expect(
        esLineaDeCombustible(esCombustible: false, isotanque: 'T-01'),
        isTrue,
      );
      final etiqueta = etiquetaIsotanqueLinea(
        esCombustible: false,
        isotanque: 'T-01',
      );

      expect(etiqueta.texto, 'Isotanque: T-01');
    });

    test('sin compra el combustible no se puede recibir', () {
      expect(
        motivoRecepcionCombustible(
          conCompra: false,
          esCombustible: true,
          isotanque: null,
        ),
        mensajeCombustibleRequiereCompra,
      );
    });

    test('la compra sin isotanque no se recibe', () {
      expect(
        motivoRecepcionCombustible(
          conCompra: true,
          esCombustible: true,
          isotanque: '  ',
        ),
        mensajeCompraCombustibleSinIsotanque,
      );
    });

    test('la compra con isotanque sí se recibe', () {
      expect(
        motivoRecepcionCombustible(
          conCompra: true,
          esCombustible: true,
          isotanque: 'iso 1',
        ),
        isNull,
      );
    });

    test('sin flag ni isotanque la línea no es de combustible', () {
      expect(
        esLineaDeCombustible(esCombustible: false, isotanque: null),
        isFalse,
      );
    });
  });

  group('productoSinDatosDeCompra', () {
    test('quita el isotanque antes de enviar a la RPC de recepción', () {
      final producto = productoDeLineaCompra(
        linea: lineaCombustible(isotanque: 'T-01'),
        cantidad: 60,
        moneda: 'USD',
      );

      final enviado = productoSinDatosDeCompra(producto);

      expect(enviado.containsKey('isotanque'), isFalse);
      expect(enviado['id_compra_linea'], 7);
      expect(enviado.containsKey('id_compra_pendiente'), isFalse);
      expect(enviado['id_producto'], 42);
      expect(enviado['cantidad'], 60);
    });

    test('no muta el Map original', () {
      final producto = productoDeLineaCompra(
        linea: lineaCombustible(isotanque: 'T-01'),
        cantidad: 60,
        moneda: 'USD',
      );

      productoSinDatosDeCompra(producto);

      expect(producto['isotanque'], 'T-01');
      expect(producto['id_compra_linea'], 7);
    });
  });
}