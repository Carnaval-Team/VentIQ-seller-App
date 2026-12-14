import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../config/app_colors.dart';
import '../models/puntos.dart';
import '../services/permissions_service.dart';
import '../services/puntos_admin_service.dart';
import '../services/store_selector_service.dart';
import '../widgets/marketing_menu_widget.dart';
import '../widgets/puntos/producto_selector_dialog.dart';
import '../widgets/puntos/puntos_precio_dialog.dart';
import '../widgets/puntos/puntos_regla_dialog.dart';
import '../widgets/store_selector_widget.dart';
import '../widgets/admin_navigation_chrome.dart';
import '../widgets/admin_drawer.dart';

/// Programa de puntos de la tienda.
///
/// Sustituye la pantalla anterior, que mostraba datos inventados. Todo lo que
/// se ve aquí viene de las RPC `fn_pts_*`; si el programa no está instalado en
/// el servidor, la pantalla lo dice en vez de fingir cifras.
///
/// Permisos: el servidor es quien manda. El dueño/gerente puede configurar; el
/// auditor entra en modo lectura (los botones se ocultan, y aunque no se
/// ocultaran, el RPC devolvería `sin_permiso`).
class LoyaltyScreen extends StatefulWidget {
  const LoyaltyScreen({super.key});

  @override
  State<LoyaltyScreen> createState() => _LoyaltyScreenState();
}

