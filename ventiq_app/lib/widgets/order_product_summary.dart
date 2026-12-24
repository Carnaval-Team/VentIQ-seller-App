import 'package:flutter/material.dart';
import '../models/order.dart';
import '../utils/price_utils.dart';
import 'common/product_thumb.dart';

class OrderProductThumbnail extends StatelessWidget {
  final String? url;
  final double size;
  final bool atenuar;

  const OrderProductThumbnail({
    super.key,
    this.url,
    this.size = 40,
    this.atenuar = false,
  });

  @override
  Widget build(BuildContext context) {
    // Las líneas de una orden son muchas: en 2G esta foto se multiplica por
    // fila, así que pasa por la misma puerta que las demás listas.
    return ProductThumb(
      url: url,
      size: size,
      radio: 10,
      atenuar: atenuar,
      icono: Icons.image_not_supported_outlined,
    );
  }
}

/// Resumen de una línea de la orden.
///
/// Jerarquía visual, de arriba abajo: producto (nombre + cantidad), metadatos
/// (almacén, presentación, SKU), y un pie con el precio unitario sólo cuando
/// aporta algo distinto del total. El total y su equivalente en la otra moneda
/// viven en una columna a la derecha, alineados entre sí.
class OrderProductSummary extends StatelessWidget {
  final OrderItem item;
  final String Function(double) formatAmount;
  final String currency;
  final double usdRate;
  final bool showSku;
  final String? photoUrl;

  const OrderProductSummary({
    super.key,
    required this.item,
    required this.formatAmount,
    required this.currency,
    required this.usdRate,
    this.showSku = false,
    this.photoUrl,
  });

  static const _accent = Color(0xFF1D4ED8);
  static const _ink = Color(0xFF0F172A);
  static const _secondary = Color(0xFF64748B);
  static const _pillBg = Color(0xFFF1F5F9);
  static const _pillInk = Color(0xFF334155);

  static const _metaStyle = TextStyle(
    fontSize: 11.5,
    color: _secondary,
    height: 1.3,
  );

  /// Nombres de presentación que sólo repiten "unidad" y no describen nada
  /// distinto de la base de la línea.
  static bool _esUnidadGenerica(String valor) {
    final v = valor.toLowerCase().replaceAll('.', '').trim();
    return v == 'unid' ||
        v == 'unidad' ||
        v == 'unidades' ||
        v == 'und' ||
        v == 'u';
  }

  /// Etiqueta compacta de metadato (almacén, presentación). Una sola forma para
  /// que ambos datos se lean como tags y no como frases sueltas.
  Widget _etiqueta(String texto, {IconData? icono}) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
    decoration: BoxDecoration(
      color: _pillBg,
      borderRadius: BorderRadius.circular(5),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icono != null) ...[
          Icon(icono, size: 12, color: _secondary),
          const SizedBox(width: 4),
        ],
        Flexible(
          child: Text(
            texto,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: _metaStyle,
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final quantity = PriceUtils.formatQuantity(item.cantidad);
    final presentation = item.presentacionNombre?.trim();
    final monedaLinea = item.seleccion?.monedaVenta;
    final totalLabel =
        monedaLinea != null
            ? '${item.subtotal.toMoneyString(2)} $monedaLinea'
            : formatAmount(item.subtotal);
    final unitLabel =
        monedaLinea != null
            ? '${item.precioUnitario.toMoneyString(2)} $monedaLinea c/u'
            : '${formatAmount(item.precioUnitario)} c/u';

    final String? presentacionEtiqueta =
        (presentation == null ||
            presentation.isEmpty ||
            _esUnidadGenerica(presentation))
        ? null
        : presentation;

    final prices = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(
          unitLabel,
          textAlign: TextAlign.end,
          style: const TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
            color: _secondary,
            height: 1.25,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          totalLabel,
          textAlign: TextAlign.end,
          style: const TextStyle(
            fontSize: 16.5,
            fontWeight: FontWeight.w800,
            color: _accent,
            height: 1.2,
          ),
        ),
      ],
    );

    final info = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Semantics(
              label: 'Cantidad: $quantity',
              child: ExcludeSemantics(
                child: Container(
                  constraints: const BoxConstraints(minWidth: 34),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: _pillBg,
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Text(
                    '${quantity}x',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: _pillInk,
                      height: 1.1,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                item.nombre,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: _ink,
                  height: 1.25,
                ),
              ),
            ),
          ],
        ),
        if (item.ubicacionAlmacen.trim().isNotEmpty ||
            presentacionEtiqueta != null) ...[
          const SizedBox(height: 7),
          Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (item.ubicacionAlmacen.trim().isNotEmpty)
                _etiqueta(
                  item.ubicacionAlmacen,
                  icono: Icons.warehouse_outlined,
                ),
              if (presentacionEtiqueta != null)
                _etiqueta(presentacionEtiqueta),
            ],
          ),
        ],
        if (showSku && (item.producto.sku?.isNotEmpty ?? false)) ...[
          const SizedBox(height: 6),
          Text('SKU: ${item.producto.sku}', style: _metaStyle),
        ],
        if (showSku && (item.producto.descripcion?.isNotEmpty ?? false)) ...[
          const SizedBox(height: 2),
          Text(
            item.producto.descripcion!,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: _metaStyle,
          ),
        ],
      ],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final stacked =
            constraints.maxWidth < 260 ||
            MediaQuery.textScalerOf(context).scale(14) > 18;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (stacked) ...[
              OrderProductThumbnail(url: photoUrl ?? item.producto.foto),
              const SizedBox(height: 10),
            ],
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!stacked) ...[
                  OrderProductThumbnail(url: photoUrl ?? item.producto.foto),
                  const SizedBox(width: 12),
                ],
                Expanded(flex: 6, child: info),
                if (!stacked) ...[
                  const SizedBox(width: 12),
                  Flexible(flex: 5, child: prices),
                ],
              ],
            ),
            if (stacked) ...[
              const SizedBox(height: 10),
              Align(alignment: Alignment.centerRight, child: prices),
            ],
          ],
        );
      },
    );
  }
}
