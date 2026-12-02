import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../services/puntos_local_service.dart';

/// Panel que aparece al cerrar una venta que otorga puntos.
///
/// Enseña el código que el cliente escanea desde cualquier app Inventtia. El QR
/// solo lleva `PTS1:<token>`: **no lleva puntos**. El servidor recalcula lo que
/// vale la venta cuando el cliente lo escanea, así que un TPV manipulado no
/// puede acuñar puntos sin inflar una venta real.
class PuntosReclamoSheet extends StatelessWidget {
  const PuntosReclamoSheet({super.key, required this.token, this.cliente});

  final TokenPuntos token;
  final String? cliente;

  static Future<void> mostrar(
    BuildContext context, {
    required TokenPuntos token,
    String? cliente,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => PuntosReclamoSheet(token: token, cliente: cliente),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tema = Theme.of(context);
    final esGrande = token.puntos == 1;

    return SafeArea(
      child: Container(
        margin: const EdgeInsets.all(12),
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(Icons.loyalty, color: tema.colorScheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Puntos para el cliente',
                      style: tema.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Cerrar',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              if (cliente != null && cliente!.trim().isNotEmpty)
                Text(
                  cliente!.trim(),
                  style: tema.textTheme.bodySmall?.copyWith(color: Colors.black54),
                ),
              const SizedBox(height: 12),

              Text(
                '${token.puntos} ${esGrande ? 'punto' : 'puntos'}',
                style: tema.textTheme.displaySmall?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: tema.colorScheme.primary,
                ),
              ),
              Text(
                'ganados en esta venta',
                style: tema.textTheme.bodyMedium?.copyWith(color: Colors.black54),
              ),
              const SizedBox(height: 16),

              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.black12),
                ),
                child: QrImageView(
                  data: token.codigo,
                  version: QrVersions.auto,
                  size: 220,
                  gapless: true,
                ),
              ),
              const SizedBox(height: 12),

              Text(
                'Pídele al cliente que escanee este código desde su app '
                'Inventtia (Flow, Muevete o la que use) para acreditarle los '
                'puntos.',
                textAlign: TextAlign.center,
                style: tema.textTheme.bodySmall?.copyWith(color: Colors.black54),
              ),
              const SizedBox(height: 12),

              _estado(context),
            ],
          ),
        ),
      ),
    );
  }

  Widget _estado(BuildContext context) {
    final confirmado = token.confirmado;
    final color = confirmado ? Colors.green.shade700 : Colors.orange.shade800;
    final fondo = confirmado ? Colors.green.shade50 : Colors.orange.shade50;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: fondo,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Icon(
            confirmado ? Icons.check_circle_outline : Icons.cloud_off_outlined,
            size: 18,
            color: color,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              confirmado
                  ? 'Venta registrada: los puntos se acreditan al escanear.'
                  : 'Venta sin conexión: el cliente puede escanear ya y sus '
                      'puntos se acreditan cuando la venta sincronice.',
              style: TextStyle(fontSize: 12, color: color),
            ),
          ),
        ],
      ),
    );
  }
}
