import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../config/app_colors.dart';
import '../models/estudio_inversion.dart';
import '../screens/estudio_inversion_producto_dialog.dart';
import '../services/estudio_inversion_service.dart';
import '../services/permissions_service.dart';

/// Línea de recuperación en el detalle de stock.
///
/// Solo el dueño la ve. El extremo derecho es el valor del producto a precio
/// de venta. La marca es el saldo de la inversión. El relleno es lo recaudado:
/// naranja si todavía no llega al costo y azul cuando lo alcanza.
class LineaRecuperacionInversion extends StatefulWidget {
  final int idProducto;
  final String nombreProducto;
  final bool compacta;

  const LineaRecuperacionInversion({
    super.key,
    required this.idProducto,
    required this.nombreProducto,
    this.compacta = false,
  });

  @override
  State<LineaRecuperacionInversion> createState() =>
      _LineaRecuperacionInversionState();
}

class _LineaRecuperacionInversionState extends State<LineaRecuperacionInversion> {
  Future<EstudioInversion>? _futuro;
  bool _permitido = false;
  bool _listo = false;

  @override
  void initState() {
    super.initState();
    _verificarYCargar();
  }

  Future<void> _verificarYCargar() async {
    final ok = await PermissionsService().canViewGanancias();
    if (!mounted) return;
    if (!ok) {
      setState(() {
        _permitido = false;
        _listo = true;
      });
      return;
    }
    setState(() {
      _permitido = true;
      _listo = true;
      _futuro = EstudioInversionService().cargar(widget.idProducto);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_listo || !_permitido) return const SizedBox.shrink();
    final futuro = _futuro;
    if (futuro == null) return const SizedBox.shrink();

    return FutureBuilder<EstudioInversion>(
      future: futuro,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          if (widget.compacta) return const SizedBox.shrink();
          return const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: LinearProgressIndicator(),
          );
        }
        if (snapshot.hasError || snapshot.data == null) {
          return const SizedBox.shrink();
        }
        final marca = marcaRecuperacionDe(snapshot.data!);
        if (marca == null) return const SizedBox.shrink();
        if (widget.compacta) {
          return Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Estudio de inversión',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 4),
                BarraRecuperacion(marca: marca),
              ],
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: _Linea(marca: marca, alAbrir: _abrir),
        );
      },
    );
  }

  Future<void> _abrir() async {
    final cambio = await showEstudioInversionProducto(
      context,
      idProducto: widget.idProducto,
      nombreProducto: widget.nombreProducto,
    );
    if (!cambio || !mounted) return;
    setState(() {
      _futuro = EstudioInversionService().cargar(widget.idProducto);
    });
  }
}

class _Linea extends StatelessWidget {
  final MarcaRecuperacion marca;
  final VoidCallback alAbrir;

  const _Linea({required this.marca, required this.alAbrir});

  @override
  Widget build(BuildContext context) {
    final color = marca.superoLimite ? AppColors.primary : AppColors.warning;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: alAbrir,
        borderRadius: BorderRadius.circular(12),
        child: Ink(
          decoration: BoxDecoration(
            border: Border.all(color: AppColors.border),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Estudio de inversión',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    Icon(Icons.open_in_new, size: 18, color: color),
                  ],
                ),
                const SizedBox(height: 10),
                BarraRecuperacion(marca: marca),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// La misma línea del estudio: lo recaudado, el saldo de la inversión y el
/// total a precio de venta.
class BarraRecuperacion extends StatelessWidget {
  final MarcaRecuperacion marca;

  const BarraRecuperacion({super.key, required this.marca});

  @override
  Widget build(BuildContext context) {
    final color = marca.superoLimite ? AppColors.primary : AppColors.warning;
    final dinero = NumberFormat.currency(locale: 'es', symbol: '\$');
    String usd(double valor) => '${dinero.format(valor)} USD';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
              height: 14,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final ancho = constraints.maxWidth;
                  final avance = ancho * marca.fraccionActual;
                  final limite = ancho * marca.fraccionLimite;
                  return Stack(
                    children: [
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: AppColors.surfaceVariant,
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: const SizedBox.expand(),
                      ),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: SizedBox(
                          width: avance,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: color,
                              borderRadius: BorderRadius.circular(7),
                            ),
                            child: const SizedBox.expand(),
                          ),
                        ),
                      ),
                      Positioned(
                        left: (limite - 1).clamp(0, ancho - 2),
                        top: 0,
                        bottom: 0,
                        child: const SizedBox(
                          width: 2,
                          child: ColoredBox(color: AppColors.textPrimary),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 16,
              runSpacing: 4,
              children: [
                _dato('Va por', usd(marca.recaudado), color),
                _dato('Saldo inversión', usd(marca.limite), AppColors.textPrimary),
                _dato(
                  'Total',
                  marca.totalVenta == null ? 'Sin precio' : usd(marca.totalVenta!),
                  AppColors.textSecondary,
                ),
              ],
            ),
        if (marca.incompleto)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
              'El recaudado está incompleto: hay ventas sin tasa de ese día.',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
            ),
          ),
      ],
    );
  }

  Widget _dato(String etiqueta, String valor, Color color) {
    return Text.rich(
      TextSpan(
        text: '$etiqueta ',
        style: const TextStyle(color: AppColors.textSecondary),
        children: [
          TextSpan(
            text: valor,
            style: TextStyle(
              color: color,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
