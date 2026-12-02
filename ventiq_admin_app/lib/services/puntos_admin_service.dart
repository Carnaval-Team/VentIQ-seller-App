import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/puntos.dart';

/// Error de la API de puntos, con mensaje ya listo para enseñar al usuario.
///
/// La API vive en `public` con prefijo `fn_pts_` (fachadas `security invoker`
/// sobre el schema `pts`), porque PostgREST no expone `pts`.
class PuntosApiException implements Exception {
  PuntosApiException(this.mensaje);

  final String mensaje;

  @override
  String toString() => mensaje;
}

/// Acceso a la administración del programa de puntos desde el admin.
///
/// Todas las reglas de negocio (permisos, rangos, topes) las decide el
/// servidor; aquí solo se llama y se traduce. Un `ok=false` no es una
/// excepción: se devuelve para que la pantalla lo pinte.
class PuntosAdminService {
  static final SupabaseClient _supabase = Supabase.instance.client;

  /// La migración `08_public_api.sql` publica `fn_pts_*`. Si falta, PostgREST
  /// responde PGRST202 y conviene un mensaje que diga qué aplicar, no un
  /// "algo salió mal".
  static const String _mensajeSinMigracion =
      'El programa de puntos no está instalado en el servidor. '
      'Aplica sql_updates/puntos_globales/01 a 08.';

  String _traducir(Object error) {
    if (error is PostgrestException) {
      if (error.code == 'PGRST202' || error.code == '42883') {
        return _mensajeSinMigracion;
      }
      if (error.code == '42501') {
        return 'No tienes permiso para esta operación.';
      }
      return error.message;
    }
    return error.toString();
  }

  Future<dynamic> _rpc(String fn, [Map<String, dynamic>? params]) async {
    try {
      return await _supabase.rpc(fn, params: params);
    } catch (e) {
      throw PuntosApiException(_traducir(e));
    }
  }

  Map<String, dynamic>? _mapa(Object? raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return Map<String, dynamic>.from(raw);
    return null;
  }

  List<Map<String, dynamic>> _lista(Object? raw) {
    if (raw is List) {
      return raw
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    return const [];
  }

  // ── Configuración global ──────────────────────────────────────────────────

  /// Configuración del programa. `null` si la migración aún no está aplicada:
  /// la pantalla puede seguir funcionando en modo "solo lectura degradada".
  Future<PuntosConfig?> obtenerConfig() async {
    try {
      final raw = await _rpc('fn_pts_config');
      final mapa = _mapa(raw);
      return mapa == null ? null : PuntosConfig.fromJson(mapa);
    } on PuntosApiException {
      return null;
    }
  }

  // ── Reglas de otorgamiento ────────────────────────────────────────────────

  Future<List<PuntosRegla>> listarReglas(int idTienda) async {
    final raw = await _rpc('fn_pts_admin_listar_reglas', {
      'p_id_tienda': idTienda,
    });
    return _lista(raw).map(PuntosRegla.fromJson).toList();
  }

  /// Guarda una regla. Exactamente uno de [puntosPorUnidad] o [puntosFijos]
  /// debe venir informado; el servidor rechaza ambos o ninguno.
  Future<ResultadoPuntos> guardarRegla({
    required int idTienda,
    required int idProducto,
    int? idPresentacion,
    double? puntosPorUnidad,
    int? puntosFijos,
    double? minimoUnidades,
  }) async {
    final raw = await _rpc('fn_pts_admin_guardar_regla', {
      'p_payload': {
        'id_tienda': idTienda,
        'id_producto': idProducto,
        'id_presentacion': idPresentacion,
        'puntos_por_unidad': puntosPorUnidad,
        'puntos_fijos': puntosFijos,
        'minimo_unidades': minimoUnidades,
      },
    });
    final mapa = _mapa(raw);
    return mapa == null
        ? ResultadoPuntos.error('Respuesta vacía del servidor')
        : ResultadoPuntos.fromJson(mapa);
  }

  Future<ResultadoPuntos> eliminarRegla(int id) async {
    final raw = await _rpc('fn_pts_admin_eliminar_regla', {'p_id': id});
    final mapa = _mapa(raw);
    return mapa == null
        ? ResultadoPuntos.error('Respuesta vacía del servidor')
        : ResultadoPuntos.fromJson(mapa);
  }

  // ── Precios de canje ──────────────────────────────────────────────────────

  Future<List<PuntosPrecio>> listarPrecios(int idTienda) async {
    final raw = await _rpc('fn_pts_admin_listar_precios', {
      'p_id_tienda': idTienda,
    });
    return _lista(raw).map(PuntosPrecio.fromJson).toList();
  }

  Future<ResultadoPuntos> guardarPrecio({
    required int idTienda,
    required int idProducto,
    int? idPresentacion,
    required int puntosRequeridos,
    int? maxPorClienteDia,
  }) async {
    final raw = await _rpc('fn_pts_admin_guardar_precio', {
      'p_payload': {
        'id_tienda': idTienda,
        'id_producto': idProducto,
        'id_presentacion': idPresentacion,
        'puntos_requeridos': puntosRequeridos,
        'max_por_cliente_dia': maxPorClienteDia,
      },
    });
    final mapa = _mapa(raw);
    return mapa == null
        ? ResultadoPuntos.error('Respuesta vacía del servidor')
        : ResultadoPuntos.fromJson(mapa);
  }

  Future<ResultadoPuntos> eliminarPrecio(int id) async {
    final raw = await _rpc('fn_pts_admin_eliminar_precio', {'p_id': id});
    final mapa = _mapa(raw);
    return mapa == null
        ? ResultadoPuntos.error('Respuesta vacía del servidor')
        : ResultadoPuntos.fromJson(mapa);
  }

  // ── Pasivo ────────────────────────────────────────────────────────────────

  /// Pasivo de la tienda (`idTienda` informado) o del sistema completo
  /// (`idTienda == null`, solo superadmin).
  Future<PuntosPasivo> pasivo(int? idTienda) async {
    final raw = await _rpc('fn_pts_pasivo', {'p_id_tienda': idTienda});
    final mapa = _mapa(raw);
    if (mapa == null) {
      return const PuntosPasivo(ok: false, motivo: 'respuesta_vacia');
    }
    return PuntosPasivo.fromJson(mapa);
  }

  /// Asienta los lotes caducados. Es lo que hace el cron a las 03:00; esto es
  /// el botón para forzarlo desde el panel.
  Future<ResultadoPuntos> procesarVencimientos() async {
    final raw = await _rpc('fn_pts_procesar_vencimientos');
    final mapa = _mapa(raw);
    return mapa == null
        ? ResultadoPuntos.error('Respuesta vacía del servidor')
        : ResultadoPuntos.fromJson(mapa);
  }
}
