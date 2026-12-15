import 'package:flutter/material.dart';
import '../models/order.dart';
import '../money/ticket_v1.dart';
import '../services/moneda_venta_service.dart';
import '../utils/price_utils.dart';

class OrderProductThumbnail extends StatelessWidget {
  final String? url;
  final double size;

  const OrderProductThumbnail({super.key, this.url, this.size = 40});

  @override
  Widget build(BuildContext context) {
    final placeholder = ColoredBox(
      color: const Color(0xFFF1F5F9),
      child: Center(
        child: Icon(
          Icons.image_not_supported_outlined,
          size: size > 80 ? 40 : 20,
          color: const Color(0xFF64748B),
        ),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: SizedBox.square(
        dimension: size,
        child:
            url == null || url!.trim().isEmpty
                ? placeholder
                : Image.network(
                  url!.trim(),
                  fit: BoxFit.cover,
                  cacheWidth:
                      (size * MediaQuery.devicePixelRatioOf(context)).round(),
                  excludeFromSemantics: true,
                  loadingBuilder:
                      (_, child, progress) =>
                          progress == null ? child : placeholder,
                  errorBuilder: (_, __, ___) => placeholder,
                ),
      ),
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
  static const _hairline = Color(0xFFE2E8F0);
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
    final unit =
        presentation == null || presentation.isEmpty ? 'unid.' : presentation;
    // Linea v1: `subtotal`/`precioUnitario` ya son nativos de su moneda; el
    // "aprox." es el equivalente CUP de la linea, con la tasa de su snapshot.
    final monedaLinea = item.seleccion?.monedaVenta;
    final String? alternateTotal;
    final String? alternateUnit;
    if (monedaLinea != null && monedaLinea != 'CUP') {
      final cupLinea = TicketV1.equivalenteCupItem(item);
      alternateTotal = '${cupLinea.toMoneyString(2)} CUP';
      alternateUnit =
          item.cantidad > 0
              ? '${(cupLinea / item.cantidad).toMoneyString(2)} CUP / $unit aprox.'
              : null;
    } else if (monedaLinea == 'CUP') {
      alternateTotal =
          usdRate > 0
              ? '${(item.subtotal / usdRate).toMoneyString(2)} USD'
              : null;
      alternateUnit =
          usdRate > 0
              ? '${(item.precioUnitario / usdRate).toMoneyString(2)} USD / $unit aprox.'
              : null;
    } else {
      alternateTotal =
          currency == 'USD'
              ? MonedaVentaService.formatearPrecio(item.subtotal)
              : usdRate > 0
              ? '${(item.subtotal / usdRate).toMoneyString(2)} USD'
              : null;
      alternateUnit =
          currency == 'USD'
              ? '${MonedaVentaService.formatearPrecio(item.precioUnitario)} / $unit'
              : usdRate > 0
              ? '${(item.precioUnitario / usdRate).toMoneyString(2)} USD / $unit aprox.'
              : null;
    }
    final totalLabel =
        monedaLinea != null
            ? '${item.subtotal.toMoneyString(2)} $monedaLinea'
            : formatAmount(item.subtotal);
    final unitLabel =
        monedaLinea != null
            ? '${item.precioUnitario.toMoneyString(2)} $monedaLinea c/u'
            : '${formatAmount(item.precioUnitario)} c/u';

    // Una sola unidad sin ajustes de precio: el subtotal ES el precio unitario,
    // así que el pie repetiría las dos cifras que ya están arriba. Se omite.
    final unidadRedundante =
        (item.cantidad - 1).abs() < 1e-9 &&
        (item.subtotal - item.precioUnitario).abs() < 0.005;

    // "unid." no es una presentación que aporte: ya lo dice el sufijo del pie.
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
          totalLabel,
          textAlign: TextAlign.end,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w800,
            color: _accent,
            height: 1.2,
          ),
        ),
        if (alternateTotal != null) ...[
          const SizedBox(height: 3),
          Text(
            '≈ $alternateTotal',
            textAlign: TextAlign.end,
            style: const TextStyle(
              fontSize: 11.5,
              color: _secondary,
              height: 1.2,
            ),
          ),
        ],
      ],
    );

    final info = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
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
            const SizedBox(width: 8),
            Semantics(
              label: 'Cantidad: $quantity',
              child: ExcludeSemantics(
                child: Container(
                  constraints: const BoxConstraints(minWidth: 26),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: _pillBg,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '${quantity}x',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      color: _pillInk,
                      height: 1.2,
                    ),
                  ),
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

    final footer =
        unidadRedundante
            ? null
            : Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Divider(height: 1, thickness: 1, color: _hairline),
                  const SizedBox(height: 9),
                  Row(
                    children: [
                      Expanded(child: Text(unitLabel, style: _metaStyle)),
                      if (alternateUnit != null) ...[
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            alternateUnit,
                            textAlign: TextAlign.end,
                            style: _metaStyle,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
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
            if (footer != null) footer,
          ],
        );
      },
    );
  }
}
