import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/app_colors.dart';
import '../models/product.dart';
import '../screens/barcode_scanner_screen.dart';
import '../services/barcode_service.dart';

/// Editor de código de barras del producto.
///
/// Es la misma operación que hace la vista móvil (`products_screen`): muestra y
/// permite editar el código, escanearlo, ver el desglose EAN/UPC y guardarlo en
/// `app_dat_producto` + `codigo_producto`. Se extrajo a un widget para poder
/// usarlo también desde el listado web.
class ProductBarcodeDialog extends StatefulWidget {
  const ProductBarcodeDialog({
    super.key,
    required this.product,
    this.onSaved,
  });

  final Product product;

  /// Se dispara solo si el guardado terminó correctamente.
  final VoidCallback? onSaved;

  static Future<void> show(
    BuildContext context,
    Product product, {
    VoidCallback? onSaved,
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          ProductBarcodeDialog(product: product, onSaved: onSaved),
    );
  }

  @override
  State<ProductBarcodeDialog> createState() => _ProductBarcodeDialogState();
}

class _ProductBarcodeDialogState extends State<ProductBarcodeDialog> {
  late final int? _productId = int.tryParse(widget.product.id);
  late final TextEditingController _controller = TextEditingController(
    text: _codigoInicial,
  );

  bool _isLoading = true;
  bool _isSaving = false;
  Map<String, String?>? _desglose;
  List<Map<String, dynamic>> _codigos = [];

  String get _codigoInicial {
    final codigo = (widget.product.codigoBarras ?? '').isNotEmpty
        ? widget.product.codigoBarras!
        : widget.product.barcode;
    return codigo;
  }

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _cargar() async {
    final id = _productId;
    if (id == null) {
      setState(() => _isLoading = false);
      return;
    }
    final codigoAlAbrir = _controller.text;
    final data = await loadProductBarcodeData(id, codigoAlAbrir);
    if (!mounted) return;
    setState(() {
      // Si el usuario ya escaneó o editó mientras cargaba, no pisamos su
      // desglose con el del código viejo.
      if (_controller.text != codigoAlAbrir) {
        _codigos = (data['codigos'] as List<Map<String, dynamic>>?) ?? [];
      } else {
        _desglose = data['desglose'] as Map<String, String?>?;
        _codigos = (data['codigos'] as List<Map<String, dynamic>>?) ?? [];
      }
      _isLoading = false;
    });
  }

