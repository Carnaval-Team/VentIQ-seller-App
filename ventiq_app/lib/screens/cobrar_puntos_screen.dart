import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../services/puntos_local_service.dart';

/// Cobrar un producto con puntos: el vendedor escanea el QR del cliente.
///
/// Es online obligatorio. Sin red no se puede validar el saldo ni crear la venta
/// en la misma transacción, así que el servidor no cobra nada y aquí se avisa.
class CobrarPuntosScreen extends StatefulWidget {
  const CobrarPuntosScreen({super.key});

  static Future<void> abrir(BuildContext context) {
    return Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const CobrarPuntosScreen()),
    );
  }

  @override
  State<CobrarPuntosScreen> createState() => _CobrarPuntosScreenState();
}

class _CobrarPuntosScreenState extends State<CobrarPuntosScreen> {
  final MobileScannerController _controller = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
  );

  bool _procesando = false;
  ResultadoCanje? _resultado;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (_procesando || _resultado != null) return;

    final codigo = capture.barcodes
        .map((b) => b.rawValue)
        .whereType<String>()
        .firstWhere((v) => v.trim().isNotEmpty, orElse: () => '');
    if (codigo.isEmpty) return;

    setState(() => _procesando = true);
    await _controller.stop();

    final resultado = await PuntosLocalService.instance.confirmarCanje(codigo);
    if (!mounted) return;
    setState(() {
      _resultado = resultado;
      _procesando = false;
    });
  }

  void _otro() {
    setState(() => _resultado = null);
    _controller.start();
  }

  @override
  Widget build(BuildContext context) {
    final r = _resultado;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text('Cobrar con puntos'),
      ),
      body: SafeArea(
        top: false,
        child: r == null
          ? Stack(
              children: [
                MobileScanner(controller: _controller, onDetect: _onDetect),
                Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 250,
                        height: 250,
                        decoration: BoxDecoration(
                          border: Border.all(color: Colors.white, width: 3),
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                      const SizedBox(height: 20),
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 32),
                        child: Text(
                          'Escanea el código que te muestra el cliente desde '
                          'su app Inventtia',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.white, fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ),
                if (_procesando)
                  const ColoredBox(
                    color: Colors.black54,
                    child: Center(child: CircularProgressIndicator()),
                  ),
              ],
            )
          : Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      r.ok ? Icons.check_circle : Icons.error_outline,
                      size: 64,
                      color: r.ok ? Colors.green : Colors.red,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      r.mensaje,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white, fontSize: 16),
                    ),
                    if (r.ok && r.saldo != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        'Al cliente le quedan ${r.saldo} puntos',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                        ),
                      ),
                    ],
                    const SizedBox(height: 28),
                    FilledButton(
                      onPressed: _otro,
                      child: const Text('Cobrar otro'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text(
                        'Cerrar',
                        style: TextStyle(color: Colors.white70),
                      ),
                    ),
                  ],
                ),
              ),
            ),
      ),
    );
  }
}
