import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:excel/excel.dart' as xls;
import 'package:file_picker/file_picker.dart';

import '../config/app_colors.dart';
import '../models/lote_stock.dart';
import '../models/product.dart';
import '../services/currency_service.dart';
import '../services/inventory_service.dart';
import '../services/permissions_service.dart';
import '../services/presentacion_cadena_service.dart';
import '../services/product_image_download_service.dart';
import '../services/product_service.dart';
import '../services/user_preferences_service.dart';
import '../widgets/fdi_participacion_producto_dialog.dart';
import '../widgets/isotanques_producto_detalle.dart';
import '../services/restaurant_service.dart';
import '../utils/navigation_guard.dart';
import '../utils/number_formatter.dart';
import '../utils/platform_utils.dart';
import '../widgets/price_lists/product_price_lists_block.dart';
import '../widgets/asignar_lote_dialog.dart';
import '../widgets/product_costos_adicionales_section.dart';
import '../widgets/product_image_dialog.dart';
import 'add_product_screen.dart';
import 'product_movements_screen.dart';
import '../widgets/admin_navigation_chrome.dart';
import '../widgets/admin_drawer.dart';

/// Detalle de producto para la vista web de escritorio.
///
/// La pantalla móvil (`ProductDetailScreen`) queda intacta: se enruta aquí solo
/// cuando `PlatformUtils.isWeb`. Reutiliza los mismos servicios
/// (`ProductService`, `CurrencyService`, `PermissionsService`), así que los
/// datos y permisos son idénticos.
class ProductDetailWebScreen extends StatefulWidget {
  const ProductDetailWebScreen({super.key, required this.product});

  final Product product;

  @override
  State<ProductDetailWebScreen> createState() => _ProductDetailWebScreenState();
}

class _ProductDetailWebScreenState extends State<ProductDetailWebScreen> {
  late Product _product = widget.product;

  final PermissionsService _permissions = PermissionsService();

  bool _canEdit = false;
  bool _canDelete = false;
  double _usdRate = 0;
  ProductStockSnapshot? _snapshot;
  bool _isLoadingStock = true;

  // Históricos de 30 días para los gráficos
  List<(DateTime, double)> _priceHistory = [];
  List<(DateTime, double)> _stockHistory = [];
  bool _isLoadingPriceHistory = true;
  bool _isLoadingStockHistory = true;

  // Datos extra de la ficha
  List<Map<String, dynamic>> _ingredients = [];
  List<Map<String, dynamic>> _productionCosts = [];
  double _productionCostTotalUsd = 0;
  List<Map<String, dynamic>> _productsUsingIngredient = [];
  List<Map<String, dynamic>> _promotions = [];
  List<Map<String, dynamic>> _equivalenceNotes = [];
  List<PresentacionCadena> _presentacionesCanonicas = [];
  bool _isLoadingIngredients = false;
  bool _isLoadingPromotions = false;
  bool _isLoadingEquivalences = false;
  bool _isLoadingPresentaciones = false;
  bool _isOwner = false;

  int? get _productoIdInt => int.tryParse(_product.id);

  @override
  void initState() {
    super.initState();
    _loadPermissions();
    _loadRate();
    _loadStock();
    _loadPriceHistory();
    _loadExtras();
  }

  Future<void> _loadExtras() async {
    await Future.wait([
      _loadRole(),
      _loadIngredients(),
      _loadProductsUsingIngredient(),
      _loadPromotions(),
      _loadEquivalenceNotes(),
      _loadPresentacionesCanonicas(),
    ]);
  }

  Future<void> _loadRole() async {
    try {
      final role = await _permissions.getUserRole();
      if (!mounted) return;
      setState(() => _isOwner = role == UserRole.dueno);
    } catch (_) {
      // Sin rol resuelto, las acciones de dueño quedan ocultas.
    }
  }

  Future<void> _verParticipacion() async {
    final id = _productoIdInt;
    if (id == null) return;
    final idTienda = await UserPreferencesService().getIdTienda();
    if (!mounted || idTienda == null) return;
    final nombre = _product.name.isNotEmpty
        ? _product.name
        : _product.denominacion;
    await showDialog<void>(
      context: context,
      builder: (_) => FdiParticipacionProductoDialog(
        idTienda: idTienda,
        idProducto: id,
        nombreProducto: nombre,
      ),
    );
  }

