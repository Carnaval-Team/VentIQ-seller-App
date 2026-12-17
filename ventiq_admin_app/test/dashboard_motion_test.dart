// Movimiento de los dashboards (Fase 2 del plan
// `docs/planes/animaciones-dashboards/PLAN.md`): dashboard web y móvil.
//
// Las dos pantallas reales piden sesión, tienda y RPCs, así que aquí se monta
// una **réplica** de su tarjeta de KPI: la misma composición
// (`RevealGroup` → `Reveal` → `AnimatedSurface` → `CountUp` → `ChartReveal`)
// con datos de mentira declarados en este archivo. Nada de datos inventados en
// `lib/` (`test/no_mock_data_contract_test.dart` lo prohíbe).
//
// Lo que se congela:
//  1. La entrada del KPI termina opaca y en su sitio, no a medias.
//  2. `CountUp` aterriza en `format(valor)`.
//  3. Con «reducir movimiento» el estado final está en el primer frame.
//  4. Un rebuild de recarga (cambio de período) **no** reinicia la entrada.
//  5. El `ChartReveal` de la sparkline recorre t de 0 a 1 una sola vez.
//  6. Contrato textual: las dos pantallas conservan la precondición del gate
//     (`_isLoading && _dashboardData.isEmpty`) y el móvil no enciende el hover.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/screens/dashboard_web_screen.dart';
import 'package:ventiq_admin_app/widgets/motion/motion.dart';

/// Monta el widget bajo `MaterialApp` **y** bajo un `MediaQuery` propio: el que
/// monta `WidgetsApp` viene de la vista y no se puede sobrescribir desde fuera,
/// así que la bandera de accesibilidad se inyecta por dentro.
Widget _app(Widget child, {bool disableAnimations = false}) {
  return MaterialApp(
    home: Builder(
      builder:
          (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(disableAnimations: disableAnimations),
            child: Scaffold(body: Center(child: child)),
          ),
    ),
  );
}

/// El formato de moneda que usan las dos pantallas, recortado: lo que importa
/// aquí es que el último frame sea exactamente `_formato(valor)`.
String _formato(double valor) => '\$${valor.toStringAsFixed(2)}';

/// Réplica de `_buildKpiCard`: superficie con acento, cifra que cuenta y
/// sparkline que se dibuja.
class _KpiDemo extends StatelessWidget {
  const _KpiDemo({
    this.index = 0,
    this.valor = 0,
    this.conSparkline = false,
    this.hover = true,
  });

