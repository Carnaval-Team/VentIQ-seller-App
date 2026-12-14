import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_colors.dart';
import '../models/wapi_catalogo_producto.dart';
import '../services/wapi_catalogo_service.dart';
import '../widgets/admin_navigation_chrome.dart';
import '../widgets/admin_drawer.dart';

/// Tamaño de página efectivo del selector de productos.
///
/// Única fuente de verdad: se usa en el `p_limite` que se manda a
/// `fn_wapi_catalogo_tienda` y para pedir "cargar más". No hay ninguna otra
/// constante de paginación.
const int kWapiProductSelectorPageSize = 20;

/// `fn_wapi_catalogo_tienda` devuelve `total_count` exacto en cada fila.
///
/// Por eso "quedan páginas" ya no se deduce del tamaño de la página: se compara
/// lo cargado con el total. `totalCount <= 0` significa "sin datos" (no
/// "infinitas páginas"): no se inventa un total.
bool wapiHayMas(int cargados, int totalCount) =>
    totalCount > 0 && cargados < totalCount;

/// Siguiente `offset`: avanza por las filas que el servidor entregó.
///
/// La RPC ya garantiza una fila por producto (D7), pero la deduplicación de
/// cliente sigue existiendo como red de seguridad: si descartara filas, el
/// offset debe seguir apuntando a donde el servidor cortó.
int wapiSiguienteOffset(int offsetActual, int filasDevueltas) =>
    offsetActual + (filasDevueltas < 0 ? 0 : filasDevueltas);

/// Concatena [nuevas] detrás de [actuales] conservando el orden y descartando
/// todo producto cuyo `idProducto` ya esté presente.
List<WapiCatalogoProducto> wapiFusionarSinDuplicados(
  List<WapiCatalogoProducto> actuales,
  Iterable<WapiCatalogoProducto> nuevas,
) {
  final vistos = <int>{};
  final salida = <WapiCatalogoProducto>[];
  for (final p in actuales) {
    if (vistos.add(p.idProducto)) salida.add(p);
  }
  for (final p in nuevas) {
    if (vistos.add(p.idProducto)) salida.add(p);
  }
  return salida;
}

/// Estado de paginación del selector, aislado de la UI para poder probarlo
/// sin red.
class WapiPaginacion {
  WapiPaginacion({this.pageSize = kWapiProductSelectorPageSize});

  final int pageSize;

  /// Filas ya entregadas por el servidor para la consulta vigente. Es el
  /// `p_offset` de la siguiente página.
  int offset = 0;

  /// `total_count` de la última página (mismo valor en todas las filas).
  int totalCount = 0;

  /// `true` mientras lo cargado no alcance el total del servidor.
  bool hayMas = false;

  /// Productos ya fusionados y sin duplicados, en el orden del servidor.
  List<WapiCatalogoProducto> items = <WapiCatalogoProducto>[];

  /// Nueva búsqueda, cambio de alcance, refresco o reintento: se olvida todo
  /// (items, offset, total y "hay más") para no arrastrar estado de la
  /// consulta anterior.
  void reiniciar() {
    offset = 0;
    totalCount = 0;
    hayMas = false;
    items = <WapiCatalogoProducto>[];
  }

  /// Aplica una página devuelta por la RPC: fusiona sin duplicar, avanza el
  /// offset por filas del servidor y decide si queda algo por traer.
  void aplicarPagina(List<WapiCatalogoProducto> pagina, {int? total}) {
    items = wapiFusionarSinDuplicados(items, pagina);
    offset = wapiSiguienteOffset(offset, pagina.length);
    // El total manda si viene explícito; si no, se toma de la fila y, cuando
    // la página no lo trae (backend viejo), se conserva el conocido.
    final int t;
    if (total != null) {
      t = total;
    } else if (pagina.isEmpty) {
      t = totalCount;
    } else {
      final deFila = pagina.first.totalCount;
      t = deFila > 0 ? deFila : totalCount;
    }
    totalCount = t < 0 ? 0 : t;
    hayMas = wapiHayMas(items.length, totalCount);
  }
}

/// Ids de [productos] que se pueden difundir (misma regla que la tarjeta),
/// recortados a [tope] y sin repetir.
List<int> wapiIdsSeleccionables(
  Iterable<WapiCatalogoProducto> productos, {
  required int tope,
}) {
  final salida = <int>[];
  final vistos = <int>{};
  for (final p in productos) {
    if (salida.length >= tope) break;
    if (!p.publicable) continue;
    if (vistos.add(p.idProducto)) salida.add(p.idProducto);
  }
  return salida;
}

/// Efecto de D9 sobre una cantidad de productos a difundir.
enum WapiTopeSeleccion {
  /// Menos de [kAvisoProductosDifusion]: se selecciona sin preguntar.
  permite,

  /// Entre [kAvisoProductosDifusion] y [kMaxProductosDifusion]: se avisa y se
  /// pide confirmación.
  aviso,

  /// [kMaxProductosDifusion] o más: se bloquea y se pide acotar el alcance.
  bloqueo,
}

/// Regla D9 (solo cliente; el backend no la impone).
WapiTopeSeleccion seleccionarTodoTope(int cantidad) {
  if (cantidad >= kMaxProductosDifusion) return WapiTopeSeleccion.bloqueo;
  if (cantidad >= kAvisoProductosDifusion) return WapiTopeSeleccion.aviso;
  return WapiTopeSeleccion.permite;
}

/// Alcance normalizado al cambiar de almacén.
///
/// Una ubicación siempre pertenece a un almacén: al cambiar de almacén (o
/// volver a "Toda la tienda") la ubicación se descarta en vez de quedar
/// apuntando a otro almacén.
({int? idAlmacen, int? idUbicacion}) wapiAlcanceNormalizado({
  required int? idAlmacenActual,
  required int? idAlmacenNuevo,
  int? idUbicacionNueva,
}) {
  if (idAlmacenNuevo == null) {
    return (idAlmacen: null, idUbicacion: null);
  }
  return (
    idAlmacen: idAlmacenNuevo,
    idUbicacion:
        idAlmacenNuevo == idAlmacenActual ? idUbicacionNueva : null,
  );
}

