import 'package:flutter/animation.dart';
import 'package:flutter/widgets.dart';

/// Duraciones del lenguaje de movimiento del admin.
///
/// Vive en un solo lugar y no en cada pantalla porque cuatro dashboards se
/// animan en paralelo: si cada uno eligiera sus tiempos, el producto se
/// sentiría ensamblado con piezas de sitios distintos. Ninguna pantalla
/// declara `Duration(...)` para movimiento; lo vigila
/// `test/motion_contract_test.dart`.
class MotionTokens {
  const MotionTokens._();

  /// Press sobre una superficie interactiva (scale 0.985).
  static const Duration press = Duration(milliseconds: 120);

  /// Sombra y borde al pasar el ratón por encima.
  static const Duration hover = Duration(milliseconds: 180);

  /// Entrada de una tarjeta o sección: fade + 8 px de subida.
  static const Duration reveal = Duration(milliseconds: 280);

  /// Retardo por elemento dentro de una entrada escalonada.
  static const Duration stagger = Duration(milliseconds: 45);

  /// Tope del retardo acumulado: una cascada de 40 tarjetas se siente como
  /// una pausa, no como un acabado.
  static const Duration staggerCap = Duration(milliseconds: 180);

  /// Crossfades de estado: pastilla de período, chip, icono.
  static const Duration panel = Duration(milliseconds: 220);

  /// Dibujo inicial de un gráfico. Se ejecuta una sola vez.
  static const Duration chart = Duration(milliseconds: 700);

  /// Cambio de datos de un gráfico que ya está dibujado.
  static const Duration chartRetarget = Duration(milliseconds: 300);

  /// Contador de un KPI en la primera carga.
  static const Duration count = Duration(milliseconds: 520);

  /// Contador de un KPI al cambiar de período: feedback de que el dato se
  /// recalculó, no adorno.
  static const Duration countQuick = Duration(milliseconds: 300);

  /// Transición de ruta global.
  static const Duration page = Duration(milliseconds: 220);

  /// Entrada del panel de marca del login: fade y 12 px desde la izquierda.
  ///
  /// No se reutiliza `reveal` porque el panel no forma parte del escalonado del
  /// formulario (arranca a la vez que él) y porque su recorrido es horizontal.
  /// Se añade aquí, y no en `login_screen.dart`, para que las duraciones del
  /// producto sigan viviendo en un solo archivo.
  static const Duration brand = Duration(milliseconds: 320);

  /// Aparición de una imagen de fondo (`frameBuilder` + `AnimatedOpacity`).
  ///
  /// Más corta que `reveal`: la foto entra **detrás** del contenido, así que
  /// competir con la entrada del texto solo emborrona la primera impresión.
  static const Duration image = Duration(milliseconds: 240);

  /// Sacudida de un aviso de error: cuatro ciclos de 6 px y vuelta a su sitio.
  static const Duration shake = Duration(milliseconds: 320);

  /// Período del barrido del esqueleto de carga.
  ///
  /// No estaba en la tabla del plan y se añade aquí en vez de escribirlo en
  /// `skeleton.dart`: el barrido necesita su propio compás y meterlo en la
  /// pantalla habría roto la regla de "toda duración sale de un token".
  static const Duration shimmer = Duration(milliseconds: 1100);
}

/// Curvas del lenguaje de movimiento. Tres son suficientes: entrar, moverse y
/// salir. Cualquier cuarta curva es una decisión de gusto disfrazada de API.
class MotionCurves {
  const MotionCurves._();

  /// Entradas, hover y transformaciones: arranca rápido y frena largo.
  static const Curve enter = Cubic(0.22, 1, 0.36, 1);

  /// Desplazamientos entre dos estados ya visibles.
  static const Curve move = Cubic(0.25, 1, 0.5, 1);

  /// Salidas: más cortas que las entradas, para no hacer esperar al usuario.
  static const Curve exit = Cubic(0.4, 0, 1, 1);
}

/// ¿El sistema pidió reducir movimiento?
///
/// `disableAnimations` es lo que expone `MediaQuery` para la preferencia de
/// accesibilidad. Cada primitiva del kit lo consulta y, si viene en `true`,
/// devuelve directamente el estado final: ni un frame intermedio, ni un
/// ticker girando de fondo.
bool prefersReducedMotion(BuildContext context) {
  return MediaQuery.maybeOf(context)?.disableAnimations ?? false;
}
