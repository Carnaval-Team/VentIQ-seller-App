import 'dart:ui' show FontFeature;

import 'package:flutter/widgets.dart';

import 'motion_tokens.dart';

/// Cifra de un KPI que cuenta desde cero hasta su valor.
///
/// Se usa `TweenAnimationBuilder` en vez de un controller propio porque ya
/// resuelve lo difícil: cuando `value` cambia a mitad de vuelo, retargetea
/// desde la cifra actual en lugar de saltar a cero. Ese es justo el
/// comportamiento que quiere el cambio de período.
///
/// El `RepaintBoundary` y las cifras tabulares no son cosmética: sin ellas el
/// texto cambia de ancho en cada frame y arrastra el layout del panel.
class CountUp extends StatelessWidget {
  const CountUp({
    super.key,
    required this.value,
    required this.format,
    this.style,
    this.duration,
    this.decimals = 0,
  });

  /// Destino del contador. Negativo se pinta tal cual: el kit no corrige datos.
  final double value;

  /// Cómo se pinta cada frame. La pantalla conserva su formato actual (moneda,
  /// separador de miles, sufijo) pasándolo aquí.
  final String Function(double valor) format;

  final TextStyle? style;

  /// Por defecto `MotionTokens.count`. Al cambiar de período conviene
  /// `MotionTokens.countQuick`.
  final Duration? duration;

  /// Decimales de los frames intermedios. El último frame usa `value` exacto,
  /// de modo que el resultado final siempre es `format(value)`.
  final int decimals;

  @override
  Widget build(BuildContext context) {
    final duracion = duration ?? MotionTokens.count;

    // Con movimiento reducido no hay frames intermedios que enseñar.
    if (prefersReducedMotion(context)) {
      return RepaintBoundary(child: _texto(format(value)));
    }

    return RepaintBoundary(
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: 0, end: value),
        duration: duracion,
        curve: MotionCurves.enter,
        builder: (context, animado, _) => _texto(format(_estabilizar(animado))),
      ),
    );
  }

  /// Fija la precisión de los frames intermedios.
  ///
  /// Un formateador que muestre muchos decimales haría temblar el texto
  /// (`12.0000000001`), y el ancho depende de eso. El frame final se deja
  /// intacto para no redondear la cifra real que se quería enseñar.
  double _estabilizar(double animado) {
    if (animado == value) return value;
    return double.parse(animado.toStringAsFixed(decimals.clamp(0, 6)));
  }

  Widget _texto(String texto) {
    final base = style ?? const TextStyle();
    return Text(
      texto,
      style: base.copyWith(
        fontFeatures: <FontFeature>[
          ...?base.fontFeatures,
          // Función tabular: todos los dígitos con el mismo avance.
          const FontFeature.tabularFigures(),
        ],
      ),
    );
  }
}
