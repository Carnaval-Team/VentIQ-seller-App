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

/// `iat` del JWT. En un login o un refresh acaba de emitirlo el servidor,
/// así que vale como muestra de su reloj.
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

bool isTransientAuthFailure(AuthException error) =>
    error is AuthRetryableFetchException ||
    error.statusCode == '429' ||
    (int.tryParse(error.statusCode ?? '') ?? 0) >= 500;

bool isDefinitiveAccessDenial(Object error) =>
    (error is PostgrestException && error.code == '42501') ||
    error.toString() ==
        'Exception: Usuario no autorizado: debe ser vendedor, gerente o supervisor';

bool isInvalidRefreshToken(AuthException error) => const {
  'refresh_token_not_found',
  'refresh_token_already_used',
  'session_not_found',
  'session_expired',
}.contains(error.code);
