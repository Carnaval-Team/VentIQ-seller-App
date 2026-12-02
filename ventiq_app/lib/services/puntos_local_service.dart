import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/order.dart';
import '../utils/puntos_calculadora.dart';
import '../utils/uuid_generator.dart';
import 'user_preferences_service.dart';

/// Configuración global del programa, tal como la lee el TPV.
class PuntosConfigTpv {
  const PuntosConfigTpv({
    this.activo = true,
    this.valorPuntoUsd = 0,
    this.vigenciaDias = 0,
    this.maxPuntosPorVenta = 0,
  });

  final bool activo;
  final double valorPuntoUsd;
  final int vigenciaDias;
  final int maxPuntosPorVenta;

  factory PuntosConfigTpv.fromJson(Map<String, dynamic> json) {
    return PuntosConfigTpv(
      activo: json['activo'] != false,
      valorPuntoUsd: (json['valor_punto_usd'] as num?)?.toDouble() ?? 0,
      vigenciaDias: (json['vigencia_dias'] as num?)?.toInt() ?? 0,
      maxPuntosPorVenta: (json['max_puntos_por_venta'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
        'activo': activo,
        'valor_punto_usd': valorPuntoUsd,
        'vigencia_dias': vigenciaDias,
        'max_puntos_por_venta': maxPuntosPorVenta,
      };
}

/// El código que se enseña al cliente al cerrar la venta.
class TokenPuntos {
  const TokenPuntos({
    required this.token,
    required this.puntos,
    required this.confirmado,
  });

  final String token;
  final int puntos;

  /// `true` cuando el servidor ya recibió la venta y confirmó los puntos.
  /// Mientras sea `false` (venta offline), el cliente puede escanear y sus
  /// puntos quedan en espera hasta que la venta suba.
  final bool confirmado;

  /// Lo que viaja dentro del QR. El TPV NO mete puntos aquí: el servidor los
  /// recalcula desde la venta. `PTS1:` es la versión del formato.
  String get codigo => 'PTS1:$token';
}

/// Puntos en el TPV: cache de reglas para calcular sin red, emisión del código
/// de reclamo y registro contra el servidor cuando la venta sube.
///
/// Nada de esto puede bloquear una venta: todos los métodos que hablan con la
/// red se tragan el fallo y se apoyan en el siguiente intento.
class PuntosLocalService {
  PuntosLocalService._();
  static final PuntosLocalService instance = PuntosLocalService._();

  static const String _kConfig = 'pts_config_cache';
  static const String _kReglas = 'pts_reglas_cache';
  static const String _kReclamos = 'pts_reclamos';

  final SupabaseClient _supabase = Supabase.instance.client;
  final UserPreferencesService _prefs = UserPreferencesService();

  DateTime? _ultimaSync;
  static const Duration _vigenciaCache = Duration(minutes: 10);

  // ── Cache ─────────────────────────────────────────────────────────────────

  Future<SharedPreferences> get _store => SharedPreferences.getInstance();

  /// Descarga reglas y configuración. Si falla (sin red), conserva el cache
  /// anterior: el TPV sigue mostrando una cifra coherente y el servidor manda.
  Future<void> sincronizar({int? idTienda}) async {
    final tienda = idTienda ?? await _prefs.getIdTienda();
    if (tienda == null) return;

    try {
      final resultados = await Future.wait([
        _supabase.rpc('fn_pts_config'),
        _supabase.rpc('fn_pts_reglas_tienda', params: {'p_id_tienda': tienda}),
      ]);

      final store = await _store;
      final configRaw = resultados[0];
      if (configRaw is Map) {
        await store.setString(_kConfig, jsonEncode(Map<String, dynamic>.from(configRaw)));
      }
      final reglasRaw = resultados[1];
      if (reglasRaw is List) {
        await store.setString(_kReglas, jsonEncode(reglasRaw));
      }
      _ultimaSync = DateTime.now();
    } catch (e) {
      // Sin red o migración sin aplicar: se usa el cache. No es un error de la
      // venta.
      debugPrint('pts: no se pudo sincronizar el programa ($e)');
    }
  }

  /// Sincroniza si el cache está viejo o vacío. Nunca lanza.
  Future<void> _asegurarCache() async {
    final store = await _store;
    final viejo = _ultimaSync == null ||
        DateTime.now().difference(_ultimaSync!) > _vigenciaCache;
    if (!viejo && store.containsKey(_kReglas)) return;
    await sincronizar();
  }

  Future<PuntosConfigTpv> config() async {
    final store = await _store;
    final raw = store.getString(_kConfig);
    if (raw == null) return const PuntosConfigTpv();
    try {
      return PuntosConfigTpv.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } catch (_) {
      return const PuntosConfigTpv();
    }
  }

  Future<List<ReglaPuntos>> reglas() async {
    final store = await _store;
    final raw = store.getString(_kReglas);
    if (raw == null) return const [];
    try {
      return (jsonDecode(raw) as List)
          .whereType<Map>()
          .map((e) => ReglaPuntos.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  // ── Cálculo ───────────────────────────────────────────────────────────────

  /// Puntos estimados de una orden. Devuelve 0 si el programa está apagado o no
  /// hay reglas; nunca lanza.
  Future<int> calcularPara(Order orden) async {
    try {
      await _asegurarCache();
      final cfg = await config();
      if (!cfg.activo) return 0;

      final lineas = orden.items
          .map((i) => LineaPuntos(
                idProducto: i.producto.id,
                idPresentacion: i.idPresentacion,
                cantidad: i.cantidad,
                precioUnitario: i.precioUnitario,
              ))
          .toList();

      return PuntosCalculadora.calcular(
        lineas: lineas,
        reglas: await reglas(),
        topePorVenta: cfg.maxPuntosPorVenta > 0 ? cfg.maxPuntosPorVenta : null,
      );
    } catch (e) {
      debugPrint('pts: no se pudieron calcular los puntos ($e)');
      return 0;
    }
  }

  // ── Emisión del código ────────────────────────────────────────────────────

  /// Crea el token de reclamo de una venta y lo devuelve listo para pintar.
  ///
  /// [clave] identifica la venta en local (el `client_uuid` del payload offline,
  /// o `ORD-<id>` online). Es la llave con la que el sincronizador encontrará el
  /// token cuando la venta suba.
  ///
  /// Si ya había un token para esa clave, lo reutiliza: reintentar el cierre no
  /// inventa un código nuevo ni pierde el que el cliente pudo haber escaneado.
  Future<TokenPuntos?> emitir({
    required String clave,
    required int puntos,
    int? idOperacion,
  }) async {
    if (puntos <= 0) return null;

    final store = await _store;
    final mapa = _leerReclamos(store);
    var registro = mapa[clave];

    if (registro == null) {
      registro = {
        'token': UuidGenerator.v4(),
        'puntos': puntos,
        'id_operacion': idOperacion,
        'confirmado': false,
      };
      mapa[clave] = registro;
    } else if (idOperacion != null) {
      registro['id_operacion'] = idOperacion;
    }

    if (idOperacion != null && registro['confirmado'] != true) {
      final ok = await _registrarEnServidor(
        registro['token'] as String,
        idOperacion,
      );
      if (ok) registro['confirmado'] = true;
    }

    await _guardarReclamos(store, mapa);

    return TokenPuntos(
      token: registro['token'] as String,
      puntos: (registro['puntos'] as num?)?.toInt() ?? puntos,
      confirmado: registro['confirmado'] == true,
    );
  }

  /// El sincronizador llama esto cuando la venta ya tiene `id_operacion`.
  /// Es idempotente: si el token ya se registró, no hace nada.
  Future<void> registrarPendiente({String? clave, required int idOperacion}) async {
    if (clave == null || clave.isEmpty) return;

    try {
      final store = await _store;
      final mapa = _leerReclamos(store);
      final registro = mapa[clave];
      if (registro == null) return;

      if (registro['confirmado'] == true) return;

      final token = registro['token'] as String?;
      if (token == null) return;

      final ok = await _registrarEnServidor(token, idOperacion);
      if (!ok) return;

      registro['confirmado'] = true;
      registro['id_operacion'] = idOperacion;
      await _guardarReclamos(store, mapa);
    } catch (e) {
      // Un fallo aquí no puede tumbar la sincronización de la venta: el token
      // sigue pendiente y se reintenta en la próxima subida.
      debugPrint('pts: no se pudo registrar el reclamo ($e)');
    }
  }

  /// Puntos que el servidor reconoce para una venta ya sincronizada.
  Future<int?> puntosConfirmados(int idOperacion) async {
    try {
      final raw = await _supabase.rpc(
        'fn_pts_puntos_de_venta',
        params: {'p_id_operacion': idOperacion},
      );
      if (raw is Map && raw['ok'] == true) {
        return (raw['puntos'] as num?)?.toInt();
      }
    } catch (e) {
      debugPrint('pts: no se pudieron leer los puntos confirmados ($e)');
    }
    return null;
  }

  /// Token ya emitido para una venta, si existe. Sirve para reimprimir el QR
  /// desde el detalle de la orden.
  Future<TokenPuntos?> tokenDe(String clave) async {
    final store = await _store;
    final registro = _leerReclamos(store)[clave];
    if (registro == null) return null;
    return TokenPuntos(
      token: registro['token'] as String,
      puntos: (registro['puntos'] as num?)?.toInt() ?? 0,
      confirmado: registro['confirmado'] == true,
    );
  }

  // ── Canje ────────────────────────────────────────────────────────────────

  /// Confirma un canje leyendo el QR del cliente (`CNJ1:<token>`).
  ///
  /// SOLO ONLINE: hay que validar saldo y crear la venta en la misma
  /// transacción. Sin red se rechaza con un motivo claro en vez de dejar el
  /// canje a medias (los puntos no se cobran hasta que el servidor responde).
  Future<ResultadoCanje> confirmarCanje(String codigo) async {
    final token = codigo.trim().replaceFirst(RegExp(r'^CNJ1:'), '');
    if (!RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(token)) {
      return const ResultadoCanje(ok: false, motivo: 'codigo_invalido');
    }

    final idTpv = await _prefs.getIdTpv();
    if (idTpv == null) {
      return const ResultadoCanje(ok: false, motivo: 'sin_tpv');
    }

    try {
      final raw = await _supabase.rpc(
        'fn_pts_confirmar_canje',
        params: {'p_token': token, 'p_id_tpv': idTpv},
      );
      if (raw is! Map) {
        return const ResultadoCanje(ok: false, motivo: 'respuesta_vacia');
      }
      return ResultadoCanje.fromJson(Map<String, dynamic>.from(raw));
    } on PostgrestException catch (e) {
      // Sin red o función sin desplegar: el canje NO se cobró.
      return ResultadoCanje(ok: false, motivo: e.message);
    } catch (e) {
      return ResultadoCanje(ok: false, motivo: e.toString());
    }
  }

  // ── Internos ──────────────────────────────────────────────────────────────

  Future<bool> _registrarEnServidor(String token, int idOperacion) async {
    try {
      final raw = await _supabase.rpc(
        'fn_pts_registrar_reclamo',
        params: {'p_token': token, 'p_id_operacion': idOperacion},
      );
      if (raw is! Map) return false;
      // `acreditado` = el cliente ya lo había escaneado y se le acreditó.
      // `pendiente_reclamo` = registrado, esperando que el cliente escanee.
      final estado = raw['estado'] as String?;
      return raw['ok'] == true ||
          estado == 'acreditado' ||
          estado == 'pendiente_reclamo';
    } catch (e) {
      debugPrint('pts: registrar reclamo falló ($e)');
      return false;
    }
  }

  Map<String, dynamic> _leerReclamos(SharedPreferences store) {
    final raw = store.getString(_kReclamos);
    if (raw == null) return {};
    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return {};
    }
  }

  Future<void> _guardarReclamos(
    SharedPreferences store,
    Map<String, dynamic> mapa,
  ) async {
    // Poda: 200 tokens son ~40 KB. Más allá, se descartan los más viejos para
    // que las preferencias no crezcan sin freno.
    if (mapa.length > 200) {
      final claves = mapa.keys.toList();
      for (final clave in claves.take(mapa.length - 200)) {
        mapa.remove(clave);
      }
    }
    await store.setString(_kReclamos, jsonEncode(mapa));
  }
}

/// Resultado de cobrar un producto con puntos.
class ResultadoCanje {
  const ResultadoCanje({
    required this.ok,
    this.motivo,
    this.producto,
    this.puntos = 0,
    this.saldo,
    this.idOperacion,
  });

  final bool ok;
  final String? motivo;
  final String? producto;
  final int puntos;
  final int? saldo;
  final int? idOperacion;

  String get mensaje {
    if (ok) {
      return 'Cobrado: $producto por $puntos ${puntos == 1 ? 'punto' : 'puntos'}';
    }
    switch (motivo) {
      case 'canje_expirado':
        return 'El código caducó. Pídele al cliente que genere otro.';
      case 'canje_no_existe':
        return 'Ese código no corresponde a ningún canje.';
      case 'saldo_insuficiente':
        return 'El cliente ya no tiene puntos suficientes.';
      case 'codigo_invalido':
        return 'Ese QR no es un código de canje Inventtia.';
      case 'sin_tpv':
        return 'No se pudo identificar este punto de venta.';
      case 'canje_confirmado':
        return 'Ese canje ya se cobró.';
      case 'canje_anulado':
        return 'El cliente anuló ese canje.';
      default:
        final m = motivo ?? '';
        if (m.contains('VENTA_FALLIDA')) {
          return 'No se pudo registrar la venta: ${m.split(':').last.trim()}';
        }
        if (m.contains('No hay un turno abierto')) {
          return 'Abre un turno antes de cobrar con puntos.';
        }
        if (m.toLowerCase().contains('permisos')) {
          return 'No tienes acceso a esta tienda para cobrar con puntos.';
        }
        return m.isEmpty ? 'No se pudo confirmar el canje.' : m;
    }
  }

  factory ResultadoCanje.fromJson(Map<String, dynamic> json) {
    return ResultadoCanje(
      ok: json['ok'] == true,
      motivo: json['motivo'] as String?,
      producto: json['producto'] as String?,
      puntos: (json['puntos'] as num?)?.toInt() ?? 0,
      saldo: (json['saldo'] as num?)?.toInt(),
      idOperacion: (json['id_operacion'] as num?)?.toInt(),
    );
  }
}
