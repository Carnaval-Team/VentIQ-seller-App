// T17 del §7.3 del plan (`tasks/plan_listas_precios_tpv.md`):
// cola de Admin Lite para listas de precios.
//
//   1. Un replay del mismo `client_uuid` es idempotente: se reutiliza el UUID
//      persistido y no se duplica la operación.
//   2. Un 42501 deja la operación rechazada y no reintentable, con el motivo
//      visible (historial local y pantalla de ops).
//   3. Una operación `tpv_price_upsert` vieja queda descartada y visible; no se
//      reintenta ni se borra en silencio.
//
// La cola y las secciones locales son un `Fake` de `OfflineDatabaseService`:
// estos tests no abren SQLite ni tocan datos reales.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:ventiq_app/screens/admin/admin_pending_ops_screen.dart';
import 'package:ventiq_app/services/admin_inventory_service.dart';
import 'package:ventiq_app/services/offline_database_service.dart';

const _uuid = '00000000-0000-4000-8000-0000000000aa';
const _uuidViejo = '00000000-0000-4000-8000-0000000000bb';
const _userId = '00000000-0000-4000-8000-000000000031';

class _FakeDb extends Fake implements OfflineDatabaseService {
  _FakeDb({List<Map<String, dynamic>>? ops}) : _ops = ops ?? [];

  final List<Map<String, dynamic>> _ops;
  final Map<String, dynamic> _secciones = {};

  /// Orden de los eventos de la cola: sirve para probar que el `client_uuid`
  /// se persiste **antes** de llamar al servidor.
  final List<String> eventos = [];

  /// Si es `false`, `descartarOperacionesRetiradas` no barre: simula que la
  /// operación retirada ya estaba en la cola cuando el sync arrancó tarde.
  bool barrerRetiradas = true;

  List<Map<String, dynamic>> get ops => _ops;

