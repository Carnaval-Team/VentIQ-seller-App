import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:ventiq_app/screens/orders_screen.dart';
import 'package:ventiq_app/services/order_service.dart';
import 'preorder_totales_moneda_test.dart' as fixtures;

class _AsyncSection extends StatefulWidget {
  final VoidCallback onMount;
  const _AsyncSection(this.onMount);
  @override
  State<_AsyncSection> createState() => _AsyncSectionState();
}

class _AsyncSectionState extends State<_AsyncSection> {
  @override
  void initState() {
    super.initState();
    widget.onMount();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<bool>(
    future: Future.value(true),
    builder:
        (context, snapshot) => SizedBox(
          height: snapshot.hasData ? 180 : 24,
          child: const Text('Pagos'),
        ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient(
        (request) async => http.Response(
          jsonEncode({'es_pagada': false}),
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        ),
      ),
    );
  });
  tearDownAll(() => Supabase.instance.dispose());

  test('saldo nativo no es una cuenta por cobrar administrativa', () async {
    final order = fixtures
        .orden(
          version: 'producto-v1',
          items: [
            fixtures.item(
              idProducto: 101,
              precio: 12,
              cantidad: 1,
              sel: fixtures.seleccion(
                moneda: 'USD',
                precio: '12',
                tasa: '1100',
              ),
            ),
          ],
        )
        .copyWith(operationId: 901);
    expect(await OrderService().isVentaPendienteDePago(order), isFalse);
  });

  test(
    'una lectura v1 incompleta no habilita confirmar por la ruta legacy',
    () {
      final service = OrderService();
      service.transformSupabaseToOrdersPublic([
        {
          'id_operacion': 901,
          'fecha_operacion': '2026-01-01T00:00:00Z',
          'estado': 1,
          'total_operacion': 12,
          'detalles': {
            'version_monetaria': 'producto-v1',
            'pagos': [],
            'items': [
              {
                'id_producto': 101,
                'id_extraccion': 9,
                'cantidad': 1,
                'precio_unitario': 12,
              },
            ],
          },
        },
      ]);
      expect(service.orders.single.versionMonetaria, 'producto-v1');
      expect(service.orders.single.items.single.seleccion, isNull);
    },
  );

  test(
    'la ruta legacy conserva la interpretacion anterior de es_pagada',
    () async {
      final order = fixtures
          .orden(
            items: [fixtures.item(idProducto: 101, precio: 12, cantidad: 1)],
          )
          .copyWith(operationId: 901);
      expect(await OrderService().isVentaPendienteDePago(order), isTrue);
    },
  );

  test(
    'seleccion pendiente nativa si sigue siendo cuenta por cobrar',
    () async {
      final order = fixtures.orden(
        version: 'producto-v1',
        items: [
          fixtures.item(
            idProducto: 101,
            precio: 12,
            cantidad: 1,
            sel: fixtures
                .seleccion(moneda: 'CUP', precio: '12')
                .copyWith(tipoCobro: 'pendiente', limpiarMedio: true),
          ),
        ],
      );
      expect(await OrderService().isVentaPendienteDePago(order), isTrue);
    },
  );

  test(
    'producto-v1 con rotulo de cuenta por cobrar no se trata como efectivo',
    () async {
      final order = fixtures
          .orden(
            version: 'producto-v1',
            items: [
              fixtures.item(
                idProducto: 101,
                precio: 12,
                cantidad: 1,
                sel: fixtures.seleccion(
                  moneda: 'CUP',
                  precio: '12',
                ),
              ),
            ],
          )
          .copyWith(paymentMethod: 'Cuenta por cobrar');
      expect(OrderService().ordenEsCxcLocal(order), isTrue);
      expect(await OrderService().isVentaPendienteDePago(order), isTrue);
    },
  );

  testWidgets('detalle movil vuelve arriba sin remontar secciones asincronas', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var mounts = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: OrderDetailScrollView(
            controller: controller,
            children: [
              const SizedBox(height: 80, child: Text('Informacion General')),
              _AsyncSection(() => mounts++),
              for (var i = 0; i < 20; i++)
                SizedBox(height: 120, child: Text('Producto $i')),
              const Text('Confirmar Pago'),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (var i = 0; i < 7; i++) {
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -500));
      await tester.pumpAndSettle();
    }
    expect(controller.offset, greaterThan(1000));
    for (var i = 0; i < 9; i++) {
      await tester.drag(find.byType(Scrollable).first, const Offset(0, 500));
      await tester.pumpAndSettle();
    }
    expect(controller.offset, 0);
    expect(mounts, 1);
    expect(tester.takeException(), isNull);
  });
}
