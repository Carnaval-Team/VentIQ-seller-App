import 'package:flutter/material.dart';
import '../models/inventory.dart';
import '../models/lote_stock.dart';
import '../config/app_colors.dart';
import '../utils/stock_mixto_formatter.dart';
import 'fdi_participacion_producto_dialog.dart';
import 'linea_recuperacion_inversion.dart';
import 'lote_expiry_widgets.dart';

class InventorySummaryCard extends StatelessWidget {
  final InventorySummaryByUser summary;
  final StockBreakdown? breakdown;
  final List<LoteStockInfo> lotes;
  final VoidCallback? onTap;

  const InventorySummaryCard({
    Key? key,
    required this.summary,
    this.breakdown,
    this.lotes = const [],
    this.onTap,
  }) : super(key: key);

  ({Color color, String label}) _getStockStatus(double equivalentStock) {
    if (equivalentStock <= 0) {
      return (color: AppColors.error, label: 'Sin Stock');
    } else if (equivalentStock < 10) {
      return (color: AppColors.warning, label: 'Stock Bajo');
    } else {
      return (color: AppColors.success, label: 'Stock OK');
    }
  }

  Widget _buildBreakdownChip({
    required String label,
    required Color color,
    required IconData icon,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withOpacity(0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              color: color,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final b = breakdown;
    final stock = summary.stock;
    final stockStatus = _getStockStatus(stock.equivalenteBase);
    // print('🎨 Building InventorySummaryCard for: ${summary.productoNombre}');
    // print(
    //   '🎨 Card data - ID: ${summary.idProducto}, Quantity: ${summary.cantidadTotalEnAlmacen}, Zones: ${summary.zonasDiferentes}, Presentations: ${summary.presentacionesDiferentes}',
    // );

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
        boxShadow: [
          BoxShadow(
            color: Colors.grey.withOpacity(0.1),
            spreadRadius: 1,
            blurRadius: 3,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Header with product name and stock badge
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      summary.productoNombre,
                                      style: const TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.bold,
                                        color: AppColors.textPrimary,
                                      ),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    // Mostrar descripción si existe
                                    if (summary.productoDescripcion != null &&
                                        summary.productoDescripcion!.isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 2),
                                        child: Text(
                                          summary.productoDescripcion!,
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: Colors.grey[600],
                                            fontStyle: FontStyle.italic,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    const SizedBox(height: 2),
                                    Text(
                                      'SKU: ${summary.productoSku}',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: Colors.grey[600],
                                        fontFamily: 'monospace',
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              // Icons for multiple layouts and presentations
                              if (summary.hasMultipleLocations) ...[
                                const SizedBox(width: 8),
                                Icon(
                                  Icons.location_on,
                                  size: 16,
                                  color: AppColors.info,
                                ),
                              ],
                              if (summary.hasMultiplePresentations) ...[
                                const SizedBox(width: 4),
                                Icon(
                                  Icons.inventory,
                                  size: 16,
                                  color: AppColors.warning,
                                ),
                              ],
                            ],
                          ),
                          if (summary.variantDisplay.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              summary.variantDisplay,
                              style: const TextStyle(
                                fontSize: 14,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                          if (lotes.isNotEmpty) LoteExpirySubtitle(lotes: lotes),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: stockStatus.color,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        stockStatus.label,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                // Quantity and ID row
                Row(
                  children: [
                    Icon(Icons.inventory_2, color: stockStatus.color, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            stock.texto,
                            key: const Key('stock-mixto-text'),
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              color: stockStatus.color,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Equivalente: ${StockMixtoFormatter.cantidad(stock.equivalenteBase)} '
                            '${StockMixtoFormatter.plural(stock.nombrePresentacionBase, stock.equivalenteBase)} base',
                            key: const Key('stock-equivalente-text'),
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      'ID: ${summary.idProducto}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
                if (b != null &&
                    (b.logisticsStatus.tienePedidos ||
                        b.logisticsStatus.tieneEntregas)) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      if (b.logisticsStatus.tienePedidos)
                        _buildBreakdownChip(
                          label: 'Con pedidos pendientes',
                          color: AppColors.warning,
                          icon: Icons.shopping_bag_outlined,
                        ),
                      if (b.logisticsStatus.tienePedidos &&
                          b.logisticsStatus.tieneEntregas)
                        const SizedBox(width: 8),
                      if (b.logisticsStatus.tieneEntregas)
                        _buildBreakdownChip(
                          label: 'Con entregas en curso',
                          color: AppColors.info,
                          icon: Icons.local_shipping_outlined,
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),

                // Distribution badges
                Row(
                  children: [
                    if (summary.hasMultipleLocations) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.info.withOpacity(0.1),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: AppColors.info.withOpacity(0.3),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.location_on,
                              size: 12,
                              color: AppColors.info,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '${summary.zonasDiferentes} zonas',
                              style: TextStyle(
                                fontSize: 11,
                                color: AppColors.info,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    if (summary.hasMultiplePresentations) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.warning.withOpacity(0.1),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: AppColors.warning.withOpacity(0.3),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.category,
                              size: 12,
                              color: AppColors.warning,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '${summary.presentacionesDiferentes} presentaciones',
                              style: TextStyle(
                                fontSize: 11,
                                color: AppColors.warning,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
                LineaRecuperacionInversion(
                  idProducto: summary.idProducto,
                  nombreProducto: summary.productoNombre,
                  compacta: true,
                ),
                ParticipacionInversoresDetalle(
                  idProducto: summary.idProducto,
                  nombreProducto: summary.productoNombre,
                  compacta: true,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// List widget for displaying multiple inventory summary cards
class InventorySummaryList extends StatelessWidget {
  final List<InventorySummaryByUser> summaries;
  final Map<int, StockBreakdown> breakdowns;
  final Map<int, List<LoteStockInfo>> lotesByProduct;
  final Function(InventorySummaryByUser)? onItemTap;
  final bool isLoading;
  final String? errorMessage;
  final VoidCallback? onRetry;
  final Future<void> Function()? onRefresh;

  const InventorySummaryList({
    Key? key,
    required this.summaries,
    this.breakdowns = const {},
    this.lotesByProduct = const {},
    this.onItemTap,
    this.isLoading = false,
    this.errorMessage,
    this.onRetry,
    this.onRefresh,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    // Debug information
    print('🎯 InventorySummaryList.build called');
    print('📊 isLoading: $isLoading');
    print('📊 errorMessage: $errorMessage');
    print('📊 summaries.length: ${summaries.length}');

    if (isLoading) {
      print('🔄 Showing loading state');
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: CircularProgressIndicator(),
        ),
      );
    }

    if (errorMessage != null) {
      print('❌ Showing error state: $errorMessage');
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.error_outline, size: 48, color: AppColors.error),
              const SizedBox(height: 16),
              Text(
                'Error al cargar inventario',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                errorMessage!,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 14,
                  color: AppColors.textSecondary,
                ),
              ),
              if (onRetry != null) ...[
                const SizedBox(height: 16),
                ElevatedButton(
                  onPressed: onRetry,
                  child: const Text('Reintentar'),
                ),
              ],
            ],
          ),
        ),
      );
    }

    if (summaries.isEmpty) {
      print('📭 Showing empty state');
      final empty = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 120),
          Center(
            child: Padding(
              padding: EdgeInsets.all(32),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.inventory_2_outlined,
                    size: 48,
                    color: AppColors.textSecondary,
                  ),
                  SizedBox(height: 16),
                  Text(
                    'No hay productos en inventario',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  SizedBox(height: 8),
                  Text(
                    'No se encontraron productos con stock disponible',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 14,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
      if (onRefresh == null) return empty;
      return RefreshIndicator(
        onRefresh: onRefresh!,
        color: AppColors.primary,
        child: empty,
      );
    }

    print('✅ Building ListView with ${summaries.length} items');
    for (int i = 0; i < summaries.length && i < 3; i++) {
      final summary = summaries[i];
      print(
        '📋 Item $i: ${summary.productoNombre} - ${summary.cantidadTotalEnAlmacen} units',
      );
    }

    final list = ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: summaries.length,
      itemBuilder: (context, index) {
        final summary = summaries[index];
        return InventorySummaryCard(
          summary: summary,
          breakdown: breakdowns[summary.idProducto],
          lotes: lotesByProduct[summary.idProducto] ?? const [],
          onTap: onItemTap != null ? () => onItemTap!(summary) : null,
        );
      },
    );

    if (onRefresh == null) return list;
    return RefreshIndicator(
      onRefresh: onRefresh!,
      color: AppColors.primary,
      child: list,
    );
  }
}
