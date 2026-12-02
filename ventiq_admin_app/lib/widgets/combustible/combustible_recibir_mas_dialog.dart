/// «Recibir más»: entrada libre de combustible en un isotanque (fase 6).
///
/// Una sola llamada a `fn_combustible_recibir_mas`, que crea la recepción,
/// contabiliza el stock y escribe la fila del isotanque en la misma transacción.
/// La RPC no acepta fecha, así que el formulario no la pide (la entrada queda
/// con la fecha del registro).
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
///
/// [isotanqueInicial] prefija el campo (y marca su chip) cuando la acción viene
/// de la card de un isotanque concreto: la entrada es de ese tanque.
Future<Map<String, dynamic>?> showCombustibleRecibirMasDialog({
  required BuildContext context,
  required int idTienda,
  required CombustibleProducto producto,
  String? isotanqueInicial,
}) {
  return showDialog<Map<String, dynamic>>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _CombustibleRecibirMasDialog(
      idTienda: idTienda,
      producto: producto,
      isotanqueInicial: isotanqueInicial,
    ),
  );
}

class _CombustibleRecibirMasDialog extends StatefulWidget {
  const _CombustibleRecibirMasDialog({
    required this.idTienda,
    required this.producto,
    this.isotanqueInicial,
  });

  final int idTienda;
  final CombustibleProducto producto;
  final String? isotanqueInicial;

  @override
  State<_CombustibleRecibirMasDialog> createState() =>
      _CombustibleRecibirMasDialogState();
}

