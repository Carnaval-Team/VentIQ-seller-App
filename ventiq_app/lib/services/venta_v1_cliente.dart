import 'package:supabase_flutter/supabase_flutter.dart';

import '../money/venta_v1_envio.dart';
import '../utils/uuid_generator.dart';
import 'user_preferences_service.dart';

/// Alta y cobro producto-v1. La clave se guarda antes del primer envío.
/// El alta diferida no escribe pagos; el cobro se registra justo después,
/// con la misma solicitud, para que el desglose quede en app_dat_pago_venta.
class VentaV1Cliente {
  static Future<Map<String, dynamic>> enviar({
    required String orderId,
    required Map<String, dynamic> orderData,
    required List<Map<String, dynamic>> lineas,
    required int idTienda,
    required int idTpv,
    required int idVendedor,
    required String origen,
    required UserPreferencesService prefs,
  }) async {
    if (orderId.isEmpty) {
      return {
        'success': false,
        'retenida': true,
        'error': 'La orden no tiene identidad. No se envio.',
      };
    }
    var intento = await prefs.leerIntentoVentaV1(orderId);
    final guardada = orderData['solicitud_v1'];
    if (intento == null && guardada is Map) {
      intento = Map<String, dynamic>.from(guardada);
    }
    if (intento == null) {
      final clientUuid = _uuid(orderData['client_uuid']) ?? UuidGenerator.v4();
      final pagoUuid =
          _uuid(orderData['client_uuid_pago']) ?? UuidGenerator.v4();
      final politica = await prefs.getPoliticaMoneda() ?? <String, dynamic>{};
      final venta = SolicitudV1.venta(
        clientUuid: clientUuid,
        idTienda: idTienda,
        idTpv: idTpv,
        idVendedor: idVendedor,
        politica: politica,
        lineas: lineas,
        origen: origen,
      );
      if (venta == null) {
        return {
          'success': false,
          'retenida': true,
          'error': 'Falta la constancia de la politica. La orden se conserva.',
        };
      }
      intento = {
        'venta': venta,
        'pago': null,
        'client_uuid': clientUuid,
        'client_uuid_pago': pagoUuid,
      };
      orderData['client_uuid'] = clientUuid;
      orderData['client_uuid_pago'] = pagoUuid;
      orderData['solicitud_v1'] = intento;
      await prefs.guardarIntentoVentaV1(orderId, intento);
      await prefs.patchPendingOrder(orderId, {
        'client_uuid': clientUuid,
        'client_uuid_pago': pagoUuid,
        'solicitud_v1': intento,
      });
    }

    final venta = intento['venta'];
    if (venta is! Map || venta['cobro_diferido'] != true) {
      return _solicitudAnterior();
    }
    final pagoGuardado = intento['pago'];
    if (pagoGuardado != null) {
      if (pagoGuardado is Map &&
          pagoGuardado['version_monetaria'] == 'producto-v1') {
        return _registrarPago(Map<String, dynamic>.from(pagoGuardado));
      }
      return _solicitudAnterior();
    }
    try {
      final ventaResp = await Supabase.instance.client.rpc(
        'fn_m01_registrar_orden_pendiente_v1',
        params: {'p_solicitud': Map<String, dynamic>.from(venta)},
      );
      final op = _operacion(ventaResp);
      if (op == null) {
        return {
          'success': false,
          'retenida': true,
          'error':
              'La alta v1 no devolvio la operacion. No se uso el registro anterior.',
        };
      }
      orderData['_operation_id'] = op;
      final pago = _pagoDeLineas(
        lineas,
        clientUuid: venta['client_uuid']?.toString() ?? '',
        pagoUuid: _uuid(intento['client_uuid_pago']) ?? UuidGenerator.v4(),
      );
      if (pago == null) {
        final grupos = CheckoutV1.agrupar(VentaV1Lineas.desdeMapas(lineas));
        if (grupos.isEmpty) return {'success': true, 'operationId': op};
        return {
          'success': false,
          'retenida': true,
          'error':
              'La orden quedo creada, pero el pago no cuadra con las lineas. Reintenta la misma venta.',
        };
      }
      intento['pago'] = pago;
      orderData['solicitud_v1'] = intento;
      await prefs.guardarIntentoVentaV1(orderId, intento);
      await prefs.patchPendingOrder(orderId, {'solicitud_v1': intento});
      final cobro = await _registrarPago(pago);
      if (cobro['success'] == true) {
        return {'success': true, 'operationId': op};
      }
      return cobro;
    } catch (error) {
      return {'success': false, 'retenida': true, 'error': error.toString()};
    }
  }

  static Map<String, dynamic> _solicitudAnterior() {
    return {
      'success': false,
      'retenida': true,
      'error':
          'Solicitud anterior sin contrato diferido verificable. Revisa sus cobros antes de reenviar; no se modificaron sus datos.',
    };
  }

  /// Cobro que cuadra con las líneas ya enviadas. Null si no hay importe.
  static Map<String, dynamic>? _pagoDeLineas(
    List<Map<String, dynamic>> lineas, {
    required String clientUuid,
    required String pagoUuid,
  }) {
    if (clientUuid.isEmpty || pagoUuid.isEmpty) return null;
    final grupos = CheckoutV1.agrupar(VentaV1Lineas.desdeMapas(lineas));
    if (grupos.isEmpty) return null;
    if (grupos.any((grupo) => grupo.medio == null)) return null;
    return SolicitudV1.pagos(
      clientUuid: clientUuid,
      pagoUuid: pagoUuid,
      grupos: grupos,
    );
  }

  static Future<Map<String, dynamic>> _registrarPago(
    Map<String, dynamic> pago,
  ) async {
    try {
      final resp = await Supabase.instance.client.rpc(
        'fn_m01_registrar_pagos_v1',
        params: {'p_solicitud': pago},
      );
      final op = _operacion(resp);
      if (op == null) {
        return {
          'success': false,
          'retenida': true,
          'error':
              'La orden quedo creada, pero el pago no se registro. Reintenta la misma venta, sin cobrar de nuevo.',
        };
      }
      return {'success': true, 'operationId': op};
    } catch (error) {
      return {
        'success': false,
        'retenida': true,
        'error':
            'La orden quedo creada, pero el pago no se registro. Reintenta la misma venta, sin cobrar de nuevo. $error',
      };
    }
  }

  static String? _uuid(dynamic value) {
    final text = value?.toString() ?? '';
    if (text.isEmpty) return null;
    return text;
  }

  static int? _operacion(dynamic response) {
    if (response is! Map) return null;
    if (response['status'] != 'success') return null;
    final id = response['id_operacion'];
    if (id is int) return id;
    if (id is num) return id.toInt();
    return null;
  }
}
