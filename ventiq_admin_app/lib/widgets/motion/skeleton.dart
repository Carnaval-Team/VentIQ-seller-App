import 'package:flutter/widgets.dart';

import '../../config/app_colors.dart';
import 'motion_tokens.dart';

/// Mantiene **un** `AnimationController` para todo el árbol de esqueletos.
///
/// Un esqueleto suele ser una docena de cajas: con un controller por caja
/// serían una docena de tickers repitiéndose en `repeat` y una docena de
/// barridos desincronizados. Con uno solo, el brillo recorre la pantalla como
/// una sola luz.
class SkeletonScope extends StatefulWidget {
  const SkeletonScope({super.key, required this.child});

  final Widget child;

  @override
  State<SkeletonScope> createState() => _SkeletonScopeState();
}

class _SkeletonScopeState extends State<SkeletonScope>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _arrancado = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: MotionTokens.shimmer,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // `MediaQuery` no se puede leer en `initState`. Con movimiento reducido no
    // se repite nada: las cajas se quedan en una posición fija del barrido.
    if (_arrancado) return;
    _arrancado = true;
    if (!prefersReducedMotion(context)) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _SkeletonAnimationScope(animation: _controller, child: widget.child);
  }
}

class _SkeletonAnimationScope extends InheritedWidget {
  const _SkeletonAnimationScope({required this.animation, required super.child});

  final Animation<double> animation;

  static _SkeletonAnimationScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SkeletonAnimationScope>();

  @override
  bool updateShouldNotify(_SkeletonAnimationScope oldWidget) =>
      animation != oldWidget.animation;
}

/// Una forma gris con el barrido del esqueleto.
///
/// No dibuja texto ni cifras a propósito: un cero de relleno se lee como un
/// dato medido, y el contrato de `ventiq_admin_app` prohíbe inventar datos.
class SkeletonBox extends StatelessWidget {
  const SkeletonBox({super.key, this.width, this.height, this.radius = 8});

  /// Si se dejan en `null`, el padre decide el tamaño. Dentro de un `Column`
  /// una caja sin alto mide cero: hay que pasarlo.
  final double? width;
  final double? height;

  final double radius;

  @override
  Widget build(BuildContext context) {
    final scope = _SkeletonAnimationScope.maybeOf(context);
    final animacion = scope?.animation;

    Widget caja(double t) {
      return SizedBox(
        width: width,
        height: height,
        child: DecoratedBox(decoration: _decoracion(t)),
      );
    }

    if (animacion == null || prefersReducedMotion(context)) {
      // Sin `SkeletonScope` (o sin permiso de movimiento) la forma se pinta
      // quieta y plana: no se crea un ticker que nadie va a detener, y un
      // barrido congelado a media pasada se leería como un error de pintado.
      return SizedBox(
        width: width,
        height: height,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: AppColors.surfaceVariant,
            borderRadius: BorderRadius.circular(radius),
          ),
        ),
      );
    }

    return AnimatedBuilder(
      animation: animacion,
      builder: (context, _) => caja(animacion.value),
    );
  }

  BoxDecoration _decoracion(double t) {
    // El barrido mueve los extremos del gradiente, no el tamaño de la caja:
    // el esqueleto nunca provoca layout.
    final inicio = -1.5 + 3.0 * t;
    return BoxDecoration(
      borderRadius: BorderRadius.circular(radius),
      gradient: LinearGradient(
        begin: Alignment(inicio, 0),
        end: Alignment(inicio + 1.0, 0),
        colors: const <Color>[
          AppColors.surfaceVariant,
          AppColors.border,
          AppColors.surfaceVariant,
        ],
        stops: const <double>[0.0, 0.5, 1.0],
      ),
    );
  }
}

/// La caja de un panel real, con formas grises en vez de contenido.
///
/// Misma decoración que `AnimatedSurface` (blanco, radio 12, borde, sombra)
/// para que al llegar los datos el panel no salte de sitio ni de color: lo
/// único que cambia es lo de dentro.
class SkeletonPanel extends StatelessWidget {
  const SkeletonPanel({
    super.key,
    this.child,
    this.width,
    this.height,
    this.borderRadius = 12,
    this.padding = const EdgeInsets.all(16),
  });

  /// Forma del contenido: normalmente una `Column` de `SkeletonBox`.
  final Widget? child;

  final double? width;
  final double? height;
  final double borderRadius;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      padding: padding,
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(color: AppColors.border),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF1F2937).withValues(alpha: 0.06),
            blurRadius: 3,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: child,
    );
  }
}
