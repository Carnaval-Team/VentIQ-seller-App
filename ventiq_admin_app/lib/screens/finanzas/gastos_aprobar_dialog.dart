import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../services/gastos_service.dart';
import '../../utils/gastos_utils.dart';

/// Aprueba o rechaza un gasto pendiente desde la pantalla de Gastos.
/// La autorización real la comprueba el servidor (dueño o superadmin).
class GastosAprobarDialog extends StatefulWidget {
  final int idAprobacion;
  final String descripcion;
  final num? montoCup;
  final bool aprobar;

  const GastosAprobarDialog({
    super.key,
    required this.idAprobacion,
    required this.descripcion,
    required this.montoCup,
    required this.aprobar,
  });

  @override
  State<GastosAprobarDialog> createState() => _GastosAprobarDialogState();
}

class _GastosAprobarDialogState extends State<GastosAprobarDialog> {
  final _service = GastosService();
  final _motivo = TextEditingController();
  bool _guardando = false;
  String? _error;

  @override
  void dispose() {
    _motivo.dispose();
    super.dispose();
  }

  Future<void> _confirmar() async {
    if (_guardando) return;
    final texto = _motivo.text.trim();
    if (!widget.aprobar) {
      final error = validarMotivoAnulacion(texto);
      if (error != null) {
        setState(() => _error = error);
        return;
      }
    }
    setState(() {
      _guardando = true;
      _error = null;
    });
    try {
      await _service.resolverAprobacion(
        idAprobacion: widget.idAprobacion,
        estado: widget.aprobar ? 2 : 3,
        motivo: widget.aprobar
            ? (texto.isEmpty ? 'Aprobado desde Gastos' : texto)
            : texto,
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
    final aprobar = widget.aprobar;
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
      title: Text(aprobar ? 'Aprobar gasto' : 'Rechazar gasto'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.descripcion,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            if (widget.montoCup != null) ...[
              const SizedBox(height: 4),
              Text(
                'Equivalente en CUP: ${formatoMonto(widget.montoCup, 'CUP')}',
              ),
            ],
            const SizedBox(height: 10),
            Text(
              aprobar
                  ? 'Se comprobará el saldo de la cuenta y se descontará si '
                      'corresponde. Si el gasto venía de un egreso del TPV o de '
                      'un movimiento del Fondo, el dinero ya salió y no se '
                      'volverá a mover.'
                  : 'El gasto quedará anulado. Si venía de un egreso del TPV o '
                      'de un movimiento del Fondo, volverá a la bandeja sin '
                      'mover dinero.',
              style: TextStyle(fontSize: 13, color: Colors.grey.shade800),
            ),
            const SizedBox(height: 12),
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
              const SizedBox(height: 10),
            ],
            TextField(
              controller: _motivo,
              enabled: !_guardando,
              maxLines: 2,
              autofocus: !aprobar,
              decoration: InputDecoration(
                labelText: aprobar
                    ? 'Nota (opcional)'
                    : 'Motivo del rechazo (obligatorio)',
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _guardando ? null : () => Navigator.pop(context, false),
          child: const Text('Cancelar'),
        ),
        ElevatedButton(
          style: aprobar
              ? null
              : ElevatedButton.styleFrom(backgroundColor: AppColors.error),
          onPressed: _guardando ? null : _confirmar,
          child: _guardando
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(
                  aprobar ? 'Aprobar' : 'Rechazar',
                  style: aprobar ? null : const TextStyle(color: Colors.white),
                ),
        ),
      ],
    );
  }
}
