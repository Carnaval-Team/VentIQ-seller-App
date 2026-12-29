import 'dart:math';

import 'package:supabase_flutter/supabase_flutter.dart';

/// Error de negocio o de red del módulo de Gastos. Conserva el código HINT que
/// envía PostgreSQL (`GASTO_*`) para que la pantalla pueda mostrarlo.
class GastosException implements Exception {
  final String codigo;
  final String mensaje;

  const GastosException(this.mensaje, {this.codigo = ''});

  @override
  String toString() => mensaje;
}

GastosException errorGastos(Object error) {
  if (error is GastosException) return error;
  if (error is PostgrestException) {
    final mensaje = error.message.trim().isNotEmpty
        ? error.message.trim()
        : (error.hint ?? 'Error del servidor');
    return GastosException(mensaje, codigo: error.hint ?? error.code ?? '');
  }
  final texto = error.toString();
  if (texto.contains('SocketException') ||
      texto.contains('ClientException') ||
      texto.contains('TimeoutException') ||
      texto.contains('Failed host lookup')) {
    return const GastosException(
      'No se pudo conectar con el servidor. Reintente.',
      codigo: 'RED',
    );
  }
  return GastosException(
    texto.replaceFirst('Exception: ', '').trim(),
    codigo: 'DESCONOCIDO',
  );
}

/// Acceso a las RPC de `lib/sql/finanzas/02_gastos_funciones.sql`.
/// No hay fallbacks ni datos inventados: cualquier fallo se propaga como
/// [GastosException] para que la pantalla muestre el error y permita reintentar.
class GastosService {
  static final GastosService _instance = GastosService._internal();
  factory GastosService() => _instance;
  GastosService._internal();

  final SupabaseClient _supabase = Supabase.instance.client;

  Future<T> _ejecutar<T>(Future<T> Function() accion) async {
    try {
      return await accion();
    } catch (e) {
      throw errorGastos(e);
    }
  }

  /// UUID v4 para la clave de idempotencia del alta. Se crea una vez por
  /// formulario y se reutiliza en los reintentos.
  String nuevoUuid() {
    final r = Random.secure();
    String h(int n) =>
        List.generate(n, (_) => r.nextInt(16).toRadixString(16)).join();
    return '${h(8)}-${h(4)}-4${h(3)}-'
        '${(8 + r.nextInt(4)).toRadixString(16)}${h(3)}-${h(12)}';
  }

  /// Subcategorías comunes (id_tienda NULL) y propias de la tienda.
  Future<List<Map<String, dynamic>>> subcategorias(int idTienda) {
    return _ejecutar(() async {
      final response = await _supabase
          .from('app_nom_subcategoria_gasto')
          .select(
            'id, id_categoria_gasto, denominacion, descripcion, naturaleza, '
            'funcion, relacion_operacion, comportamiento, sale_dinero, aviso, '
            'id_tienda, app_nom_categoria_gasto!inner(id, denominacion)',
          )
          .or('id_tienda.is.null,id_tienda.eq.$idTienda')
          .order('denominacion');
      return response
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList(growable: false);
    });
  }

  /// Cuentas desde las que se puede pagar, con saldo. El servidor decide qué
  /// cuentas permite el plan de la tienda (Fondo de Inversión: plan Avanzado).
  Future<List<Map<String, dynamic>>> cuentas(int idTienda) {
    return _ejecutar(() async {
      final response = await _supabase.rpc(
        'fn_gasto_cuentas',
        params: {'p_id_tienda': idTienda},
      );
      if (response is! List) return const <Map<String, dynamic>>[];
      return response
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(growable: false);
    });
  }

