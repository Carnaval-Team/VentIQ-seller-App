import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../config/app_colors.dart';
import '../../models/puntos.dart';

/// Lo que devuelve el diálogo de canje; la pantalla llama al servidor.
class PrecioBorrador {
  const PrecioBorrador({required this.puntosRequeridos, this.maxPorClienteDia});

  final int puntosRequeridos;
  final int? maxPorClienteDia;
}

/// Precio de canje de un producto: cuántos puntos cuesta entero.
///
/// No hay campo de porcentaje ni de pago mixto porque la decisión de negocio es
/// todo-o-nada: o se paga con puntos, o se paga con dinero.
class PuntosPrecioDialog extends StatefulWidget {
  const PuntosPrecioDialog({
    super.key,
    required this.nombreProducto,
    this.precio,
  });

  final String nombreProducto;
  final PuntosPrecio? precio;

  static Future<PrecioBorrador?> mostrar(
    BuildContext context, {
    required String nombreProducto,
    PuntosPrecio? precio,
  }) {
    return showDialog<PrecioBorrador>(
      context: context,
      builder: (_) => PuntosPrecioDialog(
        nombreProducto: nombreProducto,
        precio: precio,
      ),
    );
  }

  @override
  State<PuntosPrecioDialog> createState() => _PuntosPrecioDialogState();
}

class _PuntosPrecioDialogState extends State<PuntosPrecioDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _puntos;
  late final TextEditingController _maximo;

  @override
  void initState() {
    super.initState();
    _puntos = TextEditingController(
      text: widget.precio?.puntosRequeridos.toString() ?? '',
    );
    _maximo = TextEditingController(
      text: widget.precio?.maxPorClienteDia?.toString() ?? '',
    );
  }

  @override
  void dispose() {
    _puntos.dispose();
    _maximo.dispose();
    super.dispose();
  }

  void _guardar() {
    if (!(_formKey.currentState?.validate() ?? false)) return;

    Navigator.of(context).pop(
      PrecioBorrador(
        puntosRequeridos: int.parse(_puntos.text.trim()),
        maxPorClienteDia: int.tryParse(_maximo.text.trim()),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      title: Text(
        widget.precio == null
            ? 'Agregar precio en puntos'
            : 'Editar precio en puntos',
      ),
      content: SizedBox(
        width: 420,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.nombreProducto,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _puntos,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(
                  labelText: 'Puntos requeridos',
                  border: OutlineInputBorder(),
                ),
                validator: (v) =>
                    (int.tryParse(v ?? '') ?? 0) <= 0 ? 'Mayor que cero' : null,
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _maximo,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(
                  labelText: 'Máximo por cliente al día (opcional)',
                  helperText: 'Frena el canje repetido del mismo cliente',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.promotionChargeBg,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text(
                  'El producto se paga ENTERO con puntos. No hay pago mixto: '
                  'o puntos o dinero.',
                  style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _guardar,
          style: FilledButton.styleFrom(backgroundColor: AppColors.primary),
          child: const Text('Guardar'),
        ),
      ],
    );
  }
}
