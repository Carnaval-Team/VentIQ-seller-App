import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../config/app_colors.dart';
import '../models/product.dart';
import '../services/currency_service.dart';
import '../services/permissions_service.dart';
import '../services/product_image_download_service.dart';
import '../services/product_service.dart';
import '../utils/navigation_guard.dart';
import '../utils/number_formatter.dart';
import '../utils/platform_utils.dart';
import '../widgets/admin_drawer.dart';
import '../widgets/product_barcode_dialog.dart';
import '../widgets/product_image_dialog.dart';
import 'product_detail_screen.dart';
import 'product_detail_web_screen.dart';
import '../widgets/admin_navigation_chrome.dart';

/// Listado de productos optimizado para la vista web de escritorio.
///
/// La pantalla móvil (`ProductsScreen`) queda intacta: `main.dart` enruta
/// `/products` a esta versión solo cuando `PlatformUtils.isWeb`.
class ProductsWebScreen extends StatefulWidget {
  const ProductsWebScreen({super.key});

  @override
  State<ProductsWebScreen> createState() => _ProductsWebScreenState();
}

class _ProductsWebScreenState extends State<ProductsWebScreen> {
  final TextEditingController _searchController = TextEditingController();
  final PermissionsService _permissionsService = PermissionsService();

  List<Product> _products = [];
  List<Map<String, dynamic>> _categories = [];
  bool _isLoading = true;
  double _usdRate = 0;
  bool _canCreateProduct = false;
  bool _canEditProduct = false;
  bool _canDeleteProduct = false;

  String _query = '';
  String _tipo = 'todos';
  String _stockFilter = 'todos';
  int? _categoryId;
  int _page = 0;
  static const int _pageSize = 20;

