import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../services/gastos_service.dart';
import '../../utils/gastos_utils.dart';

/// Pide el motivo y anula el gasto. El dinero vuelve a su origen y el registro
/// se conserva en el historial (D7/P6). Un gasto nunca se borra.
class GastosAnularDialog extends StatefulWidget {
  final int idGasto;
  final String descripcion;

  const GastosAnularDialog({
    super.key,
    required this.idGasto,
    required this.descripcion,
  });

  @override
  State<GastosAnularDialog> createState() => _GastosAnularDialogState();
}

class _GastosAnularDialogState extends State<GastosAnularDialog> {
  final _service = GastosService();
  final _motivo = TextEditingController();
  bool _guardando = false;
  String? _error;

  @override
  void dispose() {
    _motivo.dispose();
    super.dispose();
  }

  Future<void> _anular() async {
    if (_guardando) return;
    final error = validarMotivoAnulacion(_motivo.text);
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    setState(() {
      _error = null;
      _guardando = true;
    });
    try {
      await _service.anular(
        idGasto: widget.idGasto,
        motivo: _motivo.text.trim(),
      );
      if (!mounted) return;
      Navigator.pop(context, true);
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
      title: const Text('Anular gasto'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Se anulará «${widget.descripcion}». El registro se conserva en '
              'el historial y, si el dinero salió de una cuenta, se devuelve '
              'a su origen.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _motivo,
              autofocus: true,
              maxLines: 2,
              decoration: InputDecoration(
                labelText: 'Motivo de la anulación',
                border: const OutlineInputBorder(),
                errorText: _error,
              ),
            ),
            if (_error != null && _motivo.text.trim().length >= 3) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: const TextStyle(color: AppColors.error, fontSize: 12),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _guardando ? null : () => Navigator.pop(context, false),
          child: const Text('Cancelar'),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(backgroundColor: AppColors.error),
          onPressed: _guardando ? null : _anular,
          child: _guardando
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text(
                  'Anular',
                  style: TextStyle(color: Colors.white),
                ),
        ),
      ],
    );
  }
}
