import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// Cliente HTTP de móvil/escritorio, con dos ajustes pensados para redes lentas:
///
/// * `connectionTimeout`: sin él, un TCP que no arranca tarda lo que tarde el
///   sistema operativo (más de 100 s en Android). Aquí se corta a 20 s, que es
///   mucho para 2G pero acota el peor caso.
/// * `idleTimeout` 45 s: por defecto Dart cierra sockets ociosos a los 15 s.
///   En 2G cada reconexión cuesta un handshake TCP+TLS (≈ 2 RTT y varios KB),
///   así que mantener la conexión viva entre pantallas es ahorro directo.
///
/// El proxy es opcional y solo se usa cuando se compila con
/// `--dart-define=NET_PROXY=http://host:port` para medir con el proxy de 2G.
http.Client crearClientePlataforma({String? proxy}) {
  final HttpClient interno = HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..idleTimeout = const Duration(seconds: 45);

  final String? destino = normalizarProxy(proxy);
  if (destino != null) {
    interno.findProxy = (Uri _) => 'PROXY $destino';
  }

  return IOClient(interno);
}

/// De `http://10.0.2.2:8888` (o `10.0.2.2:8888`) devuelve `10.0.2.2:8888`.
String? normalizarProxy(String? valor) {
  if (valor == null) return null;
  final String limpio = valor.trim();
  if (limpio.isEmpty) return null;

  final Uri? uri = Uri.tryParse(
    limpio.contains('://') ? limpio : 'http://$limpio',
  );
  if (uri == null || uri.host.isEmpty) return null;

  final int puerto = uri.hasPort ? uri.port : 8888;
  return '${uri.host}:$puerto';
}
