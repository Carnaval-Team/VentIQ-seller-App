import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../services/gastos_service.dart';
import '../../utils/gastos_utils.dart';

/// Alta y edición de un gasto. En edición solo se envían los campos editables
/// (P7: importe, moneda, cuenta y fecha no se cambian, se anula y se registra).
class GastoFormDialog extends StatefulWidget {
  final int idTienda;
  final List<Map<String, dynamic>> subcategorias;
  final List<Map<String, dynamic>> cuentas;
  final List<String> monedas;
  final List<Map<String, dynamic>> centros;
  final Map<String, dynamic>? gasto;

  const GastoFormDialog({
    super.key,
    required this.idTienda,
    required this.subcategorias,
    required this.cuentas,
    required this.monedas,
    required this.centros,
    this.gasto,
  });

  @override
  State<GastoFormDialog> createState() => _GastoFormDialogState();
}

Future<bool> mostrarGastoFormDialog(
  BuildContext context, {
  required int idTienda,
  required List<Map<String, dynamic>> subcategorias,
  required List<Map<String, dynamic>> cuentas,
  required List<String> monedas,
  required List<Map<String, dynamic>> centros,
  Map<String, dynamic>? gasto,
}) async {
  final r = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => GastoFormDialog(
      idTienda: idTienda,
      subcategorias: subcategorias,
      cuentas: cuentas,
      monedas: monedas,
      centros: centros,
      gasto: gasto,
    ),
  );
  return r == true;
}

class _GastoFormDialogState extends State<GastoFormDialog> {
  final _service = GastosService();
  final _descripcion = TextEditingController();
  final _monto = TextEditingController();
  final _beneficiario = TextEditingController();
  final _comprobante = TextEditingController();

  late final String _clientUuid;
  int? _idSubcategoria;
  String? _naturaleza;
  String? _funcion;
  String? _relacion;
  String? _comportamiento;
  String? _origen;
  String? _moneda;
  int? _idCuenta;
  int? _idMedioPago;
  String? _inversor;
  int? _centroId;
  late DateTime _fecha;
  bool _confirmaInversor = false;
  bool _guardando = false;
  String? _error;

  bool get _esEdicion => widget.gasto != null;

  @override
  void initState() {
    super.initState();
    _clientUuid = _service.nuevoUuid();
    final g = widget.gasto;
    if (g == null) {
      _fecha = soloFecha(DateTime.now());
      _moneda = widget.monedas.contains('CUP')
          ? 'CUP'
          : (widget.monedas.isEmpty ? null : widget.monedas.first);
      return;
    }
    _descripcion.text = (g['descripcion'] ?? '').toString();
    _beneficiario.text = (g['beneficiario'] ?? '').toString();
    _comprobante.text = (g['comprobante'] ?? '').toString();
    _monto.text = (g['monto'] ?? '').toString();
    _idSubcategoria = (g['id_subcategoria_gasto'] as num?)?.toInt();
    _naturaleza = g['naturaleza']?.toString();
    _funcion = g['funcion']?.toString();
    _relacion = g['relacion_operacion']?.toString();
    _comportamiento = g['comportamiento']?.toString();
    _origen = g['origen_dinero']?.toString();
    _moneda = g['moneda']?.toString();
    _idCuenta =
        (g['id_banco'] as num?)?.toInt() ??
        (g['id_cuenta_fdi'] as num?)?.toInt();
    _idMedioPago = (g['id_medio_pago'] as num?)?.toInt();
    _centroId = (g['id_centro_costo'] as num?)?.toInt();
    _fecha =
        DateTime.tryParse((g['fecha'] ?? '').toString()) ??
        soloFecha(DateTime.now());
  }

  @override
  void dispose() {
    _descripcion.dispose();
    _monto.dispose();
    _beneficiario.dispose();
    _comprobante.dispose();
    super.dispose();
  }

  Map<String, dynamic>? get _subSeleccionada {
    for (final s in widget.subcategorias) {
      if ((s['id'] as num?)?.toInt() == _idSubcategoria) {
        return s;
      }
    }
    return null;
  }

  List<Map<String, dynamic>> get _subcategoriasDisponibles {
    if (!_esEdicion) return widget.subcategorias;
    final origenSinSalida = _origen == 'sin_salida';
    return widget.subcategorias
        .where(
          (s) => (s['sale_dinero'] ?? true) != origenSinSalida,
        )
        .toList(growable: false);
  }

