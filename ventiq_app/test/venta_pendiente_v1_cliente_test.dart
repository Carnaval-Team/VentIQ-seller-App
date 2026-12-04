import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:ventiq_app/services/user_preferences_service.dart';
import 'package:ventiq_app/services/venta_v1_cliente.dart';
import 'preorder_totales_moneda_test.dart' as fixtures;

class _Preferences extends Fake implements UserPreferencesService {
  Map<String, dynamic>? attempt;

  @override
  Future<Map<String, dynamic>?> leerIntentoVentaV1(String id) async => attempt;

  @override
  Future<void> guardarIntentoVentaV1(
    String id,
    Map<String, dynamic> value,
  ) async {
    attempt = Map<String, dynamic>.from(jsonDecode(jsonEncode(value)));
  }

  @override
  Future<void> patchPendingOrder(
    String id,
    Map<String, dynamic> fields,
  ) async {}

  @override
  Future<Map<String, dynamic>?> getPoliticaMoneda() async => {
    'revision': {'id': 1},
    'constancia': {'id': 1, 'dispositivo': 'fixture', 'huella': 'fixture'},
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final requests = <http.Request>[];
  var loseResponse = false;
  late _Preferences prefs;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        requests.add(request);
        expect(prefs.attempt?['venta'], isNotNull);
        if (loseResponse) throw http.ClientException('respuesta perdida');
        return http.Response(
          jsonEncode({'status': 'success', 'id_operacion': 901}),
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        );
      }),
    );
  });
  tearDownAll(() => Supabase.instance.dispose());
  setUp(() {
    requests.clear();
    loseResponse = false;
    prefs = _Preferences();
  });

  Future<Map<String, dynamic>> send() => VentaV1Cliente.enviar(
    orderId: 'pendiente-fixture',
    orderData: {},
    lineas: [
      fixtures.seleccion(moneda: 'CUP', precio: '1000', tasa: '1').toJson(),
    ],
    idTienda: 1,
    idTpv: 1,
    idVendedor: 1,
    origen: 'mostrador',
    prefs: prefs,
  );

  test('crear pendiente registra el alta y el pago de la venta', () async {
    expect((await send())['success'], true);
    expect(requests.map((r) => r.url.path.split('/').last), [
      'fn_m01_registrar_orden_pendiente_v1',
      'fn_m01_registrar_pagos_v1',
    ]);
    expect(
      jsonDecode(requests.first.body)['p_solicitud']['cobro_diferido'],
      true,
    );
    final pago = jsonDecode(requests.last.body)['p_solicitud'];
    expect(pago['version_monetaria'], 'producto-v1');
    expect(pago['pagos'], isNotEmpty);
    expect(prefs.attempt?['pago'], isNotNull);
  });

  test(
    'respuesta perdida reenvia el alta y despues el mismo pago',
    () async {
      loseResponse = true;
      expect((await send())['success'], false);
      final original = requests.single.body;
      loseResponse = false;
      expect((await send())['success'], true);
      expect(requests[1].body, original);
      expect(
        requests[2].url.path.endsWith('fn_m01_registrar_pagos_v1'),
        true,
      );
      final pago = requests[2].body;
      expect((await send())['success'], true);
      expect(requests.last.body, pago);
      expect(
        requests.last.url.path.endsWith('fn_m01_registrar_pagos_v1'),
        true,
      );
    },
  );

  test(
    'intento anterior ambiguo se conserva y no se convierte automaticamente',
    () async {
      prefs.attempt = {
        'venta': {'client_uuid': 'anterior'},
        'pago': {'pagos': []},
      };
      final original = jsonEncode(prefs.attempt);
      expect((await send())['retenida'], true);
      expect(requests, isEmpty);
      expect(jsonEncode(prefs.attempt), original);
    },
  );
}
