import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:another_telephony/telephony.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/bank_sms_payment.dart';
import '../utils/bank_sms_parser.dart';

/// Clave de SharedPreferences con los SMS de pago detectados y todavía no
/// conciliados con una venta.
///
/// Se usa SharedPreferences (y no SQLite) porque el handler de background
/// corre en un **isolate distinto** sin acceso a la instancia de
/// [OfflineDatabaseService] del isolate principal. SharedPreferences sí
/// funciona en ambos.
const String _kPendingSmsKey = 'bank_sms_pending_payments';

/// SMS ya asociados a una venta (id banco o huella del mensaje). Evita que el
/// mismo SMS confirme varias operaciones del mismo monto.
const String _kUsedSmsKey = 'bank_sms_used_payments';

/// Entradas usadas: `{id, raw_normalized?, used_at}`.
const Duration _maxUsedAge = Duration(days: 14);

/// Handler de SMS en background.
///
/// Debe ser una función **top-level** y llevar `@pragma('vm:entry-point')`
/// para que el tree-shaking de AOT no la elimine. Corre en un isolate propio,
/// así que solo puede persistir el SMS; la conciliación contra la venta la
/// hace el isolate principal al volver a foreground.
///
/// Android mata operaciones largas en background: aquí solo se parsea y se
/// guarda.
@pragma('vm:entry-point')
Future<void> bankSmsBackgroundHandler(SmsMessage message) async {
  try {
    if (!BankSmsParser.isKnownSender(message.address)) return;
    final body = message.body;
    if (body == null || body.isEmpty) return;

    final payment = BankSmsParser.parse(
      body,
      receivedAt: message.date != null
          ? DateTime.fromMillisecondsSinceEpoch(message.date!)
          : DateTime.now(),
    );
    if (payment == null) return;

    await BankSmsService.appendPendingPayment(payment);
    debugPrint('📩 [bg] Pago SMS almacenado: $payment');
  } catch (e) {
    debugPrint('❌ [bg] Error procesando SMS: $e');
  }
}

/// Escucha los SMS de confirmación de pago del corto `PAGOxMOVIL` y los deja
/// disponibles para conciliar con una venta.
///
/// Ciclo de vida esperado: se arranca **antes** de navegar al checkout (para
/// no perder el SMS de un cliente que transfiere mientras el cajero arma la
/// orden) y se detiene al confirmar la venta o tras 20 min de inactividad.
///
/// La confirmación es **informativa**: si no llega el SMS, la venta se cierra
/// igual. Nada en esta clase debe bloquear el flujo de cobro.
///
/// Solo funciona en Android. En iOS/Windows/Web todos los métodos son no-ops
/// y [isSupported] devuelve `false`.
class BankSmsService {
  static final BankSmsService _instance = BankSmsService._internal();
  factory BankSmsService() => _instance;
  BankSmsService._internal();

  /// Ventana de inactividad tras la cual se deja de escuchar.
  static const Duration inactivityTimeout = Duration(minutes: 20);

  /// Antigüedad máxima de un SMS del buffer. Más viejo que esto se descarta:
  /// no puede corresponder a la venta en curso.
  static const Duration maxPaymentAge = Duration(minutes: 30);

  /// Tolerancia al comparar el monto del SMS con el total de la venta.
  static const double amountTolerance = 0.01;

  /// Instancia del plugin, creada **al primer uso**.
  ///
  /// No se inicializa en el constructor a propósito: `Telephony.instance`
  /// registra un `MethodCallHandler` al construirse, lo que lanza si el
  /// binder de plataforma no está listo o si la plataforma no es Android.
  /// Como este servicio es un singleton que se referencia también en
  /// Windows/web, construirlo debe ser inocuo.
  Telephony? _telephonyInstance;
  Telephony get _telephony => _telephonyInstance ??= Telephony.instance;

  bool _listening = false;
  Timer? _inactivityTimer;
  DateTime? _sessionStartedAt;

  /// Emite cada pago detectado en foreground, para que la UI reaccione.
  final StreamController<BankSmsPayment> _paymentController =
      StreamController<BankSmsPayment>.broadcast();
  Stream<BankSmsPayment> get onPayment => _paymentController.stream;

  bool get isListening => _listening;

  /// Momento en que arrancó la sesión de escucha actual.
  DateTime? get sessionStartedAt => _sessionStartedAt;

