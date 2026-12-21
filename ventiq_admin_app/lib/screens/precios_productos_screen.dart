import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../config/app_colors.dart';
import '../models/price_list.dart';
import '../services/costos_adicionales_service.dart';
import '../services/currency_service.dart';
import '../services/price_list_service.dart';
import '../services/product_service.dart';
import '../services/store_config_service.dart';
import '../services/user_preferences_service.dart';
import '../widgets/admin_bottom_navigation.dart';
import '../utils/navigation_guard.dart';

enum _StockFilter { todos, conStock, sinStock }

enum _MarginCompare { mayorQue, menorQue }

class PreciosProductosScreen extends StatefulWidget {
  const PreciosProductosScreen({super.key});

  @override
  State<PreciosProductosScreen> createState() => _PreciosProductosScreenState();
}

class _PreciosProductosScreenState extends State<PreciosProductosScreen> {
  final _supabase = Supabase.instance.client;
  final _userPrefs = UserPreferencesService();

  List<Map<String, dynamic>> _productos = [];
  List<Map<String, dynamic>> _filteredProductos = [];
  /// id_producto → costos adicionales activos
  Map<int, List<Map<String, dynamic>>> _costosAdicionalesByProducto = {};
  bool _isLoading = true;
  String _searchQuery = '';
  bool _filterSinPrecioVenta = false;
  bool _filterSinPrecioCosto = false;
  double? _filterPrecioCosto;
  _StockFilter _filterStock = _StockFilter.todos;
  _MarginCompare? _filterMarginCompare;
  double? _filterMarginPercent;
  double _usdRate = 0.0;
  String _metodoRedondeo = 'NO_REDONDEAR';
  bool _filterExpanded = false;
  bool _canViewGanancias = false;
  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _filterPrecioController = TextEditingController();
  final TextEditingController _filterMarginController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadProfitPermission();
    _loadData();
  }

  Future<void> _loadProfitPermission() async {
    // Estudio de % / margen en precios: visible para todos los roles con
    // acceso a esta pantalla (dueño, gerente, supervisor, auditor, etc.).
    // En Monitoreo → Tiempo real las ganancias siguen solo al dueño.
    if (!mounted) return;
    setState(() => _canViewGanancias = true);
  }

  @override
  void dispose() {
    _searchController.dispose();
    _filterPrecioController.dispose();
    _filterMarginController.dispose();
    super.dispose();
  }

  // ── carga ─────────────────────────────────────────────────────

  Future<void> _loadData() async {
    if (!mounted) return;
    setState(() => _isLoading = true);

    try {
      final storeId = await _userPrefs.getIdTienda();
      if (storeId == null) throw Exception('No se pudo obtener la tienda');

      // Cargar tasa de cambio (con fallback si falla)
      try {
        _usdRate = await CurrencyService.getEffectiveUsdToCupRate();
        if (_usdRate <= 0) _usdRate = 440.0;
      } catch (_) {
        _usdRate = 440.0;
      }

      // Cargar método de redondeo activo de la tienda
      try {
        _metodoRedondeo =
            await StoreConfigService.getMetodoRedondeoPrecioVenta(storeId);
      } catch (_) {
        _metodoRedondeo = 'NO_REDONDEAR';
      }

      // RPC optimizado: productos + precios + presentaciones + stock
      // + desglose de costo por ingrediente (elaborados/servicios)
      final rpcResp = await _supabase.rpc(
        'get_precios_productos_tienda',
        params: {'p_id_tienda': storeId},
      );

      final List<Map<String, dynamic>> combined = [];
      for (final prod in (rpcResp as List)) {
        final map = Map<String, dynamic>.from(prod as Map);
        combined.add({
          'id': map['id'] as int,
          'denominacion': map['denominacion'] ?? '',
          'sku': map['sku'] ?? '',
          'imagen': map['imagen'],
          'id_proveedor': map['id_proveedor'],
          'proveedor': map['proveedor'] as String?,
          'es_elaborado': map['es_elaborado'] == true,
          'es_servicio': map['es_servicio'] == true,
          'precio_venta': (map['precio_venta'] as num?)?.toDouble(),
          'precio_venta_usd': (map['precio_venta_usd'] as num?)?.toDouble(),
          'precio_venta_id': map['precio_venta_id'] as int?,
          'presentaciones': List<Map<String, dynamic>>.from(
            (map['presentaciones'] as List? ?? [])
                .map((e) => Map<String, dynamic>.from(e as Map)),
          ),
          'costo_ingredientes': map['costo_ingredientes'] != null
              ? Map<String, dynamic>.from(map['costo_ingredientes'] as Map)
              : null,
        });
      }

      final ids = combined.map((p) => p['id'] as int).toList();
      Map<int, List<Map<String, dynamic>>> costosMap = {};
      try {
        final costosRows =
            await CostosAdicionalesService().listarActivosPorProductos(ids);
        for (final row in costosRows) {
          final idProd = row['id_producto'] as int;
          costosMap.putIfAbsent(idProd, () => []).add(row);
        }
      } catch (_) {
        // Tabla aún no desplegada o sin acceso: la pantalla sigue sin desglose.
      }

      if (!mounted) return;
      setState(() {
        _productos = combined;
        _costosAdicionalesByProducto = costosMap;
        _applyFilter();
        _isLoading = false;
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

  bool _productHasStock(Map<String, dynamic> producto) {
    final pres = producto['presentaciones'] as List<Map<String, dynamic>>;
    if (pres.isEmpty) return false;
    return pres.any(
      (pp) => ((pp['stock_total'] as num?)?.toDouble() ?? 0.0) > 0,
    );
  }

  double? _marginPercentForPresentation(
    Map<String, dynamic> producto,
    Map<String, dynamic> pres,
  ) {
    final rawCosto = pres['precio_promedio'];
    final costoUsdVal = rawCosto is num
        ? rawCosto.toDouble()
        : double.tryParse(rawCosto?.toString() ?? '') ?? 0.0;
    final tieneCosto = costoUsdVal > 0;
    if (!tieneCosto) return null;

    final ventaCup = (producto['precio_venta'] as double?) ?? 0.0;
    final ventaUsd = (producto['precio_venta_usd'] as double?) ??
        (_usdRate > 0 && ventaCup > 1 ? ventaCup / _usdRate : null);
    if (ventaUsd == null || ventaUsd <= 0) return null;

    final gananciaUsd = ventaUsd - costoUsdVal;
    return (gananciaUsd / costoUsdVal) * 100;
  }

  /// Aplica el redondeo configurado en la tienda garantizando que en CUP
  /// siempre sea un número entero.
  static double _aplicarRedondeoCup(double precio, String metodo) {
    switch (metodo) {
      case 'REDONDEAR_POR_DEFECTO':
        return precio.roundToDouble();
      case 'REDONDEAR_POR_EXCESO':
        return precio.ceilToDouble();
      case 'REDONDEAR_A_MULT_5_POR_DEFECTO':
        return (precio / 5).round() * 5.0;
      case 'REDONDEAR_A_MULT_5_POR_EXCESO':
        return (precio / 5).ceil() * 5.0;
      case 'NO_REDONDEAR':
      default:
        return precio.roundToDouble();
    }
  }

  static String _etiquetaRedondeo(String metodo) {
    switch (metodo) {
      case 'REDONDEAR_POR_DEFECTO':
        return 'Redondear por defecto';
      case 'REDONDEAR_POR_EXCESO':
        return 'Redondear por exceso';
      case 'REDONDEAR_A_MULT_5_POR_DEFECTO':
        return 'Múltiplo de 5 (por defecto)';
      case 'REDONDEAR_A_MULT_5_POR_EXCESO':
        return 'Múltiplo de 5 (por exceso)';
      case 'NO_REDONDEAR':
      default:
        return 'Entero CUP';
    }
  }

  bool _productMatchesMarginFilter(Map<String, dynamic> producto) {
    if (_filterMarginCompare == null || _filterMarginPercent == null) {
      return true;
    }

    final pres = producto['presentaciones'] as List<Map<String, dynamic>>;
    if (pres.isEmpty) return false;

    for (final pp in pres) {
      final margin = _marginPercentForPresentation(producto, pp);
      if (margin == null) continue;
      switch (_filterMarginCompare!) {
        case _MarginCompare.mayorQue:
          if (margin > _filterMarginPercent!) return true;
        case _MarginCompare.menorQue:
          if (margin < _filterMarginPercent!) return true;
      }
    }
    return false;
  }

  void _applyFilter() {
    final q = _searchQuery.toLowerCase().trim();
    _filteredProductos = _productos.where((p) {
      // Filtro texto
      if (q.isNotEmpty) {
        final matchText =
            (p['denominacion'] as String).toLowerCase().contains(q) ||
            (p['sku'] as String).toLowerCase().contains(q);
        if (!matchText) return false;
      }
      // Filtro sin precio de venta
      if (_filterSinPrecioVenta) {
        final pv = p['precio_venta'] as double?;
        if (pv != null && pv != 0 && pv != 1) return false;
      }
      // Filtro sin precio de costo (alguna presentacion sin costo)
      if (_filterSinPrecioCosto) {
        final pres = p['presentaciones'] as List<Map<String, dynamic>>;
        final sinCosto = pres.any(
          (pp) {
            final precio = (pp['precio_promedio'] as num?)?.toDouble() ?? 0.0;
            return precio == 0 || precio == 0.0019;
          },
        );
        if (!sinCosto) return false;
      }
      // Filtro por precio de costo específico
      if (_filterPrecioCosto != null) {
        final pres = p['presentaciones'] as List<Map<String, dynamic>>;
        final tienePrecio = pres.any(
          (pp) {
            final precio = (pp['precio_promedio'] as num?)?.toDouble() ?? 0.0;
            return (precio - _filterPrecioCosto!).abs() < 0.0001;
          },
        );
        if (!tienePrecio) return false;
      }
      if (_filterStock == _StockFilter.conStock && !_productHasStock(p)) {
        return false;
      }
      if (_filterStock == _StockFilter.sinStock && _productHasStock(p)) {
        return false;
      }
      if (!_productMatchesMarginFilter(p)) return false;
      return true;
    }).toList()
      ..sort((a, b) => (a['denominacion'] as String)
          .toLowerCase()
          .compareTo((b['denominacion'] as String).toLowerCase()));
  }

  // ── edición precio de venta ───────────────────────────────────

  Future<void> _editPrecioVenta(Map<String, dynamic> producto) async {
    final cupController = TextEditingController(
      text: producto['precio_venta'] != null
          ? (producto['precio_venta'] as double).toStringAsFixed(2)
          : '',
    );
    final usdController = TextEditingController(
      text: producto['precio_venta_usd'] != null
          ? (producto['precio_venta_usd'] as double).toStringAsFixed(2)
          : '',
    );
    bool updatingFromCup = false;
    bool updatingFromUsd = false;

    // Returns null if cancelled, otherwise {cup, usd}
    final result = await showDialog<Map<String, double?>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          return AlertDialog(
            title: const Text('Editar Precio de Venta'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    producto['denominacion'] as String,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: Colors.grey,
                    ),
                  ),
                  if (_usdRate > 0) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Tasa: ${_usdRate.toStringAsFixed(0)} CUP/USD',
                      style: TextStyle(fontSize: 11, color: Colors.grey[500]),
                    ),
                  ],
                  const SizedBox(height: 14),
                  // Campo CUP
                  TextField(
                    controller: cupController,
                    autofocus: true,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    onChanged: (value) {
                      if (updatingFromUsd) return;
                      updatingFromCup = true;
                      if (_usdRate > 0) {
                        final cup = double.tryParse(value);
                        if (cup != null && cup > 0) {
                          final usdText = (cup / _usdRate).toStringAsFixed(2);
                          if (usdController.text != usdText) {
                            usdController.text = usdText;
                          }
                        } else {
                          usdController.clear();
                        }
                      }
                      setS(() {});
                      updatingFromCup = false;
                    },
                    decoration: const InputDecoration(
                      labelText: 'Precio CUP',
                      prefixText: '₱ ',
                      border: OutlineInputBorder(),
                      hintText: '0.00',
                    ),
                  ),
                  const SizedBox(height: 12),
                  // Campo USD
                  TextField(
                    controller: usdController,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    onChanged: (value) {
                      if (updatingFromCup) return;
                      updatingFromUsd = true;
                      if (_usdRate > 0) {
                        final usd = double.tryParse(value);
                        if (usd != null && usd > 0) {
                          final cupText = (usd * _usdRate).toStringAsFixed(2);
                          if (cupController.text != cupText) {
                            cupController.text = cupText;
                          }
                        } else {
                          cupController.clear();
                        }
                      }
                      setS(() {});
                      updatingFromUsd = false;
                    },
                    decoration: const InputDecoration(
                      labelText: 'Precio USD',
                      prefixText: '\$ ',
                      border: OutlineInputBorder(),
                      hintText: '0.00',
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancelar'),
              ),
              ElevatedButton(
                onPressed: () {
                  final cup = double.tryParse(cupController.text);
                  if (cup == null || cup <= 0) return;
                  final usd = double.tryParse(usdController.text);
                  Navigator.pop(ctx, {
                    'cup': cup,
                    'usd': (usd != null && usd > 0) ? usd : null,
                  });
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.white,
                ),
                child: const Text('Guardar'),
              ),
            ],
          );
        },
      ),
    );

    if (result == null || !mounted) return;

    final newCup = result['cup'];
    final newUsd = result['usd'];
    if (newCup == null || newCup < 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Precio inválido'),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }

    await _guardarPrecioVentaBase(
      productId: producto['id'] as int,
      newCup: newCup,
      newUsd: newUsd,
    );
  }

  Future<void> _guardarPrecioVentaBase({
    required int productId,
    required double newCup,
    double? newUsd,
  }) async {
    final success = await ProductService.updateBasePriceVenta(
      productId: productId,
      newPrice: newCup,
      newPriceUsd: newUsd,
    );

    if (!mounted) return;
    if (success) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Precio de venta actualizado'),
          backgroundColor: AppColors.success,
        ),
      );
      // Recargar solo el producto modificado (último precio = mayor id)
      final precioVentaList = await _supabase
          .from('app_v_precio_venta_base_vigente')
          .select('id, precio_venta_cup, precio_venta_usd')
          .eq('id_producto', productId)
          .order('id', ascending: false)
          .limit(1);

      final latest = precioVentaList.isNotEmpty ? precioVentaList.first : null;
      final precioVenta = (latest?['precio_venta_cup'] as num?)?.toDouble();
      final precioVentaUsd = (latest?['precio_venta_usd'] as num?)?.toDouble();
      final precioVentaId = latest?['id'] as int?;

      if (mounted) {
        String nombreProducto = 'Producto #$productId';
        setState(() {
          final index = _productos.indexWhere((p) => p['id'] == productId);
          if (index != -1) {
            nombreProducto =
                (_productos[index]['denominacion'] ?? nombreProducto)
                    .toString();
            _productos[index]['precio_venta'] = precioVenta;
            _productos[index]['precio_venta_usd'] = precioVentaUsd;
            _productos[index]['precio_venta_id'] = precioVentaId;
            _applyFilter();
          }
        });
        await _revisarListasPrecioProducto(
          productId: productId,
          nombreProducto: nombreProducto,
          nuevoCupGeneral: precioVenta ?? newCup,
          nuevoUsdGeneral: precioVentaUsd ?? newUsd,
        );
      }
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Error al actualizar precio de venta'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  /// Si el producto pertenece a una o más listas de precios, muestra un diálogo
  /// para revisar y actualizar su precio USD en esas listas sin salir de aquí.
  Future<void> _revisarListasPrecioProducto({
    required int productId,
    required String nombreProducto,
    required double nuevoCupGeneral,
    double? nuevoUsdGeneral,
  }) async {
    List<PriceListProductEntry> listas;
    try {
      listas = await PriceListService.porProducto(productId);
    } catch (_) {
      return;
    }
    if (!mounted || listas.isEmpty) return;

    final usdGeneral =
        nuevoUsdGeneral ??
        (_usdRate > 0 ? double.parse((nuevoCupGeneral / _usdRate).toStringAsFixed(2)) : null);
    final controllers = <int, TextEditingController>{
      for (final l in listas)
        l.idLista: TextEditingController(text: l.usd.toStringAsFixed(2)),
    };

    var guardando = false;
    String? errorDialogo;

    final actualizadas = await showDialog<int>(
      context: context,
      builder: (dialogContext) {
        final size = MediaQuery.sizeOf(dialogContext);
        final isCompact = size.width < 480;
        return StatefulBuilder(
          builder: (dialogContext, setS) {
            Future<void> guardarCambios() async {
              final porActualizar = <(PriceListProductEntry, double)>[];
              for (final l in listas) {
                final raw = controllers[l.idLista]!.text.trim().replaceAll(',', '.');
                final valor = double.tryParse(raw);
                if (valor == null || valor <= 0) {
                  setS(() {
                    errorDialogo =
                        'Precio USD inválido en la lista «${l.nombre}».';
                  });
                  return;
                }
                if ((valor - l.usd).abs() > 0.0001) {
                  porActualizar.add((l, valor));
                }
              }
              if (porActualizar.isEmpty) {
                Navigator.pop(dialogContext, 0);
                return;
              }
              setS(() {
                guardando = true;
                errorDialogo = null;
              });
              try {
                for (final (lista, nuevoUsd) in porActualizar) {
                  await PriceListService.guardarItems(
                    lista.idLista,
                    [PriceListItemPatch(idProducto: productId, usd: nuevoUsd)],
                  );
                }
                if (dialogContext.mounted) {
                  Navigator.pop(dialogContext, porActualizar.length);
                }
              } on PriceListException catch (e) {
                if (dialogContext.mounted) {
                  setS(() {
                    guardando = false;
                    errorDialogo = e.mensaje;
                  });
                }
              } catch (e) {
                if (dialogContext.mounted) {
                  setS(() {
                    guardando = false;
                    errorDialogo = 'No se pudieron actualizar las listas: $e';
                  });
                }
              }
            }

            return Dialog(
              insetPadding: EdgeInsets.symmetric(
                horizontal: isCompact ? 16 : 32,
                vertical: 24,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              clipBehavior: Clip.antiAlias,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: 560,
                  maxHeight: size.height * 0.85,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Cabecera
                    Container(
                      padding: EdgeInsets.fromLTRB(
                        isCompact ? 16 : 20,
                        16,
                        12,
                        14,
                      ),
                      decoration: const BoxDecoration(
                        color: Colors.white,
                        border: Border(
                          bottom: BorderSide(color: AppColors.border),
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: AppColors.warning.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Icon(
                              Icons.price_change_outlined,
                              color: AppColors.warning,
                              size: 20,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Producto en listas de precios',
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.textPrimary,
                                  ),
                                ),
                                Text(
                                  '$nombreProducto · General: '
                                  '₱${_formatMoney(nuevoCupGeneral)} CUP'
                                  '${usdGeneral != null ? ' (\$${usdGeneral.toStringAsFixed(2)} USD)' : ''}',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Cerrar',
                            onPressed: guardando
                                ? null
                                : () => Navigator.pop(dialogContext),
                            icon: const Icon(
                              Icons.close,
                              size: 20,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),

                    // Contenido
                    Flexible(
                      child: SingleChildScrollView(
                        padding: EdgeInsets.all(isCompact ? 16 : 20),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: AppColors.warning.withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: AppColors.warning.withValues(alpha: 0.3),
                                ),
                              ),
                              child: Text(
                                'Este producto está en ${listas.length} '
                                '${listas.length == 1 ? 'lista' : 'listas'} de precios. '
                                'Los TPV asignados usan el precio de la lista, no el general.',
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                            ),
                            if (errorDialogo != null) ...[
                              const SizedBox(height: 10),
                              Text(
                                errorDialogo!,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AppColors.error,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                            const SizedBox(height: 12),
                            for (final l in listas) ...[
                              Builder(
                                builder: (_) {
                                  final ctrl = controllers[l.idLista]!;
                                  final valorEditado = double.tryParse(
                                    ctrl.text.trim().replaceAll(',', '.'),
                                  );
                                  final tasaLista = l.tasa ?? _usdRate;
                                  final cupEstimado =
                                      valorEditado != null &&
                                          valorEditado > 0 &&
                                          tasaLista > 0
                                      ? _aplicarRedondeoCup(
                                          valorEditado * tasaLista,
                                          _metodoRedondeo,
                                        )
                                      : null;
                                  final tpvTexto = l.tpvs.isEmpty
                                      ? 'Sin TPV asignado'
                                      : 'TPV: ${l.tpvs.map((t) => t.denominacion).join(', ')}';
                                  return Container(
                                    margin: const EdgeInsets.only(bottom: 10),
                                    padding: const EdgeInsets.all(12),
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: AppColors.border,
                                      ),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                l.nombre,
                                                style: const TextStyle(
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.w700,
                                                  color: AppColors.textPrimary,
                                                ),
                                              ),
                                            ),
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 8,
                                                    vertical: 2,
                                                  ),
                                              decoration: BoxDecoration(
                                                color:
                                                    (l.esActiva
                                                            ? AppColors.success
                                                            : Colors.grey)
                                                        .withValues(
                                                          alpha: 0.12,
                                                        ),
                                                borderRadius:
                                                    BorderRadius.circular(10),
                                              ),
                                              child: Text(
                                                l.esActiva
                                                    ? 'Activa'
                                                    : 'Inactiva',
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w600,
                                                  color: l.esActiva
                                                      ? AppColors.success
                                                      : Colors.grey[700],
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          tpvTexto,
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: AppColors.textSecondary,
                                          ),
                                        ),
                                        const SizedBox(height: 8),
                                        Row(
                                          children: [
                                            Expanded(
                                              child: TextField(
                                                controller: ctrl,
                                                enabled: !guardando,
                                                keyboardType:
                                                    const TextInputType.numberWithOptions(
                                                      decimal: true,
                                                    ),
                                                onChanged: (_) => setS(() {}),
                                                decoration: InputDecoration(
                                                  labelText: 'Precio USD en lista',
                                                  prefixText: '\$ ',
                                                  isDense: true,
                                                  border:
                                                      const OutlineInputBorder(),
                                                  helperText: cupEstimado != null
                                                      ? '≈ ₱${_formatMoney(cupEstimado)} CUP'
                                                      : null,
                                                ),
                                              ),
                                            ),
                                            if (usdGeneral != null) ...[
                                              const SizedBox(width: 8),
                                              TextButton(
                                                onPressed: guardando
                                                    ? null
                                                    : () {
                                                        ctrl.text = usdGeneral
                                                            .toStringAsFixed(2);
                                                        setS(() {});
                                                      },
                                                child: Text(
                                                  'Usar \$${usdGeneral.toStringAsFixed(2)}',
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),

                    // Pie
                    Container(
                      padding: EdgeInsets.fromLTRB(
                        isCompact ? 16 : 20,
                        12,
                        isCompact ? 16 : 20,
                        16,
                      ),
                      decoration: const BoxDecoration(
                        color: Colors.white,
                        border: Border(
                          top: BorderSide(color: AppColors.border),
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          TextButton(
                            onPressed: guardando
                                ? null
                                : () => Navigator.pop(dialogContext),
                            child: const Text('Omitir'),
                          ),
                          const SizedBox(width: 8),
                          ElevatedButton(
                            onPressed: guardando ? null : guardarCambios,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.primary,
                              foregroundColor: Colors.white,
                            ),
                            child: guardando
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Text('Actualizar listas'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );

    for (final c in controllers.values) {
      c.dispose();
    }

    if (actualizadas != null && actualizadas > 0 && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Precio actualizado en $actualizadas '
            '${actualizadas == 1 ? 'lista de precios' : 'listas de precios'}',
          ),
          backgroundColor: AppColors.success,
        ),
      );
    }
  }

  Future<void> _establecerPorcentajeGanancia(
    Map<String, dynamic> producto,
    Map<String, dynamic> pres,
  ) async {
    final rawCosto = pres['precio_promedio'];
    final costoUsd = rawCosto is num
        ? rawCosto.toDouble()
        : double.tryParse(rawCosto?.toString() ?? '') ?? 0.0;
    if (costoUsd <= 0 || _usdRate <= 0) return;

    final actualPct = _marginPercentForPresentation(producto, pres);
    final pctController = TextEditingController(
      text: actualPct != null ? actualPct.toStringAsFixed(1) : '',
    );

    ({double cup, double usd, double pctReal, double gananciaUsd})? calcular(
      String texto,
    ) {
      final pct = double.tryParse(texto.trim().replaceAll(',', '.'));
      if (pct == null || pct < 0) return null;
      final ventaUsdObjetivo = costoUsd * (1 + pct / 100);
      final ventaCup = _aplicarRedondeoCup(
        ventaUsdObjetivo * _usdRate,
        _metodoRedondeo,
      );
      if (ventaCup <= 0) return null;
      final ventaUsdReal = ventaCup / _usdRate;
      final ventaUsdGuardado = double.parse(ventaUsdReal.toStringAsFixed(2));
      final ganancia = ventaUsdReal - costoUsd;
      final pctReal = (ganancia / costoUsd) * 100;
      return (
        cup: ventaCup,
        usd: ventaUsdGuardado,
        pctReal: pctReal,
        gananciaUsd: ganancia,
      );
    }

    final result = await showDialog<Map<String, double>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          final preview = calcular(pctController.text);

          void confirmar() {
            if (preview == null) return;
            Navigator.pop(ctx, {'cup': preview.cup, 'usd': preview.usd});
          }

          return AlertDialog(
            title: const Text('Establecer % de ganancia'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    producto['denominacion'] as String,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Costo: \$${costoUsd.toStringAsFixed(2)} USD · '
                    'Tasa: ${_usdRate.toStringAsFixed(0)} CUP/USD · '
                    'Redondeo: ${_etiquetaRedondeo(_metodoRedondeo)}',
                    style: TextStyle(fontSize: 11, color: Colors.grey[600]),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: pctController,
                    autofocus: true,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => confirmar(),
                    onChanged: (_) => setS(() {}),
                    decoration: const InputDecoration(
                      labelText: '% de ganancia sobre costo',
                      suffixText: '%',
                      border: OutlineInputBorder(),
                      hintText: 'Ej: 20',
                    ),
                  ),
                  if (preview != null) ...[
                    const SizedBox(height: 14),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.06),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: AppColors.primary.withValues(alpha: 0.2),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Nuevo precio de venta',
                            style: TextStyle(
                              fontSize: 11,
                              color: Colors.grey[700],
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Text(
                                '₱${_formatMoney(preview.cup)} CUP',
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Text(
                                '\$${preview.usd.toStringAsFixed(2)} USD',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.blue[700],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Ganancia final tras redondeo: '
                            '\$${preview.gananciaUsd.toStringAsFixed(2)} USD '
                            '(${preview.pctReal.toStringAsFixed(1)}%)',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: Colors.green[700],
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
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancelar'),
              ),
              ElevatedButton(
                onPressed: preview == null ? null : confirmar,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.white,
                ),
                child: const Text('Aplicar'),
              ),
            ],
          );
        },
      ),
    );
    pctController.dispose();

    if (result == null || !mounted) return;
    await _guardarPrecioVentaBase(
      productId: producto['id'] as int,
      newCup: result['cup']!,
      newUsd: result['usd'],
    );
  }

  // ── construcción de sección de costos ───────────────────────

  Widget _buildCostoSection(
    Map<String, dynamic> producto,
    Map<String, dynamic> pres,
    bool tieneCosto,
    double costoUsdVal,
    double? costoCup,
  ) {
    final esElaborado = producto['es_elaborado'] == true ||
        producto['es_servicio'] == true;
    final costoIngredientes =
        producto['costo_ingredientes'] as Map<String, dynamic>?;

    // ── Elaborados / Servicios: costo calculado por ingredientes ──
    if (esElaborado && costoIngredientes != null) {
      final costoCalculado =
          (costoIngredientes['costo_total'] as num?)?.toDouble() ?? 0.0;
      final desglose = List<Map<String, dynamic>>.from(
        (costoIngredientes['desglose'] as List? ?? [])
            .map((e) => Map<String, dynamic>.from(e as Map)),
      );
      final costoCalcCup =
          _usdRate > 0 ? costoCalculado * _usdRate : null;

      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(
                Icons.calculate_outlined,
                size: 12,
                color: Colors.green[600],
              ),
              const SizedBox(width: 4),
              Text(
                'Costo por ingredientes',
                style: TextStyle(
                  fontSize: 11,
                  color: Colors.green[700],
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '\$${costoCalculado.toStringAsFixed(2)} USD',
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                      fontSize: 18,
                      color: Color(0xFF1F2937),
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (costoCalcCup != null)
                    Text(
                      '${_formatMoney(costoCalcCup)} CUP',
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 15,
                        color: Colors.grey[700],
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 6),
          // Desglose inline por ingrediente
          if (desglose.isEmpty)
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.orange.shade50,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: Colors.orange.shade200),
              ),
              child: Row(
                children: [
                  Icon(Icons.warning_amber_rounded,
                      size: 14, color: Colors.orange[700]),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Sin ingredientes definidos',
                      style: TextStyle(
                          fontSize: 11, color: Colors.orange[800]),
                    ),
                  ),
                ],
              ),
            )
          else
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.green.shade50.withOpacity(0.5),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: Colors.green.shade100),
              ),
              child: Column(
                children: [
                  ...desglose.map((ing) {
                    final costoIng =
                        (ing['costo_total'] as num?)?.toDouble() ?? 0.0;
                    final cantidad =
                        (ing['cantidad_requerida'] as num?)?.toDouble() ?? 0.0;
                    final unidad = ing['unidad_receta'] ?? '';
                    final sinCosto = ing['sin_costo'] == true;
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${ing['denominacion'] ?? ''} '
                              '(${_formatCantidad(cantidad)} $unidad)',
                              style: TextStyle(
                                fontSize: 11,
                                color: sinCosto
                                    ? Colors.orange[800]
                                    : Colors.grey[800],
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            sinCosto
                                ? 'Sin costo'
                                : '\$${costoIng.toStringAsFixed(2)}',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: sinCosto
                                  ? Colors.orange[800]
                                  : Colors.grey[900],
                            ),
                          ),
                        ],
                      ),
                    );
                  }),
                  const Divider(height: 10),
                  Row(
                    children: [
                      Text(
                        'Total producción',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: Colors.green[800],
                        ),
                      ),
                      const Spacer(),
                      Text(
                        '\$${costoCalculado.toStringAsFixed(2)} USD',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: Colors.green[800],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      );
    }

    // ── Productos normales ──
    if (!tieneCosto) {
      return Text(
        'Sin costo',
        style: TextStyle(fontSize: 12, color: Colors.red[400]),
      );
    }

    final idProducto = producto['id'] as int?;
    final adicionales = idProducto == null
        ? const <Map<String, dynamic>>[]
        : (_costosAdicionalesByProducto[idProducto] ?? const []);
    final sumaAdicionales = adicionales.fold<double>(
      0,
      (s, c) => s + ((c['monto_promedio_usd'] as num?)?.toDouble() ?? 0),
    );
    // precio_promedio ya incluye adicionales; el puro se estima restando.
    final costoPuro = (costoUsdVal - sumaAdicionales).clamp(0.0, double.infinity);

    return Column(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Text(
              'Costo',
              style: TextStyle(
                fontSize: 11,
                color: Colors.grey[600],
                fontWeight: FontWeight.w500,
              ),
            ),
            const Spacer(),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '\$${costoUsdVal.toStringAsFixed(2)} USD',
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontSize: 18,
                    color: Color(0xFF1F2937),
                    fontWeight: FontWeight.w800,
                  ),
                ),
                if (costoCup != null)
                  Text(
                    '${_formatMoney(costoCup)} CUP',
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 15,
                      color: Colors.grey[700],
                      fontWeight: FontWeight.w700,
                    ),
                  ),
              ],
            ),
          ],
        ),
        if (adicionales.isNotEmpty) ...[
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Colors.teal.shade50,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: Colors.teal.shade100),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Desglose',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: Colors.teal[800],
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Costo puro ≈ \$${costoPuro.toStringAsFixed(2)}',
                  style: TextStyle(fontSize: 11, color: Colors.grey[800]),
                ),
                ...adicionales.map((c) {
                  final tipo = c['app_cont_tipo_costo'];
                  final nombre = tipo is Map
                      ? (tipo['denominacion']?.toString() ?? 'Concepto')
                      : 'Concepto';
                  final avg =
                      (c['monto_promedio_usd'] as num?)?.toDouble() ?? 0;
                  return Text(
                    '+ $nombre: \$${avg.toStringAsFixed(2)}',
                    style: TextStyle(fontSize: 11, color: Colors.grey[800]),
                  );
                }),
              ],
            ),
          ),
        ],
        const SizedBox(height: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton.icon(
              onPressed: () => _editPrecioPromedio(producto, pres),
              icon: const Icon(Icons.edit_outlined, size: 14),
              label: const Text(
                'Editar costo',
                style: TextStyle(fontSize: 11),
              ),
              style: TextButton.styleFrom(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ],
        ),
      ],
    );
  }

  String _formatCantidad(double v) => v == v.roundToDouble()
      ? v.toInt().toString()
      : v.toStringAsFixed(2);

  // ── desglose de costos para productos elaborados ─────────────

  Future<void> _showDesgloseCostosElaborado(
    Map<String, dynamic> producto,
    Map<String, dynamic> presentacion,
  ) async {
    final nomPres = (presentacion['app_nom_presentacion'] as Map?)?['denominacion'] ?? 'Presentación';

    try {
      // Usar datos precargados del RPC (mismo cálculo que detalle del producto)
      final costoIngredientes =
          producto['costo_ingredientes'] as Map<String, dynamic>?;
      final resultado = <String, dynamic>{
        'costo_total':
            (costoIngredientes?['costo_total'] as num?)?.toDouble() ?? 0.0,
        'desglose': List<Map<String, dynamic>>.from(
          (costoIngredientes?['desglose'] as List? ?? [])
              .map((e) => Map<String, dynamic>.from(e as Map)),
        ),
        'error': costoIngredientes == null
            ? 'No se encontró información de ingredientes'
            : null,
      };

      if (!mounted) return;

      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.calculate, color: AppColors.primary),
              const SizedBox(width: 8),
              const Text('Costo Calculado Automáticamente'),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  producto['denominacion'] as String,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey,
                  ),
                ),
                Text(
                  'Presentación: $nomPres',
                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                ),
                const SizedBox(height: 16),
                
                // Costo total
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.green.shade50,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.green.shade200),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Costo Total:',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        '\$${(resultado['costo_total'] as double).toStringAsFixed(2)} USD',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: Colors.green,
                        ),
                      ),
                    ],
                  ),
                ),
                
                const SizedBox(height: 16),
                
                // Desglose de ingredientes
                if (resultado['desglose'] != null && (resultado['desglose'] as List).isNotEmpty) ...[
                  const Text(
                    'Desglose por Ingrediente:',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ...((resultado['desglose'] as List).map((ingrediente) {
                    return Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.grey.shade50,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: Colors.grey.shade200),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Text(
                                  ingrediente['denominacion'] ?? '',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                              Text(
                                '\$${((ingrediente['costo_total'] as num?)?.toDouble() ?? 0.0).toStringAsFixed(2)} USD',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.green,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Text(
                                '${ingrediente['cantidad_requerida']} ${ingrediente['unidad_receta']} × \$${((ingrediente['costo_unitario_promedio'] as num?)?.toDouble() ?? 0.0).toStringAsFixed(4)}',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: Colors.grey.shade600,
                                ),
                              ),
                              const Spacer(),
                              Text(
                                'SKU: ${ingrediente['sku'] ?? 'N/A'}',
                                style: TextStyle(
                                  fontSize: 10,
                                  color: Colors.grey.shade500,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  }).toList()),
                ] else ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.orange.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.orange.shade200),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.warning, color: Colors.orange, size: 16),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'No se encontraron ingredientes definidos para este producto.',
                            style: TextStyle(fontSize: 12, color: Colors.orange),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                
                if (resultado['error'] != null) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.red.shade50,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: Colors.red.shade200),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.error, color: Colors.red, size: 16),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            resultado['error'] as String,
                            style: const TextStyle(fontSize: 11, color: Colors.red),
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
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cerrar'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al mostrar costos: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  // ── edición precio promedio (costo) de presentación ──────────

  Future<void> _editPrecioPromedio(
    Map<String, dynamic> producto,
    Map<String, dynamic> presentacion,
  ) async {
    // Elaborados/servicios: costo calculado, no editable (datos precargados)
    final esElaborado = producto['es_elaborado'] == true ||
        producto['es_servicio'] == true;
    if (esElaborado) {
      await _showDesgloseCostosElaborado(producto, presentacion);
      return;
    }

    final precioActual =
        (presentacion['precio_promedio'] as num?)?.toDouble() ?? 0.0;
    final controller = TextEditingController(
      text: precioActual > 0 ? precioActual.toStringAsFixed(2) : '',
    );
    final nomPres =
        (presentacion['app_nom_presentacion'] as Map?)?['denominacion'] ??
        'Presentación';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Editar Precio de Costo'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              producto['denominacion'] as String,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: Colors.grey,
              ),
            ),
            Text(
              'Presentación: $nomPres',
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: controller,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'Precio Costo (Promedio) USD',
                prefixText: '\$ ',
                border: OutlineInputBorder(),
                hintText: '0.00',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF10B981),
              foregroundColor: Colors.white,
            ),
            child: const Text('Guardar'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    final newPrice = double.tryParse(controller.text);
    if (newPrice == null || newPrice < 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Precio inválido'),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }

    final success = await ProductService.updatePresentationAveragePrice(
      presentationId: presentacion['id'].toString(),
      newPrice: newPrice,
    );

    if (!mounted) return;
    if (success) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Precio de costo actualizado'),
          backgroundColor: AppColors.success,
        ),
      );
      // Actualizar solo la presentación modificada
      final presentationId = presentacion['id'] as int;
      final updatedPres = await _supabase
          .from('app_dat_producto_presentacion')
          .select('id, id_producto, cantidad, es_base, precio_promedio, app_nom_presentacion!inner(id, denominacion)')
          .eq('id', presentationId)
          .single();

      if (mounted) {
        setState(() {
          // Encontrar el producto y actualizar su presentación
          final productId = producto['id'] as int;
          final productIndex = _productos.indexWhere((p) => p['id'] == productId);
          if (productIndex != -1) {
            final presentaciones = _productos[productIndex]['presentaciones'] as List<Map<String, dynamic>>;
            final presIndex = presentaciones.indexWhere((p) => p['id'] == presentationId);
            if (presIndex != -1) {
              presentaciones[presIndex] = updatedPres;
            }
            _applyFilter();
          }
        });
      }
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Error al actualizar precio de costo'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  // ── UI ────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
title: const Text(
          'Gestión de Precios',
          style: TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w600,
            fontSize: 20,
          ),
        ),
        centerTitle: true,
        backgroundColor: AppColors.primary,
        elevation: 0,
        iconTheme: const IconThemeData(color: Colors.white),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh, color: Colors.white),
            onPressed: _loadData,
            tooltip: 'Recargar',
          ),
        ],
      ),
      body: Column(
        children: [
          _buildSearchBar(),
          _buildLegend(),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _filteredProductos.isEmpty
                    ? _buildEmpty()
                    : _buildList(),
          ),
        ],
      ),
      bottomNavigationBar: AdminBottomNavigation(
        currentIndex: 1,
        onTap: (index) {
          switch (index) {
            case 0:
              NavigationGuard.navigateAndRemoveUntil(context, '/dashboard');
              break;
            case 1:
              Navigator.pop(context);
              break;
            case 2:
              NavigationGuard.navigateWithPermission(context, '/inventory');
              break;
            case 3:
              NavigationGuard.navigateWithPermission(context, '/warehouse');
              break;
          }
        },
      ),
    );
  }

  Widget _buildSearchBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: TextField(
        controller: _searchController,
        decoration: InputDecoration(
          hintText: 'Buscar por nombre o SKU...',
          prefixIcon: const Icon(Icons.search),
          suffixIcon: _searchQuery.isNotEmpty
              ? IconButton(
                  icon: const Icon(Icons.clear),
                  onPressed: () {
                    _searchController.clear();
                    setState(() {
                      _searchQuery = '';
                      _applyFilter();
                    });
                  },
                )
              : null,
          filled: true,
          fillColor: Colors.white,
          contentPadding: const EdgeInsets.symmetric(vertical: 0, horizontal: 16),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: Colors.grey.shade300),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: Colors.grey.shade300),
          ),
        ),
        onChanged: (v) => setState(() {
          _searchQuery = v;
          _applyFilter();
        }),
      ),
    );
  }

  bool get _hayFiltrosActivos =>
      _filterSinPrecioVenta ||
      _filterSinPrecioCosto ||
      _filterStock != _StockFilter.todos ||
      _filterPrecioCosto != null ||
      _filterMarginCompare != null ||
      _filterMarginPercent != null;

  Widget _buildLegend() {
    final hayActivos = _hayFiltrosActivos;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Barra de control: contador + botón filtros ──
          Row(
            children: [
              Text(
                '${_filteredProductos.length} producto${_filteredProductos.length == 1 ? '' : 's'}',
                style: TextStyle(fontSize: 12, color: Colors.grey[500]),
              ),
              const Spacer(),
              if (hayActivos)
                TextButton.icon(
                  onPressed: () {
                    _filterPrecioController.clear();
                    _filterMarginController.clear();
                    setState(() {
                      _filterSinPrecioVenta = false;
                      _filterSinPrecioCosto = false;
                      _filterStock = _StockFilter.todos;
                      _filterPrecioCosto = null;
                      _filterMarginCompare = null;
                      _filterMarginPercent = null;
                      _applyFilter();
                    });
                  },
                  icon: const Icon(Icons.filter_alt_off, size: 14),
                  label: const Text('Limpiar', style: TextStyle(fontSize: 12)),
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.red[600],
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
              const SizedBox(width: 4),
              GestureDetector(
                onTap: () => setState(() => _filterExpanded = !_filterExpanded),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: (hayActivos || _filterExpanded)
                        ? AppColors.primary.withOpacity(0.1)
                        : Colors.grey[100],
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: (hayActivos || _filterExpanded)
                          ? AppColors.primary
                          : Colors.grey[300]!,
                      width: (hayActivos || _filterExpanded) ? 1.5 : 1,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.filter_list,
                        size: 14,
                        color: (hayActivos || _filterExpanded)
                            ? AppColors.primary
                            : Colors.grey[600],
                      ),
                      const SizedBox(width: 5),
                      Text(
                        'Filtros',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: (hayActivos || _filterExpanded)
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: (hayActivos || _filterExpanded)
                              ? AppColors.primary
                              : Colors.grey[600],
                        ),
                      ),
                      if (hayActivos) ...[
                        const SizedBox(width: 4),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                          decoration: BoxDecoration(
                            color: AppColors.primary,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            _activeFilterCount().toString(),
                            style: const TextStyle(
                              fontSize: 9,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(width: 4),
                      AnimatedRotation(
                        turns: _filterExpanded ? 0.5 : 0,
                        duration: const Duration(milliseconds: 180),
                        child: Icon(
                          Icons.keyboard_arrow_down,
                          size: 16,
                          color: (hayActivos || _filterExpanded)
                              ? AppColors.primary
                              : Colors.grey[600],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          // ── Panel desplegable ──
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeInOut,
            child: _filterExpanded
                ? Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Chips de filtro rápido
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            _filterChip(
                              label: 'Sin precio venta',
                              icon: Icons.sell_outlined,
                              active: _filterSinPrecioVenta,
                              activeColor: Colors.orange[700]!,
                              onTap: () => setState(() {
                                _filterSinPrecioVenta = !_filterSinPrecioVenta;
                                _applyFilter();
                              }),
                            ),
                            _filterChip(
                              label: 'Sin precio costo',
                              icon: Icons.inventory_2_outlined,
                              active: _filterSinPrecioCosto,
                              activeColor: const Color(0xFF10B981),
                              onTap: () => setState(() {
                                _filterSinPrecioCosto = !_filterSinPrecioCosto;
                                _applyFilter();
                              }),
                            ),
                            _filterChip(
                              label: 'Con stock',
                              icon: Icons.check_circle_outline,
                              active: _filterStock == _StockFilter.conStock,
                              activeColor: const Color(0xFF2563EB),
                              onTap: () => setState(() {
                                _filterStock = _filterStock == _StockFilter.conStock
                                    ? _StockFilter.todos
                                    : _StockFilter.conStock;
                                _applyFilter();
                              }),
                            ),
                            _filterChip(
                              label: 'Sin stock',
                              icon: Icons.remove_circle_outline,
                              active: _filterStock == _StockFilter.sinStock,
                              activeColor: const Color(0xFFDC2626),
                              onTap: () => setState(() {
                                _filterStock = _filterStock == _StockFilter.sinStock
                                    ? _StockFilter.todos
                                    : _StockFilter.sinStock;
                                _applyFilter();
                              }),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        // Filtro por precio de costo específico
                        TextField(
                          controller: _filterPrecioController,
                          decoration: InputDecoration(
                            hintText: 'Filtrar por precio costo (USD)...',
                            prefixIcon: const Icon(Icons.attach_money, size: 18),
                            suffixIcon: _filterPrecioCosto != null
                                ? IconButton(
                                    icon: const Icon(Icons.clear),
                                    onPressed: () {
                                      _filterPrecioController.clear();
                                      setState(() {
                                        _filterPrecioCosto = null;
                                        _applyFilter();
                                      });
                                    },
                                  )
                                : null,
                            filled: true,
                            fillColor: Colors.white,
                            contentPadding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                              borderSide: BorderSide(color: Colors.grey.shade300),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                              borderSide: BorderSide(color: Colors.grey.shade300),
                            ),
                          ),
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          onChanged: (value) => setState(() {
                            _filterPrecioCosto = double.tryParse(value);
                            _applyFilter();
                          }),
                        ),
                        if (_canViewGanancias) ...[
                        const SizedBox(height: 8),
                        // Filtro por % ganancia
                        Row(
                          children: [
                            Expanded(
                              flex: 5,
                              child: DropdownButtonFormField<_MarginCompare>(
                                value: _filterMarginCompare,
                                isExpanded: true,
                                decoration: InputDecoration(
                                  hintText: '% ganancia',
                                  prefixIcon: const Icon(Icons.percent, size: 18),
                                  filled: true,
                                  fillColor: Colors.white,
                                  contentPadding: const EdgeInsets.symmetric(
                                      vertical: 8, horizontal: 12),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(8),
                                    borderSide: BorderSide(color: Colors.grey.shade300),
                                  ),
                                  enabledBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(8),
                                    borderSide: BorderSide(color: Colors.grey.shade300),
                                  ),
                                ),
                                items: const [
                                  DropdownMenuItem(
                                    value: _MarginCompare.mayorQue,
                                    child: Text('Mayor que',
                                        style: TextStyle(fontSize: 13)),
                                  ),
                                  DropdownMenuItem(
                                    value: _MarginCompare.menorQue,
                                    child: Text('Menor que',
                                        style: TextStyle(fontSize: 13)),
                                  ),
                                ],
                                onChanged: (value) => setState(() {
                                  _filterMarginCompare = value;
                                  _applyFilter();
                                }),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              flex: 3,
                              child: TextField(
                                controller: _filterMarginController,
                                decoration: InputDecoration(
                                  hintText: 'Ej: 5',
                                  suffixText: '%',
                                  suffixIcon: _filterMarginPercent != null ||
                                          _filterMarginCompare != null
                                      ? IconButton(
                                          icon: const Icon(Icons.clear, size: 18),
                                          onPressed: () {
                                            _filterMarginController.clear();
                                            setState(() {
                                              _filterMarginCompare = null;
                                              _filterMarginPercent = null;
                                              _applyFilter();
                                            });
                                          },
                                        )
                                      : null,
                                  filled: true,
                                  fillColor: Colors.white,
                                  contentPadding: const EdgeInsets.symmetric(
                                      vertical: 8, horizontal: 12),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(8),
                                    borderSide: BorderSide(color: Colors.grey.shade300),
                                  ),
                                  enabledBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(8),
                                    borderSide: BorderSide(color: Colors.grey.shade300),
                                  ),
                                ),
                                keyboardType: const TextInputType.numberWithOptions(
                                    decimal: true),
                                onChanged: (value) => setState(() {
                                  _filterMarginPercent = double.tryParse(value);
                                  _applyFilter();
                                }),
                              ),
                            ),
                          ],
                        ),
                        ],
                        const SizedBox(height: 4),
                      ],
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }

  int _activeFilterCount() {
    int c = 0;
    if (_filterSinPrecioVenta) c++;
    if (_filterSinPrecioCosto) c++;
    if (_filterStock != _StockFilter.todos) c++;
    if (_filterPrecioCosto != null) c++;
    if (_filterMarginCompare != null || _filterMarginPercent != null) c++;
    return c;
  }

  Widget _filterChip({
    required String label,
    required IconData icon,
    required bool active,
    required Color activeColor,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: active ? activeColor.withOpacity(0.12) : Colors.grey[100],
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: active ? activeColor : Colors.grey[300]!,
            width: active ? 1.5 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 13,
              color: active ? activeColor : Colors.grey[500],
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                color: active ? activeColor : Colors.grey[600],
              ),
            ),
            if (active) ...[
              const SizedBox(width: 4),
              Icon(Icons.close, size: 11, color: activeColor),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildEmpty() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.price_change_outlined, size: 56, color: Colors.grey[300]),
          const SizedBox(height: 12),
          Text(
            _searchQuery.isEmpty
                ? 'No hay productos en esta tienda'
                : 'Sin resultados para "$_searchQuery"',
            style: TextStyle(color: Colors.grey[500]),
          ),
        ],
      ),
    );
  }

  Widget _buildList() {
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      itemCount: _filteredProductos.length,
      itemBuilder: (_, i) => _buildProductCard(_filteredProductos[i]),
    );
  }

  Widget _buildProductCard(Map<String, dynamic> producto) {
    final presentaciones =
        (producto['presentaciones'] as List<Map<String, dynamic>>);
    final precioVenta = producto['precio_venta'] as double?;
    final precioVentaUsd = producto['precio_venta_usd'] as double?;
    final hasBoth = (precioVenta != null && precioVenta > 1) &&
        (precioVentaUsd != null && precioVentaUsd > 0);
    bool mismatch = false;
    if (hasBoth && _usdRate > 0) {
      final cup = (producto['precio_venta'] as double);
      final usd = (producto['precio_venta_usd'] as double);
      mismatch = ((cup - usd * _usdRate).abs() / (usd * _usdRate)) > 0.02;
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Header producto ──
            Row(
              children: [
                // Thumbnail
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: producto['imagen'] != null
                      ? Image.network(
                          producto['imagen'] as String,
                          width: 44,
                          height: 44,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => _productPlaceholder(),
                        )
                      : _productPlaceholder(),
                ),
                const SizedBox(width: 12),
                // Nombre y SKU
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        producto['denominacion'] as String,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF1F2937),
                        ),
                      ),
                      if ((producto['sku'] as String).isNotEmpty)
                        Text(
                          'SKU: ${producto['sku']}',
                          style: TextStyle(
                            fontSize: 11,
                            color: Colors.grey[500],
                          ),
                        ),
                      if ((producto['proveedor'] as String?)?.isNotEmpty ?? false) ...[
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Icon(
                              Icons.local_shipping_outlined,
                              size: 11,
                              color: Colors.grey[500],
                            ),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                producto['proveedor'] as String,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: Colors.grey[600],
                                  fontStyle: FontStyle.italic,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),

            const SizedBox(height: 12),
            const Divider(height: 1),
            const SizedBox(height: 10),

            // ── Precio de Venta ──
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(Icons.sell_outlined, size: 16, color: AppColors.primary),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Text(
                            'Precio de Venta',
                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                          ),
                          if (mismatch) ...[
                            const SizedBox(width: 6),
                            Tooltip(
                              message:
                                  'CUP y USD no coinciden con la tasa\n'
                                  '(Tasa: ${_usdRate.toStringAsFixed(0)} CUP/USD)',
                              child: const Icon(
                                Icons.warning_amber_rounded,
                                size: 14,
                                color: Colors.orange,
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        precioVenta != null && precioVenta > 1
                            ? '₱${precioVenta.toStringAsFixed(2)} CUP'
                            : 'Sin precio CUP',
                        style: TextStyle(
                          fontSize: 16,
                          color: precioVenta != null && precioVenta > 1
                              ? const Color(0xFF1F2937)
                              : Colors.red[600],
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (precioVentaUsd != null && precioVentaUsd > 0) ...[
                        const SizedBox(height: 1),
                        Text(
                          '\$${precioVentaUsd.toStringAsFixed(2)} USD',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: mismatch
                                ? Colors.orange[700]
                                : const Color(0xFF4A90E2),
                          ),
                        ),
                      ],
                      if (mismatch) ...[
                        const SizedBox(height: 3),
                        Text(
                          'Esperado: ₱${(precioVentaUsd! * _usdRate).toStringAsFixed(2)} CUP',
                          style: TextStyle(fontSize: 13, color: Colors.orange[700]),
                        ),
                      ],
                    ],
                  ),
                ),
                InkWell(
                  onTap: () => _editPrecioVenta(producto),
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      Icons.edit,
                      size: 16,
                      color: AppColors.primary,
                    ),
                  ),
                ),
              ],
            ),

            // ── Presentaciones / precio costo ──
            if (presentaciones.isNotEmpty) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Icon(
                    Icons.inventory_2_outlined,
                    size: 16,
                    color: const Color(0xFF10B981),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'Precio Costo por presentación:',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: Colors.grey[700],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              ...presentaciones.map(
                (pres) => _buildPresentacionRow(producto, pres),
              ),
            ] else ...[
              const SizedBox(height: 8),
              Text(
                'Sin presentaciones configuradas',
                style: TextStyle(fontSize: 11, color: Colors.grey[400]),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildPresentacionRow(
    Map<String, dynamic> producto,
    Map<String, dynamic> pres,
  ) {
    final nomPres =
        (pres['app_nom_presentacion'] as Map?)?['denominacion'] ?? 'Base';
    final cantidad = (pres['cantidad'] as num?)?.toDouble() ?? 1.0;
    final rawCosto = pres['precio_promedio'];
    final costoUsdVal = rawCosto is num
        ? rawCosto.toDouble()
        : double.tryParse(rawCosto?.toString() ?? '') ?? 0.0;
    final esBase = pres['es_base'] as bool? ?? false;

    final tieneCosto = costoUsdVal > 0;

    // Precio de venta en USD (directo o convertido desde CUP)
    final ventaCup = (producto['precio_venta'] as double?) ?? 0.0;
    final ventaUsd = (producto['precio_venta_usd'] as double?) ??
        (_usdRate > 0 && ventaCup > 1 ? ventaCup / _usdRate : null);

    // Ganancia
    final porcGanancia = _marginPercentForPresentation(producto, pres);
    final gananciaUsd = porcGanancia != null && ventaUsd != null
        ? ventaUsd - costoUsdVal
        : null;
    final esPositiva = gananciaUsd != null && gananciaUsd >= 0;

    final costoCup = (tieneCosto && _usdRate > 0) ? costoUsdVal * _usdRate : null;
    final stockTotal = (pres['stock_total'] as num?)?.toDouble() ?? 0.0;

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
      decoration: BoxDecoration(
        color: Colors.grey[50],
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Fila 1: nombre presentación + badge BASE + botón editar
          Row(
            children: [
              if (esBase)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  margin: const EdgeInsets.only(right: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xFF10B981).withOpacity(0.12),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: const Text(
                    'BASE',
                    style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF10B981),
                    ),
                  ),
                ),
              Expanded(
                child: Text(
                  '$nomPres (x${cantidad % 1 == 0 ? cantidad.toInt() : cantidad})',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: Color(0xFF374151),
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              InkWell(
                onTap: () => _editPrecioPromedio(producto, pres),
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(
                    (producto['es_elaborado'] == true ||
                            producto['es_servicio'] == true)
                        ? Icons.visibility_outlined
                        : Icons.edit,
                    size: 14,
                    color: const Color(0xFF10B981),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // Fila 2: Costo (label + USD + CUP)
          _buildCostoSection(producto, pres, tieneCosto, costoUsdVal, costoCup),
          // Fila 3: Stock (izq) + Ganancia (der)
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // Stock por presentación a la izquierda
              _buildStockBadge(stockTotal),
              const Spacer(),
              // Ganancia alineada a la derecha + botón Establecer %
              if (_canViewGanancias && tieneCosto && _usdRate > 0)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: InkWell(
                    onTap: () => _establecerPorcentajeGanancia(producto, pres),
                    borderRadius: BorderRadius.circular(6),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: AppColors.primary.withValues(alpha: 0.25),
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.percent,
                            size: 13,
                            color: AppColors.primary,
                          ),
                          SizedBox(width: 4),
                          Text(
                            'Establecer %',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: AppColors.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              if (_canViewGanancias && gananciaUsd != null)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: (esPositiva ? Colors.green : Colors.red).withOpacity(0.1),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        esPositiva ? Icons.trending_up : Icons.trending_down,
                        size: 14,
                        color: esPositiva ? Colors.green[700] : Colors.red[700],
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '\$${gananciaUsd.toStringAsFixed(2)}',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: esPositiva ? Colors.green[700] : Colors.red[700],
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '(${porcGanancia!.toStringAsFixed(1)}%)',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: esPositiva ? Colors.green[700] : Colors.red[700],
                        ),
                      ),
                    ],
                  ),
                )
              else if (tieneCosto && ventaUsd == null)
                Text(
                  'Sin precio venta',
                  style: TextStyle(fontSize: 11, color: Colors.orange[600]),
                ),
            ],
          ),
        ],
      ),
    );
  }

  String _formatMoney(double v) {
    final s = v.toStringAsFixed(0);
    final buf = StringBuffer();
    for (int i = 0; i < s.length; i++) {
      final remaining = s.length - i;
      buf.write(s[i]);
      if (remaining > 1 && remaining % 3 == 1) buf.write(',');
    }
    return buf.toString();
  }

  Widget _buildStockBadge(double stock) {
    final hasStock = stock > 0;
    final color = hasStock ? const Color(0xFF4A90E2) : Colors.grey;
    final qtyText = stock % 1 == 0
        ? stock.toInt().toString()
        : stock.toStringAsFixed(2);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.inventory_outlined, size: 14, color: color),
          const SizedBox(width: 4),
          Text(
            'Stock: $qtyText',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _productPlaceholder() {
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: Colors.grey[100],
        borderRadius: BorderRadius.circular(8),
      ),
      child: Icon(Icons.inventory_2_outlined, size: 22, color: Colors.grey[400]),
    );
  }
}
