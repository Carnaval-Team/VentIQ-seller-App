import 'dart:async';

import '../services/net_timeout.dart';

/// Cómo terminó una escritura (venta, cobro, cierre de turno).
enum ResultadoEscritura {
  /// El servidor confirmó.
  ok,

  /// Se venció el plazo sin confirmación. **La operación pudo haber quedado
  /// registrada**: por eso hay que reenviar la *misma* solicitud con su clave,
  /// nunca una nueva.
  vencida,

  /// Fallo de transporte (sin red, DNS, TLS, conexión cortada).
  errorRed,

  /// El servidor contestó con un error de negocio (permisos, contrato, datos).
  errorNegocio,
}

/// Resultado tipado de una escritura.
///
/// Existe para que la UI no tenga que distinguir un `TimeoutException` de un
/// `PostgrestException` a mano — y, sobre todo, para que un timeout **no** se
/// confunda con un fallo definitivo.
class ResultadoOperacion<T> {
  const ResultadoOperacion({
    required this.estado,
    required this.transcurrido,
    this.valor,
    this.error,
  });

  final ResultadoEscritura estado;

  /// Cuánto tardó (o cuánto se esperó antes de cortar).
  final Duration transcurrido;

  final T? valor;
  final Object? error;

  bool get ok => estado == ResultadoEscritura.ok;

  /// `true` si la operación pudo quedar registrada en el servidor.
  bool get pudoQuedarRegistrada =>
      estado == ResultadoEscritura.vencida ||
      estado == ResultadoEscritura.errorRed;

  @override
  String toString() => 'ResultadoOperacion(${estado.name}, $transcurrido)';
}

/// Ejecuta una escritura con plazo y la clasifica.
///
/// No reintenta: reintentar una escritura a ciegas es cómo se duplican las
/// ventas. Solo dice qué pasó y deja que el llamante reenvíe la misma solicitud
/// con su clave de idempotencia.
Future<ResultadoOperacion<T>> conPlazo<T>(
  Future<T> Function() operacion, {
  required Duration limite,
}) async {
  final Stopwatch reloj = Stopwatch()..start();
  try {
    final T valor = await operacion().timeout(limite);
    reloj.stop();
    return ResultadoOperacion<T>(
      estado: ResultadoEscritura.ok,
      transcurrido: reloj.elapsed,
      valor: valor,
    );
  } on TimeoutException catch (e) {
    reloj.stop();
    return ResultadoOperacion<T>(
      estado: ResultadoEscritura.vencida,
      transcurrido: reloj.elapsed,
      error: e,
    );
  } catch (e) {
    reloj.stop();
    return ResultadoOperacion<T>(
      estado: esFalloDeRed(e)
          ? ResultadoEscritura.errorRed
          : ResultadoEscritura.errorNegocio,
      transcurrido: reloj.elapsed,
      error: e,
    );
  }
}

/// `true` si el error es de transporte y no una respuesta del servidor.
bool esFalloDeRed(Object error) {
  if (error is NetTimeoutException) return true;
  if (error is TimeoutException) return true;

  final String texto = error.toString().toLowerCase();
  return texto.contains('socketexception') ||
      texto.contains('clientexception') ||
      texto.contains('timeoutexception') ||
      texto.contains('failed host lookup') ||
      texto.contains('connection refused') ||
      texto.contains('connection closed') ||
      texto.contains('connection reset') ||
      texto.contains('network is unreachable') ||
      texto.contains('handshake');
}
