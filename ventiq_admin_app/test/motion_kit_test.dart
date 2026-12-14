// Kit de movimiento: lo que se comprueba aquí es el contrato de la Fase 1 —
// entrada una sola vez, estado final con movimiento reducido, cifras tabulares
// y ni un ticker huérfano. Ninguna prueba pide datos de la app.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/widgets/motion/motion.dart';

/// Monta el widget bajo `MaterialApp` **y** bajo un `MediaQuery` propio: el
/// que monta `WidgetsApp` viene de la vista y no se puede sobrescribir desde
/// fuera, así que la bandera de accesibilidad se inyecta por dentro.
Widget _app(Widget child, {bool disableAnimations = false}) {
  return MaterialApp(
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(disableAnimations: disableAnimations),
        child: Scaffold(body: Center(child: child)),
      ),
    ),
  );
}

String _entero(double valor) => valor.round().toString();

double _opacidadUltima(WidgetTester tester) {
  final fades = tester
      .widgetList<FadeTransition>(
        find.descendant(
          of: find.byType(RevealGroup),
          matching: find.byType(FadeTransition),
        ),
      )
      .toList();
  expect(fades, isNotEmpty, reason: 'el grupo no pintó ninguna tarjeta');
  return fades.last.opacity.value;
}

/// Traslación vertical que aplica el `Reveal` a su hijo, en píxeles.
///
/// Se lee del `Transform` que hay entre el grupo y el hijo: es la única señal
/// que distingue "8 px" de "8 alturas de tarjeta" (lo que hacía un
/// `SlideTransition`, que interpreta el `Offset` como fracción del tamaño).
double _traslacionVertical(WidgetTester tester) {
  final transforms = tester
      .widgetList<Transform>(
        find.descendant(
          of: find.byType(RevealGroup),
          matching: find.byType(Transform),
        ),
      )
      .toList();
  expect(transforms, isNotEmpty, reason: 'el grupo no pintó ninguna tarjeta');
  return transforms.first.transform.getTranslation().y;
}

BoxDecoration _decoracionPintada(WidgetTester tester) {
  final contenedor = tester.widget<Container>(
    find
        .descendant(
          of: find.byType(AnimatedSurface),
          matching: find.byType(Container),
        )
        .first,
  );
  return contenedor.decoration! as BoxDecoration;
}

void main() {
  group('Reveal', () {
    testWidgets('con movimiento reducido el hijo ya está opaco en el primer '
        'frame', (tester) async {
      await tester.pumpWidget(
        _app(
          const RevealGroup(
            count: 2,
            child: Reveal(index: 1, child: Text('tarjeta')),
          ),
          disableAnimations: true,
        ),
      );

      expect(_opacidadUltima(tester), 1.0);
      expect(_traslacionVertical(tester), 0.0);
    });

    testWidgets('la subida es de 8 px reales, no de ocho alturas de tarjeta', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          const RevealGroup(
            count: 1,
            child: Reveal(index: 0, child: Text('tarjeta')),
          ),
        ),
      );

      // Primer frame: la línea de tiempo está en 0, así que la tarjeta debe
      // estar exactamente 8 px por debajo de su sitio. Un `SlideTransition`
      // habría puesto aquí 8 × el alto del hijo (cientos de píxeles), que es
      // de donde venía la entrada volando desde fuera de la pantalla.
      expect(_traslacionVertical(tester), closeTo(8.0, 1.5));

      await tester.pumpAndSettle();
      expect(_traslacionVertical(tester), 0.0);
    });

    testWidgets('el grupo termina en reveal + staggerCap y no antes', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          RevealGroup(
            count: 5,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < 5; i++)
                  Reveal(index: i, child: Text('tarjeta $i')),
              ],
            ),
          ),
        ),
      );

      // A la altura del tope, la última tarjeta todavía no ha entrado.
      await tester.pump(MotionTokens.staggerCap);
      expect(_opacidadUltima(tester), lessThan(1.0));

      await tester.pump(MotionTokens.reveal);
      expect(_opacidadUltima(tester), 1.0);
    });

    testWidgets('un rebuild de recarga no reinicia la entrada', (tester) async {
      late StateSetter recarga;
      await tester.pumpWidget(
        _app(
          StatefulBuilder(
            builder: (context, setState) {
              recarga = setState;
              return const RevealGroup(
                count: 1,
                child: Reveal(index: 0, child: Text('tarjeta')),
              );
            },
          ),
        ),
      );

      await tester.pump(MotionTokens.reveal + MotionTokens.staggerCap);
      expect(_opacidadUltima(tester), 1.0);

      recarga(() {});
      await tester.pump();
      expect(_opacidadUltima(tester), 1.0);
    });
  });

  group('CountUp', () {
    testWidgets('arranca en format(0) y aterriza en format(value)', (
      tester,
    ) async {
      await tester.pumpWidget(_app(CountUp(value: 1250, format: _entero)));
      expect(find.text('0'), findsOneWidget);

      await tester.pump(MotionTokens.count);
      expect(find.text('1250'), findsOneWidget);
    });

    testWidgets('con movimiento reducido pinta el valor final sin contar', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(CountUp(value: 1250, format: _entero), disableAnimations: true),
      );

      expect(find.text('1250'), findsOneWidget);
      expect(find.text('0'), findsNothing);
    });
  });

  group('ChartReveal', () {
    testWidgets('con movimiento reducido entrega t = 1 en el primer frame', (
      tester,
    ) async {
      final vistos = <double>[];
      await tester.pumpWidget(
        _app(
          ChartReveal(
            animate: false,
            builder: (context, t) {
              vistos.add(t);
              return const SizedBox.shrink();
            },
          ),
          disableAnimations: true,
        ),
      );

      expect(vistos, isNotEmpty);
      expect(vistos.first, 1.0);
    });

    testWidgets('sin movimiento reducido el dibujo empieza en t = 0', (
      tester,
    ) async {
      final vistos = <double>[];
      await tester.pumpWidget(
        _app(
          ChartReveal(
            animate: false,
            builder: (context, t) {
              vistos.add(t);
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      expect(vistos.first, 0.0);

      await tester.pump(MotionTokens.chart);
      expect(vistos.last, 1.0);
    });
  });

  group('AnimatedSurface', () {
    testWidgets('el ratón sube la sombra; sin ratón se queda en reposo', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          const SizedBox(
            width: 300,
            height: 200,
            child: AnimatedSurface(child: Text('panel')),
          ),
        ),
      );

      final reposo = _decoracionPintada(tester).boxShadow!.first.blurRadius;
      expect(reposo, 3);

      final raton = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await raton.addPointer(location: Offset.zero);
      addTearDown(raton.removePointer);
      await tester.pump();
      await raton.moveTo(tester.getCenter(find.byType(AnimatedSurface)));
      await tester.pump();
      await tester.pump(MotionTokens.hover);

      final encima = _decoracionPintada(tester).boxShadow!.first.blurRadius;
      expect(encima, greaterThan(reposo));
    });
  });

  group('Skeleton', () {
    testWidgets('solo pinta formas y no deja ticker al desmontarse', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          const SkeletonScope(
            child: SkeletonPanel(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SkeletonBox(width: 120, height: 12),
                  SizedBox(height: 8),
                  SkeletonBox(width: 80, height: 12),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      // Un cero de relleno se leería como una cifra medida.
      expect(find.byType(Text), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
    });
  });
}
