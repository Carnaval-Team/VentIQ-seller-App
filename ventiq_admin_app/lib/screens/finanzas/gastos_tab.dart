import 'dart:async';

import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../services/gastos_export_service.dart';
import '../../services/gastos_service.dart';
import '../../services/permissions_service.dart';
import '../../services/store_selector_service.dart';
import '../../services/user_preferences_service.dart';
import '../../utils/gastos_utils.dart';
import '../../utils/navigation_guard.dart';
import 'finance_ui.dart';
import 'gasto_form_dialog.dart';
import 'gastos_aprobar_dialog.dart';
import 'gastos_anular_dialog.dart';
import 'gastos_filtros_dialog.dart';
import 'gastos_historial_dialog.dart';

/// Pestaña «Gastos» (fase 2). Lista, filtra, registra, edita, anula, consulta
/// historial y exporta usando exclusivamente las RPC de `lib/sql/finanzas/`.
class GastosTab extends StatefulWidget {
  final ValueNotifier<int> cambios;
  final VoidCallback onCambio;
  final bool abrirNuevoGasto;

  const GastosTab({
    super.key,
    required this.cambios,
    required this.onCambio,
    this.abrirNuevoGasto = false,
  });

  @override
  State<GastosTab> createState() => _GastosTabState();
}

class _GastosTabState extends State<GastosTab> {
  static const int _pagina = 50;

  final _service = GastosService();
  final _prefs = UserPreferencesService();
  final _store = StoreSelectorService();
  final _busqueda = TextEditingController();

  Timer? _debounce;
  int _generacion = 0;
  int? _idTienda;
  bool _puedeEditar = false;
  bool _puedeAprobar = false;
  bool _cargando = true;
  bool _cargandoMas = false;
  bool _exportando = false;
  String? _error;
  bool _catalogosSucios = true;
  late bool _abrirNuevoAlCargar;
  String _tiendaNombre = '';

  List<Map<String, dynamic>> _subcategorias = [];
  List<Map<String, dynamic>> _cuentas = [];
  List<Map<String, dynamic>> _centros = [];
  List<String> _monedas = [];

  List<Map<String, dynamic>> _items = [];
  Map<String, dynamic> _respuesta = const {};
  int _total = 0;

  String _estado = 'confirmado';
  GastosPeriodoPreset _preset = GastosPeriodoPreset.mes;
  DateTime? _desde;
  DateTime? _hasta;
  DateTime? _desdeEfectivo;
  DateTime? _hastaEfectivo;

  String? _fNaturaleza;
  String? _fFuncion;
  String? _fRelacion;
  String? _fComportamiento;
  Set<int> _fSubcategorias = {};

  @override
  void initState() {
    super.initState();
    _abrirNuevoAlCargar = widget.abrirNuevoGasto;
    widget.cambios.addListener(_alCambioExterno);
    _cargar(inicial: true);
  }

  @override
  void dispose() {
    widget.cambios.removeListener(_alCambioExterno);
    _debounce?.cancel();
    _busqueda.dispose();
    super.dispose();
  }

  void _alCambioExterno() {
    if (!mounted) return;
    _cargar(forzarCatalogos: _catalogosSucios);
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
    final texto = _busqueda.text.trim();
    return _service.listar(
      idTienda: _idTienda!,
      desde: rango.desde == null ? null : fechaIso(rango.desde!),
      hasta: rango.hasta == null ? null : fechaIso(rango.hasta!),
      estado: _estado,
      busqueda: texto.isEmpty ? null : texto,
      subcategorias: _fSubcategorias.isEmpty ? null : _fSubcategorias.toList(),
      dimensiones: construirDimensionesFiltro(
        naturaleza: _fNaturaleza,
        funcion: _fFuncion,
        relacionOperacion: _fRelacion,
        comportamiento: _fComportamiento,
      ),
      limit: limit,
      offset: offset,
    );
  }

