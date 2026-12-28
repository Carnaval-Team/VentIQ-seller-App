// Fase 4 del plan de animaciones: el resumen de inventario.
//
// Se monta la pantalla de verdad. Las consultas del dashboard se resuelven en
// falso (500 en el cliente HTTP) porque lo que se vigila aquí es el movimiento:
// el esqueleto mientras carga, la entrada de los KPIs, el press de las
// acciones y que al llegar los datos no quede ni un ticker girando.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:ventiq_admin_app/screens/inventory_dashboard.dart';
import 'package:ventiq_admin_app/widgets/motion/motion.dart';

/// Retiene las respuestas mientras se mira el esqueleto. `null` = sin puerta.
Future<void>? _puerta;

Widget _app({
  void Function(String action)? onQuickAction,
  bool disableAnimations = false,
}) {
  return MaterialApp(
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(disableAnimations: disableAnimations),
        child: Scaffold(body: InventoryDashboard(onQuickAction: onQuickAction)),
      ),
    ),
  );
}

/// Monta la pantalla y espera a que lleguen los datos (todos fallan con 500:
/// el dashboard cae en su análisis vacío, que ya trae la forma completa).
Future<void> _montarConDatos(
  WidgetTester tester, {
  void Function(String action)? onQuickAction,
  bool disableAnimations = false,
}) async {
  final puerta = Completer<void>();
  _puerta = puerta.future;

  await tester.pumpWidget(
    _app(onQuickAction: onQuickAction, disableAnimations: disableAnimations),
  );
  await tester.pump();

  puerta.complete();
  _puerta = null;
  await tester.pumpAndSettle();
}

/// Opacidad del `Reveal` que envuelve una tarjeta de KPI.
double _opacidadKpi(WidgetTester tester, String etiqueta) {
  final reveal = find.ancestor(
    of: find.text(etiqueta),
    matching: find.byType(Reveal),
  );
  expect(reveal, findsOneWidget, reason: 'el KPI $etiqueta no está en un Reveal');
  final fade = find.descendant(of: reveal, matching: find.byType(FadeTransition));
  return tester.widget<FadeTransition>(fade.first).opacity.value;
}

