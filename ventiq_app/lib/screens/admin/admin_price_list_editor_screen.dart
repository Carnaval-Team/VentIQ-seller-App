import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/admin_inventory_service.dart';
import '../../services/currency_service.dart';
import '../../services/moneda_venta_service.dart';
import '../../theme/ventiq_home_theme.dart';
import '../../utils/precio_lista_referencia.dart';

/// Editor de una lista de precios en Admin Lite (F6, §4.4).
///
/// Todo cambio se aplica de forma optimista con marca `pending_local` y entra
/// en la cola de Admin Lite con un `client_uuid` persistido antes de llamar a
/// la RPC. La lista la vuelve a validar el servidor (solo gerente y dueño).
class AdminPriceListEditorScreen extends StatefulWidget {
  const AdminPriceListEditorScreen({
    super.key,
    required this.idLista,
    this.nombreInicial,
  });

  final int idLista;
  final String? nombreInicial;

  @override
  State<AdminPriceListEditorScreen> createState() =>
      _AdminPriceListEditorScreenState();
}

class _AdminPriceListEditorScreenState extends State<AdminPriceListEditorScreen> {
  final _service = AdminInventoryService();
  final _searchCtrl = TextEditingController();

  late int _idLista = widget.idLista;
  Map<String, dynamic> _lista = const {};
  List<Map<String, dynamic>> _items = [];
  List<Map<String, dynamic>> _tpvs = [];
  Map<int, int> _asignaciones = {};
  final Set<int> _seleccionados = {};

