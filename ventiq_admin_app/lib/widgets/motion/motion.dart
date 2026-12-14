/// Kit de movimiento de los dashboards.
///
/// Barrel para que una pantalla se anime con un solo import:
///
/// ```dart
/// import '../../widgets/motion/motion.dart';
/// ```
///
/// Dentro de un `RevealGroup`, cada tarjeta se envuelve en `Reveal(index: i)`;
/// las cifras de los KPI usan `CountUp`, los paneles `AnimatedSurface`, los
/// gráficos `ChartReveal` y la carga `SkeletonScope` + `SkeletonPanel`.
library;

export 'animated_surface.dart';
export 'chart_reveal.dart';
export 'count_up.dart';
export 'motion_tokens.dart';
export 'reveal.dart';
export 'skeleton.dart';