  List<String> get _origenesDisponibles {
    if (_esEdicion) {
      return _origen == null ? const [] : [_origen!];
    }
    final sub = _subSeleccionada;
    if (sub == null) return const [];
    if (sub['sale_dinero'] == false) return const ['sin_salida'];
    final origenes = <String>[];
    if (widget.cuentas.any((c) => c['origen'] == 'fondo_caja')) {
      origenes.add('fondo_caja');
    }
    if (widget.cuentas.any((c) => c['origen'] == 'fondo_inversion')) {
      origenes.add('fondo_inversion');
    }
    return origenes;
  }

  List<Map<String, dynamic>> get _cuentasDisponibles {
    if (_origen == null || _origen == 'sin_salida') return const [];
    return widget.cuentas
        .where((c) => c['origen'] == _origen)
        .toList(growable: false);
  }

  Map<String, dynamic>? get _cuentaSeleccionada {
    for (final c in _cuentasDisponibles) {
      if ((c['id_cuenta'] as num?)?.toInt() == _idCuenta) return c;
    }
    return null;
  }

  void _alCambiarSubcategoria(int? id) {
    final sub = id == null
        ? null
        : widget.subcategorias.firstWhere(
            (s) => (s['id'] as num?)?.toInt() == id,
          );
    setState(() {
      _error = null;
      _idSubcategoria = id;
      if (sub == null) return;
      final dims = dimensionesDeSubcategoria(sub);
      _naturaleza = dims['naturaleza']?.toString();
      _funcion = dims['funcion']?.toString();
      _relacion = dims['relacion_operacion']?.toString();
      _comportamiento = dims['comportamiento']?.toString();
      final saleDinero = sub['sale_dinero'] != false;
      if (_esEdicion) return;
      if (!saleDinero) {
        _origen = 'sin_salida';
        _idCuenta = null;
        _idMedioPago = null;
        _inversor = null;
        _confirmaInversor = false;
      } else if (_origen == null || _origen == 'sin_salida') {
        _origen = _origenesDisponibles.isEmpty
            ? null
            : _origenesDisponibles.first;
      }
    });
  }

  void _alCambiarOrigen(String? origen) {
    setState(() {
      _error = null;
      _origen = origen;
      _idCuenta = null;
      _idMedioPago = null;
      _inversor = null;
      _confirmaInversor = false;
    });
  }

  void _alCambiarCuenta(int? idCuenta) {
    final c = idCuenta == null
        ? null
        : _cuentasDisponibles.firstWhere(
            (x) => (x['id_cuenta'] as num?)?.toInt() == idCuenta,
          );
    setState(() {
      _error = null;
      _idCuenta = idCuenta;
      _idMedioPago = (c?['id_medio_pago'] as num?)?.toInt();
      _inversor = c?['inversor']?.toString();
      _confirmaInversor = false;
      final moneda = c?['moneda']?.toString();
      if (moneda != null && moneda.isNotEmpty) _moneda = moneda;
    });
  }

  Future<void> _elegirFecha() async {
    final hoy = soloFecha(DateTime.now());
    final elegida = await showDatePicker(
      context: context,
      initialDate: _fecha.isAfter(hoy) ? hoy : _fecha,
      firstDate: DateTime(2020),
      lastDate: hoy,
    );
    if (elegida != null && mounted) {
      setState(() => _fecha = soloFecha(elegida));
    }
  }

  String? _validar() {
    final descErr = validarDescripcion(_descripcion.text);
    if (descErr != null) return descErr;
    if (_idSubcategoria == null) return 'Seleccione una subcategoría';
    if (_subSeleccionada != null &&
        (_subSeleccionada!['sale_dinero'] != false) ==
            (_origen == 'sin_salida') &&
        _esEdicion) {
      return 'La subcategoría no es compatible con el origen del dinero de este gasto';
    }
    if (_naturaleza == null ||
        _funcion == null ||
        _relacion == null ||
        _comportamiento == null) {
      return 'Complete las cuatro dimensiones del gasto';
    }
    if (_esEdicion) return null;

    final importe = parsearImporte(_monto.text);
    if (importe.error != null) return importe.error;
    if (_origen == null) return 'Indique de dónde sale el dinero';
    if (_origen != 'sin_salida' && _idCuenta == null) {
      return 'Seleccione la cuenta desde la que se paga';
    }
    if ((_moneda ?? '').trim().isEmpty) return 'Seleccione la moneda';
    if (_fecha.isAfter(soloFecha(DateTime.now()))) {
      return 'La fecha no puede ser futura';
    }
    if (_origen == 'fondo_inversion' &&
        _inversor != null &&
        _inversor!.isNotEmpty &&
        !_confirmaInversor) {
      return 'Confirme que el gasto sale del dinero del inversor';
    }
    return null;
  }

