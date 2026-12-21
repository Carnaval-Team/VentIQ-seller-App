import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'profiles.dart';

/// Proxy de red para medir la app bajo condiciones de 2G.
///
/// Es un proxy **de túnel**: responde `CONNECT` y reenvía bytes, sin descifrar
/// TLS. Por eso no hace falta instalar ninguna CA en el móvil ni en el
/// emulador. La contrapartida es que mide bytes y tiempos **por conexión**, no
/// por petición: la medida por petición la da la telemetría dentro de la app
/// (`lib/services/net_telemetry.dart`).
///
/// Uso:
///   dart run tool/red_2g/latency_proxy.dart --profile=gprs --port=8888
///   dart run tool/red_2g/latency_proxy.dart --profile=edge --port=8888 --log=docs/planes/red-2g/capturas/edge.jsonl
///   dart run tool/red_2g/latency_proxy.dart --selftest
///
/// La app apunta a él con `--dart-define=NET_PROXY=http://10.0.2.2:8888`
/// (emulador Android) o la IP del PC en la red local para un móvil.
Future<void> main(List<String> argumentos) async {
  final _Opciones opciones = _Opciones.parse(argumentos);

  if (opciones.selftest) {
    exitCode = await _autoprueba(opciones);
    return;
  }

  final PerfilRed perfil = opciones.perfil;
  final Random azar = Random(opciones.semilla);
  final File? log = opciones.log;

  final ServerSocket servidor;
  try {
    // Backlog explícito: la app abre decenas de conexiones por minuto y cada
    // una vive segundos con el perfil de 2G. Con el backlog por defecto, el
    // kernel rechaza SYNs y el cliente ve "connection refused" — un artefacto
    // del proxy, no una propiedad de la red.
    servidor = await ServerSocket.bind(
      opciones.host,
      opciones.puerto,
      backlog: 128,
    );
  } on SocketException catch (e) {
    stderr.writeln('❌ No se pudo abrir el puerto ${opciones.puerto}: ${e.message}');
    exitCode = 1;
    return;
  }

  stdout.writeln('🌐 Proxy 2G escuchando en ${opciones.host.address}:${servidor.port}');
  stdout.writeln('   ${perfil.descripcion}');
  stdout.writeln('   ${perfil.toString()}');
  if (log != null) {
    log.parent.createSync(recursive: true);
    stdout.writeln('   Log: ${log.path}');
  }
  stdout.writeln('   Ctrl+C para terminar.');
  if (opciones.host == InternetAddress.anyIPv4 || opciones.host.isLoopback) {
    await _imprimirDirecciones(servidor.port);
  }

  _escuchar(servidor, perfil, azar, log, opciones.verbose);
}

/// Enseña las URLs que puede usar un móvil para llegar a este proxy.
///
/// Evita la clase de error más común de la fase 0: `NET_PROXY` apuntando a una
/// IP que no es la del PC.
Future<void> _imprimirDirecciones(int puerto) async {
  try {
    final List<NetworkInterface> redes = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    if (redes.isEmpty) {
      stdout.writeln('   ⚠️  Sin interfaces de red: solo se puede usar loopback.');
      return;
    }
    for (final NetworkInterface red in redes) {
      for (final InternetAddress dir in red.addresses) {
        stdout.writeln(
          '   App: --dart-define=NET_PROXY=http://${dir.address}:$puerto'
          '  (${red.name})',
        );
      }
    }
    stdout.writeln(
      '   Móvil por USB (lo más fiable): adb reverse tcp:$puerto tcp:$puerto '
      'y usa NET_PROXY=http://127.0.0.1:$puerto.',
    );
    stdout.writeln(
      '   Móvil por Wi-Fi: si la IP de arriba no responde desde el móvil, '
      'mira el firewall y los clientes VPN activos (bloquean la interfaz).',
    );
  } catch (e) {
    stderr.writeln('⚠️  No se pudieron listar las interfaces: $e');
  }
}

/// Acepta conexiones para siempre.
void _escuchar(
  ServerSocket servidor,
  PerfilRed perfil,
  Random azar,
  File? log,
  bool verbose,
) {
  servidor.listen(
    (Socket cliente) {
      unawaited(_atender(cliente, perfil, azar, log, verbose));
    },
    onError: (Object e) => stderr.writeln('⚠️  Error aceptando conexión: $e'),
  );
}

