import 'dart:async';

/// Petición que se dio por perdida al vencer su deadline.
///
/// Implementa [TimeoutException] a propósito: así todo el código que ya
/// distingue un timeout de un error de aplicación (incluido `supabase_flutter`,
/// que envuelve los fallos de auth) lo sigue reconociendo sin cambiar una línea.
class NetTimeoutException implements TimeoutException {
  NetTimeoutException(this.fase, this.limite);

  /// Qué venció: `ttfb` (no llegó la respuesta) o `total` (llegó a medias).
  final String fase;

  /// El límite que se superó.
  final Duration limite;

  @override
  final Duration? duration = null;

  @override
  String get message => 'la red no respondió ($fase) en ${limite.inSeconds}s';

  @override
  String toString() =>
      'NetTimeoutException: $message [${limite.inMilliseconds} ms]';
}
