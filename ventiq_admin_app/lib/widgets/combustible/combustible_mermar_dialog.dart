/// «Mermar»: extracción con motivo «Merma» sobre un isotanque (fase 6).
///
/// Una sola llamada a `fn_combustible_registrar_merma`: crea la extracción que
/// descuenta el stock real y escribe la fila del sub-libro en la misma
/// transacción. El motivo no se elige — el servidor solo admite «Merma», que es
/// el único agregable — así que se muestra en solo lectura para no prometer un
/// campo que la RPC va a rechazar.
library;

import 'package:flutter/material.dart';

import '../../models/combustible.dart';
import '../../screens/compras/compras_widgets.dart';
import '../../services/combustible_service.dart';
import '../../services/fondo_inversion_service.dart';
import '../../utils/combustible_acciones.dart';
import '../../utils/formato_combustible.dart';
import 'combustible_dialogos_comunes.dart';

/// Abre el formulario. Devuelve el `jsonb` de la RPC, o `null` si se canceló.
Future<Map<String, dynamic>?> showCombustibleMermarDialog({
  required BuildContext context,
  required int idTienda,
  required CombustibleProducto producto,
  String? isotanque,
  bool porProducto = false,
}) {
  return showDialog<Map<String, dynamic>>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _CombustibleMermarDialog(
      idTienda: idTienda,
      producto: producto,
      isotanque: isotanque,
      porProducto: porProducto,
    ),
  );
}

class _CombustibleMermarDialog extends StatefulWidget {
  const _CombustibleMermarDialog({
    required this.idTienda,
    required this.producto,
    this.isotanque,
    this.porProducto = false,
  });

  final int idTienda;
  final CombustibleProducto producto;
  final String? isotanque;

  /// La merma se anota en el producto y el servidor elige el isotanque.
  final bool porProducto;

  @override
  State<_CombustibleMermarDialog> createState() =>
      _CombustibleMermarDialogState();
}

class _CombustibleMermarDialogState extends State<_CombustibleMermarDialog> {
  /// Una sola clave por formulario: el reintento tras un rechazo reutiliza la
  /// misma y el servidor no puede duplicar la extracción.
  late final String _claveIdempotencia =
      FondoInversionService().newIdempotencyKey();

  final _cantidadCtrl = TextEditingController();
  final _notaCtrl = TextEditingController();

  String _isotanque = '';
  bool _enviando = false;
  String? _error;
  String? _errorCantidad;

  String get _unidad => unidadCombustibleDe(widget.producto.um);

  @override
  void initState() {
    super.initState();
    final isotanques = widget.producto.isotanques;
    final elegido = (widget.isotanque ?? '').trim();
    if (elegido.isNotEmpty &&
        isotanques.any((i) => i.isotanque == elegido)) {
      _isotanque = elegido;
    } else if (isotanques.isNotEmpty) {
      // El de más existencia: es el que puede soportar la merma.
      final ordenados = [...isotanques]
        ..sort((a, b) => b.existenciaTeorica.compareTo(a.existenciaTeorica));
      _isotanque = ordenados.first.isotanque;
    }
  }

  @override
  void dispose() {
    _cantidadCtrl.dispose();
    _notaCtrl.dispose();
    super.dispose();
  }

  CombustibleIsotanque? get _isoActual {
    for (final isotanque in widget.producto.isotanques) {
      if (isotanque.isotanque == _isotanque) return isotanque;
    }
    return null;
  }

  double get _existenciaTeorica => widget.porProducto
      ? widget.producto.isotanques.fold<double>(
          0,
          (suma, isotanque) => suma + isotanque.existenciaTeorica,
        )
      : (_isoActual?.existenciaTeorica ?? 0);

  String? get _motivoBloqueo {
    if (widget.producto.isotanques.isEmpty) {
      return 'Este combustible todavía no tiene isotanques. Registra una '
          'entrada o asigna la existencia inicial antes de mermar.';
    }
    if (_existenciaTeorica <= 0) {
      return widget.porProducto
          ? 'No queda existencia en los isotanques para atribuir la merma.'
          : 'El isotanque $_isotanque no tiene existencia disponible. Revisa '
              'si falta asignar la existencia inicial.';
    }
    return null;
  }

