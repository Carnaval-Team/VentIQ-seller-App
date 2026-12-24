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

  /// Si se indica, el estudio se acota a ese isotanque
  /// (`EstudioInversionService.cargarIsotanque`).
  final String? isotanque;

  /// En modo compacto, permite abrir el estudio al tocar la línea.
  final bool abrirAlTocar;

  const LineaRecuperacionInversion({
    super.key,
    required this.idProducto,
    required this.nombreProducto,
    this.compacta = false,
    this.isotanque,
    this.abrirAlTocar = false,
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
      _futuro = _cargarEstudio();
    });
  }

  Future<EstudioInversion> _cargarEstudio() {
    final isotanque = widget.isotanque?.trim();
    if (isotanque == null || isotanque.isEmpty) {
      return EstudioInversionService().cargar(widget.idProducto);
    }
    return EstudioInversionService().cargarIsotanque(
      widget.idProducto,
      isotanque,
    );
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
        final flujo = flujoCantidadActualDe(snapshot.data!);
        if (widget.compacta) {
          final colorCompacta = marca.superoLimite
              ? AppColors.primary
              : AppColors.warning;
          final contenido = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Estudio de inversión',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                  if (widget.abrirAlTocar)
                    Icon(
                      Icons.open_in_new,
                      size: 14,
                      color: colorCompacta,
                    ),
                ],
              ),
              if (flujo != null && !flujo.vacio) ...[
                const SizedBox(height: 6),
                BarraFlujoCantidad(flujo: flujo),
              ],
              const SizedBox(height: 8),
              BarraRecuperacion(marca: marca),
            ],
          );
          return Padding(
            padding: const EdgeInsets.only(top: 10),
            child: widget.abrirAlTocar
                ? Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: _abrir,
                      borderRadius: BorderRadius.circular(8),
                      child: contenido,
                    ),
                  )
                : contenido,
          );
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: _Linea(marca: marca, flujo: flujo, alAbrir: _abrir),
        );
      },
    );
  }

  Future<void> _abrir() async {
    final cambio = await showEstudioInversionProducto(
      context,
      idProducto: widget.idProducto,
      nombreProducto: widget.nombreProducto,
      isotanque: widget.isotanque,
    );
    if (!cambio || !mounted) return;
    setState(() {
      _futuro = _cargarEstudio();
    });
  }
}

class _Linea extends StatelessWidget {
  final MarcaRecuperacion marca;
  final FlujoCantidad? flujo;
  final VoidCallback alAbrir;

  const _Linea({required this.marca, this.flujo, required this.alAbrir});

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
                if (flujo != null && !flujo!.vacio) ...[
                  const SizedBox(height: 10),
                  BarraFlujoCantidad(flujo: flujo!),
                ],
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

/// Barra de flujo de cantidades: merma (inicio) → vendido → lo que falta.
class BarraFlujoCantidad extends StatelessWidget {
  final FlujoCantidad flujo;

  const BarraFlujoCantidad({super.key, required this.flujo});

  static const Color _merma = Color(0xFFC62828);
  static const Color _vendido = Color(0xFF194B8C);
  static const Color _falta = Color(0xFF90A4AE);
  static const Color _pista = Color(0xFFDDE3EA);
  static const Color _bordePista = Color(0xFFC2CCD6);

