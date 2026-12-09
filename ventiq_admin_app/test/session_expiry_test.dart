import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:ventiq_admin_app/utils/session_expiry.dart';

Map<String, dynamic> _sessionData(DateTime expiresAt, {DateTime? issuedAt}) {
  String encode(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return {
    'access_token':
        '${encode({'alg': 'HS256', 'typ': 'JWT'})}.${encode({'sub': 'test-user', 'exp': expiresAt.millisecondsSinceEpoch ~/ 1000, if (issuedAt != null) 'iat': issuedAt.millisecondsSinceEpoch ~/ 1000})}.test-signature',
    'refresh_token': 'test-refresh-token',
    'token_type': 'bearer',
    'user': {
      'id': 'test-user',
      'app_metadata': <String, dynamic>{},
      'user_metadata': <String, dynamic>{},
      'aud': 'authenticated',
      'created_at': '2026-01-01T00:00:00Z',
    },
  };
}

void main() {
  test('reloj adelantado: el JWT nuevo deja de verse vencido', () {
    final deviceNow = DateTime.now();
    final serverNow = deviceNow.toUtc().subtract(const Duration(hours: 2));
    final expiresAt = serverNow.add(const Duration(hours: 1));
    final session = Session.fromJson(
      _sessionData(expiresAt, issuedAt: serverNow),
    )!;
    final token = session.accessToken;

    expect(session.isExpired, isTrue);

    expect(alignFreshSessionClock(session, deviceNow: deviceNow), isTrue);

    expect(session.isExpired, isFalse);
    expect(session.accessToken, token);
    expect(
      sessionTokenExpiresAt(session)!.millisecondsSinceEpoch ~/ 1000,
      expiresAt.millisecondsSinceEpoch ~/ 1000,
    );
    expect(
      session.expiresAt,
      deviceNow.add(const Duration(hours: 1)).millisecondsSinceEpoch ~/ 1000,
    );
  });

  test('no alarga un token cuyo reloj ya coincide con la vida real', () {
    final deviceNow = DateTime.now();
    final issuedAt = deviceNow.toUtc();
    final session = Session.fromJson(
      _sessionData(
        issuedAt.add(const Duration(minutes: 30)),
        issuedAt: issuedAt,
      ),
    )!;
    final before = session.expiresAt;

    expect(session.isExpired, isFalse);
    expect(alignFreshSessionClock(session, deviceNow: deviceNow), isFalse);
    expect(session.expiresAt, before);
  });

  test('35 s locales no cuentan como vencido, pero gotrue igual refrescaría', () {
    final deviceNow = DateTime.now();
    final issuedAt = deviceNow.toUtc().subtract(
      const Duration(minutes: 59, seconds: 25),
    );
    final session = Session.fromJson(
      _sessionData(
        issuedAt.add(const Duration(hours: 1)),
        issuedAt: issuedAt,
      ),
    )!;

    expect(session.isExpired, isFalse);

    expect(alignFreshSessionClock(session, deviceNow: deviceNow), isTrue);

    expect(session.isExpired, isFalse);
    expect(
      session.expiresAt,
      deviceNow.add(const Duration(hours: 1)).millisecondsSinceEpoch ~/ 1000,
    );
  });

  test('un JWT sin vida útil no se reescribe', () {
    final now = DateTime.now().toUtc();
    final session = Session.fromJson(
      _sessionData(
        now.subtract(const Duration(minutes: 5)),
        issuedAt: now.subtract(const Duration(seconds: 20)),
      ),
    )!;

    expect(session.isExpired, isTrue);
    expect(alignFreshSessionClock(session), isFalse);
    expect(session.isExpired, isTrue);
  });
}