  /// Ingredientes de la receta y costo de producción (elaborados y servicios).
  Future<void> _loadIngredients() async {
    final id = _productoIdInt;
    if (id == null || (!_product.esElaborado && !_product.esServicio)) return;
    setState(() => _isLoadingIngredients = true);
    try {
      final ingredientes = await ProductService.getProductIngredients(
        _product.id,
      );
      var costos = <Map<String, dynamic>>[];
      var total = 0.0;
      try {
        costos = await RestaurantService.getIngredientesProductoElaborado(id);
        for (final costo in costos) {
          total += (costo['costo_total'] as num?)?.toDouble() ?? 0;
        }
      } catch (_) {
        // Sin costos de receta, la sección muestra solo los ingredientes.
      }
      if (!mounted) return;
      setState(() {
        _ingredients = ingredientes;
        _productionCosts = costos;
        _productionCostTotalUsd = total;
        _isLoadingIngredients = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _isLoadingIngredients = false);
    }
  }

  Future<void> _loadProductsUsingIngredient() async {
    final id = _productoIdInt;
    if (id == null) return;
    try {
      final rows = await ProductService.getProductsUsingThisIngredient(
        _product.id,
      );
      if (!mounted) return;
      setState(() => _productsUsingIngredient = rows);
    } catch (_) {
      // Silencioso: es información secundaria.
    }
  }

  Future<void> _loadPromotions() async {
    setState(() => _isLoadingPromotions = true);
    try {
      final rows = await ProductService.getProductPromotionalPrices(
        _product.id,
      );
      if (!mounted) return;
      setState(() {
        _promotions = rows;
        _isLoadingPromotions = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _promotions = const [];
        _isLoadingPromotions = false;
      });
    }
  }

  Future<void> _loadEquivalenceNotes() async {
    final id = _productoIdInt;
    if (id == null) return;
    setState(() => _isLoadingEquivalences = true);
    try {
      final rows = await ProductService.getEquivalenciasPresentacion(id);
      if (!mounted) return;
      setState(() {
        _equivalenceNotes = rows;
        _isLoadingEquivalences = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _isLoadingEquivalences = false);
    }
  }

  Future<void> _loadPresentacionesCanonicas() async {
    final id = _productoIdInt;
    if (id == null) return;
    setState(() => _isLoadingPresentaciones = true);
    try {
      final cadena = await PresentacionCadenaService.cadena(id);
      if (!mounted) return;
      setState(() {
        _presentacionesCanonicas = cadena;
        _isLoadingPresentaciones = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _isLoadingPresentaciones = false);
    }
  }

  Future<void> _loadPermissions() async {
    final results = await Future.wait([
      _permissions.canPerformAction('product.edit'),
      _permissions.canPerformAction('product.delete'),
    ]);
    if (!mounted) return;
    setState(() {
      _canEdit = results[0];
      _canDelete = results[1];
    });
  }

  Future<void> _loadRate() async {
    try {
      final rate = await CurrencyService.getEffectiveUsdToCupRate();
      if (!mounted) return;
      setState(() => _usdRate = rate);
    } catch (_) {
      // Sin tasa se ocultan los equivalentes USD, no se rompe la ficha.
    }
  }

  Future<void> _loadStock() async {
    setState(() => _isLoadingStock = true);
    try {
      final snapshot = await ProductService.getProductStockSnapshot(_product.id);
      if (!mounted) return;
      setState(() {
        _snapshot = snapshot;
        _isLoadingStock = false;
      });
      await _loadStockHistory(snapshot.total.equivalenteBase);
    } catch (_) {
      if (!mounted) return;
      setState(() => _isLoadingStock = false);
      await _loadStockHistory(_product.stockDisponible.toDouble());
    }
  }

  /// Serie de 30 días del precio de venta. La RPC los devuelve del más nuevo al
  /// más viejo; se ordenan por fecha para que la curva no salga invertida.
  Future<void> _loadPriceHistory() async {
    setState(() => _isLoadingPriceHistory = true);
    try {
      final rows = await ProductService.getProductPriceHistory(_product.id);
      if (!mounted) return;
      setState(() {
        _priceHistory = _parseSeries(rows, 'precio');
        _isLoadingPriceHistory = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _priceHistory = [];
        _isLoadingPriceHistory = false;
      });
    }
  }

  Future<void> _loadStockHistory(double stockActual) async {
    setState(() => _isLoadingStockHistory = true);
    try {
      final rows = await ProductService.getProductStockHistory(
        _product.id,
        stockActual,
      );
      if (!mounted) return;
      setState(() {
        _stockHistory = _parseSeries(rows, 'cantidad');
        _isLoadingStockHistory = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _stockHistory = [];
        _isLoadingStockHistory = false;
      });
    }
  }

  /// Convierte filas con `fecha` + valor numérico en una serie ordenada.
  /// Ignora filas sin fecha válida o sin número en vez de reventar el build.
  List<(DateTime, double)> _parseSeries(
    List<Map<String, dynamic>> rows,
    String valueKey,
  ) {
    final result = <(DateTime, double)>[];
    for (final row in rows) {
      final rawFecha = row['fecha'];
      final rawValue = row[valueKey];
      DateTime? fecha;
      if (rawFecha is DateTime) {
        fecha = rawFecha;
      } else if (rawFecha is String) {
        fecha = DateTime.tryParse(rawFecha);
      }
      if (fecha == null || rawValue is! num) continue;
      result.add((fecha, rawValue.toDouble()));
    }
    result.sort((a, b) => a.$1.compareTo(b.$1));
    return result;
  }

  // ── Helpers visuales ────────────────────────────────────────────────────

  bool get _isWide => MediaQuery.of(context).size.width >= 1000;

  Widget _panel({required Widget child, EdgeInsetsGeometry? padding}) {
    return Container(
      padding: padding ?? const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF1F2937).withOpacity(0.06),
            blurRadius: 3,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: child,
    );
  }

  Widget _hairline() => Container(height: 1, color: AppColors.border);

  Widget _panelHeader(String title, {String? subtitle, Widget? trailing}) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.2,
                  color: AppColors.textPrimary,
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (trailing != null) trailing,
      ],
    );
  }

  Widget _chip(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withOpacity(0.10),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withOpacity(0.28)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 150,
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.3,
                color: AppColors.textSecondary,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                fontSize: 12.5,
                color: AppColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _money(double value) => NumberFormatter.formatCurrency(value);

  String _date(DateTime? value) {
    if (value == null) return '—';
    String dos(int v) => v.toString().padLeft(2, '0');
    return '${dos(value.day)}/${dos(value.month)}/${value.year}';
  }

  String _tipoLabel() {
    if (_product.esCombustible) return 'Combustible';
    if (_product.esServicio) return 'Servicio';
    if (_product.esPaquete) return 'Paquete';
    if (_product.esElaborado) return 'Elaborado';
    return 'Físico';
  }

  Color _tipoColor() {
    if (_product.esCombustible) return AppColors.success;
    if (_product.esServicio) return const Color(0xFF7C3AED);
    if (_product.esPaquete) return AppColors.textSecondary;
    if (_product.esElaborado) return AppColors.warning;
    return AppColors.info;
  }

  double get _precioCup => _product.basePrice;

  double get _precioUsd {
    final usd = _product.precioVentaUsd;
    if (usd != null && usd > 0) return usd;
    if (_usdRate > 0) return _precioCup / _usdRate;
    return 0;
  }

  /// Aviso de incoherencia CUP ↔ USD: mismo criterio que la vista móvil (>2 %).
  bool get _desajusteMoneda {
    if (_usdRate <= 0 || _precioUsd <= 0) return false;
    final esperadoCup = _precioUsd * _usdRate;
    if (esperadoCup <= 0) return false;
    return ((_precioCup - esperadoCup).abs() / esperadoCup) > 0.02;
  }

  // ── Estructura ──────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        title: const Text(
          'Detalle del producto',
          style: TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w600,
            fontSize: 18,
          ),
        ),
        centerTitle: false,
        backgroundColor: AppColors.primary,
        elevation: 0,
        scrolledUnderElevation: 0,
        iconTheme: const IconThemeData(color: Colors.white),
        actions: [
          const EndDrawerButton(),
          IconButton(
            icon: const Icon(Icons.pie_chart_outline, color: Colors.white),
            onPressed: _verParticipacion,
            tooltip: 'Participación de inversores',
          ),
          IconButton(
            icon: const Icon(Icons.refresh, color: Colors.white),
            onPressed: _loadStock,
            tooltip: 'Actualizar stock',
          ),
        ],
      ),
      endDrawer: const AdminDrawer(),
      body: DefaultTabController(
        length: 4,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1800),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildPageHeader(),
                      const SizedBox(height: 12),
                      _buildSummaryCard(),
                      const SizedBox(height: 12),
                    ],
                  ),
                ),
              ),
            ),
            _buildTabs(),
            Expanded(
              child: TabBarView(
                children: [
                  _tabScroll(_buildGeneralTab()),
                  _tabScroll(_buildPricingTab()),
                  _tabScroll(_buildInventoryTab()),
                  _tabScroll(_buildPresentationsTab()),
                  _tabScroll(
                    // D29: listas de precios donde está el producto, con su USD,
                    // su CUP y los TPV que las usan.
                    ProductPriceListsBlock(
                      idProducto: int.tryParse(_product.id),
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

  Widget _tabScroll(Widget child) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1800),
          child: child,
        ),
      ),
    );
  }

  Widget _buildPageHeader() {
    final codigo = (_product.codigoBarras ?? '').isNotEmpty
        ? _product.codigoBarras!
        : _product.barcode;
    final categoria = _product.categoryName.isEmpty
        ? 'Sin categoría'
        : _product.categoryName;

    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Productos / Detalle del producto',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  letterSpacing: 0.2,
                  color: AppColors.textLight,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                _product.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.4,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                'SKU ${_product.sku.isEmpty ? '—' : _product.sku}'
                '${codigo.isEmpty ? '' : ' · EAN $codigo'} · $categoria',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        if (_canEdit) ...[
          _outlineButton(
            'Duplicar',
            Icons.copy_all_outlined,
            _duplicateProduct,
          ),
          const SizedBox(width: 8),
          FilledButton.icon(
            onPressed: _editProduct,
            icon: const Icon(Icons.edit_outlined, size: 17),
            label: const Text('Editar producto'),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
              minimumSize: const Size(0, 36),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              textStyle: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(9),
              ),
            ),
          ),
        ],
        const SizedBox(width: 8),
        _menuButton(),
      ],
    );
  }

  Widget _outlineButton(String label, IconData icon, VoidCallback onTap) {
    return OutlinedButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 16),
      label: Text(label),
      style: OutlinedButton.styleFrom(
        foregroundColor: AppColors.textPrimary,
        backgroundColor: Colors.white,
        side: const BorderSide(color: AppColors.border),
        minimumSize: const Size(0, 36),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
      ),
    );
  }

  Widget _menuButton() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: AppColors.border),
      ),
      child: PopupMenuButton<String>(
        tooltip: 'Más acciones',
        icon: const Icon(
          Icons.more_vert_rounded,
          size: 18,
          color: AppColors.textSecondary,
        ),
        onSelected: (value) {
          switch (value) {
            case 'movimientos':
              _openMovements();
            case 'descargar':
              _downloadImage();
            case 'imagen':
              showProductImageManager(
                context,
                product: _product,
                onUpdated: _loadStock,
              );
            case 'eliminar':
              _confirmDelete();
            case 'importar':
              _importExcelCodes();
            case 'corregir':
              _corregirCosto();
          }
        },
        itemBuilder:
            (context) => [
              const PopupMenuItem(
                value: 'movimientos',
                height: 40,
                child: Text(
                  'Tarjeta de estiba',
                  style: TextStyle(fontSize: 13),
                ),
              ),
              if (_product.imageUrl.isNotEmpty)
                const PopupMenuItem(
                  value: 'descargar',
                  height: 40,
                  child: Text(
                    'Descargar imagen',
                    style: TextStyle(fontSize: 13),
                  ),
                ),
              if (_canEdit)
                const PopupMenuItem(
                  value: 'imagen',
                  height: 40,
                  child: Text(
                    'Gestionar imagen',
                    style: TextStyle(fontSize: 13),
                  ),
                ),
              if (_canDelete)
                const PopupMenuItem(
                  value: 'eliminar',
                  height: 40,
                  child: Text(
                    'Eliminar producto',
                    style: TextStyle(fontSize: 13, color: AppColors.error),
                  ),
                ),
              if (_canEdit)
                const PopupMenuItem(
                  value: 'importar',
                  height: 40,
                  child: Text(
                    'Importar códigos Excel',
                    style: TextStyle(fontSize: 13),
                  ),
                ),
              if (_isOwner)
                const PopupMenuItem(
                  value: 'corregir',
                  height: 40,
                  child: Text(
                    'Corregir costo promedio',
                    style: TextStyle(fontSize: 13),
                  ),
                ),
            ],
      ),
    );
  }

  Widget _buildSummaryCard() {
    final stockTexto = _snapshot?.total.texto ?? '${_product.stockDisponible} u.';
    final almacenes = _snapshot?.ubicaciones.length ?? 0;

    return _panel(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildThumbnail(size: 110),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _chip(_tipoLabel(), _tipoColor()),
                    _chip(
                      _product.isActive ? 'Activo' : 'Inactivo',
                      _product.isActive
                          ? AppColors.success
                          : AppColors.textLight,
                    ),
                    if (_product.esInventariable)
                      _chip('Inventariable', AppColors.textSecondary),
                    if (_product.esPorLotes)
                      _chip('Por lotes', AppColors.textSecondary),
                    if (_product.esRefrigerado)
                      _chip('Refrigerado', AppColors.info),
                  ],
                ),
                const SizedBox(height: 10),
                _infoRow(
                  'Categoría',
                  _product.categoryName.isEmpty
                      ? 'Sin categoría'
                      : _product.categoryName,
                ),
                _infoRow(
                  'Proveedor',
                  (_product.nombreProveedor ?? '').isNotEmpty
                      ? _product.nombreProveedor!
                      : 'Sin proveedor',
                ),
                _infoRow(
                  'Unidad de medida',
                  (_product.um ?? _product.unidadMedida ?? '').isNotEmpty
                      ? (_product.um ?? _product.unidadMedida!)
                      : '—',
                ),
              ],
            ),
          ),
          const SizedBox(width: 24),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${_money(_precioCup)} CUP',
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              if (_precioUsd > 0)
                Text(
                  '≈ ${_precioUsd.toStringAsFixed(2)} USD',
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textSecondary,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              if (_desajusteMoneda) ...[
                const SizedBox(height: 4),
                _chip('Revisar tasa', AppColors.warning),
              ],
              const SizedBox(height: 12),
              Text(
                'Stock: $stockTexto',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              Text(
                almacenes == 0 ? 'Sin ubicaciones' : '$almacenes ubicaciones',
                style: const TextStyle(
                  fontSize: 11,
                  color: AppColors.textLight,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildThumbnail({double size = 64}) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: AppColors.primary.withOpacity(0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: _product.imageUrl.isEmpty
          ? Icon(
              Icons.inventory_2_outlined,
              size: size * 0.4,
              color: AppColors.primary,
            )
          : Image.network(
              _product.imageUrl,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => Icon(
                Icons.image_not_supported_outlined,
                size: size * 0.4,
                color: AppColors.textLight,
              ),
            ),
    );
  }

  Widget _buildTabs() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 24),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      child: const TabBar(
        isScrollable: true,
        tabAlignment: TabAlignment.start,
        indicatorColor: AppColors.primary,
        indicatorWeight: 2,
        labelColor: AppColors.primary,
        unselectedLabelColor: AppColors.textSecondary,
        labelStyle: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        unselectedLabelStyle: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w500,
        ),
        tabs: [
          Tab(text: 'General'),
          Tab(text: 'Precios'),
          Tab(text: 'Inventario'),
          Tab(text: 'Presentaciones'),
          Tab(text: 'Listas de precios'),
        ],
      ),
    );
  }

  // ── Pestaña General ─────────────────────────────────────────────────────

  Widget _buildGeneralTab() {
    final left = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildInfoCard(),
        const SizedBox(height: 16),
        _buildAttributesCard(),
        const SizedBox(height: 16),
        _buildCategoriesCard(),
        if (_product.esElaborado || _product.esServicio) ...[
          const SizedBox(height: 16),
          _buildIngredientsCard(),
        ],
        if (_productsUsingIngredient.isNotEmpty) ...[
          const SizedBox(height: 16),
          _buildUsedAsIngredientCard(),
        ],
        if (_equivalenceNotes.isNotEmpty) ...[
          const SizedBox(height: 16),
          _buildEquivalenceNotesCard(),
        ],
        if (_product.etiquetas.isNotEmpty) ...[
          const SizedBox(height: 16),
          _buildTagsCard(),
        ],
        if (_product.multimedias.isNotEmpty) ...[
          const SizedBox(height: 16),
          _buildMultimediaCard(),
        ],
      ],
    );

    final right = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildImageCard(),
        const SizedBox(height: 16),
        _buildActionsCard(),
        const SizedBox(height: 16),
        _buildMetadataCard(),
      ],
    );

    if (!_isWide) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [left, const SizedBox(height: 16), right],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(flex: 8, child: left),
        const SizedBox(width: 16),
        Expanded(flex: 4, child: right),
      ],
    );
  }

  Widget _buildInfoCard() {
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _panelHeader('Información general'),
          const SizedBox(height: 10),
          _hairline(),
          const SizedBox(height: 6),
          _infoRow('Denominación', _product.denominacion),
          _infoRow(
            'Nombre comercial',
            (_product.nombreComercial ?? '').isNotEmpty
                ? _product.nombreComercial!
                : '—',
          ),
          _infoRow('SKU', _product.sku.isEmpty ? '—' : _product.sku),
          _infoRow(
            'Código de barras',
            (_product.codigoBarras ?? '').isNotEmpty
                ? _product.codigoBarras!
                : (_product.barcode.isEmpty ? '—' : _product.barcode),
          ),
          _infoRow('Marca', _product.brand.isEmpty ? '—' : _product.brand),
          _infoRow(
            'Descripción',
            _product.description.isEmpty ? '—' : _product.description,
          ),
        ],
      ),
    );
  }

  Widget _buildAttributesCard() {
    final atributos = <({String label, bool activo})>[
      (label: 'Vendible', activo: _product.esVendible),
      (label: 'Comprable', activo: _product.esComprable),
      (label: 'Inventariable', activo: _product.esInventariable),
      (label: 'Refrigerado', activo: _product.esRefrigerado),
      (label: 'Frágil', activo: _product.esFragil),
      (label: 'Peligroso', activo: _product.esPeligroso),
      (label: 'Por lotes', activo: _product.esPorLotes),
    ];

    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _panelHeader('Atributos'),
          const SizedBox(height: 10),
          _hairline(),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: atributos.map((atributo) {
              return _chip(
                atributo.label,
                atributo.activo ? AppColors.success : AppColors.textLight,
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildCategoriesCard() {
    final subcategorias = _product.subcategorias
        .map((s) => s['denominacion']?.toString() ?? '')
        .where((s) => s.isNotEmpty)
        .toList();

    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _panelHeader('Categorización'),
          const SizedBox(height: 10),
          _hairline(),
          const SizedBox(height: 6),
          _infoRow(
            'Categoría',
            _product.categoryName.isEmpty
                ? 'Sin categoría'
                : _product.categoryName,
          ),
          _infoRow(
            'Subcategorías',
            subcategorias.isEmpty ? '—' : subcategorias.join(', '),
          ),
        ],
      ),
    );
  }

  Widget _buildTagsCard() {
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _panelHeader('Etiquetas'),
          const SizedBox(height: 10),
          _hairline(),
          const SizedBox(height: 12),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: _product.etiquetas
                .map((etiqueta) => _chip(etiqueta, AppColors.primary))
                .toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildMultimediaCard() {
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _panelHeader(
            'Multimedia',
            subtitle: '${_product.multimedias.length} archivos',
          ),
          const SizedBox(height: 10),
          _hairline(),
          const SizedBox(height: 8),
          ..._product.multimedias.map(
            (media) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  const Icon(
                    Icons.perm_media_outlined,
                    size: 14,
                    color: AppColors.textLight,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      media['url']?.toString() ??
                          media['nombre']?.toString() ??
                          media.toString(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Receta, ingredientes y notas ────────────────────────────────────────

  Widget _buildIngredientsCard() {
    final costoTotalCup = _usdRate > 0 ? _productionCostTotalUsd * _usdRate : 0.0;
    final superaPrecio =
        _productionCostTotalUsd > 0 &&
        _precioUsd > 0 &&
        _productionCostTotalUsd > _precioUsd;

    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _panelHeader(
            'Ingredientes de la receta',
            subtitle: '${_ingredients.length} ingredientes',
          ),
          const SizedBox(height: 10),
          _hairline(),
          const SizedBox(height: 8),
          if (_isLoadingIngredients)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_ingredients.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Text(
                'Sin ingredientes configurados.',
                style: TextStyle(fontSize: 12.5, color: AppColors.textLight),
              ),
            )
          else
            ..._ingredients.map(
              (ingrediente) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    const Icon(
                      Icons.restaurant_outlined,
                      size: 15,
                      color: AppColors.textLight,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        ingrediente['producto_nombre']?.toString() ??
                            'Ingrediente',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    Text(
                      '${_numPlain(ingrediente['cantidad_necesaria'])} '
                      '${ingrediente['unidad_medida'] ?? ''}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (_productionCostTotalUsd > 0) ...[
            const SizedBox(height: 10),
            _hairline(),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _priceBox(
                    'Costo de producción',
                    '${_productionCostTotalUsd.toStringAsFixed(2)} USD',
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _priceBox(
                    'En CUP',
                    costoTotalCup > 0
                        ? '${_money(costoTotalCup)} CUP'
                        : 'Sin tasa',
                  ),
                ),
              ],
            ),
            if (superaPrecio) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.error.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AppColors.error.withOpacity(0.3)),
                ),
                child: const Row(
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 16,
                      color: AppColors.error,
                    ),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'El costo de la receta supera el precio de venta en USD.',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.error,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildUsedAsIngredientCard() {
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _panelHeader(
            'Es ingrediente en',
            subtitle: '${_productsUsingIngredient.length} productos',
          ),
          const SizedBox(height: 10),
          _hairline(),
          ..._productsUsingIngredient.map((row) {
            final nombre =
                (row['denominacion_producto'] ??
                        row['producto_nombre'] ??
                        'Producto')
                    .toString();
            final sku = (row['sku_producto'] ?? row['producto_sku'] ?? '')
                .toString();
            final cantidad = row['cantidad_necesaria'];
            final unidad = (row['unidad_medida'] ?? '').toString();
            final idProducto = int.tryParse(
              (row['id_producto'] ?? row['producto_id'] ?? '').toString(),
            );

            return InkWell(
              onTap: idProducto == null
                  ? null
                  : () => _openProductById(idProducto),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    const Icon(
                      Icons.link_rounded,
                      size: 15,
                      color: AppColors.textLight,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            nombre,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          if (sku.isNotEmpty)
                            Text(
                              sku,
                              style: const TextStyle(
                                fontSize: 10.5,
                                color: AppColors.textLight,
                              ),
                            ),
                        ],
                      ),
                    ),
                    Text(
                      '${_numPlain(cantidad)} $unidad',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(width: 4),
                    const Icon(
                      Icons.chevron_right_rounded,
                      size: 16,
                      color: AppColors.textLight,
                    ),
                  ],
                ),
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildEquivalenceNotesCard() {
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _panelHeader(
            'Notas de equivalencia',
            subtitle: 'Registro histórico de presentaciones',
          ),
          const SizedBox(height: 10),
          _hairline(),
          const SizedBox(height: 8),
          if (_isLoadingEquivalences)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(child: CircularProgressIndicator()),
            )
          else
            ..._equivalenceNotes.map(
              (nota) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      nota['presentacion']?.toString() ?? 'Presentación',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    if ((nota['observaciones'] ?? '').toString().isNotEmpty)
                      Text(
                        nota['observaciones'].toString(),
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: AppColors.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ── Promociones ─────────────────────────────────────────────────────────

  Widget _buildPromotionsCard() {
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _panelHeader(
            'Promociones vigentes',
            subtitle: _isLoadingPromotions
                ? 'Cargando…'
                : '${_promotions.length} promociones',
          ),
          const SizedBox(height: 10),
          _hairline(),
          const SizedBox(height: 8),
          if (_isLoadingPromotions)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_promotions.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 14),
              child: Text(
                'Sin promociones activas para este producto.',
                style: TextStyle(fontSize: 12.5, color: AppColors.textLight),
              ),
            )
          else
            ..._promotions.map((promo) {
              final activa = promo['activa'] == true;
              final original = promo['precio_original'];
              final promocional = promo['precio_promocional'];
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    _chip(
                      activa ? 'Activa' : 'Inactiva',
                      activa ? AppColors.success : AppColors.textLight,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        promo['promocion']?.toString() ?? 'Promoción',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    if (original is num)
                      Text(
                        '${_money(original.toDouble())} CUP',
                        style: const TextStyle(
                          fontSize: 11.5,
                          decoration: TextDecoration.lineThrough,
                          color: AppColors.textLight,
                        ),
                      ),
                    if (promocional is num) ...[
                      const SizedBox(width: 8),
                      Text(
                        '${_money(promocional.toDouble())} CUP',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.success,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                    if ((promo['vigencia'] ?? '').toString().isNotEmpty) ...[
                      const SizedBox(width: 8),
                      Text(
                        promo['vigencia'].toString(),
                        style: const TextStyle(
                          fontSize: 10.5,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              );
            }),
        ],
      ),
    );
  }


  Widget _buildImageCard() {
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _panelHeader('Imagen'),
          const SizedBox(height: 10),
          _hairline(),
          const SizedBox(height: 12),
          Center(
            child: GestureDetector(
              onTap: _product.imageUrl.isEmpty ? null : _showFullScreenImage,
              child: _buildThumbnail(size: 160),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (_product.imageUrl.isNotEmpty)
                TextButton(
                  onPressed: _downloadImage,
                  child: const Text(
                    'Descargar',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              if (_canEdit)
                TextButton(
                  onPressed: () => showProductImageManager(
                    context,
                    product: _product,
                    onUpdated: _loadStock,
                  ),
                  child: const Text(
                    'Gestionar',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildActionsCard() {
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _panelHeader('Acciones'),
          const SizedBox(height: 10),
          _hairline(),
          const SizedBox(height: 10),
          _actionTile(
            Icons.point_of_sale_outlined,
            'Tarjeta de estiba',
            _openMovements,
          ),
          if (_canEdit)
            _actionTile(
              Icons.price_change_outlined,
              'Gestión de precios',
              () => Navigator.pushNamed(context, '/precios-productos'),
            ),
          if (_canEdit)
            _actionTile(
              Icons.copy_all_outlined,
              'Duplicar producto',
              _duplicateProduct,
            ),
          if (_canEdit)
            _actionTile(
              Icons.upload_file_outlined,
              'Importar códigos Excel',
              _importExcelCodes,
            ),
          if (_isOwner)
            _actionTile(
              Icons.price_change_outlined,
              'Corregir costo promedio',
              _corregirCosto,
            ),
          if (_canDelete)
            _actionTile(
              Icons.delete_outline_rounded,
              'Eliminar producto',
              _confirmDelete,
              color: AppColors.error,
            ),
        ],
      ),
    );
  }

  Widget _actionTile(
    IconData icon,
    String label,
    VoidCallback onTap, {
    Color? color,
  }) {
    final tint = color ?? AppColors.textPrimary;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Icon(icon, size: 16, color: tint),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: tint,
                ),
              ),
            ),
            const Icon(
              Icons.chevron_right_rounded,
              size: 16,
              color: AppColors.textLight,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMetadataCard() {
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _panelHeader('Metadatos'),
          const SizedBox(height: 10),
          _hairline(),
          const SizedBox(height: 6),
          _infoRow('ID', _product.id),
          _infoRow('Creado', _date(_product.createdAt)),
          _infoRow('Actualizado', _date(_product.updatedAt)),
        ],
      ),
    );
  }

  // ── Pestaña Precios ─────────────────────────────────────────────────────

  Widget _buildPricingTab() {
    final esperadoCup = _usdRate > 0 ? _precioUsd * _usdRate : 0.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _panelHeader(
                'Precio de venta',
                subtitle: 'CUP y USD con la tasa vigente de la tienda',
              ),
              const SizedBox(height: 10),
              _hairline(),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: _priceBox('Precio CUP', '${_money(_precioCup)} CUP'),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 3,
                    child: _priceBox(
                      'Precio USD',
                      _precioUsd > 0
                          ? '${_precioUsd.toStringAsFixed(2)} USD'
                          : '—',
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 3,
                    child: _priceBox(
                      'Tasa aplicada',
                      _usdRate > 0
                          ? '${_money(_usdRate)} CUP/USD'
                          : 'Sin tasa',
                    ),
                  ),
                ],
              ),
              if (_desajusteMoneda) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.warning.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: AppColors.warning.withOpacity(0.3),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.warning_amber_rounded,
                        size: 16,
                        color: AppColors.warning,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'El precio en CUP no coincide con el USD por la tasa '
                          'vigente (esperado ${_money(esperadoCup)} CUP). '
                          'Revísalo en Editar producto.',
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 12),
              if (_canEdit)
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    onPressed: _editProduct,
                    icon: const Icon(Icons.edit_outlined, size: 16),
                    label: const Text('Editar precios'),
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                      minimumSize: const Size(0, 34),
                      textStyle: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(9),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (_product.esOferta) ...[
          const SizedBox(height: 16),
          _panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _panelHeader('Precio de oferta'),
                const SizedBox(height: 10),
                _hairline(),
                const SizedBox(height: 12),
                Row(
                  children: [
                    _chip('Oferta activa', AppColors.success),
                    const SizedBox(width: 10),
                    Text(
                      '${_money(_product.precioOferta)} CUP',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: AppColors.success,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      '${_money(_precioCup)} CUP',
                      style: const TextStyle(
                        fontSize: 12,
                        decoration: TextDecoration.lineThrough,
                        color: AppColors.textLight,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      'Hasta ${_date(_product.fechaFinOferta)}',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 16),
        _panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _panelHeader(
                'Historiales y costos',
                subtitle:
                    'Detalle de cambios de precio, costos de recepción y costo promedio',
              ),
              const SizedBox(height: 10),
              _hairline(),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _historyButton(
                    'Historial de venta',
                    Icons.show_chart_rounded,
                    _showSalePriceHistory,
                  ),
                  _historyButton(
                    'Historial de costos',
                    Icons.receipt_long_outlined,
                    _showCostHistory,
                  ),
                  if (_canEdit)
                    _historyButton(
                      'Inicializar precios promedio',
                      Icons.auto_fix_high_rounded,
                      _initializeAveragePrices,
                    ),
                ],
              ),
            ],
          ),
        ),
        if (int.tryParse(_product.id) != null) ...[
          const SizedBox(height: 16),
          ProductCostosAdicionalesSection(
            idProducto: int.tryParse(_product.id) ?? 0,
            canEdit: _canEdit,
          ),
        ],
        const SizedBox(height: 16),
        _buildPromotionsCard(),
        const SizedBox(height: 16),
        _panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _panelHeader(
                'Historial de precios',
                subtitle: _priceHistory.isEmpty
                    ? 'Últimos 30 días'
                    : 'Último registrado: ${_money(_priceHistory.last.$2)} CUP',
              ),
              const SizedBox(height: 10),
              _hairline(),
              const SizedBox(height: 12),
              _buildHistoryChart(
                series: _priceHistory,
                isLoading: _isLoadingPriceHistory,
                color: AppColors.primary,
                emptyMessage: 'Sin cambios de precio en los últimos 30 días',
                asMoney: true,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _priceBox(String label, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label.toUpperCase(),
            style: const TextStyle(
              fontSize: 9.5,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.4,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  String _dayLabel(DateTime fecha) {
    String dos(int v) => v.toString().padLeft(2, '0');
    return '${dos(fecha.day)}/${dos(fecha.month)}';
  }

  /// Gráfico de líneas para los históricos de 30 días (precio y stock).
  Widget _buildHistoryChart({
    required List<(DateTime, double)> series,
    required bool isLoading,
    required Color color,
    required String emptyMessage,
    required bool asMoney,
  }) {
    if (isLoading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 28),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (series.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Center(
          child: Text(
            emptyMessage,
            style: const TextStyle(fontSize: 12.5, color: AppColors.textLight),
          ),
        ),
      );
    }

    final spots = <FlSpot>[];
    for (var i = 0; i < series.length; i++) {
      spots.add(FlSpot(i.toDouble(), series[i].$2));
    }

    var minY = series.first.$2;
    var maxY = series.first.$2;
    for (final punto in series) {
      if (punto.$2 < minY) minY = punto.$2;
      if (punto.$2 > maxY) maxY = punto.$2;
    }
    final soloNoNegativos = series.every((punto) => punto.$2 >= 0);
    if ((maxY - minY).abs() < 0.0001) {
      maxY += 1;
      minY = soloNoNegativos && minY > 0 ? 0 : minY - 1;
    } else {
      final margen = (maxY - minY) * 0.12;
      maxY += margen;
      minY = soloNoNegativos ? (minY - margen).clamp(0, minY) : minY - margen;
    }

    final interval = (spots.length / 4).ceilToDouble().clamp(1.0, 365.0);
    String valor(double value) =>
        asMoney ? NumberFormatter.formatCurrency(value) : value.toStringAsFixed(0);

    return SizedBox(
      height: 200,
      child: LineChart(
        LineChartData(
          minX: 0,
          maxX: (spots.length - 1).toDouble(),
          minY: minY,
          maxY: maxY,
          gridData: FlGridData(
            show: true,
            drawVerticalLine: false,
            getDrawingHorizontalLine:
                (value) =>
                    const FlLine(color: Color(0xFFEFF1F5), strokeWidth: 1),
          ),
          borderData: FlBorderData(show: false),
          titlesData: FlTitlesData(
            topTitles: const AxisTitles(
              sideTitles: SideTitles(showTitles: false),
            ),
            rightTitles: const AxisTitles(
              sideTitles: SideTitles(showTitles: false),
            ),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 26,
                interval: interval,
                getTitlesWidget: (value, meta) {
                  final index = value.toInt();
                  if (index < 0 || index >= series.length) {
                    return const SizedBox.shrink();
                  }
                  return Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      _dayLabel(series[index].$1),
                      style: const TextStyle(
                        fontSize: 9.5,
                        color: AppColors.textLight,
                      ),
                    ),
                  );
                },
              ),
            ),
            leftTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 46,
                getTitlesWidget: (value, meta) => Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Text(
                    valor(value),
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                      fontSize: 9.5,
                      color: AppColors.textLight,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
            ),
          ),
          lineBarsData: [
            LineChartBarData(
              spots: spots,
              isCurved: true,
              barWidth: 2.2,
              color: color,
              dotData: const FlDotData(show: false),
              belowBarData: BarAreaData(
                show: true,
                color: color.withOpacity(0.12),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Historiales y costos ────────────────────────────────────────────────

  Widget _historyButton(String label, IconData icon, VoidCallback onTap) {
    return OutlinedButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 16),
      label: Text(label),
      style: OutlinedButton.styleFrom(
        foregroundColor: AppColors.textPrimary,
        backgroundColor: Colors.white,
        side: const BorderSide(color: AppColors.border),
        minimumSize: const Size(0, 36),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
      ),
    );
  }

  String _dateTimeText(dynamic value) {
    DateTime? fecha;
    if (value is DateTime) {
      fecha = value;
    } else if (value is String) {
      fecha = DateTime.tryParse(value);
    }
    if (fecha == null) return '—';
    final local = fecha.toLocal();
    String dos(int v) => v.toString().padLeft(2, '0');
    return '${dos(local.day)}/${dos(local.month)}/${local.year} '
        '${dos(local.hour)}:${dos(local.minute)}';
  }

  String _numMoney(dynamic value) =>
      value is num ? '${_money(value.toDouble())} CUP' : '—';

  String _numUsd(dynamic value) =>
      value is num ? '${value.toStringAsFixed(2)} USD' : '—';

  String _numPlain(dynamic value) => value is num
      ? NumberFormatter.formatCurrency(value.toDouble())
      : (value?.toString() ?? '—');

  Future<void> _showSalePriceHistory() {
    return _showHistoryTable(
      title: 'Historial de precios de venta',
      loader: () => ProductService.getProductSalePriceHistoryDetail(_product.id),
      emptyMessage: 'Este producto no tiene cambios de precio registrados.',
      columns: [
        _HistoryColumn('Fecha', (row) => _dateTimeText(row['fecha'])),
        _HistoryColumn('CUP anterior', (row) => _numMoney(row['cup_anterior'])),
        _HistoryColumn('CUP nuevo', (row) => _numMoney(row['cup_nuevo'])),
        _HistoryColumn('USD nuevo', (row) => _numUsd(row['usd_nuevo'])),
        _HistoryColumn('Tasa', (row) => _numPlain(row['tasa_cambio'])),
        _HistoryColumn(
          'Conversión',
          (row) => row['conversion_ok'] == true
              ? 'OK'
              : (row['conversion_ok'] == false ? 'Revisar' : '—'),
        ),
      ],
    );
  }

  Future<void> _showCostHistory() {
    return _showHistoryTable(
      title: 'Historial de costos de recepción',
      loader: () => ProductService.getProductReceptionCostAudit(_product.id),
      emptyMessage: 'Sin recepciones con costo registrado.',
      columns: [
        _HistoryColumn('Fecha', (row) => _dateTimeText(row['created_at'])),
        _HistoryColumn('Operación', (row) => _numPlain(row['id_operacion'])),
        _HistoryColumn('Cantidad', (row) => _numPlain(row['cantidad'])),
        _HistoryColumn(
          'Costo unitario',
          (row) => _numMoney(row['precio_unitario']),
        ),
        _HistoryColumn('Proveedor', (row) {
          final recepcion = row['recepcion'];
          if (recepcion is Map) {
            final proveedor = recepcion['proveedor'] ?? recepcion['entregado_por'];
            if (proveedor != null) return proveedor.toString();
          }
          return '—';
        }),
      ],
    );
  }

  Future<void> _showHistoryTable({
    required String title,
    required Future<List<Map<String, dynamic>>> Function() loader,
    required List<_HistoryColumn> columns,
    required String emptyMessage,
  }) {
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 980, maxHeight: 660),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () => Navigator.of(dialogContext).pop(),
                    ),
                  ],
                ),
                _hairline(),
                const SizedBox(height: 10),
                SizedBox(
                  height: 500,
                  child: FutureBuilder<List<Map<String, dynamic>>>(
                    future: loader(),
                    builder: (context, snapshot) {
                      if (snapshot.connectionState != ConnectionState.done) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      if (snapshot.hasError) {
                        return Center(
                          child: Text(
                            'No se pudo cargar el historial.\n${snapshot.error}',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppColors.error,
                            ),
                          ),
                        );
                      }
                      final rows =
                          snapshot.data ?? const <Map<String, dynamic>>[];
                      if (rows.isEmpty) {
                        return Center(
                          child: Text(
                            emptyMessage,
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: AppColors.textLight,
                            ),
                          ),
                        );
                      }
                      return Column(
                        children: [
                          Row(
                            children: [
                              for (final column in columns)
                                Expanded(child: _th(column.label)),
                            ],
                          ),
                          const SizedBox(height: 6),
                          _hairline(),
                          Expanded(
                            child: ListView.separated(
                              itemCount: rows.length,
                              separatorBuilder:
                                  (_, __) => Container(
                                    height: 1,
                                    color: const Color(0xFFF3F4F6),
                                  ),
                              itemBuilder: (context, index) {
                                final row = rows[index];
                                return Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 9,
                                  ),
                                  child: Row(
                                    children: [
                                      for (final column in columns)
                                        Expanded(
                                          child: Text(
                                            column.value(row),
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 12,
                                              color: AppColors.textPrimary,
                                              fontFeatures: [
                                                FontFeature.tabularFigures(),
                                              ],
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
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _initializeAveragePrices() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final result = await ProductService.initializePresentationAveragePrices(
        productId: _product.id,
      );
      if (!mounted) return;
      final actualizadas =
          result['actualizadas'] ?? result['updated'] ?? result['count'] ?? '—';
      messenger.showSnackBar(
        SnackBar(
          content: Text('Precios promedio inicializados: $actualizadas'),
          backgroundColor: AppColors.success,
        ),
      );
      await _loadPriceHistory();
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text('No se pudieron inicializar los precios: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  // ── Pestaña Inventario ──────────────────────────────────────────────────

  Widget _buildInventoryTab() {
    final snapshot = _snapshot;
    final idProducto = _productoIdInt;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_product.esCombustible && idProducto != null)
          IsotanquesProductoDetalle(
            idProducto: idProducto,
            esCombustible: true,
            alRegistrarMerma: _loadStock,
          ),
        _panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _panelHeader(
                'Existencia',
                subtitle: 'Stock mixto por presentaciones',
                trailing: TextButton(
                  onPressed: _loadStock,
                  child: const Text('Actualizar'),
                ),
              ),
              const SizedBox(height: 10),
              _hairline(),
              const SizedBox(height: 12),
              if (_isLoadingStock)
                const Center(
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: 20),
                    child: CircularProgressIndicator(),
                  ),
                )
              else ...[
                Row(
                  children: [
                    Expanded(
                      child: _priceBox(
                        'Stock total',
                        snapshot?.total.texto ?? 'Sin stock registrado',
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _priceBox(
                        'Equivalente base',
                        snapshot == null
                            ? '—'
                            : NumberFormatter.formatCurrency(
                                snapshot.total.equivalenteBase,
                              ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _priceBox(
                        'Ubicaciones',
                        '${snapshot?.ubicaciones.length ?? 0}',
                      ),
                    ),
                  ],
                ),
                if (snapshot != null && snapshot.ubicaciones.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  _hairline(),
                  const SizedBox(height: 6),
                  ...snapshot.ubicaciones.map(
                    (ubicacion) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  ubicacion.almacen,
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.textPrimary,
                                  ),
                                ),
                                Text(
                                  ubicacion.ubicacion,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: AppColors.textLight,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (_product.esPorLotes)
                            TextButton(
                              onPressed: () => _showLotes(ubicacion),
                              style: TextButton.styleFrom(
                                foregroundColor: AppColors.primary,
                                minimumSize: const Size(0, 26),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                ),
                                tapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                                textStyle: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              child: const Text('Lotes'),
                            ),
                          const SizedBox(width: 8),
                          Text(
                            ubicacion.stock.texto,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textPrimary,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: OutlinedButton.icon(
                  onPressed: _openMovements,
                  icon: const Icon(Icons.receipt_long_outlined, size: 16),
                  label: const Text('Tarjeta de estiba'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.textPrimary,
                    side: const BorderSide(color: AppColors.border),
                    minimumSize: const Size(0, 34),
                    textStyle: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(9),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _buildStockHistoryCard(),
      ],
    );
  }

  /// Gráfico de stock (30 días) bajo la tarjeta de existencia.
  Widget _buildStockHistoryCard() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _panelHeader(
                'Historial de stock',
                subtitle: _stockHistory.isEmpty
                    ? 'Últimos 30 días'
                    : 'Saldo actual: '
                          '${NumberFormatter.formatCurrency(_stockHistory.last.$2)}',
              ),
              const SizedBox(height: 10),
              _hairline(),
              const SizedBox(height: 12),
              _buildHistoryChart(
                series: _stockHistory,
                isLoading: _isLoadingStockHistory,
                color: AppColors.success,
                emptyMessage: 'Sin movimientos de stock en los últimos 30 días',
                asMoney: false,
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ── Pestaña Presentaciones ──────────────────────────────────────────────

  Widget _buildPresentationsTab() {
    final presentaciones = _product.presentaciones;
    final canonicas = _presentacionesCanonicas;

    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _panelHeader(
            'Presentaciones y equivalencias',
            subtitle: _isLoadingPresentaciones
                ? 'Cargando cadena de presentaciones…'
                : canonicas.isNotEmpty
                ? '${canonicas.length} presentaciones en la cadena'
                : '${presentaciones.length} configuradas',
          ),
          const SizedBox(height: 10),
          _hairline(),
          const SizedBox(height: 4),
          if (canonicas.isNotEmpty) ...[
            Row(
              children: [
                Expanded(flex: 5, child: _th('Presentación')),
                Expanded(flex: 3, child: _th('Equivalencia base', right: true)),
                Expanded(flex: 4, child: _th('Tipo', right: true)),
              ],
            ),
            _hairline(),
            ...canonicas.asMap().entries.map((entry) {
              final p = entry.value;
              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    child: Row(
                      children: [
                        Expanded(
                          flex: 5,
                          child: Text(
                            p.nombre,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 3,
                          child: Text(
                            NumberFormatter.formatCurrency(p.factorRel),
                            textAlign: TextAlign.right,
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: AppColors.textSecondary,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 4,
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: Wrap(
                              spacing: 6,
                              children: [
                                if (p.esBase)
                                  _chip('Base', AppColors.primary),
                                if (p.esFraccionable)
                                  _chip('Fraccionable', AppColors.info),
                                if (!p.esBase && !p.esFraccionable)
                                  _chip('Empaque', AppColors.textSecondary),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (entry.key != canonicas.length - 1)
                    Container(height: 1, color: const Color(0xFFF3F4F6)),
                ],
              );
            }),
          ] else ...[
            Row(
              children: [
                Expanded(flex: 5, child: _th('Presentación')),
                Expanded(flex: 3, child: _th('Cantidad', right: true)),
                Expanded(flex: 4, child: _th('Precio promedio', right: true)),
              ],
            ),
            _hairline(),
            if (presentaciones.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Center(
                child: Text(
                  'Este producto no tiene presentaciones configuradas.',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: AppColors.textLight,
                  ),
                ),
              ),
            )
          else
            ...presentaciones.asMap().entries.map((entry) {
              final p = entry.value;
              final nombre =
                  (p['presentacion'] ?? p['denominacion'] ?? p['nombre'] ?? 'Presentación')
                      .toString();
              final cantidad = p['cantidad'] ?? p['factor_rel'] ?? '—';
              final precioUsd = p['precio_promedio'] ?? p['precio_usd'];
              final precioCup = p['precio_venta_cup'] ??
                  (_usdRate > 0 && precioUsd is num
                      ? precioUsd.toDouble() * _usdRate
                      : null);

              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    child: Row(
                      children: [
                        Expanded(
                          flex: 5,
                          child: Text(
                            nombre,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 3,
                          child: Text(
                            cantidad is num
                                ? NumberFormatter.formatCurrency(
                                    cantidad.toDouble(),
                                  )
                                : cantidad.toString(),
                            textAlign: TextAlign.right,
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: AppColors.textSecondary,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 4,
                          child: Text(
                            precioCup is num
                                ? '${_money(precioCup.toDouble())} CUP'
                                : (precioUsd is num
                                      ? '${precioUsd.toStringAsFixed(2)} USD'
                                      : 'Sin precio'),
                            textAlign: TextAlign.right,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textPrimary,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (entry.key != presentaciones.length - 1)
                    Container(height: 1, color: const Color(0xFFF3F4F6)),
                ],
              );
            }),
          ],
        ],
      ),
    );
  }

  Widget _th(String label, {bool right = false}) {
    return Text(
      label.toUpperCase(),
      textAlign: right ? TextAlign.right : TextAlign.left,
      style: const TextStyle(
        fontSize: 10,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.5,
        color: AppColors.textSecondary,
      ),
    );
  }

  // ── Acciones ────────────────────────────────────────────────────────────

  // ── Acciones adicionales de la ficha ────────────────────────────────────

  Future<void> _showFullScreenImage() async {
    if (_product.imageUrl.isEmpty) return;
    await showDialog<void>(
      context: context,
      builder:
          (dialogContext) => Dialog.fullscreen(
            backgroundColor: Colors.black,
            child: Stack(
              children: [
                Positioned.fill(
                  child: InteractiveViewer(
                    child: Center(
                      child: Image.network(
                        _product.imageUrl,
                        fit: BoxFit.contain,
                        errorBuilder:
                            (_, __, ___) => const Icon(
                              Icons.broken_image_outlined,
                              color: Colors.white,
                              size: 48,
                            ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 12,
                  right: 12,
                  child: IconButton(
                    icon: const Icon(Icons.close_rounded, color: Colors.white),
                    onPressed: () => Navigator.of(dialogContext).pop(),
                  ),
                ),
              ],
            ),
          ),
    );
  }

  Future<void> _showLotes(ProductStockLocationSnapshot ubicacion) async {
    final idProducto = _productoIdInt;
    if (idProducto == null) return;

    await showDialog<void>(
      context: context,
      builder:
          (dialogContext) => Dialog(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 660, maxHeight: 580),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Lotes · ${ubicacion.ubicacion}',
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close_rounded, size: 18),
                          onPressed: () => Navigator.of(dialogContext).pop(),
                        ),
                      ],
                    ),
                    _hairline(),
                    const SizedBox(height: 10),
                    SizedBox(
                      height: 440,
                      child: FutureBuilder<List<LoteStockInfo>>(
                        future: InventoryService.getLotesEnUbicacion(
                          ubicacion.idUbicacion,
                          idProducto: idProducto,
                          ubicacionLabel: ubicacion.ubicacion,
                        ),
                        builder: (context, snapshot) {
                          if (snapshot.connectionState !=
                              ConnectionState.done) {
                            return const Center(
                              child: CircularProgressIndicator(),
                            );
                          }
                          final lotes =
                              snapshot.data ?? const <LoteStockInfo>[];
                          if (lotes.isEmpty) {
                            return const Center(
                              child: Text(
                                'Sin lotes registrados en esta ubicación.',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: AppColors.textLight,
                                ),
                              ),
                            );
                          }
                          return ListView.separated(
                            itemCount: lotes.length,
                            separatorBuilder:
                                (_, __) => Container(
                                  height: 1,
                                  color: const Color(0xFFF3F4F6),
                                ),
                            itemBuilder: (context, index) {
                              final lote = lotes[index];
                              final color = switch (lote.estadoCaducidad) {
                                'expired' => AppColors.error,
                                'expiring' => AppColors.warning,
                                'sin_lote' => AppColors.textLight,
                                _ => AppColors.success,
                              };
                              final etiqueta = switch (lote.estadoCaducidad) {
                                'expired' => 'Vencido',
                                'expiring' => 'Por vencer',
                                'sin_lote' => 'Sin lote',
                                _ => 'OK',
                              };

                              return Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 8,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            lote.codigoLote.isEmpty
                                                ? 'Sin lote'
                                                : lote.codigoLote,
                                            style: const TextStyle(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w600,
                                              color: AppColors.textPrimary,
                                            ),
                                          ),
                                          Text(
                                            lote.fechaVencimiento == null
                                                ? 'Sin vencimiento'
                                                : 'Vence ${_date(lote.fechaVencimiento)}',
                                            style: const TextStyle(
                                              fontSize: 11,
                                              color: AppColors.textLight,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Text(
                                      NumberFormatter.formatCurrency(
                                        lote.cantidadFinal,
                                      ),
                                      style: const TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        color: AppColors.textPrimary,
                                        fontFeatures: [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    _chip(etiqueta, color),
                                    if (lote.estadoCaducidad == 'sin_lote' &&
                                        _canEdit) ...[
                                      const SizedBox(width: 6),
                                      TextButton(
                                        onPressed: () async {
                                          final ok = await showAsignarLoteDialog(
                                            context: dialogContext,
                                            loteSinLote: lote,
                                            productName: _product.name,
                                            presentacionLabel:
                                                ubicacion.ubicacion,
                                          );
                                          if (ok && dialogContext.mounted) {
                                            Navigator.of(dialogContext).pop();
                                            _loadStock();
                                          }
                                        },
                                        child: const Text(
                                          'Asignar',
                                          style: TextStyle(fontSize: 11.5),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              );
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
    );
  }

  Future<void> _openProductById(int idProducto) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final completo = await ProductService.getProductoCompletoById(idProducto);
      if (!mounted || completo == null) return;
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ProductDetailWebScreen(product: completo),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('No se pudo abrir el producto: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  Future<void> _corregirCosto() async {
    final id = _productoIdInt;
    if (id == null) return;

    final controller = TextEditingController();
    final nuevo = await showDialog<double>(
      context: context,
      builder:
          (dialogContext) => AlertDialog(
            title: const Text('Corregir costo promedio'),
            content: TextField(
              controller: controller,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: 'Nuevo costo unitario (USD)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Cancelar'),
              ),
              ElevatedButton(
                onPressed: () {
                  final valor = double.tryParse(
                    controller.text.replaceAll(',', '.').trim(),
                  );
                  if (valor != null && valor > 0) {
                    Navigator.of(dialogContext).pop(valor);
                  }
                },
                child: const Text('Guardar'),
              ),
            ],
          ),
    );
    controller.dispose();
    if (nuevo == null) return;

    final messenger = ScaffoldMessenger.of(context);
    try {
      final ok = await ProductService.corregirCostoRecepcion(
        idProducto: id,
        nuevoCostoUnitario: nuevo,
        eventoFecha: DateTime.now(),
      );
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            ok ? 'Costo corregido' : 'No se pudo corregir el costo',
          ),
          backgroundColor: ok ? AppColors.success : AppColors.warning,
        ),
      );
      if (ok) await _loadPriceHistory();
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Error al corregir el costo: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  Future<void> _importExcelCodes() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['xlsx', 'xls'],
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final bytes = result.files.first.bytes;
      if (bytes == null) return;

      final book = xls.Excel.decodeBytes(bytes);
      final actualizaciones = <Map<String, String>>[];
      for (final nombreHoja in book.tables.keys) {
        final hoja = book.tables[nombreHoja];
        if (hoja == null) continue;
        for (final fila in hoja.rows) {
          if (fila.length < 2) continue;
          final codigo = fila[0]?.value?.toString().trim() ?? '';
          final nombre = fila[1]?.value?.toString().trim() ?? '';
          if (codigo.isEmpty || nombre.isEmpty) continue;
          final lower = codigo.toLowerCase();
          if (lower == 'codigo' || lower == 'código') continue;
          actualizaciones.add({'codigo': codigo, 'denominacion': nombre});
        }
        break;
      }

      if (actualizaciones.isEmpty) {
        messenger.showSnackBar(
          const SnackBar(
            content: Text('El archivo no tiene filas válidas (código, nombre)'),
            backgroundColor: AppColors.warning,
          ),
        );
        return;
      }

      if (!mounted) return;
      final confirmar = await showDialog<bool>(
        context: context,
        builder:
            (dialogContext) => AlertDialog(
              title: const Text('Importar códigos Excel'),
              content: Text(
                'Se actualizarán ${actualizaciones.length} nombres cortos en la '
                'tienda. ¿Continuar?',
                style: const TextStyle(fontSize: 13),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: const Text('Cancelar'),
                ),
                ElevatedButton(
                  onPressed: () => Navigator.of(dialogContext).pop(true),
                  child: const Text('Importar'),
                ),
              ],
            ),
      );
      if (confirmar != true) return;

      final respuesta = await ProductService.updateMultipleProductShortNames(
        actualizaciones,
      );
      if (!mounted) return;
      final resumen = respuesta['summary'];
      final procesados = resumen is Map
          ? (resumen['successful'] ?? resumen['total_processed'] ?? '—')
          : '—';
      messenger.showSnackBar(
        SnackBar(
          content: Text('Importación completada: $procesados actualizados'),
          backgroundColor: AppColors.success,
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Error al importar el Excel: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  void _editProduct() {
    if (!_canEdit) {
      NavigationGuard.showActionDeniedMessage(context, 'Editar producto');
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AddProductScreen(
          product: _product,
          webLayout: PlatformUtils.isWeb,
        ),
      ),
    );
  }

  Future<void> _duplicateProduct() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final result = await ProductService.duplicateProduct(_product.id);
      if (!mounted) return;
      if (result != null) {
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Producto duplicado'),
            backgroundColor: AppColors.success,
          ),
        );
        Navigator.of(context).pop(true);
      } else {
        messenger.showSnackBar(
          const SnackBar(
            content: Text('No se pudo duplicar el producto'),
            backgroundColor: AppColors.warning,
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text('Error al duplicar: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  void _openMovements() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ProductMovementsScreen(product: _product),
      ),
    );
  }

  Future<void> _downloadImage() async {
    if (_product.imageUrl.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ProductImageDownloadService.downloadProductImage(
        imageUrl: _product.imageUrl,
        productName: _product.name.isNotEmpty
            ? _product.name
            : _product.denominacion,
        sku: _product.sku,
      );
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Imagen descargada'),
          backgroundColor: AppColors.success,
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Error al descargar la imagen: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  Future<void> _confirmDelete() async {
    if (!_canDelete) {
      NavigationGuard.showActionDeniedMessage(context, 'Eliminar producto');
      return;
    }
    final confirmado = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Eliminar producto'),
        content: Text(
          'Se eliminará "${_product.name}". Esta acción no se puede deshacer.',
          style: const TextStyle(fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (confirmado != true) return;

    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    try {
      final ok = await ProductService.deleteProduct(_product.id);
      if (!mounted) return;
      if (ok) {
        navigator.pop(true);
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Producto eliminado'),
            backgroundColor: AppColors.success,
          ),
        );
      } else {
        messenger.showSnackBar(
          const SnackBar(
            content: Text('No se pudo eliminar el producto'),
            backgroundColor: AppColors.warning,
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text('Error al eliminar: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }
}

class _HistoryColumn {
  const _HistoryColumn(this.label, this.value);

  final String label;
  final String Function(Map<String, dynamic> row) value;
}
