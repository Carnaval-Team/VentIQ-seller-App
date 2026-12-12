import 'package:flutter/material.dart';

import '../utils/price_utils.dart';

/// Bloque de precio del detalle cuando el producto está en una lista de precios
/// del TPV (D5/D14).
///
/// Muestra **siempre** el precio que se cobra («Precio TPV») y, como
/// referencia, el general. Si una promoción dio un precio y la oferta de precio
/// fijo otro, se cobra la que más ahorra y aquí se indica cuál ganó y el ahorro.
///
/// Esto es solo pantalla: el ticket y la factura imprimen el precio cobrado de
/// la línea, sin general ni ahorro (D30).
class PrecioListaReferencia extends StatelessWidget {
  const PrecioListaReferencia({
    super.key,
    required this.precioTpv,
    this.precioGeneral,
    this.ganoOferta = false,
    this.ahorro,
    this.moneda = 'CUP',
    this.color,
    this.fontSize = 16,
    this.formatImporte,
    this.etiquetaPrecio = 'Precio TPV',
  });

  /// Precio que se cobra, en la moneda de la línea.
  final double precioTpv;

  /// Precio general de referencia. No se cobra.
  final double? precioGeneral;

  /// La oferta de precio fijo ahorraba más que la promoción (D14).
  final bool ganoOferta;

  /// Cuánto ahorra el cliente respecto de la base de la lista.
  final double? ahorro;

  final String moneda;
  final Color? color;
  final double fontSize;

  /// Formateador de importes (por defecto el puro de [PriceUtils], para que la
  /// pantalla y las pruebas no dependan del estado global de moneda).
  final String Function(double importe)? formatImporte;

  /// «Precio TPV» en un producto de lista; «Precio» en uno general.
  final String etiquetaPrecio;

  String _fmt(double importe) {
    final fmt = formatImporte;
    if (fmt != null) return fmt(importe);
    return '${PriceUtils.formatAmount(importe)} $moneda';
  }

  @override
  Widget build(BuildContext context) {
    final colorTexto = color ?? Theme.of(context).colorScheme.primary;
    final general = precioGeneral;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(
              '$etiquetaPrecio: ',
              style: TextStyle(
                fontSize: fontSize - 4,
                fontWeight: FontWeight.w600,
                color: colorTexto,
              ),
            ),
            Text(
              _fmt(precioTpv),
              style: TextStyle(
                fontSize: fontSize,
                fontWeight: FontWeight.w700,
                color: colorTexto,
                height: 1.2,
              ),
            ),
          ],
        ),
        if (ganoOferta) ...[
          const SizedBox(height: 4),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.green.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: Colors.green, width: 1),
            ),
            child: Text(
              'Oferta de precio fijo',
              style: TextStyle(
                fontSize: 10,
                color: Colors.green[700],
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (ahorro != null && ahorro! > 0) ...[
            const SizedBox(height: 4),
            Text(
              'Ahorro: ${_fmt(ahorro!)}',
              style: TextStyle(
                fontSize: 11,
                color: Colors.green[700],
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
        if (general != null && general > 0) ...[
          const SizedBox(height: 4),
          Row(
            children: [
              Text(
                'General: ',
                style: TextStyle(
                  fontSize: 11,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              Text(
                _fmt(general),
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  decoration: TextDecoration.lineThrough,
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
