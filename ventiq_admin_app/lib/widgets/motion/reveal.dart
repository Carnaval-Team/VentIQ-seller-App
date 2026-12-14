import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'motion_tokens.dart';

/// Orquesta la entrada de un grupo de widgets con **un** solo
/// `AnimationController`.
///
/// Un controller por tarjeta serían N tickers y N arranques desfasados; con
/// uno solo, el escalonado es una única línea de tiempo. Además el estado
/// sobrevive al rebuild, así que un `setState` de recarga no reinicia la
/// entrada: solo se vuelve a animar si el widget se desmonta y se monta.
class RevealGroup extends StatefulWidget {
  const RevealGroup({super.key, required this.count, required this.child});

  /// Cuántos elementos se van a revelar. Se usa para que un índice fuera de
  /// rango no empuje su retardo hasta el tope del escalonado.
  final int count;

  final Widget child;

  @override
  State<RevealGroup> createState() => _RevealGroupState();
}

class _RevealGroupState extends State<RevealGroup>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _arrancado = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      // Cubre al último elemento: su retardo máximo (el tope) más su propio
      // revelado. Pasado ese punto no queda nada por entrar.
      duration: MotionTokens.reveal + MotionTokens.staggerCap,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // `MediaQuery` no se puede leer en `initState`; aquí sí y sigue siendo
    // antes del primer build, así que con movimiento reducido el primer frame
    // ya está en su estado final.
    //
    // La bandera evita que un cambio de `MediaQuery` (por ejemplo al mover la
    // ventana a otra pantalla) vuelva a arrancar la entrada.
    if (_arrancado) return;
    _arrancado = true;
    if (prefersReducedMotion(context)) {
      _controller.value = 1;
    } else {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _RevealGroupScope(
      controller: _controller,
      count: widget.count,
      child: widget.child,
    );
  }
}

class _RevealGroupScope extends InheritedWidget {
  const _RevealGroupScope({
    required this.controller,
    required this.count,
    required super.child,
  });

  final AnimationController controller;
  final int count;

  static _RevealGroupScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_RevealGroupScope>();

  @override
  bool updateShouldNotify(_RevealGroupScope oldWidget) =>
      controller != oldWidget.controller || count != oldWidget.count;
}

/// Entrada de un elemento dentro de un `RevealGroup`: fade de opacidad 0→1 y
/// subida de 8 px.
///
/// Se compone sobre la línea de tiempo del grupo con un `Interval`, así que
/// este widget no tiene ticker propio. Pinta con opacidad y `Transform` (no
/// `AnimatedOpacity`): son pintura pura, no provocan layout ni aunque el
/// contenedor cambie de tamaño.
class Reveal extends StatefulWidget {
  const Reveal({
    super.key,
    required this.index,
    this.offset = const Offset(0, 8),
    this.child,
  });

  /// Posición dentro del grupo. Define el retardo: `index * stagger`, con tope.
  final int index;

  /// Desplazamiento inicial. Por defecto la subida de 8 px del plan.
  final Offset offset;

  final Widget? child;

  @override
  State<Reveal> createState() => _RevealState();
}

class _RevealState extends State<Reveal> {
  AnimationController? _padre;
  CurvedAnimation? _curva;
  double _inicio = 0;
  double _fin = 1;
  Offset _offset = Offset.zero;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _componer();
  }

  @override
  void didUpdateWidget(Reveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    // El índice o el desplazamiento pueden cambiar sin que el grupo cambie
    // (una tarjeta que se reordena); hay que recomponer el intervalo.
    if (oldWidget.index != widget.index || oldWidget.offset != widget.offset) {
      _componer();
    }
  }

  @override
  void dispose() {
    // `CurvedAnimation` se suscribe al padre en su constructor, así que hay
    // que soltarla: si se creara en cada `build`, cada rebuild dejaría un
    // listener colgado del controller del grupo.
    _curva?.dispose();
    super.dispose();
  }

  void _componer() {
    final scope = _RevealGroupScope.maybeOf(context);
    final padre = scope?.controller;
    final total = padre?.duration?.inMicroseconds ?? 0;

    if (padre == null || total <= 0) {
      _curva?.dispose();
      _curva = null;
      _padre = null;
      return;
    }

    final ultimo = (scope?.count ?? 1) > 1 ? scope!.count - 1 : 0;
    final indice = widget.index.clamp(0, ultimo).toInt();
    final retardo = math.min(
      indice * MotionTokens.stagger.inMicroseconds,
      MotionTokens.staggerCap.inMicroseconds,
    );
    final inicio = (retardo / total).clamp(0.0, 1.0).toDouble();
    final fin = ((retardo + MotionTokens.reveal.inMicroseconds) / total)
        .clamp(inicio, 1.0)
        .toDouble();

    final sinCambios = identical(padre, _padre) &&
        inicio == _inicio &&
        fin == _fin &&
        widget.offset == _offset &&
        _curva != null;
    if (sinCambios) return;

    _curva?.dispose();
    _inicio = inicio;
    _fin = fin;
    _offset = widget.offset;
    _padre = padre;
    _curva = CurvedAnimation(
      parent: padre,
      curve: Interval(inicio, fin, curve: MotionCurves.enter),
    );
  }

  @override
  Widget build(BuildContext context) {
    final curva = _curva;
    if (curva == null) {
      // Sin grupo (o sin línea de tiempo) el hijo se pinta ya en su sitio:
      // dejarlo en opacidad 0 convertiría un Reveal suelto en una tarjeta
      // invisible.
      return widget.child ?? const SizedBox.shrink();
    }
    // `SlideTransition` NO sirve aquí: documenta que su `Offset` es una
    // *fracción del tamaño del hijo*, así que `Offset(0, 8)` no son 8 px sino
    // ocho alturas de tarjeta y la entrada sale volando desde fuera de la
    // pantalla. La subida se interpola en píxeles.
    return FadeTransition(
      opacity: curva,
      child: AnimatedBuilder(
        animation: curva,
        builder:
            (context, hijo) => Transform.translate(
              offset: Offset.lerp(_offset, Offset.zero, curva.value)!,
              child: hijo,
            ),
        child: widget.child,
      ),
    );
  }
}
