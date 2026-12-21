import 'dart:io';
import 'dart:math';

/// Perfiles de red para el proxy de 2G.
///
/// Cada perfil define lo que el proxy simula: latencia de ida y vuelta (RTT con
/// jitter), ancho de banda de bajada y subida, y probabilidad de pérdida.
///
/// Los números de `gprs` y `edge` son los nominales del estándar (GPRS clase 10,
/// EDGE clase 12) **menos** margen: en Cuba la red real está por debajo del
/// nominal. `medido` es un hueco a rellenar con una captura real de un móvil;
/// hasta entonces se comporta como `edge` y así se documenta.
///
/// Este archivo vive en `tool/` y no en `lib/` a propósito: no forma parte de la
/// app y no debe compilarse en el APK.
class PerfilRed {
  const PerfilRed({
    required this.nombre,
    required this.rttMs,
    required this.jitterMs,
    required this.downKbps,
    required this.upKbps,
    required this.perdida,
    this.descripcion = '',
  });

  /// Nombre con el que se invoca desde la línea de comandos.
  final String nombre;

  /// RTT nominal. Es lo que cuesta un ida y vuelta completo.
  final int rttMs;

  /// Variación aleatoria del RTT (una parte por arriba y otra por abajo).
  final int jitterMs;

  /// Ancho de banda de bajada en kilobits por segundo.
  final int downKbps;

  /// Ancho de banda de subida en kilobits por segundo.
  final int upKbps;

  /// Probabilidad de "pérdida" por bloque, 0..1.
  ///
  /// No se descartan bytes — eso rompería TLS. Se modela como lo que se nota en
  /// la práctica: una parada equivalente a una retransmisión.
  final double perdida;

  final String descripcion;

  double get bytesPorSegundoBajada => downKbps * 1000 / 8;
  double get bytesPorSegundoSubida => upKbps * 1000 / 8;

  /// Media latencia de ida (una dirección).
  Duration latenciaIda(Random azar) {
    final int variacion =
        jitterMs == 0 ? 0 : azar.nextInt(jitterMs * 2 + 1) - jitterMs;
    return Duration(milliseconds: max(1, rttMs ~/ 2 + variacion));
  }

  /// Lo que se espera cuando un bloque se "pierde": el RTT de la retransmisión.
  Duration castigoPerdida(Random azar) =>
      Duration(milliseconds: rttMs + (jitterMs == 0 ? 0 : azar.nextInt(jitterMs)));

  @override
  String toString() =>
      '$nombre: RTT ${rttMs}ms ±${jitterMs}ms, ↓${downKbps}kbps, '
      '↑${upKbps}kbps, pérdida ${(perdida * 100).toStringAsFixed(0)}%';
}

const Map<String, PerfilRed> perfiles = <String, PerfilRed>{
  'gprs': PerfilRed(
    nombre: 'gprs',
    rttMs: 700,
    jitterMs: 250,
    downKbps: 40,
    upKbps: 20,
    perdida: 0.05,
    descripcion: 'GPRS clase 10 con margen: 5 KB/s de bajada. El perfil que '
        'manda para aceptar una mejora.',
  ),
  'edge': PerfilRed(
    nombre: 'edge',
    rttMs: 350,
    jitterMs: 120,
    downKbps: 160,
    upKbps: 60,
    perdida: 0.02,
    descripcion: 'EDGE clase 12 con margen: 20 KB/s de bajada. El caso típico.',
  ),
  'medido': PerfilRed(
    nombre: 'medido',
    // TODO(red-2g): sustituir por la captura real del móvil en Cuba.
    rttMs: 350,
    jitterMs: 120,
    downKbps: 160,
    upKbps: 60,
    perdida: 0.02,
    descripcion: 'HUECO: copia de edge hasta que exista una medición real. '
        'Rellenar con la captura de la fase 0.',
  ),
};

/// Perfil por nombre; si el nombre no existe, se usa `edge` y se avisa.
PerfilRed perfilPorNombre(String nombre) {
  final PerfilRed? encontrado = perfiles[nombre];
  if (encontrado != null) return encontrado;
  stderr.writeln(
    '⚠️  Perfil "$nombre" desconocido. Disponibles: '
    '${perfiles.keys.join(', ')}. Se usa edge.',
  );
  return perfiles['edge']!;
}