  @override
  Widget build(BuildContext context) {
    if (flujo.vacio) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Align(
          alignment: Alignment.centerLeft,
          child: Text(
            'Flujo de cantidad',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AppColors.textSecondary,
            ),
          ),
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 14,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(7),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final ancho = constraints.maxWidth;
                final wVendido = (ancho * flujo.fraccionVendido).clamp(0.0, ancho);
                final fracInv = flujo.fraccionParaInversion;
                final posInv =
                    fracInv == null ? null : (ancho * fracInv).clamp(0.0, ancho);
                final hastaInv =
                    posInv == null || wVendido < posInv ? wVendido : posInv;
                final exceso = posInv == null
                    ? 0.0
                    : (wVendido - posInv).clamp(0.0, ancho - posInv);
                return Stack(
                  children: [
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        color: _pista,
                        border: Border.fromBorderSide(
                          BorderSide(color: _bordePista, width: 1),
                        ),
                      ),
                      child: SizedBox.expand(),
                    ),
                    if (hastaInv > 0)
                      Positioned(
                        left: 0,
                        top: 0,
                        bottom: 0,
                        width: hastaInv,
                        child: const ColoredBox(color: _vendido),
                      ),
                    if (exceso > 0 && posInv != null)
                      Positioned(
                        left: posInv,
                        top: 0,
                        bottom: 0,
                        width: exceso,
                        child: const ColoredBox(color: AppColors.success),
                      ),
                    if (posInv != null)
                      Positioned(
                        left: (posInv - 1).clamp(0, ancho - 2),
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
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 16,
          runSpacing: 4,
          children: [
            _dato('Comprados', _cantidad(flujo.recibidas), _falta),
            _dato('Vendidos', _cantidad(flujo.vendido), _vendido),
            _dato('Mermas', _cantidad(flujo.merma), _merma),
            if (flujo.paraInversion != null)
              _dato(
                'Para retorno de inversión',
                _cantidad(flujo.paraInversion!),
                AppColors.textPrimary,
              ),
          ],
        ),
      ],
    );
  }

  String _cantidad(double valor) {
    if (valor == 0) return '0';
    if (valor == valor.roundToDouble()) return valor.toInt().toString();
    return valor.toStringAsFixed(2);
  }

  Widget _dato(String etiqueta, String valor, Color color) {
    return Text.rich(
      TextSpan(
        text: '$etiqueta ',
        style: const TextStyle(color: AppColors.textSecondary, fontSize: 17),
        children: [
          TextSpan(
            text: '$valor u.',
            style: TextStyle(
              color: color,
              fontWeight: FontWeight.w700,
              fontSize: 17,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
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
              child: ClipRRect(
                borderRadius: BorderRadius.circular(7),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final ancho = constraints.maxWidth;
                    final avance = (ancho * marca.fraccionActual).clamp(0.0, ancho);
                    final limite = (ancho * marca.fraccionLimite).clamp(0.0, ancho);
                    final hastaLimite = avance < limite ? avance : limite;
                    final exceso = (avance - limite).clamp(0.0, ancho - limite);
                    return Stack(
                      children: [
                        const DecoratedBox(
                          decoration: BoxDecoration(
                            color: Color(0xFFDDE3EA),
                            border: Border.fromBorderSide(
                              BorderSide(color: Color(0xFFC2CCD6), width: 1),
                            ),
                          ),
                          child: SizedBox.expand(),
                        ),
                        if (hastaLimite > 0)
                          Positioned(
                            left: 0,
                            top: 0,
                            bottom: 0,
                            width: hastaLimite,
                            child: ColoredBox(color: color),
                          ),
                        if (exceso > 0)
                          Positioned(
                            left: limite,
                            top: 0,
                            bottom: 0,
                            width: exceso,
                            child: const ColoredBox(color: AppColors.success),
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
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 16,
              runSpacing: 4,
              children: [
                _dato('Va por', usd(marca.recaudado), color),
                _dato('Saldo Invertido', usd(marca.limite), AppColors.textPrimary),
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
              style: TextStyle(color: AppColors.textSecondary, fontSize: 17),
            ),
          ),
      ],
    );
  }

  Widget _dato(String etiqueta, String valor, Color color) {
    return Text.rich(
      TextSpan(
        text: '$etiqueta ',
        style: const TextStyle(color: AppColors.textSecondary, fontSize: 17),
        children: [
          TextSpan(
            text: valor,
            style: TextStyle(
              color: color,
              fontWeight: FontWeight.w700,
              fontSize: 17,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