/// Modo del selector:
///  - manual: el padre lo abre con push y, al "Continuar",
///    retorna un [WapiProductSelection] vía Navigator.pop.
///  - schedule: idéntico, pero el texto del botón cambia.
enum WapiProductSelectorMode { manual, schedule }

/// Lo que el selector devuelve al padre al confirmar.
///
/// Antes sólo devolvía `List<int>`, así que la decisión "sólo disponibles"
/// (el usuario descarta los agotados) y el alcance elegido se perdían al cerrar
/// la pantalla y nunca llegaban al backend.
class WapiProductSelection {
  final List<int> ids;

  /// Si es `true`, la programación/envío debe re-filtrar en el backend y
  /// descartar los productos que estén agotados en el momento del envío.
  final bool soloDisponibles;

  /// Alcance con el que se hizo la selección (`null` = toda la tienda).
  final int? idAlmacen;
  final int? idUbicacion;

  const WapiProductSelection({
    required this.ids,
    this.soloDisponibles = false,
    this.idAlmacen,
    this.idUbicacion,
  });
}

/// Selector multi-select de productos para difundir por WhatsApp.
///
/// Datos vienen de `fn_wapi_catalogo_tienda` (precio vigente, promo y stock del
/// alcance). Sólo se muestran productos publicables: imagen pública (WAPI
/// requiere URL), nombre y precio vigente.
class WapiProductSelectorScreen extends StatefulWidget {
  final int idTienda;
  final WapiProductSelectorMode mode;
  final Set<int> initialSelected;

  /// Preferencia "solo disponibles" con la que abre la pantalla.
  ///
  /// `null` = el padre no opina (envío manual): se reusa la última decisión
  /// guardada en caché para esta tienda/modo. Un valor explícito (editar una
  /// programación) manda sobre la caché.
  final bool? initialSoloDisponibles;

  /// Alcance inicial. `null` en ambos = toda la tienda (paridad con lo que se
  /// anunciaba antes de existir el alcance).
  final int? initialIdAlmacen;
  final int? initialIdUbicacion;

  const WapiProductSelectorScreen({
    super.key,
    required this.idTienda,
    this.mode = WapiProductSelectorMode.manual,
    this.initialSelected = const {},
    this.initialSoloDisponibles,
    this.initialIdAlmacen,
    this.initialIdUbicacion,
  });

  @override
  State<WapiProductSelectorScreen> createState() =>
      _WapiProductSelectorScreenState();
}

class _WapiProductSelectorScreenState extends State<WapiProductSelectorScreen> {
  static const int _pageSize = kWapiProductSelectorPageSize;
  static const String _prefsPrefix = 'wapi_product_selection';

  final WapiCatalogoService _catalogo = WapiCatalogoService();
  final Set<int> _selected = {};
  final TextEditingController _searchCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();

  /// Items ya fusionados (sin duplicados), offset del servidor y total.
  /// Ver [WapiPaginacion].
  final WapiPaginacion _pag = WapiPaginacion(pageSize: _pageSize);
  List<WapiCatalogoProducto> get _items => _pag.items;
  bool get _hasMore => _pag.hayMas;

  /// Generación de la consulta vigente: descarta respuestas de una búsqueda o
  /// alcance anterior que lleguen tarde y no mezclan catálogos.
  int _peticion = 0;

  bool _loadingInitial = true;
  bool _loadingMore = false;
  bool _seleccionandoTodo = false;
  String? _error;
  String _query = '';
  Timer? _debounce;

  /// Filtro local (no toca la RPC): oculta del listado los productos sin stock.
  /// No altera la selección ya hecha.
  bool _hideSinStock = false;

  /// Decisión del usuario: enviar sólo productos con stock. A diferencia de
  /// [_hideSinStock] (puramente visual) esta preferencia SÍ viaja al backend,
  /// que re-filtra con el stock del momento del envío.
  bool _soloDisponibles = false;

  /// Alcance vigente (D1). `null` en ambos = toda la tienda.
  int? _idAlmacen;
  int? _idUbicacion;

  List<WapiCatalogoAlmacen> _almacenes = <WapiCatalogoAlmacen>[];
  List<WapiCatalogoUbicacion> _ubicaciones = <WapiCatalogoUbicacion>[];
  bool _cargandoUbicaciones = false;

  /// Fallo leyendo almacenes/ubicaciones. No bloquea el catálogo: la consulta
  /// puede seguir en "Toda la tienda"; solo se pierde el acotado.
  String? _errorAlcance;

  @override
  void initState() {
    super.initState();
    _selected.addAll(widget.initialSelected);
    _soloDisponibles = widget.initialSoloDisponibles ?? false;
    _idAlmacen = widget.initialIdAlmacen;
    _idUbicacion =
        widget.initialIdAlmacen == null ? null : widget.initialIdUbicacion;
    _scrollCtrl.addListener(_onScroll);
    // Si el padre no pasó selección previa, recuperamos la última guardada
    // en cache para esta tienda/modo/alcance.
    if (widget.initialSelected.isEmpty) _restoreCachedSelection();
    _restoreCachedSoloDisponibles();
    _cargarAlmacenes();
    if (_idAlmacen != null) _cargarUbicaciones(_idAlmacen!);
    _reload();
  }

  /// Clave de cache: separada por tienda, modo (manual vs programado) y
  /// alcance, así "enviar ahora" y los programados no se pisan entre sí y una
  /// selección de un alcance no reaparece en otro.
  String get _prefsKey => '${_prefsPrefix}_${widget.idTienda}_${widget.mode.name}'
      '_${_idAlmacen ?? 'todos'}_${_idUbicacion ?? 'todas'}';