  Future<Map<String, dynamic>> listar({
    required int idTienda,
    String? desde,
    String? hasta,
    String estado = 'confirmado',
    String? busqueda,
    List<int>? subcategorias,
    String? moneda,
    String? origen,
    Map<String, dynamic>? dimensiones,
    int limit = 50,
    int offset = 0,
  }) {
    return _ejecutar(() async {
      final response = await _supabase.rpc(
        'fn_gasto_listar',
        params: {
          'p_id_tienda': idTienda,
          'p_desde': desde,
          'p_hasta': hasta,
          'p_estado': estado,
          'p_busqueda': busqueda,
          'p_subcategorias': subcategorias,
          'p_moneda': moneda,
          'p_origen': origen,
          'p_dimensiones': dimensiones,
          'p_limit': limit,
          'p_offset': offset,
        },
      );
      if (response is! Map) {
        throw const GastosException('Respuesta inválida del servidor');
      }
      return Map<String, dynamic>.from(response);
    });
  }

  Future<Map<String, dynamic>> registrar({
    required int idTienda,
    required String clientUuid,
    required int idSubcategoria,
    required num monto,
    required String moneda,
    required String fecha,
    required String descripcion,
    required String origen,
    int? idCuenta,
    int? idMedioPago,
    String? beneficiario,
    String? comprobante,
    int? idCentroCosto,
    Map<String, dynamic>? dimensiones,
    bool confirmaCuentaInversor = false,
  }) {
    return _ejecutar(() async {
      final response = await _supabase.rpc(
        'fn_gasto_registrar',
        params: {
          'p_id_tienda': idTienda,
          'p_client_uuid': clientUuid,
          'p_id_subcategoria': idSubcategoria,
          'p_monto': monto,
          'p_moneda': moneda,
          'p_fecha': fecha,
          'p_descripcion': descripcion,
          'p_origen': origen,
          'p_id_cuenta': idCuenta,
          'p_id_medio_pago': idMedioPago,
          'p_beneficiario': beneficiario,
          'p_comprobante': comprobante,
          'p_id_centro_costo': idCentroCosto,
          'p_dimensiones': dimensiones,
          'p_confirma_cuenta_inversor': confirmaCuentaInversor,
        },
      );
      if (response is! Map) {
        throw const GastosException('Respuesta inválida del servidor');
      }
      return Map<String, dynamic>.from(response);
    });
  }

  Future<Map<String, dynamic>> editar({
    required int idGasto,
    required Map<String, dynamic> cambios,
  }) {
    return _ejecutar(() async {
      final response = await _supabase.rpc(
        'fn_gasto_editar',
        params: {'p_id_gasto': idGasto, 'p_cambios': cambios},
      );
      if (response is! Map) {
        throw const GastosException('Respuesta inválida del servidor');
      }
      return Map<String, dynamic>.from(response);
    });
  }

  Future<Map<String, dynamic>> anular({
    required int idGasto,
    required String motivo,
  }) {
    return _ejecutar(() async {
      final response = await _supabase.rpc(
        'fn_gasto_anular',
        params: {'p_id_gasto': idGasto, 'p_motivo': motivo},
      );
      if (response is! Map) {
        throw const GastosException('Respuesta inválida del servidor');
      }
      return Map<String, dynamic>.from(response);
    });
  }

  Future<List<Map<String, dynamic>>> historial(int idGasto) {
    return _ejecutar(() async {
      final response = await _supabase.rpc(
        'fn_gasto_historial',
        params: {'p_id_gasto': idGasto},
      );
      if (response is! List) return const <Map<String, dynamic>>[];
      return response
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(growable: false);
    });
  }

  Future<List<Map<String, dynamic>>> centrosCosto(int idTienda) {
    return _ejecutar(() async {
      final response = await _supabase
          .from('app_cont_centro_costo')
          .select('id, denominacion, descripcion')
          .eq('id_tienda', idTienda)
          .order('denominacion');
      return response
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList(growable: false);
    });
  }

  Future<List<String>> monedas() {
    return _ejecutar(() async {
      final response = await _supabase
          .from('monedas')
          .select('codigo')
          .eq('activo', true)
          .order('codigo');
      return response
          .map((e) => ((e as Map)['codigo'] ?? '').toString().trim())
          .where((e) => e.isNotEmpty)
          .toList(growable: false);
    });
  }

