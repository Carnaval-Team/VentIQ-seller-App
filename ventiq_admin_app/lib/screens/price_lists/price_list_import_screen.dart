import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../services/export_service.dart';
import '../../services/file_picker_service.dart';
import '../../services/price_list_excel_service.dart';
import '../../services/price_list_service.dart';
import '../../utils/price_list_calculos.dart';
import '../../widgets/price_lists/price_list_ui.dart';
import '../../widgets/admin_navigation_chrome.dart';
import '../../widgets/admin_drawer.dart';

/// Importación Excel de una lista de precios (D28, contrato §6).
///
/// Fusiona: agrega los productos nuevos y actualiza el USD de los existentes.
/// Identifica por `id_producto` exacto (el SKU se ignora) y muestra la vista
/// previa de altas, cambios y errores antes de confirmar.
class PriceListImportScreen extends StatefulWidget {
  final int idLista;
  final int idTienda;
  final String nombreLista;

  const PriceListImportScreen({
    super.key,
    required this.idLista,
    required this.idTienda,
    required this.nombreLista,
  });

  @override
  State<PriceListImportScreen> createState() => _PriceListImportScreenState();
}

class _PriceListImportScreenState extends State<PriceListImportScreen> {
  final ExportService _exportService = ExportService();

  PriceListImportPreview? _preview;
  PriceListImportConfirmacion? _confirmacion;
  bool _cargando = false;
  bool _confirmando = false;
  String? _error;

