import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../services/gastos_service.dart';
import '../../services/permissions_service.dart';
import '../../services/user_preferences_service.dart';
import '../../utils/gastos_utils.dart';
import '../../utils/navigation_guard.dart';
import 'finance_ui.dart';
import 'salida_clasificar_dialog.dart';

/// Bandeja «Salidas de caja» (fase 3): sustituye a «Operaciones pendientes».
/// Lista egresos del TPV sin clasificar, con turno, vendedor, moneda y
/// sugerencia; la clasificación es individual o en lote y nunca mueve saldos.
class SalidasCajaTab extends StatefulWidget {
  final ValueNotifier<int> cambios;
  final VoidCallback onCambio;
  final ValueNotifier<int>? pendientesCount;

  const SalidasCajaTab({
    super.key,
    required this.cambios,
    required this.onCambio,
    this.pendientesCount,
  });

  @override
  State<SalidasCajaTab> createState() => _SalidasCajaTabState();
}

class _SalidasCajaTabState extends State<SalidasCajaTab> {
  static const int _pagina = 50;
  static const List<String> _clasificaciones = [
    'pendiente',
    'gasto',
    'traslado',
    'divisa',
    'mercancia',
    'ajuste_cobro',
    'otro',
    'todos',
  ];

  final _service = GastosService();
  final _prefs = UserPreferencesService();

  int _generacion = 0;
  int? _idTienda;
  bool _puedeEditar = false;
  bool _cargando = true;
  bool _cargandoMas = false;
  String? _error;
  List<Map<String, dynamic>> _subcategorias = [];
  List<Map<String, dynamic>> _items = [];
  Map<String, dynamic> _respuesta = const {};
  int _total = 0;
  final Set<int> _seleccionados = {};

  GastosPeriodoPreset _preset = GastosPeriodoPreset.todo;
  DateTime? _desde;
  DateTime? _hasta;
  String _clasificacion = 'pendiente';

  @override
  void initState() {
    super.initState();
    widget.cambios.addListener(_alCambioExterno);
    _cargar();
  }

  @override
  void dispose() {
    widget.cambios.removeListener(_alCambioExterno);
    super.dispose();
  }

  void _alCambioExterno() {
    if (mounted) _cargar();
  }

  Future<GastosRango> _rangoActual() async {
    final r = rangoGastos(
      _preset,
      DateTime.now(),
      desde: _desde,
      hasta: _hasta,
    );
    if (!r.valido) {
      throw const GastosException(
        'Indique un periodo válido: la fecha inicial no puede ser posterior a la final',
      );
    }
    return r;
  }

  Future<Map<String, dynamic>> _listar({
    required int limit,
    required int offset,
  }) async {
    final rango = await _rangoActual();
    return _service.pendientes(
      idTienda: _idTienda!,
      desde: rango.desde == null ? null : fechaIso(rango.desde!),
      hasta: rango.hasta == null ? null : fechaIso(rango.hasta!),
      clasificacion: _clasificacion,
      limit: limit,
      offset: offset,
    );
  }

  Future<void> _cargar() async {
    final gen = ++_generacion;
    if (mounted) {
      setState(() {
        _cargando = true;
        _error = null;
      });
    }
    try {
      final idTienda = await _prefs.getIdTienda();
      if (idTienda == null) {
        throw const GastosException(
          'No hay una tienda seleccionada. Elija una tienda para ver sus salidas de caja.',
        );
      }
      if (idTienda != _idTienda && mounted) {
        setState(() {
          _items = [];
          _respuesta = {};
          _total = 0;
          _seleccionados.clear();
          _puedeEditar = false;
        });
      }
      final puedeRol = await NavigationGuard.canPerformAction(
        'financial.edit',
      );
      final puedeEditar =
          puedeRol || await PermissionsService().isSuperAdmin();
      if (idTienda != _idTienda || _subcategorias.isEmpty) {
        final subs = await _service.subcategorias(idTienda);
        if (gen != _generacion || !mounted) return;
        _subcategorias = subs;
      }
      _idTienda = idTienda;
      final resp = await _listar(limit: _pagina, offset: 0);
      if (gen != _generacion || !mounted) return;
      final items = itemsDeRespuesta(resp);
      final total = (resp['total'] as num?)?.toInt() ?? items.length;
      setState(() {
        _puedeEditar = puedeEditar;
        _items = items;
        _respuesta = resp;
        _total = items.isEmpty ? 0 : total;
        _seleccionados.clear();
        _cargando = false;
        _error = null;
      });
      if (_clasificacion == 'pendiente') {
        widget.pendientesCount?.value = _total;
      }
    } catch (e) {
      if (gen != _generacion || !mounted) return;
      setState(() {
        _cargando = false;
        _error = errorGastos(e).mensaje;
      });
    }
  }