  @override
  void initState() {
    super.initState();
    _loadPermissions();
    _loadCategories();
    _loadProducts();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadPermissions() async {
    final results = await Future.wait([
      _permissionsService.canPerformAction('product.create'),
      _permissionsService.canPerformAction('product.edit'),
      _permissionsService.canPerformAction('product.delete'),
    ]);
    if (!mounted) return;
    setState(() {
      _canCreateProduct = results[0];
      _canEditProduct = results[1];
      _canDeleteProduct = results[2];
    });
  }

  Future<void> _loadCategories() async {
    try {
      final categorias = await ProductService.getCategorias();
      if (!mounted) return;
      setState(() => _categories = categorias);
    } catch (_) {
      // Sin categorías la vista sigue funcionando con "Todas".
    }
  }

  Future<void> _loadProducts() async {
    setState(() => _isLoading = true);
    try {
      final rate = await CurrencyService.getEffectiveUsdToCupRate();
      // `ProductService` ya completa `esCombustible`/`esPaquete`, que la RPC no
      // devuelve, así que los filtros de tipo funcionan aquí y en móvil.
      final productos = await ProductService.getProductsByTienda(
        categoryId: _categoryId,
        soloDisponibles: false,
      );
      if (!mounted) return;
      setState(() {
        _products = productos;
        _usdRate = rate;
        _isLoading = false;
        _page = 0;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Error al cargar productos: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  // ── Filtrado y paginación (cliente) ─────────────────────────────────────

  List<Product> get _filtered {
    final query = _query.trim().toLowerCase();
    return _products.where((p) {
      if (query.isNotEmpty) {
        final coincide =
            p.name.toLowerCase().contains(query) ||
            p.sku.toLowerCase().contains(query) ||
            p.barcode.toLowerCase().contains(query) ||
            p.categoryName.toLowerCase().contains(query);
        if (!coincide) return false;
      }

      final tipoOk = switch (_tipo) {
        'fisico' =>
          !p.esElaborado && !p.esServicio && !p.esPaquete && !p.esCombustible,
        'elaborado' => p.esElaborado,
        'servicio' => p.esServicio,
        'paquete' => p.esPaquete,
        'combustible' => p.esCombustible,
        _ => true,
      };
      if (!tipoOk) return false;

      final stockOk = switch (_stockFilter) {
        'sin' => p.stockDisponible <= 0,
        'bajo' => p.stockDisponible > 0 && p.stockDisponible <= 10,
        'ok' => p.stockDisponible > 10,
        _ => true,
      };
      if (!stockOk) return false;

      return true;
    }).toList();
  }

  List<Product> get _pageItems {
    final filtered = _filtered;
    final start = _page * _pageSize;
    if (start >= filtered.length) return const [];
    final end = (start + _pageSize).clamp(0, filtered.length);
    return filtered.sublist(start, end);
  }

  int get _pageCount {
    final total = _filtered.length;
    if (total == 0) return 1;
    return ((total - 1) ~/ _pageSize) + 1;
  }

  // ── Utilidades de presentación ──────────────────────────────────────────

  bool get _isWide => MediaQuery.of(context).size.width >= 980;

  String _tipoLabel(Product p) {
    if (p.esCombustible) return 'Combustible';
    if (p.esServicio) return 'Servicio';
    if (p.esPaquete) return 'Paquete';
    if (p.esElaborado) return 'Elaborado';
    return 'Físico';
  }

  Color _tipoColor(Product p) {
    if (p.esCombustible) return AppColors.success;
    if (p.esServicio) return const Color(0xFF7C3AED);
    if (p.esPaquete) return AppColors.textSecondary;
    if (p.esElaborado) return AppColors.warning;
    return AppColors.info;
  }

  (String, Color) _stockBadge(Product p) {
    if (p.esServicio) return ('—', AppColors.textLight);
    if (p.stockDisponible <= 0) return ('Sin stock', AppColors.error);
    if (p.stockDisponible <= 10) return ('Bajo', AppColors.warning);
    return ('OK', AppColors.success);
  }

  Widget _pill(String label, Color color) {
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

  Widget _th(String label, {bool right = false, bool center = false}) {
    return Text(
      label.toUpperCase(),
      textAlign: right
          ? TextAlign.right
          : (center ? TextAlign.center : TextAlign.left),
      style: const TextStyle(
        fontSize: 10,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.5,
        color: AppColors.textSecondary,
      ),
    );
  }

  // ── Estructura ──────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        title: const Text(
          'Gestión de Productos',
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
            icon: const Icon(Icons.refresh, color: Colors.white),
            onPressed: _loadProducts,
            tooltip: 'Actualizar',
          ),
          Builder(
            builder:
                (context) => IconButton(
                  icon: const Icon(Icons.menu, color: Colors.white),
                  onPressed: () => Scaffold.of(context).openEndDrawer(),
                  tooltip: 'Menú',
                ),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
            child: _buildPageHeader(),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: _buildToolbar(),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : _panel(
                    padding: const EdgeInsets.all(0),
                    child: Column(
                      children: [
                        Expanded(
                          child: _isWide
                              ? _buildTable()
                              : _buildCardsList(),
                        ),
                        _buildFooter(),
                      ],
                    ),
                  ),
            ),
          ),
        ],
      ),
      endDrawer: const AdminDrawer(),
    );
  }

