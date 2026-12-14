// Guardián de actualización obligatoria (F5a).
//
// Plan: tasks/plan_listas_precios_tpv.md §4.5 (D16) · casos §7.4.
//   G1 · Obligatoria: no entra al home y el botón atrás no cierra la pantalla.
//   G2 · Opcional: entra y el aviso respeta el intervalo de 3 h.
//   G3 · Sin red con el veredicto obligatorio en caché: bloqueado.
//   G4 · Sin red y sin veredicto: entra.
//   G5 · Home de restaurante (/mesas) y servicentro (/servicentro): bloquean.
//
// La consulta remota se inyecta: estas pruebas no tocan Supabase ni la red.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ventiq_app/screens/mandatory_update_screen.dart';
import 'package:ventiq_app/services/mandatory_update_gate.dart';

/// Respuesta de `fn_check_update` con la forma que devuelve el servidor.
Map<String, dynamic> respuesta({
  required bool hayActualizacion,
  bool obligatoria = false,
  String versionDisponible = '9.9.9',
  String versionActual = '2.9.5',
}) => <String, dynamic>{
  'hay_actualizacion': hayActualizacion,
  'obligatoria': obligatoria,
  'version_disponible': versionDisponible,
  'current_version': versionActual,
  'version_minima': versionActual,
  'url_descarga': null,
};

/// Fallo de transporte tal como llega desde `package:http`/socket.
Exception falloSinRed() =>
    Exception('SocketException: Failed host lookup (sin red)');

ConsultaVersionRemota responde(Map<String, dynamic> info) => () async => info;

ConsultaVersionRemota fallaCon(Object error) => () async => throw error;

