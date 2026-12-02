import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../services/product_search_service.dart';
import '../product_selector_widget.dart';

/// Selector de producto reutilizando el buscador paginado de la app
/// ([ProductSelectorWidget]), en vez de mantener otro catálogo paralelo.
///
/// Devuelve el mapa crudo del producto (`id`, `denominacion`, `sku`,
/// `es_combustible`, ...) o `null` si se cancela.
class ProductoSelectorDialog extends StatelessWidget {
  const ProductoSelectorDialog({super.key, this.titulo = 'Elegir producto'});

  final String titulo;

  static Future<Map<String, dynamic>?> mostrar(
    BuildContext context, {
    String titulo = 'Elegir producto',
  }) {
    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => ProductoSelectorDialog(titulo: titulo),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720, maxHeight: 620),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Text(
                    titulo,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: 'Cerrar',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ProductSelectorWidget(
                searchHint: 'Buscar producto por nombre o SKU',
                searchType: ProductSearchType.all,
                onProductSelected: (producto) {
                  Navigator.of(context).pop(producto);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
