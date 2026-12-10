import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_colors.dart';
import '../utils/app_route_observer.dart';
import '../widgets/admin_ai_assistant_sheet.dart';

/// Envuelve toda la app y agrega un botón flotante de ayuda (asistente IA)
/// visible en TODAS las pantallas, sin tener que modificar cada Scaffold.
///
/// Se coloca en `MaterialApp.builder`. Escucha los cambios de ruta via
/// [AppRouteObserver] para ocultarse en splash/login, donde no tiene sentido.
///
/// El botón se puede **arrastrar a cualquier parte de la pantalla** y recuerda
/// dónde lo dejó cada usuario (posición relativa al área útil, en
/// `SharedPreferences`, para que sobreviva a reinicios y cambios de resolución).
class AiAssistantOverlay extends StatefulWidget {
  final Widget child;
  final GlobalKey<NavigatorState> navigatorKey;

  const AiAssistantOverlay({
    super.key,
    required this.child,
    required this.navigatorKey,
  });

  // Rutas donde NO se muestra el botón (splash / login / ventas tiene el
  // asistente integrado en su AppBar).
  static const Set<String> _hiddenRoutes = {'/', '/login', '/sales'};

  /// Clave de `SharedPreferences` con la posición `fx,fy` del botón.
  static const String prefKey = 'ai_assistant_fab_pos';

  @override
  State<AiAssistantOverlay> createState() => _AiAssistantOverlayState();
}

class _AiAssistantOverlayState extends State<AiAssistantOverlay> {
  /// Diámetro del botón. Sin cambio respecto al diseño original.
  static const double _tamano = 56;

  /// Aire mínimo contra el borde: el botón nunca queda pegado ni cortado.
  static const double _margen = 12;

  static const String _prefKey = AiAssistantOverlay.prefKey;

  /// Posición normalizada dentro del área útil: 0 = arriba/izquierda,
  /// 1 = abajo/derecha. Por defecto, abajo a la derecha como siempre.
  double _fx = 1.0;
  double _fy = 0.86;

  /// Hasta leer la preferencia no se pinta: evita un salto de esquina al abrir.
  bool _listo = false;
  bool _arrastrando = false;

  @override
  void initState() {
    super.initState();
    AppRouteObserver.instance.routeNameNotifier.addListener(_onRouteChanged);
    _leerPosicion();
  }

  @override
  void dispose() {
    AppRouteObserver.instance.routeNameNotifier.removeListener(_onRouteChanged);
    super.dispose();
  }

  void _onRouteChanged() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  bool get _visible {
    final route = AppRouteObserver.instance.routeNameNotifier.value;
    // Antes del primer push (splash inicial) también se oculta.
    if (route == null) return false;
    return !AiAssistantOverlay._hiddenRoutes.contains(route);
  }

  /// Lee la posición guardada. Si el plugin no está disponible —por ejemplo en
  /// un widget test sin `SharedPreferences.setMockInitialValues`— se queda en la
  /// esquina de siempre en lugar de romper el overlay.
  Future<void> _leerPosicion() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final partes =
          (prefs.getString(_prefKey) ?? '').split(',').map(double.tryParse);
      final valores = partes.toList();
      if (valores.length == 2 && valores[0] != null && valores[1] != null) {
        _fx = valores[0]!.clamp(0.0, 1.0);
        _fy = valores[1]!.clamp(0.0, 1.0);
      }
    } catch (_) {
      // Sin preferencias: posición por defecto.
    }
    if (mounted) setState(() => _listo = true);
  }

  Future<void> _guardarPosicion() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _prefKey,
        '${_fx.toStringAsFixed(4)},${_fy.toStringAsFixed(4)}',
      );
    } catch (_) {
      // Guardar es una comodidad, no un requisito para usar el botón.
    }
  }

  double _util(double total) =>
      (total - _tamano - 2 * _margen).clamp(0.0, double.infinity);

  void _mover(DragUpdateDetails detalles, Size pantalla) {
    final anchoUtil = _util(pantalla.width);
    final altoUtil = _util(pantalla.height);
    if (anchoUtil <= 0 || altoUtil <= 0) return;

    final izquierda = (_fx * anchoUtil + detalles.delta.dx).clamp(
      0.0,
      anchoUtil,
    );
    final arriba = (_fy * altoUtil + detalles.delta.dy).clamp(0.0, altoUtil);

    setState(() {
      _fx = izquierda / anchoUtil;
      _fy = arriba / altoUtil;
    });
  }

  void _abrirAsistente() {
    final ctx = widget.navigatorKey.currentContext;
    if (ctx != null) AdminAiAssistantSheet.show(ctx);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final pantalla = Size(constraints.maxWidth, constraints.maxHeight);
        final izquierda = _margen + _fx * _util(pantalla.width);
        final arriba = _margen + _fy * _util(pantalla.height);

        return Stack(
          children: [
            widget.child,
            if (_visible && _listo)
              Positioned(
                left: izquierda,
                top: arriba,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanStart: (_) => setState(() => _arrastrando = true),
                  onPanUpdate: (detalles) => _mover(detalles, pantalla),
                  onPanCancel: () => setState(() => _arrastrando = false),
                  onPanEnd: (_) {
                    setState(() => _arrastrando = false);
                    _guardarPosicion();
                  },
                  child: AnimatedScale(
                    scale: _arrastrando ? 1.08 : 1.0,
                    duration: const Duration(milliseconds: 120),
                    curve: Curves.easeOut,
                    child: _AiAssistantFab(onTap: _abrirAsistente),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _AiAssistantFab extends StatelessWidget {
  final VoidCallback onTap;

  const _AiAssistantFab({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(30),
        onTap: onTap,
        child: Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(
            gradient: AppColors.primaryGradient,
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: AppColors.primary.withOpacity(0.4),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: const Icon(
            Icons.support_agent,
            color: Colors.white,
            size: 28,
          ),
        ),
      ),
    );
  }
}