  Future<void> _guardar() async {
    if (_guardando) return;
    final error = _validar();
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    setState(() {
      _error = null;
      _guardando = true;
    });
    try {
      final dims = <String, dynamic>{
        'naturaleza': _naturaleza,
        'funcion': _funcion,
        'relacion_operacion': _relacion,
        'comportamiento': _comportamiento,
      };
      if (_esEdicion) {
        final textoBeneficiario = _beneficiario.text.trim();
        final textoComprobante = _comprobante.text.trim();
        await _service.editar(
          idGasto: (widget.gasto!['id'] as num).toInt(),
          cambios: {
            'descripcion': _descripcion.text.trim(),
            'beneficiario': textoBeneficiario.isEmpty
                ? null
                : textoBeneficiario,
            'comprobante': textoComprobante.isEmpty
                ? null
                : textoComprobante,
            'id_subcategoria_gasto': _idSubcategoria,
            'id_centro_costo': _centroId,
            ...dims,
          },
        );
      } else {
        final importe = parsearImporte(_monto.text).valor!;
        await _service.registrar(
          idTienda: widget.idTienda,
          clientUuid: _clientUuid,
          idSubcategoria: _idSubcategoria!,
          monto: importe,
          moneda: _moneda!,
          fecha: fechaIso(_fecha),
          descripcion: _descripcion.text.trim(),
          origen: _origen!,
          idCuenta: _origen == 'sin_salida' ? null : _idCuenta,
          idMedioPago: _origen == 'sin_salida' ? null : _idMedioPago,
          beneficiario: _beneficiario.text.trim().isEmpty
              ? null
              : _beneficiario.text.trim(),
          comprobante: _comprobante.text.trim().isEmpty
              ? null
              : _comprobante.text.trim(),
          idCentroCosto: _centroId,
          dimensiones: dims,
          confirmaCuentaInversor: _confirmaInversor,
        );
      }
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
    final subActual = _subSeleccionada;
    final aviso = subActual?['aviso']?.toString();
    final subOpciones = _subcategoriasDisponibles;
    final subValor = subOpciones.any(
      (s) => (s['id'] as num?)?.toInt() == _idSubcategoria,
    )
        ? _idSubcategoria
        : null;
    final origenes = _origenesDisponibles;
    final origenValor = origenes.contains(_origen) ? _origen : null;
    final cuentas = _cuentasDisponibles;
    final cuentaValor = cuentas.any(
      (c) => (c['id_cuenta'] as num?)?.toInt() == _idCuenta,
    )
        ? _idCuenta
        : null;
    final monedas = [...widget.monedas];
    if (_moneda != null &&
        _moneda!.isNotEmpty &&
        !monedas.contains(_moneda)) {
      monedas.add(_moneda!);
    }
    final centros = [
      {'id': 0, 'denominacion': 'Sin centro de costo'},
      ...widget.centros,
    ];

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
      title: Text(_esEdicion ? 'Editar gasto' : 'Nuevo gasto'),
      content: SizedBox(
        width: 540,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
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
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.error_outline,
                        color: AppColors.error,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: Text(_error!)),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (_esEdicion) ...[
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.amber.withOpacity(0.10),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'Importe, moneda, cuenta y fecha no se editan. '
                    'Para cambiarlos, anule el gasto y regístrelo de nuevo.\n'
                    'Actual: ${formatoMonto(widget.gasto!['monto'] as num?, _moneda)} '
                    '· ${formatoFechaGasto(widget.gasto!['fecha']?.toString())} '
                    '· ${etiquetaOrigen(_origen)}'
                    '${_cuentaSeleccionada?['nombre'] != null ? ' · ${_cuentaSeleccionada!['nombre']}' : ''}',
                  ),
                ),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: _descripcion,
                decoration: const InputDecoration(
                  labelText: 'Descripción',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                textInputAction: TextInputAction.next,
              ),
              const SizedBox(height: 12),
              if (!_esEdicion) ...[
                TextField(
                  controller: _monto,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Importe',
                    border: const OutlineInputBorder(),
                    isDense: true,
                    suffixText: _moneda,
                  ),
                ),
                const SizedBox(height: 12),
              ],
              DropdownButtonFormField<int>(
                value: subValor,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Subcategoría',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: subOpciones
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
                    : (id) => _alCambiarSubcategoria(id),
              ),
              if (aviso != null && aviso.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.orange.withOpacity(0.10),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: Colors.orange.withOpacity(0.35),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.warning_amber_rounded,
                        color: Colors.deepOrange,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: Text(aviso)),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 12),
              if (!_esEdicion) ...[
                DropdownButtonFormField<String>(
                  value: origenValor,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: '¿De dónde sale el dinero?',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: origenes
                      .map(
                        (o) => DropdownMenuItem<String>(
                          value: o,
                          child: Text(etiquetaOrigen(o)),
                        ),
                      )
                      .toList(),
                  onChanged: _guardando ? null : _alCambiarOrigen,
                ),
                if (subActual != null &&
                    subActual['sale_dinero'] != false &&
                    origenes.isEmpty) ...[
                  const SizedBox(height: 6),
                  const Text(
                    'No hay cuentas disponibles para pagar este gasto. '
                    'Registre una cuenta en Fondo de Caja o use un egreso del TPV.',
                    style: TextStyle(color: AppColors.error, fontSize: 12),
                  ),
                ],
                if (_origen != null && _origen != 'sin_salida') ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<int>(
                    value: cuentaValor,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Cuenta',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: cuentas
                        .map(
                          (c) => DropdownMenuItem<int>(
                            value: (c['id_cuenta'] as num).toInt(),
                            child: Text(
                              '${c['nombre']} · ${c['moneda']} · '
                              'Saldo ${formatoNumero(c['saldo'] as num?)}'
                              '${c['inversor'] != null ? ' · ${c['inversor']}' : ''}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: _guardando ? null : _alCambiarCuenta,
                  ),
                  if (_inversor != null && _inversor!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    CheckboxListTile(
                      value: _confirmaInversor,
                      onChanged: _guardando
                          ? null
                          : (v) => setState(
                            () => _confirmaInversor = v ?? false,
                          ),
                      title: Text(
                        'Confirmo que este gasto sale del dinero de $_inversor',
                        style: const TextStyle(fontSize: 13),
                      ),
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      dense: true,
                    ),
                  ],
                ],
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: _moneda,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Moneda',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: monedas
                      .map(
                        (m) => DropdownMenuItem<String>(
                          value: m,
                          child: Text(m),
                        ),
                      )
                      .toList(),
                  onChanged:
                      _guardando || _origen != 'sin_salida' || _origen == null
                      ? null
                      : (v) => setState(() => _moneda = v),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Fecha: ${formatoFechaGasto(fechaIso(_fecha))}',
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _guardando ? null : _elegirFecha,
                      icon: const Icon(Icons.calendar_today, size: 18),
                      label: const Text('Elegir fecha'),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              _dropdownDimension(
                etiqueta: 'Naturaleza',
                valor: _naturaleza,
                opciones: kEtiquetasNaturaleza,
                onChanged: (v) => setState(() => _naturaleza = v),
              ),
              const SizedBox(height: 12),
              _dropdownDimension(
                etiqueta: 'Función',
                valor: _funcion,
                opciones: kEtiquetasFuncion,
                onChanged: (v) => setState(() => _funcion = v),
              ),
              const SizedBox(height: 12),
              _dropdownDimension(
                etiqueta: 'Relación con la operación',
                valor: _relacion,
                opciones: kEtiquetasRelacion,
                onChanged: (v) => setState(() => _relacion = v),
              ),
              const SizedBox(height: 12),
              _dropdownDimension(
                etiqueta: 'Comportamiento',
                valor: _comportamiento,
                opciones: kEtiquetasComportamiento,
                onChanged: (v) => setState(() => _comportamiento = v),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _beneficiario,
                decoration: const InputDecoration(
                  labelText: 'Beneficiario (opcional)',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _comprobante,
                decoration: const InputDecoration(
                  labelText: 'Comprobante / referencia (opcional)',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<int>(
                value: centros.any(
                  (c) => (c['id'] as num?)?.toInt() == _centroId,
                )
                    ? _centroId
                    : 0,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Centro de costo (opcional)',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: centros
                    .map(
                      (c) => DropdownMenuItem<int>(
                        value: (c['id'] as num).toInt(),
                        child: Text(
                          (c['denominacion'] ?? '').toString(),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    )
                    .toList(),
                onChanged: _guardando
                    ? null
                    : (v) => setState(
                      () => _centroId = (v == null || v == 0) ? null : v,
                    ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _guardando ? null : () => Navigator.pop(context, false),
          child: const Text('Cancelar'),
        ),
        ElevatedButton(
          onPressed: _guardando ? null : _guardar,
          child: _guardando
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(_esEdicion ? 'Guardar cambios' : 'Registrar gasto'),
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

  Widget _dropdownDimension({
    required String etiqueta,
    required String? valor,
    required Map<String, String> opciones,
    required ValueChanged<String?> onChanged,
  }) {
    return DropdownButtonFormField<String>(
      value: opciones.containsKey(valor) ? valor : null,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: etiqueta,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
      items: opciones.entries
          .map(
            (e) => DropdownMenuItem<String>(
              value: e.key,
              child: Text(e.value),
            ),
          )
          .toList(),
      onChanged: _guardando ? null : onChanged,
    );
  }
}