/// Monta un arnés con una pantalla de entrada y los tres homes posibles.
Future<void> montarApp(
  WidgetTester tester, {
  required MandatoryUpdateGate gate,
  required Future<String> Function() resolverHome,
}) async {
  Widget entrada(BuildContext context) => Scaffold(
    body: Center(
      child: ElevatedButton(
        onPressed:
            () => gate.entrarAlHome(context, resolverHome: resolverHome),
        child: const Text('ENTRAR'),
      ),
    ),
  );

  await tester.pumpWidget(
    MaterialApp(
      initialRoute: '/entrada',
      routes: {
        '/': entrada,
        '/entrada': entrada,
        '/categories':
            (_) =>
                const Scaffold(body: Center(child: Text('HOME CATEGORIAS'))),
        '/mesas':
            (_) => const Scaffold(body: Center(child: Text('HOME MESAS'))),
        '/servicentro':
            (_) =>
                const Scaffold(body: Center(child: Text('HOME SERVICENTRO'))),
        mandatoryUpdateRouteName:
            (context) => MandatoryUpdateScreen.desdeArgumentos(
              ModalRoute.of(context)?.settings.arguments,
            ),
      },
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> pulsarEntrar(WidgetTester tester) async {
  await tester.tap(find.text('ENTRAR'));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    MandatoryUpdateGate.reiniciarEstadoEnMemoria();
  });

  testWidgets(
    'G1 · obligatoria: no entra al home, sin «Más tarde» y atrás no cierra',
    (tester) async {
      final gate = MandatoryUpdateGate(
        consultaRemota: responde(
          respuesta(hayActualizacion: true, obligatoria: true),
        ),
      );

      await montarApp(
        tester,
        gate: gate,
        resolverHome: () async => '/categories',
      );
      await pulsarEntrar(tester);

      // Pantalla de bloqueo, no el home.
      expect(find.text('Actualización obligatoria'), findsOneWidget);
      expect(find.text('HOME CATEGORIAS'), findsNothing);
      expect(find.text('Descargar'), findsOneWidget);
      expect(find.text('Más tarde'), findsNothing);

      // El atrás del sistema no cierra (PopScope canPop: false).
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Actualización obligatoria'), findsOneWidget);

      // Tampoco un pop programático: `maybePop` devuelve true porque la ruta
      // CONSUME el gesto, pero no se sale de la pantalla.
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      await navigator.maybePop<String>();
      await tester.pumpAndSettle();
      expect(find.text('Actualización obligatoria'), findsOneWidget);
      expect(find.text('HOME CATEGORIAS'), findsNothing);
      expect(navigator.canPop(), isFalse);
    },
  );

  testWidgets('G2 · opcional: entra y el aviso respeta el intervalo de 3 h', (
    tester,
  ) async {
    var ahora = DateTime(2026, 12, 10, 9);
    final gate = MandatoryUpdateGate(
      reloj: () => ahora,
      consultaRemota: responde(respuesta(hayActualizacion: true)),
    );

    await montarApp(
      tester,
      gate: gate,
      resolverHome: () async => '/categories',
    );
    await pulsarEntrar(tester);

    // Entra al home: lo opcional no bloquea.
    expect(find.text('HOME CATEGORIAS'), findsOneWidget);
    expect(find.text('Actualización obligatoria'), findsNothing);

    // Primer aviso; el segundo, dentro del intervalo, no sale.
    expect(await gate.reclamarAvisoOpcional(), isTrue);
    expect(await gate.reclamarAvisoOpcional(), isFalse);

    // Pasadas 3 h vuelve a tocar.
    ahora = ahora.add(const Duration(hours: 3, minutes: 1));
    expect(await gate.reclamarAvisoOpcional(), isTrue);
  });

  testWidgets('G3 · sin red con el veredicto obligatorio en caché: bloqueado', (
    tester,
  ) async {
    // 1) Una pasada con red deja el veredicto obligatorio cacheado.
    final conRed = MandatoryUpdateGate(
      consultaRemota: responde(
        respuesta(
          hayActualizacion: true,
          obligatoria: true,
          versionDisponible: '9.9.9',
        ),
      ),
    );
    final veredictoOnline = await conRed.evaluar();
    expect(veredictoOnline.bloquea, isTrue);
    expect(veredictoOnline.sinRed, isFalse);

    // 2) Después, sin red: el bloqueo se sostiene desde la caché y se
    //    distingue «sin red» de «sin veredicto».
    final sinRed = MandatoryUpdateGate(consultaRemota: fallaCon(falloSinRed()));
    final veredictoOffline = await sinRed.evaluar();
    expect(veredictoOffline.bloquea, isTrue);
    expect(veredictoOffline.desdeCache, isTrue);
    expect(veredictoOffline.sinRed, isTrue);
    expect(veredictoOffline.sinVeredicto, isFalse);
    expect(veredictoOffline.versionDisponible, '9.9.9');

    // El arranque offline (hayRed: false) tampoco consulta y queda bloqueado.
    final offlineDirecto = await sinRed.evaluar(hayRed: false);
    expect(offlineDirecto.bloquea, isTrue);
    expect(offlineDirecto.sinRed, isTrue);

    // 3) La entrada al home desde el arranque offline no navega.
    await montarApp(
      tester,
      gate: sinRed,
      resolverHome: () async => '/categories',
    );
    await pulsarEntrar(tester);
    expect(find.text('Actualización obligatoria'), findsOneWidget);
    expect(find.text('HOME CATEGORIAS'), findsNothing);
  });

  test(
    'G3 bis · el veredicto cacheado se olvida cuando el servidor ya no exige actualizar',
    () async {
      final obligado = MandatoryUpdateGate(
        consultaRemota: responde(
          respuesta(hayActualizacion: true, obligatoria: true),
        ),
      );
      expect((await obligado.evaluar()).bloquea, isTrue);

      // Instalada la versión: el servidor deja de pedir actualización.
      final alDia = MandatoryUpdateGate(
        consultaRemota: responde(respuesta(hayActualizacion: false)),
      );
      final veredicto = await alDia.evaluar();
      expect(veredicto.estado, EstadoActualizacion.actualizado);

      final sinRed = MandatoryUpdateGate(
        consultaRemota: fallaCon(falloSinRed()),
      );
      final trasCaida = await sinRed.evaluar();
      expect(trasCaida.bloquea, isFalse);
      expect(trasCaida.sinVeredicto, isTrue);
    },
  );

  testWidgets('G4 · sin red y sin veredicto: entra', (tester) async {
    final gate = MandatoryUpdateGate(consultaRemota: fallaCon(falloSinRed()));

    final veredicto = await gate.evaluar();
    expect(veredicto.estado, EstadoActualizacion.sinVeredicto);
    expect(veredicto.sinVeredicto, isTrue);
    expect(veredicto.sinRed, isTrue);
    expect(veredicto.bloquea, isFalse);

    final arranqueOffline = await gate.evaluar(hayRed: false);
    expect(arranqueOffline.sinVeredicto, isTrue);
    expect(arranqueOffline.bloquea, isFalse);

    await montarApp(
      tester,
      gate: gate,
      resolverHome: () async => '/categories',
    );
    await pulsarEntrar(tester);
    expect(find.text('HOME CATEGORIAS'), findsOneWidget);
    expect(find.text('Actualización obligatoria'), findsNothing);
  });

  testWidgets('G5a · home de restaurante (/mesas) también bloquea', (
    tester,
  ) async {
    final gate = MandatoryUpdateGate(
      consultaRemota: responde(
        respuesta(hayActualizacion: true, obligatoria: true),
      ),
    );

    await montarApp(tester, gate: gate, resolverHome: () async => '/mesas');
    await pulsarEntrar(tester);
    expect(find.text('Actualización obligatoria'), findsOneWidget);
    expect(find.text('HOME MESAS'), findsNothing);
  });

  testWidgets('G5b · home de servicentro (/servicentro) también bloquea', (
    tester,
  ) async {
    final gate = MandatoryUpdateGate(
      consultaRemota: responde(
        respuesta(hayActualizacion: true, obligatoria: true),
      ),
    );

    await montarApp(
      tester,
      gate: gate,
      resolverHome: () async => '/servicentro',
    );
    await pulsarEntrar(tester);
    expect(find.text('Actualización obligatoria'), findsOneWidget);
    expect(find.text('HOME SERVICENTRO'), findsNothing);
  });

  test(
    'obligatoria sin nada que instalar no bloquea (hay_actualizacion manda)',
    () async {
      // `fn_check_update` calcula `obligatoria` también por `version_minima`;
      // si el dispositivo ya está en el build publicado, `hay_actualizacion`
      // es false y no hay nada que instalar.
      final gate = MandatoryUpdateGate(
        consultaRemota: responde(
          respuesta(hayActualizacion: false, obligatoria: true),
        ),
      );

      final veredicto = await gate.evaluar();
      expect(veredicto.bloquea, isFalse);
      expect(veredicto.estado, EstadoActualizacion.actualizado);
    },
  );
}