  String _tipoPorDigitos(String codigo) {
    final digits = codigo.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length == 13) return 'EAN-13';
    if (digits.length == 12) return 'UPC-A';
    if (digits.length == 8) return 'EAN-8';
    return 'unknown';
  }

  Future<void> _escanear() async {
    final result = await Navigator.push(
      context,
      MaterialPageRoute<dynamic>(
        builder: (_) => const BarcodeScannerScreen(),
      ),
    );
    if (!mounted) return;
    if (result is! Map<String, dynamic>) return;

    final barcode = result['barcode']?.toString() ?? '';
    final format = result['format']?.toString() ?? 'unknown';
    if (barcode.isEmpty) return;

    setState(() {
      _controller.text = barcode;
      _desglose = BarcodeService.parseBarcode(
        barcode,
        BarcodeService.formatToHumanReadable(format),
      );
    });
  }

  Future<void> _guardar() async {
    if (_isSaving) return;
    final id = _productId;
    if (id == null) return;

    final codigo = _controller.text.trim();
    if (codigo.isEmpty) {
      Navigator.of(context).pop();
      return;
    }

    final messenger = ScaffoldMessenger.of(context);
    final onSaved = widget.onSaved;

    setState(() => _isSaving = true);
    try {
      await Supabase.instance.client
          .from('app_dat_producto')
          .update({'codigo_barras': codigo})
          .eq('id', id);

      await BarcodeService.saveBarcodeData(
        idProducto: id,
        codigoBarras: codigo,
        tipoCodigoBarras: _tipoPorDigitos(codigo),
        fabricante: widget.product.brand.isNotEmpty
            ? widget.product.brand
            : null,
      );

      if (!mounted) return;
      Navigator.of(context).pop();
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Código de barras actualizado'),
          backgroundColor: AppColors.success,
        ),
      );
      onSaved?.call();
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      messenger.showSnackBar(
        SnackBar(
          content: Text('Error al guardar el código: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  Widget _desgloseRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(
            width: 104,
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final desglose = _desglose;

    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.qr_code_2_rounded, color: AppColors.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Código de barras',
              style: const TextStyle(fontSize: 17),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.product.name.isNotEmpty
                    ? widget.product.name
                    : widget.product.denominacion,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      autofocus: true,
                      decoration: const InputDecoration(
                        labelText: 'Código de barras',
                        hintText: 'Escanea o escribe el código',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (_) => setState(() {}),
                      onSubmitted: (value) {
                        if (_isSaving || value.trim().isEmpty) return;
                        _guardar();
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    icon: const Icon(
                      Icons.qr_code_scanner,
                      color: AppColors.primary,
                    ),
                    tooltip: 'Escanear',
                    onPressed: _escanear,
                  ),
                ],
              ),
              if (_isLoading) ...[
                const SizedBox(height: 16),
                const Center(
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              ],
              if (desglose != null && desglose['prefijo_pais'] != null) ...[
                const SizedBox(height: 16),
                const Divider(),
                const Text(
                  'Desglose del código',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 12.5,
                  ),
                ),
                const SizedBox(height: 6),
                _desgloseRow(
                  'País',
                  '${desglose['prefijo_pais'] ?? '—'}'
                      '${desglose['pais_origen'] != null ? ' (${desglose['pais_origen']})' : ''}',
                ),
                _desgloseRow(
                  'Fabricante',
                  desglose['codigo_fabricante'] ?? '—',
                ),
                _desgloseRow('Producto', desglose['codigo_producto'] ?? '—'),
                _desgloseRow(
                  'Dígito control',
                  desglose['digito_control'] ?? '—',
                ),
                if (desglose['numero_sistema'] != null)
                  _desgloseRow('Sistema', desglose['numero_sistema']!),
              ],
              if (_codigos.isNotEmpty) ...[
                const SizedBox(height: 16),
                const Divider(),
                Text(
                  'Registros en BD (${_codigos.length})',
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 12.5,
                  ),
                ),
                const SizedBox(height: 4),
                ..._codigos.map(
                  (c) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.label_outline,
                          size: 14,
                          color: AppColors.textLight,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '${c['codigo_barras']} (${c['tipo_codigo'] ?? '—'})',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSaving ? null : () => Navigator.of(context).pop(),
          child: const Text('Cerrar'),
        ),
        ElevatedButton.icon(
          icon: _isSaving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.save, size: 18),
          label: const Text('Guardar'),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primary,
            foregroundColor: Colors.white,
          ),
          onPressed:
              (_isSaving || _controller.text.trim().isEmpty)
                  ? null
                  : _guardar,
        ),
      ],
    );
  }
}

/// Lee el desglose del código y los registros de `codigo_producto`.
///
/// Copia fiel de la lógica móvil; no depende de ningún `State`.
Future<Map<String, dynamic>> loadProductBarcodeData(
  int productId,
  String codigoActual,
) async {
  Map<String, String?>? desglose;
  List<Map<String, dynamic>> codigos = [];

  if (codigoActual.isNotEmpty) {
    final digits = codigoActual.replaceAll(RegExp(r'[^0-9]'), '');
    final String tipo;
    if (digits.length == 13) {
      tipo = 'EAN-13';
    } else if (digits.length == 12) {
      tipo = 'UPC-A';
    } else if (digits.length == 8) {
      tipo = 'EAN-8';
    } else {
      tipo = 'unknown';
    }
    desglose = BarcodeService.parseBarcode(codigoActual, tipo);
  }

  try {
    final response = await Supabase.instance.client
        .from('codigo_producto')
        .select(
          'codigo_barras, tipo_codigo, codigo_fabricante, prefijo_pais, pais_origen',
        )
        .eq('id_producto', productId);

    if (response is List) {
      codigos = response
          .map((row) => Map<String, dynamic>.from(row as Map))
          .toList();

      if (codigos.isNotEmpty && desglose?['prefijo_pais'] == null) {
        final first = codigos.first;
        desglose = {
          'prefijo_pais': first['prefijo_pais']?.toString(),
          'codigo_fabricante': first['codigo_fabricante']?.toString(),
          'pais_origen': first['pais_origen']?.toString(),
          'codigo_producto': null,
          'digito_control': null,
          'numero_sistema': null,
        };
      }
    }
  } catch (e) {
    debugPrint('Error cargando datos de código de barras: $e');
  }

  return {'desglose': desglose, 'codigos': codigos};
}
