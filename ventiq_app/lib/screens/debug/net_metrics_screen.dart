import 'dart:async';

import 'package:flutter/material.dart';

import '../../config/net_policy.dart';
import '../../services/net_telemetry.dart';

/// Pantalla de depuración con lo que la app está gastando en la red.
///
/// Solo existe en `kDebugMode`: no se monta en el APK de producción. Sirve para
/// leer en el móvil, sin cables, cuántos bytes y cuánto tarda cada ruta — que es
/// exactamente lo que hay que apuntar en la línea base de la fase 0.
class NetMetricsScreen extends StatefulWidget {
  const NetMetricsScreen({super.key});

  @override
  State<NetMetricsScreen> createState() => _NetMetricsScreenState();
}

class _NetMetricsScreenState extends State<NetMetricsScreen> {
  Timer? _refresco;

  @override
  void initState() {
    super.initState();
    _refresco = Timer.periodic(const Duration(seconds: 2), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _refresco?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final NetTelemetry telemetria = NetTelemetry.instance;
    final List<RegistroRed> registros =
        telemetria.registros.reversed.take(80).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Red · métricas'),
        actions: <Widget>[
          IconButton(
            tooltip: 'Volcar JSONL',
            icon: const Icon(Icons.download_outlined),
            onPressed: _volcar,
          ),
          IconButton(
            tooltip: 'Limpiar',
            icon: const Icon(Icons.delete_outline),
            onPressed: () {
              telemetria.limpiar();
              setState(() {});
            },
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _cabecera(telemetria),
          const Divider(height: 1),
          Expanded(
            child:
                registros.isEmpty
                    ? const Center(
                      child: Text('Todavía no hay peticiones registradas.'),
                    )
                    : ListView.separated(
                      itemCount: registros.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder:
                          (BuildContext context, int i) =>
                              _fila(registros[i]),
                    ),
          ),
        ],
      ),
    );
  }

  Widget _cabecera(NetTelemetry telemetria) {
    final NetPolicy politica = NetPolicy.instance;
    final int bytes = telemetria.bytesInTotales;

    return Padding(
      padding: const EdgeInsets.all(12),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: <Widget>[
          _dato('Enlace', politica.claseActual.etiqueta),
          _dato('RTT', '${politica.rttEstimado.inMilliseconds} ms'),
          _dato(
            'Caudal',
            '${(politica.caudalEstimado / 1024).toStringAsFixed(1)} KB/s',
          ),
          _dato('Muestras', '${politica.muestras}'),
          _dato('Bajado', _peso(bytes)),
          _dato('Subido', _peso(telemetria.bytesOutTotales)),
          _dato('Errores', '${telemetria.errores}'),
          _dato('Peticiones', '${telemetria.totalRegistros}'),
        ],
      ),
    );
  }

  Widget _dato(String etiqueta, String valor) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFFF1F5F9),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            etiqueta,
            style: const TextStyle(fontSize: 10, color: Color(0xFF64748B)),
          ),
          Text(
            valor,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }

  Widget _fila(RegistroRed r) {
    final Color color =
        r.esError ? const Color(0xFFB91C1C) : const Color(0xFF0F172A);

    return ListTile(
      dense: true,
      title: Text(
        '${r.metodo} ${r.ruta}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 12.5, color: color),
      ),
      subtitle: Text(
        '${r.status ?? r.error ?? '—'} · ttfb ${r.ttfbMs} ms · '
        'total ${r.totalMs} ms · ${_peso(r.bytesIn)} · ${r.clase.etiqueta}'
        '${r.intento > 1 ? ' · intento ${r.intento}' : ''}'
        '${r.contentEncoding != null ? ' · ${r.contentEncoding}' : ''}',
        style: const TextStyle(fontSize: 11),
      ),
    );
  }

  Future<void> _volcar() async {
    final ResultadoVolcado resultado = await NetTelemetry.instance.volcarJsonl();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 6),
        content: Text(_mensajeVolcado(resultado)),
      ),
    );
  }

  static String _mensajeVolcado(ResultadoVolcado r) {
    if (r.cancelado) return 'No se guardó: cerraste el selector de destino.';
    if (r.ok) return 'Telemetría guardada en ${r.destino}';
    return 'No se pudo volcar la telemetría: ${r.error}';
  }

  static String _peso(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
}
