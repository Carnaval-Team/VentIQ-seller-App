import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:ventiq_app/screens/cxc_solicitud_espera_screen.dart';
import 'package:ventiq_app/services/cxc_solicitud_service.dart';

const _clientes = [
  {'id': 5, 'nombre_completo': 'Cliente Cinco', 'bloqueado_cxc': false},
];

Object? _estado;
bool _fallaEstado = false;
Completer<void>? _espera;

http.Response _json(http.Request request, Object? body, [int code = 200]) =>
    http.Response(
      jsonEncode(body),
      code,
      headers: {'content-type': 'application/json'},
      request: request,
    );

Future<BuildContext> _montar(WidgetTester tester) async {
  late BuildContext ctx;
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) {
          ctx = context;
          return const Scaffold(body: Text('Preorden'));
        },
      ),
    ),
  );
  return ctx;
}

Future<void> _avanzar(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Simula el teclado cerrándose mientras el diálogo sale.
Future<void> _cerrarConTeclado(WidgetTester tester, Finder boton) async {
  tester.view.viewInsets = const FakeViewPadding(bottom: 700);
  addTearDown(tester.view.resetViewInsets);
  await tester.pump();
  await tester.tap(boton);
  await tester.pump();
  tester.view.resetViewInsets();
  await tester.pump(const Duration(milliseconds: 16));
  await _avanzar(tester);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({
      'id_tienda': 44,
      'id_tpv': 24,
      'cxc_tpv_config': jsonEncode({
        'puede_crear_solicitud_cxc': true,
        'llave_maestra_cxc': CxcSolicitudService.hashLlave('clave'),
      }),
      'cxc_clientes_tienda': jsonEncode(_clientes),
    });
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('fn_cxc_listar_clientes_tpv')) {
          return _json(request, _clientes);
        }
        if (path.endsWith('fn_cxc_asegurar_cliente')) return _json(request, 5);
        if (path.endsWith('fn_cxc_solicitud_crear')) {
          return _json(request, {'id': 5, 'estado': 'pendiente'});
        }
        if (path.endsWith('fn_cxc_solicitud_por_operacion')) {
          await _espera?.future;
          if (_fallaEstado) {
            return _json(request, {'message': 'SIN_ACCESO_TIENDA'}, 400);
          }
          return _json(request, _estado);
        }
        return _json(request, []);
      }),
    );
  });
  tearDownAll(() => Supabase.instance.dispose());

  setUp(() {
    _estado = {'id': 5, 'estado': 'pendiente'};
    _fallaEstado = false;
    _espera = null;
    CxcSolicitudService.pendingCliente = null;
  });

  testWidgets('crear el cliente con teclado y abrir la espera no falla', (
    tester,
  ) async {
    final ctx = await _montar(tester);
    _espera = Completer<void>();
    unawaited(() async {
      if (await exigirClienteCxc(ctx) && ctx.mounted) {
        await crearYEsperarSolicitudCxc(ctx, idOperacion: 451);
      }
    }());
    await _avanzar(tester);
    await tester.tap(find.text('Crear cliente CxC'));
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'Cliente Cinco');
    await _cerrarConTeclado(tester, find.text('Crear y usar'));

    expect(tester.takeException(), isNull);
    // El estado ya se conoce aunque la primera consulta siga en curso.
    expect(find.text('Esperando aprobación de administración'), findsOneWidget);

    _estado = {'id': 5, 'estado': 'denegada', 'motivo_denegacion': 'Sin cupo'};
    _espera!.complete();
    await _avanzar(tester);
    expect(find.text('Solicitud denegada'), findsOneWidget);
    expect(find.text('Motivo: Sin cupo'), findsOneWidget);

    await tester.tap(find.text('Continuar'));
    await _avanzar(tester);
    expect(find.text('Preorden'), findsOneWidget);
  });

  testWidgets('elegir un cliente tras buscar con teclado no falla', (
    tester,
  ) async {
    final ctx = await _montar(tester);
    final elegido = elegirClienteCxc(ctx);
    await _avanzar(tester);
    await tester.enterText(find.byType(TextField), 'Cinco');
    await tester.pump();
    await _cerrarConTeclado(tester, find.text('Cliente Cinco'));
    expect(tester.takeException(), isNull);
    expect((await elegido)?.id, 5);
  });

  testWidgets('la autorización offline cierra sin error', (tester) async {
    final ctx = await _montar(tester);
    final auth = pedirAutorizacionCxcOffline(ctx);
    await _avanzar(tester);
    await tester.enterText(find.byType(TextField).at(0), 'Gerente');
    await tester.enterText(find.byType(TextField).at(1), 'clave');
    await _cerrarConTeclado(tester, find.text('Autorizar'));
    expect(tester.takeException(), isNull);
    expect((await auth)?.nombre, 'Gerente');
  });

  testWidgets('sin datos o con error muestra aviso y permite reintentar', (
    tester,
  ) async {
    _estado = null;
    _espera = Completer<void>();
    await tester.pumpWidget(
      const MaterialApp(home: CxcSolicitudEsperaScreen(idOperacion: 451)),
    );
    expect(find.text('Consultando solicitud…'), findsOneWidget);

    _espera!.complete();
    await _avanzar(tester);
    expect(find.text('Estado no disponible'), findsOneWidget);

    _fallaEstado = true;
    await tester.tap(find.text('Reintentar'));
    await _avanzar(tester);
    expect(find.textContaining('Revisa la conexión'), findsOneWidget);
    expect(find.textContaining('SIN_ACCESO_TIENDA'), findsNothing);

    _fallaEstado = false;
    _estado = {'id': 5, 'estado': 'pendiente'};
    await tester.tap(find.text('Reintentar'));
    await _avanzar(tester);
    expect(find.text('Esperando aprobación de administración'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
