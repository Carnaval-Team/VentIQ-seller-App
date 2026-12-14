import 'package:flutter/widgets.dart';

import 'motion_tokens.dart';

/// Dibuja una vez un gráfico de izquierda a derecha.
///
/// El puerto `builder` recibe `t ∈ [0, 1]` **ya con la curva aplicada**: el
/// gráfico no debe traducir la geometría, solo multiplicar por `t`. Así el
/// ritmo lo decide el kit y no cada `fl_chart` con su `duration: 150 ms`
/// heredado, que además arranca en el valor final y no dibuja nada.
///
/// Con movimiento reducido `t` vale 1 desde el primer frame.
class ChartReveal extends StatefulWidget {
  const ChartReveal({super.key, required this.animate, required this.builder});

  /// Se usa para volver a dibujar cuando llegan datos nuevos. El primer
  /// dibujo no lo espera: al montar, el gráfico ya tiene datos o no existiría.
  final bool animate;

  final Widget Function(BuildContext context, double t) builder;

  @override
  State<ChartReveal> createState() => _ChartRevealState();
}

class _ChartRevealState extends State<ChartReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _curva;
  bool _arrancado = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: MotionTokens.chart,
    );
    _curva = CurvedAnimation(parent: _controller, curve: MotionCurves.enter);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // `MediaQuery` no está disponible en `initState`. Aquí el arranque sigue
    // ocurriendo antes del primer build, así que con movimiento reducido el
    // primer frame ya vale 1 y no se ve un solo trazo a medias.
    if (_arrancado) return;
    _arrancado = true;
    if (prefersReducedMotion(context)) {
      _controller.value = 1;
    } else {
      _controller.forward(from: 0);
    }
  }

  @override
  void didUpdateWidget(ChartReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    // `animate` pasa de false a true cuando el período cambió y el gráfico ya
    // tiene los datos nuevos: se vuelve a dibujar una sola vez.
    if (!oldWidget.animate && widget.animate) {
      if (!prefersReducedMotion(context)) {
        _controller.forward(from: 0);
      }
    }
  }

  @override
  void dispose() {
    _curva.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _curva,
      builder: (context, _) => widget.builder(context, _curva.value),
    );
  }
}
