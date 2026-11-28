/// «Existencia inicial»: atribuye al isotanque el stock que ya existe (fase 6).
///
/// Es la salida al descuadre de una tienda que ya vendía combustible antes de
/// tener sub-libro: la RPC NO mueve inventario, solo escribe una fila `inicial`
/// para que el histórico quede atribuido a un tanque. Una sola vez por
/// `(tienda, producto, isotanque)`; después se corrige con merma o ajuste.
library;

import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../models/combustible.dart';
import '../../screens/compras/compras_widgets.dart';
import '../../services/combustible_service.dart';
import '../../utils/combustible_acciones.dart';
import '../../utils/formato_combustible.dart';
import 'combustible_dialogos_comunes.dart';

/// Abre el formulario. Devuelve el `jsonb` de la RPC, o `null` si se canceló.
Future<Map<String, dynamic>?> showCombustibleInicialDialog({
  required BuildContext context,
  required int idTienda,
  required CombustibleProducto producto,
}) {
  return showDialog<Map<String, dynamic>>(
    context: context,
    barrierDismissible: false,
    builder: (_) =>
        _CombustibleInicialDialog(idTienda: idTienda, producto: producto),
  );
}

class _CombustibleInicialDialog extends StatefulWidget {
  const _CombustibleInicialDialog({
    required this.idTienda,
    required this.producto,
  });

  final int idTienda;
  final CombustibleProducto producto;

  @override
  State<_CombustibleInicialDialog> createState() =>
      _CombustibleInicialDialogState();
}

class _CombustibleInicialDialogState extends State<_CombustibleInicialDialog> {
  final _isotanqueCtrl = TextEditingController();
  final _cantidadCtrl = TextEditingController();
  final _notaCtrl = TextEditingController();

  /// La RPC de la inicial no recibe clave de idempotencia: el candado es el
  /// índice único `(tienda, producto, isotanque)` del sub-libro con el error
  /// `INICIAL_YA_ASIGNADA`, así que el formulario no inventa una.
  bool _enviando = false;
  String? _error;
  String? _errorIsotanque;
  String? _errorCantidad;

  String get _unidad => unidadCombustibleDe(widget.producto.um);

  @override
  void initState() {
    super.initState();
    final isotanques = widget.producto.isotanques;
    if (isotanques.length == 1) {
      _isotanqueCtrl.text = isotanques.first.isotanque;
    }
    // Por defecto, todo el stock real sin atribuir.
    final stock = widget.producto.stockReal;
    _cantidadCtrl.text = stock == stock.roundToDouble()
        ? stock.toStringAsFixed(0)
        : stock.toString();
  }

  @override
  void dispose() {
    _isotanqueCtrl.dispose();
    _cantidadCtrl.dispose();
    _notaCtrl.dispose();
    super.dispose();
  }

  Future<void> _enviar() async {
    if (_enviando) return;

    final isotanque = _isotanqueCtrl.text.trim();
    final errorIsotanque = isotanque.isEmpty ? 'Indica el isotanque.' : null;
    final errorCantidad = validarCantidadCombustible(
      _cantidadCtrl.text,
      unidad: _unidad,
    );

    final hayError = errorIsotanque != null || errorCantidad != null;
    setState(() {
      _errorIsotanque = errorIsotanque;
      _errorCantidad = errorCantidad;
      if (hayError) _error = null;
    });
    if (hayError) return;

    setState(() {
      _enviando = true;
      _error = null;
    });

    try {
      final resultado = await CombustibleService.asignarInicial(
        idTienda: widget.idTienda,
        idProducto: widget.producto.idProducto,
        isotanque: isotanque,
        cantidad: cantidadDeTextoCombustible(_cantidadCtrl.text)!,
        nota: _notaCtrl.text,
      );
      if (!mounted) return;
      Navigator.of(context).pop(resultado);
    } on CombustibleException catch (e) {
      if (!mounted) return;
      setState(() {
        _enviando = false;
        _error = e.mensaje;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Existencia inicial · ${widget.producto.producto}'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: combustibleAnchoFormulario),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_error != null) combustibleError(_error!),
              avisoCompras(
                'Atribuye al isotanque el stock que ya está en el almacén. No '
                'mueve inventario: solo hace que el histórico cuadre.',
                icono: Icons.info_outline,
                color: AppColors.info,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _isotanqueCtrl,
                enabled: !_enviando,
                textCapitalization: TextCapitalization.characters,
                decoration: combustibleCampo(
                  etiqueta: 'Isotanque',
                  ayuda: 'El mismo nombre que usarás en las siguientes entradas.',
                  error: _errorIsotanque,
                ),
                onChanged: (_) => setState(() => _errorIsotanque = null),
              ),
              if (widget.producto.isotanques.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final isotanque in widget.producto.isotanques)
                      ChoiceChip(
                        label: Text(
                          isotanque.isotanque,
                          style: const TextStyle(fontSize: 12),
                        ),
                        selected:
                            _isotanqueCtrl.text.trim().toUpperCase() ==
                            isotanque.isotanque.trim().toUpperCase(),
                        onSelected: _enviando
                            ? null
                            : (_) => setState(() {
                                _isotanqueCtrl.text = isotanque.isotanque;
                                _errorIsotanque = null;
                              }),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _cantidadCtrl,
                enabled: !_enviando,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: combustibleCampo(
                  etiqueta: 'Cantidad',
                  sufijo: _unidad,
                  ayuda: 'Stock real sin atribuir: '
                      '${formatearCantidadCombustible(widget.producto.stockReal, _unidad)}',
                  error: _errorCantidad,
                ),
                onChanged: (_) {
                  if (_errorCantidad != null) {
                    setState(() => _errorCantidad = null);
                  }
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _notaCtrl,
                enabled: !_enviando,
                maxLines: 2,
                decoration: combustibleCampo(
                  etiqueta: 'Nota (opcional)',
                  ayuda: 'Por ejemplo: conteo inicial del tanque al empezar a '
                      'controlarlo.',
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _enviando ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        combustibleBotonConfirmar(
          etiqueta: 'Asignar existencia',
          onPressed: _enviar,
          enCurso: _enviando,
        ),
      ],
    );
  }
}