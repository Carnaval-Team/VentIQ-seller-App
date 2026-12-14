import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../config/app_colors.dart';
import '../../models/price_list.dart';
import '../../services/export_service.dart';
import '../../services/price_list_excel_service.dart';
import '../../services/price_list_service.dart';
import '../../services/product_service.dart';
import '../../utils/navigation_guard.dart';
import '../../utils/price_list_calculos.dart';
import '../../widgets/price_lists/price_list_ui.dart';
import 'price_list_import_screen.dart';
import '../../widgets/admin_navigation_chrome.dart';
import '../../widgets/admin_drawer.dart';

/// Editor de una lista de precios (plan §4.1.1).
///
/// Tres pestañas: productos (USD editable con CUP de referencia), asignación de
/// TPV e historial. Devuelve `true` al cerrar si hubo cambios.
class PriceListEditorScreen extends StatefulWidget {
  final int idLista;

  const PriceListEditorScreen({super.key, required this.idLista});

  @override
  State<PriceListEditorScreen> createState() => _PriceListEditorScreenState();
}

class _PriceListEditorScreenState extends State<PriceListEditorScreen> {
  final ExportService _exportService = ExportService();

  bool _cargando = true;
  String? _error;
  bool _puedeEditar = false;
  bool _puedeImportar = false;
  bool _cambio = false;

  int? _idTienda;
  double? _tasa;
  String _metodo = 'NO_REDONDEAR';
  PriceList? _lista;

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  Future<void> _cargar() async {
    setState(() {
      _cargando = true;
      _error = null;
    });
    try {
      final puedeEditar = await NavigationGuard.canPerformAction(
        'price_list.edit',
      );
      final puedeImportar = await NavigationGuard.canPerformAction(
        'price_list.import',
      );
      final idTienda = await PriceListService.idTiendaActual();
      final resumen = await PriceListService.listar(idTienda: idTienda);
      PriceList? lista;
      for (final item in resumen.listas) {
        if (item.id == widget.idLista) {
          lista = item;
          break;
        }
      }
      if (!mounted) return;
      setState(() {
        _idTienda = idTienda;
        _tasa = resumen.tasa;
        _metodo = resumen.metodoRedondeo;
        _lista = lista;
        _puedeEditar = puedeEditar;
        _puedeImportar = puedeImportar;
        _cargando = false;
        if (lista == null) {
          _error = 'La lista no existe o fue eliminada.';
        }
      });
    } on PriceListException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.mensaje;
        _cargando = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudo abrir la lista: $error';
        _cargando = false;
      });
    }
  }

  void _marcarCambio() {
    if (!_cambio) setState(() => _cambio = true);
  }

  void _snack(String mensaje, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(mensaje),
        backgroundColor: error ? AppColors.error : AppColors.success,
      ),
    );
  }

  Future<void> _exportar() async {
    final lista = _lista;
    if (lista == null) return;
    try {
      final items = await PriceListService.itemsCompletos(lista.id);
      if (items.isEmpty) {
        _snack('La lista no tiene productos que exportar');
        return;
      }
      final filas = PriceListExcelService.filasExportacion(
        items: items,
        tasa: _tasa,
        metodo: _metodo,
      );
      if (!mounted) return;
      await _exportService.exportPriceList(
        context: context,
        listaNombre: lista.nombre,
        filas: filas,
      );
    } on PriceListException catch (error) {
      _snack(error.mensaje, error: true);
    } catch (error) {
      _snack('No se pudo exportar: $error', error: true);
    }
  }

  Future<void> _importar() async {
    final lista = _lista;
    final idTienda = _idTienda;
    if (lista == null || idTienda == null) return;
    final importado = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (context) => PriceListImportScreen(
          idLista: lista.id,
          idTienda: idTienda,
          nombreLista: lista.nombre,
        ),
      ),
    );
    if (importado == true) {
      _marcarCambio();
      await _cargar();
    }
  }

  @override
  Widget build(BuildContext context) {
    final lista = _lista;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        Navigator.pop(context, _cambio);
      },
      child: DefaultTabController(
        length: 3,
        child: Scaffold(
          backgroundColor: AppColors.background,
          appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  lista?.nombre ?? 'Lista de precios',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 17),
                ),
                if (lista != null)
                  Text(
                    lista.esActiva
                        ? 'Activa · ${lista.numProductos} productos'
                        : 'Inactiva (sus TPV usan el precio general)',
                    style: const TextStyle(
                      fontSize: 11,
                      color: Colors.white70,
                    ),
                  ),
              ],
            ),
            actions: [
          const EndDrawerButton(),
              IconButton(
                tooltip: 'Exportar a Excel',
                onPressed: _exportar,
                icon: const Icon(Icons.table_view_outlined),
              ),
              IconButton(
                tooltip: 'Importar desde Excel',
                onPressed: _puedeImportar ? _importar : null,
                icon: const Icon(Icons.upload_file_outlined),
              ),
            ],
            bottom: TabBar(
              labelColor: Colors.white,
              unselectedLabelColor: Colors.white70,
              indicatorColor: Colors.white,
              labelStyle: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
              tabs: const [
                Tab(icon: Icon(Icons.list_alt, size: 18), text: 'Productos'),
                Tab(icon: Icon(Icons.point_of_sale, size: 18), text: 'TPV'),
                Tab(icon: Icon(Icons.history, size: 18), text: 'Historial'),
              ],
            ),
          ),
          body: _cuerpo(),
        ),
      ),
    );
  }

  Widget _cuerpo() {
    if (_cargando) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: PriceListErrorBanner(mensaje: _error!, onReintentar: _cargar),
      );
    }
    final lista = _lista;
    final idTienda = _idTienda;
    if (lista == null || idTienda == null) {
      return const PriceListEmptyState(
        icon: Icons.info_outline,
        titulo: 'Sin datos de la lista',
      );
    }

    return Column(
      children: [
        if (_tasa == null)
          const Padding(
            padding: EdgeInsets.fromLTRB(12, 10, 12, 0),
            child: PriceListSinTasaAviso(),
          ),
        Expanded(
          child: TabBarView(
            children: [
              _ProductosTab(
                idLista: lista.id,
                idTienda: idTienda,
                tasa: _tasa,
                metodo: _metodo,
                puedeEditar: _puedeEditar,
                puedeImportar: _puedeImportar,
                onCambio: _marcarCambio,
                onImportar: _importar,
              ),
              _TpvTab(
                idLista: lista.id,
                idTienda: idTienda,
                puedeEditar: _puedeEditar,
                onCambio: _marcarCambio,
              ),
              _HistorialTab(idLista: lista.id, idTienda: idTienda),
            ],
          ),
        ),
      ],
    );
  }
}

