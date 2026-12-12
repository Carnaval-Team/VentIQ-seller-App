import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../models/price_list.dart';
import '../../services/price_list_service.dart';
import '../../utils/price_list_calculos.dart';
import 'price_list_ui.dart';

/// Bloque «Listas de precios» del detalle de un producto (D29, §4.1.1).
///
/// Muestra, por cada lista donde está el producto, su USD y el CUP que calcula
/// el servidor (`fn_lista_precio_por_producto`), con los TPV que la usan.
/// Solo lectura: la edición vive en el editor de la lista.
class ProductPriceListsBlock extends StatefulWidget {
  final int? idProducto;

  const ProductPriceListsBlock({super.key, required this.idProducto});

  @override
  State<ProductPriceListsBlock> createState() => _ProductPriceListsBlockState();
}

class _ProductPriceListsBlockState extends State<ProductPriceListsBlock> {
  List<PriceListProductEntry> _listas = const [];
  bool _cargando = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  Future<void> _cargar() async {
    final idProducto = widget.idProducto;
    if (idProducto == null) {
      setState(() {
        _listas = const [];
        _cargando = false;
      });
      return;
    }
    setState(() {
      _cargando = true;
      _error = null;
    });
    try {
      final listas = await PriceListService.porProducto(idProducto);
      if (!mounted) return;
      setState(() {
        _listas = listas;
        _cargando = false;
      });
    } on PriceListException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.mensaje;
        _cargando = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudieron leer las listas del producto: $error';
        _cargando = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.idProducto == null) return const SizedBox.shrink();

    return PriceListSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.price_change_outlined,
                size: 18,
                color: AppColors.primary,
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Listas de precios',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              if (_listas.isNotEmpty)
                PriceListChip(
                  label: '${_listas.length}',
                  icon: Icons.format_list_bulleted,
                  color: AppColors.info,
                ),
            ],
          ),
          const SizedBox(height: 10),
          if (_cargando)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else if (_error != null)
            PriceListErrorBanner(mensaje: _error!, onReintentar: _cargar)
          else if (_listas.isEmpty)
            const Text(
              'Este producto no está en ninguna lista de precios: sus TPV '
              'venden con el precio general.',
              style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
            )
          else
            for (final lista in _listas) _fila(lista),
        ],
      ),
    );
  }

  Widget _fila(PriceListProductEntry lista) {
    final cupTexto = lista.cup == null
        ? (lista.tasa == null ? 'Sin tasa USD→CUP' : '—')
        : '${formatoMonto.format(lista.cup)} CUP';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: AppColors.surfaceVariant,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    lista.nombre,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
                PriceListChip(
                  label: lista.esActiva ? 'Activa' : 'Inactiva',
                  color: lista.esActiva
                      ? AppColors.success
                      : AppColors.textLight,
                ),
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                Text(
                  '${formatoMonto.format(lista.usd)} USD',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                Text(
                  cupTexto,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'TPV: ${lista.tpvsResumen}',
              style: const TextStyle(
                fontSize: 11.5,
                color: AppColors.textSecondary,
              ),
            ),
            if (!lista.esActiva)
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text(
                  'Inactiva: sus TPV usan el precio general (D19).',
                  style: TextStyle(fontSize: 11, color: AppColors.textLight),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