  Widget _buildPageHeader() {
    final activos = _products.where((p) => p.isActive).length;
    final sinStock = _products.where((p) => p.stockDisponible <= 0).length;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Productos / Listado',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  letterSpacing: 0.2,
                  color: AppColors.textLight,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Gestión de productos',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.4,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '${_products.length} productos · $activos activos · $sinStock sin stock',
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        _outlineButton(
          'Importar Excel',
          Icons.upload_file_rounded,
          () => NavigationGuard.navigateWithPermission(context, '/excel-import'),
        ),
        const SizedBox(width: 8),
        _outlineButton(
          'Precios',
          Icons.price_change_outlined,
          () => Navigator.pushNamed(context, '/precios-productos'),
        ),
        if (_canCreateProduct) ...[
          const SizedBox(width: 8),
          FilledButton.icon(
            onPressed: () => NavigationGuard.navigateWithPermission(
              context,
              '/add-product',
            ),
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('Nuevo producto'),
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

  Widget _buildToolbar() {
    final tipos = [
      ('todos', 'Todos'),
      ('fisico', 'Físicos'),
      ('elaborado', 'Elaborados'),
      ('servicio', 'Servicios'),
      ('paquete', 'Paquetes'),
      ('combustible', 'Combustibles'),
    ];

    return _panel(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Wrap(
        spacing: 10,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SizedBox(
            width: 280,
            child: TextField(
              controller: _searchController,
              onChanged: (value) => setState(() {
                _query = value;
                _page = 0;
              }),
              style: const TextStyle(fontSize: 12.5),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Buscar por nombre, SKU o código de barras…',
                hintStyle: const TextStyle(
                  fontSize: 12.5,
                  color: AppColors.textLight,
                ),
                prefixIcon: const Icon(
                  Icons.search_rounded,
                  size: 18,
                  color: AppColors.textLight,
                ),
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: const BorderSide(color: AppColors.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: const BorderSide(color: AppColors.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: const BorderSide(color: AppColors.primary),
                ),
              ),
            ),
          ),
          ...tipos.map((tipo) {
            final activo = _tipo == tipo.$1;
            return ChoiceChip(
              label: Text(tipo.$2),
              selected: activo,
              onSelected: (_) => setState(() {
                _tipo = tipo.$1;
                _page = 0;
              }),
              labelStyle: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: activo ? AppColors.primary : AppColors.textSecondary,
              ),
              backgroundColor: Colors.white,
              selectedColor: AppColors.primary.withOpacity(0.12),
              side: BorderSide(
                color: activo ? AppColors.primary.withOpacity(0.4) : AppColors.border,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
              showCheckmark: false,
            );
          }),
          _inlineFilter(
            'Categoría',
            width: 148,
            child: _dropdown<int?>(
              value: _categoryId,
              hint: 'Todas',
              items: [
                const DropdownMenuItem<int?>(value: null, child: Text('Todas')),
                ..._categories.map(
                  (c) => DropdownMenuItem<int?>(
                    value: (c['id'] as num?)?.toInt(),
                    child: Text(
                      c['denominacion']?.toString() ?? 'Sin nombre',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
              onChanged: (value) {
                setState(() => _categoryId = value);
                _loadProducts();
              },
            ),
          ),
          _inlineFilter(
            'Stock',
            width: 112,
            child: _dropdown<String>(
              value: _stockFilter,
              hint: 'Todos',
              items: const [
                DropdownMenuItem(value: 'todos', child: Text('Todos')),
                DropdownMenuItem(value: 'ok', child: Text('Con stock')),
                DropdownMenuItem(value: 'bajo', child: Text('Stock bajo')),
                DropdownMenuItem(value: 'sin', child: Text('Sin stock')),
              ],
              onChanged: (value) => setState(() {
                _stockFilter = value ?? 'todos';
                _page = 0;
              }),
            ),
          ),
          Text(
            '${_filtered.length} resultados',
            style: const TextStyle(fontSize: 11.5, color: AppColors.textLight),
          ),
        ],
      ),
    );
  }

  /// Filtro con su etiqueta dentro de la misma caja: así queda a la altura de
  /// los chips y del buscador en vez de sobresalir por una etiqueta encima.
  Widget _inlineFilter(
    String label, {
    required Widget child,
    double width = 150,
  }) {
    return Container(
      height: 34,
      padding: const EdgeInsets.only(left: 10, right: 4),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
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
          const SizedBox(width: 6),
          SizedBox(width: width, child: child),
        ],
      ),
    );
  }

  Widget _dropdown<T>({
    required T value,
    required String hint,
    required List<DropdownMenuItem<T>> items,
    required void Function(T?) onChanged,
  }) {
    return DropdownButtonHideUnderline(
      child: DropdownButton<T>(
        value: value,
        isDense: true,
        isExpanded: true,
        hint: Text(hint, style: const TextStyle(fontSize: 12)),
        style: const TextStyle(fontSize: 12, color: AppColors.textPrimary),
        icon: const Icon(
          Icons.keyboard_arrow_down_rounded,
          size: 18,
          color: AppColors.textSecondary,
        ),
        items: items,
        onChanged: onChanged,
      ),
    );
  }

  // ── Tabla (web ancha) ───────────────────────────────────────────────────

  Widget _buildTable() {
    final items = _pageItems;

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: const BoxDecoration(
            color: Color(0xFFF9FAFB),
            border: Border(bottom: BorderSide(color: AppColors.border)),
          ),
          child: Row(
            children: [
              Expanded(flex: 5, child: _th('Producto')),
              Expanded(flex: 2, child: _th('Categoría')),
              Expanded(flex: 2, child: _th('Precio', right: true)),
              Expanded(flex: 2, child: _th('Stock', right: true)),
              Expanded(flex: 2, child: _th('Tipo', center: true)),
              Expanded(flex: 2, child: _th('Estado', center: true)),
              const SizedBox(width: 176),
            ],
          ),
        ),
        Expanded(
          child: items.isEmpty
              ? _emptyState()
              : ListView.separated(
                  itemCount: items.length,
                  separatorBuilder: (_, __) => const Divider(
                    height: 1,
                    color: Color(0xFFF3F4F6),
                  ),
                  itemBuilder: (context, index) => _buildRow(items[index]),
                ),
        ),
      ],
    );
  }

  Widget _buildRow(Product product) {
    final (stockLabel, stockColor) = _stockBadge(product);
    final usd = _usdRate > 0 ? product.basePrice / _usdRate : 0.0;

    return InkWell(
      onTap: () => _openDetail(product),
      child: Container(
        height: 52,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            Expanded(
              flex: 5,
              child: Row(
                children: [
                  _thumbnail(product),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          product.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        Text(
                          product.sku.isEmpty ? 'Sin SKU' : product.sku,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 10.5,
                            color: AppColors.textLight,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              flex: 2,
              child: Text(
                product.categoryName.isEmpty ? 'Sin categoría' : product.categoryName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
            Expanded(
              flex: 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    '${NumberFormatter.formatCurrency(product.basePrice)} CUP',
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                  if (usd > 0)
                    Text(
                      '≈ ${usd.toStringAsFixed(2)} USD',
                      style: const TextStyle(
                        fontSize: 10,
                        color: AppColors.textLight,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              flex: 2,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Text(
                    product.esServicio
                        ? '—'
                        : '${product.stockDisponible}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: stockColor,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  if (!product.esServicio) ...[
                    const SizedBox(width: 6),
                    _pill(stockLabel, stockColor),
                  ],
                ],
              ),
            ),
            Expanded(
              flex: 2,
              child: Center(
                child: _pill(_tipoLabel(product), _tipoColor(product)),
              ),
            ),
            Expanded(
              flex: 2,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: product.isActive
                          ? AppColors.success
                          : AppColors.textLight,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    product.isActive ? 'Activo' : 'Inactivo',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: product.isActive
                          ? AppColors.textSecondary
                          : AppColors.textLight,
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(
              width: 176,
              child: _rowActions(product),
            ),
          ],
        ),
      ),
    );
  }

  // ── Tarjetas (ventana estrecha) ─────────────────────────────────────────

  Widget _buildCardsList() {
    final items = _pageItems;
    if (items.isEmpty) return _emptyState();

    return ListView.separated(
      padding: const EdgeInsets.all(12),
      itemCount: items.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final product = items[index];
        final (stockLabel, stockColor) = _stockBadge(product);
        return InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => _openDetail(product),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.border),
            ),
            child: Row(
              children: [
                _thumbnail(product),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        product.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${product.categoryName} · ${product.sku}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppColors.textLight,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          _pill(_tipoLabel(product), _tipoColor(product)),
                          if (!product.esServicio)
                            _pill(stockLabel, stockColor),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      '${NumberFormatter.formatCurrency(product.basePrice)} CUP',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    _rowActions(product),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _thumbnail(Product product) {
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        color: AppColors.primary.withOpacity(0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: product.imageUrl.isEmpty
          ? const Icon(
              Icons.inventory_2_outlined,
              size: 17,
              color: AppColors.primary,
            )
          : Image.network(
              product.imageUrl,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => const Icon(
                Icons.inventory_2_outlined,
                size: 17,
                color: AppColors.primary,
              ),
            ),
    );
  }

  /// Acciones por fila, equivalentes a las de la tarjeta móvil.
  Widget _rowActions(Product product) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        _iconBtn(
          Icons.visibility_outlined,
          AppColors.info,
          'Ver detalles',
          () => _openDetail(product),
        ),
        if (_canEditProduct)
          _iconBtn(
            Icons.qr_code_2_rounded,
            (product.barcode.isNotEmpty ||
                    (product.codigoBarras ?? '').isNotEmpty)
                ? AppColors.primary
                : AppColors.textLight,
            'Código de barras',
            () => ProductBarcodeDialog.show(
              context,
              product,
              onSaved: _reloadKeepingPage,
            ),
          ),
        if (product.imageUrl.isNotEmpty)
          _iconBtn(
            Icons.download_rounded,
            AppColors.info,
            'Descargar imagen',
            () => _downloadImage(product),
          ),
        if (_canEditProduct)
          _iconBtn(
            Icons.add_a_photo_outlined,
            const Color(0xFFF59E0B),
            'Gestionar imagen',
            () => showProductImageManager(
              context,
              product: product,
              onUpdated: _reloadKeepingPage,
            ),
          ),
        if (_canDeleteProduct)
          _iconBtn(
            Icons.delete_outline_rounded,
            AppColors.error,
            'Eliminar',
            () => _confirmDelete(product),
          ),
      ],
    );
  }

  Widget _iconBtn(
    IconData icon,
    Color color,
    String tooltip,
    VoidCallback onTap,
  ) {
    return SizedBox(
      width: 33,
      height: 33,
      child: IconButton(
        padding: EdgeInsets.zero,
        iconSize: 17,
        tooltip: tooltip,
        onPressed: onTap,
        icon: Icon(icon, color: color),
      ),
    );
  }

  Future<void> _downloadImage(Product product) async {
    if (product.imageUrl.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Este producto no tiene imagen'),
          backgroundColor: AppColors.warning,
        ),
      );
      return;
    }

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(
        child: CircularProgressIndicator(color: AppColors.primary),
      ),
    );

    try {
      await ProductImageDownloadService.downloadProductImage(
        imageUrl: product.imageUrl,
        productName: product.name.isNotEmpty ? product.name : product.denominacion,
        sku: product.sku,
      );
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            kIsWeb ? 'Imagen descargada' : 'Imagen lista para guardar/compartir',
          ),
          backgroundColor: AppColors.success,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Error al descargar imagen: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  Future<void> _confirmDelete(Product product) async {
    final id = int.tryParse(product.id);
    if (id == null) return;

    final confirmado = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Eliminar producto'),
        content: Text(
          'Se eliminará "${product.name}". Esta acción no se puede deshacer.',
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

    try {
      final result = await ProductService.deleteProductComplete(id);
      if (!mounted) return;
      if (result['success'] == true) {
        _loadProducts();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Producto eliminado'),
            backgroundColor: AppColors.success,
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(result['message']?.toString() ?? 'No se pudo eliminar'),
            backgroundColor: AppColors.warning,
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Error al eliminar: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  /// Recarga conservando la página actual: guardar un código de barras o una
  /// imagen no debe devolver al usuario a la primera página.
  Future<void> _reloadKeepingPage() async {
    final page = _page;
    await _loadProducts();
    if (!mounted) return;
    final maxPage = _pageCount - 1;
    setState(() => _page = page.clamp(0, maxPage < 0 ? 0 : maxPage));
  }

  void _openDetail(Product product) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlatformUtils.isWeb
            ? ProductDetailWebScreen(product: product)
            : ProductDetailScreen(product: product),
      ),
    );
  }

  Widget _emptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.inventory_2_outlined,
              size: 40,
              color: AppColors.textLight.withOpacity(0.7),
            ),
            const SizedBox(height: 10),
            const Text(
              'No hay productos con esos filtros',
              style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFooter() {
    final total = _filtered.length;
    final desde = total == 0 ? 0 : _page * _pageSize + 1;
    final hasta = ((_page + 1) * _pageSize).clamp(0, total);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      child: Row(
        children: [
          Text(
            'Mostrando $desde–$hasta de $total',
            style: const TextStyle(fontSize: 11.5, color: AppColors.textLight),
          ),
          const Spacer(),
          IconButton(
            onPressed: _page > 0 ? () => setState(() => _page--) : null,
            icon: const Icon(Icons.chevron_left_rounded, size: 18),
            tooltip: 'Anterior',
            visualDensity: VisualDensity.compact,
          ),
          Text(
            '${_page + 1} / $_pageCount',
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AppColors.textPrimary,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          IconButton(
            onPressed: _page < _pageCount - 1
                ? () => setState(() => _page++)
                : null,
            icon: const Icon(Icons.chevron_right_rounded, size: 18),
            tooltip: 'Siguiente',
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }
}