  final int index;
  final double valor;
  final bool conSparkline;
  final bool hover;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 260,
      child: Reveal(
        index: index,
        child: AnimatedSurface(
          hover: hover,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(height: 2, color: const Color(0xFF22C55E)),
              Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Flexible(
                      child: CountUp(
                        value: valor,
                        format: _formato,
                        decimals: 2,
                      ),
                    ),
                    if (conSparkline) ...[
                      const SizedBox(width: 6),
                      const SizedBox(
                        width: 54,
                        height: 22,
                        child: _SparklineDemo(),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// La sparkline tal como la pinta la tarjeta: un `ChartReveal` que entrega `t`
/// a un `CustomPaint`.
class _SparklineDemo extends StatelessWidget {
  const _SparklineDemo();

  @override
  Widget build(BuildContext context) {
    return ChartReveal(
      animate: false,
      builder: (context, t) => CustomPaint(painter: _LapizDemo(progress: t)),
    );
  }
}

class _LapizDemo extends CustomPainter {
  _LapizDemo({required this.progress});

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    // La misma regla que `_SparklinePainter`: solo los primeros n*t puntos.
    final visibles = (6 * progress.clamp(0.0, 1.0)).floor();
    if (visibles < 2) return;
    final line = Path()..moveTo(0, size.height);
    for (var i = 1; i < visibles; i++) {
      line.lineTo(size.width * (i / 5), size.height / 2);
    }
    canvas.drawPath(
      line,
      Paint()
        ..color = const Color(0xFF22C55E)
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(covariant _LapizDemo oldDelegate) =>
      oldDelegate.progress != progress;
}

double _opacidad(WidgetTester tester) {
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

Offset _desplazamiento(WidgetTester tester) {
  // El `Reveal` ya no usa `SlideTransition` (interpola su Offset como fracción
  // del tamaño del hijo, o sea 8 alturas de tarjeta en vez de 8 px): la subida
  // real vive en un `Transform` entre el grupo y la tarjeta. Se toma el primero
  // porque `AnimatedSurface` aporta el suyo (su `AnimatedScale`) más adentro.
  final transforms = tester
      .widgetList<Transform>(
        find.descendant(
          of: find.byType(RevealGroup),
          matching: find.byType(Transform),
        ),
      )
      .toList();
  expect(transforms, isNotEmpty, reason: 'el grupo no pintó ninguna tarjeta');
  final t = transforms.first.transform.getTranslation();
  return Offset(t.x, t.y);
}

/// Recorta el cuerpo de un método privado de una pantalla por su firma.
///
/// Es la misma técnica que `test/motion_contract_test.dart`: se lee el `.dart`
/// como texto. Se corta en la siguiente declaración de miembro para no arrastrar
/// medio archivo.
String _cuerpoDelMetodo(String ruta, String firma) {
  final archivo = File(ruta);
  expect(
    archivo.existsSync(),
    isTrue,
    reason: 'no existe $ruta (¿el test corre desde ventiq_admin_app?)',
  );
  final texto = archivo.readAsStringSync();
  final inicio = texto.indexOf(firma);
  expect(
    inicio,
    isNonNegative,
    reason: '$ruta ya no declara `$firma`: actualiza este contrato',
  );
  final resto = texto.substring(inicio + firma.length);
  final fin = resto.indexOf('\n  Widget ');
  return fin < 0 ? resto : resto.substring(0, fin);
}

void main() {
  group('Entrada de la tarjeta KPI', () {
    testWidgets('termina opaca y sin desplazamiento', (tester) async {
      await tester.pumpWidget(
        _app(
          const RevealGroup(
            count: 2,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _KpiDemo(index: 0, valor: 1200),
                SizedBox(height: 12),
                _KpiDemo(index: 1, valor: 3400),
              ],
            ),
          ),
        ),
      );

      // A mitad de la entrada todavía no está: si esto pasara en el primer
      // frame, la animación no existiría.
      await tester.pump(MotionTokens.stagger);
      expect(_opacidad(tester), lessThan(1.0));

      await tester.pump(MotionTokens.reveal + MotionTokens.staggerCap);
      expect(_opacidad(tester), 1.0);
      expect(_desplazamiento(tester), Offset.zero);
    });

    testWidgets('con movimiento reducido ya está en su estado final en el '
        'primer frame', (tester) async {
      await tester.pumpWidget(
        _app(
          const RevealGroup(
            count: 1,
            child: _KpiDemo(valor: 1200),
          ),
          disableAnimations: true,
        ),
      );

      expect(_opacidad(tester), 1.0);
      expect(_desplazamiento(tester), Offset.zero);
      // Y la cifra tampoco cuenta: no hay frames intermedios que enseñar.
      expect(find.text(_formato(1200)), findsOneWidget);
      expect(find.text(_formato(0)), findsNothing);
    });

    testWidgets('un rebuild de recarga no reinicia la entrada', (tester) async {
      late StateSetter recarga;
      var valor = 1200.0;

      await tester.pumpWidget(
        _app(
          StatefulBuilder(
            builder: (context, setState) {
              recarga = setState;
              return RevealGroup(
                count: 1,
                child: _KpiDemo(valor: valor),
              );
            },
          ),
        ),
      );

      await tester.pump(MotionTokens.reveal + MotionTokens.staggerCap);
      expect(_opacidad(tester), 1.0);

      // Cambio de período: llegan datos nuevos y el árbol se reconstruye.
      recarga(() => valor = 980);
      await tester.pump();

      expect(_opacidad(tester), 1.0);
      expect(_desplazamiento(tester), Offset.zero);
    });
  });

  group('Cifra del KPI', () {
    testWidgets('arranca en format(0) y aterriza en format(valor)', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(const RevealGroup(count: 1, child: _KpiDemo(valor: 1250.5))),
      );

      expect(find.text(_formato(0)), findsOneWidget);

      // La entrada tarda `reveal + staggerCap`; el contador, `count`.
      await tester.pump(MotionTokens.reveal + MotionTokens.staggerCap);
      await tester.pump(MotionTokens.count);
      expect(find.text(_formato(1250.5)), findsOneWidget);
    });

    testWidgets('al cambiar el valor retargetea desde la cifra actual', (
      tester,
    ) async {
      late StateSetter recarga;
      var valor = 1250.5;

      await tester.pumpWidget(
        _app(
          StatefulBuilder(
            builder: (context, setState) {
              recarga = setState;
              return RevealGroup(count: 1, child: _KpiDemo(valor: valor));
            },
          ),
        ),
      );

      await tester.pump(MotionTokens.reveal + MotionTokens.staggerCap);
      await tester.pump(MotionTokens.count);
      expect(find.text(_formato(1250.5)), findsOneWidget);

      recarga(() => valor = 980);
      await tester.pump();
      // No vuelve a cero: el kit retargetea desde donde iba.
      expect(find.text(_formato(0)), findsNothing);

      await tester.pump(MotionTokens.count);
      expect(find.text(_formato(980)), findsOneWidget);
    });
  });

  group('Sparkline de la tarjeta', () {
    testWidgets('el ChartReveal la dibuja de t = 0 a t = 1', (tester) async {
      final vistos = <double>[];
      await tester.pumpWidget(
        _app(
          Builder(
            builder:
                (context) => SizedBox(
                  width: 54,
                  height: 22,
                  child: ChartReveal(
                    animate: false,
                    builder: (context, t) {
                      vistos.add(t);
                      return CustomPaint(painter: _LapizDemo(progress: t));
                    },
                  ),
                ),
          ),
        ),
      );

      expect(vistos, isNotEmpty);
      expect(vistos.first, 0.0);

      await tester.pump(MotionTokens.chart);
      expect(vistos.last, 1.0);
    });
  });

  group('Contrato de las dos pantallas', () {
    const web = 'lib/screens/dashboard_web_screen.dart';
    const movil = 'lib/screens/dashboard_screen.dart';

    test('el dashboard web sigue compilando', () {
      // No se monta (necesita sesión, tienda y RPCs), pero nombrarlo obliga al
      // compilador a revisar el archivo entero.
      expect(const DashboardWebScreen(), isA<Widget>());
    });

    test('el KPI Fondo pinta todas las monedas, no solo CUP', () {
      for (final ruta in <String>[web, movil]) {
        final texto = File(ruta).readAsStringSync();
        expect(texto, contains('_fondoValor()'));
        expect(texto, contains('_formatFondoMonto'));
        expect(
          texto.contains("_fondoTotalesPorMoneda['CUP']"),
          isFalse,
          reason: '$ruta sigue anclando el valor principal a CUP',
        );
      }
    });

    test('las dos conservan la precondición del gate de carga', () {
      for (final ruta in <String>[web, movil]) {
        final texto = File(ruta).readAsStringSync();
        expect(
          texto,
          contains('_isLoading && _dashboardData.isEmpty'),
          reason: '$ruta perdió la precondición de la Fase 2: con '
              '`_isLoading ? loading : dashboard` el dashboard se desmonta en '
              'cada cambio de período y la entrada se repite.',
        );
        expect(
          texto,
          contains('LinearProgressIndicator'),
          reason: '$ruta ya no superpone la barra de 2 px al refrescar con '
              'datos en pantalla',
        );
        expect(
          texto,
          contains('minHeight: 2'),
          reason: '$ruta cambió el alto de la barra de refresco: el plan pide '
              '2 px para no desplazar el layout',
        );
      }
    });

    test('el KPI móvil no enciende el hover', () {
      final cuerpo = _cuerpoDelMetodo(movil, 'Widget _buildKPICard(');
      expect(
        cuerpo,
        contains('hover: false'),
        reason: 'en móvil no hay cursor: el KPI debe pasar `hover: false` y '
            'quedarse solo con el press',
      );
    });
  });
}