  List<Map<String, dynamic>> _hits = [];
  bool _buscando = false;
  bool _loading = true;
  bool _seleccionando = false;
  double? _tasa;
  String? _metodo;

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _cargar() async {
    setState(() => _loading = true);
    try {
      final resuelto = await _service.resolvePriceListId(_idLista);
      final listas = await _service.listCachedPriceLists();
      var id = resuelto;
      var lista = listas.firstWhere(
        (l) => (l['id_lista'] as num?)?.toInt() == id,
        orElse: () => const <String, dynamic>{},
      );
      if (lista.isEmpty && resuelto != _idLista) {
        id = _idLista;
        lista = listas.firstWhere(
          (l) => (l['id_lista'] as num?)?.toInt() == id,
          orElse: () => const <String, dynamic>{},
        );
      }
      final items = await _service.listCachedPriceListItems(id);
      final tpvs = await _service.listCachedTpvs();
      final asignaciones = await _service.listCachedPriceListTpvAssignments();
      final meta = await _service.priceListMeta();
      var tasa =
          (lista['tasa'] as num?)?.toDouble() ??
          (meta['tasa'] as num?)?.toDouble();
      final metodo =
          lista['metodo_redondeo']?.toString() ??
          meta['metodo_redondeo']?.toString();
      if (tasa == null || tasa <= 0) {
        // La caché de listas puede no existir aún (dispositivo recién
        // preparado): la tasa cacheada del sync sirve para la referencia.
        try {
          final cache = await CurrencyService.getRate('USD', 'CUP');
          if (cache > 0) tasa = cache;
        } catch (_) {
          // Sin tasa: se avisa en la pantalla (D15).
        }
      }
      if (!mounted) return;
      setState(() {
        _idLista = id;
        _lista = lista;
        _items = items;
        _tpvs = tpvs;
        _asignaciones = asignaciones;
        _tasa = tasa;
        _metodo = metodo;
        _seleccionados.removeWhere(
          (id) => !items.any((i) => (i['id_producto'] as num?)?.toInt() == id),
        );
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      _error('No se pudo cargar la lista: $e');
    }
  }

  String get _nombre =>
      _lista['nombre']?.toString() ??
      widget.nombreInicial ??
      'Lista #$_idLista';

  void _error(String texto) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(texto),
        backgroundColor: Colors.red,
        duration: const Duration(seconds: 6),
      ),
    );
  }

  void _aviso(String texto) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(texto)),
    );
  }

  void _resultado(Map<String, dynamic> resultado) {
    final idempotente = resultado['idempotent'] == true;
    final pendiente = resultado['pendiente'] == true;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          idempotente
              ? 'Ya estaba aplicado en el servidor (replay idempotente)'
              : pendiente
              ? 'Aplicado en local · en cola para el servidor'
              : 'Aplicado en el servidor',
        ),
        backgroundColor: idempotente ? Colors.blue : Colors.green,
      ),
    );
  }

  /// Ejecuta una operación de la cola y recarga la caché local.
  Future<void> _ejecutar(
    Future<Map<String, dynamic>> Function() operacion,
  ) async {
    try {
      final resultado = await operacion();
      if (!mounted) return;
      _resultado(resultado);
      await _cargar();
    } on AdminOpRechazada catch (e) {
      if (!mounted) return;
      _error('Rechazada y no reintentable: ${e.motivo}');
      await _cargar();
    } catch (e) {
      if (!mounted) return;
      _error(e.toString());
    }
  }

  // --- Cabecera ---

  Future<void> _editarCabecera() async {
    final nombreCtrl = TextEditingController(text: _nombre);
    final descCtrl = TextEditingController(
      text: _lista['descripcion']?.toString() ?? '',
    );
    var activa = _lista['es_activa'] != false;
    final datos = await showDialog<Map<String, dynamic>>(
      context: context,
      builder:
          (ctx) => StatefulBuilder(
            builder:
                (ctx, setLocal) => AlertDialog(
                  title: const Text('Cabecera de la lista'),
                  content: SingleChildScrollView(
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
                            labelText: 'Descripción',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Activa'),
                          value: activa,
                          onChanged: (v) => setLocal(() => activa = v),
                        ),
                      ],
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Cancelar'),
                    ),
                    FilledButton(
                      onPressed:
                          () => Navigator.pop(ctx, {
                            'nombre': nombreCtrl.text,
                            'descripcion': descCtrl.text,
                            'es_activa': activa,
                          }),
                      child: const Text('Guardar'),
                    ),
                  ],
                ),
          ),
    );
    if (datos == null) return;
    await _ejecutar(
      () => _service.savePriceList(
        idLista: _idLista,
        nombre: datos['nombre']?.toString() ?? '',
        descripcion: datos['descripcion']?.toString(),
        esActiva: datos['es_activa'] == true,
      ),
    );
  }

  // --- Productos ---

  Future<void> _buscar(String q) async {
    final texto = q.trim();
    if (texto.isEmpty) {
      setState(() => _hits = []);
      return;
    }
    setState(() => _buscando = true);
    final hits = await _service.listCachedProducts(query: texto);
    if (!mounted) return;
    setState(() {
      _hits = hits.take(20).toList();
      _buscando = false;
    });
  }

  Future<void> _agregarProducto(Map<String, dynamic> producto) async {
    final idProducto = (producto['id'] as num?)?.toInt();
    if (idProducto == null) return;
    final usdGeneral = (producto['precio_venta_usd'] as num?)?.toDouble();
    final ctrl = TextEditingController(
      text: usdGeneral != null && usdGeneral > 0
          ? usdGeneral.toStringAsFixed(2)
          : '',
    );
    final usd = await showDialog<double>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(producto['denominacion']?.toString() ?? 'Producto'),
            content: TextField(
              controller: ctrl,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
              ],
              decoration: const InputDecoration(
                labelText: 'Precio de lista (USD)',
                helperText: 'El CUP lo calcula el servidor con la tasa',
                border: OutlineInputBorder(),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancelar'),
              ),
              FilledButton(
                onPressed:
                    () => Navigator.pop(
                      ctx,
                      double.tryParse(ctrl.text.replaceAll(',', '.')),
                    ),
                child: const Text('Agregar'),
              ),
            ],
          ),
    );
    if (usd == null || usd <= 0) return;
    await _ejecutar(
      () => _service.savePriceListItems(
        idLista: _idLista,
        items: [
          {'id_producto': idProducto, 'usd': usd},
        ],
      ),
    );
    _searchCtrl.clear();
    if (mounted) setState(() => _hits = []);
  }

  Future<void> _editarUsd(Map<String, dynamic> item) async {
    final idProducto = (item['id_producto'] as num?)?.toInt();
    if (idProducto == null) return;
    final ctrl = TextEditingController(
      text: (item['usd'] as num?)?.toDouble().toStringAsFixed(2) ?? '',
    );
    final valor = await showDialog<double>(
      context: context,
      builder:
          (ctx) => StatefulBuilder(
            builder:
                (ctx, setLocal) => AlertDialog(
                  title: Text(
                    item['nombre']?.toString() ?? 'Producto #$idProducto',
                  ),
                  content: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextField(
                        controller: ctrl,
                        autofocus: true,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(
                            RegExp(r'[0-9.,]'),
                          ),
                        ],
                        onChanged: (_) => setLocal(() {}),
                        decoration: const InputDecoration(
                          labelText: 'Precio de lista (USD)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _textoCup(valorPreview: ctrl.text),
                        style: TextStyle(
                          fontSize: 12,
                          color: VentiqHomeTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Cancelar'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, -1),
                      child: const Text(
                        'Quitar de la lista',
                        style: TextStyle(color: Colors.red),
                      ),
                    ),
                    FilledButton(
                      onPressed:
                          () => Navigator.pop(
                            ctx,
                            double.tryParse(ctrl.text.replaceAll(',', '.')),
                          ),
                      child: const Text('Guardar'),
                    ),
                  ],
                ),
          ),
    );
    if (valor == null) return;
    await _ejecutar(
      () => _service.savePriceListItems(
        idLista: _idLista,
        items: [
          {'id_producto': idProducto, 'usd': valor < 0 ? null : valor},
        ],
      ),
    );
  }

  String _textoCup({String? valorPreview}) {
    if (_tasa == null) {
      return 'La tienda no tiene tasa USD→CUP vigente: estos productos no se '
          'podrán vender en CUP (D15).';
    }
    final texto = valorPreview ?? '';
    final usd = double.tryParse(texto.replaceAll(',', '.'));
    if (usd == null || usd <= 0) {
      return 'CUP de referencia: se calcula con la tasa $_tasa '
          '(${_metodo ?? metodoRedondeoPorDefecto})';
    }
    final cup = cupReferenciaLista(usd: usd, tasa: _tasa, metodo: _metodo);
    return 'CUP de referencia: '
        '${cup == null ? '—' : MonedaVentaService.formatearPrecio(cup, conSimbolo: true)} '
        '· tasa $_tasa · ${_metodo ?? metodoRedondeoPorDefecto}';
  }

  Future<void> _quitarSeleccionados() async {
    if (_seleccionados.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: const Text('Quitar de la lista'),
            content: Text(
              'Se quitarán ${_seleccionados.length} producto(s) de esta lista. '
              'Los precios generales no se tocan.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancelar'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                style: FilledButton.styleFrom(backgroundColor: Colors.red),
                child: const Text('Quitar'),
              ),
            ],
          ),
    );
    if (ok != true) return;
    final ids = _seleccionados.toList();
    await _ejecutar(
      () => _service.savePriceListItems(
        idLista: _idLista,
        items: [
          for (final id in ids) {'id_producto': id, 'usd': null},
        ],
      ),
    );
    if (mounted) setState(() => _seleccionados.clear());
  }

  Future<void> _ajustePorcentaje() async {
    final aSeleccion = _seleccionados.isNotEmpty;
    final ctrl = TextEditingController();
    final pct = await showDialog<double>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: const Text('Ajuste porcentual'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  aSeleccion
                      ? 'Se aplicará a ${_seleccionados.length} producto(s) '
                          'seleccionado(s).'
                      : 'Se aplicará a toda la lista (${_items.length} '
                          'producto(s)).',
                  style: TextStyle(
                    fontSize: 12,
                    color: VentiqHomeTheme.textSecondary,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: ctrl,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(
                    signed: true,
                    decimal: true,
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[-0-9.,]')),
                  ],
                  decoration: const InputDecoration(
                    labelText: 'Porcentaje (ej. 10 o -5)',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancelar'),
              ),
              FilledButton(
                onPressed:
                    () => Navigator.pop(
                      ctx,
                      double.tryParse(ctrl.text.replaceAll(',', '.')),
                    ),
                child: const Text('Aplicar'),
              ),
            ],
          ),
    );
    if (pct == null) return;
    await _ejecutar(
      () => _service.adjustPriceListPercent(
        idLista: _idLista,
        porcentaje: pct,
        idsProducto: aSeleccion ? _seleccionados.toList() : null,
      ),
    );
  }

  Future<void> _agregarCategoria() async {
    final categorias = await _service.listCachedCategories();
    if (!mounted) return;
    if (categorias.isEmpty) {
      _error('Sin categorías en caché. Sincroniza el catálogo primero.');
      return;
    }
    final elegida = await showDialog<Map<String, dynamic>>(
      context: context,
      builder:
          (ctx) => SimpleDialog(
            title: const Text('Agregar por categoría'),
            children: [
              for (final c in categorias)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, c),
                  child: Text(
                    c['denominacion']?.toString() ??
                        c['name']?.toString() ??
                        'Categoría',
                  ),
                ),
            ],
          ),
    );
    if (elegida == null) return;
    final idCategoria = (elegida['id'] as num?)?.toInt();
    if (idCategoria == null) return;
    try {
      final resultado = await _service.addPriceListCategory(
        idLista: _idLista,
        idCategoria: idCategoria,
      );
      final agregados = (resultado['agregados'] as num?)?.toInt() ?? 0;
      final sinPrecio = resultado['sin_precio_usd'];
      final nSin = sinPrecio is List ? sinPrecio.length : 0;
      if (!mounted) return;
      _aviso(
        'Agregados $agregados'
        '${nSin > 0 ? ' · $nSin sin USD general (no se agregaron)' : ''}'
        '${resultado['pendiente'] == true ? ' · en cola' : ''}',
      );
      await _cargar();
    } on AdminOpRechazada catch (e) {
      if (!mounted) return;
      _error('Rechazada y no reintentable: ${e.motivo}');
      await _cargar();
    } catch (e) {
      if (!mounted) return;
      _error(e.toString());
    }
  }

  Future<void> _asignarTpvs() async {
    final tpvs = _tpvs;
    if (tpvs.isEmpty) {
      _error('Sin TPV en caché. Sincroniza TPVs y vendedores primero.');
      return;
    }
    final listas = await _service.listCachedPriceLists();
    if (!mounted) return;
    final nombresListas = <int, String>{
      for (final l in listas)
        if ((l['id_lista'] as num?)?.toInt() != null)
          (l['id_lista'] as num).toInt(): l['nombre']?.toString() ?? '',
    };
    final seleccion = <int>{
      for (final e in _asignaciones.entries)
        if (e.value == _idLista) e.key,
    };
    final resultado = await showDialog<Set<int>>(
      context: context,
      builder:
          (ctx) => StatefulBuilder(
            builder:
                (ctx, setLocal) => AlertDialog(
                  title: const Text('TPV con esta lista'),
                  content: SizedBox(
                    width: 380,
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final t in tpvs)
                          () {
                            final idTpv = (t['id'] as num?)?.toInt();
                            if (idTpv == null) {
                              return const SizedBox.shrink();
                            }
                            final otra = _asignaciones[idTpv];
                            final ocupado =
                                otra != null && otra != _idLista;
                            return CheckboxListTile(
                              dense: true,
                              value: seleccion.contains(idTpv),
                              title: Text(
                                t['denominacion']?.toString() ?? 'TPV $idTpv',
                              ),
                              subtitle:
                                  ocupado
                                      ? Text(
                                        'Ya tiene: '
                                        '${nombresListas[otra] ?? 'otra lista'}',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: Colors.orange.shade800,
                                        ),
                                      )
                                      : null,
                              onChanged:
                                  ocupado
                                      ? null
                                      : (v) => setLocal(() {
                                        if (v == true) {
                                          seleccion.add(idTpv);
                                        } else {
                                          seleccion.remove(idTpv);
                                        }
                                      }),
                            );
                          }(),
                      ],
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Cancelar'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx, seleccion),
                      child: const Text('Asignar'),
                    ),
                  ],
                ),
          ),
    );
    if (resultado == null) return;
    await _ejecutar(
      () => _service.assignPriceListTpvs(
        idLista: _idLista,
        idsTpv: resultado.toList(),
      ),
    );
  }

  // --- UI ---

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Scaffold(
        appBar: AppBar(
          title: Text(_nombre, overflow: TextOverflow.ellipsis),
          backgroundColor: VentiqHomeTheme.primary,
          foregroundColor: Colors.white,
          actions: [
            IconButton(
              tooltip: 'Cabecera',
              onPressed: _loading ? null : _editarCabecera,
              icon: const Icon(Icons.edit_outlined),
            ),
            IconButton(
              tooltip: 'TPV asignados',
              onPressed: _loading ? null : _asignarTpvs,
              icon: const Icon(Icons.point_of_sale),
            ),
            IconButton(
              tooltip: 'Agregar por categoría',
              onPressed: _loading ? null : _agregarCategoria,
              icon: const Icon(Icons.category_outlined),
            ),
            IconButton(
              tooltip: 'Ajuste porcentual',
              onPressed: _loading ? null : _ajustePorcentaje,
              icon: const Icon(Icons.percent),
            ),
            IconButton(
              tooltip: _seleccionando ? 'Salir de selección' : 'Seleccionar',
              onPressed:
                  _loading
                      ? null
                      : () => setState(() {
                        _seleccionando = !_seleccionando;
                        if (!_seleccionando) _seleccionados.clear();
                      }),
              icon: Icon(
                _seleccionando
                    ? Icons.check_box
                    : Icons.check_box_outline_blank,
              ),
            ),
          ],
        ),
        body: _loading ? const Center(child: CircularProgressIndicator()) : _body(),
        bottomNavigationBar:
            _seleccionando && _seleccionados.isNotEmpty
                ? _barraSeleccion()
                : null,
      ),
    );
  }

  Widget _body() {
    return Column(
      children: [
        if (_tasa == null)
          Material(
            color: VentiqHomeTheme.warning.withValues(alpha: 0.12),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Text(
                'La tienda no tiene tasa USD→CUP vigente: el CUP de referencia '
                'no se puede calcular y estos productos no se venderán en CUP.',
                style: TextStyle(fontSize: 12),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          child: Column(
            children: [
              TextField(
                controller: _searchCtrl,
                decoration: InputDecoration(
                  hintText: 'Buscar producto para agregar (nombre o SKU)',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon:
                      _buscando
                          ? const Padding(
                            padding: EdgeInsets.all(12),
                            child: SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                          : null,
                  border: const OutlineInputBorder(),
                ),
                onChanged: _buscar,
              ),
              if (_hits.isNotEmpty)
                Card(
                  margin: const EdgeInsets.only(top: 8),
                  child: Column(
                    children: [
                      for (final p in _hits)
                        ListTile(
                          dense: true,
                          title: Text(p['denominacion']?.toString() ?? ''),
                          subtitle: Text(
                            [
                              if (p['sku'] != null) 'SKU ${p['sku']}',
                              'USD general: '
                                  '${(p['precio_venta_usd'] as num?)?.toDouble().toStringAsFixed(2) ?? '—'}',
                            ].join(' · '),
                          ),
                          trailing: const Icon(Icons.add, size: 18),
                          onTap: () => _agregarProducto(p),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child:
              _items.isEmpty
                  ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        'La lista no tiene productos. Busca uno arriba o usa '
                        '«Agregar por categoría».',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: VentiqHomeTheme.textSecondary),
                      ),
                    ),
                  )
                  : ListView.separated(
                    itemCount: _items.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, i) => _filaItem(_items[i]),
                  ),
        ),
        if (_items.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _ajustePorcentaje,
                    icon: const Icon(Icons.percent, size: 18),
                    label: Text(
                      _seleccionados.isEmpty
                          ? 'Ajuste % a la lista'
                          : 'Ajuste % (${_seleccionados.length})',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed:
                        _seleccionados.isEmpty ? null : _quitarSeleccionados,
                    icon: const Icon(Icons.delete_outline, size: 18),
                    label: Text(
                      'Quitar (${_seleccionados.length})',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _barraSeleccion() {
    return BottomAppBar(
      child: Row(
        children: [
          Expanded(
            child: Text(
              '${_seleccionados.length} seleccionado(s)',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          TextButton.icon(
            onPressed: _ajustePorcentaje,
            icon: const Icon(Icons.percent),
            label: const Text('Ajuste %'),
          ),
          TextButton.icon(
            onPressed: _quitarSeleccionados,
            icon: const Icon(Icons.delete_outline, color: Colors.red),
            label: const Text(
              'Quitar',
              style: TextStyle(color: Colors.red),
            ),
          ),
        ],
      ),
    );
  }

  Widget _filaItem(Map<String, dynamic> item) {
    final idProducto = (item['id_producto'] as num?)?.toInt() ?? 0;
    final usd = (item['usd'] as num?)?.toDouble();
    final cup = cupReferenciaLista(usd: usd ?? 0, tasa: _tasa, metodo: _metodo);
    final pendiente = item['pending_local'] == true;
    final error = item['error_local']?.toString();
    final seleccionado = _seleccionados.contains(idProducto);

    return ListTile(
      leading:
          _seleccionando
              ? Checkbox(
                value: seleccionado,
                onChanged: (v) {
                  setState(() {
                    if (v == true) {
                      _seleccionados.add(idProducto);
                    } else {
                      _seleccionados.remove(idProducto);
                    }
                  });
                },
              )
              : const Icon(Icons.sell_outlined, size: 20),
      title: Text(
        item['nombre']?.toString() ?? 'Producto #$idProducto',
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        [
          'USD ${usd?.toStringAsFixed(2) ?? '—'}',
          cup != null
              ? 'CUP ref. ${MonedaVentaService.formatearPrecio(cup, conSimbolo: true)}'
              : 'sin tasa USD→CUP',
          if (item['sku'] != null) 'SKU ${item['sku']}',
          if (pendiente) 'pendiente sync',
          if (error != null && error.isNotEmpty) 'rechazado: $error',
        ].join(' · '),
        style: TextStyle(
          fontSize: 12,
          color:
              (error != null && error.isNotEmpty)
                  ? Colors.red.shade800
                  : pendiente
                  ? Colors.orange.shade900
                  : VentiqHomeTheme.textSecondary,
        ),
      ),
      trailing: Text(
        usd == null ? '—' : '\$${usd.toStringAsFixed(2)}',
        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
      ),
      onTap:
          _seleccionando
              ? () => setState(() {
                if (seleccionado) {
                  _seleccionados.remove(idProducto);
                } else {
                  _seleccionados.add(idProducto);
                }
              })
              : () => _editarUsd(item),
    );
  }
}
