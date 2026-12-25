import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../config/app_colors.dart';
import '../models/fondo_inversion.dart';
import '../services/fondo_inversion_service.dart';
import '../services/permissions_service.dart';
import 'fdi_inversor_dialog.dart';

enum FdiInversoresVista { configuracion, pagos }

/// Orden del historial: pendientes primero (más viejos arriba), luego
/// pagados de más viejos a más nuevos.
List<Map<String, dynamic>> ordenarHistorialInversores(
  Iterable<Map<String, dynamic>> filas,
) {
  DateTime fechaDe(Map<String, dynamic> r) {
    final raw = r['fecha_desde'] ?? r['created_at'] ?? r['pagado_at'];
    return DateTime.tryParse(raw?.toString() ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0);
  }

  int porFechaAsc(Map<String, dynamic> a, Map<String, dynamic> b) {
    final c = fechaDe(a).compareTo(fechaDe(b));
    if (c != 0) return c;
    final idA = (a['id'] as num?)?.toInt() ?? 0;
    final idB = (b['id'] as num?)?.toInt() ?? 0;
    return idA.compareTo(idB);
  }

  final pendientes = <Map<String, dynamic>>[];
  final pagados = <Map<String, dynamic>>[];
  for (final r in filas) {
    if (r['pagado_at'] == null) {
      pendientes.add(r);
    } else {
      pagados.add(r);
    }
  }
  pendientes.sort(porFechaAsc);
  pagados.sort(porFechaAsc);
  return [...pendientes, ...pagados];
}

/// Configuración de inversores, o el hub de inversores/cuentas/pagos.
/// Config solo edita la participación (legado); Inversores es la vista
/// principal: cards por inversor, cuentas e historial.
class FdiInversoresSection extends StatefulWidget {
  final int idTienda;
  final FdiInversoresVista vista;
  final String Function(int? idMedio)? nombreMedio;

  const FdiInversoresSection({
    super.key,
    required this.idTienda,
    this.vista = FdiInversoresVista.configuracion,
    this.nombreMedio,
  });

  @override
  State<FdiInversoresSection> createState() => _FdiInversoresSectionState();
}

class _FdiInversoresSectionState extends State<FdiInversoresSection> {
  final _service = FondoInversionService();
  final _fmt = NumberFormat('#,##0.00');
  String _fmtEspacio(num v) => _fmt.format(v).replaceAll(',', ' ');
  final _fecha = DateFormat('dd/MM/yyyy');
  final _fechaHora = DateFormat('dd/MM/yyyy HH:mm');

  List<Map<String, dynamic>> _inversores = [];
  List<Map<String, dynamic>> _historial = [];
  List<Map<String, dynamic>> _saldosPendientes = [];
  List<Map<String, dynamic>> _movimientosCc = [];
  List<FdiCuenta> _cuentas = [];
  DateTimeRange? _periodo;
  bool _loading = true;
  bool _busy = false;
  bool _allowed = false;
  String? _error;

