import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../config/net_policy.dart';
import 'net_export.dart';

/// Una petición de red observada.
@immutable
class RegistroRed {
  const RegistroRed({
    required this.ts,
    required this.metodo,
    required this.host,
    required this.ruta,
    required this.status,
    required this.ttfbMs,
    required this.totalMs,
    required this.bytesIn,
    required this.bytesOut,
    required this.clase,
    this.contentEncoding,
    this.intento = 1,
    this.error,
  });

  final DateTime ts;
  final String metodo;

  /// Host destino. Separa el API de Supabase del storage de imágenes.
  final String host;

  /// Camino sin query string: nunca se registran tokens ni parámetros.
  final String ruta;

  final int? status;

  /// Tiempo hasta la primera cabecera de respuesta.
  final int ttfbMs;

  /// Tiempo hasta el último byte.
  final int totalMs;

  /// Bytes del cuerpo recibido, ya descomprimido.
  final int bytesIn;

  /// Bytes del cuerpo enviado.
  final int bytesOut;

  /// `content-encoding` de la respuesta, si el servidor lo manda.
  ///
  /// Sirve para saber si gzip está activo: la fase 0 lo mide, no lo supone.
  final String? contentEncoding;

  final ClaseRed clase;

  /// Nº de intento sobre la misma ruta en la última ventana.
  final int intento;

  /// Clasificación del fallo (`timeout`, `dns`, `tls`, `socket`, `http5xx`...).
  final String? error;

  String get clave => '$metodo $host$ruta';

  bool get esError => error != null || (status != null && status! >= 400);

  Map<String, Object?> toJson() => <String, Object?>{
    'ts': ts.toUtc().toIso8601String(),
    'metodo': metodo,
    'host': host,
    'ruta': ruta,
    'status': status,
    'ttfb_ms': ttfbMs,
    'total_ms': totalMs,
    'bytes_in': bytesIn,
    'bytes_out': bytesOut,
    'content_encoding': contentEncoding,
    'clase_red': clase.name,
    'intento': intento,
    'error': error,
  };

  @override
  String toString() =>
      '${metodo.padRight(6)} $ruta → ${status ?? error} '
      'ttfb ${ttfbMs}ms total ${totalMs}ms ${bytesIn}B';
}

/// Agregado por ruta: lo que se pega en la línea base.
@immutable
class ResumenRuta {
  const ResumenRuta({
    required this.clave,
    required this.llamadas,
    required this.p50Ms,
    required this.p95Ms,
    required this.bytesInMedios,
    required this.errores,
  });

  final String clave;
  final int llamadas;
  final int p50Ms;
  final int p95Ms;
  final int bytesInMedios;
  final int errores;

  @override
  String toString() =>
      '$clave · $llamadas× · p50 ${p50Ms}ms · p95 ${p95Ms}ms · '
      '${bytesInMedios}B · $errores errores';
}

/// Resultado de volcar la telemetría.
///
/// Devuelve el destino o el motivo del fallo: "no se pudo" a secas no sirve
/// para diagnosticar nada.
@immutable
class ResultadoVolcado {
  const ResultadoVolcado._({this.destino, this.error, this.cancelado = false});

  const ResultadoVolcado.ok(String destino) : this._(destino: destino);

  const ResultadoVolcado.fallo(String error) : this._(error: error);

  /// El usuario cerró el selector de destino sin guardar.
  const ResultadoVolcado.cancelado() : this._(cancelado: true);

  /// Dónde quedó el archivo (ruta o "descarga del navegador").
  final String? destino;

  /// Por qué falló, en texto legible.
  final String? error;

  final bool cancelado;

  bool get ok => error == null;

  @override
  String toString() =>
      cancelado ? 'cancelado' : (ok ? 'ok: $destino' : 'fallo: $error');
}

/// Registro en memoria de las peticiones de red de la app.
///
/// Es el instrumento que convierte "la app va lenta" en "esta ruta tarda esto y
/// pesa esto". No decide nada: solo observa.
class NetTelemetry {
  NetTelemetry._();

  static final NetTelemetry instance = NetTelemetry._();

  /// Cuántos registros se conservan en memoria.
  static const int capacidad = 500;

  /// Ventana para contar reintentos de la misma ruta.
  static const Duration ventanaIntento = Duration(seconds: 60);

  final List<RegistroRed> _buffer = <RegistroRed>[];