  /// Clave aparte para la preferencia "solo disponibles": se guarda aunque no
  /// haya ids seleccionados y no depende del alcance.
  String get _prefsKeySoloDisponibles =>
      '${_prefsPrefix}_${widget.idTienda}_${widget.mode.name}_solo_disponibles';

  Future<void> _restoreCachedSoloDisponibles() async {
    // El padre tiene la última palabra (p. ej. la programación ya guardada).
    if (widget.initialSoloDisponibles != null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final v = prefs.getBool(_prefsKeySoloDisponibles);
      if (v == null || !mounted) return;
      setState(() => _soloDisponibles = v);
    } catch (_) {
      // cache best-effort
    }
  }

  Future<void> _restoreCachedSelection() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getStringList(_prefsKey);
      if (raw == null || raw.isEmpty || !mounted) return;
      final ids = raw.map((e) => int.tryParse(e)).whereType<int>().toSet();
      if (ids.isEmpty) return;
      setState(() => _selected.addAll(ids));
    } catch (_) {
      // cache es best-effort: si falla, se abre sin preselección
    }
  }

  Future<void> _persistSelection() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_selected.isEmpty) {
        await prefs.remove(_prefsKey);
      } else {
        await prefs.setStringList(
          _prefsKey,
          _selected.map((e) => e.toString()).toList(),
        );
      }
    } catch (_) {
      // ignorar
    }
  }

  Future<void> _persistSoloDisponibles() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefsKeySoloDisponibles, _soloDisponibles);
    } catch (_) {
      // ignorar
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    if (pos.pixels >= pos.maxScrollExtent - 300) {
      _loadMore();
    }
  }

  // ── Alcance ──────────────────────────────────────────────────────────────

  Future<void> _cargarAlmacenes() async {
    try {
      final lista = await _catalogo.almacenes(widget.idTienda);
      if (!mounted) return;
      setState(() {
        _almacenes = lista;
        _errorAlcance = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorAlcance = '$e');
    }
  }

  Future<void> _cargarUbicaciones(int idAlmacen) async {
    setState(() => _cargandoUbicaciones = true);
    try {
      final lista = await _catalogo.ubicaciones(idAlmacen);
      if (!mounted || _idAlmacen != idAlmacen) return;
      setState(() {
        _ubicaciones = lista;
        _cargandoUbicaciones = false;
      });
    } catch (e) {
      if (!mounted || _idAlmacen != idAlmacen) return;
      setState(() {
        _cargandoUbicaciones = false;
        _errorAlcance = '$e';
      });
    }
  }

  String _nombreAlmacen(int id) {
    for (final a in _almacenes) {
      if (a.id == id && a.denominacion.isNotEmpty) return a.denominacion;
    }
    return 'Almacén #$id';
  }

  String _nombreUbicacion(int id) {
    for (final u in _ubicaciones) {
      if (u.id == id && u.denominacion.isNotEmpty) return u.denominacion;
    }
    return 'Ubicación #$id';
  }

  String _descripcionAlcance({int? idAlmacen, int? idUbicacion}) {
    if (idAlmacen == null) return 'Toda la tienda';
    final base = _nombreAlmacen(idAlmacen);
    if (idUbicacion == null) return base;
    return '$base › ${_nombreUbicacion(idUbicacion)}';
  }

  /// Cambia el alcance. Si había productos marcados, primero avisa de que la
  /// selección se pierde (D5: la selección guarda ids explícitos, no un
  /// alcance dinámico).
  Future<void> _cambiarAlcance({
    required int? idAlmacen,
    required int? idUbicacion,
  }) async {
    if (idAlmacen == _idAlmacen && idUbicacion == _idUbicacion) return;

    var confirmado = true;
    if (_selected.isNotEmpty) {
      confirmado = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('Cambiar de alcance'),
              content: Text(
                'Vas a pasar a "${_descripcionAlcance(idAlmacen: idAlmacen, idUbicacion: idUbicacion)}". '
                'Se perderán los ${_selected.length} producto(s) seleccionados, '
                'porque los ids elegidos pertenecen al alcance anterior.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Seguir aquí'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Cambiar y limpiar'),
                ),
              ],
            ),
          ) ??
          false;
    }
    if (!mounted) return;
    if (!confirmado) {
      // Re-sincroniza el desplegable con el alcance real (el widget ya movió
      // su índice interno al elegir la opción nueva).
      setState(() {});
      return;
    }

    setState(() {
      _idAlmacen = idAlmacen;
      _idUbicacion = idAlmacen == null ? null : idUbicacion;
      _selected.clear();
      _ubicaciones = <WapiCatalogoUbicacion>[];
    });
    await _persistSelection();
    if (_idAlmacen != null) await _cargarUbicaciones(_idAlmacen!);
    await _reload();
  }

  // ── Carga del catálogo ──────────────────────────────────────────────────

  Future<void> _reload() async {
    final token = ++_peticion;
    setState(() {
      _loadingInitial = true;
      _loadingMore = false;
      _error = null;
      _pag.reiniciar();
    });
    try {
      final res = await _catalogo.listar(
        idTienda: widget.idTienda,
        idAlmacen: _idAlmacen,
        idUbicacion: _idUbicacion,
        busqueda: _query,
        // El filtro "solo disponibles" es una preferencia de envío: el
        // backend re-filtra al enviar. Aquí se listan todos y la UI decide.
        soloDisponibles: false,
        soloConImagen: true,
        limit: _pageSize,
        offset: 0,
      );
      if (!mounted || token != _peticion) return;
      setState(() {
        _pag.aplicarPagina(res.items, total: res.totalCount);
        _loadingInitial = false;
      });
    } catch (e) {
      if (!mounted || token != _peticion) return;
      setState(() {
        _error = '$e';
        _loadingInitial = false;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore || _loadingInitial) return;
    final token = _peticion;
    final offset = _pag.offset;
    setState(() => _loadingMore = true);
    try {
      final res = await _catalogo.listar(
        idTienda: widget.idTienda,
        idAlmacen: _idAlmacen,
        idUbicacion: _idUbicacion,
        busqueda: _query,
        soloDisponibles: false,
        soloConImagen: true,
        limit: _pageSize,
        offset: offset,
      );
      if (!mounted || token != _peticion) return;
      setState(() {
        _pag.aplicarPagina(res.items, total: res.totalCount);
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted || token != _peticion) return;
      setState(() => _loadingMore = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error cargando más: $e')),
      );
    }
  }

  /// Cambiar el texto de búsqueda invalida la paginación: [_reload] reinicia
  /// items/offset/total y vuelve a pedir desde `offset 0` con la consulta
  /// nueva. Los filtros de stock ("ocultar no disponibles" y la preferencia
  /// "solo disponibles") son locales: no recargan ni reinician el offset.
  void _onSearchChanged(String v) {
    setState(() {}); // refresca el botón de limpiar del TextField
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () {
      final q = v.trim();
      if (q == _query) return;
      _query = q;
      _reload();
    });
  }

  bool _tieneStock(WapiCatalogoProducto p) => p.disponible;

  /// Productos publicables ya cargados en memoria, aplicando el filtro
  /// local de "ocultar no disponibles". Es puramente visual: NO recarga
  /// de la RPC, sólo filtra `_items`.
  List<WapiCatalogoProducto> get _visibleItems => _items
      .where((p) => p.publicable)
      .where((p) => !_hideSinStock || _tieneStock(p))
      .toList();

  @override
  Widget build(BuildContext context) {
    final isWeb = MediaQuery.of(context).size.width >= 900;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        actions: const [EndDrawerButton()],
        title: const Text('Seleccionar productos'),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
      ),
      endDrawer: const AdminDrawer(),
      body: Column(
        children: [
          _buildHeader(_visibleItems),
          Expanded(
            child: _loadingInitial
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? _ErrorView(error: _error!, onRetry: _reload)
                    : _visibleItems.isEmpty
                        ? _EmptyView(
                            message: _hideSinStock
                                ? 'Ningún producto con stock disponible en este '
                                    'alcance.\nUsa "Mostrar no disponibles" '
                                    'para ver el resto.'
                                : null,
                            // Si el filtro local dejó la lista vacía pero el
                            // RPC aún tiene páginas, hay que poder pedirlas.
                            onCargarMas: _hasMore ? _loadMore : null,
                          )
                        : RefreshIndicator(
                            onRefresh: _reload,
                            child: isWeb
                                ? _buildGrid(_visibleItems)
                                : _buildList(_visibleItems),
                          ),
          ),
          _buildBottomBar(),
        ],
      ),
    );
  }

  /// Todos los publicables cargados, ignorando el filtro visual. Las acciones
  /// de selección masiva operan sobre esto para que "ocultar no disponibles"
  /// no deje productos sin stock marcados fuera de la vista.
  List<WapiCatalogoProducto> get _publicables =>
      _items.where((p) => p.publicable).toList();

  Widget _buildScopeBar({required bool narrow}) {
    final idsAlmacenes = _almacenes.map((a) => a.id).toSet();
    final idsUbicaciones = _ubicaciones.map((u) => u.id).toSet();
    final opcionesAlmacen = <DropdownMenuItem<int?>>[
      const DropdownMenuItem<int?>(
        value: null,
        child: Text('Toda la tienda', overflow: TextOverflow.ellipsis),
      ),
      if (_idAlmacen != null && !idsAlmacenes.contains(_idAlmacen))
        DropdownMenuItem<int?>(
          value: _idAlmacen,
          child: Text('Almacén #$_idAlmacen', overflow: TextOverflow.ellipsis),
        ),
      ..._almacenes.map((a) => DropdownMenuItem<int?>(
            value: a.id,
            child: Text(
              a.denominacion.isEmpty ? 'Almacén #${a.id}' : a.denominacion,
              overflow: TextOverflow.ellipsis,
            ),
          )),
    ];
    final opcionesUbicacion = <DropdownMenuItem<int?>>[
      const DropdownMenuItem<int?>(
        value: null,
        child: Text('Todas las ubicaciones', overflow: TextOverflow.ellipsis),
      ),
      if (_idUbicacion != null && !idsUbicaciones.contains(_idUbicacion))
        DropdownMenuItem<int?>(
          value: _idUbicacion,
          child: Text('Ubicación #$_idUbicacion',
              overflow: TextOverflow.ellipsis),
        ),
      ..._ubicaciones.map((u) => DropdownMenuItem<int?>(
            value: u.id,
            child: Text(
              u.denominacion.isEmpty ? 'Ubicación #${u.id}' : u.denominacion,
              overflow: TextOverflow.ellipsis,
            ),
          )),
    ];

    final almacen = DropdownButtonFormField<int?>(
      // Si el alcance inicial aún no está en la lista (cargando o almacén
      // borrado) se pinta la opción sintética de arriba: nunca "Toda la
      // tienda" mientras la consulta va acotada a un almacén.
      value: _idAlmacen,
      // `value: null` no selecciona el ítem de valor nulo (DropdownButton lo
      // trata como "sin selección"), así que el alcance por defecto se pinta
      // como hint. Sin esto el desplegable arranca vacío.
      hint: const Text('Toda la tienda', overflow: TextOverflow.ellipsis),
      isExpanded: true,
      decoration: const InputDecoration(
        labelText: 'Alcance',
        border: OutlineInputBorder(),
        isDense: true,
      ),
      items: opcionesAlmacen,
      onChanged: _almacenes.isEmpty && _idAlmacen == null
          ? null
          : (v) {
              final normalizado = wapiAlcanceNormalizado(
                idAlmacenActual: _idAlmacen,
                idAlmacenNuevo: v,
              );
              _cambiarAlcance(
                idAlmacen: normalizado.idAlmacen,
                idUbicacion: normalizado.idUbicacion,
              );
            },
    );

    final ubicacion = DropdownButtonFormField<int?>(
      value: _idUbicacion,
      hint: const Text('Todas las ubicaciones', overflow: TextOverflow.ellipsis),
      isExpanded: true,
      decoration: InputDecoration(
        labelText: 'Ubicación',
        border: const OutlineInputBorder(),
        isDense: true,
        // Deshabilitada sin almacén: una ubicación no existe fuera de uno.
        helperText: _idAlmacen == null
            ? 'Elige un almacén'
            : (_cargandoUbicaciones ? 'Cargando…' : null),
      ),
      items: opcionesUbicacion,
      onChanged: _idAlmacen == null
          ? null
          : (v) => _cambiarAlcance(
                idAlmacen: _idAlmacen,
                idUbicacion: v,
              ),
    );

    final fila = narrow
        ? Column(
            children: [
              almacen,
              const SizedBox(height: 6),
              ubicacion,
            ],
          )
        : Row(
            children: [
              Expanded(child: almacen),
              const SizedBox(width: 8),
              Expanded(child: ubicacion),
            ],
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        fila,
        if (_errorAlcance != null) ...[
          const SizedBox(height: 4),
          Row(
            children: [
              const Icon(Icons.warning_amber_rounded,
                  size: 14, color: AppColors.warning),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  'No se pudieron cargar los almacenes: el catálogo sigue en '
                  '"Toda la tienda". (${_errorAlcance!})',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 11, color: AppColors.textSecondary),
                ),
              ),
              TextButton(
                onPressed: () {
                  setState(() => _errorAlcance = null);
                  _cargarAlmacenes();
                  if (_idAlmacen != null) _cargarUbicaciones(_idAlmacen!);
                },
                child: const Text('Reintentar'),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildHeader(List<WapiCatalogoProducto> filtered) {
    final todos = _publicables;
    final allSelectedVisible = filtered.isNotEmpty &&
        filtered.every((p) => _selected.contains(p.idProducto));
    final disponibles = todos.where(_tieneStock).toList();
    final sinStockCount = todos.length - disponibles.length;
    final narrow = MediaQuery.of(context).size.width < 700;
    final totalAlcance = _pag.totalCount > 0 ? _pag.totalCount : _items.length;

    void onSoloDisponibles() {
      setState(() {
        // Alterna el filtro. Al activarlo marca únicamente los que tienen
        // stock > 0 y desmarca los sin stock (incluso si están ocultos).
        _soloDisponibles = !_soloDisponibles;
        if (_soloDisponibles) {
          for (final p in todos) {
            if (_tieneStock(p)) {
              _selected.add(p.idProducto);
            } else {
              _selected.remove(p.idProducto);
            }
          }
        }
      });
      _persistSelection();
      _persistSoloDisponibles();
    }

    Future<void> onToggleTodos() async {
      if (allSelectedVisible) {
        setState(() {
          for (final p in filtered) {
            _selected.remove(p.idProducto);
          }
        });
        await _persistSelection();
        return;
      }
      await _seleccionarTodoDelAlcance();
    }

    // Sólo filtra en memoria — no se vuelve a llamar al RPC.
    void onToggleHide() => setState(() => _hideSinStock = !_hideSinStock);

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      color: Colors.white,
      child: Column(
        children: [
          TextField(
            controller: _searchCtrl,
            decoration: InputDecoration(
              hintText: 'Buscar producto…',
              prefixIcon: const Icon(Icons.search),
              isDense: true,
              border:
                  OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              suffixIcon: _searchCtrl.text.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.clear, size: 18),
                      onPressed: () {
                        _searchCtrl.clear();
                        _onSearchChanged('');
                      },
                    ),
            ),
            onChanged: _onSearchChanged,
          ),
          const SizedBox(height: 8),
          _buildScopeBar(narrow: narrow),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  '${filtered.length} visible(s) • '
                  '${_items.length} de $totalAlcance • '
                  '${disponibles.length} con stock'
                  '${_soloDisponibles ? ' • sólo disponibles' : ''}'
                  '${_hideSinStock && sinStockCount > 0 ? ' • $sinStockCount oculto(s)' : ''}',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.textSecondary),
                ),
              ),
              _HeaderAction(
                icon: _hideSinStock
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
                label: _hideSinStock
                    ? 'Mostrar no disponibles'
                    : 'Ocultar no disponibles',
                color:
                    _hideSinStock ? AppColors.warning : AppColors.textSecondary,
                iconOnly: narrow,
                onPressed: sinStockCount == 0 ? null : onToggleHide,
              ),
              const SizedBox(width: 2),
              // Alterna "solo disponibles". Activo = el backend re-filtrará
              // por stock al enviar (la preferencia viaja con la selección).
              _HeaderAction(
                icon: _soloDisponibles
                    ? Icons.inventory_2
                    : Icons.inventory_2_outlined,
                label: 'Solo disponibles',
                tooltip: _soloDisponibles
                    ? 'Activado: los productos agotados no se enviarán. '
                        'Toca para incluir también los agotados.'
                    : 'Marcar y enviar sólo los productos con stock. '
                        'Se omite en el envío todo lo que esté agotado.',
                color: _soloDisponibles
                    ? AppColors.success
                    : AppColors.textSecondary,
                iconOnly: narrow,
                onPressed: disponibles.isEmpty && !_soloDisponibles
                    ? null
                    : onSoloDisponibles,
              ),
              const SizedBox(width: 2),
              if (_seleccionandoTodo)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 10),
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else
                _HeaderAction(
                  icon: allSelectedVisible ? Icons.deselect : Icons.select_all,
                  label: allSelectedVisible
                      ? 'Deseleccionar'
                      : 'Seleccionar todo ($totalAlcance)',
                  tooltip: allSelectedVisible
                      ? 'Quita la marca de los productos visibles'
                      : 'Marca todos los productos difundibles del alcance '
                          '($totalAlcance), no solo los visibles',
                  iconOnly: narrow && !allSelectedVisible,
                  onPressed: (filtered.isEmpty && !allSelectedVisible)
                      ? null
                      : onToggleTodos,
                ),
            ],
          ),
        ],
      ),
    );
  }

  // ── Selección masiva (D5 + D9) ──────────────────────────────────────────

  /// "Seleccionar todo (N)": trae los ids del alcance con la RPC (no de la
  /// página cargada) y aplica los topes de D9.
  Future<void> _seleccionarTodoDelAlcance() async {
    if (_seleccionandoTodo) return;
    setState(() => _seleccionandoTodo = true);
    try {
      final ids = await _catalogo.resolverIds(
        idTienda: widget.idTienda,
        idAlmacen: _idAlmacen,
        idUbicacion: _idUbicacion,
        busqueda: _query,
        soloConImagen: true,
        // Se pide uno más que el tope para poder distinguir "justo en el
        // límite" de "se pasa" sin traer todo el catálogo.
        maxIds: kMaxProductosDifusion + 1,
      );
      if (!mounted) return;
      if (ids.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text(
            'No hay productos difundibles con este alcance y filtros.',
          ),
        ));
        return;
      }

      final tope = seleccionarTodoTope(ids.length);
      if (tope == WapiTopeSeleccion.bloqueo) {
        await _mostrarBloqueoPorTope(ids.length);
        return;
      }
      if (tope == WapiTopeSeleccion.aviso) {
        final continuar = await _mostrarAvisoPorTope(ids.length);
        if (continuar != true) return;
      }
      if (!mounted) return;

      setState(() {
        _selected
          ..clear()
          ..addAll(ids);
      });
      await _persistSelection();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
          '${ids.length} producto(s) seleccionado(s) de '
          '${_descripcionAlcance(idAlmacen: _idAlmacen, idUbicacion: _idUbicacion)}.',
        ),
      ));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo seleccionar todo: $e')),
      );
    } finally {
      if (mounted) setState(() => _seleccionandoTodo = false);
    }
  }

  Future<void> _mostrarBloqueoPorTope(int cantidad) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.block, color: AppColors.error),
            SizedBox(width: 8),
            Expanded(child: Text('Demasiados productos')),
          ],
        ),
        content: Text(
          'Este alcance tiene $cantidad productos difundibles y el máximo por '
          'difusión es $kMaxProductosDifusion. Acota el alcance (almacén o '
          'ubicación) o usa la búsqueda para reducir la lista. El tope es por '
          'riesgo de bloqueo de WhatsApp y tamaño del resumen.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Entendido'),
          ),
        ],
      ),
    );
  }

  Future<bool?> _mostrarAvisoPorTope(int cantidad) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: AppColors.warning),
            SizedBox(width: 8),
            Expanded(child: Text('Difusión grande')),
          ],
        ),
        content: Text(
          'Vas a seleccionar $cantidad productos (más de '
          '$kAvisoProductosDifusion). La difusión tardará mucho y aumenta el '
          'riesgo de bloqueo de WhatsApp. ¿Seleccionar todos igualmente?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Seleccionar $cantidad'),
          ),
        ],
      ),
    );
  }

  // ── Listas ──────────────────────────────────────────────────────────────

  Widget _buildList(List<WapiCatalogoProducto> items) {
    return ListView.builder(
      controller: _scrollCtrl,
      padding: const EdgeInsets.all(12),
      itemCount: items.length + (_hasMore ? 1 : 0),
      itemBuilder: (_, i) {
        if (i >= items.length) return _buildFooterTile();
        return _ProductTile(
          product: items[i],
          selected: _selected.contains(items[i].idProducto),
          onTap: () => _toggle(items[i]),
        );
      },
    );
  }

  Widget _buildGrid(List<WapiCatalogoProducto> items) {
    return GridView.builder(
      controller: _scrollCtrl,
      padding: const EdgeInsets.all(12),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 380,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        mainAxisExtent: 164,
      ),
      itemCount: items.length + (_hasMore ? 1 : 0),
      itemBuilder: (_, i) {
        if (i >= items.length) return _buildFooterTile();
        return _ProductTile(
          product: items[i],
          selected: _selected.contains(items[i].idProducto),
          onTap: () => _toggle(items[i]),
        );
      },
    );
  }

  /// Pie de la lista. Sólo aparece si la RPC dijo que quedan páginas: mientras
  /// carga muestra el indicador y, en reposo, un botón explícito.
  ///
  /// El botón no es decorativo: una página corta no genera scroll y, sin él,
  /// no habría forma de pedir la página siguiente.
  Widget _buildFooterTile() {
    if (_loadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Center(
        child: TextButton.icon(
          icon: const Icon(Icons.expand_more, size: 18),
          label: const Text('Cargar más'),
          onPressed: _loadMore,
        ),
      ),
    );
  }

  void _toggle(WapiCatalogoProducto p) {
    setState(() {
      if (_selected.contains(p.idProducto)) {
        _selected.remove(p.idProducto);
      } else {
        _selected.add(p.idProducto);
      }
    });
    _persistSelection();
  }

  /// Si entre los seleccionados hay productos sin stock, pedir confirmación
  /// antes de devolver la lista al padre. "Revisar" cancela y deja al usuario
  /// en el picker para ajustar; "Continuar" envía igual (salvo que el filtro
  /// "solo disponibles" esté activo: entonces el backend los descarta).
  Future<void> _confirmAndPop() async {
    await _persistSelection();
    await _persistSoloDisponibles();
    if (!mounted) return;
    final sinStock = _items
        .where((p) => _selected.contains(p.idProducto) && !_tieneStock(p))
        .toList();

    if (sinStock.isEmpty) {
      Navigator.of(context).pop(_resultado());
      return;
    }

    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: AppColors.warning),
            SizedBox(width: 8),
            Expanded(child: Text('Productos sin stock')),
          ],
        ),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _soloDisponibles
                    ? 'Los siguientes ${sinStock.length} producto(s) no tienen '
                        'stock en este alcance (o no se pudo leer su stock) y '
                        'tienes activado "Solo disponibles": se omitirán al '
                        'enviar. La programación guardará el filtro, así que '
                        'tampoco se enviarán si siguen agotados cuando toque el '
                        'envío.'
                    : 'Los siguientes ${sinStock.length} producto(s) no tienen '
                        'stock disponible en este alcance (o no se pudo leer su '
                        'stock). Aún puedes difundirlos, pero los destinatarios '
                        'verán "Sin stock" en el mensaje.',
                style: const TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: sinStock
                        .map((p) => Padding(
                              padding: const EdgeInsets.symmetric(vertical: 3),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text('• ',
                                      style: TextStyle(
                                          color: AppColors.warning,
                                          fontWeight: FontWeight.bold)),
                                  Expanded(
                                    child: Text(
                                      p.denominacion,
                                      style: const TextStyle(
                                          fontSize: 12.5,
                                          color: AppColors.textPrimary),
                                    ),
                                  ),
                                ],
                              ),
                            ))
                        .toList(),
                  ),
                ),
              ),
              if (!_soloDisponibles) ...[
                const SizedBox(height: 10),
                Text(
                  'Alcance: ${_descripcionAlcance(idAlmacen: _idAlmacen, idUbicacion: _idUbicacion)}',
                  style: const TextStyle(
                      fontSize: 11, color: AppColors.textLight),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'revisar'),
            child: const Text('Revisar'),
          ),
          ElevatedButton.icon(
            icon: const Icon(Icons.arrow_forward),
            label: Text(
              _soloDisponibles ? 'Continuar sin ellos' : 'Continuar igual',
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, 'continuar'),
          ),
        ],
      ),
    );

    if (!mounted) return;
    if (action == 'continuar') {
      Navigator.of(context).pop(_resultado());
    }
    // En "revisar" no hacemos nada — el usuario sigue en el picker.
  }

  WapiProductSelection _resultado() => WapiProductSelection(
        ids: _selected.toList(),
        soloDisponibles: _soloDisponibles,
        idAlmacen: _idAlmacen,
        idUbicacion: _idUbicacion,
      );

  /// Seleccionados que el backend descartaría al enviar por estar agotados.
  int get _sinStockSeleccionados => _items
      .where((p) => _selected.contains(p.idProducto) && !_tieneStock(p))
      .length;

  Widget _buildBottomBar() {
    final label = widget.mode == WapiProductSelectorMode.manual
        ? 'Continuar (${_selected.length})'
        : 'Guardar selección (${_selected.length})';
    final omitidos = _soloDisponibles ? _sinStockSeleccionados : 0;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        border: const Border(top: BorderSide(color: AppColors.border)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 6,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              _selected.isEmpty
                  ? 'Selecciona al menos un producto para continuar'
                  : omitidos > 0
                      ? '${_selected.length} producto(s) listos • '
                          '$omitidos sin stock se omitirán'
                      : _soloDisponibles
                          ? '${_selected.length} producto(s) • '
                              'sólo con stock disponible'
                          : '${_selected.length} producto(s) listos',
              style: TextStyle(
                color: _selected.isEmpty
                    ? AppColors.textSecondary
                    : omitidos > 0
                        ? AppColors.warning
                        : AppColors.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          ElevatedButton.icon(
            icon: const Icon(Icons.arrow_forward),
            label: Text(label),
            onPressed: _selected.isEmpty ? null : _confirmAndPop,
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
              padding:
                  const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            ),
          ),
        ],
      ),
    );
  }
}

