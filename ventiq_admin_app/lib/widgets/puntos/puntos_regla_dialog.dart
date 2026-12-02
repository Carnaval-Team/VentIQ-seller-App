import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../config/app_colors.dart';
import '../../models/puntos.dart';

/// Lo que el diálogo devuelve; la pantalla es quien llama al servidor.
class ReglaBorrador {
  const ReglaBorrador({
    this.puntosPorUnidad,
    this.puntosFijos,
    this.minimoUnidades,
  });

  final double? puntosPorUnidad;
  final int? puntosFijos;
  final double? minimoUnidades;
}

/// Formulario de una regla de otorgamiento, redactado en lenguaje del negocio.
///
/// El administrador nunca ve `puntos_por_unidad = 0.2`: ve **"1 punto cada 5
/// unidades"**. Es la traducción de `0.2` y evita el error más caro de esta
/// pantalla, que alguien configure 0.2 pensando que son 0.2 puntos por venta.
class PuntosReglaDialog extends StatefulWidget {
  const PuntosReglaDialog({
    super.key,
    required this.nombreProducto,
    this.regla,
  });

  final String nombreProducto;
  final PuntosRegla? regla;

  static Future<ReglaBorrador?> mostrar(
    BuildContext context, {
    required String nombreProducto,
    PuntosRegla? regla,
  }) {
    return showDialog<ReglaBorrador>(
      context: context,
      builder: (_) => PuntosReglaDialog(
        nombreProducto: nombreProducto,
        regla: regla,
      ),
    );
  }

  @override
  State<PuntosReglaDialog> createState() => _PuntosReglaDialogState();
}

class _PuntosReglaDialogState extends State<PuntosReglaDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _puntosController;
  late final TextEditingController _unidadesController;
  late final TextEditingController _minimoController;

  /// `true` = proporcional (1 punto cada N unidades); `false` = puntos fijos.
  late bool _porUnidad;

  @override
  void initState() {
    super.initState();
    final r = widget.regla;

    _porUnidad = r == null || r.puntosFijos == null;

    final (puntos, unidades) = r?.ratioPuntosYUnidades ?? (1, 5);
    _puntosController = TextEditingController(
      text: r == null
          ? '1'
          : (r.puntosFijos?.toString() ?? puntos.toString()),
    );
    _unidadesController = TextEditingController(text: unidades.toString());
    // El mínimo es una CANTIDAD (unidades), no una razón: se muestra tal cual.
    final minimo = r?.minimoUnidades;
    _minimoController = TextEditingController(
      text: minimo == null
          ? ''
          : (minimo == minimo.roundToDouble()
              ? minimo.toInt().toString()
              : minimo.toString()),
    );
  }

  @override
  void dispose() {
    _puntosController.dispose();
    _unidadesController.dispose();
    _minimoController.dispose();
    super.dispose();
  }

  int? _entero(TextEditingController c) => int.tryParse(c.text.trim());

  /// Texto de vista previa: exactamente lo que verá el TPV.
  String get _resumen {
    if (!_porUnidad) {
      final n = _entero(_puntosController) ?? 0;
      return n == 1 ? '1 punto fijo por línea' : '$n puntos fijos por línea';
    }

    final puntos = _entero(_puntosController) ?? 0;
    final unidades = _entero(_unidadesController) ?? 0;
    if (puntos <= 0 || unidades <= 0) return 'Completa los valores';

    if (puntos == 1) {
      return '1 punto cada $unidades ${unidades == 1 ? 'unidad' : 'unidades'}';
    }
    return '$puntos puntos cada $unidades ${unidades == 1 ? 'unidad' : 'unidades'}';
  }

  void _guardar() {
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final puntos = _entero(_puntosController);
    if (puntos == null || puntos <= 0) return;

    final minimo = double.tryParse(_minimoController.text.trim());

    if (!_porUnidad) {
      Navigator.of(context).pop(
        ReglaBorrador(puntosFijos: puntos, minimoUnidades: minimo),
      );
      return;
    }

    final unidades = _entero(_unidadesController);
    if (unidades == null || unidades <= 0) return;

    Navigator.of(context).pop(
      ReglaBorrador(
        puntosPorUnidad: puntos / unidades,
        minimoUnidades: minimo,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final esEdicion = widget.regla != null;

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      title: Text(esEdicion ? 'Editar regla de puntos' : 'Agregar regla de puntos'),
      content: SizedBox(
        width: 460,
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

              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: true, label: Text('Por cantidad')),
                  ButtonSegment(value: false, label: Text('Puntos fijos')),
                ],
                selected: {_porUnidad},
                onSelectionChanged: (v) => setState(() => _porUnidad = v.first),
              ),
              const SizedBox(height: 16),

              if (_porUnidad)
                Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: TextFormField(
                        controller: _puntosController,
                        keyboardType: TextInputType.number,
                        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                        decoration: const InputDecoration(
                          labelText: 'Puntos',
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (_) => setState(() {}),
                        validator: (v) => (int.tryParse(v ?? '') ?? 0) <= 0
                            ? 'Mayor que cero'
                            : null,
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 12),
                      child: Text('cada'),
                    ),
                    Expanded(
                      flex: 3,
                      child: TextFormField(
                        controller: _unidadesController,
                        keyboardType: TextInputType.number,
                        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                        decoration: const InputDecoration(
                          labelText: 'Unidades',
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (_) => setState(() {}),
                        validator: (v) => (int.tryParse(v ?? '') ?? 0) <= 0
                            ? 'Mayor que cero'
                            : null,
                      ),
                    ),
                  ],
                )
              else
                TextFormField(
                  controller: _puntosController,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(
                    labelText: 'Puntos por línea',
                    helperText: 'Se otorgan sin importar cuántas unidades lleve',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() {}),
                  validator: (v) =>
                      (int.tryParse(v ?? '') ?? 0) <= 0 ? 'Mayor que cero' : null,
                ),

              const SizedBox(height: 16),
              TextFormField(
                controller: _minimoController,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Mínimo de unidades (opcional)',
                  helperText:
                      'Si la línea no llega a esta cantidad, no otorga puntos',
                  border: OutlineInputBorder(),
                ),
              ),

              const SizedBox(height: 16),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.promotionDiscountBg,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.info_outline,
                        size: 18, color: AppColors.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _resumen,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          color: AppColors.primary,
                        ),
                      ),
                    ),
                  ],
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
