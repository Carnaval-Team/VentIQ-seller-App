import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../config/app_theme.dart';
import '../services/puntos_service.dart';

/// Escáner del código de puntos que muestra la tienda al cerrar una venta.
///
/// Reemplaza al `QrScannerDialog` de cierre de viaje, que valida un QR distinto
/// (firmado para el viaje) y no sirve aquí.
///
/// Devuelve el [ResultadoReclamo] si se llegó a consultar el servidor, o `null`
/// si el usuario cancela.
class PuntosScannerDialog extends StatefulWidget {
  const PuntosScannerDialog({super.key});

  static Future<ResultadoReclamo?> mostrar(BuildContext context) {
    return showDialog<ResultadoReclamo>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PuntosScannerDialog(),
    );
  }

  @override
  State<PuntosScannerDialog> createState() => _PuntosScannerDialogState();
}

class _PuntosScannerDialogState extends State<PuntosScannerDialog> {
  final MobileScannerController _controller = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
  );

  bool _procesando = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (_procesando) return;

    final codigo = capture.barcodes
        .map((b) => b.rawValue)
        .whereType<String>()
        .firstWhere((v) => v.trim().isNotEmpty, orElse: () => '');
    if (codigo.isEmpty) return;

    setState(() => _procesando = true);
    await _controller.stop();

    final resultado = await PuntosService.reclamar(codigo);
    if (!mounted) return;
    Navigator.of(context).pop(resultado);
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: SizedBox(
        height: 420,
        child: Stack(
          children: [
            MobileScanner(controller: _controller, onDetect: _onDetect),
            Positioned(
              top: 8,
              right: 8,
              child: IconButton(
                icon: const Icon(Icons.close, color: Colors.white),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ),
            if (_procesando)
              const ColoredBox(
                color: Colors.black54,
                child: Center(
                  child: CircularProgressIndicator(color: Colors.white),
                ),
              ),
            Align(
              alignment: Alignment.bottomCenter,
              child: Container(
                width: double.infinity,
                color: Colors.black.withValues(alpha: 0.55),
                padding: const EdgeInsets.all(16),
                child: const Text(
                  'Apunta al código de puntos que te muestra la tienda',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white, fontSize: 13),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Tarjeta compacta de puntos para la billetera.
///
/// Va SEPARADA de la tarjeta de saldo en CUP: son dos monedas distintas y
/// mezclarlas en un solo número sería mentir sobre cuánto dinero hay.
class PuntosCard extends StatelessWidget {
  const PuntosCard({
    super.key,
    required this.billetera,
    required this.onEscanear,
    this.isDark = false,
  });

  final MiBilletera billetera;
  final VoidCallback onEscanear;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    final fondo = isDark ? const Color(0xFF1E2530) : Colors.white;
    final texto = isDark ? Colors.white : Colors.black87;

    return Container(
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: fondo,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: AppTheme.primaryColor.withValues(alpha: 0.25),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.loyalty, color: AppTheme.primaryColor, size: 20),
              const SizedBox(width: 8),
              Text(
                'Puntos Inventtia',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                  color: texto,
                ),
              ),
              const Spacer(),
              Text(
                billetera.etiquetaValor,
                style: TextStyle(
                  fontSize: 12,
                  color: isDark ? Colors.white70 : Colors.black54,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            billetera.etiquetaPuntos,
            style: TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w900,
              color: AppTheme.primaryColor,
            ),
          ),
          Text(
            'Se ganan comprando y se usan en todas las apps Inventtia',
            style: TextStyle(
              fontSize: 11,
              color: isDark ? Colors.white54 : Colors.black45,
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: onEscanear,
              icon: const Icon(Icons.qr_code_scanner, size: 18),
              label: const Text('Escanear código de puntos'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.primaryColor,
                side: BorderSide(
                  color: AppTheme.primaryColor.withValues(alpha: 0.4),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