/// Botón compacto de la barra de acciones del header. En pantallas
/// estrechas colapsa a sólo icono (con tooltip) para no desbordar.
class _HeaderAction extends StatelessWidget {
  final IconData icon;
  final String label;

  /// Texto del tooltip cuando el label visible se queda corto (p. ej. el
  /// estado del filtro "solo disponibles"). Si es `null` se usa [label].
  final String? tooltip;
  final Color? color;
  final bool iconOnly;
  final VoidCallback? onPressed;

  const _HeaderAction({
    required this.icon,
    required this.label,
    required this.iconOnly,
    required this.onPressed,
    this.tooltip,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final tip = tooltip ?? label;
    if (iconOnly) {
      return IconButton(
        icon: Icon(icon, size: 20),
        color: color,
        tooltip: tip,
        visualDensity: VisualDensity.compact,
        constraints: const BoxConstraints(minWidth: 36, minHeight: 34),
        padding: EdgeInsets.zero,
        onPressed: onPressed,
      );
    }
    return Tooltip(
      message: tip,
      child: TextButton.icon(
        icon: Icon(icon, size: 18),
        label: Text(label),
        style: TextButton.styleFrom(
          foregroundColor: color,
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          minimumSize: const Size(0, 34),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: onPressed,
      ),
    );
  }
}

enum _ClaseStock { disponible, agotado, desconocido }

class _ProductTile extends StatelessWidget {
  final WapiCatalogoProducto product;
  final bool selected;
  final VoidCallback onTap;

  const _ProductTile({
    required this.product,
    required this.selected,
    required this.onTap,
  });

  _ClaseStock get _clase {
    if (!product.stockConocido) return _ClaseStock.desconocido;
    return product.disponible ? _ClaseStock.disponible : _ClaseStock.agotado;
  }

  String get _stockTexto {
    switch (_clase) {
      case _ClaseStock.desconocido:
        return 'Stock sin datos';
      case _ClaseStock.agotado:
        return product.stockTexto ?? 'Agotado';
      case _ClaseStock.disponible:
        return product.stockTexto ??
            '${wapiFormatoCantidad(product.cantidadBase ?? 0)} disp.';
    }
  }

  String get _promoChip {
    final promo = product.promo;
    if (promo == null) return '';
    final etiqueta = promo.etiqueta;
    if (promo.incondicional) return etiqueta;
    final min = promo.minCompra;
    if (min != null && min > 1) {
      return '$etiqueta · mín. ${wapiFormatoCantidad(min)}';
    }
    if (promo.requiereMedioPago) return '$etiqueta · requiere medio de pago';
    return etiqueta;
  }

  @override
  Widget build(BuildContext context) {
    final clase = _clase;
    final sinStock = clase == _ClaseStock.agotado;
    final colorSemaforo = switch (clase) {
      _ClaseStock.disponible => AppColors.success,
      _ClaseStock.agotado => AppColors.warning,
      _ClaseStock.desconocido => AppColors.textLight,
    };
    final iconoSemaforo = switch (clase) {
      // D8: stock desconocido ≠ agotado. Sin filas de inventario no se pinta
      // semáforo de «agotado», solo un icono neutro.
      _ClaseStock.desconocido => Icons.help_outline,
      _ClaseStock.agotado => Icons.warning_amber_rounded,
      _ClaseStock.disponible => Icons.inventory_2_outlined,
    };
    final borderColor = selected
        ? AppColors.primary
        : sinStock
            ? AppColors.warning
            : AppColors.border;

    final precio = product.precioMostrarCup;
    final precioPromo = product.precioPromocionCup;
    final base = product.cantidadBase;
    final mostrarBase = product.stockConocido &&
        base != null &&
        base > 0 &&
        (clase == _ClaseStock.disponible);

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: sinStock ? AppColors.warning.withOpacity(0.04) : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: borderColor,
          width: selected ? 2 : 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.03),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: SizedBox(
                      width: 68,
                      height: 68,
                      child: product.imagen.isNotEmpty
                          ? Image.network(
                              product.imagen,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => Container(
                                color: AppColors.surfaceVariant,
                                child: const Icon(Icons.broken_image,
                                    color: AppColors.textLight),
                              ),
                            )
                          : Container(
                              color: AppColors.surfaceVariant,
                              child: const Icon(
                                  Icons.image_not_supported_outlined),
                            ),
                    ),
                  ),
                  if (sinStock)
                    Positioned(
                      top: 2,
                      left: 2,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 4, vertical: 1),
                        decoration: BoxDecoration(
                          color: AppColors.warning,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: const Icon(
                          Icons.warning_amber_rounded,
                          size: 12,
                          color: Colors.white,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      product.denominacion,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        if (precioPromo != null) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: AppColors.success.withOpacity(0.12),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              '\$${wapiFormatoImporte(precioPromo)}',
                              style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.success),
                            ),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            '\$${wapiFormatoImporte(product.precioCup ?? 0)}',
                            style: const TextStyle(
                              fontSize: 11,
                              color: AppColors.textLight,
                              decoration: TextDecoration.lineThrough,
                            ),
                          ),
                        ] else
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: AppColors.primary.withOpacity(0.08),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              precio == null
                                  ? 'Sin precio'
                                  : '\$${wapiFormatoImporte(precio)}',
                              style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: precio == null
                                      ? AppColors.textLight
                                      : AppColors.primary),
                            ),
                          ),
                        const SizedBox(width: 6),
                        if (product.categoriaNombre.isNotEmpty)
                          Flexible(
                            child: Text(
                              product.categoriaNombre,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 11, color: AppColors.textLight),
                            ),
                          ),
                      ],
                    ),
                    if (product.promo != null) ...[
                      const SizedBox(height: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppColors.warning.withOpacity(0.10),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                              color: AppColors.warning.withOpacity(0.35)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.local_offer_outlined,
                                size: 12, color: AppColors.warning),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                _promoChip,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.warning,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Icon(iconoSemaforo,
                            size: 13, color: colorSemaforo),
                        const SizedBox(width: 3),
                        Flexible(
                          child: Text(
                            _stockTexto,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: sinStock
                                  ? FontWeight.w700
                                  : FontWeight.normal,
                              color: sinStock
                                  ? AppColors.warning
                                  : clase == _ClaseStock.desconocido
                                      ? AppColors.textLight
                                      : AppColors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (mostrarBase) ...[
                      const SizedBox(height: 2),
                      Text(
                        '≈ ${wapiFormatoCantidad(base)} '
                        '${product.presentacionBase ?? 'unidad base'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 10.5,
                          color: AppColors.textLight,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Checkbox(
                value: selected,
                onChanged: (_) => onTap(),
                activeColor: AppColors.primary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyView extends StatelessWidget {
  final String? message;

  /// Sólo se dibuja si la RPC aún tiene páginas sin traer: un vacío local
  /// (filtro visual) no debe dejar al usuario sin forma de cargar más.
  final VoidCallback? onCargarMas;

  const _EmptyView({this.message, this.onCargarMas});

  @override
  Widget build(BuildContext context) {
    final onCargarMas = this.onCargarMas;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.inventory_2_outlined,
                size: 64, color: AppColors.textLight),
            const SizedBox(height: 12),
            Text(
              message ??
                  'No hay productos publicables en este alcance.\n'
                      'Asegúrate de que tienen foto y precio vigente.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.textSecondary),
            ),
            if (onCargarMas != null) ...[
              const SizedBox(height: 10),
              TextButton.icon(
                icon: const Icon(Icons.expand_more, size: 18),
                label: const Text('Cargar más'),
                onPressed: onCargarMas,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ErrorView extends StatelessWidget {
  final String error;
  final VoidCallback onRetry;
  const _ErrorView({required this.error, required this.onRetry});
  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, size: 56, color: AppColors.error),
            const SizedBox(height: 10),
            Text(error,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.textSecondary)),
            const SizedBox(height: 14),
            ElevatedButton.icon(
              icon: const Icon(Icons.refresh),
              label: const Text('Reintentar'),
              onPressed: onRetry,
            ),
          ],
        ),
      ),
    );
  }
}