class _CombustibleRecibirMasDialogState
    extends State<_CombustibleRecibirMasDialog> {
  /// Una sola clave por formulario: reintentar después de un error reutiliza la
  /// misma y el servidor responde con `idempotent_replay` en vez de duplicar.
  late final String _claveIdempotencia = FondoInversionService()
      .newIdempotencyKey();

  final _isotanqueCtrl = TextEditingController();
  final _cantidadCtrl = TextEditingController();
  final _precioCtrl = TextEditingController();
  final _notaCtrl = TextEditingController();

  List<UbicacionCombustible> _ubicaciones = const [];
  bool _cargandoUbicaciones = true;
  String? _errorUbicaciones;

  /// `0` = automática (el servidor elige la zona con más existencia).
  int _idUbicacion = 0;

  bool _enviando = false;
  String? _error;
  String? _errorIsotanque;
  String? _errorCantidad;
  String? _errorPrecio;

  String get _unidad => unidadCombustibleDe(widget.producto.um);

  @override
  void initState() {
    super.initState();
    final inicial = (widget.isotanqueInicial ?? '').trim();
    final isotanques = widget.producto.isotanques;
    if (inicial.isNotEmpty) {
      // La acción viene de la card de ese isotanque: se escribe tal cual para
      // que su chip también quede marcado.
      _isotanqueCtrl.text = inicial;
    } else if (isotanques.length == 1) {
      _isotanqueCtrl.text = isotanques.first.isotanque;
    }
    if (widget.producto.precioPromedio > 0) {
      // Sin separador de miles: es un valor que se vuelve a enviar tal cual.
      _precioCtrl.text = widget.producto.precioPromedio.toStringAsFixed(2);
    }
    _cargarUbicaciones();
  }

  @override
  void dispose() {
    _isotanqueCtrl.dispose();
    _cantidadCtrl.dispose();
    _precioCtrl.dispose();
    _notaCtrl.dispose();
    super.dispose();
  }

  Future<void> _cargarUbicaciones() async {
    try {
      final ubicaciones = await CombustibleService.ubicaciones(
        idTienda: widget.idTienda,
      );
      if (!mounted) return;
      setState(() {
        _ubicaciones = ubicaciones;
        _cargandoUbicaciones = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _cargandoUbicaciones = false;
        _errorUbicaciones = mensajeErrorCombustible(e.toString());
      });
    }
  }

  Future<void> _enviar() async {
    if (_enviando) return;

    final isotanque = _isotanqueCtrl.text.trim();
    final errorIsotanque = isotanque.isEmpty ? 'Indica el isotanque.' : null;
    final errorCantidad = validarCantidadCombustible(
      _cantidadCtrl.text,
      unidad: _unidad,
    );

    double? precio;
    String? errorPrecio;
    final precioTexto = _precioCtrl.text.trim();
    if (precioTexto.isNotEmpty) {
      precio = cantidadDeTextoCombustible(precioTexto);
      if (precio == null) {
        errorPrecio = 'Escribe un precio válido (solo números).';
      } else if (precio < 0) {
        errorPrecio = 'El precio no puede ser negativo.';
      }
    }

    final hayError =
        errorIsotanque != null || errorCantidad != null || errorPrecio != null;
    setState(() {
      _errorIsotanque = errorIsotanque;
      _errorCantidad = errorCantidad;
      _errorPrecio = errorPrecio;
      if (hayError) _error = null;
    });
    if (hayError) return;

    setState(() {
      _enviando = true;
      _error = null;
    });

    try {
      final resultado = await CombustibleService.recibirMas(
        idTienda: widget.idTienda,
        idProducto: widget.producto.idProducto,
        isotanque: isotanque,
        cantidad: cantidadDeTextoCombustible(_cantidadCtrl.text)!,
        precioUnitario: precio,
        idUbicacion: _idUbicacion == 0 ? null : _idUbicacion,
        nota: _notaCtrl.text,
        idempotencyKey: _claveIdempotencia,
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
      title: Text('Recibir más · ${widget.producto.producto}'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: combustibleAnchoFormulario),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_error != null) combustibleError(_error!),
              TextField(
                controller: _isotanqueCtrl,
                enabled: !_enviando,
                textCapitalization: TextCapitalization.characters,
                decoration: combustibleCampo(
                  etiqueta: 'Isotanque',
                  ayuda: 'Ej. T-01, tanque norte',
                  error: _errorIsotanque,
                ),
                onChanged: (_) {
                  if (_errorIsotanque != null) {
                    setState(() => _errorIsotanque = null);
                  } else {
                    setState(() {});
                  }
                },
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
                controller: _precioCtrl,
                enabled: !_enviando,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: combustibleCampo(
                  etiqueta: 'Precio unitario (opcional)',
                  sufijo: monedaValorCombustible,
                  ayuda: widget.producto.precioPromedio > 0
                      ? 'Costo promedio actual: '
                            '${formatearValorCombustible(widget.producto.precioPromedio)}. '
                            'Se guarda en la línea de la recepción.'
                      : 'Se guarda en la línea de la recepción. No cambia el '
                            'costo promedio del producto por sí solo.',
                  error: _errorPrecio,
                ),
                onChanged: (_) {
                  if (_errorPrecio != null) {
                    setState(() => _errorPrecio = null);
                  }
                },
              ),
              const SizedBox(height: 12),
              _campoUbicacion(),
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
          etiqueta: 'Registrar entrada',
          onPressed: _enviar,
          enCurso: _enviando,
        ),
      ],
    );
  }

  Widget _campoUbicacion() {
    if (_cargandoUbicaciones) {
      return const LinearProgressIndicator(minHeight: 2);
    }
    if (_errorUbicaciones != null) {
      return avisoCompras(
        'No se pudieron cargar las zonas de almacén. Se usará la zona con más '
        'existencia del producto.',
        icono: Icons.info_outline,
      );
    }
    if (_ubicaciones.isEmpty) {
      return avisoCompras(
        'Esta tienda no tiene zonas de almacén configuradas.',
        icono: Icons.warning_amber_rounded,
      );
    }
    return DropdownButtonFormField<int>(
      initialValue: _idUbicacion,
      isExpanded: true,
      decoration: combustibleCampo(
        etiqueta: 'Zona de almacén',
        ayuda:
            'Si no eliges, el sistema usa la zona con más existencia del '
            'producto y, si no hay ninguna, la primera del almacén.',
      ),
      items: [
        const DropdownMenuItem<int>(
          value: 0,
          child: Text('Automática (la zona con más existencia)'),
        ),
        for (final ubicacion in _ubicaciones)
          DropdownMenuItem<int>(
            value: ubicacion.id,
            child: Text(ubicacion.etiqueta, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: _enviando
          ? null
          : (valor) => setState(() => _idUbicacion = valor ?? 0),
    );
  }
}