  Future<void> _cargar({bool inicial = false, bool forzarCatalogos = false}) async {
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
          'No hay una tienda seleccionada. Elija una tienda para ver sus gastos.',
        );
      }
      if (idTienda != _idTienda && mounted) {
        setState(() {
          _items = [];
          _respuesta = {};
          _total = 0;
          _puedeEditar = false;
          _puedeAprobar = false;
        });
      }
      final puedeRol = await NavigationGuard.canPerformAction(
        'financial.edit',
      );
      final esSuper = puedeRol ? false : await PermissionsService().isSuperAdmin();
      final puedeEditar = puedeRol || esSuper;
      final puedeAprobar =
          esSuper || await NavigationGuard.canPerformAction('financial.approve');
      final cargarCatalogos =
          idTienda != _idTienda ||
          _subcategorias.isEmpty ||
          forzarCatalogos;
      if (cargarCatalogos) {
        final resultados = await Future.wait<dynamic>([
          _service.subcategorias(idTienda),
          if (puedeEditar)
            _service.cuentas(idTienda)
          else
            Future.value(<Map<String, dynamic>>[]),
          _service.centrosCosto(idTienda),
          _service.monedas(),
        ]);
        if (gen != _generacion || !mounted) return;
        _subcategorias =
            resultados[0] as List<Map<String, dynamic>>;
        _cuentas = resultados[1] as List<Map<String, dynamic>>;
        _centros = resultados[2] as List<Map<String, dynamic>>;
        _monedas = resultados[3] as List<String>;
        _catalogosSucios = false;
      }

      final rango = await _rangoActual();
      _idTienda = idTienda;
      final resp = await _listar(limit: _pagina, offset: 0);
      if (gen != _generacion || !mounted) return;
      final items = itemsDeRespuesta(resp);
      final total = (resp['total'] as num?)?.toInt() ?? items.length;
      setState(() {
        _puedeEditar = puedeEditar;
        _puedeAprobar = puedeAprobar;
        _items = items;
        _respuesta = resp;
        _total = items.isEmpty ? 0 : total;
        _desdeEfectivo = rango.desde;
        _hastaEfectivo = rango.hasta;
        _tiendaNombre =
            _store.selectedStore?.denominacion ?? 'Tienda $idTienda';
        _cargando = false;
        _error = null;
      });
      if (_abrirNuevoAlCargar) {
        _abrirNuevoAlCargar = false;
        if (puedeEditar) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _abrirFormulario();
          });
        }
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

  void _programarBusqueda() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), () {
      if (mounted) _cargar();
    });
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
      helpText: 'Periodo de gastos',
    );
    if (elegido == null || !mounted) return;
    setState(() {
      _preset = GastosPeriodoPreset.personalizado;
      _desde = soloFecha(elegido.start);
      _hasta = soloFecha(elegido.end);
    });
    _cargar();
  }

  Future<void> _mostrarFiltros() async {
    final resultado = await showDialog<GastosFiltrosResultado>(
      context: context,
      builder: (_) => GastosFiltrosDialog(
        naturaleza: _fNaturaleza,
        funcion: _fFuncion,
        relacion: _fRelacion,
        comportamiento: _fComportamiento,
        subcategorias: _fSubcategorias,
        subcategoriasDisponibles: _subcategorias,
      ),
    );
    if (resultado == null || !mounted) return;
    setState(() {
      _fNaturaleza = resultado.naturaleza;
      _fFuncion = resultado.funcion;
      _fRelacion = resultado.relacion;
      _fComportamiento = resultado.comportamiento;
      _fSubcategorias = {...resultado.subcategorias};
    });
    _cargar();
  }

  int get _filtrosActivos {
    var n = 0;
    if (_fNaturaleza != null) n++;
    if (_fFuncion != null) n++;
    if (_fRelacion != null) n++;
    if (_fComportamiento != null) n++;
    if (_fSubcategorias.isNotEmpty) n++;
    return n;
  }

  Future<void> _abrirFormulario({Map<String, dynamic>? gasto}) async {
    final ok = await mostrarGastoFormDialog(
      context,
      idTienda: _idTienda!,
      subcategorias: _subcategorias,
      cuentas: _cuentas,
      monedas: _monedas,
      centros: _centros,
      gasto: gasto,
    );
    if (!ok || !mounted) return;
    _catalogosSucios = true;
    widget.onCambio();
  }

  Future<void> _abrirAnular(Map<String, dynamic> gasto) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => GastosAnularDialog(
        idGasto: (gasto['id'] as num).toInt(),
        descripcion: (gasto['descripcion'] ?? '').toString(),
      ),
    );
    if (ok != true || !mounted) return;
    _catalogosSucios = true;
    widget.onCambio();
  }

  Future<void> _abrirHistorial(Map<String, dynamic> gasto) async {
    await showDialog<void>(
      context: context,
      builder: (_) => GastosHistorialDialog(
        idGasto: (gasto['id'] as num).toInt(),
        descripcion: (gasto['descripcion'] ?? '').toString(),
      ),
    );
  }

  Future<void> _abrirResolverAprobacion(
    Map<String, dynamic> gasto, {
    required bool aprobar,
  }) async {
    final idAprobacion = (gasto['id_aprobacion'] as num?)?.toInt();
    if (idAprobacion == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'No se encontró la solicitud de aprobación de este gasto. '
            'Actualice la lista.',
          ),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => GastosAprobarDialog(
        idAprobacion: idAprobacion,
        descripcion: (gasto['descripcion'] ?? '').toString(),
        montoCup: gasto['monto_cup'] as num?,
        aprobar: aprobar,
      ),
    );
    if (ok != true || !mounted) return;
    _catalogosSucios = true;
    widget.onCambio();
  }

  Future<({List<Map<String, dynamic>> gastos, Map<String, dynamic> totales})>
      _datosParaExportar() async {
    const limite = 1000;
    var offset = 0;
    final todos = <Map<String, dynamic>>[];
    var primera = <String, dynamic>{};
    while (true) {
      final r = await _listar(limit: limite, offset: offset);
      if (primera.isEmpty) primera = r;
      final pagina = itemsDeRespuesta(r);
      todos.addAll(pagina);
      final total = (r['total'] as num?)?.toInt() ?? todos.length;
      offset += pagina.length;
      if (pagina.isEmpty || offset >= total) break;
    }
    return (gastos: todos, totales: primera);
  }

  String _periodoTexto() {
    final d = _desdeEfectivo;
    final h = _hastaEfectivo;
    if (d == null || h == null) return etiquetaPreset(_preset);
    final rango =
        '${formatoFechaGasto(fechaIso(d))} al ${formatoFechaGasto(fechaIso(h))}';
    return _preset == GastosPeriodoPreset.personalizado
        ? 'Periodo personalizado: $rango'
        : '${etiquetaPreset(_preset)} ($rango)';
  }

  Future<void> _exportar(bool excel) async {
    if (_exportando || _idTienda == null) return;
    setState(() => _exportando = true);
    try {
      final datos = await _datosParaExportar();
      if (!mounted) return;
      final tienda = _tiendaNombre.isEmpty
          ? 'Tienda $_idTienda'
          : _tiendaNombre;
      if (excel) {
        await GastosExportService.exportarExcel(
          context,
          gastos: datos.gastos,
          totales: datos.totales,
          tienda: tienda,
          periodo: _periodoTexto(),
        );
      } else {
        await GastosExportService.exportarPdf(
          context,
          gastos: datos.gastos,
          totales: datos.totales,
          tienda: tienda,
          periodo: _periodoTexto(),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('No se pudo exportar: ${errorGastos(e).mensaje}'),
          backgroundColor: AppColors.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _exportando = false);
    }
  }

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
            if (_respuesta.isNotEmpty &&
                (_estado == 'confirmado' || _estado == 'todos'))
              _resumen(compact),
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
    final estado = DropdownButtonFormField<String>(
      value: _estado,
      isExpanded: true,
      decoration: _inputDecoration('Estado'),
      items: const [
        DropdownMenuItem(value: 'confirmado', child: Text('Confirmados')),
        DropdownMenuItem(
          value: 'pendiente_aprobacion',
          child: Text('Pendientes'),
        ),
        DropdownMenuItem(value: 'anulado', child: Text('Anulados')),
        DropdownMenuItem(value: 'todos', child: Text('Todos')),
      ],
      onChanged: (v) {
        if (v == null) return;
        setState(() => _estado = v);
        _cargar();
      },
    );
    final buscar = TextField(
      controller: _busqueda,
      decoration: _inputDecoration(
        'Buscar',
        prefixIcon: Icons.search,
        suffixIcon: _busqueda.text.isEmpty
            ? null
            : IconButton(
                icon: const Icon(Icons.clear, size: 18),
                onPressed: () {
                  _busqueda.clear();
                  setState(() {});
                  _cargar();
                },
              ),
      ),
      onChanged: (_) {
        setState(() {});
        _programarBusqueda();
      },
      onSubmitted: (_) {
        _debounce?.cancel();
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
    final filtros = OutlinedButton.icon(
      onPressed: _mostrarFiltros,
      icon: const Icon(Icons.tune, size: 18),
      label: Text(
        _filtrosActivos == 0 ? 'Filtros' : 'Filtros ($_filtrosActivos)',
      ),
      style: _filterButtonStyle(),
    );
    final nuevo = _puedeEditar
        ? ElevatedButton.icon(
            onPressed: _cargando ? null : () => _abrirFormulario(),
            icon: const Icon(Icons.add, size: 18),
            label: const Text('Nuevo gasto'),
            style: _primaryButtonStyle(),
          )
        : null;
    final actualizar = IconButton(
      tooltip: 'Actualizar',
      onPressed: _cargando ? null : () => _cargar(forzarCatalogos: true),
      icon: const Icon(Icons.refresh, size: 20),
      style: _iconButtonStyle(),
    );
    final exportar = PopupMenuButton<bool>(
      tooltip: 'Exportar',
      enabled: !_exportando,
      onSelected: _exportar,
      itemBuilder: (_) => const [
        PopupMenuItem(value: true, child: Text('Exportar a Excel')),
        PopupMenuItem(value: false, child: Text('Exportar a PDF')),
      ],
      child: Container(
        width: 42,
        height: 42,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.border),
        ),
        child: Center(
          child: _exportando
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(
                  Icons.download,
                  size: 20,
                  color: AppColors.textSecondary,
                ),
        ),
      ),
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
                  Expanded(child: buscar),
                  const SizedBox(width: 8),
                  actualizar,
                  const SizedBox(width: 2),
                  exportar,
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: periodo),
                  const SizedBox(width: 10),
                  Expanded(child: estado),
                ],
              ),
              if (rango != null) ...[
                const SizedBox(height: 10),
                SizedBox(width: double.infinity, child: rango),
              ],
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: filtros),
                  if (nuevo != null) ...[
                    const SizedBox(width: 10),
                    Expanded(child: nuevo),
                  ],
                ],
              ),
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
            SizedBox(width: 160, child: periodo),
            if (rango != null) rango,
            SizedBox(width: 160, child: estado),
            SizedBox(width: 260, child: buscar),
            filtros,
            if (nuevo != null) nuevo,
            actualizar,
            exportar,
          ],
        ),
      ),
    );
  }

  InputDecoration _inputDecoration(
    String label, {
    IconData? prefixIcon,
    Widget? suffixIcon,
  }) {
    return InputDecoration(
      labelText: label,
      prefixIcon:
          prefixIcon == null ? null : Icon(prefixIcon, size: 19),
      suffixIcon: suffixIcon,
      isDense: true,
      filled: true,
      fillColor: Colors.white,
      contentPadding: const EdgeInsets.symmetric(
        horizontal: 12,
        vertical: 12,
      ),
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

  ButtonStyle _iconButtonStyle() => IconButton.styleFrom(
    foregroundColor: AppColors.textSecondary,
    backgroundColor: Colors.white,
    side: const BorderSide(color: AppColors.border),
    minimumSize: const Size(42, 42),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
  );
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
              onPressed: _cargando
                  ? null
                  : () => _cargar(forzarCatalogos: true),
              style: _filterButtonStyle(),
              child: const Text('Reintentar'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _resumen(bool compact) {
    final totalCup = totalCupDeRespuesta(_respuesta);
    final monedas = porMonedaDeRespuesta(_respuesta);
    return Padding(
      padding: EdgeInsets.fromLTRB(compact ? 16 : 24, 0, compact ? 16 : 24, 8),
      child: FinanceCard(
        padding: const EdgeInsets.all(12),
        child: Wrap(
          spacing: 14,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '$_total ${_total == 1 ? 'gasto' : 'gastos'}',
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AppColors.textSecondary,
              ),
            ),
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text:
                        'Total ${_estado == 'todos' ? 'confirmado ' : ''}en CUP  ',
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  TextSpan(
                    text: formatoNumero(totalCup),
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: AppColors.primary,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
            ...monedas.map(
              (m) => Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AppColors.border),
                ),
                child: Text(
                  '${formatoMonto(m['monto'] as num?, m['moneda']?.toString())}'
                  ' · ${m['cantidad'] ?? 0}'
                  '${(m['moneda']?.toString() ?? 'CUP') != 'CUP' ? ' · CUP ${formatoNumero(m['monto_cup'] as num?)}' : ''}',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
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
              const FinanceIconTile(
                icon: Icons.receipt_long_outlined,
                accent: AppColors.primary,
                size: 52,
              ),
              const SizedBox(height: 12),
              Text(
                _estado == 'anulado'
                    ? 'No hay gastos anulados en este periodo.'
                    : 'No hay gastos en este periodo con estos filtros.',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Ajuste el periodo o los filtros para ver otros resultados.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  color: AppColors.textSecondary,
                ),
              ),
              if (_puedeEditar) ...[
                const SizedBox(height: 16),
                ElevatedButton.icon(
                  onPressed: () => _abrirFormulario(),
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Registrar gasto'),
                  style: _primaryButtonStyle(),
                ),
              ],
            ],
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: () => _cargar(forzarCatalogos: true),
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
          return _tarjetaGasto(_items[i], compact);
        },
      ),
    );
  }

  Widget _tarjetaGasto(Map<String, dynamic> g, bool compact) {
    final id = (g['id'] as num?)?.toInt();
    final estado = g['estado']?.toString() ?? 'confirmado';
    final anulado = estado == 'anulado';
    final pendiente = estado == 'pendiente_aprobacion';
    final moneda = g['moneda']?.toString() ?? '';
    final monto = g['monto'];
    final montoCup = g['monto_cup'];
    final sub = (g['subcategoria'] ?? '').toString();
    final cat = (g['categoria'] ?? '').toString();
    final categoria = [cat, sub].where((e) => e.isNotEmpty).join(' · ');
    final cuenta = (g['cuenta'] ?? '').toString();
    final beneficiario = (g['beneficiario'] ?? '').toString();
    final origen = etiquetaOrigen(g['origen_dinero']?.toString());
    final fecha = formatoFechaGasto(g['fecha']?.toString());
    final idAprobacion = (g['id_aprobacion'] as num?)?.toInt();
    final motivo = (g['motivo_anulacion'] ?? '').toString();
    final accent = anulado
        ? AppColors.textSecondary
        : (pendiente ? AppColors.warning : AppColors.primary);
    final estadoColor = anulado
        ? AppColors.textSecondary
        : (pendiente ? AppColors.warning : AppColors.success);
    final icon = anulado
        ? Icons.block
        : (pendiente ? Icons.pending_actions : Icons.receipt_long_outlined);

    return Padding(
      padding: EdgeInsets.only(bottom: compact ? 10 : 8),
      child: FinanceCard(
        padding: EdgeInsets.all(compact ? 12 : 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FinanceIconTile(
                  icon: icon,
                  accent: accent,
                  size: compact ? 38 : 42,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        (g['descripcion'] ?? '').toString(),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: compact ? 14.5 : 15,
                          color: AppColors.textPrimary,
                          decoration:
                              anulado ? TextDecoration.lineThrough : null,
                        ),
                      ),
                      if (categoria.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          categoria,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          _metaChip(
                            Icons.calendar_today,
                            fecha,
                            maxWidth: compact ? 130 : 170,
                          ),
                          _metaChip(
                            Icons.account_balance_wallet_outlined,
                            origen,
                            maxWidth: compact ? 130 : 170,
                          ),
                          if (cuenta.isNotEmpty)
                            _metaChip(
                              Icons.account_balance_outlined,
                              cuenta,
                              maxWidth: compact ? 130 : 170,
                            ),
                          if (beneficiario.isNotEmpty)
                            _metaChip(
                              Icons.person_outline,
                              beneficiario,
                              maxWidth: compact ? 130 : 170,
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '${etiquetaNaturaleza(g['naturaleza']?.toString())} · '
                        '${etiquetaFuncion(g['funcion']?.toString())} · '
                        '${etiquetaRelacion(g['relacion_operacion']?.toString())} · '
                        '${etiquetaComportamiento(g['comportamiento']?.toString())}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppColors.textLight,
                        ),
                      ),
                      if (anulado && motivo.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          'Anulado: $motivo',
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppColors.error,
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
                      constraints: BoxConstraints(
                        maxWidth: compact ? 105 : 160,
                      ),
                      child: Text(
                        formatoMonto(monto as num?, moneda),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: compact ? 14.5 : 15,
                          color: anulado
                              ? AppColors.textSecondary
                              : AppColors.textPrimary,
                          decoration:
                              anulado ? TextDecoration.lineThrough : null,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    if (moneda != 'CUP' && montoCup is num)
                      Text(
                        '≈ ${formatoMonto(montoCup, 'CUP')}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    const SizedBox(height: 6),
                    FinanceStatusPill(
                      label: etiquetaEstado(estado),
                      color: estadoColor,
                    ),
                  ],
                ),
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
                    if (accion == 'editar' && _puedeEditar) {
                      _abrirFormulario(gasto: g);
                    } else if (accion == 'anular' && _puedeEditar) {
                      _abrirAnular(g);
                    } else if (accion == 'historial') {
                      _abrirHistorial(g);
                    }
                  },
                  itemBuilder: (_) => [
                    if (_puedeEditar && !anulado)
                      const PopupMenuItem(
                        value: 'editar',
                        child: Text('Editar'),
                      ),
                    if (_puedeEditar && (estado == 'confirmado' || pendiente))
                      const PopupMenuItem(
                        value: 'anular',
                        child: Text('Anular'),
                      ),
                    const PopupMenuItem(
                      value: 'historial',
                      child: Text('Historial'),
                    ),
                  ],
                ),
              ],
            ),
            if (_puedeAprobar && pendiente && idAprobacion != null) ...[
              const SizedBox(height: 10),
              const Divider(height: 1, color: AppColors.border),
              const SizedBox(height: 10),
              if (compact)
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () =>
                            _abrirResolverAprobacion(g, aprobar: false),
                        style: _filterButtonStyle(),
                        child: const Text('Rechazar'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: () =>
                            _abrirResolverAprobacion(g, aprobar: true),
                        style: _primaryButtonStyle(),
                        child: const Text('Aprobar'),
                      ),
                    ),
                  ],
                )
              else
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    SizedBox(
                      width: 120,
                      child: OutlinedButton(
                        onPressed: () =>
                            _abrirResolverAprobacion(g, aprobar: false),
                        style: _filterButtonStyle(),
                        child: const Text('Rechazar'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    SizedBox(
                      width: 120,
                      child: ElevatedButton(
                        onPressed: () =>
                            _abrirResolverAprobacion(g, aprobar: true),
                        style: _primaryButtonStyle(),
                        child: const Text('Aprobar'),
                      ),
                    ),
                  ],
                ),
            ],
            if (id == null)
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text(
                  'El gasto no tiene identificador: revise la respuesta del servidor.',
                  style: TextStyle(color: AppColors.error, fontSize: 11),
                ),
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
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    minimumSize: const Size(0, 42),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
  );
}
