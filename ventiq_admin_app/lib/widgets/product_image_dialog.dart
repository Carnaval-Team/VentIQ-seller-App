import 'package:flutter/material.dart';

import '../config/app_colors.dart';
import '../models/product.dart';
import '../services/image_picker_service.dart';
import '../services/product_image_download_service.dart';
import '../services/product_service.dart';

/// Hoja para gestionar la imagen de un producto: elegir archivo, descargarla o
/// quitarla. Usa los mismos servicios que la vista móvil
/// (`ImagePickerService`, `ProductService.updateProductImage`,
/// `ProductService.removeProductImage`), extraídos aquí para poder abrirla
/// también desde el listado web.
Future<void> showProductImageManager(
  BuildContext context, {
  required Product product,
  required VoidCallback onUpdated,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (_) => _ProductImageSheet(product: product, onUpdated: onUpdated),
  );
}

class _ProductImageSheet extends StatefulWidget {
  const _ProductImageSheet({required this.product, required this.onUpdated});

  final Product product;
  final VoidCallback onUpdated;

  @override
  State<_ProductImageSheet> createState() => _ProductImageSheetState();
}

class _ProductImageSheetState extends State<_ProductImageSheet> {
  bool _isLoading = false;

  String get _nombre =>
      widget.product.name.isNotEmpty
          ? widget.product.name
          : widget.product.denominacion;

  Future<void> _elegirArchivo() async {
    if (_isLoading) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _isLoading = true);

    try {
      final picked = await ImagePickerService.pickImage(context: context);
      if (picked == null) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }
      // Si el usuario cerró la hoja mientras elegía el archivo, no subimos nada.
      if (!mounted) return;

      final fileName = picked.fileName.isNotEmpty
          ? picked.fileName
          : 'product_${widget.product.id}_${DateTime.now().millisecondsSinceEpoch}.jpg';

      final ok = await ProductService.updateProductImage(
        productId: widget.product.id,
        imageBytes: picked.bytes,
        imageFileName: fileName,
      );

      if (!mounted) return;
      if (ok) {
        Navigator.of(context).pop();
        widget.onUpdated();
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Imagen actualizada'),
            backgroundColor: AppColors.success,
          ),
        );
      } else {
        setState(() => _isLoading = false);
        messenger.showSnackBar(
          const SnackBar(
            content: Text('No se pudo actualizar la imagen'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      messenger.showSnackBar(
        SnackBar(
          content: Text('Error al subir la imagen: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  Future<void> _descargar() async {
    if (_isLoading) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _isLoading = true);
    try {
      await ProductImageDownloadService.downloadProductImage(
        imageUrl: widget.product.imageUrl,
        productName: _nombre,
        sku: widget.product.sku,
      );
      if (!mounted) return;
      setState(() => _isLoading = false);
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Imagen descargada'),
          backgroundColor: AppColors.success,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      messenger.showSnackBar(
        SnackBar(
          content: Text('Error al descargar: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  Future<void> _eliminar() async {
    if (_isLoading) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _isLoading = true);
    try {
      final ok = await ProductService.removeProductImage(
        productId: widget.product.id,
      );
      if (!mounted) return;
      if (ok) {
        Navigator.of(context).pop();
        widget.onUpdated();
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Imagen eliminada'),
            backgroundColor: AppColors.success,
          ),
        );
      } else {
        setState(() => _isLoading = false);
        messenger.showSnackBar(
          const SnackBar(
            content: Text('No se pudo eliminar la imagen'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      messenger.showSnackBar(
        SnackBar(
          content: Text('Error al eliminar: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  Widget _tile({
    required IconData icon,
    required Color color,
    required String label,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: _isLoading ? null : onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
        child: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: color.withOpacity(0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(icon, size: 17, color: color),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontSize: 11,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tieneImagen = widget.product.imageUrl.isNotEmpty;

    return Container(
      margin: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.add_a_photo_outlined,
                    size: 20,
                    color: Color(0xFFF59E0B),
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Imagen del producto',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, size: 18),
                    onPressed: _isLoading
                        ? null
                        : () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              Text(
                _nombre,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 12),
              Center(
                child: Container(
                  width: 132,
                  height: 132,
                  decoration: BoxDecoration(
                    color: AppColors.background,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppColors.border),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: tieneImagen
                      ? Image.network(
                          widget.product.imageUrl,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => const Icon(
                            Icons.image_not_supported_outlined,
                            color: AppColors.textLight,
                          ),
                        )
                      : const Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.image_outlined,
                              size: 26,
                              color: AppColors.textLight,
                            ),
                            SizedBox(height: 4),
                            Text(
                              'Sin imagen',
                              style: TextStyle(
                                fontSize: 10.5,
                                color: AppColors.textLight,
                              ),
                            ),
                          ],
                        ),
                ),
              ),
              const SizedBox(height: 12),
              if (_isLoading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 10),
                  child: Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                ),
              _tile(
                icon: Icons.upload_file_rounded,
                color: AppColors.primary,
                label: 'Seleccionar archivo',
                subtitle: 'Sube una imagen JPG o PNG desde el equipo',
                onTap: _elegirArchivo,
              ),
              if (tieneImagen)
                _tile(
                  icon: Icons.download_rounded,
                  color: AppColors.info,
                  label: 'Descargar imagen',
                  subtitle: 'Guarda una copia de la imagen actual',
                  onTap: _descargar,
                ),
              if (tieneImagen)
                _tile(
                  icon: Icons.delete_outline_rounded,
                  color: AppColors.error,
                  label: 'Eliminar imagen',
                  subtitle: 'El producto quedará sin foto',
                  onTap: _eliminar,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
