import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/models/fdi_inversiones.dart';
import 'package:ventiq_admin_app/screens/fondo_inversion/fondo_inversiones_tab.dart';
import 'package:ventiq_admin_app/screens/fondo_inversion/resumen_widgets.dart';

void main() {
  test('el resumen separa compras e inventario y no cruza monedas', () {
    final datos = FdiInversionesResumen.fromJson({
      'totales': [
        {
          'moneda': 'USD',
          'compras': 100,
          'inventario': 40,
          'total': 140,
        },
        {
          'moneda': 'CUP',
          'compras': 2500,
          'inventario': 0,
          'total': 2500,
        },
      ],
      'inversores': [
        {
          'id_inversor': 7,
          'nombre': 'Ana',
          'moneda': 'USD',
          'compras': 60,
          'inventario': 40,
          'total': 100,
        },
      ],
      'compras': [
        {
          'inversor': 'Ana',
          'numero_compra': 12,
          'proveedor': 'Sur',
          'producto': 'Aceite',
          'cantidad_pendiente': 3,
          'moneda': 'USD',
          'monto': 60,
        },
      ],
      'inventario': [
        {
          'inversor': 'Ana',
          'numero_compra': 12,
          'producto': 'Aceite',
          'cantidad': 2,
          'costo_real': 20,
          'moneda': 'USD',
          'monto': 40,
        },
      ],
    });

    expect(datos.totales, hasLength(2));
    expect(datos.totales.first.total, 140);
    expect(datos.inversores.single.nombre, 'Ana');
    expect(datos.compras.single.monto, 60);
    expect(datos.inventario.single.costoReal, 20);
    expect(datos.vacio, isFalse);
  });

  testWidgets('el card de Inversiones pinta el total y cada inversor', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ResumenKpiCard(
            label: 'Inversiones',
            value: '140.00',
            valorMoneda: 'USD',
            subtitle: 'Compras 100.00 · Inventario 40.00 USD',
            icon: Icons.account_balance_outlined,
            accent: Colors.blue,
            compact: true,
            footer: Text('Ana  100.00 USD'),
          ),
        ),
      ),
    );

    expect(find.text('INVERSIONES'), findsOneWidget);
    expect(find.text('140.00'), findsOneWidget);
    expect(find.text('Ana  100.00 USD'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('el resumen pide Inversiones y el dashboard general dice Movimientos', () {
    final resumen = File(
      'lib/screens/fondo_inversion/fondo_resumen_tab.dart',
    ).readAsStringSync();
    final pantalla = File(
      'lib/screens/fondo_inversion_screen.dart',
    ).readAsStringSync();
    final dashboard = File(
      'lib/screens/dashboard_web_screen.dart',
    ).readAsStringSync();

    expect(resumen, contains("label: 'Inversiones'"));
    expect(resumen, contains('inversionesResumen'));
    expect(resumen, contains('onIrAInversiones'));
    expect(pantalla, contains("Tab(text: 'Inversiones')"));
    expect(pantalla, contains('TabController(length: 8'));
    expect(pantalla, contains('FondoInversionesTab'));
    expect(dashboard, contains("label: 'Movimientos'"));
    expect(dashboard, isNot(contains("label: 'Órdenes'")));
    expect(FondoInversionesTab, isNotNull);
  });
}
