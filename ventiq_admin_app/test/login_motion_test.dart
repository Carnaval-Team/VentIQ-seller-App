// Movimiento del login (Fase 5 del plan de animaciones).
//
// Lo que se congela aquí:
//  1. Con «reducir movimiento» el login se pinta completo, sin fade ni
//     sacudida, y el formulario no deja nada a medias.
//  2. El panel de marca entra una sola vez: fade y 12 px desde la izquierda
//     (`EntradaMarca`, `MotionTokens.brand`).
//  3. El formulario entra escalonado en tres grupos (`RevealGroup(count: 3)`).
//  4. El banner de error se sacude **una** vez por mensaje nuevo, nunca al
//     reconstruir, y termina exactamente en su sitio.
//  5. La foto de fondo pasa por `frameBuilder` + `AnimatedOpacity`, y el ojo de
//     la contraseña por `AnimatedSwitcher` + `ScaleTransition`.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:ventiq_admin_app/screens/login_screen.dart';
import 'package:ventiq_admin_app/widgets/motion/motion.dart';

const Size _escritorio = Size(1400, 900);
const Size _movil = Size(390, 844);

/// Monta el widget bajo `MaterialApp` y con un `MediaQuery` propio: el que
/// crea `WidgetsApp` sale de la vista y no se puede sobrescribir desde fuera.
Widget _app(Widget child, {bool reducir = false}) {
  return MaterialApp(
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(disableAnimations: reducir),
        child: Scaffold(body: child),
      ),
    ),
  );
}