  /// Interruptor único de la confirmación automática por SMS.
  ///
  /// Está en `false` a propósito. Google Play solo concede `READ_SMS` /
  /// `RECEIVE_SMS` a la app de SMS por defecto o a categorías concretas
  /// (automatización de dispositivo, CRM empresarial, backup); leer el SMS del
  /// banco para cerrar un cobro no encaja en ninguna, y la excepción solo
  /// cubre APKs publicados antes de 2019. El manifiesto ya no declara esos
  /// permisos (ver PLAY-STORE.md §1.1), así que pedirlos devolvería denegado
  /// siempre.
  ///
  /// Se conservan el parser, el buffer y la conciliación intactos: si la
  /// confirmación pasa a llegar por el backend en lugar de por SMS, esta
  /// bandera es lo único que hay que volver a mirar, y el flujo de cobro sigue
  /// funcionando sin tocar nada más.
  static bool smsConfirmationEnabled = false;

  /// Solo Android puede leer SMS. iOS lo prohíbe de raíz.
  static bool get isSupported {
    if (!smsConfirmationEnabled) return false;
    if (kIsWeb) return false;
    try {
      return Platform.isAndroid;
    } catch (_) {
      return false;
    }
  }

  /// Pide los permisos de SMS. Devuelve `false` si el usuario los niega o si
  /// la plataforma no los soporta.
  Future<bool> requestPermissions() async {
    if (!isSupported) return false;
    try {
      final granted = await _telephony.requestSmsPermissions;
      return granted ?? false;
    } catch (e) {
      debugPrint('⚠️ Error pidiendo permisos de SMS: $e');
      return false;
    }
  }

  /// Arranca la escucha. Idempotente: llamarlo dos veces solo reinicia el
  /// temporizador de inactividad.
  ///
  /// Devuelve `false` si no hay soporte o permisos — el llamador debe seguir
  /// con el cobro normal, sin confirmación automática.
  Future<bool> startListening() async {
    if (!isSupported) {
      debugPrint('ℹ️ Escucha de SMS no soportada en esta plataforma');
      return false;
    }

    if (_listening) {
      _resetInactivityTimer();
      return true;
    }

    final granted = await requestPermissions();
    if (!granted) {
      debugPrint('⚠️ Permisos de SMS denegados — sin confirmación automática');
      return false;
    }

    try {
      _telephony.listenIncomingSms(
        onNewMessage: _handleForegroundSms,
        onBackgroundMessage: bankSmsBackgroundHandler,
      );
      _listening = true;
      _sessionStartedAt = DateTime.now();
      _resetInactivityTimer();
      debugPrint('👂 Escuchando SMS de PAGOxMOVIL');
      return true;
    } catch (e) {
      debugPrint('❌ No se pudo iniciar la escucha de SMS: $e');
      return false;
    }
  }

  /// Detiene la escucha y limpia el temporizador.
  ///
  /// No borra el buffer: un SMS puede haber llegado justo antes de cerrar y
  /// aún servir para conciliar.
  void stopListening() {
    _inactivityTimer?.cancel();
    _inactivityTimer = null;
    _listening = false;
    _sessionStartedAt = null;
    debugPrint('🛑 Escucha de SMS detenida');
  }

  void _resetInactivityTimer() {
    _inactivityTimer?.cancel();
    _inactivityTimer = Timer(inactivityTimeout, () {
      debugPrint(
        '⏰ ${inactivityTimeout.inMinutes} min sin actividad — '
        'deteniendo escucha de SMS',
      );
      stopListening();
    });
  }

  /// Fragmentos de SMS multipart recientes por remitente. Algunas operadoras
  /// entregan el mensaje de pago en dos partes; se conservan unos minutos para
  /// reintentar el parseo con la concatenación cuando llega el resto.
  final Map<String, List<_SmsFragment>> _fragments = {};

  static const Duration _fragmentTtl = Duration(minutes: 10);

