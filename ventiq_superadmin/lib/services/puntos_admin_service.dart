import 'package:supabase_flutter/supabase_flutter.dart';

/// Configuración global del programa (`pts.pts_config`).
class PuntosConfig {
  const PuntosConfig({
    required this.activo,
    required this.valorPuntoUsd,
    required this.vigenciaDias,
    required this.maxPuntosPorVenta,
    required this.reclamoVigenciaHoras,
    required this.canjeTokenSegundos,
  });

  final bool activo;
  final double valorPuntoUsd;
  final int vigenciaDias;
  final int maxPuntosPorVenta;
  final int reclamoVigenciaHoras;
  final int canjeTokenSegundos;

  factory PuntosConfig.fromJson(Map<String, dynamic> json) {
    return PuntosConfig(
      activo: json['activo'] != false,
      valorPuntoUsd: (json['valor_punto_usd'] as num?)?.toDouble() ?? 0,
      vigenciaDias: (json['vigencia_dias'] as num?)?.toInt() ?? 0,
      maxPuntosPorVenta: (json['max_puntos_por_venta'] as num?)?.toInt() ?? 0,
      reclamoVigenciaHoras:
          (json['reclamo_vigencia_horas'] as num?)?.toInt() ?? 0,
      canjeTokenSegundos: (json['canje_token_segundos'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toPayload() => {
        'activo': activo,
        'valor_punto_usd': valorPuntoUsd,
        'vigencia_dias': vigenciaDias,
        'max_puntos_por_venta': maxPuntosPorVenta,
        'reclamo_vigencia_horas': reclamoVigenciaHoras,
        'canje_token_segundos': canjeTokenSegundos,
      };

  PuntosConfig copyWith({
    bool? activo,
    double? valorPuntoUsd,
    int? vigenciaDias,
    int? maxPuntosPorVenta,
    int? reclamoVigenciaHoras,
    int? canjeTokenSegundos,
  }) {
    return PuntosConfig(
      activo: activo ?? this.activo,
      valorPuntoUsd: valorPuntoUsd ?? this.valorPuntoUsd,
      vigenciaDias: vigenciaDias ?? this.vigenciaDias,
      maxPuntosPorVenta: maxPuntosPorVenta ?? this.maxPuntosPorVenta,
      reclamoVigenciaHoras: reclamoVigenciaHoras ?? this.reclamoVigenciaHoras,
      canjeTokenSegundos: canjeTokenSegundos ?? this.canjeTokenSegundos,
    );
  }
}

/// Una fila del desglose por tienda.
class PuntosPorTienda {
  const PuntosPorTienda({
    required this.idTienda,
    required this.tienda,
    required this.emitidos,
    required this.canjeados,
    required this.saldo,
  });

  final int? idTienda;
  final String tienda;
  final int emitidos;
  final int canjeados;
  final int saldo;

  factory PuntosPorTienda.fromJson(Map<String, dynamic> json) {
    return PuntosPorTienda(
      idTienda: (json['id_tienda'] as num?)?.toInt(),
      tienda: (json['tienda'] as String?) ?? 'Sin tienda',
      emitidos: (json['emitidos'] as num?)?.toInt() ?? 0,
      canjeados: (json['canjeados'] as num?)?.toInt() ?? 0,
      saldo: (json['saldo'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Puntos acumulados por origen (qué app los generó).
class PuntosPorOrigen {
  const PuntosPorOrigen({required this.origen, required this.puntos});

  final String origen;
  final int puntos;

  String get etiqueta {
    switch (origen) {
      case 'ventiq_venta':
        return 'VentIQ (TPV)';
      case 'flow_reserva':
        return 'Flow (reservas)';
      case 'muevete_viaje':
        return 'Muévete (viajes)';
      case 'admin':
        return 'Ajustes del superadmin';
      case 'migracion_flow':
        return 'Migración desde Flow';
      default:
        return origen;
    }
  }

  factory PuntosPorOrigen.fromJson(Map<String, dynamic> json) {
    return PuntosPorOrigen(
      origen: (json['origen'] as String?) ?? '',
      puntos: (json['puntos'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Foto completa del programa (`fn_pts_trazabilidad`).
class Trazabilidad {
  const Trazabilidad({
    required this.ok,
    this.motivo,
    this.emitidos = 0,
    this.canjeados = 0,
    this.vencidos = 0,
    this.ajustes = 0,
    this.saldoVivo = 0,
    this.valorUsdVivo = 0,
    this.valorPuntoUsd = 0,
    this.activo = true,
    this.porTienda = const [],
    this.porOrigen = const [],
  });

  final bool ok;
  final String? motivo;
  final int emitidos;
  final int canjeados;
  final int vencidos;
  final int ajustes;
  final int saldoVivo;
  final double valorUsdVivo;
  final double valorPuntoUsd;
  final bool activo;
  final List<PuntosPorTienda> porTienda;
  final List<PuntosPorOrigen> porOrigen;

  factory Trazabilidad.fromJson(Map<String, dynamic> json) {
    final totales = json['totales'];
    final t = totales is Map ? Map<String, dynamic>.from(totales) : const {};

    List<T> lista<T>(Object? raw, T Function(Map<String, dynamic>) f) {
      if (raw is! List) return const [];
      return raw
          .whereType<Map>()
          .map((e) => f(Map<String, dynamic>.from(e)))
          .toList();
    }

    return Trazabilidad(
      ok: json['ok'] == true,
      motivo: json['motivo'] as String?,
      emitidos: (t['emitidos'] as num?)?.toInt() ?? 0,
      canjeados: (t['canjeados'] as num?)?.toInt() ?? 0,
      vencidos: (t['vencidos'] as num?)?.toInt() ?? 0,
      ajustes: (t['ajustes'] as num?)?.toInt() ?? 0,
      saldoVivo: (t['saldo_vivo'] as num?)?.toInt() ?? 0,
      valorUsdVivo: (t['valor_usd_vivo'] as num?)?.toDouble() ?? 0,
      valorPuntoUsd: (t['valor_punto_usd'] as num?)?.toDouble() ?? 0,
      activo: t['activo'] != false,
      porTienda: lista(json['por_tienda'], PuntosPorTienda.fromJson),
      porOrigen: lista(json['por_origen'], PuntosPorOrigen.fromJson),
    );
  }
}

/// Un interruptor por app/entidad (`pts.pts_entidad_config`).
class EntidadPuntos {
  const EntidadPuntos({
    required this.id,
    required this.app,
    this.idEntidad,
    this.idTienda,
    required this.gana,
    required this.gasta,
    required this.convierteAMoneda,
  });

  final int id;
  final String app;
  final int? idEntidad;
  final int? idTienda;
  final bool gana;
  final bool gasta;
  final bool convierteAMoneda;

  factory EntidadPuntos.fromJson(Map<String, dynamic> json) {
    return EntidadPuntos(
      id: (json['id'] as num?)?.toInt() ?? 0,
      app: (json['app'] as String?) ?? '',
      idEntidad: (json['id_entidad'] as num?)?.toInt(),
      idTienda: (json['id_tienda'] as num?)?.toInt(),
      gana: json['gana'] != false,
      gasta: json['gasta'] != false,
      convierteAMoneda: json['convierte_a_moneda'] == true,
    );
  }
}

/// Resultado de una escritura (`ok` + motivo legible).
class ResultadoPuntos {
  const ResultadoPuntos({required this.ok, this.motivo, this.id});

  final bool ok;
  final String? motivo;
  final int? id;

  String get mensaje {
    if (ok) return 'Guardado';
    switch (motivo) {
      case 'solo_superadmin':
        return 'Solo el superadmin puede cambiar esto.';
      case 'valores_fuera_de_rango':
        return 'Hay un valor fuera de rango.';
      case 'faltan_datos':
        return 'Faltan datos.';
      default:
        return motivo ?? 'No se pudo guardar.';
    }
  }

  factory ResultadoPuntos.fromJson(Map<String, dynamic> json) {
    return ResultadoPuntos(
      ok: json['ok'] == true,
      motivo: json['motivo'] as String?,
      id: (json['id'] as num?)?.toInt(),
    );
  }
}

/// API del programa de puntos para el superadmin.
///
/// Todo vive en `public.fn_pts_*` (fachadas sobre el schema `pts`): PostgREST no
/// expone `pts`. El servidor valida que quien llama sea superadmin.
class PuntosAdminService {
  const PuntosAdminService._();

  static final SupabaseClient _supabase = Supabase.instance.client;

  static Map<String, dynamic>? _mapa(Object? raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return Map<String, dynamic>.from(raw);
    return null;
  }

  static Future<PuntosConfig?> obtenerConfig() async {
    try {
      final raw = await _supabase.rpc('fn_pts_admin_obtener_config');
      final m = _mapa(raw);
      return m == null ? null : PuntosConfig.fromJson(m);
    } catch (_) {
      return null;
    }
  }

  /// Guarda la configuración. Devuelve el resultado para poder pintar el error.
  static Future<ResultadoPuntos> guardarConfig(PuntosConfig config) async {
    try {
      final raw = await _supabase.rpc(
        'fn_pts_admin_guardar_config',
        params: {'p_payload': config.toPayload()},
      );
      final m = _mapa(raw);
      return m == null
          ? const ResultadoPuntos(ok: false, motivo: 'respuesta_vacia')
          : ResultadoPuntos.fromJson(m);
    } catch (e) {
      return ResultadoPuntos(ok: false, motivo: e.toString());
    }
  }

  static Future<Trazabilidad> trazabilidad() async {
    try {
      final raw = await _supabase.rpc('fn_pts_trazabilidad');
      final m = _mapa(raw);
      if (m == null) {
        return const Trazabilidad(ok: false, motivo: 'respuesta_vacia');
      }
      return Trazabilidad.fromJson(m);
    } catch (e) {
      return Trazabilidad(ok: false, motivo: e.toString());
    }
  }

  static Future<List<EntidadPuntos>> listarEntidades() async {
    try {
      final raw = await _supabase.rpc('fn_pts_admin_listar_entidades');
      if (raw is! List) return const [];
      return raw
          .whereType<Map>()
          .map((e) => EntidadPuntos.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<ResultadoPuntos> guardarEntidad({
    required String app,
    int? idEntidad,
    int? idTienda,
    bool? gana,
    bool? gasta,
    bool? convierteAMoneda,
  }) async {
    try {
      final raw = await _supabase.rpc('fn_pts_admin_guardar_entidad', params: {
        'p_payload': {
          'app': app,
          'id_entidad': idEntidad,
          'id_tienda': idTienda,
          'gana': gana,
          'gasta': gasta,
          'convierte_a_moneda': convierteAMoneda,
        },
      });
      final m = _mapa(raw);
      return m == null
          ? const ResultadoPuntos(ok: false, motivo: 'respuesta_vacia')
          : ResultadoPuntos.fromJson(m);
    } catch (e) {
      return ResultadoPuntos(ok: false, motivo: e.toString());
    }
  }

  /// Ajuste manual de puntos con motivo obligatorio (queda auditado).
  static Future<ResultadoPuntos> ajustarPuntos({
    required String uuidUsuario,
    required int puntos,
    required String motivo,
  }) async {
    try {
      final raw = await _supabase.rpc('fn_pts_admin_ajustar_puntos', params: {
        'p_uuid_usuario': uuidUsuario,
        'p_puntos': puntos,
        'p_motivo': motivo,
      });
      final m = _mapa(raw);
      return m == null
          ? const ResultadoPuntos(ok: false, motivo: 'respuesta_vacia')
          : ResultadoPuntos.fromJson(m);
    } catch (e) {
      return ResultadoPuntos(ok: false, motivo: e.toString());
    }
  }
}
