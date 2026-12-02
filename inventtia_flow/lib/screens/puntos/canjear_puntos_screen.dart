import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../config/app_theme.dart';
import '../../services/puntos_service.dart';

/// Catálogo de canjes y código que el cliente enseña en la caja.
///
/// El QR solo lleva `CNJ1:<token>`: el servidor es quien valida el saldo, la
/// caducidad (2 minutos por defecto) y que quien lo escanea sea de la tienda.
/// Aquí no se reserva ni se descuenta nada.
class CanjearPuntosScreen extends StatefulWidget {
  const CanjearPuntosScreen({super.key, required this.saldo});

  final int saldo;

  static Future<bool> abrir(BuildContext context, {required int saldo}) async {
    final r = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => CanjearPuntosScreen(saldo: saldo)),
    );
    return r == true;
  }

  @override
  State<CanjearPuntosScreen> createState() => _CanjearPuntosScreenState();
}

class _CanjearPuntosScreenState extends State<CanjearPuntosScreen> {
  bool _cargando = true;
  bool _creando = false;
  String? _error;
  List<ProductoCanjeable> _catalogo = const [];
  IntencionCanje? _intencion;

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  Future<void> _cargar() async {
    final lista = await PuntosService.catalogo();
    if (!mounted) return;
    setState(() {
      _catalogo = lista;
      _cargando = false;
      _error = lista.isEmpty
          ? 'Todavía no hay productos canjeables en tu zona.'
          : null;
    });
  }

  Future<void> _elegir(ProductoCanjeable p) async {
    if (widget.saldo < p.puntosRequeridos) {
      setState(() => _error =
          'Necesitas ${p.puntosRequeridos} puntos y tienes ${widget.saldo}.');
      return;
    }

    setState(() {
      _creando = true;
      _error = null;
    });

    final intencion = await PuntosService.crearCanje(
      idProducto: p.idProducto,
      idPresentacion: p.idPresentacion,
    );

    if (!mounted) return;
    setState(() {
      _creando = false;
      _intencion = intencion;
      _error = intencion == null
          ? 'No se pudo generar el código. Revisa tu saldo e inténtalo de nuevo.'
          : null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final intencion = _intencion;

    return Scaffold(
      appBar: AppBar(
        title: Text(intencion == null ? 'Pagar con puntos' : 'Enseña este código'),
      ),
      body: _cargando
          ? const Center(child: CircularProgressIndicator())
          : intencion != null
              ? _qr(intencion)
              : _lista(),
    );
  }

  Widget _lista() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Icon(Icons.loyalty, color: AppTheme.primary),
              const SizedBox(width: 8),
              Text(
                'Tienes ${widget.saldo} ${widget.saldo == 1 ? 'punto' : 'puntos'}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              _error!,
              style: const TextStyle(color: Colors.red, fontSize: 13),
            ),
          ),
        if (_creando) const LinearProgressIndicator(),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: _catalogo.length,
            separatorBuilder: (_, __) => const Divider(height: 1),
            itemBuilder: (_, i) {
              final p = _catalogo[i];
              final alcanza = widget.saldo >= p.puntosRequeridos;
              return ListTile(
                title: Text(p.producto),
                subtitle: Text(
                  [p.tienda, p.sku].whereType<String>().join(' · '),
                  style: const TextStyle(fontSize: 12),
                ),
                trailing: Text(
                  '${p.puntosRequeridos} pts',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: alcanza ? AppTheme.primary : Colors.black38,
                  ),
                ),
                onTap: _creando ? null : () => _elegir(p),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _qr(IntencionCanje i) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              i.producto,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 4),
            Text(
              '${i.puntos} puntos',
              style: TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.w900,
                color: AppTheme.primary,
              ),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.black12),
              ),
              child: QrImageView(data: i.codigo, size: 240),
            ),
            const SizedBox(height: 12),
            const Text(
              'Muéstraselo al vendedor. El código caduca en 2 minutos y solo '
              'sirve una vez.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: Colors.black54),
            ),
            const SizedBox(height: 20),
            OutlinedButton(
              onPressed: () => setState(() => _intencion = null),
              child: const Text('Elegir otro producto'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Cerrar'),
            ),
          ],
        ),
      ),
    );
  }
}
