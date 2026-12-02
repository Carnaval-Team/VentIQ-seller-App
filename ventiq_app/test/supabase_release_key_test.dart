import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('la clave de release es la anon, no la de servicio', () {
    final source = File('lib/config/supabase_config.dart').readAsStringSync();
    final key = RegExp(
      r"_releaseAnonKey\s*=\s*'([^']+)'",
    ).firstMatch(source)?.group(1);
    expect(key, isNotNull);
    final parts = key!.split('.');
    expect(parts, hasLength(3));
    final payload = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
    );
    expect(payload['role'], 'anon');
    expect(payload['ref'], 'vsieeihstajlrdvpuooh');
  });
}
