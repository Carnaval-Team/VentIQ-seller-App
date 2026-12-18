import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../config/supabase_config.dart';

/// Servicio que calcula y persiste el desfasaje (offset) entre el reloj del
/// dispositivo y la hora real del servidor, para que las fechas guardadas al
/// operar offline (apertura de turno, cierre de turno, creación de órdenes)
/// coincidan con la hora del servidor aunque el reloj del dispositivo esté
/// mal configurado o adelantado/atrasado.
///
/// Estrategia: cada vez que hay una respuesta HTTP del servidor (Supabase),
/// se lee el header `Date` (estándar HTTP, presente en toda respuesta) y se
/// compara contra `DateTime.now()` tomado justo al recibir la respuesta. La
/// diferencia se guarda como offset y se persiste para poder seguir
/// corrigiendo las fechas aunque la app se reinicie sin conexión.
class ServerTimeService {
  static final ServerTimeService _instance = ServerTimeService._internal();
  factory ServerTimeService() => _instance;
  ServerTimeService._internal();

  static const String _offsetMsKey = 'server_time_offset_ms';
  static const String _lastSyncKey = 'server_time_offset_synced_at';

  Duration _offset = Duration.zero;
  DateTime? _lastSyncedAt;
  bool _loadedFromDisk = false;
  DateTime? _serverTimeAtSync;
  final Stopwatch _elapsedSinceSync = Stopwatch();
  final StreamController<void> _clockChanges = StreamController<void>.broadcast(
    sync: true,
  );
  Stream<void> get clockChanges => _clockChanges.stream;

  /// Desfasaje actual conocido (servidor - dispositivo). Positivo si el
  /// servidor va adelantado respecto al dispositivo.
  Duration get offset => _offset;

  /// Última vez que se pudo medir el desfasaje contra el servidor.
  DateTime? get lastSyncedAt => _lastSyncedAt;

  /// Hora "corregida" equivalente a la del servidor, calculada a partir del
  /// reloj local del dispositivo + el último offset conocido. Si nunca se ha
  /// podido sincronizar, equivale a `DateTime.now()`.
  DateTime now() =>
      _serverTimeAtSync?.add(_elapsedSinceSync.elapsed) ??
      DateTime.now().add(_offset);

  /// Carga el offset persistido (llamar una vez al iniciar la app).
  Future<void> loadPersistedOffset() async {
    if (_loadedFromDisk) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final ms = prefs.getInt(_offsetMsKey);
      final syncedAtStr = prefs.getString(_lastSyncKey);
      if (ms != null) {
        _offset = Duration(milliseconds: ms);
      }
      if (syncedAtStr != null) {
        _lastSyncedAt = DateTime.tryParse(syncedAtStr);
      }
      _serverTimeAtSync = DateTime.now().add(_offset);
      _elapsedSinceSync
        ..reset()
        ..start();
      _loadedFromDisk = true;
      print(
        '🕒 ServerTimeService: offset persistido cargado '
        '(${_offset.inSeconds}s, último sync=$_lastSyncedAt)',
      );
    } catch (e) {
      print('⚠️ ServerTimeService: no se pudo cargar offset persistido: $e');
    }
  }

  /// Actualiza el offset a partir de los headers HTTP de una respuesta del
  /// servidor (usa el header `Date`). No lanza si el header no existe.
  Future<void> syncFromHeaders(Map<String, String> headers) async {
    final dateHeader = headers['date'] ?? headers['Date'];
    if (dateHeader == null) return;
    try {
      final serverTime = HttpDate.parse(dateHeader).toLocal();
      final localNow = DateTime.now();
      final newOffset = serverTime.difference(localNow);
      await _applyOffset(newOffset);
    } catch (e) {
      print('⚠️ ServerTimeService: no se pudo parsear header Date: $e');
    }
  }

  /// Fuerza una medición directa contra el servidor (petición liviana). Útil
  /// al iniciar la app o al recuperar conectividad, sin depender de que otro
  /// servicio dispare una request primero.
  Future<bool> refreshFromNetwork() async {
    // Si el desfase es reciente no se gasta un viaje: en 2G cada petición
    // cuesta ~2 s y en el arranque se llamaba dos veces seguidas.
    final DateTime? ultimo = _lastSyncedAt;
    if (ultimo != null &&
        DateTime.now().difference(ultimo) < const Duration(minutes: 10)) {
      return true;
    }
    return _refreshEnVuelo ??= _hacerRefresh().whenComplete(
      () => _refreshEnVuelo = null,
    );
  }

  Future<bool>? _refreshEnVuelo;

  Future<bool> _hacerRefresh() async {
    try {
      final response = await http
          .get(
            Uri.parse('${SupabaseConfig.supabaseUrl}/auth/v1/health'),
            headers: {'apikey': SupabaseConfig.supabaseAnonKey},
          )
          .timeout(const Duration(seconds: 8));
      await syncFromHeaders(response.headers);
      return true;
    } catch (e) {
      print('⚠️ ServerTimeService: no se pudo refrescar hora del servidor: $e');
      return false;
    }
  }

  /// Fija el reloj con un instante que el servidor acaba de emitir (`iat` de un
  /// JWT nuevo). Si el reloj del dispositivo va adelantado, sin esto el SDK
  /// cree que el token ya venció y lo refresca en bucle hasta que Auth lo
  /// corta; las llamadas siguientes salen sin usuario.
  void noteServerInstant(DateTime serverUtc) {
    final localNow = DateTime.now();
    final newOffset = serverUtc.toLocal().difference(localNow);
    if ((newOffset - _offset).abs() < const Duration(seconds: 5)) return;
    _setOffset(newOffset, localNow);
    unawaited(_persistOffset());
  }

  Future<void> _applyOffset(Duration newOffset) async {
    _setOffset(newOffset, DateTime.now());
    await _persistOffset();
  }

  void _setOffset(Duration newOffset, DateTime localNow) {
    _offset = newOffset;
    _lastSyncedAt = localNow;
    _serverTimeAtSync = localNow.add(_offset);
    _elapsedSinceSync
      ..reset()
      ..start();
    _loadedFromDisk = true;
    _clockChanges.add(null);
    print(
      '🕒 ServerTimeService: offset actualizado = ${_offset.inSeconds}s '
      '(servidor ${_offset.isNegative ? "atrás" : "adelante"} del dispositivo)',
    );
  }

  Future<void> _persistOffset() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_offsetMsKey, _offset.inMilliseconds);
      final syncedAt = _lastSyncedAt;
      if (syncedAt != null) {
        await prefs.setString(_lastSyncKey, syncedAt.toIso8601String());
      }
    } catch (e) {
      print('⚠️ ServerTimeService: no se pudo persistir offset: $e');
    }
  }
}
