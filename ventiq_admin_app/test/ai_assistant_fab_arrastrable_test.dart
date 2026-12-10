import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ventiq_admin_app/utils/app_route_observer.dart';
import 'package:ventiq_admin_app/widgets/ai_assistant_overlay.dart';

/// El FAB del asistente se puede arrastrar a cualquier parte de la pantalla y
/// recuerda dónde lo dejó el usuario.
void main() {
  final navKey = GlobalKey<NavigatorState>();

  Future<void> montar(WidgetTester tester) async {
    AppRouteObserver.instance.routeNameNotifier.value = '/fondo-inversion';
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navKey,
        builder: (context, child) => AiAssistantOverlay(
          navigatorKey: navKey,
          child: child ?? const SizedBox.shrink(),
        ),
        home: const Scaffold(body: SizedBox.expand()),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder boton() => find.byIcon(Icons.support_agent);

  testWidgets('se pinta en la esquina inferior derecha por defecto', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await montar(tester);

    expect(boton(), findsOneWidget);
    final pos = tester.getCenter(boton());
    // 800x600 de lienzo de prueba: abajo y a la derecha.
    expect(pos.dx, greaterThan(600));
    expect(pos.dy, greaterThan(350));
  });

  testWidgets('arrastrarlo lo mueve por la pantalla', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await montar(tester);

    final antes = tester.getCenter(boton());
    await tester.drag(boton(), const Offset(-240, -180));
    await tester.pumpAndSettle();
    final despues = tester.getCenter(boton());

    expect(despues.dx, lessThan(antes.dx));
    expect(despues.dy, lessThan(antes.dy));
  });

  testWidgets('no se puede sacar de la pantalla', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await montar(tester);

    await tester.drag(boton(), const Offset(4000, 4000));
    await tester.pumpAndSettle();

    final caja = tester.getRect(boton());
    final pantalla = tester.getRect(find.byType(Scaffold));
    expect(caja.right, lessThanOrEqualTo(pantalla.right));
    expect(caja.bottom, lessThanOrEqualTo(pantalla.bottom));
    expect(caja.left, greaterThanOrEqualTo(0));
    expect(caja.top, greaterThanOrEqualTo(0));
  });

  testWidgets('guarda la posición al soltar', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await montar(tester);

    await tester.drag(boton(), const Offset(-200, -150));
    await tester.pumpAndSettle();

    final prefs = await SharedPreferences.getInstance();
    final guardado = prefs.getString(AiAssistantOverlay.prefKey);
    expect(guardado, isNotNull);
    final partes = guardado!.split(',').map(double.tryParse).toList();
    expect(partes.length, 2);
    expect(partes.every((v) => v != null && v >= 0 && v <= 1), isTrue);
  });

  testWidgets('una posición guardada se respeta al abrir', (tester) async {
    SharedPreferences.setMockInitialValues({
      AiAssistantOverlay.prefKey: '0.2000,0.3000',
    });
    await montar(tester);

    final pos = tester.getCenter(boton());
    // No está en la esquina por defecto: arriba a la izquierda.
    expect(pos.dx, lessThan(400));
    expect(pos.dy, lessThan(400));
  });
}
