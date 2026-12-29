import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../services/gastos_service.dart';
import '../../utils/gastos_utils.dart';

/// Clasifica una o varias salidas de caja. La sugerencia solo rellena el
/// formulario: el usuario debe confirmar (el servidor nunca clasifica solo).
class SalidaClasificarDialog extends StatefulWidget {
  final int idTienda;
  final List<int> ids;
  final List<Map<String, dynamic>> subcategorias;
  final String? clasificacionInicial;
  final int? idSubcategoriaInicial;
  final String? notaInicial;
  final String? sugerenciaTexto;

  const SalidaClasificarDialog({
    super.key,
    required this.idTienda,
    required this.ids,
    required this.subcategorias,
    this.clasificacionInicial,
    this.idSubcategoriaInicial,
    this.notaInicial,
    this.sugerenciaTexto,
  });

  @override
  State<SalidaClasificarDialog> createState() => _SalidaClasificarDialogState();
}

class _SalidaClasificarDialogState extends State<SalidaClasificarDialog> {
  static const _opciones = [
    'gasto',
    'traslado',
    'divisa',
    'mercancia',
    'ajuste_cobro',
    'otro',
  ];

  final _service = GastosService();
  final _nota = TextEditingController();
  String? _clasificacion;
  int? _idSubcategoria;
  bool _guardando = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final inicial = widget.clasificacionInicial;
    _clasificacion = _opciones.contains(inicial) ? inicial : null;
    _idSubcategoria = widget.idSubcategoriaInicial;
    _nota.text = widget.notaInicial ?? '';
  }

  @override
  void dispose() {
    _nota.dispose();
    super.dispose();
  }

  Future<void> _confirmar() async {
    if (_guardando) return;
    final clasificacion = _clasificacion;
    if (clasificacion == null) {
      setState(() => _error = 'Seleccione la clasificación');
      return;
    }
    if (clasificacion == 'gasto' && _idSubcategoria == null) {
      setState(() => _error = 'Seleccione la subcategoría del gasto');
      return;
    }
    final nota = _nota.text.trim();
    if (clasificacion == 'otro' && nota.isEmpty) {
      setState(() => _error = 'Explique en la nota qué fue esta salida');
      return;
    }
    setState(() {
      _error = null;
      _guardando = true;
    });
    try {
      final r = await _service.clasificarEgresos(
        idTienda: widget.idTienda,
        ids: widget.ids,
        clasificacion: clasificacion,
        idSubcategoria: clasificacion == 'gasto' ? _idSubcategoria : null,
        nota: nota.isEmpty ? null : nota,
      );
      if (!mounted) return;
      Navigator.pop(context, r);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _guardando = false;
        _error = errorGastos(e).mensaje;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final subs = widget.subcategorias
        .where((s) => s['sale_dinero'] != false)
        .toList(growable: false);
    final subValor = subs.any(
      (s) => (s['id'] as num?)?.toInt() == _idSubcategoria,
    )
        ? _idSubcategoria
        : null;
    return AlertDialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.border),
      ),
      titleTextStyle: const TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w700,
        color: AppColors.textPrimary,
      ),
      title: Text(
        widget.ids.length == 1
            ? 'Clasificar salida de caja'
            : 'Clasificar ${widget.ids.length} salidas de caja',
      ),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.sugerenciaTexto != null &&
                  widget.sugerenciaTexto!.isNotEmpty) ...[
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.info.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'Sugerencia según el motivo: ${widget.sugerenciaTexto}. '
                    'Revise y confirme; la app no clasifica sola.',
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (_error != null) ...[
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.error.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: AppColors.error.withOpacity(0.35),
                    ),
                  ),
                  child: Text(_error!),
                ),
                const SizedBox(height: 12),
              ],
              DropdownButtonFormField<String>(
                value: _clasificacion,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: '¿Qué es esta salida?',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: _opciones
                    .map(
                      (c) => DropdownMenuItem(
                        value: c,
                        child: Text(etiquetaClasificacionSalida(c)),
                      ),
                    )
                    .toList(),
                onChanged: _guardando
                    ? null
                    : (v) => setState(() {
                      _clasificacion = v;
                      _error = null;
                    }),
              ),
              if (_clasificacion == 'gasto') ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<int>(
                  value: subValor,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Subcategoría',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: subs
                      .map(
                        (s) => DropdownMenuItem<int>(
                          value: (s['id'] as num).toInt(),
                          child: Text(
                            _etiquetaSubcategoria(s),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: _guardando
                      ? null
                      : (v) => setState(() {
                        _idSubcategoria = v;
                        _error = null;
                      }),
                ),
                if (_avisoSubcategoria(subs) != null) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.orange.withOpacity(0.10),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      _avisoSubcategoria(subs)!,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _nota,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText: _clasificacion == 'otro'
                      ? 'Nota (obligatoria)'
                      : 'Nota (opcional)',
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _guardando ? null : () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        ElevatedButton(
          onPressed: _guardando ? null : _confirmar,
          child: _guardando
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Confirmar'),
        ),
      ],
    );
  }

  String _etiquetaSubcategoria(Map<String, dynamic> s) {
    final cat = s['app_nom_categoria_gasto'];
    final catNombre = cat is Map ? (cat['denominacion'] ?? '').toString() : '';
    final sub = (s['denominacion'] ?? '').toString();
    return catNombre.isEmpty ? sub : '$catNombre · $sub';
  }

  String? _avisoSubcategoria(List<Map<String, dynamic>> subs) {
    for (final s in subs) {
      if ((s['id'] as num?)?.toInt() == _idSubcategoria) {
        final aviso = s['aviso']?.toString();
        return (aviso ?? '').trim().isEmpty ? null : aviso;
      }
    }
    return null;
  }
}
