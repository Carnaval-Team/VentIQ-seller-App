import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ventiq_app/models/order.dart';
import 'package:ventiq_app/screens/orders_screen.dart';
import 'package:ventiq_app/services/user_preferences_service.dart';
import 'package:ventiq_app/utils/customer_invoice_pdf.dart';
import 'preorder_totales_moneda_test.dart' as fixtures;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'los datos de contacto de tienda sobreviven al cache de impresión',
    () async {
      final prefs = UserPreferencesService();
      await prefs.saveStorePrintInfo(
        'Tienda de prueba',
        null,
        Uint8List.fromList([1, 2]),
        address: 'Dirección de prueba',
        location: 'Localidad',
        phone: '5550000',
      );
      await prefs.saveStorePrintInfo(
        'Tienda de prueba',
        null,
        Uint8List.fromList([1, 2]),
      );
      final info = await prefs.getStorePrintInfo();
      expect(info!['address'], 'Dirección de prueba');
      expect(info['location'], 'Localidad');
      expect(info['phone'], '5550000');
      await prefs.clearStoreConfig();
      expect(await prefs.getStorePrintInfo(), isNull);
    },
  );

  for (final offline in [false, true]) {
    for (final cached in [false, true]) {
      test(
        'genera PDF sin Supabase (offline=$offline, cache=$cached)',
        () async {
          if (cached) {
            await UserPreferencesService().saveStorePrintInfo(
              'Tienda de prueba',
              null,
              null,
              address: 'Dirección de prueba',
              location: 'Localidad',
              phone: '5550000',
            );
          }
          final original = fixtures
              .orden(
                items: [
                  fixtures
                      .item(idProducto: 1, precio: 100, cantidad: 2)
                      .copyWith(
                        ingredientes: [
                          {
                            'nombre_ingrediente': 'Ingrediente guardado',
                            'cantidad_vendida': 2,
                            'unidad_medida': 'unid',
                          },
                        ],
                      ),
                ],
              )
              .copyWith(
                isOfflineOrder: offline,
                status: OrderStatus.completada,
                buyerName: 'Cliente de prueba',
                descuento: {
                  'monto_real': 200,
                  'monto_descontado': 20,
                  'tipo_descuento': 1,
                  'valor_descuento': 10,
                },
              );
          final restored = Order.fromJson(
            jsonDecode(jsonEncode(original.toJson())),
          );
          final invoice = await OrdersScreen.buildCustomerInvoicePdf(restored);
          expect(invoice.storeName, cached ? 'Tienda de prueba' : 'Inventtia');
          expect(ascii.decode(invoice.bytes.take(5).toList()), '%PDF-');
          expect(invoice.bytes.length, greaterThan(500));
          expect(
            restored.items.single.ingredientes!.single['nombre_ingrediente'],
            'Ingrediente guardado',
          );
        },
      );
    }
  }

  test(
    'genera la factura de una orden multimoneda restaurada offline',
    () async {
      final order = fixtures
          .orden(
            version: 'producto-v1',
            items: [
              fixtures.item(
                idProducto: 1,
                precio: 200,
                cantidad: 1,
                sel: fixtures.seleccion(moneda: 'CUP', precio: '200'),
              ),
              fixtures.item(
                idProducto: 2,
                precio: 3.15,
                cantidad: 1,
                sel: fixtures.seleccion(
                  moneda: 'USD',
                  precio: '3.15',
                  tasa: '400',
                ),
              ),
            ],
          )
          .copyWith(
            isOfflineOrder: true,
            clientUuid: '00000000-0000-4000-8000-000000000001',
          );
      final restored = Order.fromJson(jsonDecode(jsonEncode(order.toJson())));
      final invoice = await OrdersScreen.buildCustomerInvoicePdf(restored);
      expect(ascii.decode(invoice.bytes.take(5).toList()), '%PDF-');
      expect(invoice.bytes.length, greaterThan(500));
    },
  );

  test(
    'flujo como el Admin: columnas, generador común y guardar/compartir, '
    'sin consultas remotas',
    () {
      final source = File('lib/screens/orders_screen.dart').readAsStringSync();
      final generation = source.substring(
        source.indexOf('  Future<void> _generateCustomerInvoice('),
        source.indexOf('  Future<Uint8List?> _downloadImageBytes('),
      );
      expect(generation, contains("'Columnas de la factura'"));
      expect(generation, contains('CustomerInvoicePdf.columnOptions'));
      expect(generation, contains('CustomerInvoicePdf.saveOrShare('));
      expect(generation, contains('downloadPdfWeb('));
      expect(generation, isNot(contains('Supabase.instance')));
      expect(generation, isNot(contains('_downloadImageBytes(')));
      expect(
        RegExp(
          r'OrdersScreen.buildCustomerInvoicePdf\(',
        ).allMatches(generation).length,
        1,
      );
      final util =
          File('lib/utils/customer_invoice_pdf.dart').readAsStringSync();
      expect(util, isNot(contains('supabase_flutter')));
      expect(util, isNot(contains('Supabase.instance')));
      expect(util, isNot(contains('package:http/')));
    },
  );

  test('WiFi usa ReceiptOptions.thanksMessage (sin Vuelva Pronto)', () {
    final wifi = File('lib/services/wifi_printer_service.dart').readAsStringSync();
    expect(wifi, contains('receiptOptions.thanksMessage'));
    expect(wifi, isNot(contains("'Vuelva Pronto'")));
  });

  group('filas de la factura (formato Admin)', () {
    final allColumns = [
      for (final (key, _) in CustomerInvoicePdf.columnOptions) key,
    ];

    Order multimoneda() => fixtures.orden(
      version: 'producto-v1',
      items: [
        fixtures.item(
          idProducto: 1,
          precio: 200,
          cantidad: 1,
          sel: fixtures.seleccion(moneda: 'CUP', precio: '200'),
        ),
        fixtures.item(
          idProducto: 2,
          precio: 3.15,
          cantidad: 1,
          sel: fixtures.seleccion(moneda: 'USD', precio: '3.15', tasa: '400'),
        ),
      ],
    );

    test('la tasa del snapshot manda sobre la tasa cacheada', () {
      expect(CustomerInvoicePdf.usdRateFor(multimoneda(), 500), 400);
      final legacy = fixtures.orden(
        items: [fixtures.item(idProducto: 1, precio: 100, cantidad: 2)],
      );
      expect(CustomerInvoicePdf.usdRateFor(legacy, 500), 500);
      expect(CustomerInvoicePdf.usdRateFor(legacy, 0), isNull);
      expect(CustomerInvoicePdf.usdRateFor(legacy, null), isNull);
    });

    test('CUP por snapshot de línea; USD nativo en líneas USD', () {
      final data = CustomerInvoicePdf.buildRows(multimoneda(), allColumns, 400);
      expect(data.rows, hasLength(2));
      expect(data.rows[0]['denominacion'], 'P1');
      expect(data.rows[0]['subtotal_cup'], r'$200.00');
      expect(data.rows[0]['subtotal_usd'], r'$0.50');
      expect(data.rows[1]['subtotal_cup'], r'$1260.00');
      expect(data.rows[1]['precio_usd'], r'$3.15');
      expect(data.rows[1]['subtotal_usd'], r'$3.15');
      expect(data.totals['subtotal_cup'], closeTo(1460, 0.001));
      expect(data.totals['subtotal_usd'], closeTo(3.65, 0.001));
    });

    test('sin tasa las columnas USD quedan en "-" y sin total USD', () {
      final legacy = fixtures.orden(
        items: [
          fixtures.item(idProducto: 1, precio: 100, cantidad: 2),
          fixtures.item(idProducto: 2, precio: 50, cantidad: 0),
        ],
      );
      final data = CustomerInvoicePdf.buildRows(legacy, allColumns, null);
      expect(data.rows, hasLength(1), reason: 'excluye cantidad 0');
      expect(data.rows.single['precio_cup'], r'$100.00');
      expect(data.rows.single['subtotal_cup'], r'$200.00');
      expect(data.rows.single['precio_usd'], '-');
      expect(data.rows.single['subtotal_usd'], '-');
      expect(data.totals.containsKey('subtotal_usd'), isFalse);
    });

    test('solo totaliza las columnas de subtotal elegidas', () {
      final data = CustomerInvoicePdf.buildRows(
        multimoneda(),
        ['denominacion', 'cantidad'],
        400,
      );
      expect(data.totals, isEmpty);
    });

    test('cliente: nombre y teléfono, o «Cliente Final»', () {
      final sinNombre = fixtures.orden(
        items: [fixtures.item(idProducto: 1, precio: 100, cantidad: 1)],
      );
      expect(CustomerInvoicePdf.customerLines(sinNombre), [
        ('Nombre', 'Cliente Final'),
      ]);
      final conDatos = sinNombre.copyWith(
        buyerName: 'Ana Pérez',
        buyerPhone: '5551234',
      );
      expect(CustomerInvoicePdf.customerLines(conDatos), [
        ('Nombre', 'Ana Pérez'),
        ('Teléfono', '5551234'),
      ]);
    });

    test('descuento: subtotal de líneas menos lo descontado', () {
      final base = fixtures.orden(
        items: [fixtures.item(idProducto: 1, precio: 100, cantidad: 2)],
      );
      expect(CustomerInvoicePdf.discountFor(base), isNull);
      final pct = CustomerInvoicePdf.discountFor(
        base.copyWith(
          descuento: {
            'monto_real': 200,
            'monto_descontado': 20,
            'tipo_descuento': 1,
            'valor_descuento': 10,
          },
        ),
      )!;
      expect(pct.label, 'Descuento 10%');
      expect(pct.subtotal, 200);
      expect(pct.amount, 20);
      expect(pct.total, 180);
      final fijo = CustomerInvoicePdf.discountFor(
        base.copyWith(
          descuento: {'monto_descontado': 250, 'tipo_descuento': 2},
        ),
      )!;
      expect(fijo.label, 'Descuento fijo');
      expect(fijo.total, 0, reason: 'nunca negativo');
      expect(
        CustomerInvoicePdf.discountFor(
          base.copyWith(descuento: {'monto_descontado': 0}),
        ),
        isNull,
      );
    });

    test('genera con cliente, descuento y pies de firma', () async {
      final order = fixtures
          .orden(items: [fixtures.item(idProducto: 1, precio: 100, cantidad: 2)])
          .copyWith(
            buyerName: 'Ana Pérez',
            descuento: {'monto_descontado': 20, 'tipo_descuento': 1, 'valor_descuento': 10},
          );
      final sin = await OrdersScreen.buildCustomerInvoicePdf(order);
      final con = await OrdersScreen.buildCustomerInvoicePdf(
        order,
        includeSignatures: true,
      );
      expect(ascii.decode(con.bytes.take(5).toList()), '%PDF-');
      expect(con.bytes.length, greaterThan(sin.bytes.length));
    });

    test('el diálogo ofrece los pies de firma', () {
      final source = File('lib/screens/orders_screen.dart').readAsStringSync();
      expect(source, contains("'Incluir pies de firma'"));
      expect(source, contains('includeSignatures: includeSignatures'));
      final util =
          File('lib/utils/customer_invoice_pdf.dart').readAsStringSync();
      for (final text in [
        'Elaborado por',
        'Recibido por',
        'Nombre y Apellidos:',
        'Cargo:',
        'CI:',
        'Fecha:',
        'Firma',
      ]) {
        expect(util, contains("'$text'"));
      }
    });

    test('el PDF se genera con cualquier subconjunto de columnas', () async {
      for (final cols in [
        ['sku'],
        allColumns,
        ['denominacion', 'precio_usd', 'subtotal_usd'],
      ]) {
        final invoice = await OrdersScreen.buildCustomerInvoicePdf(
          multimoneda(),
          columns: cols,
        );
        expect(ascii.decode(invoice.bytes.take(5).toList()), '%PDF-');
      }
    });
  });
}