/// Escalas que gobierna la acción rápida: la de la superficie (press) y la del
/// icono (hover). Los `AnimatedScale` guardan el valor de destino.
List<double> _escalasDelTile(WidgetTester tester, String etiqueta) {
  final superficie = find.ancestor(
    of: find.text(etiqueta),
    matching: find.byType(AnimatedSurface),
  );
  expect(superficie, findsOneWidget);
  return tester
      .widgetList<AnimatedScale>(
        find.descendant(of: superficie, matching: find.byType(AnimatedScale)),
      )
      .map((escala) => escala.scale)
      .toList();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({'id_tienda': 4});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      anonKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        final puerta = _puerta;
        if (puerta != null) await puerta;
        // Ningún dato de prueba: el fallo también es un camino real del
        // dashboard y deja el contenido con su forma, sin inventar cifras.
        return http.Response(
          jsonEncode({'message': 'sin red'}),
          500,
          request: request,
        );
      }),
    );
  });

  tearDown(() => _puerta = null);

  testWidgets('mientras carga se ve el esqueleto y ni un texto de relleno', (
    tester,
  ) async {
    final puerta = Completer<void>();
    _puerta = puerta.future;

    await tester.pumpWidget(_app(onQuickAction: (_) {}));
    await tester.pump();

    // La forma real: cabecera, cuatro acciones, fila de KPIs y dos columnas.
    expect(find.byType(SkeletonScope), findsOneWidget);
    expect(find.byType(SkeletonPanel).evaluate().length, greaterThanOrEqualTo(10));
    expect(find.byType(SkeletonBox).evaluate().length, greaterThanOrEqualTo(20));
    // Un cero de relleno se leería como una cifra medida.
    expect(find.byType(Text), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    // Dura exactamente lo que dura `_isLoading`.
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(SkeletonScope), findsOneWidget);

    puerta.complete();
    _puerta = null;
    await tester.pumpAndSettle();

    expect(find.byType(SkeletonScope), findsNothing);
    expect(find.text('Recepción'), findsOneWidget);
    expect(find.text('Alertas de stock'), findsOneWidget);
  });

  testWidgets('los KPIs entran en el primer frame con datos y aterrizan', (
    tester,
  ) async {
    final puerta = Completer<void>();
    _puerta = puerta.future;
    await tester.pumpWidget(_app(onQuickAction: (_) {}));
    await tester.pump();

    puerta.complete();
    _puerta = null;

    // Resolver los futures sin avanzar el reloj: el primer frame con datos es
    // el frame 0 de la entrada.
    for (var i = 0; i < 20 && find.text('PRODUCTOS').evaluate().isEmpty; i++) {
      await tester.pump();
    }
    expect(find.text('PRODUCTOS'), findsOneWidget);
    expect(_opacidadKpi(tester, 'PRODUCTOS'), lessThan(1.0));

    // El grupo termina en reveal + staggerCap.
    await tester.pump(MotionTokens.reveal + MotionTokens.staggerCap);
    for (final etiqueta in <String>[
      'PRODUCTOS',
      'ESTADO DEL STOCK',
      'VALOR DEL INVENTARIO',
    ]) {
      expect(_opacidadKpi(tester, etiqueta), 1.0);
    }
  });

  testWidgets('la acción rápida responde al hover y al press', (tester) async {
    final tocadas = <String>[];
    await _montarConDatos(tester, onQuickAction: tocadas.add);

    const etiqueta = 'Recepción';
    expect(find.text(etiqueta), findsOneWidget);
    expect(_escalasDelTile(tester, etiqueta), isNot(contains(1.06)));

    final raton = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await raton.addPointer(location: Offset.zero);
    addTearDown(raton.removePointer);
    await tester.pump();
    await raton.moveTo(tester.getCenter(find.text(etiqueta)));
    await tester.pump();
    await tester.pump(MotionTokens.hover);

    // El icono crece a 1.06 dentro de su hueco.
    expect(_escalasDelTile(tester, etiqueta), contains(1.06));

    final superficie = find.ancestor(
      of: find.text(etiqueta),
      matching: find.byType(AnimatedSurface),
    );
    final gesto = await tester.startGesture(tester.getCenter(superficie));
    await tester.pump();
    // El press de la superficie sigue funcionando con el InkWell dentro.
    expect(_escalasDelTile(tester, etiqueta), contains(0.985));

    await gesto.up();
    await tester.pump();
    expect(_escalasDelTile(tester, etiqueta), isNot(contains(0.985)));
    expect(tocadas, ['reception']);
  });

  testWidgets('al llegar los datos no queda ningún ticker vivo', (tester) async {
    await _montarConDatos(tester, onQuickAction: (_) {});

    expect(find.byType(SkeletonScope), findsNothing);
    // `pumpAndSettle` ya habría colgado con el barrido del esqueleto en
    // `repeat`; aun así, pasado el último revelado no debe quedar callback de
    // tick ni frame programado.
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pump(MotionTokens.shimmer);
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('a 1400 px el esqueleto y el contenido de escritorio no desbordan', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final puerta = Completer<void>();
    _puerta = puerta.future;
    await tester.pumpWidget(_app(onQuickAction: (_) {}));
    await tester.pump();

    // Escritorio: fila de cuatro KPIs y las dos columnas.
    expect(find.byType(SkeletonScope), findsOneWidget);
    expect(find.byType(SkeletonPanel).evaluate().length, greaterThanOrEqualTo(9));

    puerta.complete();
    _puerta = null;
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    // Cuatro KPIs + las seis tarjetas (incluida la de rotación, visible para
    // todos los roles), cada uno dentro de su Reveal.
    expect(find.byType(Reveal).evaluate().length, 10);
    expect(find.text('Más vendidos del mes'), findsOneWidget);
    expect(find.text('Caducidades'), findsOneWidget);
    expect(find.text('Proveedores'), findsOneWidget);
  });

  testWidgets('con movimiento reducido no hay entrada ni press animado', (
    tester,
  ) async {
    await _montarConDatos(
      tester,
      onQuickAction: (_) {},
      disableAnimations: true,
    );

    // Sin animación, la tarjeta ya está opaca en el primer frame con datos.
    expect(_opacidadKpi(tester, 'PRODUCTOS'), 1.0);
    // Y la acción rápida no monta escalas: nada que animar.
    expect(_escalasDelTile(tester, 'Recepción'), isEmpty);
  });

  group('contrato estructural de la pantalla', () {
    String leerPantalla() {
      final archivo = File('lib/screens/inventory_dashboard.dart');
      expect(
        archivo.existsSync(),
        isTrue,
        reason: 'no existe la pantalla (¿el test corre desde ventiq_admin_app?)',
      );
      return archivo.readAsStringSync();
    }

    test('el aviso anima su tamaño, nunca la columna', () {
      final fuente = leerPantalla();
      // `AnimatedSize(` una sola vez, y dentro de `_buildActionHint`.
      expect(RegExp(r'AnimatedSize\(').allMatches(fuente).length, 1);

      final inicioAviso = fuente.indexOf('Widget _buildActionHint()');
      final finAviso = fuente.indexOf('Widget _hintBox()');
      expect(inicioAviso, greaterThan(-1));
      expect(finAviso, greaterThan(inicioAviso));
      expect(
        fuente.substring(inicioAviso, finAviso),
        contains('AnimatedSize('),
        reason: 'el aviso tiene que animar su propio tamaño',
      );

      final inicioContenido = fuente.indexOf('Widget _buildContent()');
      final finContenido = fuente.indexOf('Widget _buildSkeleton()');
      expect(inicioContenido, greaterThan(-1));
      expect(finContenido, greaterThan(inicioContenido));
      expect(
        fuente.substring(inicioContenido, finContenido),
        isNot(contains('AnimatedSize(')),
        reason: 'animar la columna reordena las tarjetas de abajo',
      );
    });

    test('usa el kit y no declara duraciones propias', () {
      final fuente = leerPantalla();
      expect(fuente, contains("import '../widgets/motion/motion.dart';"));
      for (final primitiva in <String>[
        'SkeletonScope(',
        'RevealGroup(',
        'Reveal(',
        'AnimatedSurface(',
        'AnimatedScale(',
        'CountUp(',
        'prefersReducedMotion(',
      ]) {
        expect(fuente, contains(primitiva), reason: 'falta $primitiva');
      }
      // Toda duración sale de `MotionTokens` (lo vigila también
      // `motion_contract_test.dart`).
      expect(
        RegExp(r'duration:\s*(?:const\s+)?Duration\(').hasMatch(fuente),
        isFalse,
      );
    });
  });
}
