// Contrato anti-mock del admin (ratchet).
//
// Motivo: las pantallas de Marketing/CRM/Finanzas mostraban listas y cifras
// inventadas, y un fallback `_getMock*` que devuelve datos plausibles impide
// distinguir "error" de "sin datos". Este test congela los ofensores actuales
// en una allowlist; cada fase del plan (docs/planes/vistas-mock/PLAN.md) quita
// las suyas y **la allowlist nunca crece**.
//
// Reglas:
//  1. Un archivo de `lib/` con un patrón prohibido y sin entrada en la
//     allowlist hace fallar el test.
//  2. Una entrada de la allowlist cuyo archivo ya no contiene ningún patrón
//     también hace fallar el test: hay que borrar la entrada.
//  3. Un archivo de la allowlist que ya no existe hace fallar el test.
//
// Patrones prohibidos: `_getMock`, `_createTestData(`, `// Mock data`,
// `// Fallback to hardcoded`, `Datos de prueba`.
// No se prohíbe `(PRUEBA)`: aparece en un mensaje legítimo de WhatsApp.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Archivo -> fase del plan que debe eliminar su ofensor.
///
/// Vacía desde el 2026-12-09 (fase 6): no queda ningún dato mock en `lib/`.
/// El test sigue actuando de trinquete: cualquier patrón nuevo hace fallar.
const Map<String, String> _allowlist = <String, String>{};

const List<String> _bannedPatterns = <String>[
  '_getMock',
  '_createTestData(',
  '// Mock data',
  '// Fallback to hardcoded',
  'Datos de prueba',
];

String _normalize(String path) => path.replaceAll('\\', '/');

void main() {
  test('lib/ no añade datos mock fuera de la allowlist', () {
    final root = Directory('lib');
    expect(root.existsSync(), isTrue, reason: 'ejecuta el test desde ventiq_admin_app');

    final offenders = <String, List<String>>{};

    for (final entity in root.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = _normalize(entity.path);
      final content = entity.readAsStringSync();
      final matched = _bannedPatterns
          .where(content.contains)
          .toList(growable: false);
      if (matched.isNotEmpty) offenders[path] = matched;
    }

    final unexpected = offenders.keys.where((p) => !_allowlist.containsKey(p));
    expect(
      unexpected,
      isEmpty,
      reason: 'Estos archivos usan datos mock y no están en la allowlist. '
          'No añadas una entrada: quita el mock (ver docs/planes/vistas-mock/PLAN.md).\n'
          '${unexpected.map((p) => '$p -> ${offenders[p]!.join(', ')}').join('\n')}',
    );

    final stale = _allowlist.keys.where((p) => !offenders.containsKey(p));
    expect(
      stale,
      isEmpty,
      reason: 'Estas entradas de la allowlist ya no tienen mock. '
          'Borra la entrada para que la allowlist siga encogiendo.\n'
          '${stale.join('\n')}',
    );

    final missing = _allowlist.keys.where((p) => !File(p).existsSync());
    expect(missing, isEmpty,
        reason: 'La allowlist apunta a archivos que no existen:\n${missing.join('\n')}');
  });
}