  Future<void> _cargarMas() async {
    if (_cargando || _cargandoMas || _items.length >= _total) return;
    final gen = _generacion;
    setState(() => _cargandoMas = true);
    try {
      final resp = await _listar(limit: _pagina, offset: _items.length);
      if (gen != _generacion || !mounted) return;
      final nuevos = itemsDeRespuesta(resp);
      final total = (resp['total'] as num?)?.toInt() ?? _items.length;
      setState(() {
        _items = [..._items, ...nuevos];
        _respuesta = resp;
        _total = nuevos.isEmpty ? _items.length : total;
        _cargandoMas = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _cargandoMas = false;
        _error = errorGastos(e).mensaje;
      });
    }
  }

  Future<void> _elegirRangoPersonalizado() async {
    final hoy = soloFecha(DateTime.now());
    final inicial =
        (_desde != null && _hasta != null && !_desde!.isAfter(_hasta!))
            ? DateTimeRange(start: _desde!, end: _hasta!)
            : null;
    final elegido = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: hoy,
      initialDateRange: inicial,
      helpText: 'Periodo de salidas de caja',
    );
    if (elegido == null || !mounted) return;
    setState(() {
      _preset = GastosPeriodoPreset.personalizado;
      _desde = soloFecha(elegido.start);
      _hasta = soloFecha(elegido.end);
    });
    _cargar();
  }

  Future<void> _abrirClasificar(Map<String, dynamic> item) async {
    final sugerencia = item['sugerencia'];
    final sug = sugerencia is Map
        ? Map<String, dynamic>.from(sugerencia)
        : null;
    final actual = item['clasificacion']?.toString();
    final inicial = actual ?? sug?['clasificacion']?.toString();
    final subInicial =
        (sug?['id_subcategoria'] as num?)?.toInt() ??
        (item['id_subcategoria_gasto'] as num?)?.toInt();
    final textoSug = sug == null
        ? null
        : '${etiquetaClasificacionSalida(sug['clasificacion']?.toString())}'
            '${(sug['subcategoria'] ?? '').toString().isNotEmpty ? ' · ${sug['subcategoria']}' : ''}';
    final r = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => SalidaClasificarDialog(
        idTienda: _idTienda!,
        ids: [(item['id'] as num).toInt()],
        subcategorias: _subcategorias,
        clasificacionInicial: inicial,
        idSubcategoriaInicial: subInicial,
        notaInicial: item['nota']?.toString(),
        sugerenciaTexto: textoSug,
      ),
    );
    if (r == null || !mounted) return;
    final cambiados = (r['cambiados'] as num?)?.toInt() ?? 0;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          cambiados == 0
              ? 'Sin cambios: la salida ya estaba así'
              : 'Salida clasificada',
        ),
        backgroundColor: AppColors.success,
      ),
    );
    widget.onCambio();
  }

  Future<void> _clasificarSeleccionados() async {
    if (_seleccionados.isEmpty) return;
    final r = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => SalidaClasificarDialog(
        idTienda: _idTienda!,
        ids: _seleccionados.toList(),
        subcategorias: _subcategorias,
      ),
    );
    if (r == null || !mounted) return;
    final cambiados = (r['cambiados'] as num?)?.toInt() ?? 0;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          cambiados == 0
              ? 'Sin cambios en las salidas seleccionadas'
              : 'Se clasificaron $cambiados salidas',
        ),
        backgroundColor: AppColors.success,
      ),
    );
    widget.onCambio();
  }

  Future<void> _volverAPendiente(Map<String, dynamic> item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 24,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: AppColors.border),
        ),
        titleTextStyle: const TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w700,
          color: AppColors.textPrimary,
        ),
        title: const Text('Volver a pendiente'),
        content: const Text(
          'La salida volverá a la bandeja de pendientes. Si estaba marcada '
          'como gasto, su gasto se anula y queda en el historial; el dinero '
          'de la caja no se mueve.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Volver a pendiente'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await _service.clasificarEgresos(
        idTienda: _idTienda!,
        ids: [(item['id'] as num).toInt()],
        clasificacion: 'pendiente',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('La salida volvió a pendientes'),
          backgroundColor: AppColors.success,
        ),
      );
      widget.onCambio();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(errorGastos(e).mensaje),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  List<Map<String, dynamic>> get _seleccionables => _items
      .where((i) => i['a_fondo_caja'] != true)
      .toList(growable: false);

  @override
  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 700;
        return Column(
          children: [
            _cabecera(compact),
            if (_cargando)
              const LinearProgressIndicator(
                minHeight: 2,
                color: AppColors.primary,
              ),
            if (_error != null) _bannerError(compact),
            if (_respuesta.isNotEmpty) _resumen(compact),
            if (_puedeEditar && _seleccionables.isNotEmpty)
              _barraSeleccion(compact),
            Expanded(child: _cuerpo(compact)),
          ],
        );
      },
    );
  }

  Widget _cabecera(bool compact) {
    final periodo = DropdownButtonFormField<GastosPeriodoPreset>(
      value: _preset,
      isExpanded: true,
      decoration: _inputDecoration('Periodo'),
      items: GastosPeriodoPreset.values
          .map(
            (p) => DropdownMenuItem(
              value: p,
              child: Text(etiquetaPreset(p)),
            ),
          )
          .toList(),
      onChanged: (v) {
        if (v == null) return;
        if (v == GastosPeriodoPreset.personalizado) {
          _elegirRangoPersonalizado();
        } else {
          setState(() => _preset = v);
          _cargar();
        }
      },
    );
    final clasificacion = DropdownButtonFormField<String>(
      value: _clasificacion,
      isExpanded: true,
      decoration: _inputDecoration('Clasificación'),
      items: _clasificaciones
          .map(
            (c) => DropdownMenuItem(
              value: c,
              child: Text(
                c == 'todos' ? 'Todos' : etiquetaClasificacionSalida(c),
              ),
            ),
          )
          .toList(),
      onChanged: (v) {
        if (v == null) return;
        setState(() => _clasificacion = v);
        _cargar();
      },
    );
    final rango = _preset == GastosPeriodoPreset.personalizado
        ? OutlinedButton.icon(
            onPressed: _elegirRangoPersonalizado,
            icon: const Icon(Icons.date_range, size: 18),
            label: Text(
              _desde == null || _hasta == null
                  ? 'Elegir fechas'
                  : '${formatoFechaGasto(fechaIso(_desde!))} – '
                      '${formatoFechaGasto(fechaIso(_hasta!))}',
            ),
            style: _filterButtonStyle(),
          )
        : null;
    final actualizar = IconButton(
      tooltip: 'Actualizar',
      onPressed: _cargando ? null : _cargar,
      icon: const Icon(Icons.refresh, size: 20),
      style: _iconButtonStyle(),
    );

    if (compact) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
        child: FinanceCard(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: periodo),
                  const SizedBox(width: 10),
                  actualizar,
                ],
              ),
              const SizedBox(height: 10),
              clasificacion,
              if (rango != null) ...[
                const SizedBox(height: 10),
                SizedBox(width: double.infinity, child: rango),
              ],
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
      child: FinanceCard(
        padding: const EdgeInsets.all(12),
        child: Wrap(
          spacing: 10,
          runSpacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(width: 170, child: periodo),
            if (rango != null) rango,
            SizedBox(width: 210, child: clasificacion),
            actualizar,
          ],
        ),
      ),
    );
  }

  Widget _bannerError(bool compact) {
    return Padding(
      padding: EdgeInsets.fromLTRB(compact ? 16 : 24, 0, compact ? 16 : 24, 8),
      child: FinanceCard(
        accent: AppColors.error,
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            const Icon(Icons.error_outline, color: AppColors.error),
            const SizedBox(width: 8),
            Expanded(
              child: SelectableText(
                _error ?? '',
                style: const TextStyle(fontSize: 13),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: _cargando ? null : _cargar,
              style: _filterButtonStyle(),
              child: const Text('Reintentar'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _resumen(bool compact) {
    final monedas = porMonedaDeRespuesta(_respuesta);
    final titulo = _clasificacion == 'pendiente'
        ? '$_total ${_total == 1 ? 'salida pendiente' : 'salidas pendientes'}'
        : '$_total ${_total == 1 ? 'salida' : 'salidas'}';
    return Padding(
      padding: EdgeInsets.fromLTRB(compact ? 16 : 24, 0, compact ? 16 : 24, 8),
      child: FinanceCard(
        padding: EdgeInsets.all(compact ? 12 : 14),
        child: Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Text(
                titulo,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
            ...monedas.map(
              (m) => Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFF3F4F6),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '${formatoMonto(m['monto'] as num?, m['moneda']?.toString())}'
                  ' · ${m['cantidad'] ?? 0}',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _barraSeleccion(bool compact) {
    final seleccionables = _seleccionables;
    final todos = seleccionables.isNotEmpty &&
        seleccionables.every(
          (i) => _seleccionados.contains((i['id'] as num).toInt()),
        );
    return Padding(
      padding: EdgeInsets.fromLTRB(compact ? 16 : 24, 0, compact ? 16 : 24, 8),
      child: FinanceCard(
        padding: const EdgeInsets.fromLTRB(6, 4, 8, 4),
        child: Row(
          children: [
            Checkbox(
              value: todos,
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              onChanged: (v) => setState(() {
                _seleccionados.clear();
                if (v == true) {
                  _seleccionados.addAll(
                    seleccionables.map((i) => (i['id'] as num).toInt()),
                  );
                }
              }),
            ),
            Expanded(
              child: Text(
                'Seleccionar visibles',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: 8),
            ElevatedButton.icon(
              onPressed: _seleccionados.isEmpty
                  ? null
                  : _clasificarSeleccionados,
              icon: const Icon(Icons.checklist, size: 17),
              label: Text(
                compact
                    ? 'Clasificar (${_seleccionados.length})'
                    : 'Clasificar seleccionados (${_seleccionados.length})',
              ),
              style: _primaryButtonStyle(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _cuerpo(bool compact) {
    if (_cargando && _items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _items.isEmpty) {
      return const SizedBox.shrink();
    }
    if (_items.isEmpty) {
      return SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          compact ? 16 : 24,
          8,
          compact ? 16 : 24,
          24,
        ),
        child: FinanceCard(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
          child: Column(
            children: [
              FinanceIconTile(
                icon: _clasificacion == 'pendiente'
                    ? Icons.inbox_outlined
                    : Icons.outbox_outlined,
                accent: AppColors.primary,
                size: 52,
              ),
              const SizedBox(height: 12),
              Text(
                _clasificacion == 'pendiente'
                    ? 'No hay salidas de caja pendientes en el periodo.'
                    : 'No hay salidas de caja con esa clasificación en el periodo.',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Ajuste el periodo o la clasificación para ver otros resultados.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _cargar,
      child: ListView.builder(
        padding: EdgeInsets.fromLTRB(
          compact ? 16 : 24,
          2,
          compact ? 16 : 24,
          24,
        ),
        itemCount: _items.length + (_items.length < _total ? 1 : 0),
        itemBuilder: (context, i) {
          if (i >= _items.length) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Center(
                child: _cargandoMas
                    ? const CircularProgressIndicator()
                    : OutlinedButton(
                        onPressed: _cargarMas,
                        style: _filterButtonStyle(),
                        child: Text(
                          'Cargar más (${_items.length} de $_total)',
                        ),
                      ),
              ),
            );
          }
          return _tarjetaSalida(_items[i], compact);
        },
      ),
    );
  }

  Widget _tarjetaSalida(Map<String, dynamic> item, bool compact) {
    final id = (item['id'] as num).toInt();
    final aFondo = item['a_fondo_caja'] == true;
    final clasificacion = item['clasificacion']?.toString();
    final sugerencia = item['sugerencia'];
    final sug = sugerencia is Map
        ? Map<String, dynamic>.from(sugerencia)
        : null;
    final motivo = (item['motivo'] ?? '').toString().trim();
    final tpv = (item['tpv'] ?? '').toString();
    final vendedor = (item['vendedor'] ?? '').toString();
    final fecha = formatoFechaGasto(item['fecha']?.toString());
    final moneda = item['moneda']?.toString() ?? '';
    final monto = item['monto'];
    final nota = (item['nota'] ?? '').toString().trim();
    final recibe = (item['recibe'] ?? '').toString();
    final autoriza = (item['autoriza'] ?? '').toString();
    final seleccionado = _seleccionados.contains(id);
    final puedeSeleccionar = _puedeEditar && !aFondo;
    final accent = aFondo
        ? AppColors.info
        : (clasificacion == null ? AppColors.warning : AppColors.primary);
    final estadoColor = aFondo
        ? AppColors.info
        : (clasificacion == null
            ? AppColors.warning
            : (clasificacion == 'gasto'
                ? AppColors.success
                : AppColors.textSecondary));
    final estadoLabel = aFondo
        ? 'Fondo de caja'
        : (clasificacion == null
            ? 'Pendiente'
            : etiquetaClasificacionSalida(clasificacion));
    final maxChip = compact ? 130.0 : 170.0;

    return Padding(
      padding: EdgeInsets.only(bottom: compact ? 10 : 8),
      child: FinanceCard(
        padding: EdgeInsets.all(compact ? 12 : 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (puedeSeleccionar)
              Padding(
                padding: const EdgeInsets.only(right: 2, top: 6),
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: Checkbox(
                    value: seleccionado,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onChanged: (v) => setState(() {
                      if (v == true) {
                        _seleccionados.add(id);
                      } else {
                        _seleccionados.remove(id);
                      }
                    }),
                  ),
                ),
              ),
            FinanceIconTile(
              icon: aFondo
                  ? Icons.savings_outlined
                  : Icons.payments_outlined,
              accent: accent,
              size: compact ? 38 : 42,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    motivo.isEmpty ? 'Salida de caja #$id' : motivo,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: compact ? 14.5 : 15,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _metaChip(
                        Icons.calendar_today,
                        fecha,
                        maxWidth: maxChip,
                      ),
                      if (tpv.isNotEmpty)
                        _metaChip(
                          Icons.point_of_sale,
                          tpv,
                          maxWidth: maxChip,
                        ),
                      if (vendedor.isNotEmpty)
                        _metaChip(
                          Icons.person_outline,
                          vendedor,
                          maxWidth: maxChip,
                        ),
                      if (recibe.isNotEmpty)
                        _metaChip(
                          Icons.person_add_alt,
                          'Recibe: $recibe',
                          maxWidth: maxChip,
                        ),
                      if (autoriza.isNotEmpty)
                        _metaChip(
                          Icons.verified_user_outlined,
                          'Autoriza: $autoriza',
                          maxWidth: maxChip,
                        ),
                      if (clasificacion == null && sug != null)
                        _metaChip(
                          Icons.auto_awesome_outlined,
                          'Sugerido: ${etiquetaClasificacionSalida(sug['clasificacion']?.toString())}'
                          '${(sug['subcategoria'] ?? '').toString().isNotEmpty ? ' · ${sug['subcategoria']}' : ''}',
                          maxWidth: compact ? 220 : 280,
                        ),
                    ],
                  ),
                  if (nota.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Nota: $nota',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: compact ? 105 : 160),
                  child: Text(
                    formatoMonto(monto as num?, moneda),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: compact ? 14.5 : 15,
                      color: AppColors.textPrimary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                FinanceStatusPill(label: estadoLabel, color: estadoColor),
              ],
            ),
            if (_puedeEditar && !aFondo)
              PopupMenuButton<String>(
                tooltip: 'Acciones',
                padding: EdgeInsets.zero,
                icon: const Icon(
                  Icons.more_vert,
                  size: 20,
                  color: AppColors.textSecondary,
                ),
                constraints: const BoxConstraints(minWidth: 180),
                onSelected: (accion) {
                  if (accion == 'clasificar') {
                    _abrirClasificar(item);
                  } else if (accion == 'pendiente') {
                    _volverAPendiente(item);
                  }
                },
                itemBuilder: (_) => [
                  // También para los ya clasificados como gasto (por ejemplo,
                  // los marcados en el TPV): permite corregir la categoría sin
                  // anular el gasto ni duplicarlo.
                  const PopupMenuItem(
                    value: 'clasificar',
                    child: Text('Clasificar'),
                  ),
                  if (clasificacion != null)
                    const PopupMenuItem(
                      value: 'pendiente',
                      child: Text('Volver a pendiente'),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _metaChip(IconData icono, String texto, {double maxWidth = 160}) {
    if (texto.trim().isEmpty) return const SizedBox.shrink();
    return Container(
      constraints: BoxConstraints(maxWidth: maxWidth),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: const Color(0xFFF3F4F6),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icono, size: 11, color: AppColors.textSecondary),
          const SizedBox(width: 3),
          Flexible(
            child: Text(
              texto,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11,
                color: AppColors.textSecondary,
                height: 1.1,
              ),
            ),
          ),
        ],
      ),
    );
  }

  InputDecoration _inputDecoration(String label) {
    return InputDecoration(
      labelText: label,
      isDense: true,
      filled: true,
      fillColor: Colors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.primary, width: 1.5),
      ),
    );
  }

  ButtonStyle _filterButtonStyle() => OutlinedButton.styleFrom(
    foregroundColor: AppColors.textPrimary,
    backgroundColor: Colors.white,
    side: const BorderSide(color: AppColors.border),
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    minimumSize: const Size(0, 42),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
  );

  ButtonStyle _primaryButtonStyle() => ElevatedButton.styleFrom(
    backgroundColor: AppColors.primary,
    foregroundColor: Colors.white,
    elevation: 0,
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    minimumSize: const Size(0, 38),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
  );

  ButtonStyle _iconButtonStyle() => IconButton.styleFrom(
    foregroundColor: AppColors.textSecondary,
    backgroundColor: Colors.white,
    side: const BorderSide(color: AppColors.border),
    minimumSize: const Size(42, 42),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
  );
}
