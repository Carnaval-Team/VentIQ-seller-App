import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/cxc_cliente.dart';
import 'user_preferences_service.dart';

/// Servicio de Cuentas por Cobrar (ventas a "pago pendiente" / fiado).
///
/// Se apoya en app_dat_operacion_venta.es_pagada + app_dat_pago_venta (ya
/// existentes) y en las funciones RPC fn_cxc_* creadas en
/// docs/migrations/10_cuentas_por_cobrar.sql.
class CxcService {
  static final SupabaseClient _supabase = Supabase.instance.client;
  static final UserPreferencesService _prefsService = UserPreferencesService();

  /// Lista los clientes con saldo pendiente en la tienda actual.
  static Future<List<CxcCliente>> listarClientesConSaldo() async {
    try {
      final idTienda = await _prefsService.getIdTienda();
      if (idTienda == null) {
        throw Exception('No se encontró la tienda del usuario');
      }

      final response = await _supabase.rpc(
        'fn_cxc_listar_clientes',
        params: {'p_id_tienda': idTienda},
      );

      if (response is! List) return [];
      return response
          .map((e) => CxcCliente.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (e) {
      print('❌ Error listando clientes con CxC: $e');
      rethrow;
    }
  }

  /// Historial completo (pagadas y pendientes) de ventas a crédito de un
  /// cliente.
  static Future<List<CxcVenta>> historialCliente(int idCliente) async {
    try {
      final response = await _supabase.rpc(
        'fn_cxc_historial_cliente',
        params: {'p_id_cliente': idCliente},
      );

      if (response is! List) return [];
      return response
          .map((e) => CxcVenta.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (e) {
      print('❌ Error obteniendo historial CxC del cliente $idCliente: $e');
      return [];
    }
  }

  /// Saldo total pendiente de un cliente.
  static Future<double> saldoCliente(int idCliente) async {
    try {
      final response = await _supabase.rpc(
        'fn_cxc_saldo_cliente',
        params: {'p_id_cliente': idCliente},
      );
      return (response as num?)?.toDouble() ?? 0.0;
    } catch (e) {
      print('❌ Error obteniendo saldo CxC del cliente $idCliente: $e');
      return 0.0;
    }
  }

  /// Obtiene el estado actual de bloqueo de un cliente.
  static Future<bool> estaBloqueado(int idCliente) async {
    try {
      // Los clientes de CxC viven en app_dat_cliente_cxc, una tabla
      // independiente de app_dat_clientes.
      final response = await _supabase
          .from('app_dat_cliente_cxc')
          .select('bloqueado_cxc')
          .eq('id', idCliente)
          .maybeSingle();
      return response?['bloqueado_cxc'] == true;
    } catch (e) {
      print('❌ Error obteniendo estado de bloqueo del cliente $idCliente: $e');
      return false;
    }
  }

  /// Bloquea o desbloquea a un cliente para que no se le puedan seguir
  /// generando nuevas cuentas por cobrar.
  static Future<void> setBloqueoCliente(
    int idCliente,
    bool bloqueado,
  ) async {
    await _supabase.rpc(
      'fn_cxc_set_bloqueo_cliente',
      params: {'p_id_cliente': idCliente, 'p_bloqueado': bloqueado},
    );
  }

  /// Registra un cobro/liquidación para un cliente.
  ///
  /// Si [distribucion] es null, el monto se aplica automáticamente en modo
  /// FIFO a las ventas pendientes más antiguas. Si se provee, debe ser una
  /// lista de mapas {'id_operacion_venta': id, 'monto': monto} con la
  /// distribución exacta elegida por el admin.
  static Future<Map<String, dynamic>> registrarLiquidacion({
    required int idCliente,
    required double monto,
    required int idMedioPago,
    String? referencia,
    String? observaciones,
    List<Map<String, dynamic>>? distribucion,
  }) async {
    final idTienda = await _prefsService.getIdTienda();
    if (idTienda == null) {
      throw Exception('No se encontró la tienda del usuario');
    }
    final userId = _supabase.auth.currentUser?.id;
    if (userId == null) {
      throw Exception('No hay usuario autenticado');
    }

    final response = await _supabase.rpc(
      'fn_cxc_registrar_liquidacion',
      params: {
        'p_id_cliente': idCliente,
        'p_id_tienda': idTienda,
        'p_monto': monto,
        'p_id_medio_pago': idMedioPago,
        'p_referencia': referencia,
        'p_creado_por': userId,
        'p_observaciones': observaciones,
        'p_distribucion': distribucion,
      },
    );

    return Map<String, dynamic>.from(response as Map);
  }

  static Future<List<Map<String, dynamic>>> listarSolicitudesPendientes() async {
    final idTienda = await _prefsService.getIdTienda();
    if (idTienda == null) {
      throw Exception('No se encontró la tienda del usuario');
    }
    final response = await _supabase.rpc(
      'fn_cxc_solicitud_listar_pendientes',
      params: {'p_id_tienda': idTienda},
    );
    if (response is! List) return [];
    return [
      for (final row in response)
        if (row is Map) Map<String, dynamic>.from(row),
    ];
  }

  static Future<void> aprobarSolicitud(int id) async {
    await _supabase.rpc('fn_cxc_solicitud_aprobar', params: {'p_id': id});
  }

  static Future<void> denegarSolicitud(int id, {String? motivo}) async {
    await _supabase.rpc(
      'fn_cxc_solicitud_denegar',
      params: {'p_id': id, 'p_motivo': motivo},
    );
  }

  static Future<Map<String, dynamic>> configurarTpvCxc({
    required int idTpv,
    required bool puede,
    String? llave,
  }) async {
    final response = await _supabase.rpc(
      'fn_cxc_tpv_configurar',
      params: {
        'p_id_tpv': idTpv,
        'p_puede': puede,
        'p_llave': llave,
      },
    );
    return Map<String, dynamic>.from(response as Map);
  }

  static Future<double> montoCxcTurno({
    required int idTpv,
    required DateTime desde,
    DateTime? hasta,
  }) async {
    final fin = hasta ?? DateTime.now();
    final ventas = await _supabase
        .from('app_dat_operacion_venta')
        .select(
          'importe_total, version_monetaria, id_operacion, created_at, app_dat_operaciones!inner(created_at)',
        )
        .eq('id_tpv', idTpv)
        .eq('es_pagada', false)
        .not('id_cliente_cxc', 'is', null);
    final ids = <int>[];
    final montos = <int, double>{};
    final v1SinImporte = <int>[];
    for (final row in ventas as List) {
      if (row is! Map) continue;
      final op = row['app_dat_operaciones'];
      final fecha = DateTime.tryParse(
        (op is Map ? op['created_at'] : row['created_at'])?.toString() ?? '',
      );
      if (fecha == null) continue;
      if (fecha.isBefore(desde) || fecha.isAfter(fin)) continue;
      final idOp = (row['id_operacion'] as num?)?.toInt();
      if (idOp == null) continue;
      ids.add(idOp);
      final importe = (row['importe_total'] as num?)?.toDouble() ?? 0;
      montos[idOp] = importe;
      if (row['version_monetaria'] == 'producto-v1' && importe <= 0) {
        v1SinImporte.add(idOp);
      }
    }
    if (ids.isEmpty) return 0;
    if (v1SinImporte.isNotEmpty) {
      final lineas = await _supabase
          .from('app_dat_extraccion_productos')
          .select('id_operacion, importe_neto_cup_equivalente, importe')
          .inFilter('id_operacion', v1SinImporte);
      for (final row in lineas as List) {
        if (row is! Map) continue;
        final idOp = (row['id_operacion'] as num?)?.toInt();
        if (idOp == null) continue;
        final neto =
            (row['importe_neto_cup_equivalente'] as num?)?.toDouble() ??
            (row['importe'] as num?)?.toDouble() ??
            0;
        montos[idOp] = (montos[idOp] ?? 0) + neto;
      }
    }
    final sols = await _supabase
        .from('app_dat_cxc_solicitud')
        .select('id_operacion, estado')
        .inFilter('id_operacion', ids);
    final fuera = <int>{
      for (final row in sols as List)
        if (row is Map && row['estado'] != 'aprobada')
          (row['id_operacion'] as num).toInt(),
    };
    double total = 0;
    for (final id in ids) {
      if (fuera.contains(id)) continue;
      total += montos[id] ?? 0;
    }
    return total;
  }

  /// Detalle completo de una orden de CxC: cabecera, cliente, líneas y pagos.
  /// Un fallo se propaga; no se completa con datos inventados.
  static Future<Map<String, dynamic>> detalleOrden(int idOperacion) async {
    final idTienda = await _prefsService.getIdTienda();
    if (idTienda == null) {
      throw Exception('No se encontró la tienda del usuario');
    }

    final operacion = await _supabase
        .from('app_dat_operaciones')
        .select('id, id_tienda, uuid, created_at, observaciones')
        .eq('id', idOperacion)
        .maybeSingle();
    if (operacion == null) {
      throw Exception('No se encontró la orden #$idOperacion');
    }
    if ((operacion['id_tienda'] as num?)?.toInt() != idTienda) {
      throw Exception('La orden #$idOperacion no pertenece a esta tienda');
    }

    final venta = await _supabase
        .from('app_dat_operacion_venta')
        .select(
          'id_operacion, id_tpv, denominacion, importe_total, es_pagada, '
          'id_cliente, id_cliente_cxc, version_monetaria, codigo_promocion',
        )
        .eq('id_operacion', idOperacion)
        .maybeSingle();
    if (venta == null) {
      throw Exception('La orden #$idOperacion no tiene registro de venta');
    }

    Map<String, dynamic>? tpv;
    final idTpv = (venta['id_tpv'] as num?)?.toInt();
    if (idTpv != null) {
      tpv = await _supabase
          .from('app_dat_tpv')
          .select('id, denominacion')
          .eq('id', idTpv)
          .maybeSingle();
    }

    Map<String, dynamic>? clienteCxc;
    final idClienteCxc = (venta['id_cliente_cxc'] as num?)?.toInt();
    if (idClienteCxc != null) {
      clienteCxc = await _supabase
          .from('app_dat_cliente_cxc')
          .select(
            'id, codigo_cliente, nombre_completo, telefono, documento_identidad, bloqueado_cxc',
          )
          .eq('id', idClienteCxc)
          .maybeSingle();
    }

    final lineasRaw = await _supabase
        .from('app_dat_extraccion_productos')
        .select(
          'id, id_producto, cantidad, precio_unitario, importe, '
          'moneda_venta, precio_unitario_nativo, precio_unitario_neto_nativo, '
          'importe_neto_nativo, importe_neto_cup_equivalente, tasa_cambio_cup, '
          'id_medio_pago_seleccionado, version_monetaria, '
          'app_dat_producto(denominacion)',
        )
        .eq('id_operacion', idOperacion)
        .order('id');
    final lineas = <Map<String, dynamic>>[];
    final medioIds = <int>{};
    for (final row in lineasRaw as List) {
      if (row is! Map) continue;
      final linea = Map<String, dynamic>.from(row);
      final producto = linea['app_dat_producto'];
      if (producto is Map) {
        linea['producto_nombre'] = producto['denominacion'];
      }
      final idMedio = (linea['id_medio_pago_seleccionado'] as num?)?.toInt();
      if (idMedio != null) medioIds.add(idMedio);
      lineas.add(linea);
    }

    final pagosRaw = await _supabase
        .from('app_dat_pago_venta')
        .select(
          'id, monto, moneda, monto_cup_equivalente, referencia_pago, '
          'fecha_pago, created_at, id_medio_pago, '
          'app_nom_medio_pago(denominacion)',
        )
        .eq('id_operacion_venta', idOperacion)
        .order('created_at');
    final pagos = <Map<String, dynamic>>[];
    for (final row in pagosRaw as List) {
      if (row is! Map) continue;
      final pago = Map<String, dynamic>.from(row);
      final medio = pago['app_nom_medio_pago'];
      if (medio is Map) {
        pago['medio_pago'] = medio['denominacion'];
      }
      pagos.add(pago);
    }

    if (medioIds.isNotEmpty) {
      final medios = await _supabase
          .from('app_nom_medio_pago')
          .select('id, denominacion')
          .inFilter('id', medioIds.toList());
      final porId = <int, String>{};
      for (final medio in medios as List) {
        if (medio is! Map) continue;
        final id = (medio['id'] as num?)?.toInt();
        if (id == null) continue;
        porId[id] = medio['denominacion']?.toString() ?? '';
      }
      for (final linea in lineas) {
        final idMedio = (linea['id_medio_pago_seleccionado'] as num?)?.toInt();
        if (idMedio != null) linea['medio_pago'] = porId[idMedio];
      }
    }

    Map<String, dynamic>? solicitud;
    try {
      solicitud = await _supabase
          .from('app_dat_cxc_solicitud')
          .select(
            'id, estado, via, monto, autorizado_por_nombre, autorizado_en, '
            'motivo_denegacion, created_at',
          )
          .eq('id_operacion', idOperacion)
          .maybeSingle();
    } catch (e) {
      throw Exception('No se pudo leer la solicitud de CxC: $e');
    }

    final estados = await _supabase
        .from('app_dat_estado_operacion')
        .select('estado, created_at')
        .eq('id_operacion', idOperacion)
        .order('created_at', ascending: false)
        .limit(1);
    Map<String, dynamic>? estadoActual;
    if (estados.isNotEmpty) {
      estadoActual = Map<String, dynamic>.from(estados.first);
    }

    Map<String, dynamic>? vendedor;
    final uuid = operacion['uuid']?.toString();
    if (uuid != null && uuid.isNotEmpty) {
      vendedor = await _supabase
          .from('app_dat_trabajadores')
          .select('nombres, apellidos')
          .eq('uuid', uuid)
          .maybeSingle();
    }

    return {
      'operacion': Map<String, dynamic>.from(operacion),
      'venta': Map<String, dynamic>.from(venta),
      'tpv': tpv,
      'cliente_cxc': clienteCxc,
      'lineas': lineas,
      'pagos': pagos,
      'solicitud': solicitud,
      'estado': estadoActual,
      'vendedor': vendedor,
    };
  }

  /// Saldo de la venta nueva, separado por moneda. Un fallo no se informa como cero.
  static Future<List<Map<String, dynamic>>> saldosProductoV1(int idCliente) async {
    final response = await _supabase.rpc(
      'fn_m01_cxc_saldo_v1',
      params: {'p_id_cliente': idCliente},
    );
    if (response is! List) {
      throw Exception('El saldo por moneda no esta disponible');
    }
    return [
      for (final row in response)
        if (row is Map) Map<String, dynamic>.from(row),
    ];
  }
}