  bool get _esPagos => widget.vista == FdiInversoresVista.pagos;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final conservar = _inversores.isNotEmpty || _historial.isNotEmpty;
    setState(() {
      if (!conservar) _loading = true;
      _error = null;
    });
    try {
      final allowed = await PermissionsService().canViewGanancias();
      if (!allowed) {
        if (mounted) {
          setState(() {
            _allowed = false;
            _loading = false;
          });
        }
        return;
      }
      final inversores = await _service.listInversores(widget.idTienda);
      final historial = _esPagos
          ? await _service.historialInversores(
              widget.idTienda,
              desde: _periodo?.start,
              hasta: _periodo?.end,
            )
          : <Map<String, dynamic>>[];
      final cc = _esPagos
          ? await _service.cuentaCorrienteInversores(widget.idTienda)
          : (
              saldos: <Map<String, dynamic>>[],
              movimientos: <Map<String, dynamic>>[],
            );
      final cuentas = _esPagos
          ? await _service.listCuentas(widget.idTienda)
          : <FdiCuenta>[];
      if (!mounted) return;
      setState(() {
        _allowed = true;
        _inversores = inversores;
        _historial = historial;
        _saldosPendientes = cc.saldos;
        _movimientosCc = cc.movimientos;
        _cuentas = cuentas;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = '$e';
          _loading = false;
        });
      }
    }
  }

  Future<void> _editar([Map<String, dynamic>? inversor]) async {
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => FdiInversorDialog(inversor: inversor),
    );
    if (result != null && mounted) {
      await _run(
        () => _service.guardarInversor(
          widget.idTienda,
          id: (inversor?['id'] as num?)?.toInt(),
          nombre: result['nombre'] as String,
          porcentaje: result['porcentaje'] as double,
          activo: result['activo'] as bool,
        ),
      );
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      if (mounted) await _load();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pagar(Map<String, dynamic> reparto) async {
    final referencia = TextEditingController();
    final form = GlobalKey<FormState>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirmar pago realizado'),
        content: SingleChildScrollView(
          child: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${reparto['nombre_snapshot']} · ${_fmtEspacio(reparto['monto'])} ${reparto['moneda']}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Confirma únicamente si el inversor ya recibió este importe. No se realizará una transferencia bancaria.',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: referencia,
                  textInputAction: TextInputAction.done,
                  decoration: const InputDecoration(
                    labelText: 'Referencia o comprobante',
                    border: OutlineInputBorder(),
                  ),
                  validator: (s) => s == null || s.trim().isEmpty
                      ? 'Indique la referencia'
                      : null,
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) Navigator.pop(ctx, true);
            },
            child: const Text('Confirmar pago'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      await _run(
        () => _service.pagarInversor(
          (reparto['id'] as num).toInt(),
          referencia.text.trim(),
        ),
      );
    }
    referencia.dispose();
  }

  Future<void> _elegirPeriodo() async {
    final now = DateTime.now();
    final result = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime(now.year + 1, 12, 31),
      initialDateRange: _periodo,
    );
    if (result == null || !mounted) return;
    setState(() => _periodo = result);
    await _load();
  }

  List<Map<String, dynamic>> _filasDe(int idInversor) =>
      ordenarHistorialInversores(
        _historial.where(
          (r) => (r['id_inversor'] as num?)?.toInt() == idInversor,
        ),
      );

  String _nombreDe(Map<String, dynamic> reparto) {
    final id = (reparto['id_inversor'] as num?)?.toInt();
    for (final i in _inversores) {
      if ((i['id'] as num?)?.toInt() == id) {
        return i['nombre']?.toString() ?? '';
      }
    }
    return reparto['nombre_snapshot']?.toString() ?? 'Inversor';
  }

  String _medioDe(Map<String, dynamic> reparto) {
    final id = (reparto['id_medio_pago'] as num?)?.toInt();
    final nombre = widget.nombreMedio?.call(id);
    if (nombre != null && nombre.isNotEmpty) return nombre;
    return id == null ? 'Medio no indicado' : 'Medio #$id';
  }

  String _dia(dynamic value) {
    final parsed = DateTime.tryParse(value?.toString() ?? '');
    if (parsed == null) return value?.toString() ?? '';
    return _fecha.format(parsed.toLocal());
  }

  String _momento(dynamic value) {
    final parsed = DateTime.tryParse(value?.toString() ?? '');
    if (parsed == null) return value?.toString() ?? '';
    return _fechaHora.format(parsed.toLocal());
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return _estado(const CircularProgressIndicator(color: AppColors.primary));
    }
    if (!_allowed && _error == null) {
      if (!_esPagos) return const SizedBox.shrink();
      return _mensaje(
        'No tienes permiso para ver los pagos a inversores.',
        accion: null,
      );
    }
    if (_esPagos) return _pagos();
    return _configuracion();
  }

  Widget _estado(Widget child) {
    final body = Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Center(child: child),
    );
    if (!_esPagos) return body;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [body],
    );
  }

  Widget _mensaje(
    String texto, {
    VoidCallback? accion,
    String accionLabel = 'Reintentar',
  }) {
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          texto,
          style: const TextStyle(color: AppColors.textSecondary, height: 1.4),
        ),
        if (accion != null)
          TextButton(onPressed: accion, child: Text(accionLabel)),
      ],
    );
    if (!_esPagos) {
      return Padding(padding: const EdgeInsets.only(top: 8), child: content);
    }
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      children: [content],
    );
  }

  Widget _configuracion() {
    final total = _inversores
        .where((i) => i['activo'] == true)
        .fold<double>(
          0,
          (s, i) => s + ((i['porcentaje'] as num?)?.toDouble() ?? 0),
        );
    final completa = (total - 100).abs() < 0.0001;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Expanded(child: Text('Inversores', style: _titulo)),
            TextButton.icon(
              onPressed: _busy ? null : () => _editar(),
              icon: const Icon(Icons.person_add_outlined),
              label: const Text('Agregar'),
            ),
          ],
        ),
        const Text(
          'Quién participa del fondo y con qué porcentaje. Los pagos y el historial están en la pestaña Inversores.',
          style: _ayuda,
        ),
        const SizedBox(height: 8),
        Text(
          completa
              ? 'Participación activa: ${total.toStringAsFixed(4)}%. Lista para liquidar.'
              : 'Participación activa: ${total.toStringAsFixed(4)}%. Debe sumar 100% para liquidar.',
          style: const TextStyle(color: AppColors.textPrimary, height: 1.35),
        ),
        if (_error != null) ...[
          const SizedBox(height: 8),
          Text(_error!, style: const TextStyle(color: AppColors.error)),
          TextButton(onPressed: _load, child: const Text('Reintentar')),
        ],
        if (_inversores.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 16),
            child: Text(
              'Agrega los inversores y sus porcentajes antes de crear una liquidación.',
              style: _ayuda,
            ),
          )
        else
          for (final i in _inversores)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                i['nombre']?.toString() ?? '',
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              subtitle: Text(
                '${i['porcentaje']}% · ${i['activo'] == true ? 'Activo' : 'Inactivo'}',
                style: const TextStyle(color: AppColors.textSecondary),
              ),
              trailing: IconButton(
                tooltip: 'Editar inversor',
                onPressed: _busy ? null : () => _editar(i),
                icon: const Icon(Icons.edit_outlined),
              ),
            ),
      ],
    );
  }

  Widget _pagos() {
    final periodo = _periodo == null
        ? 'Filtrar período'
        : '${_fecha.format(_periodo!.start)} – ${_fecha.format(_periodo!.end)}';
    final ordenados = [..._inversores]
      ..sort((a, b) {
        final actA = a['activo'] == true ? 0 : 1;
        final actB = b['activo'] == true ? 0 : 1;
        if (actA != actB) return actA.compareTo(actB);
        return (a['nombre']?.toString() ?? '')
            .toLowerCase()
            .compareTo((b['nombre']?.toString() ?? '').toLowerCase());
      });

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        if (_busy)
          const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: LinearProgressIndicator(
              minHeight: 2,
              color: AppColors.primary,
              backgroundColor: AppColors.border,
            ),
          ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Expanded(child: Text('Inversores', style: _titulo)),
            TextButton.icon(
              onPressed: _busy ? null : () => _editar(),
              icon: const Icon(Icons.person_add_outlined),
              label: const Text('Agregar'),
            ),
          ],
        ),
        const SizedBox(height: 4),
        const Text(
          'Gestiona inversores y sus cuentas. Cada card resume lo asignado, '
          'pendiente y pagado por moneda; tócala para ver el historial.',
          style: _ayuda,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton.icon(
              onPressed: _busy ? null : _elegirPeriodo,
              icon: const Icon(Icons.date_range),
              label: Text(periodo),
            ),
            if (_periodo != null)
              TextButton(
                onPressed: _busy
                    ? null
                    : () {
                        setState(() => _periodo = null);
                        _load();
                      },
                child: const Text('Historial completo'),
              ),
          ],
        ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!, style: const TextStyle(color: AppColors.error)),
          TextButton(
            onPressed: _busy ? null : _load,
            child: const Text('Reintentar'),
          ),
        ],
        const SizedBox(height: 16),
        if (ordenados.isEmpty)
          const Text(
            'Agrega los inversores y crea sus cuentas antes de liquidar.',
            style: _ayuda,
          )
        else
          for (final inv in ordenados) ...[
            _cardInversor(inv),
            const SizedBox(height: 12),
          ],
      ],
    );
  }

  List<_Acumulado> _resumenDe(int idInversor, String nombre) {
    final map = <String, _Acumulado>{};
    for (final s in _saldosPendientes) {
      if ((s['id_inversor'] as num?)?.toInt() != idInversor) continue;
      final moneda = s['moneda']?.toString() ?? '';
      if (moneda.isEmpty) continue;
      final item = map.putIfAbsent(moneda, () => _Acumulado(nombre, moneda));
      item.pendiente += (s['pendiente'] as num?)?.toDouble() ?? 0;
      item.pagado += (s['pagado'] as num?)?.toDouble() ?? 0;
    }
    if (map.isEmpty) {
      for (final r in _historial) {
        if ((r['id_inversor'] as num?)?.toInt() != idInversor) continue;
        final moneda = r['moneda']?.toString() ?? '';
        final item = map.putIfAbsent(moneda, () => _Acumulado(nombre, moneda));
        final monto = (r['monto'] as num?)?.toDouble() ?? 0;
        if (r['pagado_at'] == null) {
          item.pendiente += monto;
        } else {
          item.pagado += monto;
        }
      }
    }
    final items = map.values.toList()
      ..sort((a, b) => a.moneda.compareTo(b.moneda));
    return items;
  }

  Future<void> _generarPago(
    Map<String, dynamic> inv, {
    Future<void> Function()? onDone,
  }) async {
    final idInversor = (inv['id'] as num).toInt();
    final nombre = inv['nombre']?.toString() ?? 'Inversor';
    final pendientes = _resumenDe(idInversor, nombre)
        .where((r) => r.pendiente > 0.009)
        .toList();
    if (pendientes.isEmpty) return;

    var monedaSel = pendientes.first.moneda;
    double pendienteDe(String m) => pendientes
        .firstWhere((e) => e.moneda == m, orElse: () => pendientes.first)
        .pendiente;

    final montoCtrl = TextEditingController(
      text: pendienteDe(monedaSel).toStringAsFixed(2),
    );
    final refCtrl = TextEditingController();
    final obsCtrl = TextEditingController();
    final form = GlobalKey<FormState>();
    final idem = _service.newIdempotencyKey();

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          final maxPend = pendienteDe(monedaSel);
          return AlertDialog(
            title: Text('Generar pago · $nombre'),
            content: SingleChildScrollView(
              child: Form(
                key: form,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (pendientes.length > 1)
                      DropdownButtonFormField<String>(
                        value: monedaSel,
                        decoration: const InputDecoration(
                          labelText: 'Moneda',
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          for (final p in pendientes)
                            DropdownMenuItem(
                              value: p.moneda,
                              child: Text(
                                '${p.moneda} (pendiente: ${_fmtEspacio(p.pendiente)})',
                              ),
                            ),
                        ],
                        onChanged: (v) {
                          if (v == null) return;
                          setD(() {
                            monedaSel = v;
                            montoCtrl.text = pendienteDe(v).toStringAsFixed(2);
                          });
                        },
                      )
                    else
                      Text(
                        'Pendiente en $monedaSel: ${_fmtEspacio(maxPend)} $monedaSel',
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: montoCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: InputDecoration(
                        labelText: 'Monto a pagar ($monedaSel)',
                        helperText:
                            'Máximo disponible: ${_fmtEspacio(maxPend)} $monedaSel',
                        border: const OutlineInputBorder(),
                      ),
                      validator: (s) {
                        final v = double.tryParse(
                          (s ?? '').trim().replaceAll(',', '.'),
                        );
                        if (v == null || v <= 0) {
                          return 'Indica un monto positivo';
                        }
                        if (v > maxPend + 0.001) {
                          return 'No puede superar ${_fmtEspacio(maxPend)} $monedaSel';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: refCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Referencia o comprobante',
                        border: OutlineInputBorder(),
                      ),
                      validator: (s) => s == null || s.trim().isEmpty
                          ? 'Indica la referencia'
                          : null,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: obsCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Nota (opcional)',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancelar'),
              ),
              FilledButton(
                onPressed: () {
                  if (form.currentState!.validate()) Navigator.pop(ctx, true);
                },
                child: const Text('Registrar pago'),
              ),
            ],
          );
        },
      ),
    );

    if (ok == true && mounted) {
      final monto = double.parse(montoCtrl.text.trim().replaceAll(',', '.'));
      await _run(
        () => _service.registrarPagoInversor(
          idTienda: widget.idTienda,
          idInversor: idInversor,
          moneda: monedaSel,
          monto: double.parse(monto.toStringAsFixed(2)),
          referencia: refCtrl.text.trim(),
          observacion: obsCtrl.text.trim().isEmpty ? null : obsCtrl.text.trim(),
          idempotencyKey: idem,
        ),
      );
      if (onDone != null) await onDone();
    }
    montoCtrl.dispose();
    refCtrl.dispose();
    obsCtrl.dispose();
  }

  Widget _cardInversor(Map<String, dynamic> inv) {
    final id = (inv['id'] as num).toInt();
    final nombre = inv['nombre']?.toString() ?? 'Inversor';
    final pct = (inv['porcentaje'] as num?)?.toDouble() ?? 0;
    final activo = inv['activo'] == true;
    final cuentas = _cuentas.where((c) => c.idInversor == id).toList();
    final resumen = _resumenDe(id, nombre);
    final filas = _filasDe(id);
    final pendientes = filas.where((r) => r['pagado_at'] == null).length;

    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: _busy ? null : () => _abrirDetalle(inv),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.border),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            nombre,
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 16,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${pct.toStringAsFixed(pct == pct.roundToDouble() ? 0 : 2)}% · '
                            '${activo ? 'Activo' : 'Inactivo'}'
                            '${pendientes > 0 ? ' · $pendientes pendiente${pendientes == 1 ? '' : 's'}' : ''}',
                            style: const TextStyle(
                              color: AppColors.textSecondary,
                              height: 1.35,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Editar inversor',
                      onPressed: _busy ? null : () => _editar(inv),
                      icon: const Icon(Icons.edit_outlined),
                    ),
                    const Icon(
                      Icons.chevron_right,
                      color: AppColors.textSecondary,
                    ),
                  ],
                ),
                if (resumen.isEmpty) ...[
                  const SizedBox(height: 10),
                  const Text(
                    'Sin repartos en este período.',
                    style: _ayuda,
                  ),
                ] else ...[
                  const SizedBox(height: 12),
                  for (var i = 0; i < resumen.length; i++) ...[
                    Text(
                      resumen[i].moneda,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    _monto('Asignado', resumen[i].asignado, resumen[i].moneda),
                    const SizedBox(height: 4),
                    _monto(
                      'Pendiente',
                      resumen[i].pendiente,
                      resumen[i].moneda,
                    ),
                    const SizedBox(height: 4),
                    _monto('Pagado', resumen[i].pagado, resumen[i].moneda),
                    if (i < resumen.length - 1) const SizedBox(height: 10),
                  ],
                ],
                const SizedBox(height: 12),
                Text(
                  cuentas.isEmpty
                      ? 'Sin cuentas'
                      : 'Cuentas: ${cuentas.map((c) => c.nombre).join(', ')}',
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    height: 1.35,
                    fontSize: 13,
                  ),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (resumen.any((r) => r.pendiente > 0.009))
                      FilledButton.tonalIcon(
                        onPressed: _busy ? null : () => _generarPago(inv),
                        icon: const Icon(Icons.payments_outlined, size: 18),
                        label: const Text('Generar pago'),
                      ),
                    TextButton.icon(
                      onPressed:
                          _busy ? null : () => _dialogoCuenta(idInversor: id),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Agregar cuenta'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _buildMovimientosCc(int idInversor) {
    final movs = _movimientosCc
        .where((m) => (m['id_inversor'] as num?)?.toInt() == idInversor)
        .toList();
    if (movs.isEmpty) {
      return const [
        Text(
          'Sin acreditaciones ni pagos registrados todavía.',
          style: _ayuda,
        ),
      ];
    }
    final out = <Widget>[];
    for (var i = 0; i < movs.length; i++) {
      if (i > 0) out.add(const Divider(height: 1, color: AppColors.border));
      final m = movs[i];
      final esPago = m['tipo'] == 'pago';
      final monto = (m['monto'] as num?)?.toDouble() ?? 0;
      final moneda = m['moneda']?.toString() ?? '';
      final fecha = _momento(m['created_at']);
      final idLiq = m['id_liquidacion'];
      final titulo = esPago
          ? 'Pago realizado'
          : 'Liquidación ${idLiq != null ? '#$idLiq' : ''}';
      final detalle = [
        if (!esPago && m['fecha_desde'] != null && m['fecha_hasta'] != null)
          '${_dia(m['fecha_desde'])} – ${_dia(m['fecha_hasta'])}',
        if (m['referencia'] != null &&
            m['referencia'].toString().trim().isNotEmpty)
          'Ref: ${m['referencia']}',
        if (m['observacion'] != null &&
            m['observacion'].toString().trim().isNotEmpty)
          m['observacion'].toString(),
        if (fecha.isNotEmpty) fecha,
      ].join(' · ');
      out.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: (esPago ? AppColors.primary : AppColors.success)
                      .withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  esPago ? Icons.payments_outlined : Icons.add_circle_outline,
                  size: 18,
                  color: esPago ? AppColors.primary : AppColors.success,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      titulo,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    if (detalle.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        detalle,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppColors.textSecondary,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Text(
                '${esPago ? '−' : '+'}${_fmtEspacio(monto)} $moneda',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                  color: esPago ? AppColors.primary : AppColors.success,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      );
    }
    return out;
  }

  Future<void> _abrirDetalle(Map<String, dynamic> inv) async {
    final id = (inv['id'] as num).toInt();
    final nombre = inv['nombre']?.toString() ?? 'Inversor';
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheet) {
            final cuentas = _cuentas.where((c) => c.idInversor == id).toList();
            Future<void> refrescar() async {
              await _load();
              if (ctx.mounted) setSheet(() {});
            }

            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.85,
              minChildSize: 0.45,
              maxChildSize: 0.95,
              builder: (context, scroll) {
                return ListView(
                  controller: scroll,
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                  children: [
                    Text(nombre, style: _titulo),
                    const SizedBox(height: 4),
                    const Text(
                      'Pendientes arriba; el resto de más viejo a más nuevo.',
                      style: _ayuda,
                    ),
                    const SizedBox(height: 12),
                    const Text('Cuentas', style: _titulo),
                    const SizedBox(height: 8),
                    if (cuentas.isEmpty)
                      const Text(
                        'Este inversor aún no tiene cuentas.',
                        style: _ayuda,
                      )
                    else
                      for (final c in cuentas)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(
                            Icons.account_balance_wallet_outlined,
                            size: 20,
                          ),
                          title: Text(
                            c.nombre + (c.activo ? '' : ' (inactiva)'),
                          ),
                          subtitle:
                              c.descripcion != null &&
                                  c.descripcion!.isNotEmpty
                              ? Text(c.descripcion!)
                              : null,
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: 'Editar cuenta',
                                icon: const Icon(
                                  Icons.edit_outlined,
                                  size: 20,
                                ),
                                onPressed: () async {
                                  Navigator.pop(ctx);
                                  await _dialogoCuenta(cuenta: c);
                                },
                              ),
                              IconButton(
                                tooltip: 'Eliminar cuenta',
                                icon: const Icon(
                                  Icons.delete_outline,
                                  size: 20,
                                ),
                                onPressed: () async {
                                  Navigator.pop(ctx);
                                  await _confirmarEliminarCuenta(c);
                                },
                              ),
                            ],
                          ),
                        ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () async {
                          Navigator.pop(ctx);
                          await _dialogoCuenta(idInversor: id);
                        },
                        icon: const Icon(Icons.add, size: 18),
                        label: const Text('Agregar cuenta'),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        const Expanded(
                          child: Text('Cuenta corriente', style: _titulo),
                        ),
                        if (_resumenDe(id, nombre)
                            .any((r) => r.pendiente > 0.009))
                          FilledButton.tonalIcon(
                            onPressed: _busy
                                ? null
                                : () => _generarPago(inv, onDone: refrescar),
                            icon: const Icon(Icons.payments_outlined, size: 18),
                            label: const Text('Generar pago'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    ..._buildMovimientosCc(id),
                  ],
                );
              },
            );
          },
        );
      },
    );
    if (mounted) await _load();
  }

  Future<void> _dialogoCuenta({FdiCuenta? cuenta, int? idInversor}) async {
    final nombreCtrl = TextEditingController(text: cuenta?.nombre ?? '');
    final descCtrl = TextEditingController(text: cuenta?.descripcion ?? '');
    var activo = cuenta?.activo ?? true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(cuenta == null ? 'Agregar cuenta' : 'Editar cuenta'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nombreCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Nombre',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: descCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Descripción (opcional)',
                    border: OutlineInputBorder(),
                  ),
                ),
                if (cuenta != null)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Activa'),
                    value: activo,
                    onChanged: (v) => setD(() => activo = v),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Guardar'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final nombre = nombreCtrl.text.trim();
    if (nombre.isEmpty) return;
    await _run(() async {
      if (cuenta == null) {
        final id = idInversor;
        if (id == null) return;
        await _service.crearCuenta(
          widget.idTienda,
          idInversor: id,
          nombre: nombre,
          descripcion: descCtrl.text.trim().isEmpty
              ? null
              : descCtrl.text.trim(),
        );
      } else {
        await _service.actualizarCuenta(
          cuenta.id,
          nombre: nombre,
          descripcion: descCtrl.text.trim(),
          activo: activo,
        );
      }
    });
  }

  Future<void> _confirmarEliminarCuenta(FdiCuenta cuenta) async {
    if (await _service.cuentaTieneMovimientos(cuenta.id)) {
      if (!mounted) return;
      setState(() {
        _error =
            'No se puede eliminar: la cuenta tiene movimientos. Desactívala.';
      });
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Eliminar cuenta'),
        content: Text('¿Eliminar la cuenta «${cuenta.nombre}»?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      await _run(() => _service.eliminarCuenta(cuenta.id));
    }
  }

  Widget _monto(String label, double valor, String moneda) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        SizedBox(
          width: 88,
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 13,
              color: AppColors.textSecondary,
              height: 1.2,
            ),
          ),
        ),
        Expanded(
          child: Text(
            '${_fmtEspacio(valor)} $moneda',
            textAlign: TextAlign.left,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
              height: 1.25,
            ),
          ),
        ),
      ],
    );
  }

  Widget _filaHistorial(
    Map<String, dynamic> r, {
    bool mostrarNombre = true,
    Future<void> Function()? onChanged,
  }) {
    final pagado = r['pagado_at'] != null;
    final monto = (r['monto'] as num?)?.toDouble() ?? 0;
    final puedePagar = !pagado && monto > 0;
    final referencia = r['referencia_pago']?.toString();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (mostrarNombre)
                Text(
                  _nombreDe(r),
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              Text(
                '${_fmtEspacio(monto)} ${r['moneda'] ?? ''}',
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Liquidación #${r['id_liquidacion']} · ${r['porcentaje_snapshot']}% · ${_medioDe(r)}',
            style: const TextStyle(
              color: AppColors.textSecondary,
              height: 1.35,
            ),
          ),
          Text(
            '${_dia(r['fecha_desde'])} – ${_dia(r['fecha_hasta'])}',
            style: const TextStyle(
              color: AppColors.textSecondary,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            pagado
                ? 'Pagado ${_momento(r['pagado_at'])}'
                      '${referencia != null && referencia.isNotEmpty ? ' · $referencia' : ''}'
                : 'Pendiente de pago',
            style: const TextStyle(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (puedePagar)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: _busy
                    ? null
                    : () async {
                        await _pagar(r);
                        await onChanged?.call();
                      },
                child: const Text('Registrar pago'),
              ),
            ),
        ],
      ),
    );
  }
}

class _Acumulado {
  _Acumulado(this.nombre, this.moneda);

  final String nombre;
  final String moneda;
  double pendiente = 0;
  double pagado = 0;

  double get asignado => pendiente + pagado;
}

const _titulo = TextStyle(
  fontSize: 16,
  fontWeight: FontWeight.w700,
  color: AppColors.textPrimary,
);

const _ayuda = TextStyle(
  fontSize: 13,
  height: 1.4,
  color: AppColors.textSecondary,
);
