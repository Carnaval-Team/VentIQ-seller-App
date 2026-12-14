import 'package:flutter/widgets.dart';

import '../../config/app_colors.dart';
import 'motion_tokens.dart';

/// Panel o tarjeta con la decoración base de los dashboards que responde al
/// ratón y al press.
///
/// La caja es la misma que ya usan `_panel()` y `_kpiCard()`: blanco, radio 12,
/// borde hairline y sombra mínima. El acento del hover es un cambio de sombra y
/// de color de borde, nunca de tamaño: si el panel creciera, empujaría a sus
/// vecinos y el layout temblaría con el cursor.
///
/// El `InkWell` con su ripple lo pone la pantalla **por dentro**; este widget
/// aporta la caja, el hover y el press.
class AnimatedSurface extends StatefulWidget {
  const AnimatedSurface({
    super.key,
    this.child,
    this.onTap,
    this.borderRadius = 12,
    this.hover = true,
    this.dimWhenDisabled = false,
    this.padding = EdgeInsets.zero,
  });

  final Widget? child;

  /// Tap de la superficie completa. Si la pantalla mete además un `InkWell`
  /// para el ripple, deja este en `null` y el press se sigue viendo igual.
  final VoidCallback? onTap;

  final double borderRadius;

  /// En móvil no hay cursor: la Fase 2 lo apaga para ahorrarse el `MouseRegion`.
  final bool hover;

  /// Atenuar la superficie cuando no hay `onTap` (acción no disponible).
  final bool dimWhenDisabled;

  /// Padding interior. Va aquí y no en el `child` porque el hueco tiene que
  /// quedar dentro de la caja blanca, no fuera.
  final EdgeInsetsGeometry padding;

  @override
  State<AnimatedSurface> createState() => _AnimatedSurfaceState();
}

class _AnimatedSurfaceState extends State<AnimatedSurface> {
  bool _hovered = false;
  bool _pressed = false;

  void _cambiarHover(bool valor) {
    if (_hovered == valor || !mounted) return;
    setState(() => _hovered = valor);
  }

  void _cambiarPress(bool valor) {
    if (_pressed == valor || !mounted) return;
    setState(() => _pressed = valor);
  }

  BoxDecoration _decoracion({required bool resaltado}) {
    return BoxDecoration(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(widget.borderRadius),
      // Border.all uniforme: un borde asimétrico con borderRadius lanza un
      // assert en runtime que `dart analyze` no ve.
      border: Border.all(
        color: resaltado
            ? AppColors.primary.withValues(alpha: 0.25)
            : AppColors.border,
      ),
      boxShadow: [
        BoxShadow(
          color: const Color(0xFF1F2937).withValues(alpha: 0.06),
          blurRadius: resaltado ? 10 : 3,
          offset: resaltado ? const Offset(0, 4) : const Offset(0, 1),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final reducido = prefersReducedMotion(context);
    final resaltado = widget.hover && _hovered;
    final decoracion = _decoracion(resaltado: resaltado);

    // Con movimiento reducido se pinta el estado final sin animar: una caja
    // normal con la decoración de destino, no un implicit con duración cero
    // (que todavía necesita un tick para llegar).
    Widget caja = reducido
        ? Container(
            padding: widget.padding,
            decoration: decoracion,
            clipBehavior: Clip.antiAlias,
            child: widget.child,
          )
        : AnimatedContainer(
            duration: MotionTokens.hover,
            curve: MotionCurves.enter,
            padding: widget.padding,
            decoration: decoracion,
            clipBehavior: Clip.antiAlias,
            child: widget.child,
          );

    if (!reducido) {
      caja = AnimatedScale(
        // 0.985 y no 0.96: en una tarjeta grande, más de eso se lee como un
        // salto en vez de como un hundimiento.
        scale: _pressed ? 0.985 : 1,
        duration: MotionTokens.press,
        curve: MotionCurves.enter,
        child: caja,
      );
    }

    if (widget.dimWhenDisabled && widget.onTap == null) {
      caja = Opacity(opacity: 0.55, child: caja);
    }

    return MouseRegion(
      onEnter: widget.hover ? (_) => _cambiarHover(true) : null,
      onExit: widget.hover ? (_) => _cambiarHover(false) : null,
      child: Listener(
        // El press se escucha con `Listener` y no con `onTapDown` del
        // `GestureDetector` porque la pantalla mete un `InkWell` dentro: en la
        // arena de gestos gana el hijo, y el press de la tarjeta no llegaría
        // nunca a dispararse.
        onPointerDown: (_) => _cambiarPress(true),
        onPointerUp: (_) => _cambiarPress(false),
        onPointerCancel: (_) => _cambiarPress(false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: caja,
        ),
      ),
    );
  }
}