  /// Límite de gasto por tienda. `puede_editar` lo decide el servidor:
  /// dueño de la tienda o superadmin activo.
  Future<Map<String, dynamic>> leerLimite(int idTienda) {
    return _ejecutar(() async {
      final response = await _supabase.rpc(
        'fn_gasto_limite_leer',
        params: {'p_id_tienda': idTienda},
      );
      if (response is! Map) {
        throw const GastosException('Respuesta inválida del servidor');
      }
      return Map<String, dynamic>.from(response);
    });
  }

  /// `null` deja la tienda sin límite (P3: sin límite no hay aprobación).
  Future<Map<String, dynamic>> guardarLimite({
    required int idTienda,
    required num? limiteCup,
  }) {
    return _ejecutar(() async {
      final response = await _supabase.rpc(
        'fn_gasto_limite_guardar',
        params: {
          'p_id_tienda': idTienda,
          'p_limite_cup': limiteCup,
        },
      );
      if (response is! Map) {
        throw const GastosException('Respuesta inválida del servidor');
      }
      return Map<String, dynamic>.from(response);
    });
  }

  Future<List<Map<String, dynamic>>> aprobaciones({
    required int idTienda,
    int? estado,
  }) {
    return _ejecutar(() async {
      final response = await _supabase.rpc(
        'fn_fin_listar_aprobaciones',
        params: {'p_id_tienda': idTienda, 'p_estado': estado},
      );
      if (response is! List) return const <Map<String, dynamic>>[];
      return response
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(growable: false);
    });
  }

  /// `estado`: 2 aprueba, 3 rechaza. En el servidor solo lo permite el dueño
  /// o un superadmin; la UI no reemplaza esa comprobación.
  Future<bool> resolverAprobacion({
    required int idAprobacion,
    required int estado,
    String? motivo,
  }) {
    return _ejecutar(() async {
      final response = await _supabase.rpc(
        'fn_fin_resolver_aprobacion',
        params: {
          'p_id_aprobacion': idAprobacion,
          'p_estado': estado,
          'p_motivo': motivo,
        },
      );
      return response == true;
    });
  }

  // Fase 3: bandeja de Salidas de caja.
  Future<Map<String, dynamic>> pendientes({
    required int idTienda,
    String? desde,
    String? hasta,
    String clasificacion = 'pendiente',
    int limit = 50,
    int offset = 0,
  }) {
    return _ejecutar(() async {
      final response = await _supabase.rpc(
        'fn_gasto_pendientes',
        params: {
          'p_id_tienda': idTienda,
          'p_desde': desde,
          'p_hasta': hasta,
          'p_clasificacion': clasificacion,
          'p_limit': limit,
          'p_offset': offset,
        },
      );
      if (response is! Map) {
        throw const GastosException('Respuesta inválida del servidor');
      }
      return Map<String, dynamic>.from(response);
    });
  }

  Future<Map<String, dynamic>> clasificarEgresos({
    required int idTienda,
    required List<int> ids,
    required String clasificacion,
    int? idSubcategoria,
    String? nota,
    int? idCentroCosto,
    Map<String, dynamic>? dimensiones,
  }) {
    return _ejecutar(() async {
      final response = await _supabase.rpc(
        'fn_gasto_clasificar_egresos',
        params: {
          'p_id_tienda': idTienda,
          'p_ids': ids,
          'p_clasificacion': clasificacion,
          'p_id_subcategoria': idSubcategoria,
          'p_nota': nota,
          'p_id_centro_costo': idCentroCosto,
          'p_dimensiones': dimensiones,
        },
      );
      if (response is! Map) {
        throw const GastosException('Respuesta inválida del servidor');
      }
      return Map<String, dynamic>.from(response);
    });
  }
}
