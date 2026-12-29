import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/models/pendientes.dart';
import 'package:ventiq_admin_app/screens/fondo_inversion/fondo_resumen_tab.dart';
import 'package:ventiq_admin_app/screens/fondo_inversion/resumen_calculos.dart';
import 'package:ventiq_admin_app/screens/fondo_inversion/resumen_graficos.dart';
import 'package:ventiq_admin_app/screens/fondo_inversion/resumen_widgets.dart';

/// Smoke de los widgets del resumen a 390 px: caza overflows y el assert de
/// `BoxDecoration` con borde asimétrico (que `dart analyze` no ve).
void main() {
  Widget envolver(Widget child) => MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: Padding(padding: const EdgeInsets.all(12), child: child),
      ),
    ),
  );

  void fijarMovil(WidgetTester tester) {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('KPI card no desborda ni rompe el BoxDecoration', (tester) async {
    fijarMovil(tester);
    await tester.pumpWidget(
      envolver(
        Column(
          children: [
            ResumenKpiCard(
              label: 'Disponible del fondo',
              value: '435.74',
              valorMoneda: 'USD',
              subtitle: '0.00 USD reservado · 2 cuentas',
              icon: Icons.savings_outlined,
              accent: Colors.green,
              compact: true,
            ),
            const SizedBox(height: 12),
            ResumenKpiCard(
              label: 'Pendiente de recibir',
              value: '3 compras',
              subtitle: 'USD 12,480.00',
              icon: Icons.hourglass_bottom,
              accent: Colors.orange,
              compact: true,
              onTap: () {},
            ),
            const SizedBox(height: 12),
            ResumenKpiCard(
              label: 'Facturas por recibir',
              value: '—',
              icon: Icons.receipt_long,
              accent: Colors.blue,
              compact: true,
              error: 'PGRST202: function not found',
              onReintentar: () {},
            ),
          ],
        ),
      ),
    );

    expect(tester.takeException(), isNull);
  });

  testWidgets('acciones rápidas con badge no desbordan', (tester) async {
    fijarMovil(tester);
    await tester.pumpWidget(
      envolver(
        Column(
          children: [
            ResumenQuickAction(
              label: 'Pendientes de recepción',
              icon: Icons.hourglass_bottom,
              color: Colors.orange,
              badge: 12,
              compact: true,
              onTap: () {},
            ),
            const SizedBox(height: 10),
            ResumenQuickAction(
              label: 'Compras',
              icon: Icons.shopping_cart_outlined,
              color: Colors.blue,
              badge: 128,
              compact: true,
              onTap: () {},
            ),
          ],
        ),
      ),
    );

    expect(tester.takeException(), isNull);
  });

  testWidgets('tabla de pendientes se desplaza en horizontal, no desborda', (
    tester,
  ) async {
    fijarMovil(tester);
    const fila = PendienteCompra(
      idCompra: 1,
      numeroCompra: 1042,
      proveedor: 'Proveedor con un nombre bastante largo para probar elipsis',
      moneda: 'USD',
      diasAntiguedad: 20,
      diasSinMovimiento: 18,
      pedido: 100,
      recibido: 40,
      montoTotal: 1000,
      montoPendiente: 600,
    );

    await tester.pumpWidget(
      envolver(
        const ResumenTablaPendientes(filas: [fila], compact: true),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('#1042'), findsOneWidget);
    expect(find.text('18 días'), findsOneWidget);
  });

  testWidgets('sección vacía usa un estado, no un cero', (tester) async {
    fijarMovil(tester);
    await tester.pumpWidget(
      envolver(
        const ResumenSeccion(
          titulo: 'Pendientes más antiguos',
          subtitulo: 'Lo pedido que lleva más días sin movimiento',
          compact: true,
          child: ResumenEstado(texto: 'Nada pendiente de recibir', alto: 56),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Nada pendiente de recibir'), findsOneWidget);
  });

  testWidgets('los tres gráficos pintan con datos reales sin desbordar', (
    tester,
  ) async {
    fijarMovil(tester);
    await tester.pumpWidget(
      envolver(
        Column(
          children: [
            const ResumenGraficoEstados(
              estados: [
                EstadoCompras(
                  estado: 'completada',
                  moneda: 'USD',
                  compras: 2,
                  facturado: 57000,
                  pagado: 47000,
                ),
                EstadoCompras(
                  estado: 'cancelada',
                  moneda: 'USD',
                  compras: 1,
                  facturado: 10000,
                  pagado: 0,
                ),
              ],
              moneda: 'USD',
            ),
            const SizedBox(height: 12),
            const ResumenGraficoSaldo(
              porciones: [
                PorcionFondo(
                  etiqueta: 'Principal · Efectivo',
                  moneda: 'USD',
                  valor: 363.12,
                ),
                PorcionFondo(
                  etiqueta: 'Principal · Transferencia',
                  moneda: 'USD',
                  valor: 72.62,
                ),
              ],
              moneda: 'USD',
              compact: true,
            ),
            const SizedBox(height: 12),
            ResumenGraficoFlujo(
              puntos: [
                PuntoFlujo(DateTime(2026, 12, 1), 120),
                PuntoFlujo(DateTime(2026, 12, 3), -40),
                PuntoFlujo(DateTime(2026, 12, 8), 435.74),
              ],
              moneda: 'USD',
            ),
          ],
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('Facturado'), findsOneWidget);
    expect(find.text('Pagado'), findsOneWidget);
  });

  testWidgets('los gráficos sin datos muestran estado, no un cero', (
    tester,
  ) async {
    fijarMovil(tester);
    await tester.pumpWidget(
      envolver(
        Column(
          children: [
            const ResumenGraficoEstados(estados: [], moneda: ''),
            const ResumenGraficoSaldo(porciones: [], moneda: ''),
            ResumenGraficoFlujo(
              puntos: [PuntoFlujo(DateTime(2026, 12, 1), 10)],
              moneda: 'USD',
            ),
          ],
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Sin compras en el período'), findsOneWidget);
    expect(find.text('Sin saldo por cuenta'), findsOneWidget);
    expect(
      find.text('Sin movimientos suficientes para ver la tendencia'),
      findsOneWidget,
    );
  });

  test('el tab del resumen compila y es un widget', () {
    // Referenciar el tipo compila `fondo_resumen_tab.dart` sin montar Supabase.
    expect(FondoResumenTab, isNotNull);
  });

  test('cifraMoneda separa miles con espacio, no con coma', () {
    expect(cifraMoneda(1234.5), '1 234.50');
    expect(cifraMoneda(10000), '10 000.00');
    expect(cifraMoneda(1234567.89), '1 234 567.89');
    expect(cifraMoneda(-50.5), '-50.50');
  });

  testWidgets('Disponible con varias monedas pinta cada monto, no «N monedas»', (
    tester,
  ) async {
    fijarMovil(tester);
    var toques = 0;
    await tester.pumpWidget(
      envolver(
        ResumenKpiCard(
          label: 'Disponible del fondo',
          value: '487.50 USD\n10 000.00 CUP',
          subtitle: '12.50 USD reservado · 2 cuentas',
          icon: Icons.savings_outlined,
          accent: Colors.green,
          compact: true,
          onTap: () => toques++,
        ),
      ),
    );

    expect(find.text('487.50 USD\n10 000.00 CUP'), findsOneWidget);
    expect(find.textContaining('monedas'), findsNothing);
    await tester.tap(find.byType(ResumenKpiCard));
    expect(toques, 1);
    expect(tester.takeException(), isNull);
  });

  test('resumen: KPIs antes que acciones y Disponible navega a Saldos', () {
    final src = File(
      'lib/screens/fondo_inversion/fondo_resumen_tab.dart',
    ).readAsStringSync();
    final kpis = src.indexOf('_kpis(compact)');
    final acciones = src.indexOf('_accionesRapidas(compact)');
    expect(kpis, greaterThan(0));
    expect(acciones, greaterThan(0));
    expect(kpis, lessThan(acciones));
    expect(src, contains('onIrASaldos'));
    expect(src, contains('onTap: widget.onIrASaldos'));
    expect(src, contains('_cardInversiones(compact)'));
    expect(src.indexOf('_cardInversiones(compact)'), lessThan(acciones));
  });
}