class _LoyaltyScreenState extends State<LoyaltyScreen>
    with SingleTickerProviderStateMixin {
  final StoreSelectorService _storeService = StoreSelectorService();
  final PuntosAdminService _service = PuntosAdminService();
  final PermissionsService _permisos = PermissionsService();
  final TextEditingController _busqueda = TextEditingController();

  late final TabController _tabs;

  int? _idTienda;
  bool _puedeEditar = true;
  bool _cargando = true;
  String? _error;

  PuntosConfig? _config;
  PuntosPasivo _pasivo = const PuntosPasivo(ok: true);
  List<PuntosRegla> _reglas = [];
  List<PuntosPrecio> _precios = [];
  String _filtro = '';

  static final NumberFormat _entero = NumberFormat('#,###');
  static final NumberFormat _decimal = NumberFormat('#,##0.00');

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
    _storeService.addListener(_alCambiarTienda);
    _busqueda.addListener(_alFiltrar);
    _inicializar();
  }

  @override
  void dispose() {
    _storeService.removeListener(_alCambiarTienda);
    _busqueda.dispose();
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _inicializar() async {
    await _storeService.initialize();
    if (!mounted) return;
    await _cargar();
  }

  Future<void> _alCambiarTienda() async {
    final nueva = _storeService.selectedStore?.id;
    if (!mounted || nueva == null || nueva == _idTienda) return;
    await _cargar();
  }

  void _alFiltrar() {
    setState(() => _filtro = _busqueda.text.trim().toLowerCase());
  }

  Future<void> _cargar() async {
    final id = _storeService.selectedStore?.id ?? _idTienda;
    setState(() {
      _idTienda = id;
      _cargando = true;
      _error = null;
    });

    if (id == null) {
      setState(() => _cargando = false);
      return;
    }

    try {
      final rol = await _permisos.getUserRoleForStore(id);
      final config = await _service.obtenerConfig();
      final pasivo = await _service.pasivo(id);
      final reglas = await _service.listarReglas(id);
      final precios = await _service.listarPrecios(id);

      if (!mounted) return;
      setState(() {
        _puedeEditar = rol != UserRole.auditor;
        _config = config;
        _pasivo = pasivo;
        _reglas = reglas;
        _precios = precios;
        _cargando = false;
        _error = pasivo.ok ? null : _mensajePasivo(pasivo.motivo);
      });
    } on PuntosApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _cargando = false;
        _error = e.mensaje;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _cargando = false;
        _error = 'No se pudo cargar el programa de puntos: $e';
      });
    }
  }

  String _mensajePasivo(String? motivo) {
    if (motivo == 'sin_permiso') {
      return 'No tienes permiso para ver el programa de esta tienda.';
    }
    if (motivo == 'solo_superadmin_para_el_global') {
      return 'Solo el superadmin ve el pasivo global.';
    }
    return motivo ?? 'No se pudo leer el pasivo del programa.';
  }

  List<PuntosRegla> get _reglasFiltradas {
    if (_filtro.isEmpty) return _reglas;
    return _reglas.where((r) {
      final nombre = r.denominacion.toLowerCase();
      final sku = (r.sku ?? '').toLowerCase();
      return nombre.contains(_filtro) || sku.contains(_filtro);
    }).toList();
  }

  List<PuntosPrecio> get _preciosFiltrados {
    if (_filtro.isEmpty) return _precios;
    return _precios.where((p) {
      final nombre = p.denominacion.toLowerCase();
      final sku = (p.sku ?? '').toLowerCase();
      return nombre.contains(_filtro) || sku.contains(_filtro);
    }).toList();
  }

  void _aviso(String mensaje, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(mensaje),
        backgroundColor: error ? AppColors.error : AppColors.success,
      ),
    );
  }

  // ── Acciones ──────────────────────────────────────────────────────────────

  Future<void> _agregarRegla() async {
    final id = _idTienda;
    if (id == null) return;

    final producto = await ProductoSelectorDialog.mostrar(
      context,
      titulo: 'Producto que otorga puntos',
    );
    if (producto == null || !mounted) return;

    final nombre = (producto['denominacion'] ?? 'Producto sin nombre').toString();

    final borrador = await PuntosReglaDialog.mostrar(
      context,
      nombreProducto: nombre,
    );
    if (borrador == null || !mounted) return;

    await _guardarReglaAnimado(
      idTienda: id,
      idProducto: (producto['id'] as num).toInt(),
      borrador: borrador,
    );
  }

  Future<void> _editarRegla(PuntosRegla regla) async {
    final id = _idTienda;
    if (id == null) return;

    final borrador = await PuntosReglaDialog.mostrar(
      context,
      nombreProducto: regla.denominacion,
      regla: regla,
    );
    if (borrador == null || !mounted) return;

    await _guardarReglaAnimado(
      idTienda: id,
      idProducto: regla.idProducto,
      idPresentacion: regla.idPresentacion,
      borrador: borrador,
    );
  }

  Future<void> _guardarReglaAnimado({
    required int idTienda,
    required int idProducto,
    int? idPresentacion,
    required ReglaBorrador borrador,
  }) async {
    try {
      final r = await _service.guardarRegla(
        idTienda: idTienda,
        idProducto: idProducto,
        idPresentacion: idPresentacion,
        puntosPorUnidad: borrador.puntosPorUnidad,
        puntosFijos: borrador.puntosFijos,
        minimoUnidades: borrador.minimoUnidades,
      );
      _aviso(r.ok ? 'Regla guardada' : r.mensaje, error: !r.ok);
      if (r.ok) await _cargar();
    } on PuntosApiException catch (e) {
      _aviso(e.mensaje, error: true);
    }
  }

  Future<void> _borrarRegla(PuntosRegla regla) async {
    final ok = await _confirmar(
      'Quitar la regla de puntos',
      '“${regla.denominacion}” dejará de otorgar puntos en las próximas ventas. '
          'Los puntos ya entregados no se tocan.',
    );
    if (ok != true) return;

    try {
      final r = await _service.eliminarRegla(regla.id);
      _aviso(r.ok ? 'Regla eliminada' : r.mensaje, error: !r.ok);
      if (r.ok) await _cargar();
    } on PuntosApiException catch (e) {
      _aviso(e.mensaje, error: true);
    }
  }

  Future<void> _agregarPrecio() async {
    final id = _idTienda;
    if (id == null) return;

    final producto = await ProductoSelectorDialog.mostrar(
      context,
      titulo: 'Producto canjeable por puntos',
    );
    if (producto == null || !mounted) return;

    final nombre = (producto['denominacion'] ?? 'Producto sin nombre').toString();

    final borrador = await PuntosPrecioDialog.mostrar(
      context,
      nombreProducto: nombre,
    );
    if (borrador == null || !mounted) return;

    await _guardarPrecioAnimado(
      idTienda: id,
      idProducto: (producto['id'] as num).toInt(),
      borrador: borrador,
    );
  }

  Future<void> _editarPrecio(PuntosPrecio precio) async {
    final id = _idTienda;
    if (id == null) return;

    final borrador = await PuntosPrecioDialog.mostrar(
      context,
      nombreProducto: precio.denominacion,
      precio: precio,
    );
    if (borrador == null || !mounted) return;

    await _guardarPrecioAnimado(
      idTienda: id,
      idProducto: precio.idProducto,
      idPresentacion: precio.idPresentacion,
      borrador: borrador,
    );
  }

  Future<void> _guardarPrecioAnimado({
    required int idTienda,
    required int idProducto,
    int? idPresentacion,
    required PrecioBorrador borrador,
  }) async {
    try {
      final r = await _service.guardarPrecio(
        idTienda: idTienda,
        idProducto: idProducto,
        idPresentacion: idPresentacion,
        puntosRequeridos: borrador.puntosRequeridos,
        maxPorClienteDia: borrador.maxPorClienteDia,
      );
      _aviso(r.ok ? 'Precio en puntos guardado' : r.mensaje, error: !r.ok);
      if (r.ok) await _cargar();
    } on PuntosApiException catch (e) {
      _aviso(e.mensaje, error: true);
    }
  }

  Future<void> _borrarPrecio(PuntosPrecio precio) async {
    final ok = await _confirmar(
      'Quitar el canje',
      '“${precio.denominacion}” dejará de poder comprarse con puntos.',
    );
    if (ok != true) return;

    try {
      final r = await _service.eliminarPrecio(precio.id);
      _aviso(r.ok ? 'Canje eliminado' : r.mensaje, error: !r.ok);
      if (r.ok) await _cargar();
    } on PuntosApiException catch (e) {
      _aviso(e.mensaje, error: true);
    }
  }

  Future<void> _asentarVencimientos() async {
    try {
      final r = await _service.procesarVencimientos();
      if (r.ok) {
        _aviso('Vencimientos asentados');
        await _cargar();
      } else {
        _aviso(r.mensaje, error: true);
      }
    } on PuntosApiException catch (e) {
      _aviso(e.mensaje, error: true);
    }
  }

  Future<bool?> _confirmar(String titulo, String detalle) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(titulo),
        content: Text(detalle),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: FilledButton.styleFrom(backgroundColor: AppColors.error),
            child: const Text('Quitar'),
          ),
        ],
      ),
    );
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        title: const Text('Programa de Puntos'),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        actions: const [
          const EndDrawerButton(),AppBarStoreSelectorWidget(), MarketingMenuWidget()],
        bottom: TabBar(
          controller: _tabs,
          indicatorColor: Colors.white,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white70,
          tabs: const [
            Tab(text: 'Otorgamiento', icon: Icon(Icons.add_circle_outline)),
            Tab(text: 'Canje', icon: Icon(Icons.redeem)),
            Tab(text: 'Saldo', icon: Icon(Icons.account_balance_wallet_outlined)),
          ],
        ),
      ),
      endDrawer: const AdminDrawer(),
      body: _idTienda == null
          ? const Center(child: Text('Elige una tienda para configurar puntos'))
          : Column(
              children: [
                _buildCabecera(),
                if (_error != null) _buildError(),
                Expanded(
                  child: TabBarView(
                    controller: _tabs,
                    children: [
                      _buildOtorgamiento(),
                      _buildCanje(),
                      _buildSaldo(),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildCabecera() {
    final config = _config;
    final valorPunto = config?.valorPuntoUsd ?? _pasivo.valorPuntoUsd;

    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: _kpi(
                  'Puntos emitidos',
                  _entero.format(_pasivo.emitidos),
                  Icons.add_circle,
                  AppColors.primary,
                  const Color(0xFFE7F0FB),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _kpi(
                  'Puntos canjeados',
                  _entero.format(_pasivo.canjeados),
                  Icons.remove_circle,
                  AppColors.success,
                  const Color(0xFFECFDF5),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _kpi(
                  'Saldo vivo',
                  _entero.format(_pasivo.saldoVivo),
                  Icons.savings_outlined,
                  const Color(0xFF4F46E5),
                  const Color(0xFFEEF2FF),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _kpi(
                  'Valor en USD',
                  '\$${_decimal.format(_pasivo.valorUsdVivo)}',
                  Icons.attach_money,
                  const Color(0xFFB78103),
                  const Color(0xFFFFF8E1),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              const Icon(Icons.info_outline, size: 14, color: AppColors.textSecondary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  config == null
                      ? 'Configuración del programa no disponible'
                      : '${config.etiquetaValor} · caducan a los '
                          '${config.vigenciaDias} días · tope '
                          '${_entero.format(config.maxPuntosPorVenta)} puntos por venta',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
              if (valorPunto > 0)
                Text(
                  'Precio de referencia',
                  style: TextStyle(
                    fontSize: 11,
                    color: AppColors.textSecondary.withValues(alpha: 0.7),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _kpi(
    String etiqueta,
    String valor,
    IconData icono,
    Color colorTexto,
    Color colorFondo,
  ) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(color: colorFondo, shape: BoxShape.circle),
            child: Icon(icono, size: 16, color: colorTexto),
          ),
          const SizedBox(height: 8),
          Text(
            valor,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: AppColors.textPrimary,
            ),
          ),
          Text(
            etiqueta,
            style: const TextStyle(fontSize: 11, color: AppColors.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _buildError() {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFEE2E2),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFFFECACA)),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline, color: Color(0xFFB91C1C)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _error!,
              style: const TextStyle(color: Color(0xFFB91C1C)),
            ),
          ),
          TextButton(onPressed: _cargar, child: const Text('Reintentar')),
        ],
      ),
    );
  }

  Widget _buildBuscador(String hint, VoidCallback? onAgregar) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _busqueda,
              decoration: InputDecoration(
                hintText: hint,
                prefixIcon: const Icon(Icons.search),
                isDense: true,
                filled: true,
                fillColor: Colors.white,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: AppColors.border),
                ),
              ),
            ),
          ),
          if (onAgregar != null && _puedeEditar) ...[
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: onAgregar,
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.primary,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              ),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Agregar'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildOtorgamiento() {
    if (_cargando) {
      return const Center(child: CircularProgressIndicator());
    }

    final visibles = _reglasFiltradas;

    return Column(
      children: [
        _buildBuscador('Buscar producto por nombre o SKU', _agregarRegla),
        Expanded(
          child: visibles.isEmpty
              ? _vacio(
                  icono: Icons.loyalty_outlined,
                  titulo: 'Sin reglas de puntos',
                  detalle: _filtro.isEmpty
                      ? 'Ningún producto de esta tienda otorga puntos todavía. '
                          'Agrega una regla y el TPV empezará a mostrar el '
                          'código de reclamo al cerrar la venta.'
                      : 'Ningún producto coincide con “$_filtro”.',
                  accion: _puedeEditar && _filtro.isEmpty
                      ? ('Agregar regla de puntos', _agregarRegla)
                      : null,
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                  itemCount: visibles.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (ctx, i) => _filaRegla(visibles[i]),
                ),
        ),
      ],
    );
  }

  Widget _filaRegla(PuntosRegla regla) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  regla.denominacion,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  regla.sku ?? 'Sin SKU',
                  style: const TextStyle(
                    fontSize: 12,
                    fontFamily: 'monospace',
                    color: AppColors.textLight,
                  ),
                ),
              ],
            ),
          ),
          _chip(
            regla.etiqueta,
            colorTexto: regla.puntosFijos != null
                ? const Color(0xFF1D4ED8)
                : const Color(0xFF15803D),
            colorFondo: regla.puntosFijos != null
                ? const Color(0xFFDBEAFE)
                : const Color(0xFFDCFCE7),
            colorBorde: regla.puntosFijos != null
                ? const Color(0xFFBFDBFE)
                : const Color(0xFFBBF7D0),
          ),
          if (_puedeEditar) ...[
            const SizedBox(width: 4),
            IconButton(
              tooltip: 'Editar',
              icon: const Icon(Icons.edit_outlined, size: 20),
              onPressed: () => _editarRegla(regla),
            ),
            IconButton(
              tooltip: 'Quitar',
              icon: const Icon(Icons.delete_outline, size: 20),
              color: AppColors.error,
              onPressed: () => _borrarRegla(regla),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCanje() {
    if (_cargando) {
      return const Center(child: CircularProgressIndicator());
    }

    final visibles = _preciosFiltrados;

    return Column(
      children: [
        _buildBuscador('Buscar producto canjeable', _agregarPrecio),
        Expanded(
          child: visibles.isEmpty
              ? _vacio(
                  icono: Icons.redeem,
                  titulo: 'Sin canjes configurados',
                  detalle: _filtro.isEmpty
                      ? 'Ningún producto se puede pagar con puntos. Asigna un '
                          'precio en puntos y el cliente podrá generar su QR de '
                          'canje.'
                      : 'Ningún producto coincide con “$_filtro”.',
                  accion: _puedeEditar && _filtro.isEmpty
                      ? ('Agregar canje', _agregarPrecio)
                      : null,
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                  itemCount: visibles.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (ctx, i) => _filaPrecio(visibles[i]),
                ),
        ),
      ],
    );
  }

  Widget _filaPrecio(PuntosPrecio precio) {
    final equivalente = _config == null
        ? null
        : _decimal.format(_config!.valorDe(precio.puntosRequeridos));

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  precio.denominacion,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    precio.sku ?? 'Sin SKU',
                    if (equivalente != null) '≈ \$$equivalente USD',
                    if (precio.maxPorClienteDia != null)
                      'máx ${precio.maxPorClienteDia}/día',
                  ].join(' · '),
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textLight,
                  ),
                ),
              ],
            ),
          ),
          _chip(
            '${_entero.format(precio.puntosRequeridos)} puntos',
            colorTexto: AppColors.primary,
            colorFondo: const Color(0xFFE7F0FB),
            colorBorde: const Color(0xFFBFDBFE),
          ),
          if (_puedeEditar) ...[
            const SizedBox(width: 4),
            IconButton(
              tooltip: 'Editar',
              icon: const Icon(Icons.edit_outlined, size: 20),
              onPressed: () => _editarPrecio(precio),
            ),
            IconButton(
              tooltip: 'Quitar',
              icon: const Icon(Icons.delete_outline, size: 20),
              color: AppColors.error,
              onPressed: () => _borrarPrecio(precio),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSaldo() {
    if (_cargando) {
      return const Center(child: CircularProgressIndicator());
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        _bloque(
          'Composición del pasivo',
          [
            _linea('Puntos emitidos', _pasivo.emitidos, AppColors.primary),
            _linea('Puntos canjeados', -_pasivo.canjeados, AppColors.success),
            _linea('Puntos vencidos', -_pasivo.vencidos, AppColors.textSecondary),
            _linea('Ajustes', _pasivo.ajustes, AppColors.warning),
            const Divider(),
            _linea('Saldo vivo', _pasivo.saldoVivo, AppColors.primary, negrita: true),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'Valor estimado del saldo vivo: '
                '\$${_decimal.format(_pasivo.valorUsdVivo)} USD '
                '(a ${_decimal.format(_pasivo.valorPuntoUsd)} USD por punto) · '
                '${_pasivo.usuariosConSaldo} clientes con saldo',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_pasivo.porOrigen.isNotEmpty)
          _bloque(
            'De dónde vienen los puntos',
            _pasivo.porOrigen.entries
                .map((e) => _linea(_etiquetaOrigen(e.key), e.value, AppColors.primary))
                .toList(),
          ),
        const SizedBox(height: 12),
        _bloque(
          'Operaciones del programa',
          [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.schedule, color: AppColors.primary),
              title: const Text('Asentar vencimientos'),
              subtitle: const Text(
                'El cron lo hace a las 03:00. Este botón lo fuerza si acabas '
                'de cambiar la caducidad.',
              ),
              trailing: FilledButton(
                onPressed: _asentarVencimientos,
                style: FilledButton.styleFrom(backgroundColor: AppColors.primary),
                child: const Text('Ejecutar'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _bloque(String titulo, List<Widget> hijos) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            titulo,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.bold,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          ...hijos,
        ],
      ),
    );
  }

  Widget _linea(String etiqueta, int valor, Color color, {bool negrita = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Text(
              etiqueta,
              style: TextStyle(
                color: AppColors.textSecondary,
                fontWeight: negrita ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ),
          Text(
            _entero.format(valor),
            style: TextStyle(
              fontWeight: negrita ? FontWeight.bold : FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  String _etiquetaOrigen(String origen) {
    switch (origen) {
      case 'ventiq_venta':
        return 'Ventas del TPV';
      case 'flow_reserva':
        return 'Reservas de Flow';
      case 'muevete_viaje':
        return 'Viajes de Muevete';
      case 'admin':
        return 'Ajustes del administrador';
      case 'migracion_flow':
        return 'Migración desde Flow';
      default:
        return origen;
    }
  }

  Widget _chip(
    String texto, {
    required Color colorTexto,
    required Color colorFondo,
    required Color colorBorde,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: colorFondo,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: colorBorde),
      ),
      child: Text(
        texto,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: colorTexto,
        ),
      ),
    );
  }

  Widget _vacio({
    required IconData icono,
    required String titulo,
    required String detalle,
    (String, VoidCallback)? accion,
  }) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icono, size: 48, color: AppColors.textLight),
            const SizedBox(height: 12),
            Text(
              titulo,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              detalle,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.textSecondary),
            ),
            if (accion != null) ...[
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: accion.$2,
                style: FilledButton.styleFrom(backgroundColor: AppColors.primary),
                icon: const Icon(Icons.add),
                label: Text(accion.$1),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
