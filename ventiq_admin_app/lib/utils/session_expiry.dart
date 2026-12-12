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

/// Ancla el vencimiento local de un JWT recién emitido al reloj del equipo.
///
/// gotrue mira la sesión cada 10 s y, si `expiresAt` cae dentro de los
/// próximos 40 s, llama a `/auth/v1/token`. `isExpired` solo avisa dentro de
/// 30 s. Con el reloj adelantado, un token de una hora puede nacer con 35 s
/// de vida local: el SDK no lo llama vencido, pero igual lo refresca en cada
/// tick hasta que Auth responde 429 y cierra la sesión.
///
/// En un login o un refresh, `iat` es la hora del servidor. La vida real es
/// `exp - iat` y se cuenta desde ahora en el equipo. No alarga un token cuyo
/// vencimiento local ya coincide con esa vida. El access token no cambia.
bool alignFreshSessionClock(Session session, {DateTime? deviceNow}) {
  final issuedAt = sessionTokenIssuedAt(session);
  final expiresAt = sessionTokenExpiresAt(session);
  if (issuedAt == null || expiresAt == null) return false;
  final lifetime = expiresAt.difference(issuedAt);
  if (lifetime < const Duration(minutes: 1)) return false;
  final now = deviceNow ?? DateTime.now();
  final anchored = now.add(lifetime).millisecondsSinceEpoch ~/ 1000;
  final current = session.expiresAt;
  if (current != null && (current - anchored).abs() <= 1) return false;
  alignSessionExpiryToDeviceClock(session, issuedAt, deviceNow: now);
  return !session.isExpired;
}
