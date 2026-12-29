import 'dart:async';

import 'package:flutter/material.dart';

import '../services/cxc_solicitud_service.dart';
import '../theme/ventiq_home_theme.dart';

class CxcAutorizacionOffline {
  final String nombre;
  final String llaveHash;
  const CxcAutorizacionOffline({required this.nombre, required this.llaveHash});
}

Future<CxcAutorizacionOffline?> pedirAutorizacionCxcOffline(
  BuildContext context,
) async {
  if (!await CxcSolicitudService.tieneLlave()) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Este TPV no tiene llave maestra CxC sincronizada. No se puede crear la solicitud offline.',
          ),
        ),
      );
    }
    return null;
  }
  if (!context.mounted) return null;
  final nombre = TextEditingController();
  final llave = TextEditingController();
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      title: const Text('Autorizar CxC offline'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Un administrador debe escribir su nombre y la llave maestra de este TPV.',
          ),
          const SizedBox(height: 12),
          TextField(
            controller: nombre,
            decoration: const InputDecoration(
              labelText: 'Nombre de quien autoriza',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: llave,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'Llave maestra CxC',
              border: OutlineInputBorder(),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancelar'),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Autorizar'),
        ),
      ],
    ),
  );
  if (ok != true) return null;
  final nombreTxt = nombre.text.trim();
  if (nombreTxt.isEmpty) return null;
  if (!await CxcSolicitudService.llaveCoincide(llave.text)) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('La llave maestra CxC no coincide.')),
      );
    }
    return null;
  }
  return CxcAutorizacionOffline(
    nombre: nombreTxt,
    llaveHash: CxcSolicitudService.hashLlave(llave.text),
  );
}

class CxcSolicitudEsperaScreen extends StatefulWidget {
  final int idOperacion;
  const CxcSolicitudEsperaScreen({super.key, required this.idOperacion});

  @override
  State<CxcSolicitudEsperaScreen> createState() =>
      _CxcSolicitudEsperaScreenState();
}

class _CxcSolicitudEsperaScreenState extends State<CxcSolicitudEsperaScreen> {
  Timer? _timer;
  Map<String, dynamic>? _solicitud;
  String? _error;

  @override
  void initState() {
    super.initState();
    _consultar();
    _timer = Timer.periodic(const Duration(seconds: 4), (_) => _consultar());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _consultar() async {
    try {
      final row = await CxcSolicitudService.porOperacion(widget.idOperacion);
      if (!mounted) return;
      setState(() {
        _solicitud = row;
        _error = null;
      });
      final estado = row?['estado']?.toString();
      if (estado == 'aprobada' || estado == 'denegada') {
        _timer?.cancel();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final estado = _solicitud?['estado']?.toString() ?? 'pendiente';
    final autorizo = _solicitud?['autorizado_por_nombre']?.toString();
    final motivo = _solicitud?['motivo_denegacion']?.toString();
    return Scaffold(
      appBar: AppBar(title: const Text('Solicitud de CxC')),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              estado == 'aprobada'
                  ? 'Solicitud aprobada'
                  : estado == 'denegada'
                      ? 'Solicitud denegada'
                      : 'Esperando aprobación de administración',
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 12),
            Text('Orden #${widget.idOperacion}'),
            if (autorizo != null && autorizo.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('Autorizó: $autorizo'),
            ],
            if (motivo != null && motivo.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('Motivo: $motivo'),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: TextStyle(color: VentiqHomeTheme.danger)),
            ],
            const Spacer(),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () => Navigator.pop(context, estado),
                child: Text(
                  estado == 'pendiente' ? 'Seguir esperando después' : 'Continuar',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