  void _snack(String mensaje, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(mensaje),
        backgroundColor: error ? AppColors.error : AppColors.success,
      ),
    );
  }

  Future<void> _elegirArchivo() async {
    setState(() {
      _error = null;
      _confirmacion = null;
    });
    final PickedFile? archivo;
    try {
      archivo = await FilePickerService.pickFile();
    } catch (error) {
      setState(() => _error = 'No se pudo abrir el selector: $error');
      return;
    }
    if (archivo == null) return;
    final nombre = archivo.nombre.toLowerCase();
    if (!nombre.endsWith('.xlsx') && !nombre.endsWith('.xls')) {
      setState(() => _error = 'El archivo debe ser un Excel (.xlsx o .xls).');
      return;
    }
    await _analizar(archivo);
  }

  Future<void> _analizar(PickedFile archivo) async {
    setState(() {
      _cargando = true;
      _error = null;
      _preview = null;
    });
    try {
      final preview = await PriceListExcelService.analizar(
        bytes: archivo.bytes,
        nombreArchivo: archivo.nombre,
        idLista: widget.idLista,
        idTienda: widget.idTienda,
      );
      if (!mounted) return;
      setState(() {
        _preview = preview;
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
        _error = 'No se pudo leer el archivo: $error';
        _cargando = false;
      });
    }
  }

  Future<void> _confirmar() async {
    final preview = _preview;
    if (preview == null || !preview.puedeConfirmar) return;
    setState(() {
      _confirmando = true;
      _error = null;
    });
    try {
      final resultado = await PriceListExcelService.confirmar(
        idLista: widget.idLista,
        preview: preview,
      );
      if (!mounted) return;
      setState(() {
        _confirmacion = resultado;
        _confirmando = false;
      });
    } on PriceListException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.mensaje;
        _confirmando = false;
      });
    }
  }

  Future<void> _descargarErrores() async {
    final preview = _preview;
    if (preview == null || preview.errores.isEmpty) return;
    try {
      await _exportService.exportPriceListImportErrors(
        context: context,
        listaNombre: widget.nombreLista,
        errores: [
          for (final error in preview.errores)
            {
              'fila': error.fila,
              'id_producto': error.idTexto ?? '',
              'motivo': error.motivo,
            },
        ],
      );
    } catch (error) {
      _snack('No se pudo descargar el resultado: $error', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        Navigator.pop(context, _confirmacion != null);
      },
      child: Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Importar Excel', style: TextStyle(fontSize: 16)),
              Text(
                widget.nombreLista,
                style: const TextStyle(fontSize: 11, color: Colors.white70),
              ),
            ],
          ),
          actions: [
          const EndDrawerButton(),
            IconButton(
              tooltip: 'Descargar errores',
              onPressed: (_preview?.errores.isEmpty ?? true)
                  ? null
                  : _descargarErrores,
              icon: const Icon(Icons.download_outlined),
            ),
          ],
        ),
        body: _cuerpo(),
      ),
    );
  }

  Widget _cuerpo() {
    if (_cargando) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 12),
            Text(
              'Leyendo el archivo…',
              style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
            ),
          ],
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        PriceListSurface(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Fusionar desde Excel',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Columnas: id_producto, sku, nombre, precio_usd, '
                'precio_cup_referencia. Solo se leen id_producto y precio_usd: '
                'el producto se identifica por su id y el SKU se ignora. '
                'Lo que no venga en el archivo no se quita.',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _elegirArchivo,
                    icon: const Icon(Icons.upload_file, size: 18),
                    label: const Text('Elegir archivo Excel'),
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                    ),
                  ),
                  if (_confirmacion == null && _preview != null)
                    OutlinedButton.icon(
                      onPressed: _elegirArchivo,
                      icon: const Icon(Icons.refresh, size: 16),
                      label: const Text('Elegir otro archivo'),
                    ),
                ],
              ),
            ],
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          PriceListErrorBanner(mensaje: _error!),
        ],
        if (_confirmacion != null) ...[
          const SizedBox(height: 12),
          _resultado(_confirmacion!),
        ] else if (_preview != null) ...[
          const SizedBox(height: 12),
          ..._vistaPrevia(_preview!),
        ],
      ],
    );
  }

  Widget _resultado(PriceListImportConfirmacion confirmacion) {
    return PriceListSurface(
      accent: AppColors.success,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Importación aplicada',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '${confirmacion.altas} productos agregados · '
            '${confirmacion.cambios} precios actualizados · '
            '${confirmacion.lotes} lotes enviados',
            style: const TextStyle(fontSize: 12.5),
          ),
          const SizedBox(height: 10),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
            ),
            child: const Text('Volver a la lista'),
          ),
        ],
      ),
    );
  }

  List<Widget> _vistaPrevia(PriceListImportPreview preview) {
    if (preview.error != null) {
      return [PriceListErrorBanner(mensaje: preview.error!)];
    }
    final altas = preview.altas;
    final cambios = preview.cambios;
    return [
      PriceListSurface(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Vista previa · ${preview.nombreArchivo}',
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                PriceListChip(
                  label: '${altas.length} altas',
                  icon: Icons.add_circle_outline,
                  color: AppColors.success,
                ),
                PriceListChip(
                  label: '${cambios.length} cambios',
                  icon: Icons.swap_horiz,
                  color: AppColors.info,
                ),
                PriceListChip(
                  label: '${preview.sinCambios} sin cambios',
                  icon: Icons.check,
                  color: AppColors.textSecondary,
                ),
                PriceListChip(
                  label: '${preview.errores.length} errores',
                  icon: Icons.error_outline,
                  color: preview.errores.isEmpty
                      ? AppColors.textSecondary
                      : AppColors.error,
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (preview.errores.isNotEmpty)
              const Text(
                'Las filas con error no bloquean al resto: se importan las '
                'válidas. Descarga el resultado para corregirlas y reimportar.',
                style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
              ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              children: [
                FilledButton.icon(
                  onPressed:
                      preview.puedeConfirmar && !_confirmando ? _confirmar : null,
                  icon: _confirmando
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.save_outlined, size: 16),
                  label: Text(
                    'Confirmar importación (${preview.validas.length})',
                  ),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                  ),
                ),
                if (preview.errores.isNotEmpty)
                  OutlinedButton.icon(
                    onPressed: _descargarErrores,
                    icon: const Icon(Icons.download_outlined, size: 16),
                    label: const Text('Descargar errores'),
                  ),
              ],
            ),
          ],
        ),
      ),
      if (altas.isNotEmpty) ...[
        const SizedBox(height: 12),
        _tabla('Altas (${altas.length})', altas, esCambio: false),
      ],
      if (cambios.isNotEmpty) ...[
        const SizedBox(height: 12),
        _tabla('Cambios (${cambios.length})', cambios, esCambio: true),
      ],
      if (preview.errores.isNotEmpty) ...[
        const SizedBox(height: 12),
        _tablaErrores(preview.errores),
      ],
    ];
  }

  Widget _tabla(
    String titulo,
    List<PriceListImportFila> filas, {
    required bool esCambio,
  }) {
    return PriceListSurface(
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            titulo,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          for (final fila in filas)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  SizedBox(
                    width: 64,
                    child: Text(
                      '#${fila.idProducto}',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      fila.nombre,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  SizedBox(
                    width: 150,
                    child: Text(
                      esCambio && fila.usdAnterior != null
                          ? '${formatoMonto.format(fila.usdAnterior)} → '
                              '${formatoMonto.format(fila.usd)}'
                          : 'USD ${formatoMonto.format(fila.usd)}',
                      textAlign: TextAlign.right,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _tablaErrores(List<PriceListImportError> errores) {
    return PriceListSurface(
      accent: AppColors.error,
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Errores (${errores.length})',
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          for (final error in errores)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 64,
                    child: Text(
                      'F${error.fila ?? '-'}',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.error,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 80,
                    child: Text(
                      error.idTexto ?? '—',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      error.motivo,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