/// Fija el tamaño lógico de la pantalla. Sin esto el lienzo de test es 800x600
/// y el login nunca entra en su maquetación de dos columnas.
void _medida(WidgetTester tester, Size tamano) {
  tester.view.physicalSize = tamano;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// Desplazamiento horizontal que aplica `SacudidaError` en este frame.
double _sacudidaDx(WidgetTester tester) {
  final transform = tester.widget<Transform>(
    find
        .descendant(
          of: find.byType(SacudidaError),
          matching: find.byType(Transform),
        )
        .first,
  );
  return transform.transform.getTranslation().x;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // `LoginScreen` construye servicios que leen `Supabase.instance` en el
  // constructor y en el auto-login. Sin inicializar, la pantalla revienta antes
  // de pintar y la prueba mediría una excepción, no la UI. La URL de ejemplo no
  // se toca: sin sesión guardada `ensureValidSession` devuelve `false`.
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      anonKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(autoRefreshToken: false),
    );
  });

  group('EntradaMarca', () {
    testWidgets('entra con fade y 12 px desde la izquierda', (tester) async {
      await tester.pumpWidget(_app(const EntradaMarca(child: Text('marca'))));

      final inicio = tester.widget<Opacity>(
        find.descendant(
          of: find.byType(EntradaMarca),
          matching: find.byType(Opacity),
        ),
      );
      expect(inicio.opacity, 0);
      expect(
        tester
            .widget<Transform>(
              find.descendant(
                of: find.byType(EntradaMarca),
                matching: find.byType(Transform),
              ),
            )
            .transform
            .getTranslation()
            .x,
        -12,
      );

      await tester.pump(MotionTokens.brand);
      expect(
        tester
            .widget<Opacity>(
              find.descendant(
                of: find.byType(EntradaMarca),
                matching: find.byType(Opacity),
              ),
            )
            .opacity,
        1,
      );
      expect(
        tester
            .widget<Transform>(
              find.descendant(
                of: find.byType(EntradaMarca),
                matching: find.byType(Transform),
              ),
            )
            .transform
            .getTranslation()
            .x,
        0,
      );
    });

    testWidgets('con movimiento reducido no monta ni opacidad ni desplazamiento', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(const EntradaMarca(child: Text('marca')), reducir: true),
      );

      expect(find.text('marca'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(EntradaMarca),
          matching: find.byType(Opacity),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(EntradaMarca),
          matching: find.byType(Transform),
        ),
        findsNothing,
      );
    });
  });

  group('SacudidaError', () {
    Widget montada(int golpe) =>
        _app(SacudidaError(golpe: golpe, child: const Text('aviso')));

    testWidgets('se sacude una vez por mensaje nuevo y vuelve a su sitio', (
      tester,
    ) async {
      await tester.pumpWidget(montada(0));
      expect(_sacudidaDx(tester), 0);

      // Mensaje nuevo: arranca en 0 y, a un octavo de ciclo, está a 6 px.
      await tester.pumpWidget(montada(1));
      await tester.pump(const Duration(milliseconds: 20));
      expect(_sacudidaDx(tester), closeTo(6, 0.01));

      // Y aterriza en cero: la sacudida no deja el banner desplazado.
      await tester.pump(MotionTokens.shake);
      expect(_sacudidaDx(tester), closeTo(0, 0.01));
    });

    testWidgets('el mismo golpe reconstruido no vuelve a sacudir', (
      tester,
    ) async {
      await tester.pumpWidget(montada(1));
      await tester.pump(MotionTokens.shake);
      expect(_sacudidaDx(tester), 0);

      // Rebuild con la misma identidad de aviso (lo que hace el formulario en
      // cada `setState`): ni un frame de movimiento.
      await tester.pumpWidget(montada(1));
      await tester.pump(const Duration(milliseconds: 20));
      expect(_sacudidaDx(tester), 0);
    });

    testWidgets('con movimiento reducido no se mueve nunca', (tester) async {
      await tester.pumpWidget(
        _app(
          const SacudidaError(golpe: 0, child: Text('aviso')),
          reducir: true,
        ),
      );
      await tester.pumpWidget(
        _app(
          const SacudidaError(golpe: 1, child: Text('aviso')),
          reducir: true,
        ),
      );
      await tester.pump(const Duration(milliseconds: 20));

      expect(find.text('aviso'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(SacudidaError),
          matching: find.byType(Transform),
        ),
        findsNothing,
      );
    });
  });

  group('LoginScreen', () {
    testWidgets('el formulario entra en tres grupos', (tester) async {
      _medida(tester, _escritorio);
      await tester.pumpWidget(_app(const LoginScreen()));
      await tester.pump();

      final grupos = tester
          .widgetList<Reveal>(
            find.descendant(
              of: find.byType(RevealGroup),
              matching: find.byType(Reveal),
            ),
          )
          .toList();
      expect(grupos.length, 3);
      expect(grupos.map((r) => r.index).toList(), <int>[0, 1, 2]);
    });

    testWidgets('con movimiento reducido el login ya está completo en el '
        'primer frame', (tester) async {
      _medida(tester, _escritorio);
      await tester.pumpWidget(_app(const LoginScreen(), reducir: true));
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('Entrar'), findsOneWidget);
      expect(find.text('Crear mi tienda'), findsOneWidget);

      // Ni fade de entrada en los tres grupos. Se mira el `FadeTransition`
      // que crea el propio `Reveal` del primero (el del título), no cualquier
      // `FadeTransition` de la pantalla: el `AnimatedSwitcher` del botón usa
      // uno por dentro y no tiene nada que ver con la entrada.
      final primerFade = tester.widget<FadeTransition>(
        find
            .descendant(
              of: find.byType(Reveal),
              matching: find.byType(FadeTransition),
            )
            .first,
      );
      expect(primerFade.opacity.value, 1);
      // ...ni en el panel de marca.
      expect(
        find.descendant(
          of: find.byType(EntradaMarca),
          matching: find.byType(Opacity),
        ),
        findsNothing,
      );
      // Sin error no hay banner montado, así que tampoco sacudida.
      expect(find.byType(SacudidaError), findsNothing);
    });

    testWidgets('el botón cambia etiqueta y spinner con AnimatedSwitcher y '
        'ancho fijo', (tester) async {
      _medida(tester, _movil);
      await tester.pumpWidget(_app(const LoginScreen()));
      await tester.pump();

      final boton = find.widgetWithText(FilledButton, 'Entrar');
      expect(boton, findsOneWidget);

      final switcher = find.descendant(
        of: boton,
        matching: find.byType(AnimatedSwitcher),
      );
      expect(switcher, findsOneWidget);
      expect(
        tester.widget<AnimatedSwitcher>(switcher).duration,
        MotionTokens.press,
      );

      // El ancho del botón no depende del texto: lo fija el formulario, no el
      // hijo del `AnimatedSwitcher`.
      final ancho = tester.getSize(boton).width;
      expect(ancho, greaterThan(200));
      expect(tester.getSize(boton).height, 50);
    });

    testWidgets('el ojo de la contraseña cambia con AnimatedSwitcher y '
        'ScaleTransition', (tester) async {
      _medida(tester, _escritorio);
      await tester.pumpWidget(_app(const LoginScreen()));
      // Se espera a que el formulario termine de entrar antes de tocarlo: los
      // grupos se desplazan mientras dura el `Reveal` y el tap caería fuera.
      await tester.pump(MotionTokens.reveal + MotionTokens.staggerCap);

      // Se toca el icono y no el `Tooltip`: el tooltip mide su burbuja con un
      // render box sustituto cuya posición global no es la del botón.
      expect(find.byIcon(Icons.visibility_outlined), findsOneWidget);
      await tester.tap(find.byIcon(Icons.visibility_outlined));
      await tester.pump();

      expect(find.byIcon(Icons.visibility_off_outlined), findsWidgets);
      final switcher = find.ancestor(
        of: find.byIcon(Icons.visibility_off_outlined),
        matching: find.byType(AnimatedSwitcher),
      );
      expect(switcher, findsOneWidget);
      expect(
        tester.widget<AnimatedSwitcher>(switcher).duration,
        MotionTokens.press,
      );
      expect(
        find.descendant(of: switcher, matching: find.byType(ScaleTransition)),
        findsWidgets,
      );

      await tester.pump(MotionTokens.press);
      expect(tester.takeException(), isNull);
    });

    testWidgets('la foto del panel de marca entra con frameBuilder', (
      tester,
    ) async {
      _medida(tester, _escritorio);
      await tester.pumpWidget(_app(const LoginScreen()));
      await tester.pump();

      final foto = tester.widget<Image>(
        find.byWidgetPredicate((widget) {
          if (widget is! Image) return false;
          final provider = widget.image;
          return provider is AssetImage &&
              provider.assetName == 'assets/images/login_bg.jpg';
        }),
      );
      expect(
        foto.frameBuilder,
        isNotNull,
        reason: 'sin frameBuilder la foto aparece de golpe al decodificarse',
      );
      expect(
        foto.errorBuilder,
        isNotNull,
        reason: 'si falta el asset el panel azul tiene que seguir en pie',
      );
    });
  });
}