  Future<void> _enviar() async {
    if (_enviando) return;

    final bloqueo = _motivoBloqueo;
    final errorCantidad =
        bloqueo ??
        validarMermaCombustible(
          _cantidadCtrl.text,
          existenciaTeorica: _existenciaTeorica,
          stockReal: widget.producto.stockReal,
          unidad: _unidad,
        );

    setState(() {
      _errorCantidad = errorCantidad;
      if (errorCantidad != null) _error = null;
    });
    if (errorCantidad != null) return;

    setState(() {
      _enviando = true;
      _error = null;
    });

    try {
      final resultado = await CombustibleService.registrarMerma(
        idTienda: widget.idTienda,
        idProducto: widget.producto.idProducto,
        isotanque: widget.porProducto ? null : _isotanque,
        cantidad: cantidadDeTextoCombustible(_cantidadCtrl.text)!,
        nota: _notaCtrl.text,
        idempotencyKey: _claveIdempotencia,
        unidad: _unidad,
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
    final bloqueo = _motivoBloqueo;
    final iso = _isoActual;
    final puedeEnviar = bloqueo == null;

    return AlertDialog(
      title: Text('Mermar · ${widget.producto.producto}'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: combustibleAnchoFormulario),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_error != null) combustibleError(_error!),
              if (widget.porProducto)
                avisoCompras(
                  'Se anota en ${widget.producto.producto} y se atribuye al '
                  'isotanque que se está consumiendo, por orden de llegada, '
                  'igual que las ventas.',
                )
              else if (widget.producto.isotanques.length <= 1)
                datoSoloLecturaCombustible('Isotanque', _isotanque)
              else
                DropdownButtonFormField<String>(
                  initialValue: _isotanque,
                  isExpanded: true,
                  decoration: combustibleCampo(etiqueta: 'Isotanque'),
                  items: [
                    for (final isotanque in widget.producto.isotanques)
                      DropdownMenuItem<String>(
                        value: isotanque.isotanque,
                        child: Text(
                          isotanque.isotanque,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: _enviando
                      ? null
                      : (valor) => setState(() {
                          _isotanque = valor ?? _isotanque;
                          _errorCantidad = null;
                        }),
                ),
              const SizedBox(height: 12),
              if (iso != null)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: cifraCompra(
                        'Existencia teórica',
                        formatearCantidadCombustible(
                          widget.porProducto
                              ? _existenciaTeorica
                              : iso.existenciaTeorica,
                          _unidad,
                        ),
                        helper: widget.porProducto
                            ? 'Lo que queda entre todos los isotanques, después de las ventas.'
                            : 'Lo que el sub-libro dice que hay en el tanque.',
                      ),
                    ),
                    Expanded(
                      child: cifraCompra(
                        'Stock real en almacenes',
                        formatearCantidadCombustible(
                          widget.producto.stockReal,
                          _unidad,
                        ),
                        helper: 'Lo que el inventario dice que hay.',
                      ),
                    ),
                  ],
                ),
              if (bloqueo != null) ...[
                const SizedBox(height: 12),
                avisoCompras(
                  bloqueo,
                  icono: Icons.warning_amber_rounded,
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _cantidadCtrl,
                enabled: !_enviando && puedeEnviar,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: combustibleCampo(
                  etiqueta: 'Cantidad a retirar',
                  sufijo: _unidad,
                  error: _errorCantidad,
                ),
                onChanged: (_) {
                  if (_errorCantidad != null) {
                    setState(() => _errorCantidad = null);
                  }
                },
              ),
              const SizedBox(height: 12),
              datoSoloLecturaCombustible(
                'Motivo',
                motivoMermaCombustible,
                ayuda: 'Es el único motivo que se puede sumar en los reportes.',
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _notaCtrl,
                enabled: !_enviando,
                maxLines: 2,
                decoration: combustibleCampo(
                  etiqueta: 'Nota (opcional)',
                  ayuda: 'Se verá en el detalle del isotanque.',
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
          etiqueta: 'Registrar merma',
          onPressed: puedeEnviar ? _enviar : null,
          enCurso: _enviando,
        ),
      ],
    );
  }
}