  Future<void> _handleForegroundSms(SmsMessage message) async {
    if (!BankSmsParser.isKnownSender(message.address)) return;
    final body = message.body;
    if (body == null || body.isEmpty) return;

    final receivedAt = message.date != null
        ? DateTime.fromMillisecondsSinceEpoch(message.date!)
        : DateTime.now();

    var payment = BankSmsParser.parse(body, receivedAt: receivedAt);

    if (payment == null) {
      // Puede ser un fragmento de un mensaje multipart: guardarlo e
      // intentar el parseo con todo lo recibido de ese remitente.
      if (!BankSmsParser.looksLikePartialPayment(body)) return;
      final address = message.address ?? '';
      final parts = _fragments.putIfAbsent(address, () => [])
        ..add(_SmsFragment(body, receivedAt));
      parts.removeWhere(
        (f) => receivedAt.difference(f.receivedAt) > _fragmentTtl,
      );
      if (parts.length > 10) parts.removeRange(0, parts.length - 10);

      final combined =
          parts.map((f) => f.body).join(' ');
      payment = BankSmsParser.parse(combined, receivedAt: receivedAt);
      if (payment == null) {
        debugPrint('📨 Fragmento de SMS de pago incompleto — se conserva');
        return;
      }
      _fragments.remove(address);
    }

    debugPrint('📩 Pago SMS recibido: $payment');
    await appendPendingPayment(payment);
    _resetInactivityTimer();
    if (!_paymentController.isClosed) {
      _paymentController.add(payment);
    }
  }

  // --------------------------------------------------------------------------
  // Buffer de pagos pendientes de conciliar
  // --------------------------------------------------------------------------

  /// Guarda un pago en el buffer, deduplicando por id banco / huella / mensaje.
  ///
  /// `static` porque también la usa el isolate de background.
  static Future<void> appendPendingPayment(BankSmsPayment payment) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // Releer justo antes de escribir: el isolate de background y el
      // principal pueden tocar la lista casi a la vez.
      await prefs.reload();

      if (await _isPaymentAlreadyUsed(prefs, payment)) {
        debugPrint(
          '🚫 SMS de pago ya usado — no se reincorpora: ${payment.stableId}',
        );
        return;
      }

      final list = _decodePayments(prefs.getStringList(_kPendingSmsKey));
      final rawNorm = BankSmsParser.normalizeRawMessage(payment.rawMessage);

      if (list.any((p) => _samePayment(p, payment, rawNorm))) {
        return;
      }