  bool _pendiente(Map<String, dynamic> op) =>
      op['synced'] != 1 && op['discarded'] != 1;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> enqueueAdminOp({
    required String clientUuid,
    required String opType,
    required Map<String, dynamic> payload,
  }) async {
    eventos.add('enqueue:$opType');
    _ops.removeWhere((o) => o['client_uuid'] == clientUuid);
    _ops.add({
      'client_uuid': clientUuid,
      'op_type': opType,
      'payload': Map<String, dynamic>.from(payload),
      'synced': 0,
      'discarded': 0,
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  @override
  Future<List<Map<String, dynamic>>> getPendingAdminOps() async =>
      _ops.where(_pendiente).map((o) => Map<String, dynamic>.from(o)).toList();

  @override
  Future<int> countPendingAdminOps() async => _ops.where(_pendiente).length;

  @override
  Future<void> markAdminOpSynced(String clientUuid) async {
    eventos.add('synced:$clientUuid');
    for (final op in _ops) {
      if (op['client_uuid'] == clientUuid) op['synced'] = 1;
    }
  }

  @override
  Future<void> markAdminOpError(String clientUuid, String error) async {
    eventos.add('error:$clientUuid');
    for (final op in _ops) {
      if (op['client_uuid'] == clientUuid) op['last_error'] = error;
    }
  }

  @override
  Future<void> descartarAdminOp(
    String clientUuid, {
    required String motivo,
    String tipo = 'descartada',
  }) async {
    eventos.add('descartar:$tipo:$clientUuid');
    for (final op in _ops) {
      if (op['client_uuid'] != clientUuid) continue;
      op['discarded'] = 1;
      op['discard_kind'] = tipo;
      op['discard_reason'] = motivo;
    }
  }

  @override
  Future<int> descartarOperacionesRetiradas() async {
    if (!barrerRetiradas) return 0;
    var n = 0;
    for (final op in _ops) {
      if (op['op_type'] != OfflineDatabaseService.opTpvPriceRetirada) continue;
      if (!_pendiente(op)) continue;
      op['discarded'] = 1;
      op['discard_kind'] = 'descartada';
      op['discard_reason'] = OfflineDatabaseService.motivoTpvPriceRetirada;
      n++;
    }
    return n;
  }

  @override
  Future<List<Map<String, dynamic>>> getAdminOpsHistory({
    int limit = 100,
  }) async {
    final filas = _ops.map((o) {
      final map = Map<String, dynamic>.from(o);
      map['synced'] = o['synced'] == 1;
      map['discarded'] = o['discarded'] == 1;
      return map;
    }).toList();
    return filas.reversed.take(limit).toList();
  }

  @override
  Future<dynamic> getSection(String key) async => _secciones[key];

  @override
  Future<void> mergeSections(Map<String, dynamic> newData) async {
    _secciones.addAll(newData);
  }

  @override
  Future<Map<String, List<Map<String, dynamic>>>>
      getProductsGroupedByCategory() async => {};

  @override
  Future<int> reemplazarIdListaEnOpsPendientes({
    required int idTemporal,
    required int idReal,
  }) async {
    var n = 0;
    for (final op in _ops) {
      final payload = op['payload'];
      if (payload is! Map) continue;
      if ((payload['id_lista'] as num?)?.toInt() != idTemporal) continue;
      payload['id_lista'] = idReal;
      n++;
    }
    return n;
  }
}

String _encode(Object value) =>
    base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');

Future<SupabaseClient> _clienteAutenticado(
  Future<http.Response> Function(http.Request request) handler,
) async {
  final client = SupabaseClient(
    'https://example.supabase.co',
    'test-key',
    httpClient: MockClient(handler),
  );
  final token =
      '${_encode({'alg': 'HS256', 'typ': 'JWT'})}.'
      '${_encode({'sub': _userId, 'exp': DateTime.now().add(const Duration(hours: 2)).millisecondsSinceEpoch ~/ 1000})}'
      '.test-signature';
  await client.auth.setInitialSession(
    jsonEncode({
      'access_token': token,
      'refresh_token': 'test-refresh-token',
      'token_type': 'bearer',
      'user': {
        'id': _userId,
        'app_metadata': <String, dynamic>{},
        'user_metadata': <String, dynamic>{},
        'aud': 'authenticated',
        'created_at': '2026-01-01T00:00:00Z',
      },
    }),
  );
  return client;
}

http.Response _json(Object? cuerpo, int status, http.Request request) {
  return http.Response(
    jsonEncode(cuerpo),
    status,
    headers: {'content-type': 'application/json'},
    request: request,
  );
}

Map<String, dynamic> _op(
  String uuid,
  String tipo,
  Map<String, dynamic> payload,
) {
  return {
    'client_uuid': uuid,
    'op_type': tipo,
    'payload': payload,
    'synced': 0,
    'discarded': 0,
    'created_at': '2026-12-10T10:00:00.000',
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('el replay del mismo client_uuid es idempotente y no duplica la op', () async {
    final db = _FakeDb(
      ops: [
        _op(_uuid, AdminOpType.priceListItemsSave, {
          'id_lista': 5,
          'items': [
            {'id_producto': 11151, 'usd': 4.0},
          ],
        }),
      ],
    );
    var llamadas = 0;
    final uuidsEnviados = <String>[];
    final client = await _clienteAutenticado((request) async {
      llamadas++;
      final cuerpo = jsonDecode(request.body) as Map<String, dynamic>;
      uuidsEnviados.add(cuerpo['p_client_uuid'] as String);
      expect(request.url.path, '/rest/v1/rpc/fn_lista_precio_items_guardar');
      expect(cuerpo['p_origen'], 'admin_lite');
      if (llamadas == 1) {
        // Respuesta perdida / error transitorio: la operación sigue pendiente.
        return _json({'message': 'temporary failure'}, 503, request);
      }
      // El servidor reconoce el UUID y devuelve el resultado guardado.
      return _json({
        'success': true,
        'idempotent': true,
        'id_lista': 5,
        'id_lote': '00000000-0000-4000-8000-0000000000cc',
        'altas': 1,
        'cambios': 0,
        'bajas': 0,
      }, 200, request);
    });
    addTearDown(client.dispose);
    final service = AdminInventoryService.forTesting(
      client: client,
      database: db,
    );

    expect(await service.syncPendingOps(), 0);
    expect(db.ops, hasLength(1), reason: 'nada se pierde en el primer fallo');

    expect(await service.syncPendingOps(), 1);
    expect(llamadas, 2);
    expect(uuidsEnviados, [_uuid, _uuid], reason: 'reintento con el UUID persistido');
    expect(db.ops, hasLength(1), reason: 'el replay no crea otra operación');
    expect(db.ops.single['synced'], 1);
    expect(db.ops.single['discarded'], isNot(1));
  });

  test('el client_uuid se persiste antes de enviar la RPC', () async {
    final db = _FakeDb();
    final eventosServidor = <String>[];
    final client = await _clienteAutenticado((request) async {
      eventosServidor.add('rpc');
      final cuerpo = jsonDecode(request.body) as Map<String, dynamic>;
      expect(cuerpo['p_client_uuid'], isNotEmpty);
      return _json({'success': true, 'idempotent': false}, 200, request);
    });
    addTearDown(client.dispose);
    final service = AdminInventoryService.forTesting(
      client: client,
      database: db,
    );

    final resultado = await service.savePriceListItems(
      idLista: 5,
      items: [
        {'id_producto': 11151, 'usd': 4.0},
      ],
    );

    expect(resultado['pendiente'], isFalse);
    expect(db.eventos.first, 'enqueue:${AdminOpType.priceListItemsSave}');
    expect(eventosServidor, ['rpc']);
    expect(db.eventos, contains('synced:${db.ops.single['client_uuid']}'));

    // La marca optimista se limpia cuando la operación sube.
    final items = await db.getSection('price_list_items') as List;
    expect(items, hasLength(1));
    expect((items.single as Map)['id_producto'], 11151);
    expect((items.single as Map)['pending_local'], isFalse);
  });

  test('sin sesión la operación queda en cola y marcada pending_local', () async {
    final db = _FakeDb();
    var llamadas = 0;
    final client = SupabaseClient(
      'https://example.supabase.co',
      'test-key',
      httpClient: MockClient((request) async {
        llamadas++;
        return _json({'success': true, 'idempotent': false}, 200, request);
      }),
    );
    addTearDown(client.dispose);
    final service = AdminInventoryService.forTesting(
      client: client,
      database: db,
    );

    final resultado = await service.savePriceListItems(
      idLista: 5,
      items: [
        {'id_producto': 11151, 'usd': 4.0},
      ],
    );

    expect(resultado['pendiente'], isTrue);
    expect(llamadas, 0, reason: 'sin sesión no se llama a la RPC');
    expect(db.ops, hasLength(1));
    final items = await db.getSection('price_list_items') as List;
    expect((items.single as Map)['pending_local'], isTrue);
  });

  test('un 42501 deja la operación rechazada y no reintentable', () async {
    final db = _FakeDb(
      ops: [
        _op(_uuid, AdminOpType.priceListAdjustPercent, {
          'id_lista': 5,
          'porcentaje': 10,
          'ids_producto': null,
          'local_items': [
            {'id_producto': 11151, 'usd': 4.4},
          ],
        }),
      ],
    );
    var llamadas = 0;
    final client = await _clienteAutenticado((request) async {
      llamadas++;
      return _json({
        'code': '42501',
        'message': 'permission denied for function fn_lista_precio_ajuste_porcentaje',
      }, 400, request);
    });
    addTearDown(client.dispose);
    final service = AdminInventoryService.forTesting(
      client: client,
      database: db,
    );

    expect(await service.syncPendingOps(), 0);
    expect(llamadas, 1);

    final rechazada = db.ops.single;
    expect(rechazada['synced'], isNot(1));
    expect(rechazada['discarded'], 1);
    expect(rechazada['discard_kind'], 'rechazada');
    expect(rechazada['discard_reason'], contains('42501'));
    expect(db.eventos, contains('descartar:rechazada:$_uuid'));

    // No reintentable: el segundo sync no vuelve a llamar al servidor.
    expect(await service.syncPendingOps(), 0);
    expect(llamadas, 1);

    final historial = await db.getAdminOpsHistory();
    expect(historial.single['discarded'], isTrue);
    expect(historial.single['discard_kind'], 'rechazada');
    expect(
      historial.single['discard_reason']?.toString(),
      contains('42501'),
      reason: 'el motivo tiene que quedar visible en la pantalla de ops',
    );
  });

  test('una operación tpv_price_upsert vieja queda descartada', () async {
    final db = _FakeDb(
      ops: [
        _op(_uuidViejo, 'tpv_price_upsert', {
          'id_producto': 11151,
          'id_tpv': 2,
          'precio_venta_cup': 1600,
        }),
      ],
    );
    var llamadas = 0;
    final client = await _clienteAutenticado((request) async {
      llamadas++;
      return _json({'success': true, 'idempotent': false}, 200, request);
    });
    addTearDown(client.dispose);
    final service = AdminInventoryService.forTesting(
      client: client,
      database: db,
    );

    expect(await service.syncPendingOps(), 0);
    expect(llamadas, 0, reason: 'no se llama a la RPC del módulo retirado');

    final vieja = db.ops.single;
    expect(vieja['discarded'], 1);
    expect(vieja['discard_kind'], 'descartada');
    expect(
      vieja['discard_reason'],
      OfflineDatabaseService.motivoTpvPriceRetirada,
    );
    expect(vieja['synced'], isNot(1));
    expect(await db.countPendingAdminOps(), 0);

    // Tampoco se borra: sigue en el historial para que se pueda leer el motivo.
    final historial = await db.getAdminOpsHistory();
    expect(historial.single['client_uuid'], _uuidViejo);
    expect(historial.single['discarded'], isTrue);
  });

  test(
    'una tpv_price_upsert que llega al bucle del sync también se descarta',
    () async {
      final db = _FakeDb(
        ops: [
          _op(_uuidViejo, 'tpv_price_upsert', {
            'id_producto': 11151,
            'id_tpv': 2,
            'precio_venta_cup': 1600,
          }),
        ],
      )..barrerRetiradas = false;
      var llamadas = 0;
      final client = await _clienteAutenticado((request) async {
        llamadas++;
        return _json({'success': true, 'idempotent': false}, 200, request);
      });
      addTearDown(client.dispose);
      final service = AdminInventoryService.forTesting(
        client: client,
        database: db,
      );

      expect(await service.syncPendingOps(), 0);
      expect(llamadas, 0);
      expect(db.ops.single['discarded'], 1);
      expect(db.ops.single['discard_kind'], 'descartada');
    },
  );

  testWidgets('la pantalla de ops muestra la operación descartada y el motivo', (
    tester,
  ) async {
    final db = _FakeDb(
      ops: [
        _op(_uuidViejo, 'tpv_price_upsert', {
          'id_producto': 11151,
          'id_tpv': 2,
          'precio_venta_cup': 1600,
        }),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(home: AdminPendingOpsScreen(database: db)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Descartada'), findsOneWidget);
    expect(
      find.text(OfflineDatabaseService.motivoTpvPriceRetirada),
      findsOneWidget,
    );
    // Una operación descartada no ofrece el botón de borrar: queda visible.
    expect(find.byIcon(Icons.delete_outline), findsNothing);
  });
}
