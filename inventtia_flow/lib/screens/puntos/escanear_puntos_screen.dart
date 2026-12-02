import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../config/app_theme.dart';
import '../../services/puntos_service.dart';
import 'canjear_puntos_screen.dart';

/// Pantalla para escanear el código de puntos que muestra el TPV al cerrar una
/// venta.
///
/// El código solo identifica la venta (`PTS1:<token>`). El servidor decide
/// cuántos puntos valen y a quién se los acredita; aquí no se calcula nada.
///
/// Devuelve `true` al cerrar si se acreditó algo, para que el Home recargue el
/// saldo sin tener que adivinar.
class EscanearPuntosScreen extends StatefulWidget {
  const EscanearPuntosScreen({super.key});

  static Future<bool> abrir(BuildContext context) async {
    final r = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const EscanearPuntosScreen()),
    );
    return r == true;
  }

  @override
  State<EscanearPuntosScreen> createState() => _EscanearPuntosScreenState();
}

class _EscanearPuntosScreenState extends State<EscanearPuntosScreen> {
  final MobileScannerController _controller = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
  );

  bool _procesando = false;
  ResultadoReclamo? _resultado;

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

    final resultado = await PuntosService.reclamar(codigo);
    if (!mounted) return;

    setState(() {
      _resultado = resultado;
      _procesando = false;
    });
  }

  void _reintentar() {
    setState(() => _resultado = null);
    _controller.start();
  }

  @override
  Widget build(BuildContext context) {
    final resultado = _resultado;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text('Escanear puntos'),
      ),
      body: resultado == null
          ? Stack(
              children: [
                MobileScanner(
                  controller: _controller,
                  onDetect: _onDetect,
                ),
                _marco(),
                if (_procesando)
                  const ColoredBox(
                    color: Colors.black54,
                    child: Center(child: CircularProgressIndicator()),
                  ),
              ],
            )
          : _resultadoPanel(resultado),
    );
  }

  Widget _marco() {
    return IgnorePointer(
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 260,
              height: 260,
              decoration: BoxDecoration(
                border: Border.all(color: Colors.white, width: 3),
                borderRadius: BorderRadius.circular(20),
              ),
            ),
            const SizedBox(height: 24),
            const Text(
              'Apunta al código que te muestra la tienda',
              style: TextStyle(color: Colors.white, fontSize: 14),
            ),
            const SizedBox(height: 8),
            const Text(
              'Lo verás al terminar tu compra',
              style: TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  Widget _resultadoPanel(ResultadoReclamo r) {
    final icono = r.acreditado
        ? Icons.check_circle
        : (r.pendiente ? Icons.schedule : Icons.error_outline);
    final color = r.acreditado
        ? AppTheme.primary
        : (r.pendiente ? const Color(0xFFB78103) : Colors.red);

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icono, size: 64, color: color),
            const SizedBox(height: 16),
            Text(
              r.mensaje,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 16),
            ),
            if (r.acreditado && r.saldo != null) ...[
              const SizedBox(height: 8),
              Text(
                'Saldo: ${r.saldo} ${r.saldo == 1 ? 'punto' : 'puntos'}',
                style: const TextStyle(color: Colors.white70, fontSize: 14),
              ),
            ],
            const SizedBox(height: 28),
            if (r.estado == 'error')
              OutlinedButton(
                onPressed: _reintentar,
                style: OutlinedButton.styleFrom(foregroundColor: Colors.white),
                child: const Text('Reintentar'),
              ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(r.acreditado),
              child: const Text('Cerrar'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Hoja con el saldo y los movimientos de la billetera global.
///
/// Se abre desde el banner del Home. El botón de escanear vive aquí para que el
/// cliente lo encuentre donde mira sus puntos.
class PuntosBilleteraSheet extends StatelessWidget {
  const PuntosBilleteraSheet({super.key, required this.billetera});

  final MiBilletera billetera;

  static Future<bool> mostrar(BuildContext context, MiBilletera b) async {
    final r = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => PuntosBilleteraSheet(billetera: b),
    );
    return r == true;
  }

  @override
  Widget build(BuildContext context) {
    final movs = billetera.movimientos;

    return SafeArea(
      child: Container(
        margin: const EdgeInsets.all(12),
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(Icons.loyalty, color: AppTheme.primary),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Mis puntos',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                ),
                IconButton(
                  tooltip: 'Cerrar',
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).pop(false),
                ),
              ],
            ),
            Text(
              billetera.etiquetaPuntos,
              style: TextStyle(
                fontSize: 34,
                fontWeight: FontWeight.w900,
                color: AppTheme.primary,
              ),
            ),
            Text(
              '${billetera.etiquetaValor} · 1 punto = '
              '${billetera.valorPuntoUsd.toStringAsFixed(2)} USD',
              style: const TextStyle(fontSize: 12, color: Colors.black54),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () async {
                  final acreditado = await EscanearPuntosScreen.abrir(context);
                  if (context.mounted && acreditado) {
                    Navigator.of(context).pop(true);
                  }
                },
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text('Escanear código de puntos'),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () async {
                  final cerrado = await CanjearPuntosScreen.abrir(
                    context,
                    saldo: billetera.saldo,
                  );
                  if (context.mounted && cerrado) {
                    Navigator.of(context).pop(true);
                  }
                },
                icon: const Icon(Icons.redeem),
                label: const Text('Pagar con puntos'),
              ),
            ),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Movimientos',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: Colors.grey.shade800,
                ),
              ),
            ),
            const SizedBox(height: 4),
            if (movs.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: Text(
                  'Todavía no tienes movimientos.',
                  style: TextStyle(color: Colors.black54, fontSize: 13),
                ),
              )
            else
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: movs.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final m = movs[i];
                    return ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        m.suma
                            ? Icons.add_circle_outline
                            : Icons.remove_circle_outline,
                        color: m.suma ? AppTheme.primary : Colors.black38,
                      ),
                      title: Text(
                        m.etiquetaOrigen,
                        style: const TextStyle(fontSize: 13),
                      ),
                      subtitle: Text(
                        m.vencido ? 'Caducados' : m.tipo,
                        style: const TextStyle(fontSize: 11),
                      ),
                      trailing: Text(
                        m.etiquetaPuntos,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: m.suma ? AppTheme.primary : Colors.black38,
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
