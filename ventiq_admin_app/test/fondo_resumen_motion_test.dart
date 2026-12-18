// Movimiento del resumen del Fondo de Inversión (Fase 5 del plan).
//
// Lo que se congela aquí:
//  1. `ResumenKpiCard` cuenta su cifra con `CountUp` y llega al texto exacto.
//  2. La tarjeta es una `AnimatedSurface` (hover + press del kit).
//  3. `ResumenSeccion` solo se revela cuando recibe `revealIndex`.
//  4. `ResumenTablaPendientes` escalona sus filas con tope de seis.
//  5. Los tres gráficos se dibujan con `ChartReveal` (`valor * t`) y sin la
//     animación implícita de `fl_chart` encima: una sola, no dos.
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/models/pendientes.dart';
import 'package:ventiq_admin_app/screens/fondo_inversion/resumen_calculos.dart';
import 'package:ventiq_admin_app/screens/fondo_inversion/resumen_graficos.dart';
import 'package:ventiq_admin_app/screens/fondo_inversion/resumen_widgets.dart';
import 'package:ventiq_admin_app/widgets/motion/motion.dart';

Widget _app(Widget child, {bool reducir = false}) {
  return MaterialApp(
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(disableAnimations: reducir),
        child: Scaffold(
          body: Center(child: SingleChildScrollView(child: child)),
        ),
      ),
    ),
  );
}

/// Barras del gráfico de estados tal como están pintadas en este frame.
double _barraFacturada(WidgetTester tester, {int grupo = 0}) {
  final chart = tester.widget<BarChart>(find.byType(BarChart));
  return chart.data.barGroups[grupo].barRods.first.toY;
}

double _radioDona(WidgetTester tester, {int seccion = 0}) {
  final chart = tester.widget<PieChart>(find.byType(PieChart));
  return chart.data.sections[seccion].radius;
}

List<double> _flujoPintado(WidgetTester tester) {
  final chart = tester.widget<LineChart>(find.byType(LineChart));
  return chart.data.lineBarsData.first.spots.map((s) => s.y).toList();
}

const List<EstadoCompras> _estados = <EstadoCompras>[
  EstadoCompras(
    estado: 'creada',
    moneda: 'USD',
    compras: 2,
    facturado: 100,
    pagado: 40,
  ),
  EstadoCompras(
    estado: 'recibida',
    moneda: 'USD',
    compras: 1,
    facturado: 220,
    pagado: 220,
  ),
];

const List<PorcionFondo> _porciones = <PorcionFondo>[
  PorcionFondo(etiqueta: 'Principal · Efectivo', moneda: 'USD', valor: 300),
  PorcionFondo(etiqueta: 'Caja chica · Transferencia', moneda: 'USD', valor: 120),
];

List<PuntoFlujo> _puntosFlujo() => <PuntoFlujo>[
  PuntoFlujo(DateTime(2026, 1, 1), 40),
  PuntoFlujo(DateTime(2026, 1, 2), -15),
  PuntoFlujo(DateTime(2026, 1, 3), 65),
];

