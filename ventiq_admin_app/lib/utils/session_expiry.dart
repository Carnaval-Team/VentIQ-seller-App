import 'dart:convert';

import 'package:supabase_flutter/supabase_flutter.dart';

Map<String, dynamic>? sessionTokenPayload(Session session) {
  try {
    final parts = session.accessToken.split('.');
    if (parts.length != 3) return null;
    final payload = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
    );
    if (payload is! Map<String, dynamic>) return null;
    return payload;
  } on FormatException {
    return null;
  } on RangeError {
    return null;
  }
}

DateTime? _claimInstant(Map<String, dynamic>? payload, String claim) {
  final value = payload?[claim];
  if (value is! int) return null;
  return DateTime.fromMillisecondsSinceEpoch(value * 1000, isUtc: true);
}

DateTime? sessionTokenExpiresAt(Session session) =>
    _claimInstant(sessionTokenPayload(session), 'exp');

/// `iat` del JWT. En un login o un refresh acaba de emitirlo el servidor.
DateTime? sessionTokenIssuedAt(Session session) =>
    _claimInstant(sessionTokenPayload(session), 'iat');

void alignSessionExpiryToDeviceClock(
  Session session,
  DateTime serverNow, {
  DateTime? deviceNow,
}) {
  final expiresAt = sessionTokenExpiresAt(session);
  if (expiresAt == null) return;
  final remaining = expiresAt.difference(serverNow);
  session.expiresAt =
      (deviceNow ?? DateTime.now()).add(remaining).millisecondsSinceEpoch ~/
      1000;
}

/// Corrige el vencimiento local cuando un JWT recién emitido ya parece vencido.
///
/// gotrue revisa la sesión cada 10 s y, si `expiresAt` cae dentro de los
/// próximos 30 s, llama a `/auth/v1/token`. Con el reloj del equipo adelantado
/// casi toda la vida del JWT, cada token nuevo nace "vencido" y la petición se
/// repite en cada tick hasta que Auth responde 429 y el SDK cierra la sesión.
///
/// Solo reescribe `Session.expiresAt`. El access token no cambia. Si el SDK
/// todavía lo considera vigente, no hace nada: así un `tokenRefreshed` de
/// recuperación no alarga un JWT que sigue en plazo.
bool alignFreshSessionClock(Session session, {DateTime? deviceNow}) {
  if (!session.isExpired) return false;
  final issuedAt = sessionTokenIssuedAt(session);
  final expiresAt = sessionTokenExpiresAt(session);
  if (issuedAt == null || expiresAt == null) return false;
  final lifetime = expiresAt.difference(issuedAt);
  if (lifetime < const Duration(minutes: 1)) return false;
  alignSessionExpiryToDeviceClock(
    session,
    issuedAt,
    deviceNow: deviceNow,
  );
  return !session.isExpired;
}