/// Atiende una conexión CONNECT completa.
Future<void> _atender(
  Socket cliente,
  PerfilRed perfil,
  Random azar,
  File? log,
  bool verbose,
) async {
  final Stopwatch cronometro = Stopwatch()..start();
  final _Contador contador = _Contador();
  final _LectorColgado lectorCliente =
      _LectorColgado(StreamIterator<List<int>>(cliente));
  Socket? aguasArriba;
  _Destino destino = const _Destino('?', 0);
  int conexionMs = -1;
  String cierre = 'fin';

  try {
    if (verbose) {
      stdout.writeln('· conexión desde ${cliente.remoteAddress.address}');
    }
    final _Cabecera cabecera = await _leerCabecera(
      lectorCliente,
    ).timeout(const Duration(seconds: 30));
    final List<String> primera =
        cabecera.lineas.isEmpty ? <String>[] : cabecera.lineas.first.split(' ');

    if (primera.length < 3 || primera[0].toUpperCase() != 'CONNECT') {
      cliente.write('HTTP/1.1 405 Method Not Allowed\r\n\r\n');
      await cliente.flush();
      cierre = 'no-connect';
      return;
    }

    destino = _parsearDestino(primera[1]);
    if (verbose) {
      stdout.writeln('   CONNECT ${destino.host}:${destino.puerto}');
    }

    // El retardo de establecimiento: lo que tarda en abrirse el TCP hacia
    // afuera. Se cobra aquí y no por bloque para que el TTFB lo pague una vez.
    await Future<void>.delayed(perfil.latenciaIda(azar));
    try {
      aguasArriba = await Socket.connect(
        destino.host,
        destino.puerto,
        timeout: const Duration(seconds: 8),
      );
    } catch (e) {
      // Sin esto, un egress bloqueado se ve como "el proxy se colgó".
      cliente.write('HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n');
      await cliente.flush();
      cierre = 'sin-salida:${e.runtimeType}';
      if (verbose) {
        stdout.writeln('   ❌ no se pudo abrir ${destino.host}:${destino.puerto}: $e');
      }
      return;
    }
    aguasArriba.setOption(SocketOption.tcpNoDelay, true);
    conexionMs = cronometro.elapsedMilliseconds;

    cliente.write('HTTP/1.1 200 Connection Established\r\n\r\n');
    await cliente.flush();
    if (verbose) {
      stdout.writeln('→ CONNECT ${destino.host}:${destino.puerto} ($conexionMs ms)');
    }

    final Future<void> subida = _bombear(
      lectorCliente,
      aguasArriba,
      perfil,
      azar,
      esSubida: true,
      contador: contador,
    );
    final Future<void> bajada = _bombear(
      _LectorColgado(StreamIterator<List<int>>(aguasArriba)),
      cliente,
      perfil,
      azar,
      esSubida: false,
      contador: contador,
    );

    // Cuando un lado termina, el otro ya no tiene a quién hablarle.
    await Future.any<void>(<Future<void>>[subida, bajada]);
    cierre = 'fin';
  } on TimeoutException {
    cierre = 'timeout';
  } on FormatException catch (e) {
    cierre = 'formato:${e.message}';
  } on SocketException catch (e) {
    cierre = 'socket:${e.message}';
  } catch (e) {
    cierre = 'error:$e';
  } finally {
    cronometro.stop();
    aguasArriba?.destroy();
    cliente.destroy();

    final Map<String, Object?> linea = <String, Object?>{
      'ts': DateTime.now().toUtc().toIso8601String(),
      'perfil': perfil.nombre,
      'host': destino.host,
      'port': destino.puerto,
      'bytes_up': contador.subida,
      'bytes_down': contador.bajada,
      'connect_ms': conexionMs,
      'close_ms': cronometro.elapsedMilliseconds,
      'closed_by': cierre,
    };

    if (log != null) {
      try {
        log.writeAsStringSync(
          '${jsonEncode(linea)}\n',
          mode: FileMode.append,
          flush: true,
        );
      } catch (e) {
        stderr.writeln('⚠️  No se pudo escribir el log: $e');
      }
    }
    if (verbose) {
      stdout.writeln(
        '← ${destino.host}:${destino.puerto} ↑${contador.subida}B '
        '↓${contador.bajada}B en ${cronometro.elapsedMilliseconds} ms ($cierre)',
      );
    }
  }
}