void main() {
  group('ResumenKpiCard', () {
    testWidgets('cuenta la cifra y aterriza en el texto exacto', (tester) async {
      await tester.pumpWidget(
        _app(
          ResumenKpiCard(
            label: 'Disponible del fondo',
            value: cifraMoneda(1234.5),
            valor: 1234.5,
            formato: cifraMoneda,
            icon: Icons.savings_outlined,
            accent: Colors.green,
          ),
        ),
      );

      expect(find.byType(CountUp), findsOneWidget);
      expect(find.text('0.00'), findsOneWidget);

      await tester.pump(MotionTokens.count);
      expect(find.text('1 234.50'), findsOneWidget);
    });

    testWidgets('con movimiento reducido pinta el valor final sin contar', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          ResumenKpiCard(
            label: 'Ganancia del período',
            value: cifraMoneda(875),
            valor: 875,
            formato: cifraMoneda,
            icon: Icons.trending_up,
            accent: Colors.blue,
            valorMoneda: 'CUP',
          ),
          reducir: true,
        ),
      );

      expect(find.text('875.00'), findsOneWidget);
      expect(find.text('0.00'), findsNothing);
    });

    testWidgets('sin número que contar pinta el texto tal cual', (tester) async {
      await tester.pumpWidget(
        _app(
          const ResumenKpiCard(
            label: 'Disponible del fondo',
            value: kSinDato,
            icon: Icons.savings_outlined,
            accent: Colors.green,
          ),
        ),
      );

      expect(find.text(kSinDato), findsOneWidget);
      expect(find.byType(CountUp), findsNothing);
    });

    testWidgets('la tarjeta es una superficie animada del kit', (tester) async {
      await tester.pumpWidget(
        _app(
          const ResumenKpiCard(
            label: 'Pendiente de recibir',
            value: '4 compras',
            icon: Icons.hourglass_bottom,
            accent: Colors.orange,
          ),
        ),
      );

      expect(find.byType(AnimatedSurface), findsOneWidget);
      // El acento sigue siendo un hijo de la caja, no un `Border` asimétrico.
      expect(
        find.descendant(
          of: find.byType(ResumenKpiCard),
          matching: find.byType(Container),
        ),
        findsWidgets,
      );
    });
  });

  group('ResumenQuickAction', () {
    testWidgets('responde al ratón y al press del kit', (tester) async {
      await tester.pumpWidget(
        _app(
          SizedBox(
            width: 240,
            child: ResumenQuickAction(
              label: 'Compras',
              icon: Icons.shopping_cart_outlined,
              color: Colors.blue,
              onTap: () {},
            ),
          ),
        ),
      );

      expect(find.byType(AnimatedSurface), findsOneWidget);

      final decoracion = tester.widget<Container>(
        find
            .descendant(
              of: find.byType(AnimatedSurface),
              matching: find.byType(Container),
            )
            .first,
      );
      final reposo =
          (decoracion.decoration! as BoxDecoration).boxShadow!.first.blurRadius;
      expect(reposo, 3);

      final raton = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await raton.addPointer(location: Offset.zero);
      addTearDown(raton.removePointer);
      await tester.pump();
      await raton.moveTo(tester.getCenter(find.byType(ResumenQuickAction)));
      await tester.pump();
      await tester.pump(MotionTokens.hover);

      final encima =
          (tester
                  .widget<Container>(
                    find
                        .descendant(
                          of: find.byType(AnimatedSurface),
                          matching: find.byType(Container),
                        )
                        .first,
                  )
                  .decoration!
              as BoxDecoration)
              .boxShadow!
              .first
              .blurRadius;
      expect(encima, greaterThan(reposo));
    });
  });

  group('ResumenSeccion', () {
    testWidgets('solo se envuelve en Reveal cuando recibe revealIndex', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          const RevealGroup(
            count: 2,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ResumenSeccion(
                  titulo: 'Con entrada',
                  revealIndex: 0,
                  child: Text('uno'),
                ),
                ResumenSeccion(titulo: 'Sin entrada', child: Text('dos')),
              ],
            ),
          ),
        ),
      );

      expect(find.byType(Reveal), findsOneWidget);
      expect(find.byType(ResumenSeccion), findsNWidgets(2));
      // El llamador que no pasa índice sigue viendo su contenido.
      expect(find.text('dos'), findsOneWidget);

      await tester.pump(MotionTokens.reveal + MotionTokens.staggerCap);
      final fade = tester.widget<FadeTransition>(
        find.descendant(
          of: find.byType(RevealGroup),
          matching: find.byType(FadeTransition),
        ),
      );
      expect(fade.opacity.value, 1);
    });
  });

  group('ResumenTablaPendientes', () {
    testWidgets('escalona sus filas con tope de seis', (tester) async {
      final filas = <PendienteCompra>[
        for (var i = 0; i < 9; i++)
          PendienteCompra(
            idCompra: i,
            numeroCompra: 100 + i,
            proveedor: 'Proveedor $i',
            diasSinMovimiento: 30 - i,
            montoTotal: 100,
            montoPendiente: 40,
          ),
      ];

      await tester.pumpWidget(
        _app(SizedBox(width: 900, child: ResumenTablaPendientes(filas: filas))),
      );

      final revelados = tester
          .widgetList<Reveal>(
            find.descendant(
              of: find.byType(ResumenTablaPendientes),
              matching: find.byType(Reveal),
            ),
          )
          .map((r) => r.index)
          .toList();

      expect(revelados.length, 9);
      // De la sexta fila en adelante todas comparten retardo: una tabla de
      // cuarenta filas no se convierte en una cascada de dos segundos.
      expect(revelados, <int>[0, 1, 2, 3, 4, 5, 5, 5, 5]);
    });
  });

  group('gráficos', () {
    testWidgets('el de estados dibuja las barras de 0 a su valor', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          SizedBox(
            width: 600,
            child: ResumenGraficoEstados(estados: _estados, moneda: 'USD'),
          ),
        ),
      );

      expect(find.byType(ChartReveal), findsOneWidget);
      expect(_barraFacturada(tester), 0);

      await tester.pump(MotionTokens.chart);
      expect(_barraFacturada(tester), 100);
      expect(_barraFacturada(tester, grupo: 1), 220);

      // Sin doble animación: el retarget implícito de `fl_chart` está apagado.
      expect(
        tester.widget<BarChart>(find.byType(BarChart)).duration,
        Duration.zero,
      );
    });

    testWidgets('la dona de saldos crece el anillo desde el centro', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          SizedBox(
            width: 600,
            child: ResumenGraficoSaldo(porciones: _porciones, moneda: 'USD'),
          ),
        ),
      );

      expect(find.byType(ChartReveal), findsOneWidget);
      expect(_radioDona(tester), 0);

      await tester.pump(MotionTokens.chart);
      expect(_radioDona(tester), 26);

      expect(
        tester.widget<PieChart>(find.byType(PieChart)).duration,
        Duration.zero,
      );
    });

    testWidgets('el de flujo traza los puntos de 0 a su neto', (tester) async {
      await tester.pumpWidget(
        _app(
          SizedBox(
            width: 600,
            child: ResumenGraficoFlujo(puntos: _puntosFlujo(), moneda: 'USD'),
          ),
        ),
      );

      expect(find.byType(ChartReveal), findsOneWidget);
      expect(_flujoPintado(tester), <double>[0, 0, 0]);

      await tester.pump(MotionTokens.chart);
      expect(_flujoPintado(tester), <double>[40, -15, 65]);

      expect(
        tester.widget<LineChart>(find.byType(LineChart)).duration,
        Duration.zero,
      );
    });

    testWidgets('con movimiento reducido los tres gráficos ya están '
        'completos en el primer frame', (tester) async {
      await tester.pumpWidget(
        _app(
          SizedBox(
            width: 600,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ResumenGraficoEstados(estados: _estados, moneda: 'USD'),
                ResumenGraficoSaldo(porciones: _porciones, moneda: 'USD'),
                ResumenGraficoFlujo(puntos: _puntosFlujo(), moneda: 'USD'),
              ],
            ),
          ),
          reducir: true,
        ),
      );

      expect(_barraFacturada(tester), 100);
      expect(_radioDona(tester), 26);
      expect(_flujoPintado(tester), <double>[40, -15, 65]);
      expect(tester.takeException(), isNull);
    });
  });
}
