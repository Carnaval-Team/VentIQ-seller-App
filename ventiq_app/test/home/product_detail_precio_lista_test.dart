// F4.2 · T1: el detalle muestra el precio de lista que se cobra y el general
// como referencia (D5), y avisa cuando gana una oferta de precio fijo (D14).
//
// El CUP de lista (1600) lo calcula el servidor; el TPV no lo recalcula con su
// tasa (D2/D21).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ventiq_app/models/price_list_cache.dart';
import 'package:ventiq_app/models/product.dart';
import 'package:ventiq_app/utils/precio_efectivo.dart';
import 'package:ventiq_app/widgets/precio_lista_referencia.dart';

Product productoGeneral() => Product(
  id: 11151,
  denominacion: 'Producto 1',
  precio: 2000,
  precioUsd: 5,
  precioGeneralCup: 2000,
  precioGeneralUsd: 5,
  cantidad: 10,
  esRefrigerado: false,
  esFragil: false,
  esPeligroso: false,
  esVendible: true,
  esComprable: true,
  esInventariable: true,
  esPorLotes: false,
  esElaborado: false,
  esServicio: false,
  categoria: 'Bebidas',
);

PriceListCache listaP1() => PriceListCache.fromRpc(<String, dynamic>{
  'id_lista': 7,
  'es_activa': true,
  'tasa': 400,
  'metodo_redondeo': 'NO_REDONDEAR',
  'items': [
    {'id_producto': 11151, 'usd': 4.0, 'cup': 1600.0},
  ],
});

Widget _app(Widget hijo) =>
    MaterialApp(home: Scaffold(body: Center(child: hijo)));

void main() {
  testWidgets('T1: muestra «Precio TPV» (cobra) y «General» (referencia)',
      (tester) async {
    final producto = aplicarListaAProducto(productoGeneral(), listaP1());
    expect(producto.precio, 1600);
    expect(producto.precioGeneralCup, 2000);

    await tester.pumpWidget(
      _app(
        PrecioListaReferencia(
          precioTpv: producto.precio,
          precioGeneral: producto.precioGeneralCup,
          formatImporte: (v) => '\$${v.toStringAsFixed(0)}',
        ),
      ),
    );

    expect(find.text('Precio TPV: '), findsOneWidget);
    expect(find.text('\$1600'), findsOneWidget);
    expect(find.text('General: '), findsOneWidget);
    expect(find.text('\$2000'), findsOneWidget);
    // Sin oferta no se anuncia ninguna.
    expect(find.text('Oferta de precio fijo'), findsNothing);
  });

  testWidgets('T1b: el precio en USD de la lista y su general', (tester) async {
    final producto = aplicarListaAProducto(productoGeneral(), listaP1());
    expect(producto.precioUsd, 4);
    expect(producto.precioGeneralUsd, 5);

    await tester.pumpWidget(
      _app(
        PrecioListaReferencia(
          precioTpv: producto.precioUsd!,
          precioGeneral: producto.precioGeneralUsd,
          moneda: 'USD',
          formatImporte: (v) => '\$${v.toStringAsFixed(0)}',
        ),
      ),
    );

    expect(find.text('\$4'), findsOneWidget);
    expect(find.text('\$5'), findsOneWidget);
  });

  testWidgets('gana la oferta de precio fijo: se indica y se da el ahorro',
      (tester) async {
    await tester.pumpWidget(
      _app(
        PrecioListaReferencia(
          precioTpv: 1400,
          precioGeneral: 2000,
          ganoOferta: true,
          ahorro: 200,
          formatImporte: (v) => '\$${v.toStringAsFixed(0)}',
        ),
      ),
    );

    expect(find.text('Oferta de precio fijo'), findsOneWidget);
    expect(find.text('Ahorro: \$200'), findsOneWidget);
    expect(find.text('\$1400'), findsOneWidget);
  });

  testWidgets('un producto general no pinta la referencia general',
      (tester) async {
    await tester.pumpWidget(
      _app(
        PrecioListaReferencia(
          precioTpv: 2000,
          ganoOferta: true,
          ahorro: 100,
          etiquetaPrecio: 'Precio',
          formatImporte: (v) => '\$${v.toStringAsFixed(0)}',
        ),
      ),
    );

    expect(find.text('Precio: '), findsOneWidget);
    expect(find.text('Precio TPV: '), findsNothing);
    expect(find.text('General: '), findsNothing);
  });
}
