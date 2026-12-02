import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:ventiq_app/services/pending_order_payment_v1_service.dart';
import 'package:ventiq_app/services/user_preferences_service.dart';
import 'preorder_totales_moneda_test.dart' as fixtures;

class _OfflinePreferences extends Fake implements UserPreferencesService {
  @override
  Future<bool> shouldUseLocalData() async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final requests = <Map<String, dynamic>>[];
  var failNetwork = false;
  String? rejectCode;
  var cxc = false;
  var nativeAmount = '12.00';
  var currency = 'USD';
  late SupabaseClient client;
  final order = fixtures
      .orden(
        version: 'producto-v1',
        items: [
          fixtures.item(
            idProducto: 101,
            precio: 12,
            cantidad: 1,
            sel: fixtures.seleccion(moneda: 'USD', precio: '12', tasa: '1100'),
          ),
        ],
      )
      .copyWith(operationId: 901);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    requests.clear();
    failNetwork = false;
    rejectCode = null;
    cxc = false;
    nativeAmount = '12.00';
    currency = 'USD';
    client = SupabaseClient(
      'https://example.supabase.co',
      'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        final payload = Map<String, dynamic>.from(
          jsonDecode(request.body)['p_solicitud'],
        );
        requests.add(payload);
        if (payload['accion'] == 'contexto') {
          return http.Response(
            jsonEncode({
              'status': 'success',
              'client_uuid_venta': '00000000-0000-4000-8000-000000000001',
              'cuenta_por_cobrar': cxc,
              'pagos': [
                {
                  'moneda': currency,
                  'id_medio_pago': 1,
                  'medio_nombre': 'Efectivo',
                  'monto_nativo': nativeAmount,
                  'aplicaciones': [
                    {
                      'id_linea_cliente':
                          '00000000-0000-4000-8000-0000000000aa',
                      'monto_nativo': nativeAmount,
                    },
                  ],
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
            request: request,
          );
        }
        if (failNetwork) throw http.ClientException('respuesta perdida');
        if (rejectCode != null) {
          return http.Response(
            jsonEncode({'code': rejectCode, 'message': 'Saldo cambio'}),
            400,
            headers: {'content-type': 'application/json'},
            request: request,
          );
        }
        return http.Response(
          jsonEncode({'status': 'success', 'estado': 2}),
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        );
      }),
    );
  });
  tearDown(() => client.dispose());

  test(
    'cobra el importe autorizado por servidor y no el total cacheado',
    () async {
      final service = PendingOrderPaymentV1Service(client: client);
      final quote = await service.prepare(order.copyWith(total: 99999));
      await service.confirm(quote);
      final sent = requests.last;
      expect(sent['pagos'][0]['monto_nativo'], '12.00');
      expect(sent['pagos'][0]['moneda'], 'USD');
      expect(sent['client_uuid_venta'], '00000000-0000-4000-8000-000000000001');
      expect(requests.map((r) => r['accion']), ['contexto', 'cobrar']);
    },
  );

  test('pendiente 1000 mas 200 sin abonos confirma 1200 completos', () async {
    nativeAmount = '1200.00';
    currency = 'CUP';
    final service = PendingOrderPaymentV1Service(client: client);
    final quote = await service.prepare(order.copyWith(total: 200));
    await service.confirm(quote);
    expect(requests.last['pagos'][0]['monto_nativo'], '1200.00');
    expect(requests.last['pagos'][0]['moneda'], 'CUP');
  });

  test(
    'respuesta perdida conserva payload y clave incluso con otra instancia',
    () async {
      final service = PendingOrderPaymentV1Service(client: client);
      final quote = await service.prepare(order);
      failNetwork = true;
      await expectLater(
        service.confirm(quote),
        throwsA(isA<http.ClientException>()),
      );
      final sent = Map<String, dynamic>.from(requests.last);
      final retryService = PendingOrderPaymentV1Service(client: client);
      final retry = await retryService.prepare(order.copyWith(items: []));
      expect(retry['reintento'], true);
      expect(retry['solicitud'], sent);
      failNetwork = false;
      await retryService.confirm(retry);
      expect(requests.last, sent);
      expect(requests.where((r) => r['accion'] == 'contexto'), hasLength(1));
    },
  );

  test(
    'rechazo transaccional libera intento y exige revisar un saldo nuevo',
    () async {
      final service = PendingOrderPaymentV1Service(client: client);
      final quote = await service.prepare(order);
      rejectCode = '40001';
      await expectLater(
        service.confirm(quote),
        throwsA(isA<PostgrestException>()),
      );
      rejectCode = null;
      final next = await service.prepare(order);
      expect(next['reintento'], false);
      expect(
        next['solicitud']['client_uuid'],
        isNot(quote['solicitud']['client_uuid']),
      );
    },
  );

  test(
    'lectura incompleta exige recargar antes de cotizar un cobro nuevo',
    () async {
      final incomplete = fixtures
          .orden(
            version: 'producto-v1',
            items: [fixtures.item(idProducto: 101, precio: 12, cantidad: 1)],
          )
          .copyWith(operationId: 901);
      final service = PendingOrderPaymentV1Service(client: client);
      await expectLater(service.prepare(incomplete), throwsStateError);
      expect(requests, isEmpty);
    },
  );

  test('offline con cache vacio no inventa saldo ni envia pagos', () async {
    final service = PendingOrderPaymentV1Service(
      client: client,
      preferences: _OfflinePreferences(),
    );
    await expectLater(service.prepare(order), throwsStateError);
    expect(requests, isEmpty);
  });

  test(
    'cuenta por cobrar real permanece bloqueada sin registrar dinero',
    () async {
      cxc = true;
      final service = PendingOrderPaymentV1Service(client: client);
      await expectLater(service.prepare(order), throwsStateError);
      expect(requests.map((r) => r['accion']), ['contexto']);
    },
  );
}