// =============================================================================
// Pestaña de productos
// =============================================================================

class _ProductosTab extends StatefulWidget {
  final int idLista;
  final int idTienda;
  final double? tasa;
  final String metodo;
  final bool puedeEditar;
  final bool puedeImportar;
  final VoidCallback onCambio;
  final Future<void> Function() onImportar;

  const _ProductosTab({
    required this.idLista,
    required this.idTienda,
    required this.tasa,
    required this.metodo,
    required this.puedeEditar,
    required this.puedeImportar,
    required this.onCambio,
    required this.onImportar,
  });

  @override
  State<_ProductosTab> createState() => _ProductosTabState();
}

class _ProductosTabState extends State<_ProductosTab>
    with AutomaticKeepAliveClientMixin {
  static const int _tamanoPagina = 50;

  final TextEditingController _busqueda = TextEditingController();
  final Set<int> _seleccion = <int>{};

  List<PriceListItem> _items = const [];
  int _total = 0;
  int _pagina = 0;
  bool _cargando = true;
  String? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  @override
  void dispose() {
    _busqueda.dispose();
    super.dispose();
  }

  void _snack(String mensaje, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(mensaje),
        backgroundColor: error ? AppColors.error : AppColors.success,
      ),
    );
  }

  Future<void> _cargar() async {
    setState(() {
      _cargando = true;
      _error = null;
    });
    try {
      final resultado = await PriceListService.items(
        widget.idLista,
        busqueda: _busqueda.text,
        offset: _pagina * _tamanoPagina,
        limite: _tamanoPagina,
      );
      if (!mounted) return;
      setState(() {
        _items = resultado.items;
        _total = resultado.total;
        _seleccion.clear();
        _cargando = false;
      });
    } on PriceListException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.mensaje;
        _cargando = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudieron leer los productos: $error';
        _cargando = false;
      });
    }
  }

  void _cambiarPagina(int delta) {
    final nueva = _pagina + delta;
    if (nueva < 0) return;
    final totalPaginas = (_total / _tamanoPagina).ceil();
    if (nueva >= totalPaginas) return;
    _pagina = nueva;
    _cargar();
  }

  Future<bool> _guardarUsd(int idProducto, double usd) async {
    try {
      await PriceListService.guardarItems(widget.idLista, [
        PriceListItemPatch(idProducto: idProducto, usd: usd),
      ]);
      final cup = cupListaReferencia(
        usd: usd,
        tasa: widget.tasa,
        metodo: widget.metodo,
      );
      if (!mounted) return true;
      setState(() {
        _items = [
          for (final item in _items)
            if (item.idProducto == idProducto)
              item.copyWith(usd: usd, cup: cup, limpiarCup: cup == null)
            else
              item,
        ];
      });
      widget.onCambio();
      _snack('Precio actualizado');
      return true;
    } on PriceListException catch (error) {
      _snack(error.mensaje, error: true);
      return false;
    } catch (error) {
      _snack('No se pudo guardar el precio: $error', error: true);
      return false;
    }
  }

  Future<void> _quitarSeleccion() async {
    if (_seleccion.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Quitar productos'),
        content: Text(
          'Se quitarán ${_seleccion.length} productos de la lista. '
          'El historial guarda el USD anterior de cada uno.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.error,
              foregroundColor: Colors.white,
            ),
            child: const Text('Quitar'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final resultado = await PriceListService.guardarItems(widget.idLista, [
        for (final id in _seleccion)
          PriceListItemPatch(idProducto: id, usd: null),
      ]);
      widget.onCambio();
      _snack('${resultado.bajas} productos quitados de la lista');
      await _cargar();
    } on PriceListException catch (error) {
      _snack(error.mensaje, error: true);
    }
  }

  Future<void> _agregarProducto() async {
    final agregados = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      builder: (sheetContext) => _BuscadorProductosSheet(
        idLista: widget.idLista,
        idTienda: widget.idTienda,
      ),
    );
    if (agregados != null && agregados > 0) {
      widget.onCambio();
      _snack('$agregados productos agregados');
      await _cargar();
    }
  }

  Future<void> _agregarPorCategoria() async {
    final resultado = await showDialog<PriceListCategoriaResultado>(
      context: context,
      builder: (dialogContext) => _DialogoCategoria(
        idLista: widget.idLista,
      ),
    );
    if (resultado == null) return;
    widget.onCambio();
    await _cargar();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Agregar por categoría'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Productos agregados: ${resultado.agregados}'),
              Text('Ya estaban en la lista: ${resultado.yaPresentes}'),
              if (resultado.sinPrecioUsd.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.warning.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Sin USD general vigente: ${resultado.sinPrecioUsd.length}. '
                        'No se agregaron; fija su USD general o agrégalos a mano.',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Ids: ${resultado.sinPrecioUsd.join(', ')}',
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Entendido'),
          ),
        ],
      ),
    );
  }

  Future<void> _ajustePorcentual() async {
    if (_items.isEmpty) {
      _snack('La página actual no tiene productos');
      return;
    }
    final aplicado = await showDialog<PriceListAjusteResultado>(
      context: context,
      builder: (dialogContext) => _DialogoAjuste(
        idLista: widget.idLista,
        items: _items,
        seleccionados: _seleccion.toList(growable: false),
        totalLista: _total,
      ),
    );
    if (aplicado == null) return;
    widget.onCambio();
    _snack('${aplicado.afectados} precios ajustados');
    await _cargar();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final esWeb = constraints.maxWidth >= 1100;
        return Column(
          children: [
            _barraHerramientas(esWeb: esWeb),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: PriceListErrorBanner(
                  mensaje: _error!,
                  onReintentar: _cargar,
                ),
              ),
            Expanded(child: _tabla(esWeb: esWeb)),
            _piePagina(),
          ],
        );
      },
    );
  }

  Widget _barraHerramientas({required bool esWeb}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _busqueda,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) {
                    _pagina = 0;
                    _cargar();
                  },
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'Buscar en la lista por nombre o SKU',
                    hintStyle: const TextStyle(fontSize: 12.5),
                    prefixIcon: const Icon(Icons.search, size: 18),
                    suffixIcon: _busqueda.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Limpiar',
                            icon: const Icon(Icons.close, size: 16),
                            onPressed: () {
                              _busqueda.clear();
                              _pagina = 0;
                              _cargar();
                            },
                          ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 10,
                    ),
                  ),
                  style: const TextStyle(fontSize: 13),
                ),
              ),
              const SizedBox(width: 10),
              if (_seleccion.isNotEmpty)
                PriceListChip(
                  label: '${_seleccion.length} seleccionados',
                  icon: Icons.check_box_outlined,
                  color: AppColors.info,
                ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (widget.puedeEditar)
                _accion(
                  Icons.add,
                  'Agregar producto',
                  _agregarProducto,
                  esPrimaria: true,
                ),
              if (widget.puedeEditar)
                _accion(
                  Icons.category_outlined,
                  'Agregar por categoría',
                  _agregarPorCategoria,
                ),
              if (widget.puedeEditar)
                _accion(
                  Icons.percent,
                  'Ajuste % masivo',
                  _ajustePorcentual,
                ),
              if (widget.puedeEditar && _seleccion.isNotEmpty)
                _accion(
                  Icons.remove_circle_outline,
                  'Quitar en lote (${_seleccion.length})',
                  _quitarSeleccion,
                  color: AppColors.error,
                ),
              if (widget.puedeImportar)
                _accion(
                  Icons.upload_file_outlined,
                  'Importar Excel',
                  widget.onImportar,
                  color: AppColors.info,
                ),
            ],
          ),
          if (esWeb) const SizedBox(height: 4),
          if (widget.tasa != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                'CUP de referencia con la tasa '
                '${formatoMonto.format(widget.tasa)} · '
                '${etiquetaMetodoRedondeo(widget.metodo)} (D20)',
                style: const TextStyle(
                  fontSize: 10.5,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _accion(
    IconData icon,
    String label,
    Future<void> Function() onTap, {
    bool esPrimaria = false,
    Color? color,
  }) {
    if (esPrimaria) {
      return FilledButton.icon(
        onPressed: () => onTap(),
        icon: Icon(icon, size: 16),
        label: Text(label, style: const TextStyle(fontSize: 12)),
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.primary,
          foregroundColor: Colors.white,
          minimumSize: const Size(0, 32),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      );
    }
    return PriceListMiniButton(
      icon: icon,
      label: label,
      color: color,
      onPressed: () => onTap(),
    );
  }

  Widget _tabla({required bool esWeb}) {
    if (_cargando) return const Center(child: CircularProgressIndicator());
    if (_items.isEmpty) {
      return PriceListEmptyState(
        icon: Icons.playlist_add,
        titulo: _busqueda.text.trim().isEmpty
            ? 'La lista está vacía'
            : 'Ningún producto coincide con la búsqueda',
        subtitulo: widget.puedeEditar
            ? 'Agrega productos uno por uno, por categoría o importando un Excel.'
            : null,
      );
    }

    return Column(
      children: [
        if (esWeb) _cabeceraTabla(),
        const Divider(height: 1),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(vertical: 4),
            itemCount: _items.length,
            itemBuilder: (context, index) => _fila(_items[index], esWeb: esWeb),
          ),
        ),
      ],
    );
  }

  Widget _cabeceraTabla() {
    const estilo = TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w700,
      color: AppColors.textSecondary,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      child: Row(
        children: [
          const SizedBox(width: 36),
          const SizedBox(width: 110, child: Text('SKU', style: estilo)),
          const Expanded(flex: 4, child: Text('Producto', style: estilo)),
          const SizedBox(width: 120, child: Text('USD', style: estilo)),
          const SizedBox(width: 130, child: Text('CUP referencia', style: estilo)),
        ],
      ),
    );
  }

  Widget _fila(PriceListItem item, {required bool esWeb}) {
    final seleccionado = _seleccion.contains(item.idProducto);
    final cupTexto = item.cup == null
        ? '—'
        : '${formatoMonto.format(item.cup)} CUP';

    final acciones = _UsdEditField(
      key: ValueKey('usd-${item.idProducto}'),
      usd: item.usd,
      habilitado: widget.puedeEditar,
      onGuardar: (valor) => _guardarUsd(item.idProducto, valor),
      onError: (mensaje) => _snack(mensaje, error: true),
    );

    final checkbox = Checkbox(
      value: seleccionado,
      visualDensity: VisualDensity.compact,
      onChanged: widget.puedeEditar
          ? (valor) => setState(() {
                if (valor == true) {
                  _seleccion.add(item.idProducto);
                } else {
                  _seleccion.remove(item.idProducto);
                }
              })
          : null,
    );

    if (!esWeb) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            checkbox,
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.nombre,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  Text(
                    item.sku.isEmpty ? 'Sin SKU' : item.sku,
                    style: const TextStyle(
                      fontSize: 11,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      SizedBox(width: 130, child: acciones),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          cupTexto,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      child: Row(
        children: [
          SizedBox(width: 36, child: checkbox),
          SizedBox(
            width: 110,
            child: Text(
              item.sku.isEmpty ? '—' : item.sku,
              style: const TextStyle(
                fontSize: 11.5,
                color: AppColors.textSecondary,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Expanded(
            flex: 4,
            child: Text(
              item.nombre,
              style: const TextStyle(fontSize: 13, color: AppColors.textPrimary),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          SizedBox(width: 120, child: acciones),
          SizedBox(
            width: 130,
            child: Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Text(
                cupTexto,
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _piePagina() {
    final desde = _total == 0 ? 0 : _pagina * _tamanoPagina + 1;
    final hasta =
        (_pagina + 1) * _tamanoPagina < _total
            ? (_pagina + 1) * _tamanoPagina
            : _total;
    final totalPaginas = _total == 0 ? 1 : (_total / _tamanoPagina).ceil();
    return Container(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        children: [
          Text(
            '$_total productos · mostrando $desde-$hasta',
            style: const TextStyle(
              fontSize: 11.5,
              color: AppColors.textSecondary,
            ),
          ),
          const Spacer(),
          IconButton(
            tooltip: 'Página anterior',
            onPressed: _pagina > 0 ? () => _cambiarPagina(-1) : null,
            icon: const Icon(Icons.chevron_left, size: 20),
          ),
          Text(
            '${_pagina + 1} / $totalPaginas',
            style: const TextStyle(fontSize: 11.5),
          ),
          IconButton(
            tooltip: 'Página siguiente',
            onPressed:
                _pagina + 1 < totalPaginas ? () => _cambiarPagina(1) : null,
            icon: const Icon(Icons.chevron_right, size: 20),
          ),
        ],
      ),
    );
  }
}

/// Campo del USD de una fila.
///
/// Tiene su propio controlador (uno por producto) para no mezclar lo tecleado
/// entre filas y se resincroniza cuando el USD guardado cambia. El CUP de
/// referencia es de solo lectura y se pinta en la fila.
class _UsdEditField extends StatefulWidget {
  final double usd;
  final bool habilitado;
  final Future<bool> Function(double) onGuardar;
  final void Function(String) onError;

  const _UsdEditField({
    super.key,
    required this.usd,
    required this.habilitado,
    required this.onGuardar,
    required this.onError,
  });

  @override
  State<_UsdEditField> createState() => _UsdEditFieldState();
}

class _UsdEditFieldState extends State<_UsdEditField> {
  late final TextEditingController _controller;
  bool _guardando = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.usd.toStringAsFixed(2));
  }

  @override
  void didUpdateWidget(_UsdEditField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.usd != widget.usd) {
      _controller.text = widget.usd.toStringAsFixed(2);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _guardar() async {
    final valor = double.tryParse(_controller.text.trim().replaceAll(',', '.'));
    if (valor == null || valor <= 0) {
      widget.onError('El USD debe ser un número mayor que 0');
      return;
    }
    if ((valor - widget.usd).abs() < 0.000001) return;
    setState(() => _guardando = true);
    final ok = await widget.onGuardar(valor);
    if (!mounted) return;
    setState(() => _guardando = false);
    if (ok) _controller.text = valor.toStringAsFixed(2);
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Expanded(
          child: TextField(
            controller: _controller,
            enabled: widget.habilitado && !_guardando,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
            ],
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            decoration: const InputDecoration(
              isDense: true,
              border: OutlineInputBorder(),
              contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            ),
            onSubmitted: (_) => _guardar(),
          ),
        ),
        const SizedBox(width: 4),
        IconButton(
          tooltip: 'Guardar USD',
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          icon: _guardando
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.check, size: 18),
          onPressed: widget.habilitado && !_guardando ? _guardar : null,
        ),
      ],
    );
  }
}

// =============================================================================
// Buscador paginado de productos para agregar
// =============================================================================

class _BuscadorProductosSheet extends StatefulWidget {
  final int idLista;
  final int idTienda;

  const _BuscadorProductosSheet({
    required this.idLista,
    required this.idTienda,
  });

  @override
  State<_BuscadorProductosSheet> createState() => _BuscadorProductosSheetState();
}

class _BuscadorProductosSheetState extends State<_BuscadorProductosSheet> {
  static const int _tamano = 20;

  final TextEditingController _busqueda = TextEditingController();
  final List<Map<String, dynamic>> _productos = [];
  final Set<int> _agregados = <int>{};

  bool _cargando = false;
  bool _hayMas = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _cargar(reset: true);
  }

  @override
  void dispose() {
    _busqueda.dispose();
    super.dispose();
  }

  Future<void> _cargar({bool reset = false}) async {
    if (_cargando) return;
    setState(() {
      _cargando = true;
      _error = null;
      if (reset) {
        _productos.clear();
        _hayMas = true;
      }
    });
    try {
      final pagina = await PriceListService.buscarProductos(
        busqueda: _busqueda.text,
        offset: reset ? 0 : _productos.length,
        limite: _tamano,
        idTienda: widget.idTienda,
      );
      if (!mounted) return;
      setState(() {
        _productos.addAll(pagina);
        _hayMas = pagina.length == _tamano;
        _cargando = false;
      });
    } on PriceListException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.mensaje;
        _cargando = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudieron buscar productos: $error';
        _cargando = false;
      });
    }
  }

  Future<void> _agregar(Map<String, dynamic> producto) async {
    final idProducto = producto['id'];
    if (idProducto is! num) return;
    final id = idProducto.toInt();
    final nombre = (producto['denominacion'] ?? '').toString();
    double? usdSugerido;
    try {
      final general = await PriceListService.usdGeneralPorIds([id]);
      usdSugerido = general[id];
    } on PriceListException {
      usdSugerido = null;
    }
    if (!mounted) return;
    final usd = await showDialog<double>(
      context: context,
      builder: (dialogContext) => _DialogoUsdProducto(
        nombre: nombre,
        usdSugerido: usdSugerido,
      ),
    );
    if (usd == null) return;
    try {
      await PriceListService.guardarItems(widget.idLista, [
        PriceListItemPatch(idProducto: id, usd: usd),
      ]);
      if (!mounted) return;
      setState(() => _agregados.add(id));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('«$nombre» agregado con ${usd.toStringAsFixed(2)} USD'),
          backgroundColor: AppColors.success,
        ),
      );
    } on PriceListException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(error.mensaje),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final alto = MediaQuery.of(context).size.height * 0.82;
    return SizedBox(
      height: alto,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom,
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Agregar productos a la lista',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context, _agregados.length),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                controller: _busqueda,
                autofocus: true,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _cargar(reset: true),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'Nombre o SKU del producto',
                  prefixIcon: const Icon(Icons.search, size: 18),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                style: const TextStyle(fontSize: 13),
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: PriceListErrorBanner(
                  mensaje: _error!,
                  onReintentar: () => _cargar(reset: true),
                ),
              ),
            const SizedBox(height: 8),
            Expanded(
              child: _productos.isEmpty && !_cargando
                  ? const PriceListEmptyState(
                      icon: Icons.search_off,
                      titulo: 'Sin productos para esa búsqueda',
                      subtitulo:
                          'Solo se listan productos vendibles y no borrados.',
                    )
                  : ListView.builder(
                      itemCount: _productos.length + (_hayMas ? 1 : 0),
                      itemBuilder: (context, index) {
                        if (index >= _productos.length) {
                          return Padding(
                            padding: const EdgeInsets.all(8),
                            child: Center(
                              child: _cargando
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : TextButton(
                                      onPressed: () => _cargar(),
                                      child: const Text('Cargar más'),
                                    ),
                            ),
                          );
                        }
                        final producto = _productos[index];
                        final id = producto['id'];
                        final agregado =
                            id is num && _agregados.contains(id.toInt());
                        return ListTile(
                          dense: true,
                          title: Text(
                            (producto['denominacion'] ?? '').toString(),
                            style: const TextStyle(fontSize: 13),
                          ),
                          subtitle: Text(
                            '${producto['sku'] ?? 'Sin SKU'} · #$id',
                            style: const TextStyle(fontSize: 11),
                          ),
                          trailing: agregado
                              ? const PriceListChip(
                                  label: 'Agregado',
                                  icon: Icons.check,
                                  color: AppColors.success,
                                )
                              : TextButton(
                                  onPressed: () => _agregar(producto),
                                  child: const Text(
                                    'Agregar',
                                    style: TextStyle(fontSize: 12),
                                  ),
                                ),
                        );
                      },
                    ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Row(
                  children: [
                    Text(
                      '${_agregados.length} agregados en esta sesión',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    const Spacer(),
                    FilledButton(
                      onPressed: () =>
                          Navigator.pop(context, _agregados.length),
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: Colors.white,
                      ),
                      child: const Text('Listo'),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Diálogo para fijar el USD de un producto que se agrega suelto.
class _DialogoUsdProducto extends StatefulWidget {
  final String nombre;
  final double? usdSugerido;

  const _DialogoUsdProducto({required this.nombre, this.usdSugerido});

  @override
  State<_DialogoUsdProducto> createState() => _DialogoUsdProductoState();
}

class _DialogoUsdProductoState extends State<_DialogoUsdProducto> {
  late final TextEditingController _usd;
  String? _error;

  @override
  void initState() {
    super.initState();
    _usd = TextEditingController(
      text: widget.usdSugerido == null
          ? ''
          : widget.usdSugerido!.toStringAsFixed(2),
    );
  }

  @override
  void dispose() {
    _usd.dispose();
    super.dispose();
  }

  void _guardar() {
    final valor = double.tryParse(_usd.text.trim().replaceAll(',', '.'));
    if (valor == null || valor <= 0) {
      setState(() => _error = 'El USD debe ser un número mayor que 0.');
      return;
    }
    Navigator.pop(context, valor);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.nombre, style: const TextStyle(fontSize: 15)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Precio de lista en USD. El CUP se calcula con la tasa de la tienda.',
            style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _usd,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'USD',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            onSubmitted: (_) => _guardar(),
          ),
          if (widget.usdSugerido != null) ...[
            const SizedBox(height: 6),
            Text(
              'USD general vigente: ${widget.usdSugerido!.toStringAsFixed(2)}',
              style: const TextStyle(
                fontSize: 11.5,
                color: AppColors.textSecondary,
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 6),
            Text(
              _error!,
              style: const TextStyle(fontSize: 12, color: AppColors.error),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _guardar,
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.primary,
            foregroundColor: Colors.white,
          ),
          child: const Text('Agregar'),
        ),
      ],
    );
  }
}

// =============================================================================
// Agregar por categoría
// =============================================================================

class _DialogoCategoria extends StatefulWidget {
  final int idLista;

  const _DialogoCategoria({required this.idLista});

  @override
  State<_DialogoCategoria> createState() => _DialogoCategoriaState();
}

class _DialogoCategoriaState extends State<_DialogoCategoria> {
  List<Map<String, dynamic>> _categorias = const [];
  List<Map<String, dynamic>> _subcategorias = const [];
  int? _idCategoria;
  int? _idSubcategoria;
  bool _soloNuevos = true;
  bool _cargando = true;
  bool _aplicando = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _cargarCategorias();
  }

  Future<void> _cargarCategorias() async {
    try {
      final categorias = await ProductService.getCategorias();
      if (!mounted) return;
      setState(() {
        _categorias = categorias;
        _cargando = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudieron leer las categorías: $error';
        _cargando = false;
      });
    }
  }

  Future<void> _cargarSubcategorias(int idCategoria) async {
    setState(() {
      _subcategorias = const [];
      _idSubcategoria = null;
    });
    try {
      final subcategorias = await ProductService.getSubcategorias(idCategoria);
      if (!mounted) return;
      setState(() => _subcategorias = subcategorias);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'No se pudieron leer las subcategorías: $error');
    }
  }

  Future<void> _aplicar() async {
    final idCategoria = _idCategoria;
    if (idCategoria == null) {
      setState(() => _error = 'Elige una categoría.');
      return;
    }
    setState(() {
      _aplicando = true;
      _error = null;
    });
    try {
      final resultado = await PriceListService.agregarCategoria(
        widget.idLista,
        idCategoria: idCategoria,
        idSubcategoria: _idSubcategoria,
        soloNuevos: _soloNuevos,
      );
      if (!mounted) return;
      Navigator.pop(context, resultado);
    } on PriceListException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.mensaje;
        _aplicando = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Agregar por categoría'),
      content: SizedBox(
        width: 460,
        child: _cargando
            ? const SizedBox(
                height: 80,
                child: Center(child: CircularProgressIndicator()),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Se agregan los productos de la categoría con su USD '
                    'general vigente. Los que no tengan USD general se '
                    'muestran y no se agregan.',
                    style: TextStyle(
                      fontSize: 12,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<int>(
                    initialValue: _idCategoria,
                    isDense: true,
                    decoration: const InputDecoration(
                      labelText: 'Categoría',
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      for (final categoria in _categorias)
                        DropdownMenuItem<int>(
                          value: categoria['id'] is num
                              ? (categoria['id'] as num).toInt()
                              : null,
                          child: Text(
                            (categoria['denominacion'] ?? '').toString(),
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                    ],
                    onChanged: (valor) {
                      setState(() => _idCategoria = valor);
                      if (valor != null) _cargarSubcategorias(valor);
                    },
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<int>(
                    initialValue: _idSubcategoria,
                    isDense: true,
                    decoration: const InputDecoration(
                      labelText: 'Subcategoría (opcional)',
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      for (final subcategoria in _subcategorias)
                        DropdownMenuItem<int>(
                          value: subcategoria['id'] is num
                              ? (subcategoria['id'] as num).toInt()
                              : null,
                          child: Text(
                            (subcategoria['denominacion'] ?? '').toString(),
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                    ],
                    onChanged: (valor) =>
                        setState(() => _idSubcategoria = valor),
                  ),
                  const SizedBox(height: 4),
                  SwitchListTile(
                    value: _soloNuevos,
                    onChanged: (valor) => setState(() => _soloNuevos = valor),
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Solo productos nuevos',
                      style: TextStyle(fontSize: 13),
                    ),
                    subtitle: const Text(
                      'Desactivado: actualiza el USD de los que ya están.',
                      style: TextStyle(fontSize: 11),
                    ),
                  ),
                  if (_error != null)
                    Text(
                      _error!,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.error,
                      ),
                    ),
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: _aplicando ? null : () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _aplicando ? null : _aplicar,
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.primary,
            foregroundColor: Colors.white,
          ),
          child: _aplicando
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text('Agregar'),
        ),
      ],
    );
  }
}

// =============================================================================
// Ajuste porcentual con vista previa
// =============================================================================

class _DialogoAjuste extends StatefulWidget {
  final int idLista;
  final List<PriceListItem> items;
  final List<int> seleccionados;
  final int totalLista;

  const _DialogoAjuste({
    required this.idLista,
    required this.items,
    required this.seleccionados,
    required this.totalLista,
  });

  @override
  State<_DialogoAjuste> createState() => _DialogoAjusteState();
}

class _DialogoAjusteState extends State<_DialogoAjuste> {
  final TextEditingController _porcentaje = TextEditingController(text: '10');
  bool _sobreSeleccion = false;
  bool _aplicando = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _sobreSeleccion = widget.seleccionados.isNotEmpty;
  }

  @override
  void dispose() {
    _porcentaje.dispose();
    super.dispose();
  }

  List<PriceListItem> get _alcance {
    if (_sobreSeleccion) {
      final ids = widget.seleccionados.toSet();
      return widget.items
          .where((item) => ids.contains(item.idProducto))
          .toList(growable: false);
    }
    return widget.items;
  }

  PriceListAjustePreview get _preview {
    final valor = double.tryParse(_porcentaje.text.trim().replaceAll(',', '.'));
    if (valor == null) {
      return const PriceListAjustePreview(
        porcentaje: 0,
        filas: [],
        error: 'Escribe un porcentaje numérico.',
      );
    }
    return previsualizarAjustePorcentaje(_alcance, valor);
  }

  Future<void> _aplicar() async {
    final preview = _preview;
    if (!preview.puedeConfirmar) {
      setState(() => _error = preview.error ?? 'Revisa la vista previa.');
      return;
    }
    setState(() {
      _aplicando = true;
      _error = null;
    });
    try {
      final resultado = await PriceListService.ajustePorcentaje(
        widget.idLista,
        porcentaje: preview.porcentaje,
        idsProducto: _sobreSeleccion ? widget.seleccionados : null,
      );
      if (!mounted) return;
      Navigator.pop(context, resultado);
    } on PriceListException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.mensaje;
        _aplicando = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    final visibles = preview.filasVisibles.take(40).toList(growable: false);
    return AlertDialog(
      title: const Text('Ajuste porcentual masivo'),
      content: SizedBox(
        width: 560,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                SizedBox(
                  width: 120,
                  child: TextField(
                    controller: _porcentaje,
                    autofocus: true,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: '%',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    style: const TextStyle(fontSize: 13),
                    onChanged: (_) => setState(() => _error = null),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Wrap(
                    spacing: 6,
                    children: [
                      ChoiceChip(
                        label: const Text(
                          'Toda la lista',
                          style: TextStyle(fontSize: 11.5),
                        ),
                        selected: !_sobreSeleccion,
                        onSelected: (_) =>
                            setState(() => _sobreSeleccion = false),
                      ),
                      ChoiceChip(
                        label: Text(
                          'Selección (${widget.seleccionados.length})',
                          style: const TextStyle(fontSize: 11.5),
                        ),
                        selected: _sobreSeleccion,
                        onSelected: widget.seleccionados.isEmpty
                            ? null
                            : (_) => setState(() => _sobreSeleccion = true),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              _sobreSeleccion
                  ? 'Se aplicará a ${preview.afectados} productos seleccionados.'
                  : 'Se aplicará a toda la lista (${widget.totalLista} productos). '
                      'La vista previa usa los ${widget.items.length} cargados.',
              style: const TextStyle(
                fontSize: 11.5,
                color: AppColors.textSecondary,
              ),
            ),
            if (preview.error != null) ...[
              const SizedBox(height: 8),
              PriceListErrorBanner(mensaje: preview.error!),
            ],
            if (preview.hayInvalidas) ...[
              const SizedBox(height: 8),
              const PriceListErrorBanner(
                mensaje:
                    'El ajuste deja algún precio en cero o negativo: el '
                    'servidor rechazaría el lote completo.',
              ),
            ],
            const SizedBox(height: 10),
            Container(
              decoration: BoxDecoration(
                border: Border.all(color: AppColors.border),
                borderRadius: BorderRadius.circular(8),
              ),
              constraints: const BoxConstraints(maxHeight: 240),
              child: Column(
                children: [
                  Container(
                    color: AppColors.surfaceVariant,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    child: const Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Producto',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 90,
                          child: Text(
                            'Anterior',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 90,
                          child: Text(
                            'Nuevo',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: visibles.isEmpty
                        ? const Center(
                            child: Padding(
                              padding: EdgeInsets.all(12),
                              child: Text(
                                'Ningún precio cambia con ese porcentaje.',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                            ),
                          )
                        : ListView.builder(
                            itemCount: visibles.length,
                            itemBuilder: (context, index) {
                              final fila = visibles[index];
                              return Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        fila.item.nombre,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 12),
                                      ),
                                    ),
                                    SizedBox(
                                      width: 90,
                                      child: Text(
                                        formatoMonto.format(fila.item.usd),
                                        style: const TextStyle(fontSize: 12),
                                      ),
                                    ),
                                    SizedBox(
                                      width: 90,
                                      child: Text(
                                        formatoMonto.format(fila.usdNuevo),
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: fila.valido
                                              ? AppColors.success
                                              : AppColors.error,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Vista previa de ${preview.afectados} productos · '
              '${preview.conCambio} cambian de precio. '
              'El ajuste se aplica al confirmar.',
              style: const TextStyle(
                fontSize: 11,
                color: AppColors.textSecondary,
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 6),
              Text(
                _error!,
                style: const TextStyle(fontSize: 12, color: AppColors.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _aplicando ? null : () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _aplicando || !preview.puedeConfirmar ? null : _aplicar,
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.primary,
            foregroundColor: Colors.white,
          ),
          child: _aplicando
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text('Aplicar ajuste'),
        ),
      ],
    );
  }
}

// =============================================================================
// Asignación de TPV
// =============================================================================

class _TpvTab extends StatefulWidget {
  final int idLista;
  final int idTienda;
  final bool puedeEditar;
  final VoidCallback onCambio;

  const _TpvTab({
    required this.idLista,
    required this.idTienda,
    required this.puedeEditar,
    required this.onCambio,
  });

  @override
  State<_TpvTab> createState() => _TpvTabState();
}

class _TpvTabState extends State<_TpvTab> {
  List<TpvPriceAssignment> _tpvs = const [];
  final Set<int> _seleccion = <int>{};
  bool _cargando = true;
  bool _guardando = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  void _snack(String mensaje, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(mensaje),
        backgroundColor: error ? AppColors.error : AppColors.success,
      ),
    );
  }

  Future<void> _cargar() async {
    setState(() {
      _cargando = true;
      _error = null;
    });
    try {
      final tpvs = await PriceListService.tpvsDeLaTienda(
        idTienda: widget.idTienda,
      );
      if (!mounted) return;
      setState(() {
        _tpvs = tpvs;
        _seleccion
          ..clear()
          ..addAll(
            tpvs
                .where((tpv) => tpv.idLista == widget.idLista)
                .map((tpv) => tpv.idTpv),
          );
        _cargando = false;
      });
    } on PriceListException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.mensaje;
        _cargando = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudieron leer los TPV: $error';
        _cargando = false;
      });
    }
  }

  List<TpvPriceAssignment> get _aReasignar => _tpvs
      .where(
        (tpv) =>
            _seleccion.contains(tpv.idTpv) &&
            tpv.idLista != null &&
            tpv.idLista != widget.idLista,
      )
      .toList(growable: false);

  Future<void> _guardar() async {
    final reasignar = _aReasignar;
    if (reasignar.isNotEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Cambiar la lista de estos TPV'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Estos TPV ya tienen otra lista. Al guardar cambiarán a esta:',
                  style: TextStyle(fontSize: 12.5),
                ),
                const SizedBox(height: 8),
                for (final tpv in reasignar)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Text(
                      '· ${tpv.denominacion} (ahora «${tpv.listaNombre ?? 'otra lista'}»)',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
              ),
              child: const Text('Cambiar de lista'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }

    setState(() => _guardando = true);
    try {
      final resultado = await PriceListService.asignarTpv(
        widget.idLista,
        _seleccion.toList(growable: false),
      );
      widget.onCambio();
      _snack(
        '${resultado.asignados} TPV asignados, '
        '${resultado.desasignados} desasignados',
      );
      await _cargar();
    } on PriceListException catch (error) {
      _snack(error.mensaje, error: true);
    } finally {
      if (mounted) setState(() => _guardando = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_cargando) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: PriceListErrorBanner(mensaje: _error!, onReintentar: _cargar),
      );
    }
    if (_tpvs.isEmpty) {
      return const PriceListEmptyState(
        icon: Icons.point_of_sale,
        titulo: 'La tienda no tiene TPV',
        subtitulo: 'Crea un TPV en Gestión de TPV para asignarle esta lista.',
      );
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Marca los TPV que usan esta lista. Un TPV tiene una sola lista '
                '(D1); los que no marques quedan sin lista y usan el precio general.',
                style: TextStyle(
                  fontSize: 11.5,
                  color: AppColors.textSecondary,
                ),
              ),
              if (_aReasignar.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppColors.warning.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: AppColors.warning.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Text(
                    '${_aReasignar.length} TPV cambiarán de lista: '
                    '${_aReasignar.map((tpv) => tpv.denominacion).join(', ')}',
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: _tpvs.length,
            itemBuilder: (context, index) {
              final tpv = _tpvs[index];
              final seleccionado = _seleccion.contains(tpv.idTpv);
              final otraLista =
                  tpv.idLista != null && tpv.idLista != widget.idLista;
              return CheckboxListTile(
                dense: true,
                value: seleccionado,
                onChanged: widget.puedeEditar
                    ? (valor) => setState(() {
                          if (valor == true) {
                            _seleccion.add(tpv.idTpv);
                          } else {
                            _seleccion.remove(tpv.idTpv);
                          }
                        })
                    : null,
                title: Text(
                  tpv.denominacion,
                  style: const TextStyle(fontSize: 13),
                ),
                subtitle: Text(
                  tpv.idLista == null
                      ? 'Sin lista (precio general)'
                      : tpv.idLista == widget.idLista
                          ? 'Esta lista'
                          : 'Tiene «${tpv.listaNombre ?? 'otra lista'}»',
                  style: TextStyle(
                    fontSize: 11,
                    color: otraLista
                        ? AppColors.warning
                        : AppColors.textSecondary,
                  ),
                ),
              );
            },
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(
              children: [
                Text(
                  '${_seleccion.length} de ${_tpvs.length} TPV',
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textSecondary,
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: widget.puedeEditar
                      ? () => setState(_seleccion.clear)
                      : null,
                  child: const Text('Desasignar todos'),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: widget.puedeEditar && !_guardando ? _guardar : null,
                  icon: _guardando
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.save_outlined, size: 16),
                  label: const Text(
                    'Guardar asignación',
                    style: TextStyle(fontSize: 12),
                  ),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                    minimumSize: const Size(0, 34),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

// =============================================================================
// Historial
// =============================================================================

class _HistorialTab extends StatefulWidget {
  final int idLista;
  final int idTienda;

  const _HistorialTab({required this.idLista, required this.idTienda});

  @override
  State<_HistorialTab> createState() => _HistorialTabState();
}

class _HistorialTabState extends State<_HistorialTab> {
  static const int _limite = 25;

  final TextEditingController _producto = TextEditingController();
  final TextEditingController _usuario = TextEditingController();

  PriceListHistorial? _paginaDatos;
  List<TpvPriceAssignment> _tpvs = const [];
  Map<int, String> _nombresProducto = const {};
  int? _idTpv;
  DateTime? _desde;
  DateTime? _hasta;
  int _pagina = 1;
  bool _cargando = true;
  String? _error;

  List<PriceListEvent> get _eventosFiltrados => filtrarEventos(
    _paginaDatos?.eventos ?? const [],
    uuidUsuario: _usuario.text,
    idTpv: _idTpv,
  );

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  @override
  void dispose() {
    _producto.dispose();
    _usuario.dispose();
    super.dispose();
  }

  Future<void> _cargar() async {
    setState(() {
      _cargando = true;
      _error = null;
    });
    try {
      final idProducto = int.tryParse(_producto.text.trim());
      final datos = await PriceListService.historial(
        widget.idLista,
        idProducto: idProducto,
        desde: _desde,
        hasta: _hasta,
        limite: _limite,
        pagina: _pagina,
      );
      // Nombres de producto y TPV solo para pintar el historial legible.
      final idsProducto = <int>{
        for (final evento in datos.eventos)
          if (evento.idProducto != null) evento.idProducto!,
      };
      Map<int, String> nombres = const {};
      if (idsProducto.isNotEmpty) {
        try {
          final productos = await PriceListService.productosPorIds(idsProducto);
          nombres = {
            for (final entrada in productos.entries)
              entrada.key: (entrada.value['denominacion'] ?? '').toString(),
          };
        } on PriceListException {
          nombres = const {}; // el historial se pinta con ids
        }
      }
      if (!mounted) return;
      setState(() {
        _paginaDatos = datos;
        _nombresProducto = nombres;
        _cargando = false;
      });
      if (_tpvs.isEmpty) {
        final tpvs = await PriceListService.tpvsDeLaTienda(
          idTienda: widget.idTienda,
        );
        if (!mounted) return;
        setState(() => _tpvs = tpvs);
      }
    } on PriceListException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.mensaje;
        _cargando = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudo leer el historial: $error';
        _cargando = false;
      });
    }
  }

  Future<void> _elegirFecha({required bool esDesde}) async {
    final inicial = (esDesde ? _desde : _hasta) ?? DateTime.now();
    final fecha = await showDatePicker(
      context: context,
      initialDate: inicial,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (fecha == null) return;
    setState(() {
      if (esDesde) {
        _desde = fecha;
        _pagina = 1;
      } else {
        _hasta = fecha;
        _pagina = 1;
      }
    });
    await _cargar();
  }

  String _nombreProducto(PriceListEvent evento) {
    final id = evento.idProducto;
    if (id == null) return '—';
    return _nombresProducto[id] ?? '#$id';
  }

  String _nombreTpv(PriceListEvent evento) {
    final id = evento.idTpv;
    if (id == null) return '—';
    for (final tpv in _tpvs) {
      if (tpv.idTpv == id) return tpv.denominacion;
    }
    return '#$id';
  }

  String _detalle(PriceListEvent evento) {
    final anterior = evento.usdAnterior;
    final nuevo = evento.usdNuevo;
    if (anterior != null && nuevo != null) {
      return 'USD ${formatoMonto.format(anterior)} → ${formatoMonto.format(nuevo)}';
    }
    if (nuevo != null) return 'USD ${formatoMonto.format(nuevo)}';
    if (anterior != null) return 'USD ${formatoMonto.format(anterior)}';
    final porcentaje = evento.porcentaje;
    if (porcentaje != null) return '${porcentaje.toStringAsFixed(2)} %';
    return '—';
  }

  @override
  Widget build(BuildContext context) {
    final datos = _paginaDatos;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
          child: Column(
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 150,
                    child: TextField(
                      controller: _producto,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Id producto',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      style: const TextStyle(fontSize: 12.5),
                      onSubmitted: (_) {
                        _pagina = 1;
                        _cargar();
                      },
                    ),
                  ),
                  SizedBox(
                    width: 170,
                    child: TextField(
                      controller: _usuario,
                      decoration: const InputDecoration(
                        labelText: 'Usuario (uuid)',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      style: const TextStyle(fontSize: 12.5),
                      onSubmitted: (_) => setState(() {}),
                    ),
                  ),
                  SizedBox(
                    width: 180,
                    child: DropdownButtonFormField<int>(
                      initialValue: _idTpv,
                      isDense: true,
                      decoration: const InputDecoration(
                        labelText: 'TPV',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      items: [
                        const DropdownMenuItem<int>(
                          value: null,
                          child: Text('Todos', style: TextStyle(fontSize: 12.5)),
                        ),
                        for (final tpv in _tpvs)
                          DropdownMenuItem<int>(
                            value: tpv.idTpv,
                            child: Text(
                              tpv.denominacion,
                              style: const TextStyle(fontSize: 12.5),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (valor) => setState(() => _idTpv = valor),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _elegirFecha(esDesde: true),
                    icon: const Icon(Icons.event, size: 15),
                    label: Text(
                      _desde == null
                          ? 'Desde'
                          : 'Desde ${_fmtFecha(_desde!)}',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _elegirFecha(esDesde: false),
                    icon: const Icon(Icons.event, size: 15),
                    label: Text(
                      _hasta == null
                          ? 'Hasta'
                          : 'Hasta ${_fmtFecha(_hasta!)}',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Aplicar filtros',
                    onPressed: () {
                      _pagina = 1;
                      _cargar();
                    },
                    icon: const Icon(Icons.refresh, size: 18),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              const Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Producto y fechas se filtran en el servidor. Usuario y TPV '
                  'se filtran sobre la página cargada (la RPC no los acepta).',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(child: _lista()),
        _pie(datos),
      ],
    );
  }

  Widget _lista() {
    if (_cargando) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: PriceListErrorBanner(mensaje: _error!, onReintentar: _cargar),
      );
    }
    final eventos = _eventosFiltrados;
    if (eventos.isEmpty) {
      return const PriceListEmptyState(
        icon: Icons.history,
        titulo: 'Sin eventos para esos filtros',
        subtitulo: 'Los cambios de la lista aparecen aquí agrupados por lote.',
      );
    }
    final grupos = agruparEventosPorLote(eventos);
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      itemCount: grupos.length,
      itemBuilder: (context, index) => _grupo(grupos[index]),
    );
  }

  Widget _grupo(PriceListEventLote grupo) {
    final primero = grupo.eventos.first;
    final fecha = grupo.fecha;
    final accent = grupo.esLote ? AppColors.info : AppColors.primary;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: PriceListSurface(
        accent: accent,
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    grupo.esLote
                        ? '${primero.accionLegible} · lote de ${grupo.eventos.length}'
                        : primero.accionLegible,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
                if (fecha != null)
                  Text(
                    '${_fmtFecha(fecha)} ${_fmtHora(fecha)}',
                    style: const TextStyle(
                      fontSize: 10.5,
                      color: AppColors.textSecondary,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                PriceListChip(
                  label: primero.origen,
                  icon: Icons.source_outlined,
                  color: AppColors.textSecondary,
                ),
                if (grupo.esLote)
                  PriceListChip(
                    label: 'id_lote ${grupo.idLote!.substring(0, 8)}',
                    icon: Icons.link,
                    color: AppColors.info,
                  ),
              ],
            ),
            const SizedBox(height: 6),
            for (final evento in grupo.eventos)
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _nombreProducto(evento),
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    ),
                    SizedBox(
                      width: 150,
                      child: Text(
                        _detalle(evento),
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 120,
                      child: Text(
                        _nombreTpv(evento),
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _pie(PriceListHistorial? datos) {
    final total = datos?.total ?? 0;
    final paginas = datos?.totalPaginas ?? 1;
    return Container(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        children: [
          Text(
            '$total eventos · página $_pagina de $paginas',
            style: const TextStyle(
              fontSize: 11.5,
              color: AppColors.textSecondary,
            ),
          ),
          const Spacer(),
          IconButton(
            tooltip: 'Anterior',
            onPressed: _pagina > 1
                ? () {
                    _pagina--;
                    _cargar();
                  }
                : null,
            icon: const Icon(Icons.chevron_left, size: 20),
          ),
          IconButton(
            tooltip: 'Siguiente',
            onPressed: _pagina < paginas
                ? () {
                    _pagina++;
                    _cargar();
                  }
                : null,
            icon: const Icon(Icons.chevron_right, size: 20),
          ),
        ],
      ),
    );
  }
}

String _fmtFecha(DateTime fecha) =>
    '${fecha.day.toString().padLeft(2, '0')}/'
    '${fecha.month.toString().padLeft(2, '0')}/${fecha.year}';

String _fmtHora(DateTime fecha) =>
    '${fecha.hour.toString().padLeft(2, '0')}:'
    '${fecha.minute.toString().padLeft(2, '0')}';
