// Contrato del kit de movimiento.
//
// Se leen los `.dart` como texto, igual que los contratos SQL del repo: no
// hace falta compilar la app para vigilar una regla estructural. Las rutas son
// relativas a `ventiq_admin_app` porque `flutter test` corre desde ahí.
//
// Reglas que congela:
//  1. `pubspec.yaml` no arrastra paquetes de animación (el plan lo prohíbe).
//  2. Cada primitiva del kit consulta `prefersReducedMotion`.
//  3. Las pantallas del plan no declaran duraciones de movimiento propias:
//     todas salen de `MotionTokens`.
//  4. El kit no anima tamaño (`AnimatedSize`).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Primitivas que deben respetar la preferencia de accesibilidad.
const List<String> _primitivas = <String>[
  'lib/widgets/motion/reveal.dart',
  'lib/widgets/motion/count_up.dart',
  'lib/widgets/motion/animated_surface.dart',
  'lib/widgets/motion/chart_reveal.dart',
  'lib/widgets/motion/skeleton.dart',
];

/// Pantallas que el plan anima. `fondo_inversion` cuenta con tres archivos
/// porque el resumen está partido en pestaña, widgets y gráficos.
const List<String> _pantallas = <String>[
  'lib/screens/dashboard_web_screen.dart',
  'lib/screens/dashboard_screen.dart',
  'lib/screens/products_dashboard_screen.dart',
  'lib/screens/inventory_dashboard.dart',
  'lib/screens/fondo_inversion/fondo_resumen_tab.dart',
  'lib/screens/fondo_inversion/resumen_widgets.dart',
  'lib/screens/fondo_inversion/resumen_graficos.dart',
  'lib/screens/login_screen.dart',
];

/// `duration:` (o sus parientes) con un literal en milisegundos o
/// microsegundos: la forma en que se cuela un tiempo de movimiento escrito a
/// mano. `Duration(seconds: 2)` de un SnackBar y `Duration.zero` de
/// `fl_chart` no entran aquí porque no son movimiento nuestro.
final RegExp _duracionDeMovimiento = RegExp(
  r'(?:duration|transitionDuration|reverseTransitionDuration|'
  r'animationDuration)\s*:\s*(?:const\s+)?Duration\(\s*'
  r'(?:milliseconds|microseconds)\s*:',
);

String _leer(String ruta) {
  final archivo = File(ruta);
  expect(
    archivo.existsSync(),
    isTrue,
    reason: 'no existe $ruta (¿el test corre desde ventiq_admin_app?)',
  );
  return archivo.readAsStringSync();
}

int _linea(String texto, int posicion) =>
    texto.substring(0, posicion).split('\n').length;

void main() {
  test('pubspec no arrastra paquetes de animación', () {
    final pubspec = _leer('pubspec.yaml');
    for (final paquete in <String>['flutter_animate', 'lottie', 'rive']) {
      expect(
        pubspec.contains(paquete),
        isFalse,
        reason: 'el plan prohíbe $paquete: el kit se escribe con el SDK',
      );
    }
  });

  test('cada primitiva del kit respeta reducir movimiento', () {
    for (final ruta in _primitivas) {
      expect(
        _leer(ruta),
        contains('prefersReducedMotion'),
        reason: '$ruta no consulta prefersReducedMotion: con la preferencia '
            'del sistema activada seguiría animando',
      );
    }
    expect(
      _leer('lib/widgets/motion/motion_tokens.dart'),
      contains('bool prefersReducedMotion('),
      reason: 'la primitiva vive en motion_tokens.dart; el resto la importa',
    );
  });

  test('el barrel exporta el kit completo', () {
    final barrel = _leer('lib/widgets/motion/motion.dart');
    for (final archivo in <String>[
      'animated_surface.dart',
      'chart_reveal.dart',
      'count_up.dart',
      'motion_tokens.dart',
      'reveal.dart',
      'skeleton.dart',
    ]) {
      expect(
        barrel,
        contains("export '$archivo';"),
        reason: 'motion.dart no exporta $archivo',
      );
    }
  });

  test('las pantallas no declaran duraciones de movimiento propias', () {
    final ofensores = <String>[];
    for (final ruta in _pantallas) {
      final texto = _leer(ruta);
      for (final coincidencia in _duracionDeMovimiento.allMatches(texto)) {
        ofensores.add(
          '$ruta:${_linea(texto, coincidencia.start)} -> '
          '${coincidencia.group(0)!.replaceAll('\n', ' ')}',
        );
      }
    }
    expect(
      ofensores,
      isEmpty,
      reason: 'Estas líneas escriben un tiempo de movimiento a mano. Usa '
          'MotionTokens/MotionCurves (ver '
          'docs/planes/animaciones-dashboards/PLAN.md):\n${ofensores.join('\n')}',
    );
  });

  test('el kit no anima tamaño', () {
    for (final ruta in <String>[
      ..._primitivas,
      'lib/widgets/motion/motion_tokens.dart',
    ]) {
      final texto = _leer(ruta);
      expect(
        texto,
        isNot(contains('AnimatedSize')),
        reason: '$ruta anima el tamaño: eso mueve el layout de las tarjetas '
            'vecinas. Anima transform y opacity.',
      );
    }
  });
}
