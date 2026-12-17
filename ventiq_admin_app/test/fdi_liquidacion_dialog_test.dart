import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:ventiq_admin_app/services/sales_service.dart';
import 'package:ventiq_admin_app/screens/fondo_inversion/fdi_liquidacion_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  var fallo = false;
  var ordenes = 2;
  var cuentas = true;
  List<Map<String, dynamic>>? capitalPreview;
  List<Map<String, dynamic>> aportes = [];
  Map<String, dynamic>? enviado;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({'id_tienda': 4});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        final path = request.url.path;
        Object body;
        if (path.endsWith('fn_fdi_ventas_por_medio_moneda')) {
          if (fallo) {
            return http.Response(
              jsonEncode({'message': 'Sin conexión'}),
              500,
              request: request,
            );
          }
          body = {
            'ordenes_elegibles': ordenes,
            'ordenes_excluidas': 1,
            'venta_total_cup': 200,
            'costo_total_cup': 100,
            'ganancia_cup': 100,
            'medios': [
              {
                'id_medio_pago': 1,
                'medio_pago': 'Efectivo',
                'moneda': 'CUP',
                'monto_vendido': 200,
                'monto_vendido_cup': 200,
              },
            ],
          };
        } else if (path.endsWith('fdi_dat_concepto')) {
          body = [
            {'id': 1, 'id_tienda': 4, 'denominacion': 'Fondo', 'activo': true},
          ];
        } else if (path.endsWith('fdi_dat_cuenta')) {
          body = cuentas
              ? [
                  {
                    'id': 1,
                    'id_inversor': 1,
                    'id_tienda': 4,
                    'nombre': 'Principal',
                    'activo': true,
                  },
                  {
                    'id': 2,
                    'id_inversor': 2,
                    'id_tienda': 4,
                    'nombre': 'Principal',
                    'activo': true,
                  },
                  {
                    'id': 3,
                    'id_inversor': 3,
                    'id_tienda': 4,
                    'nombre': 'Principal',
                    'activo': true,
                  },
                ]
              : [];
        } else if (path.endsWith('fdi_dat_inversor')) {
          body = [
            for (var i = 1; i <= 3; i++)
              {
                'id': i,
                'nombre': 'Inversor $i',
                'porcentaje': 30,
                'activo': true,
              },
          ];
        } else if (path.endsWith('fn_fdi_liquidaciones')) {
          body = [
            {
              'id': 9,
              'fecha_desde': '2026-11-01',
              'fecha_hasta': '2026-11-03',
              'modo_filtro': 'creacion',
              'venta_total': 80,
              'costo_total': 40,
              'ganancia_reporte': 40,
              'cuenta_destino': 'Principal',
              'concepto_destino': '',
              'cantidad_ordenes': 1,
              'detalle': [
                {
                  'moneda': 'USD',
                  'monto_vendido': 12,
                  'monto_inversion': 7,
                  'monto_ganancia_retirada': 5,
                },
              ],
            },
            {
              'id': 3,
              'fecha_desde': '2026-10-01',
              'fecha_hasta': '2026-10-07',
              'modo_filtro': 'creacion',
              'venta_total': 777,
              'costo_total': 100,
              'ganancia_reporte': 677,
              'cuenta_destino': 'Otra',
              'concepto_destino': '',
              'cantidad_ordenes': 4,
              'detalle': const [],
            },
          ];
        } else if (path.endsWith('fdi_dat_compra_aporte')) {
          body = aportes;
        } else if (path.endsWith('fn_fdi_liquidacion_general_preview')) {
          if (capitalPreview == null) {
            throw StateError('Petición no esperada: $path');
          }
          body = {
            'capital_a_devolver': capitalPreview,
            'pendiente_anterior': <Map<String, dynamic>>[],
          };
        } else if (path.endsWith('fn_fdi_crear_liquidacion')) {
          enviado = jsonDecode(request.body) as Map<String, dynamic>;
          body = {'status': 'ok'};
        } else {
          throw StateError('Petición no esperada: $path');
        }
        return http.Response(
          jsonEncode(body),
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        );
      }),
    );
  });

  tearDownAll(() => Supabase.instance.dispose());

  setUp(() {
    fallo = false;
    ordenes = 2;
    cuentas = true;
    capitalPreview = null;
    aportes = [];
    enviado = null;
  });

  Future<void> abrir(
    WidgetTester tester, {
    List<TotalesPorMonedaProducto> totales = const [],
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: FdiLiquidacionScreen(
          desde: DateTime(2026, 11, 1),
          hasta: DateTime(2026, 11, 7),
          totalesPorMoneda: totales,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> desplazar(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(
      finder,
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
  }

  const totalesCup = [
    TotalesPorMonedaProducto(
      moneda: 'CUP',
      ingresos: 200,
      costo: 100,
      ganancia: 100,
      cantidadBase: 2,
      utilidadCompleta: true,
    ),
  ];

  testWidgets('montos en columna y secciones de destino por moneda', (
    tester,
  ) async {
    await abrir(
      tester,
      totales: const [
        TotalesPorMonedaProducto(
          moneda: 'CUP',
          ingresos: 1500,
          costo: 900,
          ganancia: 600,
          cantidadBase: 10,
          utilidadCompleta: true,
        ),
        TotalesPorMonedaProducto(
          moneda: 'USD',
          ingresos: 25,
          costo: 11,
          ganancia: 14,
          cantidadBase: 10,
          utilidadCompleta: true,
        ),
      ],
    );
    expect(find.text('Venta'), findsWidgets);
    expect(find.text('Inversión'), findsWidgets);
    expect(find.text('Ganancia'), findsWidgets);
    expect(find.text('1,500.00 CUP'), findsOneWidget);
    expect(find.text('25.00 USD'), findsOneWidget);
    expect(find.text('Extraer inversión'), findsWidgets);
    expect(find.text('Parte al fondo'), findsWidgets);
    expect(find.text('A cuenta del fondo'), findsNothing);
    expect(find.text('A liquidación directa'), findsNothing);
    expect(find.text('A fondo de caja'), findsNothing);
    expect(find.text('Ya liquidado en este período'), findsOneWidget);
    expect(find.text('01/11/2026 – 03/11/2026 · 1 orden'), findsOneWidget);
    // Por moneda desde arriba: sin total CUP cruzado del encabezado.
    expect(find.text('80.00 CUP'), findsNothing);
    expect(find.text('12.00 USD'), findsOneWidget);
    expect(find.text('7.00 USD'), findsOneWidget);
    expect(find.text('5.00 USD'), findsOneWidget);
    expect(find.textContaining('777'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('envía monto_inversion y ganancia con default a liquidación', (
    tester,
  ) async {
    await abrir(tester, totales: totalesCup);
    expect(find.text('Ya liquidado en este período'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Siguiente'));
    await tester.pumpAndSettle();
    expect(find.text('Ya liquidado en este período'), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, 'Siguiente'));
    await tester.pumpAndSettle();
    await desplazar(tester, find.text('Repartir a partes iguales'));
    await tester.tap(find.text('Repartir a partes iguales'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Confirmar'));
    await tester.pumpAndSettle();
    expect(enviado?['p_repartir_igual'], true);
    expect(enviado?['p_tasa_validacion'], isNull);
    expect(find.text('Tasa a CUP'), findsNothing);
    final detalle = enviado?['p_detalle'] as Map?;
    expect(detalle, isNotNull);
    final pagos = detalle!['pagos'] as List;
    expect(pagos.single['moneda'], 'CUP');
    expect(pagos.single['monto_ganancia_retirada'], 100.0);
    expect(pagos.single['monto_inversion'], 100.0);
    // Inversión y ganancia van a la cuenta de cada inversor, no a una sola.
    final depCap = detalle['destinos_capital'] as List;
    var sumaInv = 0.0;
    final cuentasInv = <int>{};
    for (final d in depCap) {
      final depositos = (d as Map)['depositos'] as List?;
      expect(depositos, isNotNull);
      sumaInv += (depositos!.single as Map)['monto'] as num;
      cuentasInv.add(depositos.single['id_cuenta'] as int);
    }
    expect(sumaInv, closeTo(100, 0.01));
    expect(cuentasInv, {1, 2, 3});
    final depGan = detalle['destinos_ganancia'] as List;
    expect(depGan.length, 3);
    // Ganancia queda pendiente de pago; no se abona al saldo del fondo.
    expect(
      depGan.every((d) => (d as Map)['destino'] == 'efectivo'),
      isTrue,
    );
    expect(find.text('Crear liquidación'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reparto mixto de inversión valida la suma', (tester) async {
    await abrir(tester, totales: totalesCup);
    await desplazar(tester, find.text('Extraer inversión'));
    await tester.tap(find.text('Extraer inversión'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, 'Cantidad a extraer'), '60');
    await tester.pumpAndSettle();
    expect(find.textContaining('No puede pasar'), findsNothing);

    await tester.tap(find.widgetWithText(FilledButton, 'Siguiente'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Siguiente'));
    await tester.pumpAndSettle();
    await desplazar(tester, find.text('Repartir a partes iguales'));
    await tester.tap(find.text('Repartir a partes iguales'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Confirmar'));
    await tester.pumpAndSettle();
    final detalle = enviado?['p_detalle'] as Map?;
    expect(detalle, isNotNull);
    final pagos = detalle!['pagos'] as List;
    expect(pagos.single['monto_inversion'], 40.0);
    expect(pagos.single['monto_ganancia_retirada'], 100.0);
    final depCap = detalle['destinos_capital'] as List;
    var sumaInv = 0.0;
    for (final d in depCap) {
      final depositos = (d as Map)['depositos'] as List?;
      if (depositos == null) continue;
      for (final linea in depositos) {
        sumaInv += (linea as Map)['monto'] as num;
      }
    }
    expect(sumaInv, closeTo(40, 0.01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('la ganancia que entra al fondo se reparte entre inversores', (
    tester,
  ) async {
    await abrir(tester, totales: totalesCup);
    await desplazar(tester, find.text('Parte al fondo'));
    await tester.tap(find.text('Parte al fondo'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Monto que entra al fondo'),
      '70',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilledButton, 'Siguiente'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Siguiente'));
    await tester.pumpAndSettle();
    expect(find.text('Ganancia que entra al fondo'), findsOneWidget);
    expect(find.text('33.34'), findsOneWidget);
    expect(find.text('23.34'), findsOneWidget);
    await desplazar(tester, find.text('Repartir a partes iguales'));
    await tester.tap(find.text('Repartir a partes iguales'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Confirmar'));
    await tester.pumpAndSettle();
    final detalle = enviado?['p_detalle'] as Map?;
    expect(detalle, isNotNull);
    final pagos = detalle!['pagos'] as List?;
    expect(pagos, isNotNull);
    expect(pagos!.single['monto_ganancia_retirada'], 30.0);
    expect(pagos.single['monto_inversion'], 100.0);
    final destinos = detalle['destinos_ganancia'] as List;
    var suma = 0.0;
    final cuentas = <int>{};
    for (final destino in destinos) {
      final fondo = (destino as Map)['fondo'] as List?;
      expect(fondo, isNotNull);
      final linea = fondo!.single as Map;
      suma += (linea['monto'] as num).toDouble();
      cuentas.add(linea['id_cuenta'] as int);
    }
    expect(suma, closeTo(70, 0.001));
    expect(cuentas, {1, 2, 3});
    // La inversión también se reparte por cuenta de cada inversor.
    final cap = detalle['destinos_capital'] as List;
    var sumaInv = 0.0;
    for (final d in cap) {
      final depositos = (d as Map)['depositos'] as List?;
      expect(depositos, isNotNull);
      sumaInv += (depositos!.single as Map)['monto'] as num;
    }
    expect(sumaInv, closeTo(100, 0.01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('permite reintentar la carga y explica la falta de cuenta', (
    tester,
  ) async {
    fallo = true;
    await abrir(tester);
    expect(
      find.text('No se pudieron cargar los datos de la liquidación.'),
      findsOneWidget,
    );
    fallo = false;
    cuentas = false;
    await tester.tap(find.text('Reintentar'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Siguiente'));
    await tester.pumpAndSettle();
    expect(find.text('Paso 2 de 3 · A dónde va la inversión'), findsOneWidget);
    expect(find.text('Crear cuenta'), findsWidgets);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reparte la inversión por inversor y convierte el faltante', (
    tester,
  ) async {
    capitalPreview = [
      {
        'id_inversor': 1,
        'nombre': 'Inversor 1',
        'moneda': 'USD',
        'monto': 60,
      },
      {
        'id_inversor': 2,
        'nombre': 'Inversor 2',
        'moneda': 'USD',
        'monto': 40,
      },
    ];
    await abrir(tester, totales: totalesCup);
    expect(find.text('Paso 1 de 3 · Hacia dónde va cada concepto'), findsOneWidget);
    expect(find.text('Capital atribuido por inversor'), findsOneWidget);
    expect(find.text('60%'), findsOneWidget);
    expect(find.text('40%'), findsOneWidget);
    expect(find.text('60.00 USD'), findsOneWidget);
    expect(find.text('Extraer inversión'), findsWidgets);
    expect(find.text('A cuenta del fondo'), findsNothing);
    final fila = find.byKey(const ValueKey('extraer-1-USD'));
    await desplazar(tester, fila);
    await tester.tap(
      find.descendant(of: fila, matching: find.text('Extraer inversión')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(of: fila, matching: find.byType(TextFormField)),
      '25',
    );
    await tester.pumpAndSettle();
    expect(find.text('Queda en el fondo: 35.00 USD'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Siguiente'));
    await tester.pumpAndSettle();
    expect(find.text('Inversión por inversor'), findsOneWidget);
    expect(find.text('Inversor 1 · 60%'), findsOneWidget);
    expect(find.text('Inversor 2 · 40%'), findsOneWidget);
    expect(find.text('60.00 USD'), findsOneWidget);
    expect(find.text('Faltan 100.00 USD.'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField).first, '1');
    await tester.pumpAndSettle();
    expect(
      find.text('Se convierten 100.00 USD desde 100.00 CUP.'),
      findsOneWidget,
    );
    expect(find.text('60% de la inversión · 60.00 USD'), findsOneWidget);
    expect(find.text('40% de la inversión · 40.00 USD'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Siguiente'));
    await tester.pumpAndSettle();
    await desplazar(tester, find.text('Repartir a partes iguales'));
    await tester.tap(find.text('Repartir a partes iguales'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Confirmar'));
    await tester.pumpAndSettle();

    final detalle = enviado?['p_detalle'] as Map<String, dynamic>?;
    expect(detalle, isNotNull);
    final pagos = detalle!['pagos'] as List;
    expect(pagos.single['monto_inversion'], 0.0);
    final destinos = detalle['destinos_capital'] as List;
    final uno = destinos.cast<Map>().firstWhere((d) => d['id_inversor'] == 1);
    final cob = (uno['coberturas'] as List).single as Map;
    expect(cob['moneda'], 'USD');
    expect(cob['monto_extraer'], 25.0);
    expect(cob['en_original'], 0.0);
    expect(cob['moneda_entrega'], 'CUP');
    expect(cob['tasa'], 1.0);
    expect(cob['monto_entrega'], 60.0);
    final dos = destinos.cast<Map>().firstWhere((d) => d['id_inversor'] == 2);
    final cob2 = (dos['coberturas'] as List).single as Map;
    expect(dos['destino'], 'cuenta');
    expect(dos['id_cuenta'], 2);
    expect(cob2['monto_entrega'], 40.0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'en el paso 1 muestra % e importes por inversor según aportes',
    (tester) async {
      aportes = [
        {
          'id_inversor': 1,
          'moneda': 'USD',
          'monto': 60,
          'monto_eq_total': 60,
          'estado': 'aportado',
        },
        {
          'id_inversor': 2,
          'moneda': 'USD',
          'monto': 40,
          'monto_eq_total': 40,
          'estado': 'aportado',
        },
      ];
      await abrir(tester, totales: totalesCup);
      expect(find.text('Inversor 1'), findsWidgets);
      expect(find.text('Inversor 2'), findsWidgets);
      expect(find.text('60%'), findsWidgets);
      expect(find.text('40%'), findsWidgets);
      expect(find.text('60.00 CUP'), findsWidgets);
      expect(find.text('Extraer inversión'), findsWidgets);
      expect(find.text('Va a salir para cada uno'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'en el paso 1 el % de aportes es el mismo en CUP y USD',
    (tester) async {
      aportes = [
        {
          'id_inversor': 1,
          'moneda': 'CUP',
          'monto': 4390,
          'monto_eq_total': 4390,
          'estado': 'aportado',
        },
        {
          'id_inversor': 2,
          'moneda': 'CUP',
          'monto': 2867,
          'monto_eq_total': 2867,
          'estado': 'aportado',
        },
        {
          'id_inversor': 3,
          'moneda': 'CUP',
          'monto': 2743,
          'monto_eq_total': 2743,
          'estado': 'aportado',
        },
      ];
      await abrir(
        tester,
        totales: const [
          TotalesPorMonedaProducto(
            moneda: 'CUP',
            ingresos: 25925,
            costo: 20570,
            ganancia: 5355,
            cantidadBase: 1,
            utilidadCompleta: true,
          ),
          TotalesPorMonedaProducto(
            moneda: 'USD',
            ingresos: 27.5,
            costo: 22,
            ganancia: 5.5,
            cantidadBase: 1,
            utilidadCompleta: true,
          ),
        ],
      );
      // Mismo % en ambas tarjetas (2 cards × 1 vez cada % en filas + resumen).
      expect(find.text('43.90%'), findsWidgets);
      expect(find.text('28.67%'), findsWidgets);
      expect(find.text('27.43%'), findsWidgets);
      expect(find.text('43.91%'), findsNothing);
      expect(find.text('Inversor 1'), findsWidgets);
      expect(find.text('Extraer inversión'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'con capital FIFO el paso 1 muestra Extraer inversión por inversor',
    (tester) async {
      capitalPreview = [
        {
          'id_inversor': 1,
          'nombre': 'Inversor 1',
          'moneda': 'CUP',
          'monto': 60,
        },
        {
          'id_inversor': 2,
          'nombre': 'Inversor 2',
          'moneda': 'CUP',
          'monto': 40,
        },
      ];
      await abrir(tester, totales: totalesCup);
      expect(find.text('Extraer inversión'), findsWidgets);
      expect(find.text('60%'), findsWidgets);
      expect(find.text('40%'), findsWidgets);
      expect(find.text('60.00 CUP'), findsWidgets);
      expect(find.text('Va a salir para cada uno'), findsOneWidget);
      expect(find.text('Inversor 1'), findsWidgets);
      expect(find.text('Inversor 2'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('informa cuando no quedan órdenes por liquidar', (tester) async {
    ordenes = 0;
    await abrir(tester);
    expect(
      find.text('Ya está liquidado todo lo de este período.'),
      findsOneWidget,
    );
    expect(find.text('Ya liquidado en este período'), findsOneWidget);
    expect(find.text('01/11/2026 – 03/11/2026 · 1 orden'), findsOneWidget);
    expect(find.text('Vendido'), findsWidgets);
    expect(find.text('Ganancia'), findsWidgets);
    expect(find.text('A cuenta del fondo'), findsNothing);
    expect(find.text('A liquidación directa'), findsNothing);
    expect(find.textContaining('777'), findsNothing);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Siguiente'))
          .onPressed,
      isNull,
    );
    expect(tester.takeException(), isNull);
  });
}
