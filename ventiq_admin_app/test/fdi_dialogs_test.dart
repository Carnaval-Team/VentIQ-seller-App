import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/models/fondo_inversion.dart';
import 'package:ventiq_admin_app/widgets/fdi_inversor_dialog.dart';
import 'package:ventiq_admin_app/widgets/fdi_liquidacion_detalle_dialog.dart';

Future<void> abrir(WidgetTester tester, Widget dialog) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                showDialog<void>(context: context, builder: (_) => dialog),
            child: const Text('Abrir'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Abrir'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('cancelar con el campo enfocado permite cerrar y reabrir', (
    tester,
  ) async {
    await abrir(tester, const FdiInversorDialog());
    await tester.enterText(find.byType(TextFormField).first, 'Ana');
    await tester.tap(find.text('Cancelar'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();
    expect(find.text('Nuevo inversor'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Abrir'));
    await tester.pumpAndSettle();
    expect(find.text('Nuevo inversor'), findsOneWidget);
    expect(find.text('Ana'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('conserva el texto al cambiar el estado activo y valida', (
    tester,
  ) async {
    await abrir(tester, const FdiInversorDialog());
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    expect(find.text('Indique el nombre'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField).first, 'Ana');
    await tester.enterText(find.byType(TextFormField).last, '33,3333');
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    expect(find.text('Ana'), findsOneWidget);
    expect(find.text('33,3333'), findsOneWidget);
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    expect(find.text('Nuevo inversor'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  final liquidacion = FdiLiquidacion(
    id: 7,
    fechaDesde: DateTime(2026, 11, 1),
    fechaHasta: DateTime(2026, 11, 7),
    modoFiltro: 'todas',
    ventaTotal: 20,
    costoTotal: 10,
    gananciaReporte: 10,
    cuentaDestino: 'Caja',
    conceptoDestino: 'Fondo',
    cantidadOrdenes: 2,
    detalle: const [
      {
        'id_medio_pago': 1,
        'moneda': 'CUP',
        'monto_vendido': 20,
        'monto_inversion': 10,
        'monto_ganancia_retirada': 10,
      },
    ],
  );

  test('agrupa capital y ganancia por inversor y moneda', () {
    final cards = agruparLiquidacionInversores(
      capital: [
        {
          'id_inversor': 1,
          'nombre_snapshot': 'Ana',
          'moneda': 'CUP',
          'monto': 100,
        },
        {
          'id_inversor': 1,
          'nombre_snapshot': 'Ana',
          'moneda': 'USD',
          'monto': 5,
        },
        {
          'id_inversor': 2,
          'nombre_snapshot': 'Luis',
          'moneda': 'CUP',
          'monto': 50,
        },
      ],
      ganancia: [
        {
          'id_inversor': 1,
          'nombre_snapshot': 'Ana',
          'porcentaje_snapshot': 50,
          'moneda': 'CUP',
          'monto': 30,
        },
        {
          'id_inversor': 2,
          'nombre_snapshot': 'Luis',
          'porcentaje_snapshot': 50,
          'moneda': 'CUP',
          'monto': 20,
        },
      ],
    );
    expect(cards.map((c) => c.nombre).toList(), ['Ana', 'Luis']);
    expect(cards[0].inversion['CUP'], 100);
    expect(cards[0].inversion['USD'], 5);
    expect(cards[0].ganancia['CUP'], 30);
    expect(cards[0].porcentaje, 50);
    expect(cards[1].inversion['CUP'], 50);
    expect(cards[1].ganancia['CUP'], 20);
  });

  testWidgets('muestra cards por inversor con inversión y ganancia', (
    tester,
  ) async {
    await abrir(
      tester,
      FdiLiquidacionDetalleDialog(
        liquidacion: liquidacion,
        cargarDistribucion: () async => (
          capital: [
            {
              'id_inversor': 1,
              'nombre_snapshot': 'Ana',
              'moneda': 'CUP',
              'monto': 6,
            },
            {
              'id_inversor': 2,
              'nombre_snapshot': 'Luis',
              'moneda': 'CUP',
              'monto': 4,
            },
          ],
          ganancia: [
            {
              'id_inversor': 1,
              'nombre_snapshot': 'Ana',
              'porcentaje_snapshot': 50,
              'moneda': 'CUP',
              'monto': 7,
            },
            {
              'id_inversor': 2,
              'nombre_snapshot': 'Luis',
              'porcentaje_snapshot': 50,
              'moneda': 'CUP',
              'monto': 3,
            },
          ],
        ),
      ),
    );
    expect(find.text('Liquidación #7'), findsOneWidget);
    expect(find.text('Destino'), findsNothing);
    expect(find.textContaining('Caja'), findsNothing);
    expect(find.text('Por inversor'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Luis · 50%'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Ana · 50%'), findsOneWidget);
    expect(find.text('6 CUP'), findsOneWidget);
    expect(find.text('7 CUP'), findsOneWidget);
    expect(find.text('4 CUP'), findsOneWidget);
    expect(find.text('3 CUP'), findsOneWidget);
    expect(find.text('Inversión'), findsWidgets);
    expect(find.text('Ganancia'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('permite reintentar si falla la distribución', (tester) async {
    var intentos = 0;
    await abrir(
      tester,
      FdiLiquidacionDetalleDialog(
        liquidacion: liquidacion,
        cargarDistribucion: () async {
          if (intentos++ == 0) throw Exception('Sin conexión');
          return (capital: <Map<String, dynamic>>[], ganancia: <Map<String, dynamic>>[]);
        },
      ),
    );
    await tester.scrollUntilVisible(
      find.text('Reintentar'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Reintentar'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('no tiene capital ni ganancia'),
      findsOneWidget,
    );
    expect(intentos, 2);
    expect(tester.takeException(), isNull);
  });
}