  List<RegistroRed> get registros => List<RegistroRed>.unmodifiable(_buffer);

  int get totalRegistros => _buffer.length;

  int get bytesInTotales =>
      _buffer.fold<int>(0, (int a, RegistroRed r) => a + r.bytesIn);

  int get bytesOutTotales =>
      _buffer.fold<int>(0, (int a, RegistroRed r) => a + r.bytesOut);

  int get errores =>
      _buffer.where((RegistroRed r) => r.esError).length;

  /// Instante de la última petición que terminó bien.
  ///
  /// Lo usa `ConnectivityService` para no declarar "sin conexión" mientras la
  /// app está hablando con el servidor con éxito: en 2G la sonda falla y la
  /// petición real funciona.
  DateTime? get ultimoExito {
    for (int i = _buffer.length - 1; i >= 0; i--) {
      final RegistroRed r = _buffer[i];
      if (r.error == null && r.status != null && r.status! < 400) return r.ts;
    }
    return null;
  }

  void registrar(RegistroRed registro) {
    _buffer.add(registro);
    if (_buffer.length > capacidad) {
      _buffer.removeRange(0, _buffer.length - capacidad);
    }
  }

  void limpiar() => _buffer.clear();

  /// Nº de intento para una ruta: 1 la primera vez, 2+ si se repite en la
  /// ventana (que es lo que hace un reintento).
  int intentoPara(String clave) {
    final DateTime ahora = DateTime.now();
    int previos = 0;
    for (int i = _buffer.length - 1; i >= 0; i--) {
      final RegistroRed r = _buffer[i];
      if (ahora.difference(r.ts) > ventanaIntento) break;
      if (r.clave == clave) previos++;
    }
    return previos + 1;
  }

  /// Agregado por ruta, de más pesado a más ligero.
  List<ResumenRuta> resumen() {
    final Map<String, List<RegistroRed>> porClave = <String, List<RegistroRed>>{};
    for (final RegistroRed r in _buffer) {
      porClave.putIfAbsent(r.clave, () => <RegistroRed>[]).add(r);
    }

    final List<ResumenRuta> salida = <ResumenRuta>[];
    for (final MapEntry<String, List<RegistroRed>> e in porClave.entries) {
      final List<RegistroRed> filas = e.value;
      final List<int> totales = filas.map((RegistroRed r) => r.totalMs).toList()
        ..sort();
      final int sumBytes =
          filas.fold<int>(0, (int a, RegistroRed r) => a + r.bytesIn);

      salida.add(
        ResumenRuta(
          clave: e.key,
          llamadas: filas.length,
          p50Ms: _percentil(totales, 0.50),
          p95Ms: _percentil(totales, 0.95),
          bytesInMedios: (sumBytes / filas.length).round(),
          errores: filas.where((RegistroRed r) => r.esError).length,
        ),
      );
    }

    salida.sort(
      (ResumenRuta a, ResumenRuta b) =>
          (b.bytesInMedios * b.llamadas).compareTo(a.bytesInMedios * a.llamadas),
    );
    return salida;
  }

  /// Vuelca el buffer a JSONL: archivo en móvil/escritorio, descarga en web.
  ///
  /// [directorio] existe para los tests; en la app se usa el directorio de
  /// soporte (o el navegador, en web).
  Future<ResultadoVolcado> volcarJsonl({
    String? directorio,
    String? nombre,
  }) async {
    try {
      final String marca =
          nombre ??
          DateTime.now().toIso8601String().replaceAll(':', '-').split('.').first;
      final String contenido =
          _buffer.map((RegistroRed r) => jsonEncode(r.toJson())).join('\n');

      final String? destino = await guardarTexto(
        nombre: 'net_2g_$marca.jsonl',
        contenido: contenido,
        directorio: directorio,
      );
      if (destino == null) return const ResultadoVolcado.cancelado();
      return ResultadoVolcado.ok(destino);
    } catch (e) {
      debugPrint('⚠️ No se pudo volcar la telemetría de red: $e');
      return ResultadoVolcado.fallo('$e');
    }
  }

  static int _percentil(List<int> ordenados, double p) {
    if (ordenados.isEmpty) return 0;
    final int indice = (ordenados.length * p).ceil() - 1;
    return ordenados[indice.clamp(0, ordenados.length - 1)];
  }
}