      list.add(payment);
      _pruneOld(list);
      await prefs.setStringList(
        _kPendingSmsKey,
        list.map((p) => jsonEncode(p.toJson())).toList(),
      );
    } catch (e) {
      debugPrint('❌ Error guardando pago SMS pendiente: $e');
    }
  }

  static bool _samePayment(
    BankSmsPayment existing,
    BankSmsPayment incoming,
    String incomingRawNorm,
  ) {
    if (existing.nroTransaccionBanco == incoming.nroTransaccionBanco) {
      return true;
    }
    if (existing.rawMessage.isEmpty || incoming.rawMessage.isEmpty) {
      return false;
    }
    return BankSmsParser.normalizeRawMessage(existing.rawMessage) ==
        incomingRawNorm;
  }

  /// Pagos detectados y aún no asociados a una venta, del más reciente al más
  /// antiguo. Descarta los más viejos que [maxPaymentAge] y los ya usados.
  Future<List<BankSmsPayment>> getPendingPayments() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final list = _decodePayments(prefs.getStringList(_kPendingSmsKey));
      _pruneOld(list);
      final used = await _loadUsedEntries(prefs);
      list.removeWhere((p) => _matchesUsedEntry(p, used));
      list.sort((a, b) => b.receivedAt.compareTo(a.receivedAt));
      return list;
    } catch (e) {
      debugPrint('❌ Error leyendo pagos SMS pendientes: $e');
      return [];
    }
  }

  /// Saca un pago del buffer y lo marca como usado (anti-reuso entre ventas).
  Future<void> removePendingPayment(String nroTransaccionBanco) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final list = _decodePayments(prefs.getStringList(_kPendingSmsKey));
      BankSmsPayment? removed;
      list.removeWhere((p) {
        final match = p.nroTransaccionBanco == nroTransaccionBanco;
        if (match) removed = p;
        return match;
      });
      await prefs.setStringList(
        _kPendingSmsKey,
        list.map((p) => jsonEncode(p.toJson())).toList(),
      );
      if (removed != null) {
        await markPaymentUsed(removed!);
      } else {
        // Aun sin estar en pending, bloquear el id.
        await markPaymentUsed(
          BankSmsPayment(
            banco: 'Desconocido',
            nroTransaccionBanco: nroTransaccionBanco,
            monto: 0,
            rawMessage: '',
            receivedAt: DateTime.now(),
            idFromRawMessage: nroTransaccionBanco.startsWith('MSG:'),
          ),
        );
      }
    } catch (e) {
      debugPrint('❌ Error removiendo pago SMS: $e');
    }
  }

  /// Registra un SMS como ya conciliado con una venta.
  ///
  /// Guarda el id (banco o huella) y, si hace falta, el mensaje normalizado
  /// para que el mismo texto no se reutilice en otra operación del mismo monto.
  static Future<void> markPaymentUsed(BankSmsPayment payment) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final entries = await _loadUsedEntries(prefs);
      if (_matchesUsedEntry(payment, entries)) return;

      entries.add({
        'id': payment.stableId,
        'raw_normalized': payment.rawMessage.isNotEmpty
            ? BankSmsParser.normalizeRawMessage(payment.rawMessage)
            : null,
        'used_at': DateTime.now().toIso8601String(),
      });
      _pruneUsedEntries(entries);
      await prefs.setStringList(
        _kUsedSmsKey,
        entries.map((e) => jsonEncode(e)).toList(),
      );
      debugPrint('🔒 SMS de pago marcado como usado: ${payment.stableId}');
    } catch (e) {
      debugPrint('❌ Error marcando SMS usado: $e');
    }
  }

  Future<void> clearPendingPayments() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kPendingSmsKey);
    } catch (e) {
      debugPrint('❌ Error limpiando pagos SMS: $e');
    }
  }

  static Future<bool> _isPaymentAlreadyUsed(
    SharedPreferences prefs,
    BankSmsPayment payment,
  ) async {
    final used = await _loadUsedEntries(prefs);
    return _matchesUsedEntry(payment, used);
  }

  static bool _matchesUsedEntry(
    BankSmsPayment payment,
    List<Map<String, dynamic>> used,
  ) {
    final rawNorm = payment.rawMessage.isNotEmpty
        ? BankSmsParser.normalizeRawMessage(payment.rawMessage)
        : null;
    for (final entry in used) {
      final id = entry['id']?.toString();
      if (id != null && id == payment.stableId) return true;
      final storedRaw = entry['raw_normalized']?.toString();
      if (rawNorm != null &&
          storedRaw != null &&
          storedRaw.isNotEmpty &&
          storedRaw == rawNorm) {
        return true;
      }
    }
    return false;
  }

  static Future<List<Map<String, dynamic>>> _loadUsedEntries(
    SharedPreferences prefs,
  ) async {
    final raw = prefs.getStringList(_kUsedSmsKey);
    if (raw == null || raw.isEmpty) return [];
    final out = <Map<String, dynamic>>[];
    for (final s in raw) {
      try {
        final decoded = jsonDecode(s);
        if (decoded is Map) {
          out.add(Map<String, dynamic>.from(decoded));
        }
      } catch (_) {}
    }
    _pruneUsedEntries(out);
    return out;
  }

  static void _pruneUsedEntries(List<Map<String, dynamic>> entries) {
    final cutoff = DateTime.now().subtract(_maxUsedAge);
    entries.removeWhere((e) {
      final usedAt = DateTime.tryParse(e['used_at']?.toString() ?? '');
      return usedAt != null && usedAt.isBefore(cutoff);
    });
  }

  static List<BankSmsPayment> _decodePayments(List<String>? raw) {
    if (raw == null || raw.isEmpty) return [];
    final out = <BankSmsPayment>[];
    for (final s in raw) {
      try {
        final decoded = jsonDecode(s);
        if (decoded is Map<String, dynamic>) {
          final p = BankSmsPayment.fromJson(decoded);
          if (p.nroTransaccionBanco.isNotEmpty) out.add(p);
        } else if (decoded is Map) {
          final p = BankSmsPayment.fromJson(Map<String, dynamic>.from(decoded));
          if (p.nroTransaccionBanco.isNotEmpty) out.add(p);
        }
      } catch (_) {
        // Entrada corrupta: se descarta en silencio.
      }
    }
    return out;
  }

  static void _pruneOld(List<BankSmsPayment> list) {
    final cutoff = DateTime.now().subtract(maxPaymentAge);
    list.removeWhere((p) => p.receivedAt.isBefore(cutoff));
  }

  // --------------------------------------------------------------------------
  // Conciliación
  // --------------------------------------------------------------------------

  /// Busca en el buffer un pago cuyo monto coincida con [expectedAmount].
  ///
  /// Ante varios candidatos devuelve el más reciente. Los ya usados (mismo
  /// id o mismo mensaje) no se ofrecen de nuevo.
  Future<BankSmsPayment?> findMatchingPayment(double expectedAmount) async {
    final pending = await getPendingPayments();
    for (final p in pending) {
      if (p.matchesAmount(expectedAmount, amountTolerance)) return p;
    }
    return null;
  }

  /// Relee el inbox y reincorpora al buffer los pagos de los últimos
  /// [within] minutos.
  ///
  /// Es el respaldo para cuando Android mata el proceso y el broadcast
  /// receiver no llega a dispararse: al volver a foreground recuperamos lo que
  /// se perdió. Requiere permiso `READ_SMS`.
  Future<int> reconcileFromInbox({
    Duration within = maxPaymentAge,
  }) async {
    if (!isSupported) return 0;

    try {
      final granted = await requestPermissions();
      if (!granted) return 0;

      final messages = await _telephony.getInboxSms(
        columns: [SmsColumn.ADDRESS, SmsColumn.BODY, SmsColumn.DATE],
      );

      final cutoff = DateTime.now().subtract(within);
      // Snapshot de lo ya conocido, para contar solo lo realmente nuevo sin
      // releer prefs en cada iteración.
      final known = (await getPendingPayments())
          .map((p) => p.nroTransaccionBanco)
          .toSet();
      var recovered = 0;

      // Candidatos por remitente para reconstruir mensajes multipart.
      final bySender = <String, List<SmsMessage>>{};

      for (final m in messages) {
        if (!BankSmsParser.isKnownSender(m.address)) continue;
        final body = m.body;
        if (body == null || body.isEmpty) continue;

        final receivedAt = m.date != null
            ? DateTime.fromMillisecondsSinceEpoch(m.date!)
            : null;
        if (receivedAt == null || receivedAt.isBefore(cutoff)) continue;

        var payment = BankSmsParser.parse(body, receivedAt: receivedAt);

        if (payment == null) {
          // Fragmento multipart: agrupar por remitente y reintentar luego.
          if (BankSmsParser.looksLikePartialPayment(body)) {
            bySender.putIfAbsent(m.address ?? '', () => []).add(m);
          }
          continue;
        }

        if (!known.add(payment.nroTransaccionBanco)) continue;

        await appendPendingPayment(payment);
        recovered++;
        // Emitir al stream: sin esto, un SMS guardado por el handler de
        // background (app pausada) nunca dispara el match en las vistas
        // abiertas — se quedan esperando un evento que no llega.
        if (!_paymentController.isClosed) {
          _paymentController.add(payment);
        }
      }

      // Segundo pase: reconstruir pagos multipart concatenando los fragmentos
      // del mismo remitente ordenados por fecha.
      for (final entry in bySender.entries) {
        final parts = entry.value
          ..sort((a, b) => (a.date ?? 0).compareTo(b.date ?? 0));
        final combined = parts.map((m) => m.body).join(' ');
        final lastDate = parts.last.date;
        final receivedAt = lastDate != null
            ? DateTime.fromMillisecondsSinceEpoch(lastDate)
            : DateTime.now();
        final payment = BankSmsParser.parse(combined, receivedAt: receivedAt);
        if (payment == null) continue;
        if (!known.add(payment.nroTransaccionBanco)) continue;

        await appendPendingPayment(payment);
        recovered++;
        if (!_paymentController.isClosed) {
          _paymentController.add(payment);
        }
      }

      if (recovered > 0) {
        debugPrint('🔄 $recovered pago(s) recuperado(s) del inbox');
      }
      return recovered;
    } catch (e) {
      debugPrint('⚠️ Error reconciliando desde inbox: $e');
      return 0;
    }
  }

  void dispose() {
    stopListening();
    _paymentController.close();
  }
}

class _SmsFragment {
  final String body;
  final DateTime receivedAt;
  const _SmsFragment(this.body, this.receivedAt);
}
