import 'dart:convert';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/order.dart';
import '../utils/uuid_generator.dart';
import 'user_preferences_service.dart';

class PendingOrderPaymentV1Service {
  final SupabaseClient? _client;
  final UserPreferencesService _preferences;

  PendingOrderPaymentV1Service({
    SupabaseClient? client,
    UserPreferencesService? preferences,
  }) : _client = client,
       _preferences = preferences ?? UserPreferencesService();

  SupabaseClient get client => _client ?? Supabase.instance.client;
  String _key(int operationId) =>
      'saldo:${client.rest.url}:${client.auth.currentUser?.id}:$operationId';

  Future<void> _requireOnline() async {
    if (await _preferences.shouldUseLocalData()) {
      throw StateError(
        'El cobro del saldo requiere conexion. No se registro ningun pago.',
      );
    }
  }

  Future<Map<String, dynamic>> prepare(Order order) async {
    if (order.versionMonetaria != 'producto-v1' || order.operationId == null) {
      throw StateError('La orden no tiene identidad producto-v1 sincronizada.');
    }
    await _requireOnline();
    final saved = await _preferences.leerIntentoVentaV1(
      _key(order.operationId!),
    );
    if (saved?['solicitud'] is Map) {
      return {
        'solicitud': Map<String, dynamic>.from(saved!['solicitud']),
        'reintento': true,
      };
    }
    final activeItems = order.items.where((item) => item.cantidad > 0);
    if (activeItems.isEmpty ||
        activeItems.any((item) => item.seleccion == null)) {
      throw StateError(
        'Falta el detalle monetario de la orden. Recarga antes de confirmar.',
      );
    }
    final result = await client.rpc(
      'fn_m01_confirmar_orden_pendiente_v1',
      params: {
        'p_solicitud': {
          'version_monetaria': 'producto-v1',
          'accion': 'contexto',
          'id_operacion': order.operationId,
        },
      },
    );
    if (result is! Map ||
        result['status'] != 'success' ||
        result['pagos'] is! List ||
        result['client_uuid_venta'] is! String) {
      throw StateError(
        'No se pudo verificar el saldo nativo. Recarga la orden.',
      );
    }
    if (result['cuenta_por_cobrar'] == true) {
      throw StateError(
        'Las cuentas por cobrar se gestionan desde administracion.',
      );
    }
    return {
      'reintento': false,
      'solicitud': {
        'version_monetaria': 'producto-v1',
        'accion': 'cobrar',
        'id_operacion': order.operationId,
        'client_uuid': UuidGenerator.v4(),
        'client_uuid_venta': result['client_uuid_venta'],
        'pagos': result['pagos'],
      },
    };
  }

  Future<void> confirm(Map<String, dynamic> quote) async {
    await _requireOnline();
    final request = Map<String, dynamic>.from(
      jsonDecode(jsonEncode(quote['solicitud'])),
    );
    final operationId = request['id_operacion'] as int;
    final key = _key(operationId);
    await _preferences.guardarIntentoVentaV1(key, {'solicitud': request});
    try {
      final result = await client.rpc(
        'fn_m01_confirmar_orden_pendiente_v1',
        params: {'p_solicitud': request},
      );
      if (result is! Map || result['status'] != 'success') {
        throw StateError(
          'No se confirmo el cobro. Reintenta la misma solicitud, sin cobrar de nuevo.',
        );
      }
      await _preferences.guardarIntentoVentaV1(key, {});
    } on PostgrestException catch (error) {
      if (['40001', '23514', '42501', '22023', '22P02'].contains(error.code)) {
        await _preferences.guardarIntentoVentaV1(key, {});
      }
      rethrow;
    }
  }
}