/// Reenvía bloques en una dirección aplicando latencia, pérdida y ancho de banda.
Future<void> _bombear(
  _LectorColgado origen,
  Socket destino,
  PerfilRed perfil,
  Random azar, {
  required bool esSubida,
  required _Contador contador,
}) async {
  final double tasa =
      esSubida ? perfil.bytesPorSegundoSubida : perfil.bytesPorSegundoBajada;
  // Capacidad del cubo: un segundo de tráfico (la ráfaga que permite TCP).
  final double capacidad = max(tasa, 4096);
  double fichas = capacidad;
  DateTime ultimo = DateTime.now();
  DateTime? ultimoEnvio;

  while (true) {
    final List<int>? bloque = await origen.siguiente();
    if (bloque == null) return;
    if (bloque.isEmpty) continue;

    // Latencia interactiva: si la dirección llevaba callada, el siguiente
    // bloque paga media ida. Es lo que se nota al pedir algo (un RPC, un
    // handshake); el tráfico seguido no la vuelve a pagar.
    if (ultimoEnvio == null ||
        DateTime.now().difference(ultimoEnvio) >
            const Duration(milliseconds: 40)) {
      await Future<void>.delayed(perfil.latenciaIda(azar));
    }
    ultimoEnvio = DateTime.now();

    // Pérdida: se modela como la parada de una retransmisión, no como un byte
    // descartado. Descartar bytes rompería TLS y mediría una red inexistente.
    if (perfil.perdida > 0 && azar.nextDouble() < perfil.perdida) {
      await Future<void>.delayed(perfil.castigoPerdida(azar));
    }

    for (int i = 0; i < bloque.length; i += 4096) {
      final int fin = min(i + 4096, bloque.length);
      final List<int> trozo = bloque.sublist(i, fin);

      while (true) {
        final DateTime ahora = DateTime.now();
        fichas = min(
          capacidad,
          fichas + ahora.difference(ultimo).inMicroseconds / 1e6 * tasa,
        );
        ultimo = ahora;
        if (fichas >= trozo.length) {
          fichas -= trozo.length;
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }

      try {
        destino.add(trozo);
        await destino.flush();
      } on SocketException {
        return;
      } on StateError {
        return;
      }
      contador.sumar(esSubida: esSubida, bytes: trozo.length);
    }
  }
}

/// Lee hasta el final de la cabecera y devuelve lo que sobre para el túnel.
Future<_Cabecera> _leerCabecera(
  _LectorColgado lector, {
  int maximo = 16384,
}) async {
  final List<int> acumulado = <int>[];
  while (true) {
    final List<int>? bloque = await lector.siguiente();
    if (bloque == null) {
      throw const FormatException('La conexión se cerró antes de la cabecera');
    }
    acumulado.addAll(bloque);

    final int fin = _indiceFinCabecera(acumulado);
    if (fin >= 0) {
      final List<int> resto = acumulado.sublist(fin);
      if (resto.isNotEmpty) lector.dejar(resto);
      return _Cabecera(latin1.decode(acumulado.sublist(0, fin)));
    }
    if (acumulado.length > maximo) {
      throw const FormatException('Cabecera demasiado grande');
    }
  }
}

/// Índice justo después de `\r\n\r\n`, o -1 si la cabecera no ha terminado.
int _indiceFinCabecera(List<int> bytes) {
  for (int i = 0; i + 3 < bytes.length; i++) {
    if (bytes[i] == 13 &&
        bytes[i + 1] == 10 &&
        bytes[i + 2] == 13 &&
        bytes[i + 3] == 10) {
      return i + 4;
    }
  }
  return -1;
}

/// Autoridad de un CONNECT: `host:puerto`, con IPv6 entre corchetes.
_Destino _parsearDestino(String valor) {
  if (valor.startsWith('[')) {
    final int cierre = valor.indexOf(']');
    if (cierre < 0) return const _Destino('?', 0);
    final String host = valor.substring(1, cierre);
    final int dosPuntos = valor.indexOf(':', cierre);
    final int puerto =
        dosPuntos < 0 ? 443 : int.tryParse(valor.substring(dosPuntos + 1)) ?? 443;
    return _Destino(host, puerto);
  }

  final int dosPuntos = valor.lastIndexOf(':');
  if (dosPuntos <= 0) return _Destino(valor, 443);

  final String host = valor.substring(0, dosPuntos);
  final int puerto = int.tryParse(valor.substring(dosPuntos + 1)) ?? 443;
  return _Destino(host, puerto);
}

/// Lee de un socket sin perder los bytes que sobran de una lectura anterior.
class _LectorColgado {
  _LectorColgado(this._iterador);

  final StreamIterator<List<int>> _iterador;
  List<int>? _pendiente;

  /// Deja bytes para la próxima llamada (los que venían detrás de la cabecera).
  void dejar(List<int> bytes) {
    _pendiente = bytes;
  }

  Future<List<int>?> siguiente() async {
    final List<int>? pendiente = _pendiente;
    if (pendiente != null) {
      _pendiente = null;
      return pendiente;
    }
    if (await _iterador.moveNext()) {
      return List<int>.from(_iterador.current);
    }
    return null;
  }
}

class _Cabecera {
  _Cabecera(this.texto) : lineas = texto.split('\r\n');

  final String texto;
  final List<String> lineas;
}

class _Destino {
  const _Destino(this.host, this.puerto);

  final String host;
  final int puerto;
}

class _Contador {
  int subida = 0;
  int bajada = 0;

  void sumar({required bool esSubida, required int bytes}) {
    if (esSubida) {
      subida += bytes;
    } else {
      bajada += bytes;
    }
  }
}

class _Opciones {
  _Opciones({
    required this.perfil,
    required this.host,
    required this.puerto,
    required this.log,
    required this.verbose,
    required this.selftest,
    required this.semilla,
  });

  final PerfilRed perfil;
  final InternetAddress host;
  final int puerto;
  final File? log;
  final bool verbose;
  final bool selftest;
  final int semilla;

  static _Opciones parse(List<String> argumentos) {
    String perfil = 'edge';
    String host = '0.0.0.0';
    int puerto = 8888;
    String? rutaLog;
    bool verbose = true;
    bool selftest = false;
    int semilla = 20261217;

    for (final String arg in argumentos) {
      if (arg == '--selftest') {
        selftest = true;
        continue;
      }
      if (arg == '--quiet') {
        verbose = false;
        continue;
      }
      if (!arg.startsWith('--')) continue;

      final int igual = arg.indexOf('=');
      if (igual < 0) continue;
      final String clave = arg.substring(2, igual);
      final String valor = arg.substring(igual + 1);

      switch (clave) {
        case 'profile':
          perfil = valor;
        case 'port':
          puerto = int.tryParse(valor) ?? puerto;
        case 'host':
          host = valor;
        case 'log':
          rutaLog = valor;
        case 'seed':
          semilla = int.tryParse(valor) ?? semilla;
      }
    }

    return _Opciones(
      perfil: perfilPorNombre(perfil),
      host: host == '0.0.0.0'
          ? InternetAddress.anyIPv4
          : (InternetAddress.tryParse(host) ?? InternetAddress.anyIPv4),
      puerto: puerto,
      log: rutaLog == null ? null : File(rutaLog),
      verbose: verbose,
      selftest: selftest,
      semilla: semilla,
    );
  }
}

/// Comprueba que el proxy tuneliza, cuenta y estrangula **en las dos
/// direcciones**, sin salir a internet.
///
/// Fase A (subida): 8 KB de eco; con el perfil `gprs` (2,5 KB/s de subida) no
/// puede tardar menos de ~1,5 s.
///
/// Fase B (bajada): se piden 8 B y un servidor "amplificador" responde 20 KB;
/// con 5 KB/s de bajada no puede tardar menos de ~2 s. Sin esta fase, un
/// throttle roto solo en la bajada pasaría desapercibido y todos los números de
/// la línea base serían falsos.
Future<int> _autoprueba(_Opciones opciones) async {
  final PerfilRed perfil = opciones.perfil;
  stdout.writeln('🧪 Autoprueba del proxy (perfil ${perfil.nombre}, sin red)...');

  final ServerSocket eco = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final List<Socket> ecos = <Socket>[];
  eco.listen((Socket s) {
    ecos.add(s);
    s.listen((List<int> d) => s.add(d), onDone: s.destroy, onError: (_) => s.destroy());
  });

  // Amplificador: la primera vez que recibe algo, devuelve 20 KB.
  final ServerSocket ampli = await ServerSocket.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  ampli.listen((Socket s) {
    ecos.add(s);
    bool enviado = false;
    s.listen((List<int> d) {
      if (enviado) return;
      enviado = true;
      s.add(List<int>.filled(20000, 65));
    }, onDone: s.destroy, onError: (_) => s.destroy());
  });

  final File log = File(
    '${Directory.systemTemp.path}${Platform.pathSeparator}proxy_2g_selftest.jsonl',
  );
  if (log.existsSync()) log.deleteSync();

  final ServerSocket servidor = await ServerSocket.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  final Random azar = Random(7);
  _escuchar(servidor, perfil, azar, log, false);

  Socket? cliente;
  Socket? cliente2;
  final List<int> recibido = <int>[];
  final List<int> recibido2 = <int>[];
  bool tunnelOk = false;
  int carga = 0;

  try {
    cliente = await Socket.connect(InternetAddress.loopbackIPv4, servidor.port);
    cliente.write(
      'CONNECT 127.0.0.1:${eco.port} HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n',
    );
    await cliente.flush();

    final _LectorColgado lector =
        _LectorColgado(StreamIterator<List<int>>(cliente));
    final _Cabecera respuesta = await _leerCabecera(
      lector,
    ).timeout(const Duration(seconds: 10));
    tunnelOk = respuesta.lineas.first.contains('200');

    carga = 40000;
    final List<int> datos = List<int>.generate(carga, (int i) => i % 251);

    final Stopwatch cronometro = Stopwatch()..start();
    cliente.add(datos);
    await cliente.flush();

    while (recibido.length < carga) {
      final List<int>? bloque = await lector
          .siguiente()
          .timeout(const Duration(seconds: 30));
      if (bloque == null) break;
      recibido.addAll(bloque);
    }
    cronometro.stop();

    bool bytesIguales = recibido.length == carga;
    if (bytesIguales) {
      for (int i = 0; i < carga; i++) {
        if (recibido[i] != i % 251) {
          bytesIguales = false;
          break;
        }
      }
    }

    // 8 KB a 2,5 KB/s de subida (gprs) menos la ráfaga inicial de 1 s: ~2,2 s.
    final bool estrangulaSubida = cronometro.elapsedMilliseconds >= 1500;

    // ---- Fase B: la bajada también se estrangula ----
    cliente2 = await Socket.connect(InternetAddress.loopbackIPv4, servidor.port);
    cliente2.write(
      'CONNECT 127.0.0.1:${ampli.port} HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n',
    );
    await cliente2.flush();

    final _LectorColgado lector2 =
        _LectorColgado(StreamIterator<List<int>>(cliente2));
    await _leerCabecera(lector2).timeout(const Duration(seconds: 10));

    final Stopwatch cronometro2 = Stopwatch()..start();
    cliente2.add(const <int>[10, 13]);
    await cliente2.flush();
    while (recibido2.length < 20000) {
      final List<int>? bloque = await lector2
          .siguiente()
          .timeout(const Duration(seconds: 30));
      if (bloque == null) break;
      recibido2.addAll(bloque);
    }
    cronometro2.stop();

    // 20 KB a 5 KB/s menos la ráfaga de 1 s: ~3 s. Se exige ≥ 2 s.
    final bool estrangulaBajada = cronometro2.elapsedMilliseconds >= 2000;
    final bool bajadaCompleta = recibido2.length >= 20000;

    // El proxy escribe la línea del log al cerrar la conexión, así que hay que
    // cerrarla antes de leer el archivo.
    cliente.destroy();
    cliente = null;
    cliente2.destroy();
    cliente2 = null;
    for (int i = 0; i < 30 && !log.existsSync(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }

    List<String> lineas = <String>[];
    if (log.existsSync()) {
      lineas = log
          .readAsLinesSync()
          .where((String l) => l.trim().isNotEmpty)
          .toList();
    }
    final List<Map<String, dynamic>> filas = lineas
        .map((String l) => jsonDecode(l) as Map<String, dynamic>)
        .toList();
    final bool logOk =
        filas.length >= 2 &&
        filas.any(
          (Map<String, dynamic> f) =>
              f['host'] == '127.0.0.1' &&
              (f['bytes_up'] as int) >= carga &&
              (f['bytes_down'] as int) >= carga,
        ) &&
        filas.any(
          (Map<String, dynamic> f) => (f['bytes_down'] as int) >= 20000,
        );

    final List<String> fallos = <String>[
      if (!tunnelOk) 'CONNECT no respondió 200',
      if (!bytesIguales) 'el eco llegó corrupto (${recibido.length}/$carga B)',
      if (!estrangulaSubida)
        'no estranguló la subida (${cronometro.elapsedMilliseconds} ms)',
      if (!bajadaCompleta) 'la bajada llegó incompleta (${recibido2.length} B)',
      if (!estrangulaBajada)
        'no estranguló la bajada (${cronometro2.elapsedMilliseconds} ms)',
      if (!logOk) 'el log no registró las conexiones esperadas',
    ];

    if (log.existsSync()) log.deleteSync();

    if (fallos.isEmpty) {
      stdout.writeln(
        '✅ PASS — eco $carga B en ${cronometro.elapsedMilliseconds} ms, '
        'bajada 20 KB en ${cronometro2.elapsedMilliseconds} ms, log correcto.',
      );
      return 0;
    }
    stdout.writeln('❌ FAIL — ${fallos.join('; ')}');
    return 1;
  } finally {
    cliente?.destroy();
    cliente2?.destroy();
    await servidor.close();
    for (final Socket s in ecos) {
      s.destroy();
    }
    await eco.close();
    await ampli.close();
  }
}
