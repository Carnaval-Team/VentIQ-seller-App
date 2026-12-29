import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';
import 'package:excel/excel.dart' as excel;
import 'settings_screen.dart';
import '../config/app_colors.dart';
import '../widgets/egresos_turno_dialog.dart';
import '../widgets/admin_drawer.dart';
import '../widgets/admin_bottom_navigation.dart';
import '../widgets/admin_ai_assistant_sheet.dart';
import '../widgets/paqueteria_tab.dart';
import '../models/reporte_ordenes.dart';
import 'estudio_inversion_producto_dialog.dart';
import '../models/resumen_tpv_usuario.dart';
import '../models/sales.dart';
import '../models/sales_analyst_models.dart';
import '../services/sales_service.dart';
import '../services/drawer_menu_service.dart';
import '../services/moneda_consolidacion_service.dart';
import '../services/sales_analyst_controller.dart';
import '../services/subscription_service.dart';
import '../services/user_preferences_service.dart';
import '../services/permissions_service.dart';
import '../utils/order_line_items.dart';
import '../widgets/sales_totals_summary.dart';

// Importación condicional para descargas en web
import '../services/web_download_stub.dart'
    if (dart.library.html) '../services/web_download_web.dart'
    as web_download;

class SalesScreen extends StatefulWidget {
  const SalesScreen({super.key});

  @override
  State<SalesScreen> createState() => _SalesScreenState();
}

class _SalesScreenState extends State<SalesScreen>
    with TickerProviderStateMixin {
  TabController? _tabController;
  bool _canViewRealTime = true;
  bool _canViewGanancias = false;
  bool _tabsReady = false;
  List<Sale> _sales = [];
  List<SalesVendorReport> _vendorReports = [];

  /// Una tarjeta por persona. El analista sigue leyendo [_vendorReports].
  List<ResumenTpvUsuario> _resumenesTpv = [];
  List<ProductSalesReport> _productSalesReports = [];

  /// Filas producto × moneda (Tiempo real). Independientes; no se suman entre sí.
  List<ProductSalesReportPorMoneda> _productSalesByMoneda = [];
  List<TotalesPorMonedaProducto> _totalesPorMoneda = [];

  /// Columnas ocultas en el reporte «Ventas por Producto» (Tiempo real).
  /// «Producto» nunca entra aquí: el nombre siempre es obligatorio.
  final Set<String> _hiddenProductReportColumns = <String>{};

  /// Columnas ocultas en «Análisis de Productos». «Producto» es obligatoria.
  final Set<String> _hiddenAnalysisColumns = <String>{};
  bool _isLoading = true;
  bool _isLoadingProducts = true;
  bool _isLoadingVendors = true;
  DateTime _startDate = DateTime.now();
  DateTime _endDate = DateTime.now();
  DateTime? _pdfStartDate;
  DateTime? _pdfEndDate;
  bool _isGeneratingPdf = false;
  bool _isExportingProductHistory = false;
  String _selectedTPV = 'Todos';
  // Tab TPVs: reporte por turno (fn_reporte_ventas_por_turno).

  /// Criterio de fecha para ventas de productos (tab Tiempo Real):
  /// 'creacion' = o.created_at | 'completado' = eo.created_at del estado 2 |
  /// 'turnos_abiertos' = mismo criterio que tab TPVs (turnos abiertos en rango)
  String _productDateFilterMode = 'turnos_abiertos';
  bool _useCurrentProductPrices = false;
  bool _missingExchangeRate = false;
  // `null` = última carga correcta. Un error deja el reporte en «no
  // disponible»: nunca se presenta una lista vacía como si fueran cero ventas.
  String? _productSalesError;
  bool _filtersExpanded = false;
  double _totalSales = 0.0;
  int _totalProductsSold = 0;
  bool _isLoadingMetrics = false;
  List<ProductAnalysis> _productAnalysis = [];
  bool _isLoadingAnalysis = false;
  bool _analisisFiltrosExpandidos = false;
  late final SalesAnalystController _analystController;
  final SubscriptionService _subscriptionService = SubscriptionService();
  final TextEditingController _analystQuestionController =
      TextEditingController();
  final ScrollController _analystScrollController = ScrollController();
  final FocusNode _analystFocusNode = FocusNode();
  final List<String> _analystSuggestions = [
    'Muéstrame las ventas por proveedor.',
    'Top 5 productos más vendidos del período.',
    '¿Cómo evolucionaron las ventas en el rango?',
  ];
  int _analystMessageCount = 0;
  bool _hasAdvancedPlan = false;
  bool _isLoadingAdvancedPlan = true;

  // Generación de PDF
  Future<void> _pickPdfDateRange(BuildContext context) async {
    final startBase = _pdfStartDate ?? _startDate;
    final endBase = _pdfEndDate ?? _endDate;
    final initialRange = DateTimeRange(
      start: startBase.isBefore(endBase) ? startBase : endBase,
      end: endBase.isAfter(startBase) ? endBase : startBase,
    );

    final DateTimeRange? range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2023),
      lastDate: DateTime.now().add(const Duration(days: 365)),
      initialDateRange: initialRange,
      helpText: 'Selecciona rango de fechas',
      saveText: 'Aplicar',
    );
    if (range == null) return;

    setState(() {
      _pdfStartDate = DateTime(
        range.start.year,
        range.start.month,
        range.start.day,
        0,
        0,
        0,
      );
      _pdfEndDate = DateTime(
        range.end.year,
        range.end.month,
        range.end.day,
        23,
        59,
        59,
      );
    });
  }

  double _calculateOrderCost(
    List<dynamic> items, {
    Map<int, double>? costById,
    Map<String, double>? costByName,
  }) {
    double totalCost = 0.0;
    for (final item in items) {
      final qty = _toDoubleSafe(item['cantidad']);
      final unitCost = _getItemUnitCost(
        item,
        costById: costById,
        costByName: costByName,
      );
      totalCost += qty * unitCost;
    }
    return totalCost;
  }

  double _getItemUnitCost(
    Map<String, dynamic> item, {
    Map<int, double>? costById,
    Map<String, double>? costByName,
  }) {
    final costo =
        item['precio_costo'] ??
        item['costo_unitario'] ??
        item['costo'] ??
        item['precio_costo_unitario'] ??
        0.0;
    final directCost = _toDoubleSafe(costo);
    if (directCost > 0) return directCost;

    final productId = _toIntSafe(
      item['id_producto'] ?? item['producto_id'] ?? item['id'],
    );
    if (productId != null) {
      final mappedCost = costById?[productId];
      if (mappedCost != null && mappedCost > 0) return mappedCost;
    }

    final rawName =
        item['producto_nombre'] ?? item['nombre'] ?? item['producto'] ?? '';
    final normalizedName = _normalizeProductName(rawName.toString());
    if (normalizedName.isNotEmpty) {
      final mappedCost = costByName?[normalizedName];
      if (mappedCost != null && mappedCost > 0) return mappedCost;
    }

    return directCost;
  }

  String _normalizeProductName(String name) {
    return name.trim().toLowerCase();
  }

  /// Costo unitario en CUP para un renglón del reporte de productos.
  ///
  /// Preferimos `precioCostoCup`. Si viene 0 pero hay costo USD (p. ej. receta
  /// de elaborado) y tasa (`valorUsd`), convertimos. Si tampoco hay tasa,
  /// devolvemos 0: la UI debe mostrar "sin tasa", no fingir costo cero.
  double _resolveReportCostCup(ProductSalesReport report) {
    if (report.precioCostoCup > 0) return report.precioCostoCup;
    if (report.precioCosto > 0 && report.valorUsd > 0) {
      return report.precioCosto * report.valorUsd;
    }
    return 0;
  }

  bool _reportHasUsdCostWithoutCupRate(ProductSalesReport report) {
    return _resolveReportCostCup(report) <= 0 && report.precioCosto > 0;
  }

  String _getAddonName(Map<String, dynamic> ad, String parentName) {
    final raw =
        (ad['nombre_ingrediente'] ??
                ad['nombre'] ??
                ad['descripcion'] ??
                ad['item'] ??
                '')
            .toString()
            .trim();
    if (raw.isEmpty) return 'Aditamento';
    if (raw.toLowerCase() == parentName.toLowerCase()) return 'Aditamento';
    return raw;
  }

  /// Botón de opciones de exportación junto a la tarjeta de filtros
  /// (solo tab Tiempo Real).
  Widget _buildRealtimeExportButton() {
    final isLoading = _isGeneratingPdf || _isExportingProductHistory;
    return Material(
      color: AppColors.primary,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: isLoading ? null : _showRealtimeExportMenu,
        child: Container(
          width: 52,
          height: 68,
          alignment: Alignment.center,
          child: isLoading
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.download_outlined, color: Colors.white),
        ),
      ),
    );
  }

  Future<void> _generateInvoicesPdf({
    required DateTime start,
    required DateTime end,
  }) async {
    setState(() => _isGeneratingPdf = true);

    try {
      final storeId = await UserPreferencesService().getIdTienda();
      Map<String, dynamic>? storeData;
      if (storeId != null) {
        storeData = await Supabase.instance.client
            .from('app_dat_tienda')
            .select('denominacion, direccion, ubicacion, phone, imagen_url')
            .eq('id', storeId)
            .maybeSingle();
      }

      final storeName = storeData?['denominacion'] as String? ?? 'Inventtia';
      final storeAddress = storeData?['direccion'] as String? ?? '';
      final storeLocation = storeData?['ubicacion'] as String? ?? '';
      final storePhone = storeData?['phone'] as String? ?? '';
      final storeLogoUrl = storeData?['imagen_url'] as String?;
      final logoBytes = await _downloadImageBytes(storeLogoUrl);

      final orders = await _fetchOrdersForPdf(start: start, end: end);
      final productReports = await SalesService.getProductSalesReport(
        fechaDesde: start,
        fechaHasta: end,
      );
      final productAnalysis = await SalesService.getProductAnalysis(
        fechaDesde: start,
        fechaHasta: end,
      );

      final Map<int, double> costById = {};
      final Map<String, double> costByName = {};

      void addCostEntry({
        required int? productId,
        required String? productName,
        required double costCup,
      }) {
        if (costCup <= 0) return;
        if (productId != null && productId > 0) {
          costById[productId] = costCup;
        }
        final normalizedName = _normalizeProductName(
          productName?.toString() ?? '',
        );
        if (normalizedName.isNotEmpty) {
          costByName[normalizedName] = costCup;
        }
      }

      double resolveReportCost(ProductSalesReport report) {
        if (report.precioCostoCup > 0) return report.precioCostoCup;
        if (report.precioCosto > 0 && report.valorUsd > 0) {
          return report.precioCosto * report.valorUsd;
        }
        return report.precioCosto;
      }

      double resolveAnalysisCost(ProductAnalysis analysis) {
        if (analysis.precioCostoCup > 0) return analysis.precioCostoCup;
        if (analysis.precioCosto > 0 && analysis.valorUsd > 0) {
          return analysis.precioCosto * analysis.valorUsd;
        }
        return analysis.precioCosto;
      }

      for (final analysis in productAnalysis) {
        addCostEntry(
          productId: analysis.idProducto,
          productName: analysis.nombreProducto,
          costCup: resolveAnalysisCost(analysis),
        );
      }

      for (final report in productReports) {
        addCostEntry(
          productId: report.idProducto,
          productName: report.nombreProducto,
          costCup: resolveReportCost(report),
        );
      }

      double ventaTotal = 0.0;
      double descuentoTotal = 0.0;
      double pagoTotal = 0.0;

      for (final order in orders) {
        final summary = _calculateDiscountSummary(order);
        ventaTotal += summary['cobrado'] ?? 0.0;
        descuentoTotal += summary['descuento'] ?? 0.0;

        final pagos = (order.detalles['pagos'] as List?) ?? [];
        for (final pago in pagos) {
          pagoTotal += _toDoubleSafe(pago['total']);
        }
      }

      // Totales SQL: ya traen costo por presentación × cantidad y venta real.
      final costoTotal = productReports.fold<double>(
        0.0,
        (sum, p) => sum + p.costoReportado,
      );
      final ventaTotalCup = productReports.fold<double>(
        0.0,
        (sum, p) => sum + p.ingresosReportados,
      );
      final gananciaTotal = productReports.fold<double>(
        0.0,
        (sum, p) => sum + p.gananciaReportada,
      );
      final gananciasReales = (ventaTotal - descuentoTotal) - costoTotal;

      final pdf = pw.Document();
      final dateLabel =
          '${_formatDateForPdf(start)} - ${_formatDateForPdf(end)}';

      pdf.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          build: (context) => [
            _buildPdfHeader(
              logoBytes: logoBytes,
              storeName: storeName,
              storeAddress: storeAddress,
              storeLocation: storeLocation,
              storePhone: storePhone,
              dateLabel: dateLabel,
            ),
            pw.SizedBox(height: 16),
            pw.Text(
              'Facturas',
              style: pw.TextStyle(
                fontSize: 16,
                fontWeight: pw.FontWeight.bold,
                color: PdfColor.fromHex('#0F172A'),
              ),
            ),
            pw.SizedBox(height: 8),
            ...orders.map(
              (order) => pw.Container(
                margin: const pw.EdgeInsets.only(bottom: 12),
                padding: const pw.EdgeInsets.all(12),
                decoration: pw.BoxDecoration(
                  color: PdfColor.fromHex('#F8FAFC'),
                  borderRadius: pw.BorderRadius.circular(10),
                  border: pw.Border.all(color: PdfColors.grey300, width: 0.8),
                ),
                child: _buildOrderPdfSection(
                  order,
                  costById: costById,
                  costByName: costByName,
                ),
              ),
            ),
            pw.SizedBox(height: 12),
            if (_canViewGanancias) ...[
              pw.Text(
                'Costos y Ganancias (por producto)',
                style: pw.TextStyle(
                  fontSize: 14,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColor.fromHex('#0F172A'),
                ),
              ),
              pw.SizedBox(height: 6),
              _buildProductCostsTable(productReports),
              pw.SizedBox(height: 16),
            ],
            _buildPdfSummaryTotals(
              ventaTotal: ventaTotal,
              descuentoTotal: descuentoTotal,
              costoTotal: costoTotal,
              gananciaTotal: gananciaTotal,
              gananciasReales: gananciasReales,
              pagoTotal: pagoTotal,
            ),
          ],
        ),
      );

      final pdfBytes = await pdf.save();
      final fileName =
          'reporte_facturas_${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}.pdf';

      if (kIsWeb) {
        await Printing.sharePdf(bytes: pdfBytes, filename: fileName);
      } else {
        final output = await getTemporaryDirectory();
        final file = File('${output.path}/$fileName');
        await file.writeAsBytes(pdfBytes);

        await Share.shareXFiles([
          XFile(file.path, mimeType: 'application/pdf'),
        ], text: 'Reporte de facturas $dateLabel');
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al generar PDF: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isGeneratingPdf = false);
      }
    }
  }

  /// Último día que se pide a `listar_ordenes` para un turno.
  ///
  /// Con rango de ids fiable se pide hasta hoy: una venta offline se sube
  /// después del cierre y el servidor le pone la fecha de la subida, así que
  /// acotar por la fecha de cierre la dejaba fuera de las listas.
  DateTime _fechaHastaOrdenesTurno(
    SalesVendorReport vendor,
    RangoOperacionesTurno? rango,
  ) {
    if (rango != null && rango.utilizable(turnoAbierto: vendor.turnoAbierto)) {
      final hoy = DateTime.now();
      return hoy.isAfter(vendor.periodoFin) ? hoy : vendor.periodoFin;
    }
    return vendor.periodoFin;
  }

  Future<RangoOperacionesTurno?> _rangoOperacionesTurno(
    SalesVendorReport vendor,
  ) async {
    final idTurno = vendor.idTurno;
    if (idTurno == null) return null;
    return SalesService.getRangoOperacionesTurno(idTurno);
  }

  List<VendorOrder> _filterOrdersForVendorTurno(
    List<VendorOrder> orders,
    SalesVendorReport vendor, {
    RangoOperacionesTurno? rango,
  }) {
    if (!vendor.esPorTurno) return orders;
    final start = vendor.periodoInicio;
    final end = vendor.periodoFin;
    return orders.where((order) {
      if (!ordenPerteneceATurno(
        idOperacion: order.idOperacion,
        fechaOperacion: order.fechaOperacion,
        inicio: start,
        fin: end,
        turnoAbierto: vendor.turnoAbierto,
        rango: rango,
      )) {
        return false;
      }
      if (vendor.idTpv != null && vendor.idTpv! > 0) {
        return order.idTpv == vendor.idTpv;
      }
      return true;
    }).toList();
  }

  /// Whether an order counts in the shift's money totals.
  ///
  /// Must mirror `fn_reporte_ventas_por_turno`, which sums only the latest
  /// `app_dat_estado_operacion` estado = 2 (Completada). Orders Facturada /
  /// Por Despachar / Despachada / En Preparación (10-13) keep their real
  /// label via `_estadoNombreOrden` but do not enter these totals, matching
  /// the shift header.
  bool _isVendorOrderCompleted(VendorOrder order) {
    if (order.estado == 2) return true;
    final estado = _estadoNombreOrden(order).toLowerCase();
    return estado.contains('completad');
  }

  /// Nombre de estado mostrable de una orden.
  ///
  /// `listar_ordenes` devuelve `estado_nombre` desde
  /// `app_dat_estado_operacion` (MAX(id)) unido a `app_nom_estado_operacion`;
  /// una orden sin fila de estado llega como 'Desconocido'/vacío aunque
  /// `estado` traiga el código. En ese caso se deriva del código antes de
  /// rendirse.
  String _estadoNombreOrden(VendorOrder order) {
    final nombre = order.estadoNombre.trim();
    if (nombre.isNotEmpty &&
        nombre.toLowerCase() != 'desconocido' &&
        nombre.toLowerCase() != 'unknown') {
      return nombre;
    }
    switch (order.estado) {
      case 1:
        return 'Pendiente';
      case 2:
        return 'Completada';
      case 3:
        return 'Cancelada';
      case 4:
        return 'En Proceso';
      case 5:
        return 'Anulada';
      case 10:
        return 'Facturada';
      case 11:
        return 'Por Despachar';
      case 12:
        return 'Despachada';
      case 13:
        return 'En Preparación';
      default:
        return 'Desconocido';
    }
  }

  /// Totales de pago de las órdenes de un vendedor.
  ///
  /// El `total` de cada pago es dinero **nativo**: viene en la divisa del pago.
  /// Sumarlo entre divisas produce un número que no significa nada (2 USD + 500
  /// CUP no son 502 de nada), así que además del trío consolidado que ya usaban
  /// los bottom-sheets se acumula un desglose por divisa con un `Map<String,
  /// double>`. Con una sola divisa el trío es idéntico al de siempre y el
  /// desglose tiene una única fila, así que la salida no cambia.
  ///
  /// El consolidable por divisa es `monto_cup_equivalente`, que `listar_ordenes`
  /// ya devuelve. Si un pago no lo trae (fila histórica o parche sin aplicar) se
  /// usa el importe nativo: el pago es CUP —única divisa que existía cuando la
  /// columna podía ser nula— y así la divisa no desaparece del consolidado. El
  /// equivalente solo se atribuye a la divisa que lo trae, nunca se reparte.
  ({
    double efectivoOferta,
    double efectivoRegular,
    double transferencias,
    Map<String, double> efectivoPorMoneda,
    Map<String, double> transferenciasPorMoneda,
    Map<String, double> totalPorMoneda,
  })
  _calculateVendorPaymentTotals(List<VendorOrder> orders) {
    double totalEfectivoOferta = 0.0;
    double totalEfectivoRegular = 0.0;
    double totalTransferencias = 0.0;

    final Map<String, double> efectivoPorMoneda = <String, double>{};
    final Map<String, double> transferenciasPorMoneda = <String, double>{};
    final Map<String, double> totalPorMoneda = <String, double>{};

    void acumular(Map<String, double> mapa, String moneda, double monto) {
      mapa[moneda] = (mapa[moneda] ?? 0.0) + monto;
    }

    for (final order in orders) {
      if (order.detalles['pagos'] == null) continue;
      final pagos = order.detalles['pagos'] as List;
      for (final pago in pagos) {
        final metodoPago = pago['medio_pago']?.toString().toLowerCase() ?? '';
        final total = (pago['total'] ?? 0.0).toDouble();
        final esEfectivo = pago['es_efectivo'] ?? false;
        final tipoPago = pago['tipo_pago'] ?? 1;

        // Normalizada en un solo lugar: `usd` y `USD` son la misma fila.
        final moneda = _monedaDePago(pago['moneda']);
        final equivalente = _toDoubleSafe(pago['monto_cup_equivalente']);
        final totalBase = equivalente > 0 ? equivalente : total;

        if (esEfectivo && metodoPago.contains('efectivo')) {
          if (tipoPago == 1) {
            totalEfectivoOferta += total;
          } else if (tipoPago == 2) {
            totalEfectivoRegular += total;
          }
          acumular(efectivoPorMoneda, moneda, total);
          acumular(totalPorMoneda, moneda, totalBase);
        } else if (_pagoEsNoEfectivo(pago)) {
          totalTransferencias += total;
          acumular(transferenciasPorMoneda, moneda, total);
          acumular(totalPorMoneda, moneda, totalBase);
        }
        // Un pago efectivo cuyo medio no se llama «efectivo» no alimenta
        // ninguna de las dos líneas del resumen: se ignora, igual que antes.
      }
    }

    return (
      efectivoOferta: totalEfectivoOferta,
      efectivoRegular: totalEfectivoRegular,
      transferencias: totalTransferencias,
      efectivoPorMoneda: efectivoPorMoneda,
      transferenciasPorMoneda: transferenciasPorMoneda,
      totalPorMoneda: totalPorMoneda,
    );
  }

  /// ¿El pago cuenta en la línea «Transferencia» del turno?
  ///
  /// Mismo criterio del servidor: `fn_reporte_ventas_por_turno` suma
  /// `id_medio_pago <> 1` y el desglose por divisa `NOT es_efectivo` — todo
  /// medio que no es efectivo entra, aunque no se llame «Transferencia»
  /// (Zelle, Transfermóvil, QR, tarjeta…). Filtrar por nombre dejaba el
  /// resumen con monto y el detalle vacío. Si la fila no trae flags se
  /// conserva el filtro por nombre.
  bool _pagoEsNoEfectivo(dynamic pago) {
    if (pago is! Map) return false;
    final esEfectivo = pago['es_efectivo'];
    if (esEfectivo is bool) return !esEfectivo;
    final esDigital = pago['es_digital'];
    if (esDigital is bool) return esDigital;
    final metodoPago = pago['medio_pago']?.toString().toLowerCase() ?? '';
    return metodoPago.contains('transferencia');
  }

  /// ¿La divisa `moneda` es la base contable de la pantalla?
  bool _esMonedaBase(String moneda) =>
      moneda.trim().toUpperCase() == _monedaBase;

  /// Normaliza el código de divisa de un pago. Una clave ausente o vacía
  /// significa **moneda base**: los pagos anteriores al multimoneda no la traen
  /// y su dinero siempre fue CUP. Concentra la normalización en un solo lugar
  /// para que las tres vistas que leen pagos no puedan divergir entre sí.
  String _monedaDePago(dynamic valor) {
    final codigo = (valor?.toString() ?? '').trim().toUpperCase();
    return codigo.isEmpty ? _monedaBase : codigo;
  }

  /// Importe de un pago en el «Desglose».
  ///
  /// Con [mostrarDivisa] en `false` la salida es **exactamente** la de antes
  /// (`$123.45`): es el caso de una orden con una sola divisa y, por tanto, la
  /// prueba de que no se rompió nada. Con `true` —la orden mezcla divisas— el
  /// importe nativo va siempre con su código y, si no es la base, se añade el
  /// equivalente consolidable entre paréntesis. Nada ramifica por un código
  /// concreto: solo se compara «¿es la base?» para no repetir el mismo dinero
  /// dos veces.
  ///
  /// `reporte_ordenes_json` puede aún no mandar `moneda` ni
  /// `monto_cup_equivalente` (el parche SQL se aplica en paralelo): sin ellas
  /// todo cae en la rama de la divisa base.
  String _formatMontoPagoDesglose(
    Map<String, dynamic> pago, {
    bool mostrarDivisa = false,
  }) {
    final monto = pago['monto'] ?? 0.0;
    final montoTexto = monto is num ? monto.toStringAsFixed(2) : '$monto';
    if (!mostrarDivisa) return '\$$montoTexto';

    final moneda = _monedaDePago(pago['moneda']);
    final nativo = _formatMontoNativo(_toDoubleSafe(monto), moneda);
    if (_esMonedaBase(moneda)) return nativo;

    final equivalente = _toDoubleSafe(pago['monto_cup_equivalente']);
    if (equivalente <= 0) return nativo;
    return '$nativo (${_formatCurrency(equivalente)} $_monedaBase)';
  }

  /// Desglose «por divisa» de un conjunto de importes nativos, listo para
  /// pintar: `5000.00 CUP · 14.00 USD`.
  ///
  /// El importe va **siempre con su código** porque la sucesión no es sumable:
  /// sin la divisa, un 14 junto a un 5.000 parecen el mismo tipo de dinero.
  String _formatDesglosePorMoneda(Map<String, double> porMoneda) {
    final entradas = porMoneda.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return entradas.map((e) => _formatMontoNativo(e.value, e.key)).join(' · ');
  }

  /// Con una sola divisa el desglose no aporta nada: la salida de la pantalla
  /// debe ser idéntica a la de antes de existir el multimoneda. El umbral es el
  /// número de divisas, **no** su código: no hay ninguna rama atada a `'CUP'`.
  bool _hayVariasMonedas(Map<String, double> porMoneda) => porMoneda.length > 1;

  /// El mismo umbral —más de una divisa— sobre las filas que devuelve
  /// `fn_reporte_ventas_por_moneda` (`VentasPorMoneda`). Lo usa la tarjeta de
  /// turno de «TPVs». Otra vez el número de divisas, nunca su código.
  bool _hayVariasMonedasEnFilas(List<VentasPorMoneda> filas) =>
      filas.length > 1;

  Future<void> _exportVendorOrdersToPdf({
    required SalesVendorReport vendor,
    required List<VendorOrder> orders,
  }) async {
    if (orders.isEmpty) return;

    final completedOrders = orders.where(_isVendorOrderCompleted).toList();
    final paymentTotals = _calculateVendorPaymentTotals(completedOrders);

    final dateRange = _getDateRange();
    final start = dateRange['start']!;
    final end = dateRange['end']!;

    try {
      final storeId = await UserPreferencesService().getIdTienda();
      Map<String, dynamic>? storeData;
      if (storeId != null) {
        storeData = await Supabase.instance.client
            .from('app_dat_tienda')
            .select('denominacion, direccion, ubicacion, phone, imagen_url')
            .eq('id', storeId)
            .maybeSingle();
      }

      final storeName = storeData?['denominacion'] as String? ?? 'Inventtia';
      final storeAddress = storeData?['direccion'] as String? ?? '';
      final storeLocation = storeData?['ubicacion'] as String? ?? '';
      final storePhone = storeData?['phone'] as String? ?? '';
      final storeLogoUrl = storeData?['imagen_url'] as String?;
      final logoBytes = await _downloadImageBytes(storeLogoUrl);

      final dateLabel =
          '${_formatDateForPdf(start)} - ${_formatDateForPdf(end)}';
      final totalVentas = completedOrders.fold<double>(0.0, (sum, o) {
        final summary = _calculateDiscountSummary(o);
        return sum + (summary['cobrado'] ?? o.totalOperacion);
      });

      final pdf = pw.Document();
      pdf.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          build: (context) => [
            _buildPdfHeader(
              logoBytes: logoBytes,
              storeName: storeName,
              storeAddress: storeAddress,
              storeLocation: storeLocation,
              storePhone: storePhone,
              dateLabel: dateLabel,
              reportTitle: 'Reporte de Órdenes',
              extraLines: ['Vendedor: ${vendor.nombreCompleto}'],
            ),
            pw.SizedBox(height: 16),
            _buildVendorOrdersPdfSummary(
              orderCount: orders.length,
              totalVentas: totalVentas,
              totalEfectivoOferta: paymentTotals.efectivoOferta,
              totalEfectivoRegular: paymentTotals.efectivoRegular,
              totalTransferencias: paymentTotals.transferencias,
              efectivoPorMoneda: paymentTotals.efectivoPorMoneda,
              transferenciasPorMoneda: paymentTotals.transferenciasPorMoneda,
            ),
            pw.SizedBox(height: 16),
            pw.Text(
              'Detalle de órdenes',
              style: pw.TextStyle(
                fontSize: 14,
                fontWeight: pw.FontWeight.bold,
                color: PdfColor.fromHex('#0F172A'),
              ),
            ),
            pw.SizedBox(height: 8),
            ...orders.map(
              (order) => pw.Container(
                margin: const pw.EdgeInsets.only(bottom: 12),
                padding: const pw.EdgeInsets.all(12),
                decoration: pw.BoxDecoration(
                  color: PdfColor.fromHex('#F8FAFC'),
                  borderRadius: pw.BorderRadius.circular(10),
                  border: pw.Border.all(color: PdfColors.grey300, width: 0.8),
                ),
                child: _buildVendorOrderPdfDetailSection(order),
              ),
            ),
          ],
        ),
      );

      final safeVendorName = vendor.nombreCompleto
          .replaceAll(RegExp(r'[^\w\s-]'), '')
          .trim()
          .replaceAll(RegExp(r'\s+'), '_');
      final fileName =
          'ordenes_${safeVendorName}_${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}.pdf';
      final pdfBytes = await pdf.save();

      if (kIsWeb) {
        await Printing.sharePdf(bytes: pdfBytes, filename: fileName);
      } else {
        final output = await getTemporaryDirectory();
        final file = File('${output.path}/$fileName');
        await file.writeAsBytes(pdfBytes);
        await Share.shareXFiles([
          XFile(file.path, mimeType: 'application/pdf'),
        ], text: 'Órdenes de ${vendor.nombreCompleto} · $dateLabel');
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('PDF generado correctamente'),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al generar PDF: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  pw.Widget _buildVendorOrdersPdfSummary({
    required int orderCount,
    required double totalVentas,
    required double totalEfectivoOferta,
    required double totalEfectivoRegular,
    required double totalTransferencias,
    required Map<String, double> efectivoPorMoneda,
    required Map<String, double> transferenciasPorMoneda,
  }) {
    return pw.Container(
      padding: const pw.EdgeInsets.all(12),
      decoration: pw.BoxDecoration(
        color: PdfColor.fromHex('#F1F5F9'),
        borderRadius: pw.BorderRadius.circular(12),
        border: pw.Border.all(color: PdfColors.grey300, width: 1),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            'Resumen',
            style: pw.TextStyle(
              fontSize: 13,
              fontWeight: pw.FontWeight.bold,
              color: PdfColor.fromHex('#0F172A'),
            ),
          ),
          pw.SizedBox(height: 8),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                'Total órdenes',
                style: pw.TextStyle(
                  fontSize: 11,
                  color: PdfColor.fromHex('#475569'),
                ),
              ),
              pw.Text(
                '$orderCount',
                style: pw.TextStyle(
                  fontSize: 11,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColor.fromHex('#0F172A'),
                ),
              ),
            ],
          ),
          pw.SizedBox(height: 4),
          pw.Text(
            'Totales de ventas y métodos de pago: solo órdenes completadas',
            style: pw.TextStyle(
              fontSize: 9,
              fontStyle: pw.FontStyle.italic,
              color: PdfColor.fromHex('#64748B'),
            ),
          ),
          pw.SizedBox(height: 4),
          _pdfSummaryRow('Total ventas', totalVentas),
          if (totalEfectivoOferta > 0 ||
              totalEfectivoRegular > 0 ||
              totalTransferencias > 0)
            pw.SizedBox(height: 4),
          // Los tres métodos de pago suman importes **nativos** de divisas
          // distintas: se quedan sin consolidar, como en la pantalla.
          if (totalEfectivoOferta > 0)
            _pdfSummaryRow(
              'Efectivo (Oferta)',
              totalEfectivoOferta,
              nativo: true,
            ),
          if (totalEfectivoRegular > 0)
            _pdfSummaryRow(
              'Efectivo (Regular)',
              totalEfectivoRegular,
              nativo: true,
            ),
          if (totalTransferencias > 0)
            _pdfSummaryRow('Transferencias', totalTransferencias, nativo: true),
          // Desglose por divisa del resumen de caja y transferencias. Las tres
          // líneas de arriba suman importes nativos de divisas distintas y solo
          // cuadran con una única divisa; el desglose las desambigua. Va con
          // código de divisa y sin símbolo `$`, que aquí mentiría sobre cuál es
          // la divisa del importe (el `$` del resto del PDF es el del sistema
          // anterior, unimoneda).
          if (_hayVariasMonedas(efectivoPorMoneda) ||
              _hayVariasMonedas(transferenciasPorMoneda)) ...[
            pw.SizedBox(height: 4),
            if (efectivoPorMoneda.isNotEmpty)
              _pdfSummaryTextRow(
                'Efectivo por divisa',
                _formatDesglosePorMoneda(efectivoPorMoneda),
              ),
            if (transferenciasPorMoneda.isNotEmpty)
              _pdfSummaryTextRow(
                'Transferencias por divisa',
                _formatDesglosePorMoneda(transferenciasPorMoneda),
              ),
          ],
        ],
      ),
    );
  }

  /// Líneas visibles de una orden: no colapsa por producto (misma gasolina en
  /// CUP y USD son dos filas) ni descarta precio_unitario nulo de producto-v1.
  List<Map<String, dynamic>> _filterUniqueOrderItems(List<dynamic> items) =>
      visibleOrderLineItems(items);

  /// Importe de línea con su moneda nativa cuando el payload la trae.
  String _formatoImporteLineaOrden(Map<String, dynamic> item) {
    final moneda = orderLineCurrency(item);
    final monto = orderLineAmount(item);
    if (moneda.isNotEmpty) return _formatMontoNativo(monto, moneda);
    return MonedaConsolidacionService.formatear(monto);
  }

  String _formatoPrecioUnitarioLinea(Map<String, dynamic> item) {
    final moneda = orderLineCurrency(item);
    final precio = orderLineUnitPrice(item);
    if (moneda.isNotEmpty) return _formatMontoNativo(precio, moneda);
    return MonedaConsolidacionService.formatear(precio);
  }

  /// Subtítulo bajo el nombre: moneda · medio de pago de la selección.
  String? _metaLineaOrden(Map<String, dynamic> item) {
    final partes = <String>[];
    final moneda = orderLineCurrency(item);
    if (moneda.isNotEmpty) partes.add(moneda);
    final medio = orderLinePaymentLabel(item);
    if (medio.isNotEmpty) partes.add(medio);
    if (partes.isEmpty) return null;
    return partes.join(' · ');
  }

  String _paymentLabelForPdf(Map<String, dynamic> payment) {
    var metodoPago = payment['medio_pago']?.toString() ?? 'N/A';
    final esEfectivo = payment['es_efectivo'] ?? false;
    final tipoPago = payment['tipo_pago'] ?? 1;

    if (esEfectivo && metodoPago.toLowerCase().contains('efectivo')) {
      if (tipoPago == 1) return 'Pago Oferta (Efectivo)';
      if (tipoPago == 2) return 'Pago Regular (Efectivo)';
    }
    return metodoPago;
  }

  pw.Widget _buildVendorOrderPdfDetailSection(VendorOrder order) {
    final summary = _calculateDiscountSummary(order);
    final cobrado = summary['cobrado'] ?? order.totalOperacion;
    final descuento = summary['descuento'] ?? 0.0;
    final original = summary['original'] ?? order.totalOperacion;

    final cliente = order.detalles['cliente'] as Map<String, dynamic>?;
    final clienteNombre = cliente != null
        ? (cliente['nombre_completo'] ?? 'N/A').toString()
        : null;
    final pagos = (order.detalles['pagos'] as List?) ?? [];
    final rawItems = (order.detalles['items'] as List?) ?? [];
    final items = _filterUniqueOrderItems(rawItems);

    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text(
              'Orden #${order.idOperacion}',
              style: pw.TextStyle(
                fontSize: 12,
                fontWeight: pw.FontWeight.bold,
                color: PdfColor.fromHex('#0F172A'),
              ),
            ),
            pw.Text(
              order.estadoNombre,
              style: pw.TextStyle(
                fontSize: 10,
                fontWeight: pw.FontWeight.bold,
                color: PdfColor.fromHex('#475569'),
              ),
            ),
          ],
        ),
        pw.SizedBox(height: 4),
        pw.Text(
          '${_formatOrderDate(order.fechaOperacion)} · ${order.tpvNombre}',
          style: pw.TextStyle(fontSize: 10, color: PdfColor.fromHex('#475569')),
        ),
        if (clienteNombre != null) ...[
          pw.SizedBox(height: 4),
          pw.Text(
            'Cliente: $clienteNombre',
            style: pw.TextStyle(
              fontSize: 10,
              color: PdfColor.fromHex('#334155'),
            ),
          ),
        ],
        if (items.isNotEmpty) ...[
          pw.SizedBox(height: 8),
          pw.Table(
            border: pw.TableBorder(
              horizontalInside: pw.BorderSide(
                color: PdfColors.grey300,
                width: 0.3,
              ),
              bottom: pw.BorderSide(color: PdfColors.grey300, width: 0.5),
            ),
            columnWidths: {
              0: const pw.FlexColumnWidth(4),
              1: const pw.FlexColumnWidth(1),
              2: const pw.FlexColumnWidth(1.5),
            },
            children: [
              pw.TableRow(
                children: [
                  _pdfHeaderCell('Producto'),
                  _pdfHeaderCell('Cant.'),
                  _pdfHeaderCell('Importe'),
                ],
              ),
              ...items.map((item) {
                final nombre =
                    item['producto_nombre']?.toString() ??
                    item['nombre']?.toString() ??
                    'Producto';
                final meta = _metaLineaOrden(item);
                final cantidad = _formatCantidadDecimal(item['cantidad']);
                final importe = _formatoImporteLineaOrden(item);
                return pw.TableRow(
                  children: [
                    _pdfBodyCell(meta == null ? nombre : '$nombre ($meta)'),
                    _pdfBodyCell(cantidad),
                    _pdfBodyCell(importe, isBold: true),
                  ],
                );
              }),
            ],
          ),
        ],
        if (pagos.isNotEmpty) ...[
          pw.SizedBox(height: 8),
          pw.Text(
            'Desglose de pagos',
            style: pw.TextStyle(
              fontSize: 11,
              fontWeight: pw.FontWeight.bold,
              color: PdfColor.fromHex('#0F172A'),
            ),
          ),
          pw.SizedBox(height: 4),
          ...pagos.map((pago) {
            final pagoMap = pago is Map<String, dynamic>
                ? pago
                : Map<String, dynamic>.from(pago as Map);
            return pw.Padding(
              padding: const pw.EdgeInsets.only(bottom: 4),
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text(
                    // Importe **nativo** del pago: es lo que se cobró en su
                    // divisa, no un consolidado. Convertirlo inventaría un
                    // dinero que nadie cobró.
                    _paymentLabelForPdf(pagoMap),
                    style: pw.TextStyle(
                      fontSize: 10,
                      color: PdfColor.fromHex('#334155'),
                    ),
                  ),
                  pw.Text(
                    '\$${_toDoubleSafe(pagoMap['total']).toStringAsFixed(2)}',
                    style: pw.TextStyle(
                      fontSize: 10,
                      fontWeight: pw.FontWeight.bold,
                      color: PdfColor.fromHex('#0F172A'),
                    ),
                  ),
                ],
              ),
            );
          }),
        ],
        pw.SizedBox(height: 6),
        pw.Container(
          padding: const pw.EdgeInsets.all(8),
          decoration: pw.BoxDecoration(
            color: PdfColor.fromHex('#EEF2FF'),
            borderRadius: pw.BorderRadius.circular(8),
            border: pw.Border.all(
              color: PdfColor.fromHex('#CBD5E1'),
              width: 0.8,
            ),
          ),
          child: pw.Column(
            children: [
              if (descuento > 0) ...[
                _pdfSummaryRow('Subtotal', original, fontSize: 10),
                _pdfSummaryRow('Descuento', -descuento, fontSize: 10),
              ],
              _pdfSummaryRow(
                'Total orden',
                cobrado,
                isBold: true,
                fontSize: 11,
              ),
            ],
          ),
        ),
        if (order.observaciones != null && order.observaciones!.isNotEmpty) ...[
          pw.SizedBox(height: 6),
          pw.Text(
            'Observaciones: ${order.observaciones}',
            style: pw.TextStyle(
              fontSize: 9,
              color: PdfColor.fromHex('#64748B'),
            ),
          ),
        ],
      ],
    );
  }

  Future<List<VendorOrder>> _fetchOrdersForPdf({
    required DateTime start,
    required DateTime end,
  }) async {
    try {
      final storeId = await UserPreferencesService().getIdTienda();
      if (storeId == null) return [];

      debugPrint(
        '[PDF] Preparando listar_ordenes | tienda=$storeId | '
        'desde=${start.toIso8601String()} | hasta=${end.toIso8601String()}',
      );

      // obtener lista de vendedores/TPVs (uuid_usuario) como en la vista de órdenes
      final vendorReports = await SalesService.getSalesVendorReport(
        fechaDesde: start,
        fechaHasta: end,
      );
      final vendorUuids = vendorReports.map((v) => v.uuidUsuario).toSet();

      debugPrint('[PDF] UUIDs de vendedores/TPVs: $vendorUuids');

      final List<VendorOrder> orders = [];
      final Set<int> uniqueOrderIds = {};

      Future<void> fetchForUser(String? uuidUsuario) async {
        final response = await Supabase.instance.client.rpc(
          'listar_ordenes',
          params: {
            'con_inventario_param': false,
            'fecha_desde_param': start.toIso8601String().split('T')[0],
            'fecha_hasta_param': end.toIso8601String().split('T')[0],
            'id_estado_param': null,
            'id_tienda_param': storeId,
            'id_tipo_operacion_param': null,
            'id_tpv_param': null,
            'id_usuario_param': uuidUsuario,
            'limite_param': null,
            'pagina_param': null,
            'solo_pendientes_param': false,
          },
        );

        final label = uuidUsuario ?? 'ALL';
        if (response == null) {
          debugPrint('[PDF] listar_ordenes user=$label -> respuesta null');
          return;
        }
        debugPrint(
          '[PDF] listar_ordenes user=$label -> ${response.length} registros',
        );

        for (final item in response) {
          try {
            final order = VendorOrder.fromJson(item);
            final tipoOperacion = item['tipo_operacion']?.toString() ?? '';
            if (tipoOperacion.toLowerCase().contains('venta')) {
              if (uniqueOrderIds.add(order.idOperacion)) {
                orders.add(order);
              }
              debugPrint(
                '[PDF] user=$label Orden #${order.idOperacion} tipo=$tipoOperacion total=${order.totalOperacion} items=${order.cantidadItems}',
              );
            }
          } catch (e) {
            debugPrint('[PDF] Error parseando orden user=$label: $e');
          }
        }
      }

      if (vendorUuids.isNotEmpty) {
        for (final uuid in vendorUuids) {
          await fetchForUser(uuid);
        }
      } else {
        // fallback sin filtro de usuario
        await fetchForUser(null);
      }

      debugPrint('[PDF] Órdenes Venta después de filtrar: ${orders.length}');
      return orders;
    } catch (e) {
      debugPrint('Error fetching orders for PDF: $e');
      return [];
    }
  }

  Future<Uint8List?> _downloadImageBytes(String? url) async {
    if (url == null || url.isEmpty) return null;

    const objectPrefix =
        'https://vsieeihstajlrdvpuooh.supabase.co/storage/v1/object/public/images_back/';
    const renderPrefix =
        'https://vsieeihstajlrdvpuooh.supabase.co/storage/v1/render/image/public/images_back/';

    // Construir URL de render con dimensiones fijas para supabase
    final renderUrl = url.contains(objectPrefix)
        ? '${url.replaceFirst(objectPrefix, renderPrefix)}?width=500&height=600'
        : url;

    try {
      final response = await http.get(Uri.parse(renderUrl));
      if (response.statusCode == 200) {
        return response.bodyBytes;
      }
      return null;
    } catch (e) {
      print('⚠️ No se pudo descargar imagen de tienda: $e');
      return null;
    }
  }

  pw.Widget _buildPdfHeader({
    required Uint8List? logoBytes,
    required String storeName,
    required String storeAddress,
    required String storeLocation,
    required String storePhone,
    required String dateLabel,
    String reportTitle = 'Reporte de Facturas',
    List<String> extraLines = const [],
  }) {
    return pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        if (logoBytes != null)
          pw.Container(
            width: 64,
            height: 64,
            decoration: pw.BoxDecoration(
              borderRadius: pw.BorderRadius.circular(12),
              border: pw.Border.all(color: PdfColors.grey300, width: 1),
            ),
            child: pw.ClipRRect(
              horizontalRadius: 12,
              verticalRadius: 12,
              child: pw.Image(pw.MemoryImage(logoBytes), fit: pw.BoxFit.cover),
            ),
          ),
        if (logoBytes != null) pw.SizedBox(width: 12),
        pw.Expanded(
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(
                storeName,
                style: pw.TextStyle(
                  fontSize: 18,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColor.fromHex('#0F172A'),
                ),
              ),
              if (storeAddress.isNotEmpty || storeLocation.isNotEmpty)
                pw.Text(
                  [
                    if (storeAddress.isNotEmpty) storeAddress,
                    if (storeLocation.isNotEmpty) storeLocation,
                  ].join(' · '),
                  style: pw.TextStyle(
                    fontSize: 10,
                    color: PdfColor.fromHex('#475569'),
                  ),
                ),
              if (storePhone.isNotEmpty)
                pw.Text(
                  'Tel: $storePhone',
                  style: pw.TextStyle(
                    fontSize: 10,
                    color: PdfColor.fromHex('#475569'),
                  ),
                ),
              ...extraLines.map(
                (line) => pw.Text(
                  line,
                  style: pw.TextStyle(
                    fontSize: 10,
                    color: PdfColor.fromHex('#475569'),
                  ),
                ),
              ),
            ],
          ),
        ),
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.end,
          children: [
            pw.Text(
              reportTitle,
              style: pw.TextStyle(
                fontSize: 14,
                fontWeight: pw.FontWeight.bold,
                color: PdfColor.fromHex('#0F172A'),
              ),
            ),
            pw.SizedBox(height: 4),
            pw.Text(
              dateLabel,
              style: pw.TextStyle(
                fontSize: 11,
                color: PdfColor.fromHex('#475569'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  pw.Widget _buildOrderPdfSection(
    VendorOrder order, {
    Map<int, double>? costById,
    Map<String, double>? costByName,
  }) {
    final summary = _calculateDiscountSummary(order);
    final double original = summary['original'] ?? order.totalOperacion;
    final double cobrado = summary['cobrado'] ?? order.totalOperacion;
    final double descuento = summary['descuento'] ?? 0.0;

    final cliente = order.detalles['cliente'] as Map<String, dynamic>?;
    final clienteNombre = cliente != null
        ? (cliente['nombre_completo'] ?? 'Cliente')
        : 'Cliente';
    final pagos = (order.detalles['pagos'] as List?) ?? [];

    final items = (order.detalles['items'] as List?) ?? [];

    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text(
              'Orden #${order.idOperacion}',
              style: pw.TextStyle(
                fontSize: 12,
                fontWeight: pw.FontWeight.bold,
                color: PdfColor.fromHex('#0F172A'),
              ),
            ),
            pw.Text(
              _formatDateTime(order.fechaOperacion),
              style: pw.TextStyle(
                fontSize: 10,
                color: PdfColor.fromHex('#475569'),
              ),
            ),
          ],
        ),
        pw.SizedBox(height: 4),
        pw.Text(
          'Cliente: $clienteNombre',
          style: pw.TextStyle(fontSize: 10, color: PdfColor.fromHex('#334155')),
        ),
        pw.SizedBox(height: 8),
        _buildItemsTable(items, costById: costById, costByName: costByName),
        pw.SizedBox(height: 8),
        _buildPaymentsTable(pagos),
        pw.SizedBox(height: 6),
        _buildOrderTotals(
          original: original,
          descuento: descuento,
          total: cobrado,
          costo: _calculateOrderCost(
            items,
            costById: costById,
            costByName: costByName,
          ),
        ),
      ],
    );
  }

  pw.Widget _buildItemsTable(
    List<dynamic> items, {
    Map<int, double>? costById,
    Map<String, double>? costByName,
  }) {
    // Gerente / supervisor / auditor: solo ventas. Costo y ganancia solo dueño.
    final verGanancia = _canViewGanancias;
    return pw.Table(
      border: pw.TableBorder(
        horizontalInside: pw.BorderSide(color: PdfColors.grey300, width: 0.3),
        bottom: pw.BorderSide(color: PdfColors.grey300, width: 0.5),
      ),
      columnWidths: {
        0: const pw.FlexColumnWidth(4),
        1: const pw.FlexColumnWidth(1),
        2: const pw.FlexColumnWidth(1.2),
        if (verGanancia) 3: const pw.FlexColumnWidth(1.1),
        if (verGanancia) 4: const pw.FlexColumnWidth(1.2),
        (verGanancia ? 5 : 3): const pw.FlexColumnWidth(1.3),
        if (verGanancia) 6: const pw.FlexColumnWidth(1.3),
      },
      children: [
        pw.TableRow(
          children: [
            _pdfHeaderCell('Producto'),
            _pdfHeaderCell('Cant.'),
            _pdfHeaderCell('Precio'),
            if (verGanancia) ...[
              _pdfHeaderCell('Costo'),
              _pdfHeaderCell('Costo total'),
            ],
            _pdfHeaderCell('Subtotal'),
            if (verGanancia) _pdfHeaderCell('Ganancia'),
          ],
        ),
        ...items
            .map((item) {
              final nombre = item['producto_nombre']?.toString() ?? 'Producto';
              final cantidad = _formatCantidadDecimal(item['cantidad']);
              // Precio, costo, subtotal y ganancia de la línea son CUP por
              // construcción: se formatean con la moneda de consolidación. El
              // costo unitario se queda además como número porque con él se
              // calculan el costo total y la ganancia.
              final precio = MonedaConsolidacionService.formatear(
                _toDoubleSafe(item['precio_unitario']),
              );
              final costoUnitario = _getItemUnitCost(
                item,
                costById: costById,
                costByName: costByName,
              );
              final costoTotal = MonedaConsolidacionService.formatear(
                costoUnitario * _toDoubleSafe(item['cantidad']),
              );
              final subtotal = MonedaConsolidacionService.formatear(
                _toDoubleSafe(item['importe']),
              );
              final gananciaValue =
                  _toDoubleSafe(item['importe']) -
                  (costoUnitario * _toDoubleSafe(item['cantidad']));
              final ganancia = MonedaConsolidacionService.formatear(
                gananciaValue,
              );
              final gananciaColor = gananciaValue < 0
                  ? PdfColor.fromHex('#DC2626')
                  : gananciaValue > 0
                  ? PdfColor.fromHex('#15803D')
                  : PdfColor.fromHex('#334155');

              final aditamentos =
                  (item['aditamentos'] as List?) ??
                  (item['ingredientes'] as List?);

              final rows = <pw.TableRow>[
                pw.TableRow(
                  children: [
                    _pdfBodyCell(nombre),
                    _pdfBodyCell(cantidad),
                    _pdfBodyCell(precio),
                    if (verGanancia) ...[
                      _pdfBodyCell(
                        MonedaConsolidacionService.formatear(costoUnitario),
                      ),
                      _pdfBodyCell(costoTotal),
                    ],
                    _pdfBodyCell(subtotal),
                    if (verGanancia)
                      _pdfBodyCell(
                        ganancia,
                        isBold: true,
                        color: gananciaColor,
                      ),
                  ],
                ),
              ];

              if (aditamentos != null && aditamentos.isNotEmpty) {
                final vacias = List<pw.Widget>.generate(
                  verGanancia ? 6 : 3,
                  (_) => _pdfBodyCell('', isIngredient: true),
                );
                rows.add(
                  pw.TableRow(
                    children: [
                      _pdfBodyCell(
                        '   Aditamentos',
                        isBold: true,
                        isIngredient: true,
                      ),
                      ...vacias,
                    ],
                  ),
                );
                rows.addAll(
                  aditamentos.map<pw.TableRow>((ad) {
                    final nombreAd = _getAddonName(ad, nombre);
                    final cantidadAd = _toDoubleSafe(
                      ad['cantidad'] ??
                          ad['cantidad_vendida'] ??
                          ad['cantidad_necesaria'],
                    ).toStringAsFixed(2);
                    final unidad = (ad['unidad_medida'] ?? '').toString();
                    return pw.TableRow(
                      children: [
                        _pdfBodyCell('   $nombreAd', isIngredient: true),
                        _pdfBodyCell(
                          unidad.isNotEmpty
                              ? '$cantidadAd $unidad'
                              : cantidadAd,
                          isIngredient: true,
                        ),
                        ...List<pw.Widget>.generate(
                          verGanancia ? 5 : 2,
                          (_) => _pdfBodyCell('', isIngredient: true),
                        ),
                      ],
                    );
                  }),
                );
              }

              return rows;
            })
            .expand((e) => e),
      ],
    );
  }

  pw.Widget _buildPaymentsTable(List<dynamic> pagos) {
    if (pagos.isEmpty) return pw.SizedBox.shrink();
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(
          'Pagos',
          style: pw.TextStyle(
            fontSize: 11,
            fontWeight: pw.FontWeight.bold,
            color: PdfColor.fromHex('#0F172A'),
          ),
        ),
        pw.SizedBox(height: 4),
        pw.Table(
          border: pw.TableBorder(
            horizontalInside: pw.BorderSide(
              color: PdfColors.grey300,
              width: 0.3,
            ),
            bottom: pw.BorderSide(color: PdfColors.grey300, width: 0.5),
          ),
          columnWidths: {
            0: const pw.FlexColumnWidth(4),
            1: const pw.FlexColumnWidth(2),
          },
          children: [
            pw.TableRow(
              children: [_pdfHeaderCell('Medio'), _pdfHeaderCell('Monto')],
            ),
            ...pagos.map((p) {
              final medio = p['medio_pago']?.toString() ?? 'N/A';
              final total = _toDoubleSafe(p['total']).toStringAsFixed(2);
              return pw.TableRow(
                children: [
                  _pdfBodyCell(medio),
                  _pdfBodyCell('\$$total', isBold: true),
                ],
              );
            }),
          ],
        ),
      ],
    );
  }

  pw.Widget _buildOrderTotals({
    required double original,
    required double descuento,
    required double total,
    required double costo,
  }) {
    final ganancia = total - costo;
    return pw.Container(
      padding: const pw.EdgeInsets.all(10),
      decoration: pw.BoxDecoration(
        color: PdfColor.fromHex('#EEF2FF'),
        borderRadius: pw.BorderRadius.circular(8),
        border: pw.Border.all(color: PdfColor.fromHex('#CBD5E1'), width: 0.8),
      ),
      child: pw.Column(
        children: [
          _pdfSummaryRow('Subtotal', original),
          if (descuento > 0) _pdfSummaryRow('Descuento', -descuento),
          if (_canViewGanancias) _pdfSummaryRow('Costo', -costo),
          pw.Divider(height: 8, color: PdfColors.grey500, thickness: 0.5),
          _pdfSummaryRow('Total', total, isBold: true, fontSize: 12),
          if (_canViewGanancias)
            _pdfSummaryRow(
              'Ganancia orden',
              ganancia,
              isBold: true,
              positiveColor: PdfColor.fromHex('#15803D'),
              negativeColor: PdfColor.fromHex('#DC2626'),
            ),
        ],
      ),
    );
  }

  pw.Widget _buildProductCostsTable(List<ProductSalesReport> reports) {
    if (reports.isEmpty) {
      return pw.Text(
        'No hay datos de productos en el rango seleccionado.',
        style: pw.TextStyle(fontSize: 10, color: PdfColor.fromHex('#6B7280')),
      );
    }

    final sorted = [...reports]
      ..sort(
        (a, b) => a.nombreProducto.toLowerCase().compareTo(
          b.nombreProducto.toLowerCase(),
        ),
      );

    final totalGanancia = sorted.fold<double>(
      0.0,
      (sum, p) => sum + p.gananciaReportada,
    );
    final totalGananciaColor = totalGanancia < 0
        ? PdfColor.fromHex('#DC2626')
        : PdfColor.fromHex('#15803D');

    final verGanancia = _canViewGanancias;
    return pw.Table(
      border: pw.TableBorder(
        horizontalInside: pw.BorderSide(color: PdfColors.grey300, width: 0.3),
        bottom: pw.BorderSide(color: PdfColors.grey300, width: 0.5),
      ),
      columnWidths: {
        0: const pw.FlexColumnWidth(4),
        1: const pw.FlexColumnWidth(1.2),
        2: const pw.FlexColumnWidth(1.5),
        if (verGanancia) 3: const pw.FlexColumnWidth(1.5),
        if (verGanancia) 4: const pw.FlexColumnWidth(1.8),
      },
      children: [
        pw.TableRow(
          children: [
            _pdfHeaderCell('Producto'),
            _pdfHeaderCell('Cant.'),
            _pdfHeaderCell('Precio'),
            if (verGanancia) ...[
              _pdfHeaderCell('Costo'),
              _pdfHeaderCell('Ganancia total'),
            ],
          ],
        ),
        ...sorted.map((p) {
          final gananciaLinea = p.gananciaReportada;
          final gananciaColor = gananciaLinea < 0
              ? PdfColor.fromHex('#DC2626')
              : gananciaLinea > 0
              ? PdfColor.fromHex('#15803D')
              : PdfColor.fromHex('#334155');
          return pw.TableRow(
            children: [
              _pdfBodyCell(p.nombreProducto),
              // FASE 3: la cantidad con su presentacion cuando el SQL la manda
              // ("2 Cajas + 5 Unidades"); si no, el numero de siempre.
              _pdfBodyCell(
                p.cantidadFormateada.isNotEmpty
                    ? p.cantidadFormateada
                    : p.totalVendido.toStringAsFixed(0),
              ),
              // Precio de venta, costo y ganancia de catálogo son CUP por
              // construcción.
              _pdfBodyCell(
                MonedaConsolidacionService.formatear(p.precioVentaCup),
              ),
              if (verGanancia) ...[
                _pdfBodyCell(
                  MonedaConsolidacionService.formatear(p.precioCostoCup),
                ),
                _pdfBodyCell(
                  MonedaConsolidacionService.formatear(gananciaLinea),
                  isBold: true,
                  color: gananciaColor,
                ),
              ],
            ],
          );
        }),
        // Totals row
        pw.TableRow(
          decoration: pw.BoxDecoration(color: PdfColor.fromHex('#EEF2FF')),
          children: [
            _pdfBodyCell('TOTAL', isBold: true),
            // El total de cantidad se suma en unidades BASE: sumar cantidades
            // fisicas de presentaciones distintas no da un numero con sentido.
            _pdfBodyCell(
              sorted
                  .fold<double>(0, (s, p) => s + p.equivUnidadesBase)
                  .toStringAsFixed(0),
              isBold: true,
            ),
            _pdfBodyCell(''),
            if (verGanancia) ...[
              _pdfBodyCell(''),
              _pdfBodyCell(
                MonedaConsolidacionService.formatear(totalGanancia),
                isBold: true,
                color: totalGananciaColor,
              ),
            ],
          ],
        ),
      ],
    );
  }

  pw.Widget _buildPdfSummaryTotals({
    required double ventaTotal,
    required double descuentoTotal,
    required double costoTotal,
    required double gananciaTotal,
    required double gananciasReales,
    required double pagoTotal,
  }) {
    return pw.Container(
      padding: const pw.EdgeInsets.all(12),
      decoration: pw.BoxDecoration(
        color: PdfColor.fromHex('#F1F5F9'),
        borderRadius: pw.BorderRadius.circular(12),
        border: pw.Border.all(color: PdfColors.grey300, width: 1),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            'Resumen',
            style: pw.TextStyle(
              fontSize: 13,
              fontWeight: pw.FontWeight.bold,
              color: PdfColor.fromHex('#0F172A'),
            ),
          ),
          pw.SizedBox(height: 8),
          _pdfSummaryRow('Venta total', ventaTotal),
          _pdfSummaryRow('Descuento total', -descuentoTotal),
          if (_canViewGanancias) ...[
            _pdfSummaryRow('Costo total', -costoTotal),
            _pdfSummaryRow(
              'Ganancia total',
              gananciaTotal,
              positiveColor: PdfColor.fromHex('#15803D'),
              negativeColor: PdfColor.fromHex('#DC2626'),
            ),
            _pdfSummaryRow(
              'Ganancias reales',
              gananciasReales,
              isBold: true,
              positiveColor: PdfColor.fromHex('#15803D'),
              negativeColor: PdfColor.fromHex('#DC2626'),
            ),
          ],
          _pdfSummaryRow('Pago total (pagos)', pagoTotal),
        ],
      ),
    );
  }

  pw.Widget _pdfHeaderCell(String text) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(vertical: 6),
      child: pw.Text(
        text,
        style: pw.TextStyle(
          fontSize: 10,
          fontWeight: pw.FontWeight.bold,
          color: PdfColor.fromHex('#1F2937'),
        ),
      ),
    );
  }

  pw.Widget _pdfBodyCell(
    String text, {
    bool isBold = false,
    bool isIngredient = false,
    PdfColor? color,
  }) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(vertical: 4),
      child: pw.Text(
        text,
        style: pw.TextStyle(
          fontSize: isIngredient ? 9 : 10,
          fontWeight: isBold ? pw.FontWeight.bold : pw.FontWeight.normal,
          color:
              color ??
              (isIngredient
                  ? PdfColor.fromHex('#6B7280')
                  : PdfColor.fromHex('#334155')),
        ),
      ),
    );
  }

  /// Fila de resumen de un importe de dinero.
  ///
  /// Por defecto el importe es **CUP por construcción** (precio de operación,
  /// costo de catálogo, ganancia) y se formatea con la moneda de consolidación,
  /// igual que en la pantalla. Con [nativo] el valor es dinero **cobrado en su
  /// propia divisa** —el efectivo o las transferencias del resumen de caja— y se
  /// queda tal cual: convertirlo inventaría un importe que nadie cobró en esa
  /// divisa.
  pw.Widget _pdfSummaryRow(
    String label,
    double value, {
    bool isBold = false,
    double fontSize = 11,
    PdfColor? positiveColor,
    PdfColor? negativeColor,
    bool nativo = false,
  }) {
    final isNegative = value < 0;
    String texto(double importe) => nativo
        ? '\$${importe.toStringAsFixed(2)}'
        : MonedaConsolidacionService.formatear(importe);
    final display = isNegative ? '- ${texto(value.abs())}' : texto(value);
    final defaultPositive = PdfColor.fromHex('#0F172A');
    final defaultNegative = PdfColor.fromHex('#DC2626');
    final valueColor = isNegative
        ? (negativeColor ?? defaultNegative)
        : (positiveColor ?? defaultPositive);
    return pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        pw.Text(
          label,
          style: pw.TextStyle(
            fontSize: fontSize,
            fontWeight: isBold ? pw.FontWeight.bold : pw.FontWeight.normal,
            color: PdfColor.fromHex('#475569'),
          ),
        ),
        pw.Text(
          display,
          style: pw.TextStyle(
            fontSize: fontSize,
            fontWeight: isBold ? pw.FontWeight.bold : pw.FontWeight.normal,
            color: valueColor,
          ),
        ),
      ],
    );
  }

  /// Fila de resumen cuyo valor ya viene formateado (por ejemplo un desglose
  /// «5000.00 CUP · 14.00 USD»). [_pdfSummaryRow] no sirve: antepone `$` y
  /// exige un `double`, y aquí el valor es una sucesión de divisas distintas.
  pw.Widget _pdfSummaryTextRow(String label, String value) {
    return pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        pw.Text(
          label,
          style: pw.TextStyle(fontSize: 11, color: PdfColor.fromHex('#475569')),
        ),
        pw.Text(
          value,
          style: pw.TextStyle(
            fontSize: 10,
            fontWeight: pw.FontWeight.bold,
            color: PdfColor.fromHex('#0F172A'),
          ),
        ),
      ],
    );
  }

  String _formatDateForPdf(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
  }

  List<SupplierSalesReport> _supplierReports = [];
  bool _isLoadingSuppliers = false;
  bool _isExportingPDF = false;

  // Filtro por almacén
  int? _selectedWarehouseId;
  String? _selectedWarehouseName;
  List<Map<String, dynamic>> _warehouses = [];
  bool _isLoadingWarehouses = false;

  // Caching para Desglose de Ventas
  Future<Map<String, dynamic>>? _salesBreakdownFuture;

  // Tab «Por moneda»: contabilización por divisa del período.
  //
  // Índice lógico (lista completa de pestañas) de «Por moneda». Se añade al
  // final de la lista para no desplazar los índices que ya usan _onTabChanged
  // ni la caché del desglose. Con o sin «Tiempo Real» siempre es el 7.
  static const int _monedaTabIndex = 7;

  /// Moneda base contable del sistema. Es el valor al que cae la pantalla
  /// cuando la tienda no fuerza ninguna divisa, y la etiqueta de último recurso
  /// cuando la RPC todavía no manda `moneda_consolidacion`. Ninguna lógica de
  /// esta pantalla ramifica por código de divisa: la comparación vive dentro de
  /// `MonedaConsolidacionService`.
  static const String _monedaBase = 'CUP';

  /// Divisa en la que la pantalla consolida ahora mismo.
  ///
  /// `MonedaConsolidacionService.formatear` es síncrono (se llama dentro de
  /// `build()`) pero leerla es asíncrono, así que el resultado se guarda aquí y
  /// el `setState` de [_cargarMonedaConsolidacion] repinta la pantalla cuando
  /// llega. Este campo es la única fuente de los rótulos «· MONEDA»: si se
  /// leyera el estado del servicio directamente, los rótulos no se repintarían.
  String _monedaConsolidacion = _monedaBase;

  /// Carga la moneda de consolidación de la tienda actual.
  ///
  /// Se llama al cargar la pantalla y en cada refresco —que es como esta
  /// pantalla se entera de un cambio de tienda—. El servicio nunca lanza: si la
  /// RPC falla devuelve CUP, que es el comportamiento de siempre. Sin tienda
  /// resuelta no hay configuración que leer, así que se limpia el estado en
  /// memoria para no arrastrar la divisa de la tienda anterior.
  Future<void> _cargarMonedaConsolidacion() async {
    final idTienda = await UserPreferencesService().getIdTienda();
    if (idTienda == null) {
      MonedaConsolidacionService.limpiar();
    } else {
      await MonedaConsolidacionService.cargar(idTienda);
    }
    if (!mounted) return;
    setState(
      () => _monedaConsolidacion = MonedaConsolidacionService.actual.moneda,
    );
  }

  List<VentasPorMoneda> _ventasPorMoneda = [];
  ConsultaVentasPorMoneda? _consultaMonedas;
  ConsultaVentasPorMoneda? _consultaMonedasCompartida;
  bool _isLoadingMonedas = false;
  String? _monedasError;
  bool _isExportingPorMoneda = false;

  // Bloque «Por moneda» reutilizable por «Tiempo Real» y «Proveedores».
  //
  // Se sirve de la **misma** RPC que la pestaña «Por moneda» (nada de consultas
  // nuevas) y se carga bajo demanda, solo al pintar una de esas dos pestañas.
  // Es un `Future` y no una lista porque `FutureBuilder` necesita distinguir los
  // tres estados: cargando, con datos y con error. Un error deja el `Future`
  // resuelto con `null`, y «sin datos» o «con error» significan sencillamente
  // que el bloque no se pinta: la pestaña queda exactamente como estaba.
  Future<List<VentasPorMoneda>?>? _monedasCompartidasFuture;

  @override
  void initState() {
    super.initState();
    _analystController = SalesAnalystController();
    _analystController.addListener(_handleAnalystUpdates);
    _analystMessageCount = _analystController.messages.length;
    _initializeDateRange();
    _initTabsAndData();
  }

  Future<void> _initTabsAndData() async {
    final results = await Future.wait([
      PermissionsService().canPerformAction('sales.view_realtime'),
      PermissionsService().canViewGanancias(),
    ]);
    final canViewRealTime = results[0];
    final canViewGanancias = results[1];
    if (!mounted) return;
    _tabController?.dispose();
    final controller = TabController(
      length: canViewRealTime ? 8 : 7,
      vsync: this,
    );
    controller.addListener(_onTabChanged);
    setState(() {
      _canViewRealTime = canViewRealTime;
      _canViewGanancias = canViewGanancias;
      _tabController = controller;
      _tabsReady = true;
    });
    _loadAdvancedPlanStatus();
    _loadWarehouses();
    _loadSalesData();
  }

  void _initializeDateRange() {
    final now = DateTime.now();
    _startDate = DateTime(now.year, now.month, now.day, 0, 0, 0);
    _endDate = DateTime(now.year, now.month, now.day, 23, 59, 59);
  }

  int get _logicalTabIndex {
    final index = _tabController?.index ?? 0;
    return _canViewRealTime ? index : index + 1;
  }

  void _onTabChanged() {
    final tabController = _tabController;
    if (tabController == null) return;
    if (tabController.indexIsChanging || !tabController.indexIsChanging) {
      switch (_logicalTabIndex) {
        case 2: // Suppliers
          break;
        case 3: // Desglose ventas
          if (_salesBreakdownFuture == null) {
            setState(() {
              _salesBreakdownFuture = _fetchSalesBreakdown();
            });
          }
          break;
        case 4: // Analysis
          _loadProductAnalysis();
          break;
        case 5: // Paquetería
          break;
        case 6: // Analyst
          if (_hasAdvancedPlan) {
            if (!_isLoadingAnalysis && _productAnalysis.isEmpty) {
              _loadProductAnalysis();
            }
          }
          break;
        case _monedaTabIndex: // Por moneda
          // _onTabChanged se notifica varias veces por gesto (animación y
          // asentado): se evita lanzar RPCs en paralelo sobre la misma tabla.
          if (!_isLoadingMonedas) {
            _loadVentasPorMoneda();
          }
          break;
      }
    }
  }

  void _handleAnalystUpdates() {
    if (!mounted) return;
    final messageCount = _analystController.messages.length;
    if (messageCount != _analystMessageCount) {
      _analystMessageCount = messageCount;
      _scrollAnalystToBottom();
    }
  }

  void _scrollAnalystToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_analystScrollController.hasClients) return;
      final target = _analystScrollController.position.maxScrollExtent + 120;
      _analystScrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  void dispose() {
    _tabController?.dispose();
    _analystController.removeListener(_handleAnalystUpdates);
    _analystController.dispose();
    _analystQuestionController.dispose();
    _analystScrollController.dispose();
    _analystFocusNode.dispose();
    super.dispose();
  }

  void _loadSalesData() {
    setState(() {
      _isLoading = true;
      _salesBreakdownFuture = null; // Limpiar caché de desglose
      // Mismo motivo en el bloque «Por moneda» de «Tiempo Real»/«Proveedores»:
      // el refresco debe descartar lo cacheado. Lo vuelve a pedir el propio
      // bloque al repintarse, así que aquí no se dispara ninguna RPC extra.
      _monedasCompartidasFuture = null;
      _consultaMonedasCompartida = null;
    });

    // Si estamos en la pestaña de desglose, recargar inmediatamente
    if (_logicalTabIndex == 3) {
      _salesBreakdownFuture = _fetchSalesBreakdown();
    }

    // Igual que el desglose: solo se recalcula si la pestaña está a la vista,
    // para que el refresco general no dispare una RPC que nadie va a mirar.
    if (_logicalTabIndex == _monedaTabIndex) {
      _loadVentasPorMoneda();
    }

    _loadProductSalesData();
    _loadVendorReports();
    _loadAdvancedPlanStatus();
    // La divisa de consolidación se resuelve en cada refresco —y el refresco es
    // también el camino por el que la pantalla se entera de un cambio de
    // tienda—. El `setState` de dentro repinta los importes cuando llega.
    _cargarMonedaConsolidacion();
    // El análisis de productos se carga solo cuando se selecciona el tab de análisis
  }

  Future<void> _loadAdvancedPlanStatus() async {
    if (!mounted) return;
    setState(() => _isLoadingAdvancedPlan = true);
    try {
      final storeId = await UserPreferencesService().getIdTienda();
      if (storeId == null) {
        if (mounted) {
          setState(() {
            _hasAdvancedPlan = false;
            _isLoadingAdvancedPlan = false;
          });
        }
        return;
      }

      final hasPlan = await _subscriptionService.hasAdvancedPlan(storeId);
      if (mounted) {
        setState(() {
          _hasAdvancedPlan = hasPlan;
          _isLoadingAdvancedPlan = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _hasAdvancedPlan = false;
          _isLoadingAdvancedPlan = false;
        });
      }
      debugPrint('❌ Error verificando plan avanzado: $e');
    }
  }

  void _loadProductSalesData() async {
    setState(() {
      _isLoadingProducts = true;
      _isLoadingMetrics = true;
      _productSalesError = null;
    });

    try {
      final dateRange = {'start': _startDate, 'end': _endDate};

      // Preferir producto × moneda; si la RPC no existe, el servicio cae a CUP.
      final porMoneda = await SalesService.getProductSalesReportPorMoneda(
        fechaDesde: dateRange['start'],
        fechaHasta: dateRange['end'],
        filtroFecha: _productDateFilterMode,
        useCurrentPrices: _useCurrentProductPrices,
        idAlmacen: _selectedWarehouseId,
      );
      final totales = agregarTotalesPorMoneda(porMoneda);
      // Vista CUP legacy (analista / consumidores unimoneda).
      final cupLegacy = porMoneda
          .where((f) => f.moneda == 'CUP')
          .map((f) => f.toCupReport())
          .toList();

      final hasRate = await SalesService.hasUsdToCupRate(
        fechaHasta: dateRange['end']!,
      );
      if (!mounted) return;

      final cupTotal = totales
          .where((t) => t.moneda == 'CUP')
          .fold<double>(0.0, (s, t) => s + t.ingresos);

      setState(() {
        _missingExchangeRate =
            !hasRate ||
            porMoneda.any(
              (r) =>
                  r.moneda == 'CUP' &&
                  r.precioCostoUsd > 0 &&
                  (r.tasaPromedio == null || r.tasaPromedio! <= 0) &&
                  !r.utilidadDisponible,
            );
        _productSalesByMoneda = porMoneda;
        _totalesPorMoneda = totales;
        _productSalesReports = cupLegacy;
        // KPI escalar legacy = ingresos CUP (no mezcla USD).
        _totalSales = cupTotal;
        _totalProductsSold = porMoneda
            .fold<double>(0.0, (sum, r) => sum + r.equivUnidadesBase)
            .round();
        _isLoadingProducts = false;
        _isLoadingMetrics = false;
      });

      await _loadSupplierReports();
    } catch (e) {
      setState(() {
        _isLoadingProducts = false;
        _isLoadingMetrics = false;
        _productSalesError = '$e';
        _productSalesReports = [];
        _productSalesByMoneda = [];
        _totalesPorMoneda = [];
        _totalSales = 0.0;
        _totalProductsSold = 0;
      });
      print('Error loading sales data: $e');
    }
  }

  void _loadVendorReports() async {
    setState(() {
      _isLoadingVendors = true;
    });

    try {
      final reports = await SalesService.getSalesVendorReportByTurno(
        fechaDesde: _startDate,
        fechaHasta: _endDate,
      );

      final List<SalesVendorReport> reportsWithEgresos = [];
      for (final report in reports) {
        final entregas = await SalesService.getCashDeliveries(
          fechaInicio: report.periodoInicio,
          fechaFin: report.periodoFin,
          uuidUsuario: report.uuidUsuario,
          turnoId: report.idTurno,
        );
        final porMoneda = egresosPorMoneda(entregas, monedaBase: _monedaBase);
        // El total de la tarjeta es solo de la moneda base: sumar divisas
        // distintas en un solo importe daría una cifra sin significado.
        final totalBase = porMoneda[_monedaBase.trim().toUpperCase()] ?? 0.0;

        reportsWithEgresos.add(
          report.copyWith(totalEgresos: totalBase, egresosPorMoneda: porMoneda),
        );
      }

      setState(() {
        _vendorReports = reportsWithEgresos;
        _resumenesTpv = agruparReportesTpvPorUsuario(reportsWithEgresos);
        _isLoadingVendors = false;
      });
    } catch (e) {
      setState(() {
        _isLoadingVendors = false;
      });
      print('Error loading vendor reports: $e');
    }
  }

  void _loadProductAnalysis() async {
    setState(() {
      _isLoadingAnalysis = true;
    });

    try {
      final analysis = await SalesService.getProductAnalysis(
        fechaDesde: _startDate,
        fechaHasta: _endDate,
      );

      setState(() {
        _productAnalysis = analysis;
        _isLoadingAnalysis = false;
      });
    } catch (e) {
      setState(() => _isLoadingAnalysis = false);
      print('Error loading analysis: $e');
    }
  }

  /// Carga el desglose por divisa del período visible (tab «Por moneda»).
  Future<void> _loadVentasPorMoneda() async {
    setState(() {
      _isLoadingMonedas = true;
      _monedasError = null;
    });

    try {
      final idTienda = await UserPreferencesService().getIdTienda();
      if (idTienda == null) {
        throw Exception('No se pudo obtener la tienda actual');
      }

      final consulta = await SalesService.getVentasPorMoneda(
        idTienda: idTienda,
        desde: _startDate,
        hasta: _endDate,
      );

      if (!mounted) return;
      setState(() {
        _consultaMonedas = consulta;
        _ventasPorMoneda = consulta.filas;
        _isLoadingMonedas = false;
      });
    } catch (e) {
      print('Error al cargar ventas por moneda: $e');
      if (!mounted) return;
      setState(() {
        _consultaMonedas = null;
        _ventasPorMoneda = [];
        _isLoadingMonedas = false;
        _monedasError = e.toString();
      });
    }
  }

  /// Carga el desglose por divisa para el bloque compartido de «Tiempo Real» y
  /// «Proveedores». Devuelve la **misma** lista que la pestaña «Por moneda» para
  /// el mismo período (`_startDate`/`_endDate`).
  ///
  /// Nunca lanza: un fallo se convierte en `null`, que el bloque interpreta como
  /// «no hay nada que enseñar» para que la pestaña no gane un estado de error
  /// que antes no tenía. Sí se pide `idTienda` y sí se propaga su ausencia como
  /// `null`, por el mismo motivo.
  Future<List<VentasPorMoneda>?> _fetchVentasPorMonedaCompartidas() async {
    try {
      final idTienda = await UserPreferencesService().getIdTienda();
      if (idTienda == null) return null;
      final consulta = await SalesService.getVentasPorMoneda(
        idTienda: idTienda,
        desde: _startDate,
        hasta: _endDate,
      );
      _consultaMonedasCompartida = consulta;
      return consulta.filas;
    } catch (e) {
      print('Error al cargar el bloque por moneda compartido: $e');
      return null;
    }
  }

  /// Lanza la carga del bloque compartido si aún no se ha pedido. Los cambios de
  /// fecha lo invalidan para que no muestre el período anterior.
  void _asegurarMonedasCompartidas() {
    if (_monedasCompartidasFuture != null) return;
    final future = _fetchVentasPorMonedaCompartidas();
    setState(() {
      _monedasCompartidasFuture = future;
    });
  }

  /// Bloque «Por moneda» de las pestañas «Tiempo Real» y «Proveedores».
  ///
  /// Devuelve un `SizedBox.shrink()` —nada— mientras carga, si la RPC falló, si
  /// no hay filas y con una sola divisa. Ese último caso es el importante: el
  /// umbral es el número de divisas (dos o más), nunca su código, así que con
  /// CUP la pestaña queda píxel a píxel como estaba.
  ///
  /// La carga se dispara **desde aquí**, que es lo único que garantiza que solo
  /// se pide cuando la pestaña se pinta de verdad: se difiere un frame porque no
  /// se puede mutar el estado durante `build`, y se hace una sola vez porque el
  /// `Future` queda cacheado. No se usa `_onTabChanged` porque sus índices
  /// lógicos se desplazan cuando el usuario no tiene «Tiempo Real» y pediría la
  /// RPC desde otra pestaña.
  Widget _buildBloqueMonedas() {
    final future = _monedasCompartidasFuture;
    if (future == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_monedasCompartidasFuture != null) return;
        _asegurarMonedasCompartidas();
      });
      return const SizedBox.shrink();
    }

    return FutureBuilder<List<VentasPorMoneda>?>(
      future: future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const SizedBox.shrink();
        }
        final filas = snapshot.data ?? const <VentasPorMoneda>[];
        // Menos de dos divisas: no hay nada que desglosar y la pestaña se ve
        // exactamente como antes de este bloque.
        if (filas.length < 2) return const SizedBox.shrink();

        return Container(
          margin: const EdgeInsets.only(top: 20),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.all(16),
                child: Row(
                  children: [
                    Icon(Icons.currency_exchange, color: AppColors.primary),
                    SizedBox(width: 8),
                    // «cobrado», no «facturado»: este bloque mide los pagos por
                    // divisa, no la venta. Sin la palabra, sus cifras parecerían
                    // comparables con las de la tarjeta de ventas.
                    Text(
                      'Por moneda (cobrado)',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
              if ((_consultaMonedasCompartida?.aclaracion ?? '').isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Text(
                    _consultaMonedasCompartida!.aclaracion,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
              const Divider(height: 1),
              _buildPorMonedaTable(filas),
              _buildPorMonedaConsolidado(filas, _consultaMonedasCompartida),
            ],
          ),
        );
      },
    );
  }

  Future<void> _loadWarehouses() async {
    if (!mounted) return;
    setState(() => _isLoadingWarehouses = true);
    try {
      final userPrefs = UserPreferencesService();
      final idTienda = await userPrefs.getIdTienda();
      if (idTienda == null) return;

      final response = await Supabase.instance.client
          .from('app_dat_almacen')
          .select('id, denominacion')
          .eq('id_tienda', idTienda)
          .order('denominacion');

      if (mounted) {
        setState(() {
          _warehouses = List<Map<String, dynamic>>.from(response);
          _isLoadingWarehouses = false;
        });
      }
    } catch (e) {
      print('Error loading warehouses: $e');
      if (mounted) {
        setState(() => _isLoadingWarehouses = false);
      }
    }
  }

  Future<void> _loadSupplierReports() async {
    if (!mounted) return;
    setState(() => _isLoadingSuppliers = true);
    try {
      // Misma fuente que Tiempo real: producto × moneda → proveedor × moneda.
      // Nunca sumar CUP con USD.
      final reports = agregarProveedoresPorMoneda(_productSalesByMoneda);

      if (mounted) {
        setState(() {
          _supplierReports = reports;
          _isLoadingSuppliers = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoadingSuppliers = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error al cargar reporte de proveedores: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_tabsReady || _tabController == null) {
      return const Scaffold(
        body: Center(
          child: CircularProgressIndicator(color: AppColors.primary),
        ),
      );
    }

    final tabs = <Widget>[
      if (_canViewRealTime)
        const Tab(text: 'Tiempo Real', icon: Icon(Icons.timeline, size: 18)),
      const Tab(text: 'TPVs', icon: Icon(Icons.point_of_sale, size: 18)),
      const Tab(text: 'Proveedores', icon: Icon(Icons.inventory, size: 18)),
      const Tab(text: 'Desglose', icon: Icon(Icons.receipt_long, size: 18)),
      const Tab(text: 'Análisis', icon: Icon(Icons.analytics, size: 18)),
      const Tab(
        text: 'Paquetería',
        icon: Icon(Icons.local_shipping_outlined, size: 18),
      ),
      const Tab(text: 'Analista', icon: Icon(Icons.smart_toy, size: 18)),
      const Tab(
        text: 'Por moneda',
        icon: Icon(Icons.currency_exchange, size: 18),
      ),
    ];

    final tabViews = <Widget>[
      if (_canViewRealTime) _buildRealTimeTab(),
      _buildTPVsTab(),
      _buildSuppliersTab(),
      _buildSalesBreakdownTab(),
      _buildAnalyticsTab(),
      const PaqueteriaTab(),
      _buildAnalystGateTab(),
      _buildPorMonedaTab(),
    ];

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text(
          'Monitoreo de Ventas',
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
          const EndDrawerButton(),
          IconButton(
            icon: const Icon(Icons.support_agent, color: Colors.white),
            onPressed: () => AdminAiAssistantSheet.show(context),
            tooltip: 'Asistente IA',
          ),
          IconButton(
            icon: const Icon(Icons.refresh, color: Colors.white),
            onPressed: _loadSalesData,
            tooltip: 'Actualizar',
          ),
          Builder(
            builder: (context) => IconButton(
              icon: const Icon(Icons.menu, color: Colors.white),
              onPressed: () => Scaffold.of(context).openEndDrawer(),
              tooltip: 'Menú',
            ),
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white70,
          indicatorColor: Colors.white,
          isScrollable: true,
          tabs: tabs,
        ),
      ),
      body: (_isLoadingProducts || _isLoadingVendors)
          ? _buildLoadingState()
          : TabBarView(controller: _tabController, children: tabViews),
      endDrawer: const AdminDrawer(),
      bottomNavigationBar: AdminBottomNavigation(
        currentIndex: 1,
        onTap: _onBottomNavTap,
      ),
    );
  }

  Widget _buildLoadingState() {
    return const Center(
      child: CircularProgressIndicator(color: AppColors.primary),
    );
  }

  Widget _buildMissingExchangeRateWarning() {
    if (!_canViewGanancias) return const SizedBox.shrink();
    return Card(
      color: Colors.amber.shade50,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.warning_amber_rounded, color: Colors.orange),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Falta la tasa de cambio USD → CUP',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              'No se detectó una tasa válida para todo el período consultado. '
              'Los costos y las ganancias pueden estar incompletos. '
              'Configura la tasa extraoficial y revisa su fecha de vigencia.',
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () async {
                await Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        const SettingsScreen(openPersonalRates: true),
                  ),
                );
                if (!mounted) return;
                _loadProductSalesData();
              },
              icon: const Icon(Icons.currency_exchange),
              label: const Text('Configurar tasa extraoficial'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRealTimeTab() {
    final todaySales = _sales
        .where((sale) => sale.saleDate.day == DateTime.now().day)
        .toList();
    final totalToday = todaySales.fold(0.0, (sum, sale) => sum + sale.total);
    final salesCount = todaySales.length;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: _buildPeriodSelector(showDateBasisFilter: true)),
              const SizedBox(width: 8),
              _buildRealtimeExportButton(),
            ],
          ),
          if (_missingExchangeRate) ...[
            const SizedBox(height: 12),
            _buildMissingExchangeRateWarning(),
          ],
          const SizedBox(height: 16),
          // KPIs por moneda de venta (ingresos y, si hay permiso, ganancia).
          _buildRealTimeMetrics(_totalSales, _totalProductsSold),
          // Cobrado por divisa (otra magnitud: no es utilidad).
          _buildBloqueMonedas(),
          const SizedBox(height: 20),
          _buildProductSalesReport(),
        ],
      ),
    );
  }

  Widget _buildTPVsTab() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ✅ GESTIÓN DE TPVs
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.primary.withOpacity(0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              children: [
                Text(
                  'Gestión de TPVs',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
                SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: () =>
                            Navigator.pushNamed(context, '/tpv-management'),
                        icon: Icon(Icons.devices),
                        label: Text('TPVs y Vendedores'),
                      ),
                    ),
                    // Listas de precios por TPV (D8): solo quien las gestiona
                    // ve el acceso; el resto no debe aterrizar en una pantalla
                    // que le va a negar el paso.
                    if (DrawerMenuService.visible('/price-lists')) ...[
                      SizedBox(width: 12),
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: () =>
                              Navigator.pushNamed(context, '/price-lists'),
                          icon: Icon(Icons.price_change_outlined),
                          label: Text('Listas de precios'),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          SizedBox(height: 16),

          _buildPeriodSelector(),
          const SizedBox(height: 16),
          if (_isLoadingVendors)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: CircularProgressIndicator(color: AppColors.primary),
              ),
            )
          else if (_vendorReports.isEmpty)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text(
                  'No hay turnos de TPV para el período seleccionado',
                  style: TextStyle(color: AppColors.textSecondary),
                ),
              ),
            )
          else
            ListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _resumenesTpv.length,
              itemBuilder: (context, index) {
                final resumen = _resumenesTpv[index];
                if (!resumen.variosTurnos) {
                  return _buildVendorCard(resumen.turnos.single);
                }
                return _buildResumenUsuarioCard(resumen);
              },
            ),
        ],
      ),
    );
  }

  /// Tab «Por moneda»: responde «¿cuánto se cobró en cada divisa?».
  Widget _buildPorMonedaTab() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildPeriodSelector(),
          const SizedBox(height: 16),
          _buildPorMonedaCard(),
        ],
      ),
    );
  }

  Widget _buildPorMonedaCard() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.currency_exchange, color: AppColors.primary),
                    SizedBox(width: 8),
                    Text(
                      'Cobrado por divisa',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                // El porqué de las dos columnas de importe: son dos naturalezas
                // distintas de dinero y confundirlas es el error que este
                // reporte existe para evitar.
                const Text(
                  'El importe nativo es lo que realmente entró en esa divisa: es '
                  'exacto, pero no se puede sumar con el de otra fila. Solo el '
                  'equivalente en moneda base es dinero homogéneo y consolidable.',
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                ),
                if ((_consultaMonedas?.aclaracion ?? '').isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    _consultaMonedas!.aclaracion,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          _buildPorMonedaExportActions(
            // Con error no se exporta: la lista puede ser la del período
            // anterior y el reporte saldría con datos equivocados.
            enabled:
                !_isLoadingMonedas &&
                !_isExportingPorMoneda &&
                _monedasError == null,
          ),
          if (_isLoadingMonedas)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Center(
                child: CircularProgressIndicator(color: AppColors.primary),
              ),
            )
          else if (_monedasError != null)
            _buildPorMonedaError()
          else if (_ventasPorMoneda.isEmpty)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Center(
                child: Text(
                  'No hay pagos registrados en el período seleccionado',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.textSecondary),
                ),
              ),
            )
          else ...[
            const Divider(height: 1),
            _buildPorMonedaTable(),
            _buildPorMonedaConsolidado(null, _consultaMonedas),
          ],
        ],
      ),
    );
  }

  /// Acciones de exportación de la pestaña. Se dejan visibles aunque no haya
  /// filas: en ese caso la exportación avisa con un SnackBar en vez de generar
  /// un archivo vacío.
  Widget _buildPorMonedaExportActions({bool enabled = true}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          ElevatedButton.icon(
            onPressed: enabled ? _exportPorMonedaPdf : null,
            icon: const Icon(Icons.picture_as_pdf, size: 18),
            label: const Text('PDF'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            ),
          ),
          ElevatedButton.icon(
            onPressed: enabled ? _exportPorMonedaExcel : null,
            icon: const Icon(Icons.table_chart, size: 18),
            label: const Text('Excel'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.green,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPorMonedaError() {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          const Icon(Icons.error_outline, color: AppColors.error, size: 32),
          const SizedBox(height: 8),
          const Text(
            'No se pudo cargar el desglose por moneda',
            textAlign: TextAlign.center,
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(
            _monedasError ?? '',
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _loadVentasPorMoneda,
            icon: const Icon(Icons.refresh),
            label: const Text('Reintentar'),
          ),
        ],
      ),
    );
  }

  /// Tabla del reporte. [filas] permite reutilizarla fuera de la pestaña «Por
  /// moneda» (bloque compartido de «Tiempo Real»/«Proveedores»); por defecto pinta
  /// las filas de la pestaña, así que las llamadas existentes no cambian.
  Widget _buildPorMonedaTable([List<VentasPorMoneda>? filas]) {
    final datos = filas ?? _ventasPorMoneda;
    DataColumn header(String label, {bool numeric = false}) {
      return DataColumn(
        numeric: numeric,
        label: Text(label, style: const TextStyle(fontWeight: FontWeight.bold)),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        columnSpacing: 20,
        columns: [
          header('Moneda'),
          header('Operaciones', numeric: true),
          header('Importe nativo', numeric: true),
          header('Equivalente ${_monedaConsolidacionDe(datos)}', numeric: true),
          header('Efectivo', numeric: true),
          header('Digital', numeric: true),
          header('Tasa media', numeric: true),
        ],
        rows: datos.map(_buildPorMonedaRow).toList(),
      ),
    );
  }

  DataRow _buildPorMonedaRow(VentasPorMoneda fila) {
    return DataRow(
      cells: [
        DataCell(
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              fila.moneda,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
            ),
          ),
        ),
        DataCell(Text('${fila.operaciones}')),
        // Los importes en la divisa de la fila (nativo, efectivo y digital)
        // llevan siempre el código al lado: sin él, un 14 junto a un 45.000
        // parecen el mismo tipo de dinero y se suman por error. El equivalente
        // consolidado no lo lleva porque esa columna ya es homogénea y su
        // cabecera dice en qué divisa está.
        DataCell(Text(_formatMontoNativo(fila.importeNativo, fila.moneda))),
        DataCell(Text(_formatCurrency(_importeConsolidadoDe(fila)))),
        DataCell(Text(_formatMontoNativo(fila.efectivoNativo, fila.moneda))),
        DataCell(Text(_formatMontoNativo(fila.digitalNativo, fila.moneda))),
        DataCell(Text(_formatTasaPromedio(fila.tasaPromedio))),
      ],
    );
  }

  /// Fila de total de la tabla. Solo se totaliza la columna consolidada (ver
  /// [_totalConsolidadoEn]).
  ///
  /// [filas] existe por el bloque compartido, que tiene sus propias filas: sin
  /// él, el pie consolidaría la lista de la pestaña «Por moneda» (otro período).
  Widget _buildPorMonedaConsolidado([
    List<VentasPorMoneda>? filas,
    ConsultaVentasPorMoneda? consulta,
  ]) {
    final datos = filas ?? _ventasPorMoneda;
    final totalConsolidado = _totalConsolidadoEn(datos);
    // La etiqueta sale de las filas, no del estado del servicio: si la RPC no
    // mandó consolidación, el importe del pie es el equivalente en la base y
    // llamarlo de otra forma sería mentir sobre su divisa.
    final moneda = _monedaConsolidacionDe(datos);
    final confiable = consulta == null || consulta.totalConfiable;

    return Column(
      children: [
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  confiable
                      ? 'Consolidado en $moneda'
                      : 'Consolidado incompleto en $moneda',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              Text(
                // Ya está en la divisa de la etiqueta: se formatea el número,
                // no se convierte (ver [_importeConsolidadoDe]).
                _formatCurrency(totalConsolidado),
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  color: AppColors.primary,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Importe en su divisa nativa: **siempre** con el código, porque esa columna
  /// no es sumable verticalmente. El número se formatea con el helper de la
  /// pantalla para que el estilo coincida con el resto de la vista.
  ///
  /// No pasa por `MonedaConsolidacionService`: el importe nativo **no** es CUP
  /// por construcción —es lo que se cobró en `moneda`— y convertirlo inventaría
  /// un dinero que nadie cobró en esa divisa.
  String _formatMontoNativo(double value, String moneda) =>
      '${_formatCurrency(value)} $moneda';

  /// Tasa media ponderada del período (`base / nativo`). `0` significa que la
  /// RPC no pudo calcularla (divisa sin importe): se muestra «—» en vez de un
  /// cero que parecería una tasa real.
  String _formatTasaPromedio(double tasa) =>
      tasa > 0 ? tasa.toStringAsFixed(2) : '—';

  /// Divisa en la que la RPC consolidó [filas].
  ///
  /// La manda el **dato**, no el estado del servicio: si la RPC es antigua y no
  /// trae `moneda_consolidacion` (todas las filas vacías), la columna sigue
  /// siendo el equivalente en la base y así se etiqueta. Cuando llega, la
  /// etiqueta sale de la propia respuesta, que es la que explica los importes.
  String _monedaConsolidacionDe(List<VentasPorMoneda> filas) {
    for (final fila in filas) {
      final moneda = fila.monedaConsolidacion.trim();
      if (moneda.isNotEmpty) return moneda;
    }
    return _monedaBase;
  }

  /// Importe consolidable de una fila.
  ///
  /// `importeConsolidado` **ya viene convertido** por la RPC a la moneda de
  /// consolidación —y, en la fila de esa misma divisa, es el importe nativo
  /// exacto—, así que no puede pasar por
  /// `MonedaConsolidacionService.formatear`: volvería a multiplicar por la tasa.
  /// Cuando la RPC no manda consolidación (respuesta antigua) se cae a
  /// `importeBase`, que es el equivalente en moneda base de siempre.
  double _importeConsolidadoDe(VentasPorMoneda fila) =>
      fila.monedaConsolidacion.trim().isEmpty
      ? fila.importeBase
      : fila.importeConsolidado;

  /// Único total legítimo del reporte: suma la columna consolidada, que la RPC
  /// ya dejó en una sola divisa. No se totalizan operaciones —una venta con pago
  /// mixto cuenta en dos divisas— ni importes nativos, que no son homogéneos.
  double _totalConsolidadoEn(List<VentasPorMoneda> filas) => filas.fold<double>(
    0.0,
    (suma, fila) => suma + _importeConsolidadoDe(fila),
  );

  // ---------------------------------------------------------------------------
  // Exportación de «Por moneda» (PDF / Excel).
  //
  // Ambas exportaciones consumen las mismas cabeceras y las mismas filas que la
  // tabla en pantalla, para que no puedan divergir de ella.
  // ---------------------------------------------------------------------------

  /// Encabezado de la tabla, en su orden exacto de columnas.
  ///
  /// Recibe las filas porque la divisa de la columna consolidada la dicta la
  /// respuesta: con una RPC antigua —sin `moneda_consolidacion`— la columna
  /// vuelve a ser el equivalente en la base y así se rotula.
  List<String> _porMonedaExportHeadersPara(List<VentasPorMoneda> filas) => [
    'Moneda',
    'Operaciones',
    'Importe nativo',
    'Equivalente ${_monedaConsolidacionDe(filas)}',
    'Efectivo',
    'Digital',
    'Tasa media',
  ];

  /// Número de columnas de la tabla; lo usa la fila de total para rellenar con
  /// guiones las que no son sumables.
  static const int _porMonedaColumnCount = 7;

  /// Posición de la columna consolidada: la única de dinero homogénea y, por
  /// tanto, la única que se puede totalizar.
  static const int _porMonedaConsolidadoColumnIndex = 3;

  /// Filas de la tabla ya formateadas, en el orden de
  /// [_porMonedaExportHeadersPara].
  ///
  /// Los importes nativos (nativo, efectivo y digital) llevan **siempre** su
  /// código de divisa: no son homogéneos entre filas y no se suman. El
  /// equivalente consolidado va sin código porque su columna sí lo es.
  ///
  /// [filas] permite reutilizarla con las del bloque «Por moneda (cobrado)» de
  /// «Tiempo Real»/«Proveedores»; por defecto usa las de la pestaña, así que las
  /// exportaciones de la pestaña no cambian.
  List<List<String>> _porMonedaExportRows([List<VentasPorMoneda>? filas]) =>
      (filas ?? _ventasPorMoneda)
          .map(
            (fila) => <String>[
              fila.moneda,
              '${fila.operaciones}',
              _formatMontoNativo(fila.importeNativo, fila.moneda),
              _formatCurrency(_importeConsolidadoDe(fila)),
              _formatMontoNativo(fila.efectivoNativo, fila.moneda),
              _formatMontoNativo(fila.digitalNativo, fila.moneda),
              _formatTasaPromedio(fila.tasaPromedio),
            ],
          )
          .toList();

  /// Total del reporte sobre la lista visible: suma la columna consolidada, que
  /// la RPC ya dejó en una sola divisa (ver [_importeConsolidadoDe]). La fila de
  /// la divisa de consolidación participa como una más (no se separa). No se
  /// totalizan operaciones —una venta con pago mixto cuenta en dos divisas— ni
  /// importes nativos, que no son homogéneos.
  double get _totalConsolidado => _totalConsolidadoEn(_ventasPorMoneda);

  /// Aclaración de la v2 (cohorte e incompletitud). Vacía en la v1.
  String _sufijoContratoMonedas(ConsultaVentasPorMoneda? consulta) {
    final texto = consulta?.aclaracion ?? '';
    if (texto.isEmpty) return '';
    return ' $texto';
  }

  /// Fila de total: solo la columna del consolidado lleva importe. Las demás
  /// quedan con guion porque no son sumables (ver [_totalConsolidado]).
  List<String> _porMonedaTotalRow([
    List<VentasPorMoneda>? filas,
    ConsultaVentasPorMoneda? consulta,
  ]) {
    final datos = filas ?? _ventasPorMoneda;
    final celdas = List<String>.filled(_porMonedaColumnCount, '-');
    final confiable = consulta == null || consulta.totalConfiable;
    final moneda = _monedaConsolidacionDe(datos);
    celdas[0] = confiable
        ? 'Consolidado en $moneda'
        : 'Consolidado incompleto en $moneda';
    celdas[_porMonedaConsolidadoColumnIndex] = _formatCurrency(
      _totalConsolidadoEn(datos),
    );
    return celdas;
  }

  /// Filas del bloque «Por moneda (cobrado)» para las exportaciones de
  /// «Tiempo Real» y «Proveedores».
  ///
  /// Usa la misma fuente y la misma regla que el bloque visible: la RPC de pagos
  /// por divisa y, como mínimo, dos divisas. Se reaprovecha el `Future` que ya
  /// tiene el bloque y solo se pide si nadie lo había pedido todavía (exportar
  /// sin haber pintado la pestaña). Devuelve lista vacía cuando no hay nada que
  /// enseñar —cargando, error o una sola divisa—, que es lo que hace que la
  /// exportación salga **exactamente** como antes.
  Future<List<VentasPorMoneda>> _porMonedaCobradoParaExport() async {
    final future =
        _monedasCompartidasFuture ?? _fetchVentasPorMonedaCompartidas();
    final filas = await future;
    if (filas == null || filas.length < 2) return const <VentasPorMoneda>[];
    return filas;
  }

  /// Cabecera del bloque en las exportaciones: una sola definición para las dos
  /// pestañas, para que no puedan divergir de la de la pantalla.
  String get _porMonedaCobradoTitulo => 'Por moneda (cobrado)';

  /// Aclaración del bloque en las exportaciones: «cobrado» mide pagos, no
  /// facturación, y sus importes nativos no se suman entre filas. La divisa que
  /// se nombra es la de la propia respuesta, que es la que explica el pie.
  String _porMonedaCobradoNota(List<VentasPorMoneda> filas) =>
      'Lo cobrado por divisa según los pagos. No es lo facturado y no se '
      'compara con el total de ventas: los importes nativos llevan su divisa y '
      'no se suman entre filas; solo el equivalente en '
      '${_monedaConsolidacionDe(filas)} es consolidable.'
      '${_sufijoContratoMonedas(_consultaMonedasCompartida)}';

  /// Bloque «Por moneda (cobrado)» en PDF, con las mismas columnas, los mismos
  /// importes y el mismo pie consolidado que la tabla en pantalla.
  ///
  /// Devuelve lista vacía si no hay datos, y entonces la exportación sale
  /// exactamente como antes. Todas las celdas pasan por [_porMonedaPdfSafe]
  /// porque la raya de «tasa no calculada» no existe en Latin-1 —la codificación
  /// de Helvetica— y rompería `pdf.save()`.
  List<pw.Widget> _porMonedaPdfBlock(List<VentasPorMoneda> filas) {
    if (filas.length < 2) return const <pw.Widget>[];

    final headers = _porMonedaExportHeadersPara(filas);
    final rows = _porMonedaExportRows(filas);
    final total = _porMonedaTotalRow(filas, _consultaMonedasCompartida);

    return [
      pw.SizedBox(height: 18),
      pw.Text(
        _porMonedaCobradoTitulo,
        style: pw.TextStyle(
          fontSize: 14,
          fontWeight: pw.FontWeight.bold,
          color: PdfColor.fromHex('#0F172A'),
        ),
      ),
      pw.SizedBox(height: 4),
      pw.Text(
        _porMonedaCobradoNota(filas),
        style: pw.TextStyle(fontSize: 9, color: PdfColor.fromHex('#475569')),
      ),
      pw.SizedBox(height: 8),
      pw.Table(
        border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.8),
        columnWidths: {
          0: const pw.FlexColumnWidth(1.2),
          1: const pw.FlexColumnWidth(1.1),
          2: const pw.FlexColumnWidth(1.6),
          3: const pw.FlexColumnWidth(1.6),
          4: const pw.FlexColumnWidth(1.5),
          5: const pw.FlexColumnWidth(1.5),
          6: const pw.FlexColumnWidth(1.1),
        },
        children: [
          pw.TableRow(
            decoration: pw.BoxDecoration(color: PdfColor.fromHex('#F1F5F9')),
            children: headers.map(_pdfHeaderCell).toList(),
          ),
          ...rows.map(
            (fila) => pw.TableRow(
              children: fila
                  .map((celda) => _pdfBodyCell(_porMonedaPdfSafe(celda)))
                  .toList(),
            ),
          ),
          pw.TableRow(
            decoration: pw.BoxDecoration(color: PdfColor.fromHex('#E2E8F0')),
            children: total
                .map(
                  (celda) =>
                      _pdfBodyCell(_porMonedaPdfSafe(celda), isBold: true),
                )
                .toList(),
          ),
        ],
      ),
    ];
  }

  /// Mismo bloque que [_porMonedaPdfBlock], pero como filas de Excel. Deja la
  /// columna consolidada como número —es la única sumable— y el resto como
  /// texto, igual que la exportación de la pestaña.
  void _porMonedaExcelBlock(excel.Sheet sheet, List<VentasPorMoneda> filas) {
    if (filas.length < 2) return;

    final rows = _porMonedaExportRows(filas);
    sheet.appendRow([]);
    sheet.appendRow([excel.TextCellValue(_porMonedaCobradoTitulo)]);
    sheet.appendRow([excel.TextCellValue(_porMonedaCobradoNota(filas))]);
    sheet.appendRow(
      _porMonedaExportHeadersPara(
        filas,
      ).map((h) => excel.TextCellValue(h)).toList(),
    );
    for (var i = 0; i < rows.length; i++) {
      sheet.appendRow(
        _porMonedaExcelRow(rows[i], _importeConsolidadoDe(filas[i])),
      );
    }
    sheet.appendRow(
      _porMonedaExcelRow(
        _porMonedaTotalRow(filas, _consultaMonedasCompartida),
        _totalConsolidadoEn(filas),
      ),
    );
  }

  /// Helvetica —la fuente por defecto del PDF— solo codifica Latin-1 y
  /// `latin1.encode` falla con la raya de «tasa no calculada»: se degrada a
  /// guion para no romper la generación del archivo.
  String _porMonedaPdfSafe(String text) => text.replaceAll('—', '-');

  void _showPorMonedaSinDatos() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('No hay datos por moneda para exportar'),
        backgroundColor: AppColors.warning,
      ),
    );
  }

  Future<void> _exportPorMonedaPdf() async {
    if (_ventasPorMoneda.isEmpty) {
      _showPorMonedaSinDatos();
      return;
    }

    setState(() => _isExportingPorMoneda = true);
    try {
      final storeId = await UserPreferencesService().getIdTienda();
      Map<String, dynamic>? storeData;
      if (storeId != null) {
        storeData = await Supabase.instance.client
            .from('app_dat_tienda')
            .select('denominacion, direccion, ubicacion, phone, imagen_url')
            .eq('id', storeId)
            .maybeSingle();
      }

      final storeName = storeData?['denominacion'] as String? ?? 'Inventtia';
      final storeAddress = storeData?['direccion'] as String? ?? '';
      final storeLocation = storeData?['ubicacion'] as String? ?? '';
      final storePhone = storeData?['phone'] as String? ?? '';
      final logoBytes = await _downloadImageBytes(
        storeData?['imagen_url'] as String?,
      );

      final dateLabel = _formatDateRangeLabel();
      final headers = _porMonedaExportHeadersPara(_ventasPorMoneda);
      final rows = _porMonedaExportRows();

      final pdf = pw.Document();
      pdf.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4.landscape,
          margin: const pw.EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          build: (pw.Context context) => [
            _buildPdfHeader(
              logoBytes: logoBytes,
              storeName: storeName,
              storeAddress: storeAddress,
              storeLocation: storeLocation,
              storePhone: storePhone,
              dateLabel: dateLabel,
              reportTitle: 'Ventas por moneda',
            ),
            pw.SizedBox(height: 16),
            pw.Text(
              'Cobrado por divisa',
              style: pw.TextStyle(
                fontSize: 16,
                fontWeight: pw.FontWeight.bold,
                color: PdfColor.fromHex('#0F172A'),
              ),
            ),
            pw.SizedBox(height: 4),
            pw.Text(
              'Los importes nativos llevan su divisa y no se suman entre filas: '
              'solo el equivalente en '
              '${_monedaConsolidacionDe(_ventasPorMoneda)} es consolidable.'
              '${_sufijoContratoMonedas(_consultaMonedas)}',
              style: pw.TextStyle(
                fontSize: 9,
                color: PdfColor.fromHex('#475569'),
              ),
            ),
            if (_selectedWarehouseId != null) ...[
              pw.SizedBox(height: 6),
              pw.Text(
                'Almacén: $_selectedWarehouseName',
                style: pw.TextStyle(
                  fontSize: 10,
                  color: PdfColor.fromHex('#475569'),
                  fontStyle: pw.FontStyle.italic,
                ),
              ),
            ],
            pw.SizedBox(height: 12),
            pw.Table(
              border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.8),
              columnWidths: {
                0: const pw.FlexColumnWidth(1.2),
                1: const pw.FlexColumnWidth(1.1),
                2: const pw.FlexColumnWidth(1.6),
                3: const pw.FlexColumnWidth(1.6),
                4: const pw.FlexColumnWidth(1.5),
                5: const pw.FlexColumnWidth(1.5),
                6: const pw.FlexColumnWidth(1.1),
              },
              children: [
                pw.TableRow(
                  decoration: pw.BoxDecoration(
                    color: PdfColor.fromHex('#F1F5F9'),
                  ),
                  children: headers.map(_pdfHeaderCell).toList(),
                ),
                ...rows.map(
                  (fila) => pw.TableRow(
                    children: fila
                        .map((celda) => _pdfBodyCell(_porMonedaPdfSafe(celda)))
                        .toList(),
                  ),
                ),
                pw.TableRow(
                  decoration: pw.BoxDecoration(
                    color: PdfColor.fromHex('#E2E8F0'),
                  ),
                  children: _porMonedaTotalRow(null, _consultaMonedas)
                      .map(
                        (celda) => _pdfBodyCell(
                          _porMonedaPdfSafe(celda),
                          isBold: true,
                        ),
                      )
                      .toList(),
                ),
              ],
            ),
          ],
        ),
      );

      final bytes = await pdf.save();
      final fileName =
          'Ventas_Por_Moneda_${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}.pdf';

      if (kIsWeb) {
        await Printing.sharePdf(bytes: bytes, filename: fileName);
      } else {
        final output = await getTemporaryDirectory();
        final file = File('${output.path}/$fileName');
        await file.writeAsBytes(bytes);

        await Share.shareXFiles([
          XFile(file.path, mimeType: 'application/pdf'),
        ], text: 'Ventas por moneda · $dateLabel');
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('PDF generado correctamente'),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al generar PDF: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isExportingPorMoneda = false);
    }
  }

  /// Convierte una fila de la tabla en celdas de Excel. La columna consolidada se
  /// escribe como número (es la única homogénea y sumable); el resto va como
  /// texto porque incluye su divisa o un guion.
  List<excel.CellValue> _porMonedaExcelRow(
    List<String> celdas,
    double consolidado,
  ) {
    return [
      for (var c = 0; c < celdas.length; c++)
        if (c == _porMonedaConsolidadoColumnIndex)
          excel.DoubleCellValue(consolidado)
        else
          excel.TextCellValue(celdas[c]),
    ];
  }

  Future<void> _exportPorMonedaExcel() async {
    if (_ventasPorMoneda.isEmpty) {
      _showPorMonedaSinDatos();
      return;
    }

    setState(() => _isExportingPorMoneda = true);
    try {
      final workbook = excel.Excel.createExcel();
      workbook.delete('Sheet1');
      final sheet = workbook['Ventas por moneda'];

      sheet.appendRow([excel.TextCellValue('Ventas por moneda')]);
      sheet.appendRow([
        excel.TextCellValue('Período'),
        excel.TextCellValue(_formatDateRangeLabel()),
      ]);
      final aclaracion = _consultaMonedas?.aclaracion ?? '';
      if (aclaracion.isNotEmpty) {
        sheet.appendRow([excel.TextCellValue(aclaracion)]);
      }
      if (_selectedWarehouseId != null) {
        sheet.appendRow([
          excel.TextCellValue('Almacén'),
          excel.TextCellValue(_selectedWarehouseName ?? ''),
        ]);
      }
      sheet.appendRow([]);

      final headers = _porMonedaExportHeadersPara(_ventasPorMoneda);
      final rows = _porMonedaExportRows();
      final totalConsolidado = _totalConsolidado;

      sheet.appendRow(headers.map((h) => excel.TextCellValue(h)).toList());
      for (var i = 0; i < rows.length; i++) {
        sheet.appendRow(
          _porMonedaExcelRow(
            rows[i],
            _importeConsolidadoDe(_ventasPorMoneda[i]),
          ),
        );
      }
      sheet.appendRow(
        _porMonedaExcelRow(
          _porMonedaTotalRow(null, _consultaMonedas),
          totalConsolidado,
        ),
      );

      final bytes = workbook.encode();
      if (bytes == null) throw Exception('No se pudo generar el archivo Excel');
      final fileName =
          'Ventas_Por_Moneda_${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}.xlsx';
      const mime =
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';

      if (kIsWeb) {
        web_download.downloadFileWeb(Uint8List.fromList(bytes), fileName, mime);
      } else {
        final output = await getApplicationDocumentsDirectory();
        final file = File('${output.path}/$fileName');
        await file.writeAsBytes(bytes);

        await Share.shareXFiles([
          XFile(file.path, mimeType: mime),
        ], text: 'Ventas por moneda · ${_formatDateRangeLabel()}');
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Excel generado correctamente'),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al exportar Excel: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isExportingPorMoneda = false);
    }
  }

  Widget _buildWarehouseFilter() {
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
          Row(
            children: [
              const Icon(Icons.warehouse, color: AppColors.primary),
              const SizedBox(width: 12),
              const Text(
                'Almacén: ',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              Expanded(
                child: _isLoadingWarehouses
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : DropdownButton<int?>(
                        isExpanded: true,
                        value: _selectedWarehouseId,
                        underline: const SizedBox(),
                        items: [
                          DropdownMenuItem<int?>(
                            value: null,
                            child: const Text('Todos los almacenes'),
                          ),
                          ..._warehouses.map((warehouse) {
                            return DropdownMenuItem<int?>(
                              value: warehouse['id'] as int?,
                              child: Text(
                                warehouse['denominacion'] as String? ??
                                    'Sin nombre',
                                overflow: TextOverflow.ellipsis,
                              ),
                            );
                          }).toList(),
                        ],
                        onChanged: (value) {
                          setState(() {
                            _selectedWarehouseId = value;
                            _selectedWarehouseName = value != null
                                ? _warehouses.firstWhere(
                                    (w) => w['id'] == value,
                                    orElse: () => {
                                      'denominacion': 'Desconocido',
                                    },
                                  )['denominacion']
                                : null;
                          });
                          // Recargar productos (encadena _loadSupplierReports internamente)
                          _loadProductSalesData();
                        },
                      ),
              ),
            ],
          ),
          if (_selectedWarehouseId != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Filtrado por: $_selectedWarehouseName',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSuppliersTab() {
    final totalesProveedor = _totalesPorMoneda.isNotEmpty
        ? _totalesPorMoneda
        : agregarTotalesPorMoneda([
            for (final r in _supplierReports)
              ProductSalesReportPorMoneda(
                idTienda: 0,
                idProducto: 0,
                nombreProducto: '',
                idProveedor: r.idProveedor,
                nombreProveedor: r.nombreProveedor,
                moneda: r.moneda,
                precioVentaNativo: 0,
                precioCostoUsd: 0,
                precioCostoNativo: 0,
                totalVendido: r.cantidadProductos,
                equivUnidadesBase: r.cantidadProductos,
                ingresosNativos: r.totalVentas,
                costoNativo: r.utilidadDisponible ? r.totalCosto : null,
                gananciaNativa: r.utilidadDisponible ? r.totalGanancia : null,
                utilidadDisponible: r.utilidadDisponible,
              ),
          ]);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildPeriodSelector(),
          const SizedBox(height: 12),
          _buildWarehouseFilter(),
          const SizedBox(height: 16),

          // KPIs por moneda (misma regla que Tiempo real: no mezclar).
          _buildRealTimeMetrics(_totalSales, _totalProductsSold),
          const SizedBox(height: 16),

          // Botón "Crear liquidación" del Fondo de Inversión (solo Dueño)
          FutureBuilder<bool>(
            future: PermissionsService().canViewGanancias(),
            builder: (context, snapshot) {
              if (snapshot.data != true) {
                return const SizedBox.shrink();
              }
              return Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      final liquidada = await Navigator.pushNamed<Object?>(
                        context,
                        '/fondo-inversion/liquidacion',
                        arguments: {
                          'desde': _startDate,
                          'hasta': _endDate,
                          'totalesPorMoneda': _totalesPorMoneda,
                          'mostrarSelectorFechas': false,
                        },
                      );
                      if (liquidada == true && mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Liquidación creada correctamente'),
                            backgroundColor: AppColors.success,
                          ),
                        );
                        await _loadSupplierReports();
                      }
                    },
                    icon: const Icon(Icons.savings_outlined),
                    label: const Text('Crear liquidación'),
                  ),
                ),
              );
            },
          ),

          _isLoadingSuppliers
              ? const Padding(
                  padding: EdgeInsets.all(32),
                  child: Center(
                    child: CircularProgressIndicator(color: AppColors.primary),
                  ),
                )
              : _supplierReports.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(32),
                  child: Center(
                    child: Text(
                      'No hay datos de proveedores para el período',
                      style: TextStyle(color: AppColors.textSecondary),
                    ),
                  ),
                )
              : Card(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: DataTable(
                      columns: [
                        const DataColumn(
                          label: Text(
                            'Proveedor',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ),
                        const DataColumn(
                          label: Text(
                            'Moneda',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ),
                        const DataColumn(
                          label: Text(
                            'Ventas',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ),
                        if (_canViewGanancias) ...const [
                          DataColumn(
                            label: Text(
                              'Costo',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                          DataColumn(
                            label: Text(
                              'Ganancia',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                        ],
                        const DataColumn(
                          label: Text(
                            'Acciones',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ),
                      ],
                      rows: [
                        ..._supplierReports.map((report) {
                          final sinUtilidad = !report.utilidadDisponible;
                          return DataRow(
                            cells: [
                              DataCell(Text(report.nombreProveedor)),
                              DataCell(
                                Text(
                                  report.moneda,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.primary,
                                  ),
                                ),
                              ),
                              DataCell(
                                Text(
                                  _formatearNativo(
                                    report.totalVentas,
                                    report.moneda,
                                  ),
                                  style: const TextStyle(
                                    color: AppColors.success,
                                  ),
                                ),
                              ),
                              if (_canViewGanancias) ...[
                                DataCell(
                                  Text(
                                    sinUtilidad
                                        ? '—'
                                        : _formatearNativo(
                                            report.totalCosto,
                                            report.moneda,
                                          ),
                                    style: TextStyle(
                                      color: sinUtilidad
                                          ? Colors.grey
                                          : AppColors.warning,
                                    ),
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    sinUtilidad
                                        ? '—'
                                        : _formatearNativo(
                                            report.totalGanancia,
                                            report.moneda,
                                          ),
                                    style: TextStyle(
                                      color: sinUtilidad
                                          ? Colors.grey
                                          : AppColors.primary,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ],
                              DataCell(
                                ElevatedButton.icon(
                                  onPressed: () =>
                                      _showSupplierDetailDialog(report),
                                  icon: const Icon(
                                    Icons.info_outline,
                                    size: 16,
                                  ),
                                  label: const Text('Detalles'),
                                  style: ElevatedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 8,
                                    ),
                                    backgroundColor: AppColors.primary,
                                    foregroundColor: Colors.white,
                                  ),
                                ),
                              ),
                            ],
                          );
                        }),
                        for (final t in totalesProveedor)
                          DataRow(
                            color: WidgetStateProperty.all(
                              AppColors.primary.withValues(alpha: 0.08),
                            ),
                            cells: [
                              DataCell(
                                Text(
                                  'TOTAL ${t.moneda}',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 16,
                                    color: AppColors.primary,
                                  ),
                                ),
                              ),
                              DataCell(
                                Text(
                                  t.moneda,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              DataCell(
                                Text(
                                  _formatearNativo(t.ingresos, t.moneda),
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 16,
                                    color: AppColors.success,
                                  ),
                                ),
                              ),
                              if (_canViewGanancias) ...[
                                DataCell(
                                  Text(
                                    t.utilidadCompleta
                                        ? _formatearNativo(t.costo, t.moneda)
                                        : '—',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 16,
                                      color: AppColors.warning,
                                    ),
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    t.utilidadCompleta
                                        ? _formatearNativo(t.ganancia, t.moneda)
                                        : '—',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 16,
                                      color: (t.ganancia ?? 0) >= 0
                                          ? AppColors.success
                                          : AppColors.error,
                                    ),
                                  ),
                                ),
                              ],
                              const DataCell(Text('')),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
          // Cobrado por divisa (magnitud distinta a la utilidad de venta).
          _buildBloqueMonedas(),
        ],
      ),
    );
  }

  Widget _buildSalesBreakdownTab() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildPeriodSelector(),
          const SizedBox(height: 16),
          if (_salesBreakdownFuture != null)
            FutureBuilder<Map<String, dynamic>>(
              future: _salesBreakdownFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(
                    child: Padding(
                      padding: EdgeInsets.all(32),
                      child: CircularProgressIndicator(
                        color: AppColors.primary,
                      ),
                    ),
                  );
                }
                if (snapshot.hasError) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Text(
                        'Error al cargar el desglose: ${snapshot.error}',
                        style: const TextStyle(color: AppColors.error),
                      ),
                    ),
                  );
                }

                final data = snapshot.data;
                if (data == null) {
                  return const Center(child: Text('No hay datos disponibles.'));
                }

                final completas = (data['ordenes_completas'] as List?) ?? [];
                final incompletas =
                    (data['ordenes_incompletas'] as List?) ?? [];

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildBreakdownSummaryCard(completas, incompletas),
                    const SizedBox(height: 16),
                    if (incompletas.isNotEmpty)
                      _buildIncompleteOrdersSection(incompletas),
                    const SizedBox(height: 16),
                    if (completas.isNotEmpty)
                      _buildCompleteOrdersSection(completas),
                  ],
                );
              },
            ),
        ],
      ),
    );
  }

  Future<Map<String, dynamic>> _fetchSalesBreakdown() async {
    final idTienda = await UserPreferencesService().getIdTienda();
    if (idTienda == null) throw Exception('No hay tienda seleccionada');

    return SalesService.getReporteOrdenesJson(
      idTienda: idTienda,
      desde: _startDate,
      hasta: _endDate,
    );
  }

  Widget _buildBreakdownSummaryCard(List completas, List incompletas) {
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
          const Text(
            'Resumen de Auditoría',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: Column(
                  children: [
                    const Text(
                      'Órdenes Completas',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${completas.length}',
                      style: const TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                        color: AppColors.success,
                      ),
                    ),
                  ],
                ),
              ),
              Container(width: 1, height: 40, color: AppColors.border),
              Expanded(
                child: Column(
                  children: [
                    const Text(
                      'Órdenes Incompletas',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${incompletas.length}',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                        color: incompletas.isNotEmpty
                            ? AppColors.error
                            : AppColors.success,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (incompletas.isNotEmpty) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.error.withOpacity(0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.error.withOpacity(0.3)),
              ),
              child: Row(
                children: const [
                  Icon(Icons.warning_amber_rounded, color: AppColors.error),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Existen órdenes incompletas en el período seleccionado. Verifique si falta extracción de inventario, pago u operación de venta.',
                      style: TextStyle(color: AppColors.error, fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildIncompleteOrdersSection(List incompletas) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppColors.error.withOpacity(0.5)),
      ),
      child: ExpansionTile(
        title: const Text(
          'Órdenes Incompletas (Auditoría Detallada)',
          style: TextStyle(fontWeight: FontWeight.bold, color: AppColors.error),
        ),
        subtitle: Text('${incompletas.length} órdenes requieren revisión'),
        initiallyExpanded: true,
        children: [
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: incompletas.length,
            separatorBuilder: (context, index) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final orden = incompletas[index];
              final total = orden['total_operacion'] ?? 0.0;
              final venta = orden['venta'] as Map?;
              final razonesList =
                  (orden['razones_incompletitud'] as List?) ?? [];
              final razon = razonesList.isNotEmpty
                  ? razonesList.join(', ')
                  : 'Desconocida';
              final fecha = orden['created_at'] != null
                  ? DateFormat(
                      'dd/MM/yy HH:mm',
                    ).format(DateTime.parse(orden['created_at']))
                  : '';
              final vendedor = orden['vendedor'] != null
                  ? orden['vendedor']['nombre_completo']
                  : 'N/A';

              final tieneItemsSinInventario = razonesList.contains(
                'SIN_INVENTARIO_EN_ITEMS',
              );
              final items = (orden['items'] as List?) ?? [];
              final itemsSinInv = items
                  .where((it) => (it as Map)['inventario'] == null)
                  .toList();

              return ExpansionTile(
                leading: CircleAvatar(
                  backgroundColor: AppColors.error.withOpacity(0.1),
                  child: const Icon(
                    Icons.error_outline,
                    color: AppColors.error,
                    size: 20,
                  ),
                ),
                title: Text(
                  'Orden #${orden['id_operacion'] ?? ''} - ${venta != null ? venta['tpv_nombre'] : 'Sin TPV'}',
                ),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Falta: $razon',
                      style: const TextStyle(
                        color: AppColors.error,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    Text(
                      '$fecha • Vendedor: $vendedor',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
                trailing: Text(
                  _etiquetaTotalOrden(orden, total),
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
                children: [
                  _buildOrderDetailsContent(orden),
                  if (tieneItemsSinInventario && itemsSinInv.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      child: SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          onPressed: () => _reinyectarInventarioOrden(orden),
                          icon: const Icon(Icons.healing, size: 18),
                          label: Text(
                            'Reinyectar inventario (${itemsSinInv.length} items)',
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.warning,
                            foregroundColor: Colors.white,
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildCompleteOrdersSection(List completas) {
    final limited = completas.take(100).toList(); // Limitar a 100
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.border),
      ),
      child: ExpansionTile(
        title: const Text(
          'Órdenes Completas (Auditoría Detallada)',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        subtitle: Text('${completas.length} órdenes procesadas correctamente'),
        children: [
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: limited.length,
            separatorBuilder: (context, index) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final orden = limited[index];
              final total = orden['total_operacion'] ?? 0.0;
              final venta = orden['venta'] as Map?;
              final items = orden['items'] as List? ?? [];
              final pagos = orden['pagos'] as List? ?? [];
              final fecha = orden['created_at'] != null
                  ? DateFormat(
                      'dd/MM/yy HH:mm',
                    ).format(DateTime.parse(orden['created_at']))
                  : '';
              final vendedor = orden['vendedor'] != null
                  ? orden['vendedor']['nombre_completo']
                  : 'N/A';

              return ExpansionTile(
                title: Text(
                  'Orden #${orden['id_operacion'] ?? ''} - ${venta != null ? venta['tpv_nombre'] : 'Sin TPV'}',
                ),
                subtitle: Text(
                  '$fecha • Vendedor: $vendedor',
                  style: const TextStyle(fontSize: 12),
                ),
                trailing: Text(
                  _etiquetaTotalOrden(orden, total),
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    color: AppColors.success,
                    fontSize: 14,
                  ),
                ),
                children: [_buildOrderDetailsContent(orden)],
              );
            },
          ),
          if (completas.length > 100)
            Padding(
              padding: const EdgeInsets.all(16.0),
              child: Text(
                'Mostrando las primeras 100 de ${completas.length} órdenes.',
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 12,
                ),
                textAlign: TextAlign.center,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildOrderDetailsContent(Map orden) {
    final venta = orden['venta'] as Map?;
    final items = orden['items'] as List? ?? [];
    final pagos = orden['pagos'] as List? ?? [];

    // ¿La orden mezcla divisas? Solo entonces se escribe el código junto al
    // importe de cada pago: con una sola divisa el desglose debe verse igual que
    // siempre. Se decide por número de divisas, nunca por cuál sea el código.
    final mostrarDivisaEnPagos =
        pagos.map((p) => _monedaDePago((p as Map)['moneda'])).toSet().length >
        1;

    return Container(
      padding: const EdgeInsets.all(16),
      color: AppColors.background,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // INFO DE LA VENTA Y CLIENTE
          if (venta != null) ...[
            Row(
              children: [
                const Icon(
                  Icons.person_outline,
                  size: 16,
                  color: AppColors.primary,
                ),
                const SizedBox(width: 8),
                Text(
                  'Cliente: ${venta['cliente_nombre'] ?? 'General'}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: (venta['es_pagada'] == true)
                        ? AppColors.success.withOpacity(0.1)
                        : AppColors.warning.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    (venta['es_pagada'] == true) ? 'PAGADA' : 'NO PAGADA',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: (venta['es_pagada'] == true)
                          ? AppColors.success
                          : AppColors.warning,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
          ] else ...[
            const Row(
              children: [
                Icon(
                  Icons.warning_amber_rounded,
                  size: 16,
                  color: AppColors.warning,
                ),
                SizedBox(width: 8),
                Text(
                  'Sin registro de operación de venta',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                    color: AppColors.warning,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
          ],

          // PAGOS
          if (pagos.isNotEmpty) ...[
            const Text(
              '💰 Pagos Registrados:',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 6),
            ...pagos.map((p) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 4.0, left: 8.0),
                child: Row(
                  children: [
                    Icon(
                      p['es_efectivo'] == true
                          ? Icons.money
                          : Icons.credit_card,
                      size: 14,
                      color: Colors.grey[600],
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${p['medio_pago'] ?? 'Pago'} - Ref: ${p['referencia_pago'] ?? 'N/A'}',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    Text(
                      _formatMontoPagoDesglose(
                        p,
                        mostrarDivisa: mostrarDivisaEnPagos,
                      ),
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              );
            }).toList(),
            const SizedBox(height: 12),
          ] else ...[
            const Text(
              '💰 Pagos Registrados: Ninguno',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 12,
                color: AppColors.warning,
              ),
            ),
            const SizedBox(height: 12),
          ],

          // ITEMS Y AUDITORIA DE INVENTARIO
          const Text(
            '📦 Items y Extracción de Inventario:',
            style: TextStyle(
              fontWeight: FontWeight.w600,
              fontSize: 12,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          if (items.isEmpty)
            const Text(
              'No hay items en esta orden.',
              style: TextStyle(
                color: AppColors.warning,
                fontStyle: FontStyle.italic,
              ),
            ),
          ...items.map((item) {
            final inv = item['inventario'] as Map?;
            return Card(
              margin: const EdgeInsets.only(bottom: 8.0),
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
                side: BorderSide(color: AppColors.border.withOpacity(0.5)),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${_formatCantidadDecimal(item['cantidad'])}x ',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        Expanded(
                          child: Text(
                            '${item['producto_nombre'] ?? 'Producto'}',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              _etiquetaImporteLinea(item),
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              '${_etiquetaPrecioLinea(item)} c/u',
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 10,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    if (inv != null) ...[
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 6.0),
                        child: Divider(height: 1),
                      ),
                      Row(
                        children: [
                          const Icon(
                            Icons.inventory_2_outlined,
                            size: 14,
                            color: AppColors.info,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            'Inventario (ID: ${inv['id_inventario']}):',
                            style: const TextStyle(
                              fontSize: 11,
                              color: AppColors.textSecondary,
                            ),
                          ),
                          const Spacer(),
                          Text(
                            '${inv['cantidad_inicial']} ',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.grey,
                            ),
                          ),
                          const Icon(
                            Icons.arrow_forward,
                            size: 10,
                            color: Colors.grey,
                          ),
                          Text(
                            ' ${inv['cantidad_final']} unidades',
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ] else ...[
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 6.0),
                        child: Divider(height: 1),
                      ),
                      const Row(
                        children: [
                          Icon(
                            Icons.warning_amber_rounded,
                            size: 14,
                            color: AppColors.warning,
                          ),
                          SizedBox(width: 6),
                          Text(
                            'No se registró extracción de inventario.',
                            style: TextStyle(
                              fontSize: 11,
                              color: AppColors.warning,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            );
          }).toList(),
        ],
      ),
    );
  }

  Future<void> _reinyectarInventarioOrden(Map orden) async {
    final supabase = Supabase.instance.client;
    final idOperacion = orden['id_operacion'];
    final items = (orden['items'] as List?) ?? [];
    final itemsSinInv = items
        .where((it) => (it as Map)['inventario'] == null)
        .toList();

    if (itemsSinInv.isEmpty) return;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reinyectar inventario'),
        content: Text(
          'Se insertarán ${itemsSinInv.length} registro(s) de inventario para la orden #$idOperacion. ¿Continuar?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.warning,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Reinyectar'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(
        child: CircularProgressIndicator(color: AppColors.primary),
      ),
    );

    int exitos = 0;
    final List<String> errores = [];

    try {
      for (final item in itemsSinInv) {
        final idExtraccion = (item as Map)['id_extraccion'];
        if (idExtraccion == null) {
          errores.add('Item sin id_extraccion');
          continue;
        }
        try {
          // 1. Cargar la extracción completa
          final extRows = await supabase
              .from('app_dat_extraccion_productos')
              .select(
                'id, id_operacion, id_producto, id_variante, id_opcion_variante, id_ubicacion, id_presentacion, cantidad, sku_producto, sku_ubicacion',
              )
              .eq('id', idExtraccion)
              .limit(1);
          if ((extRows as List).isEmpty) {
            errores.add('Extracción $idExtraccion no encontrada');
            continue;
          }
          final ext = Map<String, dynamic>.from(extRows.first);
          final idProducto = ext['id_producto'];
          final idVariante = ext['id_variante'];
          final idOpcionVariante = ext['id_opcion_variante'];
          final idPresentacion = ext['id_presentacion'];
          var idUbicacion = ext['id_ubicacion'];
          final cantidadExt = (ext['cantidad'] as num?)?.toDouble() ?? 0.0;

          // 2. Buscar última fila de inventario que coincida (id desc limit 1)
          var invQuery = supabase
              .from('app_dat_inventario_productos')
              .select(
                'id, id_ubicacion, cantidad_final, sku_producto, sku_ubicacion',
              )
              .eq('id_producto', idProducto);
          if (idVariante != null) {
            invQuery = invQuery.eq('id_variante', idVariante);
          } else {
            invQuery = invQuery.isFilter('id_variante', null);
          }
          if (idOpcionVariante != null) {
            invQuery = invQuery.eq('id_opcion_variante', idOpcionVariante);
          } else {
            invQuery = invQuery.isFilter('id_opcion_variante', null);
          }
          if (idPresentacion != null) {
            invQuery = invQuery.eq('id_presentacion', idPresentacion);
          }

          final invRows = await invQuery.order('id', ascending: false).limit(1);

          double cantidadFinalUltima = 0.0;
          int? idUbicacionInventario;
          String? skuProductoInv;
          String? skuUbicacionInv;
          if ((invRows as List).isNotEmpty) {
            final lastInv = Map<String, dynamic>.from(invRows.first);
            cantidadFinalUltima =
                (lastInv['cantidad_final'] as num?)?.toDouble() ?? 0.0;
            idUbicacionInventario = lastInv['id_ubicacion'];
            skuProductoInv = lastInv['sku_producto'];
            skuUbicacionInv = lastInv['sku_ubicacion'];
          }

          // 3. Si la extracción no tiene id_ubicacion (o difiere) y el inventario sí lo tiene, actualizamos la extracción
          if (idUbicacionInventario != null &&
              idUbicacion != idUbicacionInventario) {
            await supabase
                .from('app_dat_extraccion_productos')
                .update({'id_ubicacion': idUbicacionInventario})
                .eq('id', idExtraccion);
            idUbicacion = idUbicacionInventario;
          }

          // 4. Calcular cantidades para nueva fila
          final double nuevaInicial = cantidadFinalUltima;
          final double nuevaFinal = cantidadFinalUltima == 0.0
              ? 0.0
              : cantidadFinalUltima - cantidadExt;

          await supabase.from('app_dat_inventario_productos').insert({
            'id_producto': idProducto,
            'id_variante': idVariante,
            'id_opcion_variante': idOpcionVariante,
            'id_ubicacion': idUbicacion,
            'id_presentacion': idPresentacion,
            'cantidad_inicial': nuevaInicial,
            'cantidad_final': nuevaFinal,
            'sku_producto': ext['sku_producto'] ?? skuProductoInv,
            'sku_ubicacion': ext['sku_ubicacion'] ?? skuUbicacionInv,
            'origen_cambio': 2,
            'id_extraccion': idExtraccion,
          });
          exitos++;
        } catch (e) {
          errores.add('Extracción $idExtraccion: $e');
        }
      }
    } finally {
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
    }

    if (!mounted) return;

    final msg = errores.isEmpty
        ? '✅ Reinyectados $exitos registro(s) de inventario.'
        : '⚠️ $exitos OK, ${errores.length} error(es): ${errores.take(2).join(' | ')}';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: errores.isEmpty
            ? AppColors.success
            : AppColors.warning,
      ),
    );

    setState(() {
      _salesBreakdownFuture = _fetchSalesBreakdown();
    });
  }

  Widget _buildAnalyticsTab() {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Flexible(
            child: SingleChildScrollView(
              child: _buildPeriodSelector(
                expanded: _analisisFiltrosExpandidos,
                onToggle: () => setState(
                  () =>
                      _analisisFiltrosExpandidos = !_analisisFiltrosExpandidos,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Expanded(child: _buildProductAnalysisTable()),
        ],
      ),
    );
  }

  Widget _buildAnalystTab() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: _buildAnalystHeader(),
        ),
        Expanded(
          child: AnimatedBuilder(
            animation: _analystController,
            builder: (context, _) {
              return _buildAnalystConversation(
                context,
                _analystController.messages,
                _analystController.isLoading,
              );
            },
          ),
        ),
        _buildAnalystComposer(),
      ],
    );
  }

  Widget _buildAnalystGateTab() {
    // Verificación eliminada temporalmente
    return _buildAnalystTab();
  }

  /*
  Widget _buildAnalystGateTab() {
    if (_isLoadingAdvancedPlan) {
      return const Center(
        child: CircularProgressIndicator(color: AppColors.primary),
      );
    }

    if (_hasAdvancedPlan) {
      return _buildAnalystTab();
    }


    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.border),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.04),
                  blurRadius: 8,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Column(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withOpacity(0.1),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.lock,
                    color: AppColors.primary,
                    size: 28,
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Analista IA disponible solo en Plan Avanzado',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Desbloquea recomendaciones, insights y proyecciones inteligentes con tu información de ventas.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: const [
                    _AnalystFeatureChip(
                      icon: Icons.lightbulb_outline,
                      label: 'Insights rápidos',
                    ),
                    _AnalystFeatureChip(
                      icon: Icons.trending_up,
                      label: 'Tendencias',
                    ),
                    _AnalystFeatureChip(
                      icon: Icons.table_chart_outlined,
                      label: 'Tablas claras',
                    ),
                    _AnalystFeatureChip(
                      icon: Icons.auto_graph,
                      label: 'Gráficas dinámicas',
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: () {
                      Navigator.pushNamed(context, '/subscription-detail');
                    },
                    icon: const Icon(Icons.workspace_premium),
                    label: const Text('Ver Plan Avanzado'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  */
  Widget _buildAnalystHeader() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: AppColors.primaryGradient,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.smart_toy, color: Colors.white, size: 22),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Analista IA de Ventas',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: _resetAnalystConversation,
                icon: const Icon(Icons.refresh, color: Colors.white, size: 16),
                label: const Text(
                  'Nuevo chat',
                  style: TextStyle(color: Colors.white, fontSize: 12),
                ),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            'Pregunta sobre ventas, proveedores, TPVs o tendencias. La IA usa tus datos actuales para responder.',
            style: TextStyle(color: Colors.white70, height: 1.3, fontSize: 12),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _buildAnalystInfoChip(Icons.date_range, _formatDateRangeLabel()),
              _buildAnalystInfoChip(
                Icons.attach_money,
                // Importe consolidado del encabezado del Analista: `_totalSales`
                // es `ingresos_totales`, CUP por construcción.
                MonedaConsolidacionService.formatear(_totalSales),
              ),
              _buildAnalystInfoChip(
                Icons.inventory_2,
                '${_totalProductsSold} productos',
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAnalystInfoChip(IconData icon, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.18),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white24),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: Colors.white, size: 14),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(color: Colors.white, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _buildAnalystConversation(
    BuildContext context,
    List<SalesAnalystMessage> messages,
    bool isLoading,
  ) {
    return ListView(
      controller: _analystScrollController,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      children: [
        if (messages.length <= 1) _buildAnalystSuggestions(),
        ...messages.map(
          (message) => _buildAnalystMessageBubble(context, message),
        ),
        if (isLoading) _buildAnalystTypingIndicator(),
      ],
    );
  }

  Widget _buildAnalystSuggestions() {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: const [
              Icon(Icons.auto_awesome, size: 16, color: AppColors.primary),
              SizedBox(width: 6),
              Text(
                'Ideas rápidas',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _analystSuggestions
                .map(
                  (suggestion) => ActionChip(
                    label: Text(
                      suggestion,
                      style: const TextStyle(fontSize: 12),
                    ),
                    backgroundColor: AppColors.primary.withOpacity(0.08),
                    onPressed: _analystController.isLoading
                        ? null
                        : () => _sendAnalystQuestion(suggestion),
                  ),
                )
                .toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildAnalystMessageBubble(
    BuildContext context,
    SalesAnalystMessage message,
  ) {
    final isUser = message.isUser;
    final bubbleColor = message.isError
        ? AppColors.error.withOpacity(0.08)
        : isUser
        ? AppColors.primary
        : Colors.white;
    final textColor = isUser ? Colors.white : AppColors.textPrimary;
    final borderColor = message.isError ? AppColors.error : AppColors.border;
    final maxWidth = MediaQuery.of(context).size.width * 0.75;

    return Column(
      crossAxisAlignment: isUser
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        Align(
          alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: bubbleColor,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: borderColor, width: 1),
                boxShadow: isUser
                    ? null
                    : [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.05),
                          blurRadius: 6,
                          offset: const Offset(0, 2),
                        ),
                      ],
              ),
              child: Text(
                message.text,
                style: TextStyle(color: textColor, height: 1.4, fontSize: 13),
              ),
            ),
          ),
        ),
        if (!isUser && message.response?.hasStructuredContent == true) ...[
          const SizedBox(height: 8),
          _buildAnalystResponseSections(message.response!),
        ],
        const SizedBox(height: 12),
      ],
    );
  }

  Widget _buildAnalystTypingIndicator() {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: const [
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 8),
            Text('Analizando...'),
          ],
        ),
      ),
    );
  }

  Widget _buildAnalystResponseSections(SalesAnalystResponse response) {
    final sections = <Widget>[];

    if (response.cards.isNotEmpty) {
      sections.add(_buildAnalystCardsSection(response.cards));
    }
    if (response.insights.isNotEmpty) {
      sections.add(
        _buildAnalystBulletSection(
          'Insights',
          response.insights,
          icon: Icons.lightbulb_outline,
        ),
      );
    }
    if (response.formulas.isNotEmpty) {
      sections.add(
        _buildAnalystBulletSection(
          'Fórmulas',
          response.formulas,
          icon: Icons.calculate_outlined,
          isFormula: true,
        ),
      );
    }
    if (response.projections.isNotEmpty) {
      sections.add(
        _buildAnalystBulletSection(
          'Proyecciones',
          response.projections,
          icon: Icons.trending_up,
        ),
      );
    }
    if (response.recommendations.isNotEmpty) {
      sections.add(
        _buildAnalystBulletSection(
          'Recomendaciones',
          response.recommendations,
          icon: Icons.task_alt,
        ),
      );
    }

    for (final table in response.tables) {
      sections.add(_buildAnalystTableSection(table));
    }
    for (final chart in response.charts) {
      sections.add(_buildAnalystChartSection(chart));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: sections
          .map(
            (section) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: section,
            ),
          )
          .toList(),
    );
  }

  Widget _buildAnalystSection({
    required String title,
    required Widget child,
    IconData? icon,
    Color? accent,
  }) {
    final accentColor = accent ?? AppColors.primary;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.grey.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 16, color: accentColor),
                const SizedBox(width: 6),
              ],
              Text(
                title,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: accentColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          child,
        ],
      ),
    );
  }

  Widget _buildAnalystCardsSection(List<SalesAnalystCard> cards) {
    return _buildAnalystSection(
      title: 'Indicadores',
      icon: Icons.insights,
      child: Wrap(
        spacing: 12,
        runSpacing: 12,
        children: cards.map(_buildAnalystMetricCard).toList(),
      ),
    );
  }

  Widget _buildAnalystMetricCard(SalesAnalystCard card) {
    final toneColor = _toneColor(card.tone);
    return Container(
      width: 150,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: toneColor.withOpacity(0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: toneColor.withOpacity(0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            card.title,
            style: TextStyle(
              fontSize: 12,
              color: toneColor,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            card.value,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: toneColor,
            ),
          ),
          if (card.subtitle.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              card.subtitle,
              style: const TextStyle(
                fontSize: 11,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildAnalystBulletSection(
    String title,
    List<String> items, {
    IconData? icon,
    bool isFormula = false,
  }) {
    return _buildAnalystSection(
      title: title,
      icon: icon,
      accent: isFormula ? AppColors.info : null,
      child: Column(
        children: items
            .map(
              (item) => Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      margin: const EdgeInsets.only(top: 6),
                      decoration: BoxDecoration(
                        color: isFormula ? AppColors.info : AppColors.primary,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        item,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.4,
                          fontFamily: isFormula ? 'Courier' : null,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            )
            .toList(),
      ),
    );
  }

  Widget _buildAnalystTableSection(SalesAnalystTable table) {
    return _buildAnalystSection(
      title: table.title,
      icon: Icons.table_chart_outlined,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          columnSpacing: 12,
          headingTextStyle: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.bold,
          ),
          columns: table.columns
              .map((column) => DataColumn(label: Text(column)))
              .toList(),
          rows: table.rows.map((row) {
            final cells = List<String>.generate(
              table.columns.length,
              (index) => index < row.length ? row[index] : '',
            );
            return DataRow(
              cells: cells
                  .map(
                    (cell) => DataCell(
                      Text(cell, style: const TextStyle(fontSize: 12)),
                    ),
                  )
                  .toList(),
            );
          }).toList(),
        ),
      ),
    );
  }

  Widget _buildAnalystChartSection(SalesAnalystChart chart) {
    return _buildAnalystSection(
      title: chart.title.isNotEmpty ? chart.title : 'Gráfico',
      icon: Icons.bar_chart,
      child: _buildAnalystChart(chart),
    );
  }

  Widget _buildAnalystChart(SalesAnalystChart chart) {
    if (chart.labels.isEmpty || chart.series.isEmpty) {
      return const Text(
        'No hay datos suficientes para graficar.',
        style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
      );
    }

    final type = chart.type.toLowerCase();
    if (type == 'line') {
      return _buildAnalystLineChart(chart);
    }
    if (type == 'pie') {
      return _buildAnalystPieChart(chart);
    }
    return _buildAnalystBarChart(chart);
  }

  Widget _buildAnalystBarChart(SalesAnalystChart chart) {
    final values = chart.series.first.values;
    final length = chart.labels.length < values.length
        ? chart.labels.length
        : values.length;
    if (length == 0) {
      return const SizedBox.shrink();
    }
    final maxValue = values
        .take(length)
        .fold<double>(0, (max, value) => value > max ? value : max);

    return SizedBox(
      height: 220,
      child: BarChart(
        BarChartData(
          maxY: maxValue == 0 ? 1 : maxValue * 1.2,
          gridData: FlGridData(show: true, drawVerticalLine: false),
          borderData: FlBorderData(show: false),
          titlesData: FlTitlesData(
            leftTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 36,
                interval: maxValue == 0 ? 1 : (maxValue / 4).ceilToDouble(),
              ),
            ),
            rightTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
            topTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                getTitlesWidget: (value, meta) {
                  final index = value.toInt();
                  if (index < 0 || index >= length) {
                    return const SizedBox.shrink();
                  }
                  return Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      chart.labels[index],
                      style: const TextStyle(fontSize: 10),
                    ),
                  );
                },
              ),
            ),
          ),
          barGroups: List.generate(
            length,
            (index) => BarChartGroupData(
              x: index,
              barRods: [
                BarChartRodData(
                  toY: values[index],
                  width: 14,
                  borderRadius: BorderRadius.circular(6),
                  color: AppColors.primary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAnalystLineChart(SalesAnalystChart chart) {
    final values = chart.series.first.values;
    final length = chart.labels.length < values.length
        ? chart.labels.length
        : values.length;
    if (length == 0) {
      return const SizedBox.shrink();
    }
    final maxValue = values
        .take(length)
        .fold<double>(0, (max, value) => value > max ? value : max);

    return SizedBox(
      height: 220,
      child: LineChart(
        LineChartData(
          maxY: maxValue == 0 ? 1 : maxValue * 1.2,
          gridData: FlGridData(show: true, drawVerticalLine: false),
          borderData: FlBorderData(show: false),
          titlesData: FlTitlesData(
            rightTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
            topTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
            leftTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 36,
                interval: maxValue == 0 ? 1 : (maxValue / 4).ceilToDouble(),
              ),
            ),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                getTitlesWidget: (value, meta) {
                  final index = value.toInt();
                  if (index < 0 || index >= length) {
                    return const SizedBox.shrink();
                  }
                  return Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      chart.labels[index],
                      style: const TextStyle(fontSize: 10),
                    ),
                  );
                },
              ),
            ),
          ),
          lineBarsData: [
            LineChartBarData(
              spots: List.generate(
                length,
                (index) => FlSpot(index.toDouble(), values[index]),
              ),
              isCurved: true,
              color: AppColors.primary,
              barWidth: 3,
              dotData: FlDotData(show: false),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAnalystPieChart(SalesAnalystChart chart) {
    final values = chart.series.first.values;
    final length = chart.labels.length < values.length
        ? chart.labels.length
        : values.length;
    if (length == 0) {
      return const SizedBox.shrink();
    }

    final colors = [
      AppColors.primary,
      AppColors.success,
      AppColors.warning,
      AppColors.info,
      Colors.purple,
      Colors.teal,
    ];

    return Column(
      children: [
        SizedBox(
          height: 200,
          child: PieChart(
            PieChartData(
              sectionsSpace: 2,
              centerSpaceRadius: 32,
              sections: List.generate(
                length,
                (index) => PieChartSectionData(
                  color: colors[index % colors.length],
                  value: values[index],
                  title: '${values[index].toStringAsFixed(0)}',
                  radius: 45,
                  titleStyle: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: List.generate(
            length,
            (index) => Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: colors[index % colors.length],
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
                Text(chart.labels[index], style: const TextStyle(fontSize: 11)),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildAnalystComposer() {
    return AnimatedBuilder(
      animation: _analystController,
      builder: (context, _) {
        return Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
          decoration: BoxDecoration(
            color: Colors.white,
            border: Border(top: BorderSide(color: AppColors.border)),
          ),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _analystQuestionController,
                  focusNode: _analystFocusNode,
                  minLines: 1,
                  maxLines: 3,
                  textInputAction: TextInputAction.send,
                  onSubmitted: _analystController.isLoading
                      ? null
                      : (_) => _sendAnalystQuestion(),
                  decoration: InputDecoration(
                    hintText: 'Ej: ¿Qué proveedor genera más ganancias?',
                    filled: true,
                    fillColor: AppColors.background,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: AppColors.border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: AppColors.border),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              ElevatedButton(
                onPressed: _analystController.isLoading
                    ? null
                    : () => _sendAnalystQuestion(),
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.all(14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  backgroundColor: AppColors.primary,
                ),
                child: _analystController.isLoading
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.send, color: Colors.white, size: 18),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _sendAnalystQuestion([String? suggestion]) async {
    final question = (suggestion ?? _analystQuestionController.text).trim();
    final context = _buildAnalystContextSnapshot();
    _analystQuestionController.clear();
    _analystFocusNode.requestFocus();
    await _analystController.sendQuestion(question: question, context: context);
  }

  void _resetAnalystConversation() {
    _analystController.resetConversation();
    _analystQuestionController.clear();
    _analystFocusNode.requestFocus();
    _scrollAnalystToBottom();
  }

  SalesAnalystContextSnapshot _buildAnalystContextSnapshot() {
    return SalesAnalystContextSnapshot(
      startDate: _startDate,
      endDate: _endDate,
      totalSales: _totalSales,
      totalProductsSold: _totalProductsSold,
      productSalesReports: _productSalesReports,
      vendorReports: _vendorReports,
      supplierReports: _supplierReports,
      selectedTpv: _selectedTPV,
      selectedWarehouseId: _selectedWarehouseId,
      selectedWarehouseName: _selectedWarehouseName,
      productAnalysis: _productAnalysis,
    );
  }

  String _formatCurrency(double value) {
    return NumberFormat.currency(locale: 'es', symbol: '\$').format(value);
  }

  /// Importe nativo de una moneda de venta (no consolidación visual).
  String _formatearNativo(
    double? value,
    String moneda, {
    bool conCodigo = true,
  }) {
    if (value == null) return '—';
    final n = NumberFormat('#,##0.00', 'es').format(value);
    return conCodigo ? '$n $moneda' : n;
  }

  Color _toneColor(String tone) {
    switch (tone.toLowerCase()) {
      case 'success':
        return AppColors.success;
      case 'warning':
        return AppColors.warning;
      case 'danger':
        return AppColors.error;
      default:
        return AppColors.info;
    }
  }

  String _formatDateRangeLabel() {
    final startFormatted =
        '${_startDate.day.toString().padLeft(2, '0')}/${_startDate.month.toString().padLeft(2, '0')}/${_startDate.year}';
    final endFormatted =
        '${_endDate.day.toString().padLeft(2, '0')}/${_endDate.month.toString().padLeft(2, '0')}/${_endDate.year}';

    if (_startDate.day == _endDate.day &&
        _startDate.month == _endDate.month &&
        _startDate.year == _endDate.year) {
      return startFormatted;
    } else {
      return '$startFormatted - $endFormatted';
    }
  }

  /// Tarjeta «Ventas» + «Productos» de «Tiempo Real».
  ///
  /// El importe es `_totalSales`, o sea `ingresos_totales` de
  /// KPIs de Tiempo real: ventas (y ganancia si hay permiso) **por moneda de
  /// venta**, más el conteo de productos. No se suman CUP y USD.
  Widget _buildRealTimeMetrics(double totalSales, int totalProducts) {
    final totales = _totalesPorMoneda.isNotEmpty
        ? _totalesPorMoneda
        : [
            TotalesPorMonedaProducto(
              moneda: _monedaConsolidacion,
              ingresos: totalSales,
              cantidadBase: totalProducts.toDouble(),
              utilidadCompleta: false,
            ),
          ];

    Widget monedaCard(TotalesPorMonedaProducto t) {
      final gananciaColor = (t.ganancia ?? 0) >= 0
          ? AppColors.success
          : AppColors.error;
      return Container(
        width: double.infinity,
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
              t.moneda,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: AppColors.primary,
              ),
            ),
            const SizedBox(height: 12),
            if (_isLoadingMetrics)
              const Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else ...[
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Ventas',
                      style: TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  Text(
                    _formatearNativo(t.ingresos, t.moneda),
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: AppColors.success,
                    ),
                  ),
                ],
              ),
              if (_canViewGanancias) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Ganancia',
                        style: TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 13,
                        ),
                      ),
                    ),
                    Text(
                      t.utilidadCompleta
                          ? _formatearNativo(t.ganancia, t.moneda)
                          : '—',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: t.utilidadCompleta ? gananciaColor : Colors.grey,
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ],
        ),
      );
    }

    return Column(
      children: [
        for (var i = 0; i < totales.length; i++) ...[
          if (i > 0) const SizedBox(height: 12),
          monedaCard(totales[i]),
        ],
      ],
    );
  }

  Future<void> _showRealtimeExportMenu() async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        return SafeArea(
          child: Wrap(
            children: [
              ListTile(
                leading: const Icon(Icons.picture_as_pdf),
                title: const Text('Reporte de ventas por producto en PDF'),
                onTap: () async {
                  Navigator.of(sheetContext).pop();
                  await _exportProductSalesReportPdf();
                },
              ),
              ListTile(
                leading: const Icon(Icons.table_view),
                title: const Text('Reporte de ventas por producto en Excel'),
                onTap: () async {
                  Navigator.of(sheetContext).pop();
                  await _exportProductSalesReportExcel();
                },
              ),
              ListTile(
                leading: const Icon(Icons.receipt_long),
                title: const Text('Reporte de ventas por orden en PDF'),
                onTap: () async {
                  Navigator.of(sheetContext).pop();
                  await _exportOrdersReportPdf();
                },
              ),
              ListTile(
                leading: const Icon(Icons.receipt_long),
                title: const Text('Reporte de ventas por orden en Excel'),
                onTap: () async {
                  Navigator.of(sheetContext).pop();
                  await _exportOrdersReportExcel();
                },
              ),
            ],
          ),
        );
      },
    );
  }

  List<ProductSalesReportPorMoneda> get _sortedProductSalesByMoneda =>
      [..._productSalesByMoneda]..sort((a, b) {
        final byName = a.nombreProducto.toLowerCase().compareTo(
          b.nombreProducto.toLowerCase(),
        );
        if (byName != 0) return byName;
        final byMoneda = a.moneda.compareTo(b.moneda);
        if (byMoneda != 0) return byMoneda;
        // Lista antes que general; luego precio desc.
        if (a.esPrecioLista != b.esPrecioLista) {
          return a.esPrecioLista ? -1 : 1;
        }
        return b.precioVentaNativo.compareTo(a.precioVentaNativo);
      });

  /// Etiqueta de producto en Tiempo real: añade «Lista» cuando la fila es
  /// precio de lista (mismo producto / moneda puede tener otra fila general).
  String _etiquetaProductoPorMoneda(ProductSalesReportPorMoneda report) {
    if (!report.esPrecioLista) return report.nombreProducto;
    return '${report.nombreProducto} · Lista';
  }

  Future<void> _exportProductSalesReportPdf() async {
    setState(() => _isExportingProductHistory = true);
    try {
      final pdf = pw.Document();
      // Filas producto × moneda: importes nativos, sin mezclar CUP y USD.
      final rows = _sortedProductSalesByMoneda.map((report) {
        return [
          _etiquetaProductoPorMoneda(report),
          report.moneda,
          _formatearNativo(report.precioVentaNativo, report.moneda),
          report.cantidadFormateada.isNotEmpty
              ? report.cantidadFormateada
              : report.totalVendido.toStringAsFixed(2),
          report.equivUnidadesBase.toStringAsFixed(2),
          _formatearNativo(report.ingresosNativos, report.moneda),
          report.utilidadDisponible
              ? _formatearNativo(report.precioCostoNativo, report.moneda)
              : '—',
          report.utilidadDisponible
              ? _formatearNativo(report.costoNativo, report.moneda)
              : '—',
          report.utilidadDisponible
              ? _formatearNativo(report.gananciaNativa, report.moneda)
              : '—',
        ];
      }).toList();
      for (final t in _totalesPorMoneda) {
        rows.add([
          'TOTAL ${t.moneda}',
          t.moneda,
          '-',
          '-',
          t.cantidadBase.toStringAsFixed(2),
          _formatearNativo(t.ingresos, t.moneda),
          '-',
          _formatearNativo(t.costo, t.moneda),
          _formatearNativo(t.ganancia, t.moneda),
        ]);
      }
      final porMoneda = await _porMonedaCobradoParaExport();
      pdf.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4.landscape,
          margin: const pw.EdgeInsets.all(24),
          build: (_) => [
            pw.Text(
              'Reporte de Ventas por Producto',
              style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold),
            ),
            pw.Text(
              '${DateFormat('dd/MM/yyyy').format(_startDate)} - '
              '${DateFormat('dd/MM/yyyy').format(_endDate)} · '
              '${_useCurrentProductPrices ? 'Precios de lista actuales' : 'Precios cobrados'}'
              '${_canViewGanancias ? ' · utilidad por moneda de venta' : ' · ventas por moneda'}',
            ),
            pw.SizedBox(height: 12),
            pw.TableHelper.fromTextArray(
              headers: [
                'Producto',
                'Moneda',
                'Precio (u)',
                'Cant. vendidos',
                'Equiv. u. base',
                'Total venta',
                if (_canViewGanancias) ...[
                  'Costo (u)',
                  'Total costo',
                  'Ganancia',
                ],
              ],
              data: rows.map((row) {
                if (_canViewGanancias) return row;
                return row.sublist(0, 6);
              }).toList(),
              headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold),
              headerDecoration: const pw.BoxDecoration(
                color: PdfColors.grey300,
              ),
              cellStyle: const pw.TextStyle(fontSize: 8),
            ),
            ..._porMonedaPdfBlock(porMoneda),
          ],
        ),
      );
      final bytes = await pdf.save();
      final fileName =
          'reporte_ventas_productos_${DateFormat('yyyyMMdd').format(_startDate)}_'
          '${DateFormat('yyyyMMdd').format(_endDate)}.pdf';
      if (kIsWeb) {
        web_download.downloadFileWeb(bytes, fileName, 'application/pdf');
      } else {
        final output = await getTemporaryDirectory();
        final file = File('${output.path}/$fileName');
        await file.writeAsBytes(bytes);
        await Share.shareXFiles([
          XFile(file.path, mimeType: 'application/pdf'),
        ], text: 'Reporte de ventas por producto');
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error exportando reporte: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isExportingProductHistory = false);
    }
  }

  Future<void> _exportProductSalesReportExcel() async {
    setState(() => _isExportingProductHistory = true);
    try {
      final workbook = excel.Excel.createExcel();
      workbook.delete('Sheet1');
      final sheet = workbook['Ventas por producto'];
      sheet.appendRow([excel.TextCellValue('Reporte de Ventas por Producto')]);
      sheet.appendRow([
        excel.TextCellValue('Período'),
        excel.TextCellValue(
          '${DateFormat('dd/MM/yyyy').format(_startDate)} - ${DateFormat('dd/MM/yyyy').format(_endDate)}',
        ),
      ]);
      sheet.appendRow([
        excel.TextCellValue('Método de cálculo'),
        excel.TextCellValue(
          _useCurrentProductPrices
              ? 'Precios de lista actuales'
              : 'Precios cobrados',
        ),
      ]);
      // La divisa de todas las columnas de dinero del informe. Va declarada una
      // vez, en cabecera, y no celda a celda, porque estas celdas son números
      // —tienen que poder sumarse en Excel— y un código las convertiría en
      // texto.
      sheet.appendRow([
        excel.TextCellValue('Nota'),
        excel.TextCellValue(
          'Importes nativos por moneda de venta; no sumar CUP con USD',
        ),
      ]);
      sheet.appendRow([]);
      sheet.appendRow([
        excel.TextCellValue('Producto'),
        excel.TextCellValue('Moneda'),
        excel.TextCellValue('Precio unitario'),
        excel.TextCellValue('Cant. vendidos'),
        excel.TextCellValue('Equiv. u. base'),
        excel.TextCellValue('Total venta'),
        if (_canViewGanancias) ...[
          excel.TextCellValue('Costo unitario'),
          excel.TextCellValue('Total costo'),
          excel.TextCellValue('Ganancia'),
        ],
      ]);
      for (final report in _sortedProductSalesByMoneda) {
        sheet.appendRow([
          excel.TextCellValue(_etiquetaProductoPorMoneda(report)),
          excel.TextCellValue(report.moneda),
          excel.DoubleCellValue(report.precioVentaNativo),
          excel.TextCellValue(
            report.cantidadFormateada.isNotEmpty
                ? report.cantidadFormateada
                : report.totalVendido.toString(),
          ),
          excel.DoubleCellValue(report.equivUnidadesBase),
          excel.DoubleCellValue(report.ingresosNativos),
          if (_canViewGanancias) ...[
            excel.DoubleCellValue(report.precioCostoNativo),
            if (report.utilidadDisponible && report.costoNativo != null)
              excel.DoubleCellValue(report.costoNativo!)
            else
              excel.TextCellValue(''),
            if (report.utilidadDisponible && report.gananciaNativa != null)
              excel.DoubleCellValue(report.gananciaNativa!)
            else
              excel.TextCellValue(''),
          ],
        ]);
      }
      sheet.appendRow([]);
      for (final t in _totalesPorMoneda) {
        sheet.appendRow([
          excel.TextCellValue('TOTAL ${t.moneda}'),
          excel.TextCellValue(t.moneda),
          excel.TextCellValue(''),
          excel.TextCellValue(''),
          excel.DoubleCellValue(t.cantidadBase),
          excel.DoubleCellValue(t.ingresos),
          if (_canViewGanancias) ...[
            excel.TextCellValue(''),
            if (t.costo != null)
              excel.DoubleCellValue(t.costo!)
            else
              excel.TextCellValue(''),
            if (t.ganancia != null)
              excel.DoubleCellValue(t.ganancia!)
            else
              excel.TextCellValue(''),
          ],
        ]);
      }

      // Desglose de lo cobrado por divisa, con las mismas columnas y el mismo
      // pie que la tabla de la pestaña. Vacío con una sola divisa, y entonces el
      // Excel sale exactamente como antes.
      _porMonedaExcelBlock(sheet, await _porMonedaCobradoParaExport());

      final bytes = workbook.encode();
      if (bytes == null) throw Exception('No se pudo generar el archivo Excel');
      final fileName =
          'reporte_ventas_productos_${DateFormat('yyyyMMdd').format(_startDate)}_'
          '${DateFormat('yyyyMMdd').format(_endDate)}.xlsx';
      const mime =
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
      if (kIsWeb) {
        web_download.downloadFileWeb(Uint8List.fromList(bytes), fileName, mime);
      } else {
        final output = await getApplicationDocumentsDirectory();
        final file = File('${output.path}/$fileName');
        await file.writeAsBytes(bytes);
        await Share.shareXFiles([
          XFile(file.path, mimeType: mime),
        ], text: 'Reporte de ventas por producto');
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error exportando reporte: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isExportingProductHistory = false);
    }
  }

  /// Obtiene los datos de la tienda para el encabezado de los reportes.
  Future<
    ({
      String name,
      String address,
      String location,
      String phone,
      Uint8List? logoBytes,
    })
  >
  _loadStoreHeaderData() async {
    final storeId = await UserPreferencesService().getIdTienda();
    Map<String, dynamic>? storeData;
    if (storeId != null) {
      storeData = await Supabase.instance.client
          .from('app_dat_tienda')
          .select('denominacion, direccion, ubicacion, phone, imagen_url')
          .eq('id', storeId)
          .maybeSingle();
    }
    final logoBytes = await _downloadImageBytes(
      storeData?['imagen_url'] as String?,
    );
    return (
      name: storeData?['denominacion'] as String? ?? 'Inventtia',
      address: storeData?['direccion'] as String? ?? '',
      location: storeData?['ubicacion'] as String? ?? '',
      phone: storeData?['phone'] as String? ?? '',
      logoBytes: logoBytes,
    );
  }

  /// Reporte de ventas por orden en PDF: cada orden con sus productos,
  /// cantidades e importe. Encabezado con datos de la tienda y período.
  Future<void> _exportOrdersReportPdf() async {
    setState(() => _isExportingProductHistory = true);
    try {
      final store = await _loadStoreHeaderData();
      final orders = await _fetchOrdersForPdf(start: _startDate, end: _endDate);
      if (orders.isEmpty) {
        throw Exception('No hay órdenes de venta en el período seleccionado');
      }
      orders.sort((a, b) => a.fechaOperacion.compareTo(b.fechaOperacion));

      final dateLabel =
          '${_formatDateForPdf(_startDate)} - ${_formatDateForPdf(_endDate)}';
      final totalGeneral = orders.fold<double>(0.0, (sum, o) {
        final summary = _calculateDiscountSummary(o);
        return sum + (summary['cobrado'] ?? o.totalOperacion);
      });

      final pdf = pw.Document();
      pdf.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          build: (context) => [
            _buildPdfHeader(
              logoBytes: store.logoBytes,
              storeName: store.name,
              storeAddress: store.address,
              storeLocation: store.location,
              storePhone: store.phone,
              dateLabel: 'Período consultado: $dateLabel',
              reportTitle: 'Reporte de Ventas por Orden',
              extraLines: [
                'Fecha de consulta: ${DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now())}',
              ],
            ),
            pw.SizedBox(height: 16),
            pw.Text(
              '${orders.length} órdenes · Total: \$${totalGeneral.toStringAsFixed(2)}',
              style: pw.TextStyle(
                fontSize: 12,
                fontWeight: pw.FontWeight.bold,
                color: PdfColor.fromHex('#0F172A'),
              ),
            ),
            pw.SizedBox(height: 12),
            ...orders.map(
              (order) => pw.Container(
                margin: const pw.EdgeInsets.only(bottom: 12),
                padding: const pw.EdgeInsets.all(12),
                decoration: pw.BoxDecoration(
                  color: PdfColor.fromHex('#F8FAFC'),
                  borderRadius: pw.BorderRadius.circular(10),
                  border: pw.Border.all(color: PdfColors.grey300, width: 0.8),
                ),
                child: _buildVendorOrderPdfDetailSection(order),
              ),
            ),
          ],
        ),
      );

      final pdfBytes = await pdf.save();
      final fileName =
          'reporte_ventas_por_orden_${DateFormat('yyyyMMdd').format(_startDate)}_'
          '${DateFormat('yyyyMMdd').format(_endDate)}.pdf';
      if (kIsWeb) {
        await Printing.sharePdf(bytes: pdfBytes, filename: fileName);
      } else {
        final output = await getTemporaryDirectory();
        final file = File('${output.path}/$fileName');
        await file.writeAsBytes(pdfBytes);
        await Share.shareXFiles([
          XFile(file.path, mimeType: 'application/pdf'),
        ], text: 'Reporte de ventas por orden · $dateLabel');
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error exportando reporte: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isExportingProductHistory = false);
    }
  }

  /// Reporte de ventas por orden en Excel: una sección por orden con sus
  /// productos, cantidades e importe, más total por orden y total general.
  Future<void> _exportOrdersReportExcel() async {
    setState(() => _isExportingProductHistory = true);
    try {
      final store = await _loadStoreHeaderData();
      final orders = await _fetchOrdersForPdf(start: _startDate, end: _endDate);
      if (orders.isEmpty) {
        throw Exception('No hay órdenes de venta en el período seleccionado');
      }
      orders.sort((a, b) => a.fechaOperacion.compareTo(b.fechaOperacion));

      final workbook = excel.Excel.createExcel();
      workbook.delete('Sheet1');
      final sheet = workbook['Ventas por orden'];

      // Encabezado con datos de la tienda y período consultado
      sheet.appendRow([excel.TextCellValue('Reporte de Ventas por Orden')]);
      sheet.appendRow([
        excel.TextCellValue('Tienda'),
        excel.TextCellValue(store.name),
      ]);
      final storeAddressLine = [
        if (store.address.isNotEmpty) store.address,
        if (store.location.isNotEmpty) store.location,
      ].join(' · ');
      if (storeAddressLine.isNotEmpty) {
        sheet.appendRow([
          excel.TextCellValue('Dirección'),
          excel.TextCellValue(storeAddressLine),
        ]);
      }
      if (store.phone.isNotEmpty) {
        sheet.appendRow([
          excel.TextCellValue('Teléfono'),
          excel.TextCellValue(store.phone),
        ]);
      }
      sheet.appendRow([
        excel.TextCellValue('Período consultado'),
        excel.TextCellValue(
          '${DateFormat('dd/MM/yyyy').format(_startDate)} - ${DateFormat('dd/MM/yyyy').format(_endDate)}',
        ),
      ]);
      sheet.appendRow([
        excel.TextCellValue('Fecha de consulta'),
        excel.TextCellValue(
          DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now()),
        ),
      ]);
      sheet.appendRow([]);

      double totalGeneral = 0;
      for (final order in orders) {
        final summary = _calculateDiscountSummary(order);
        final cobrado = summary['cobrado'] ?? order.totalOperacion;
        final cliente = order.detalles['cliente'] as Map<String, dynamic>?;
        final clienteNombre = cliente?['nombre_completo']?.toString() ?? '';
        final items = _filterUniqueOrderItems(
          (order.detalles['items'] as List?) ?? [],
        );

        sheet.appendRow([
          excel.TextCellValue(
            'Orden #${order.idOperacion} · '
            '${DateFormat('dd/MM/yyyy HH:mm').format(order.fechaOperacion)} · '
            '${order.estadoNombre}'
            '${clienteNombre.isNotEmpty ? ' · Cliente: $clienteNombre' : ''}',
          ),
        ]);
        sheet.appendRow([
          excel.TextCellValue('Producto'),
          excel.TextCellValue('Cantidad'),
          excel.TextCellValue('Importe'),
        ]);
        for (final item in items) {
          final nombre =
              item['producto_nombre']?.toString() ??
              item['nombre']?.toString() ??
              'Producto';
          final meta = _metaLineaOrden(item);
          sheet.appendRow([
            excel.TextCellValue(meta == null ? nombre : '$nombre ($meta)'),
            excel.TextCellValue(_formatCantidadDecimal(item['cantidad'])),
            excel.DoubleCellValue(orderLineAmount(item)),
          ]);
        }
        sheet.appendRow([
          excel.TextCellValue('Total orden'),
          excel.TextCellValue(''),
          excel.DoubleCellValue(cobrado),
        ]);
        sheet.appendRow([]);
        totalGeneral += cobrado;
      }

      sheet.appendRow([
        excel.TextCellValue('TOTAL GENERAL (${orders.length} órdenes)'),
        excel.TextCellValue(''),
        excel.DoubleCellValue(totalGeneral),
      ]);

      final bytes = workbook.encode();
      if (bytes == null) throw Exception('No se pudo generar el archivo Excel');
      final fileName =
          'reporte_ventas_por_orden_${DateFormat('yyyyMMdd').format(_startDate)}_'
          '${DateFormat('yyyyMMdd').format(_endDate)}.xlsx';
      const mime =
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
      if (kIsWeb) {
        web_download.downloadFileWeb(Uint8List.fromList(bytes), fileName, mime);
      } else {
        final output = await getApplicationDocumentsDirectory();
        final file = File('${output.path}/$fileName');
        await file.writeAsBytes(bytes);
        await Share.shareXFiles([
          XFile(file.path, mimeType: mime),
        ], text: 'Reporte de ventas por orden');
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error exportando reporte: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isExportingProductHistory = false);
    }
  }

  Future<List<Map<String, dynamic>>> _loadProductHistoryForExport(
    ProductSalesReport product,
  ) {
    return SalesService.getProductChronologicalReport(
      productId: product.idProducto,
      fechaDesde: _startDate,
      fechaHasta: _endDate,
      filtroFecha: _productDateFilterMode,
    );
  }

  String _productHistoryEventName(Map<String, dynamic> event) {
    switch (event['tipo_evento']?.toString()) {
      case 'venta':
        return 'Venta';
      case 'cambio_precio_venta':
        return 'Cambio precio venta';
      default:
        return 'Cambio costo';
    }
  }

  String _productHistoryChange(Map<String, dynamic> event) {
    if (event['tipo_evento'] == 'venta') return '-';
    final isSalePrice = event['tipo_evento'] == 'cambio_precio_venta';
    final previous = (event['valor_anterior'] as num?)?.toDouble();
    final next = (event['valor_nuevo'] as num?)?.toDouble();
    final decimals = isSalePrice ? 2 : 4;
    return '${previous?.toStringAsFixed(decimals) ?? 'Sin anterior'} → '
        '${next?.toStringAsFixed(decimals) ?? '-'} ${isSalePrice ? 'CUP' : 'USD'}';
  }

  String _productHistoryPaymentMethod(Map<String, dynamic> event) {
    if (event['tipo_evento']?.toString() != 'venta') return '-';
    final method = event['metodo_pago']?.toString();
    return method == null || method.isEmpty ? '-' : method;
  }

  String _productHistoryFileName(String productName, String extension) {
    final safeName = productName
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9áéíóúñ]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    return 'historial_${safeName}_${DateFormat('yyyyMMdd').format(_startDate)}_'
        '${DateFormat('yyyyMMdd').format(_endDate)}.$extension';
  }

  Future<void> _exportProductHistoryPdf(ProductSalesReport product) async {
    setState(() => _isExportingProductHistory = true);
    try {
      final events = await _loadProductHistoryForExport(product);
      final pdf = pw.Document();
      final dateFormat = DateFormat('dd/MM/yyyy HH:mm');
      final headers = [
        'Fecha',
        'Evento',
        'Operación',
        'Método de pago',
        'Cant.',
        'Venta u.',
        if (_canViewGanancias) 'Costo u.',
        'Ingreso',
        if (_canViewGanancias) ...['Costo', 'Ganancia', 'Detalle'],
        'Cambio',
      ];
      final rows = events
          .where(
            (event) =>
                _canViewGanancias ||
                event['tipo_evento'] == 'venta' ||
                event['tipo_evento'] == 'cambio_precio_venta',
          )
          .map((event) {
            final date = DateTime.tryParse(
              event['evento_fecha']?.toString() ?? '',
            );
            String number(String key, [int decimals = 2]) {
              return (event[key] as num?)?.toDouble().toStringAsFixed(
                    decimals,
                  ) ??
                  '-';
            }

            // Los cinco importes del historial son CUP por construcción —precio de
            // catálogo en `*_cup` y totales de la operación—, así que el informe
            // sale en la divisa de consolidación, igual que la pantalla. La columna
            // «Cambio» queda fuera a propósito: declara la unidad del campo de
            // catálogo que cambió (precio de venta en CUP, costo en USD), que no es
            // un importe consolidable.
            String money(String key) {
              final value = (event[key] as num?)?.toDouble();
              return value == null
                  ? '-'
                  : MonedaConsolidacionService.formatear(value);
            }

            return [
              date == null ? '-' : dateFormat.format(date.toLocal()),
              _productHistoryEventName(event),
              event['id_operacion']?.toString() ?? '-',
              _productHistoryPaymentMethod(event),
              number('cantidad'),
              money('precio_venta_cup'),
              if (_canViewGanancias) money('precio_costo_cup'),
              money('ingreso_total'),
              if (_canViewGanancias) ...[
                money('costo_total'),
                money('ganancia_total'),
                event['descripcion']?.toString() ?? '-',
              ],
              event['tipo_evento'] == 'cambio_precio_venta' || _canViewGanancias
                  ? _productHistoryChange(event)
                  : '-',
            ];
          })
          .toList();

      pdf.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a3.landscape,
          margin: const pw.EdgeInsets.all(20),
          build: (_) => [
            pw.Text(
              'Historial de ${product.nombreProducto}',
              style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold),
            ),
            pw.SizedBox(height: 4),
            pw.Text(
              'Período: ${DateFormat('dd/MM/yyyy').format(_startDate)} - '
              '${DateFormat('dd/MM/yyyy').format(_endDate)}',
            ),
            pw.SizedBox(height: 12),
            pw.TableHelper.fromTextArray(
              headers: headers,
              data: rows,
              headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold),
              headerDecoration: const pw.BoxDecoration(
                color: PdfColors.grey300,
              ),
              cellStyle: const pw.TextStyle(fontSize: 7),
              cellPadding: const pw.EdgeInsets.all(3),
            ),
          ],
        ),
      );

      final bytes = await pdf.save();
      final fileName = _productHistoryFileName(product.nombreProducto, 'pdf');
      if (kIsWeb) {
        web_download.downloadFileWeb(bytes, fileName, 'application/pdf');
      } else {
        final output = await getTemporaryDirectory();
        final file = File('${output.path}/$fileName');
        await file.writeAsBytes(bytes);
        await Share.shareXFiles([
          XFile(file.path, mimeType: 'application/pdf'),
        ], text: 'Historial de ${product.nombreProducto}');
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error exportando historial: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isExportingProductHistory = false);
    }
  }

  Future<void> _exportProductHistoryExcel(ProductSalesReport product) async {
    setState(() => _isExportingProductHistory = true);
    try {
      final events = await _loadProductHistoryForExport(product);
      final workbook = excel.Excel.createExcel();
      workbook.delete('Sheet1');
      final sheet = workbook['Historial'];
      sheet.appendRow([
        excel.TextCellValue('Producto'),
        excel.TextCellValue(product.nombreProducto),
      ]);
      sheet.appendRow([
        excel.TextCellValue('Período'),
        excel.TextCellValue(
          '${DateFormat('dd/MM/yyyy').format(_startDate)} - ${DateFormat('dd/MM/yyyy').format(_endDate)}',
        ),
      ]);
      sheet.appendRow([]);
      sheet.appendRow([
        excel.TextCellValue('Fecha'),
        excel.TextCellValue('Evento'),
        excel.TextCellValue('Operación'),
        excel.TextCellValue('Método de pago'),
        excel.TextCellValue('Cantidad'),
        // La divisa va en el encabezado y no en la celda: estos importes son
        // CUP por construcción y se convierten a la divisa de consolidación,
        // pero tienen que seguir siendo números sumables en Excel.
        excel.TextCellValue('Venta unitario $_monedaConsolidacion'),
        if (_canViewGanancias)
          excel.TextCellValue('Costo unitario $_monedaConsolidacion'),
        excel.TextCellValue('Ingreso'),
        if (_canViewGanancias) ...[
          excel.TextCellValue('Costo'),
          excel.TextCellValue('Ganancia'),
          excel.TextCellValue('Detalle del cálculo'),
        ],
        excel.TextCellValue('Cambio'),
      ]);
      for (final event in events.where(
        (event) =>
            _canViewGanancias ||
            event['tipo_evento'] == 'venta' ||
            event['tipo_evento'] == 'cambio_precio_venta',
      )) {
        final date = DateTime.tryParse(event['evento_fecha']?.toString() ?? '');
        excel.CellValue number(String key) {
          final value = (event[key] as num?)?.toDouble();
          return value == null
              ? excel.TextCellValue('')
              : excel.DoubleCellValue(value);
        }

        // Importe del historial: CUP por construcción, convertido —no
        // formateado— para que la celda siga siendo sumable.
        excel.CellValue money(String key) {
          final value = (event[key] as num?)?.toDouble();
          return value == null
              ? excel.TextCellValue('')
              : excel.DoubleCellValue(
                  MonedaConsolidacionService.convertir(value),
                );
        }

        sheet.appendRow([
          excel.TextCellValue(
            date == null
                ? ''
                : DateFormat('dd/MM/yyyy HH:mm').format(date.toLocal()),
          ),
          excel.TextCellValue(_productHistoryEventName(event)),
          event['id_operacion'] == null
              ? excel.TextCellValue('')
              : excel.IntCellValue((event['id_operacion'] as num).toInt()),
          excel.TextCellValue(_productHistoryPaymentMethod(event)),
          number('cantidad'),
          money('precio_venta_cup'),
          if (_canViewGanancias) money('precio_costo_cup'),
          money('ingreso_total'),
          if (_canViewGanancias) ...[
            money('costo_total'),
            money('ganancia_total'),
            excel.TextCellValue(event['descripcion']?.toString() ?? ''),
          ],
          excel.TextCellValue(
            event['tipo_evento'] == 'cambio_precio_venta' || _canViewGanancias
                ? _productHistoryChange(event)
                : '',
          ),
        ]);
      }

      final bytes = workbook.encode();
      if (bytes == null) throw Exception('No se pudo generar el archivo Excel');
      final fileName = _productHistoryFileName(product.nombreProducto, 'xlsx');
      const mime =
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
      if (kIsWeb) {
        web_download.downloadFileWeb(Uint8List.fromList(bytes), fileName, mime);
      } else {
        final output = await getApplicationDocumentsDirectory();
        final file = File('${output.path}/$fileName');
        await file.writeAsBytes(bytes);
        await Share.shareXFiles([
          XFile(file.path, mimeType: mime),
        ], text: 'Historial de ${product.nombreProducto}');
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error exportando historial: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isExportingProductHistory = false);
    }
  }

  Future<void> _showProductChronologicalReport(
    ProductSalesReport product,
  ) async {
    final horizontalController = ScrollController();
    final verticalController = ScrollController();
    final reportFuture = SalesService.getProductChronologicalReport(
      productId: product.idProducto,
      fechaDesde: _startDate,
      fechaHasta: _endDate,
      filtroFecha: _productDateFilterMode,
    );

    await showDialog<void>(
      context: context,
      builder: (context) {
        final size = MediaQuery.sizeOf(context);
        return Dialog(
          insetPadding: const EdgeInsets.all(12),
          child: SizedBox(
            width: size.width - 24,
            height: size.height - 24,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      const Icon(Icons.timeline, color: AppColors.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              product.nombreProducto,
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              'Ventas y cambios de precios del ${DateFormat('dd/MM/yyyy').format(_startDate)} '
                              'al ${DateFormat('dd/MM/yyyy').format(_endDate)}',
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (_canViewGanancias)
                        IconButton(
                          tooltip: 'Estudio de inversión',
                          onPressed: () => showEstudioInversionProducto(
                            context,
                            idProducto: product.idProducto,
                            nombreProducto: product.nombreProducto,
                          ),
                          icon: const Icon(Icons.savings_outlined),
                        ),
                      PopupMenuButton<String>(
                        tooltip: 'Exportar historial',
                        icon: const Icon(Icons.download),
                        onSelected: (format) async {
                          if (format == 'pdf') {
                            await _exportProductHistoryPdf(product);
                          } else {
                            await _exportProductHistoryExcel(product);
                          }
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(
                            value: 'pdf',
                            child: ListTile(
                              leading: Icon(Icons.picture_as_pdf),
                              title: Text('Exportar PDF'),
                            ),
                          ),
                          PopupMenuItem(
                            value: 'excel',
                            child: ListTile(
                              leading: Icon(Icons.table_view),
                              title: Text('Exportar Excel'),
                            ),
                          ),
                        ],
                      ),
                      IconButton(
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: FutureBuilder<List<Map<String, dynamic>>>(
                    future: reportFuture,
                    builder: (context, snapshot) {
                      if (snapshot.connectionState != ConnectionState.done) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      if (snapshot.hasError) {
                        return Center(
                          child: Text(
                            'Error cargando el reporte: ${snapshot.error}',
                            style: const TextStyle(color: AppColors.error),
                          ),
                        );
                      }

                      final events = snapshot.data ?? [];
                      if (events.isEmpty) {
                        return const Center(
                          child: Text('No hay eventos para el período'),
                        );
                      }

                      return Scrollbar(
                        controller: horizontalController,
                        thumbVisibility: true,
                        trackVisibility: true,
                        scrollbarOrientation: ScrollbarOrientation.bottom,
                        child: SingleChildScrollView(
                          controller: horizontalController,
                          scrollDirection: Axis.horizontal,
                          child: SizedBox(
                            width: 1900,
                            child: Scrollbar(
                              controller: verticalController,
                              thumbVisibility: true,
                              trackVisibility: true,
                              child: SingleChildScrollView(
                                controller: verticalController,
                                child: DataTable(
                                  columnSpacing: 18,
                                  dataRowMinHeight: 48,
                                  dataRowMaxHeight: 110,
                                  columns: [
                                    DataColumn(label: Text('Fecha')),
                                    DataColumn(label: Text('Evento')),
                                    DataColumn(label: Text('Operación')),
                                    DataColumn(label: Text('Método de pago')),
                                    DataColumn(label: Text('Cantidad')),
                                    // La divisa de las dos columnas de precio de
                                    // catálogo la manda la consolidación.
                                    DataColumn(
                                      label: Text(
                                        'Venta $_monedaConsolidacion (u)',
                                      ),
                                    ),
                                    if (_canViewGanancias)
                                      DataColumn(
                                        label: Text(
                                          'Costo $_monedaConsolidacion (u)',
                                        ),
                                      ),
                                    DataColumn(label: Text('Ingreso')),
                                    if (_canViewGanancias) ...[
                                      DataColumn(label: Text('Costo')),
                                      DataColumn(label: Text('Ganancia')),
                                    ],
                                    DataColumn(label: Text('Cambio')),
                                    DataColumn(
                                      label: Text('Detalle del cálculo'),
                                    ),
                                  ],
                                  rows: events
                                      .where(
                                        (event) =>
                                            _canViewGanancias ||
                                            event['tipo_evento'] == 'venta' ||
                                            event['tipo_evento'] ==
                                                'cambio_precio_venta',
                                      )
                                      .map((event) {
                                        final type = event['tipo_evento']
                                            ?.toString();
                                        final isSale = type == 'venta';
                                        final isSalePrice =
                                            type == 'cambio_precio_venta';
                                        final color = isSale
                                            ? Colors.white
                                            : isSalePrice
                                            ? Colors.blue.shade50
                                            : Colors.orange.shade50;
                                        final date = DateTime.tryParse(
                                          event['evento_fecha']?.toString() ??
                                              '',
                                        );
                                        final previous =
                                            (event['valor_anterior'] as num?)
                                                ?.toDouble();
                                        final next =
                                            (event['valor_nuevo'] as num?)
                                                ?.toDouble();
                                        final change = isSale
                                            ? '-'
                                            : '${previous?.toStringAsFixed(isSalePrice ? 2 : 4) ?? 'Sin anterior'} → '
                                                  '${next?.toStringAsFixed(isSalePrice ? 2 : 4) ?? '-'} '
                                                  '${isSalePrice ? 'CUP' : 'USD'}';

                                        // Los cinco importes del historial son CUP
                                        // por construcción (precio de catálogo en
                                        // `*_cup` y totales de la operación): salen
                                        // en la divisa de consolidación. La columna
                                        // «Cambio» queda fuera porque declara la
                                        // unidad del campo de catálogo que cambió.
                                        String money(String key) {
                                          final value = (event[key] as num?)
                                              ?.toDouble();
                                          return value == null
                                              ? '-'
                                              : MonedaConsolidacionService.formatear(
                                                  value,
                                                );
                                        }

                                        return DataRow(
                                          color: WidgetStatePropertyAll(color),
                                          cells: [
                                            DataCell(
                                              Text(
                                                date == null
                                                    ? '-'
                                                    : DateFormat(
                                                        'dd/MM/yyyy HH:mm',
                                                      ).format(date.toLocal()),
                                              ),
                                            ),
                                            DataCell(
                                              Row(
                                                children: [
                                                  Icon(
                                                    isSale
                                                        ? Icons.shopping_cart
                                                        : isSalePrice
                                                        ? Icons.sell
                                                        : Icons.inventory,
                                                    size: 16,
                                                    color: isSale
                                                        ? AppColors.success
                                                        : isSalePrice
                                                        ? AppColors.info
                                                        : AppColors.warning,
                                                  ),
                                                  const SizedBox(width: 6),
                                                  Text(
                                                    isSale
                                                        ? 'Venta'
                                                        : isSalePrice
                                                        ? 'Cambio venta'
                                                        : 'Cambio costo',
                                                  ),
                                                ],
                                              ),
                                            ),
                                            DataCell(
                                              Text(
                                                event['id_operacion']
                                                        ?.toString() ??
                                                    '-',
                                              ),
                                            ),
                                            DataCell(
                                              Text(
                                                _productHistoryPaymentMethod(
                                                  event,
                                                ),
                                              ),
                                            ),
                                            DataCell(
                                              Text(
                                                (event['cantidad'] as num?)
                                                        ?.toStringAsFixed(2) ??
                                                    '-',
                                              ),
                                            ),
                                            DataCell(
                                              Text(money('precio_venta_cup')),
                                            ),
                                            if (_canViewGanancias)
                                              DataCell(
                                                Text(money('precio_costo_cup')),
                                              ),
                                            DataCell(
                                              Text(money('ingreso_total')),
                                            ),
                                            if (_canViewGanancias) ...[
                                              DataCell(
                                                Text(money('costo_total')),
                                              ),
                                              DataCell(
                                                Text(
                                                  money('ganancia_total'),
                                                  style: TextStyle(
                                                    color:
                                                        ((event['ganancia_total']
                                                                        as num?)
                                                                    ?.toDouble() ??
                                                                0) >=
                                                            0
                                                        ? AppColors.success
                                                        : AppColors.error,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                              ),
                                            ],
                                            DataCell(
                                              Text(
                                                _canViewGanancias || isSalePrice
                                                    ? change
                                                    : '-',
                                              ),
                                            ),
                                            DataCell(
                                              SizedBox(
                                                width: 520,
                                                child: Text(
                                                  _canViewGanancias
                                                      ? (event['descripcion']
                                                                ?.toString() ??
                                                            '-')
                                                      : '-',
                                                  softWrap: true,
                                                ),
                                              ),
                                            ),
                                          ],
                                        );
                                      })
                                      .toList(),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    horizontalController.dispose();
    verticalController.dispose();
  }

  /// Columnas del reporte «Ventas por Producto» (mismo orden en cabecera,
  /// filas y totales). Las de utilidad solo existen con permiso de ganancias.
  List<String> get _productReportColumnIds => [
    'producto',
    'moneda',
    'precio',
    'cantidad',
    'totalVenta',
    if (_canViewGanancias) ...['costoUnit', 'totalCosto', 'ganancia'],
  ];

  String _productReportColumnLabel(String id) {
    switch (id) {
      case 'producto':
        return 'Producto';
      case 'moneda':
        return 'Moneda';
      case 'precio':
        return 'Precio (u)';
      case 'cantidad':
        return 'Cant Vendidos';
      case 'totalVenta':
        return 'Total Venta';
      case 'costoUnit':
        return 'Costo (u)';
      case 'totalCosto':
        return 'Total Costo';
      case 'ganancia':
        return 'Ganancias';
    }
    return id;
  }

  double _productReportColumnMinWidth(String id) {
    switch (id) {
      case 'producto':
        return 230;
      case 'moneda':
        return 90;
      case 'precio':
        return 125;
      case 'cantidad':
        return 120;
      case 'totalVenta':
        return 145;
      case 'costoUnit':
        return 125;
      case 'totalCosto':
        return 145;
      case 'ganancia':
        return 145;
    }
    return 120;
  }

  bool _isProductReportColumnVisible(String id) {
    if (id == 'producto') return true;
    return !_hiddenProductReportColumns.contains(id);
  }

  void _toggleProductReportColumn(String id) {
    if (id == 'producto') return;
    setState(() {
      if (_hiddenProductReportColumns.contains(id)) {
        _hiddenProductReportColumns.remove(id);
      } else {
        _hiddenProductReportColumns.add(id);
      }
    });
  }

  DataColumn _buildProductReportDataColumn(String id, double width) {
    final numeric = const {
      'precio',
      'cantidad',
      'totalVenta',
      'costoUnit',
      'totalCosto',
      'ganancia',
    }.contains(id);
    return DataColumn(
      numeric: numeric,
      columnWidth: FixedColumnWidth(width),
      label: Text(
        _productReportColumnLabel(id),
        style: const TextStyle(fontWeight: FontWeight.bold),
      ),
    );
  }

  DataCell _buildProductReportDataCell(
    String id,
    ProductSalesReportPorMoneda report,
  ) {
    switch (id) {
      case 'producto':
        return DataCell(
          SizedBox(
            width: 180,
            child: Text(
              _etiquetaProductoPorMoneda(report),
              overflow: TextOverflow.visible,
              softWrap: true,
              maxLines: 2,
              style: TextStyle(
                fontWeight: FontWeight.w500,
                fontSize: 13,
                color: report.esPrecioLista ? AppColors.info : null,
              ),
            ),
          ),
        );
      case 'moneda':
        return DataCell(
          Text(
            report.moneda,
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              color: AppColors.primary,
            ),
          ),
        );
      case 'precio':
        return DataCell(
          Text(
            _formatearNativo(report.precioVentaNativo, report.moneda),
            style: const TextStyle(color: AppColors.info),
          ),
        );
      case 'cantidad':
        return DataCell(
          Text(
            report.cantidadFormateada.isNotEmpty
                ? report.cantidadFormateada
                : _formatCantidadDecimal(report.totalVendido),
            style: const TextStyle(color: AppColors.primary),
          ),
        );
      case 'totalVenta':
        return DataCell(
          Text(
            _formatearNativo(report.ingresosNativos, report.moneda),
            style: const TextStyle(
              color: AppColors.success,
              fontWeight: FontWeight.bold,
            ),
          ),
        );
      case 'costoUnit':
        final sinUtilidad = !report.utilidadDisponible;
        return DataCell(
          sinUtilidad
              ? Text(
                  report.precioCostoUsd > 0 ? 'sin tasa/costo' : '—',
                  style: TextStyle(
                    color: Colors.orange.shade800,
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
                  ),
                )
              : Text(
                  _formatearNativo(report.precioCostoNativo, report.moneda),
                  style: const TextStyle(color: AppColors.warning),
                ),
        );
      case 'totalCosto':
        final sinUtilidad = !report.utilidadDisponible;
        return DataCell(
          sinUtilidad
              ? Text('—', style: TextStyle(color: Colors.orange.shade800))
              : Text(
                  _formatearNativo(report.costoNativo, report.moneda),
                  style: const TextStyle(
                    color: AppColors.warning,
                    fontWeight: FontWeight.w500,
                  ),
                ),
        );
      case 'ganancia':
        final sinUtilidad = !report.utilidadDisponible;
        final ganancia = report.gananciaNativa ?? 0.0;
        return DataCell(
          Text(
            sinUtilidad ? '—' : _formatearNativo(ganancia, report.moneda),
            style: TextStyle(
              color: sinUtilidad
                  ? Colors.grey
                  : (ganancia >= 0 ? AppColors.success : AppColors.error),
              fontWeight: FontWeight.bold,
            ),
          ),
        );
    }
    return const DataCell(Text('—'));
  }

  DataCell _buildProductReportTotalCell(String id, TotalesPorMonedaProducto t) {
    switch (id) {
      case 'producto':
        return DataCell(
          Text(
            'TOTAL ${t.moneda}',
            style: const TextStyle(
              fontWeight: FontWeight.bold,
              color: AppColors.primary,
            ),
          ),
        );
      case 'moneda':
        return DataCell(
          Text(t.moneda, style: const TextStyle(fontWeight: FontWeight.bold)),
        );
      case 'precio':
        return const DataCell(Text('-'));
      case 'cantidad':
        return DataCell(
          Text(
            _formatCantidadDecimal(t.cantidadBase),
            style: const TextStyle(
              fontWeight: FontWeight.bold,
              color: AppColors.primary,
            ),
          ),
        );
      case 'totalVenta':
        return DataCell(
          Text(
            _formatearNativo(t.ingresos, t.moneda),
            style: const TextStyle(
              fontWeight: FontWeight.bold,
              color: AppColors.success,
            ),
          ),
        );
      case 'costoUnit':
        return const DataCell(Text('-'));
      case 'totalCosto':
        return DataCell(
          Text(
            _formatearNativo(t.costo, t.moneda),
            style: const TextStyle(
              fontWeight: FontWeight.bold,
              color: AppColors.warning,
            ),
          ),
        );
      case 'ganancia':
        return DataCell(
          Text(
            _formatearNativo(t.ganancia, t.moneda),
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: (t.ganancia ?? 0) >= 0
                  ? AppColors.success
                  : AppColors.error,
            ),
          ),
        );
    }
    return const DataCell(Text('-'));
  }

  /// Barra de botones para mostrar u ocultar columnas. La columna
  /// [mandatoryId] se muestra como ficha bloqueada: nunca se puede quitar.
  Widget _buildColumnVisibilityBar({
    required List<String> ids,
    required String Function(String) labelFor,
    required bool Function(String) isVisible,
    required String mandatoryId,
    required ValueChanged<String> onToggle,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Columnas visibles',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final id in ids)
                if (id == mandatoryId)
                  Tooltip(
                    message: 'La columna ${labelFor(id)} siempre está visible',
                    child: Chip(
                      avatar: const Icon(
                        Icons.lock_outline,
                        size: 16,
                        color: AppColors.primary,
                      ),
                      label: Text(labelFor(id)),
                      labelStyle: const TextStyle(
                        fontWeight: FontWeight.w600,
                        color: AppColors.primary,
                      ),
                      backgroundColor: AppColors.primary.withValues(
                        alpha: 0.10,
                      ),
                      side: BorderSide(
                        color: AppColors.primary.withValues(alpha: 0.35),
                      ),
                      visualDensity: VisualDensity.compact,
                    ),
                  )
                else
                  Tooltip(
                    message: isVisible(id)
                        ? 'Ocultar columna'
                        : 'Mostrar columna',
                    child: FilterChip(
                      key: ValueKey('columna-$id'),
                      label: Text(labelFor(id)),
                      selected: isVisible(id),
                      onSelected: (_) => onToggle(id),
                      selectedColor: AppColors.primary.withValues(alpha: 0.14),
                      checkmarkColor: AppColors.primary,
                      side: BorderSide(
                        color: isVisible(id)
                            ? AppColors.primary.withValues(alpha: 0.4)
                            : AppColors.border,
                      ),
                      labelStyle: TextStyle(
                        fontWeight: isVisible(id)
                            ? FontWeight.w600
                            : FontWeight.normal,
                        color: isVisible(id)
                            ? AppColors.primary
                            : AppColors.textSecondary,
                      ),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildProductSalesReport() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    'Reporte de Ventas por Producto',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _isLoadingProducts
                      ? null
                      : () {
                          setState(() {
                            _useCurrentProductPrices =
                                !_useCurrentProductPrices;
                          });
                          _loadProductSalesData();
                        },
                  icon: Icon(
                    _useCurrentProductPrices ? Icons.update : Icons.history,
                  ),
                  label: Text(
                    _useCurrentProductPrices
                        ? 'Precios de lista actuales'
                        : 'Precios cobrados',
                  ),
                ),
              ],
            ),
          ),
          if (_isLoadingProducts)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Center(
                child: CircularProgressIndicator(color: AppColors.primary),
              ),
            )
          else if (_productSalesError != null)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Row(
                children: [
                  const Icon(Icons.cloud_off, color: AppColors.error),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Reporte de ventas no disponible',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'No se pudo cargar para el período seleccionado. '
                          'Los importes anteriores se ocultaron para no '
                          'confundirlos con el período actual.',
                          style: TextStyle(
                            color: AppColors.textSecondary,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _loadProductSalesData,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Reintentar'),
                  ),
                ],
              ),
            )
          else if (_productSalesByMoneda.isEmpty)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Center(
                child: Text(
                  'No hay datos de ventas para el período seleccionado',
                  style: TextStyle(color: AppColors.textSecondary),
                ),
              ),
            )
          else ...[
            LayoutBuilder(
              builder: (context, constraints) {
                final columnas = [
                  for (final id in _productReportColumnIds)
                    if (_isProductReportColumnVisible(id)) id,
                ];
                final anchoMinimo = columnas.fold<double>(
                  0,
                  (suma, id) => suma + _productReportColumnMinWidth(id),
                );
                final disponible = constraints.maxWidth.isFinite
                    ? constraints.maxWidth
                    : 0.0;
                // En escritorio las columnas se reparten todo el ancho de la
                // tarjeta; si no caben, la tabla se desplaza en horizontal.
                final factor = anchoMinimo > 0 && disponible > anchoMinimo
                    ? disponible / anchoMinimo
                    : 1.0;
                final anchoTabla = anchoMinimo * factor;
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(
                    width: anchoTabla,
                    child: DataTable(
                      columnSpacing: 12,
                      columns: [
                        for (final id in columnas)
                          _buildProductReportDataColumn(
                            id,
                            _productReportColumnMinWidth(id) * factor,
                          ),
                      ],
                      rows: [
                        ..._sortedProductSalesByMoneda.map((report) {
                          return DataRow(
                            onSelectChanged: (_) =>
                                _showProductChronologicalReport(
                                  report.toCupReport(),
                                ),
                            cells: [
                              for (final id in columnas)
                                _buildProductReportDataCell(id, report),
                            ],
                          );
                        }),
                        // Un total por moneda: nunca un total único que mezcle CUP+USD.
                        for (final t in _totalesPorMoneda)
                          DataRow(
                            color: WidgetStateProperty.all(
                              AppColors.primary.withValues(alpha: 0.08),
                            ),
                            cells: [
                              for (final id in columnas)
                                _buildProductReportTotalCell(id, t),
                            ],
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
            _buildColumnVisibilityBar(
              ids: _productReportColumnIds,
              labelFor: _productReportColumnLabel,
              isVisible: _isProductReportColumnVisible,
              mandatoryId: 'producto',
              onToggle: _toggleProductReportColumn,
            ),
          ],
        ],
      ),
    );
  }

  List<String> get _analysisColumnIds => [
    'producto',
    'tasa',
    if (_canViewGanancias) 'costoUsd',
    'ventaUsd',
    if (_canViewGanancias) 'costoCup',
    'ventaCup',
    if (_canViewGanancias) ...['gananciaUsd', 'gananciaCup', 'porcGanancia'],
  ];

  String _analysisColumnLabel(String id) {
    switch (id) {
      case 'producto':
        return 'Producto';
      case 'tasa':
        return 'Tasa de Cambio USD';
      case 'costoUsd':
        return 'Precio Costo USD';
      case 'ventaUsd':
        return 'Precio Venta USD';
      case 'costoCup':
        return 'Precio Costo CUP';
      case 'ventaCup':
        return 'Precio Venta CUP';
      case 'gananciaUsd':
        return 'Ganancia USD';
      case 'gananciaCup':
        return 'Ganancia CUP';
      case 'porcGanancia':
        return '% Ganancia';
    }
    return id;
  }

  double _analysisColumnMinWidth(String id) {
    switch (id) {
      case 'producto':
        return 220;
      case 'tasa':
      case 'costoUsd':
      case 'ventaUsd':
      case 'costoCup':
      case 'ventaCup':
        return 140;
      case 'gananciaUsd':
      case 'gananciaCup':
        return 130;
      case 'porcGanancia':
        return 110;
    }
    return 120;
  }

  bool _isAnalysisColumnVisible(String id) {
    if (id == 'producto') return true;
    return !_hiddenAnalysisColumns.contains(id);
  }

  void _toggleAnalysisColumn(String id) {
    if (id == 'producto') return;
    setState(() {
      if (_hiddenAnalysisColumns.contains(id)) {
        _hiddenAnalysisColumns.remove(id);
      } else {
        _hiddenAnalysisColumns.add(id);
      }
    });
  }

  Widget _buildAnalysisCell(String id, ProductAnalysis analysis) {
    switch (id) {
      case 'producto':
        return SizedBox(
          width: 200,
          child: Text(
            analysis.nombreProducto,
            overflow: TextOverflow.visible,
            softWrap: true,
            maxLines: 2,
            style: const TextStyle(fontWeight: FontWeight.w500, fontSize: 13),
          ),
        );
      case 'tasa':
        return Text(
          '\$${analysis.valorUsd.toStringAsFixed(2)}',
          style: const TextStyle(color: AppColors.textSecondary),
        );
      case 'costoUsd':
        return Text(
          '\$${analysis.precioCostoUsd.toStringAsFixed(4)}',
          style: const TextStyle(color: AppColors.warning),
        );
      case 'ventaUsd':
        return Text(
          '\$${analysis.precioVentaUsd.toStringAsFixed(4)}',
          style: const TextStyle(color: AppColors.info),
        );
      case 'costoCup':
        return Text(
          '\$${analysis.precioCostoCup.toStringAsFixed(2)}',
          style: const TextStyle(color: AppColors.warning),
        );
      case 'ventaCup':
        return Text(
          '\$${analysis.precioVentaCup.toStringAsFixed(2)}',
          style: const TextStyle(color: AppColors.success),
        );
      case 'gananciaUsd':
        return Text(
          '\$${analysis.gananciaUsd.toStringAsFixed(4)}',
          style: TextStyle(
            color: analysis.gananciaUsd >= 0
                ? AppColors.success
                : AppColors.error,
            fontWeight: FontWeight.bold,
          ),
        );
      case 'gananciaCup':
        return Text(
          '\$${analysis.gananciaCup.toStringAsFixed(2)}',
          style: TextStyle(
            color: analysis.gananciaCup >= 0
                ? AppColors.success
                : AppColors.error,
            fontWeight: FontWeight.bold,
          ),
        );
      case 'porcGanancia':
        return Text(
          '${analysis.porcGananciaCup.toStringAsFixed(1)}%',
          style: TextStyle(
            color: analysis.porcGananciaCup >= 0
                ? AppColors.success
                : AppColors.error,
            fontWeight: FontWeight.bold,
          ),
        );
    }
    return const SizedBox.shrink();
  }

  Widget _buildProductAnalysisTable() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'Análisis de Productos',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
          ),
          if (_isLoadingAnalysis)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Center(
                child: CircularProgressIndicator(color: AppColors.primary),
              ),
            )
          else if (_productAnalysis.isEmpty)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Center(
                child: Text(
                  'No hay datos de productos disponibles',
                  style: TextStyle(color: AppColors.textSecondary),
                ),
              ),
            )
          else
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final columnas = [
                          for (final id in _analysisColumnIds)
                            if (_isAnalysisColumnVisible(id)) id,
                        ];
                        final anchoMinimo = columnas.fold<double>(
                          0,
                          (suma, id) => suma + _analysisColumnMinWidth(id),
                        );
                        const rellenoHorizontal = 32.0;
                        final disponible =
                            constraints.maxWidth - rellenoHorizontal;
                        // En escritorio las columnas se reparten todo el ancho
                        // disponible; si no caben, la tabla se desplaza.
                        final factor =
                            anchoMinimo > 0 && disponible > anchoMinimo
                            ? disponible / anchoMinimo
                            : 1.0;
                        final anchoColumnas = anchoMinimo * factor;
                        final ancho = anchoColumnas + rellenoHorizontal;

                        Widget fila(List<Widget> celdas, {Color? fondo}) {
                          return Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: fondo,
                              border: const Border(
                                bottom: BorderSide(color: AppColors.border),
                              ),
                            ),
                            child: Row(
                              children: [
                                for (var i = 0; i < celdas.length; i++)
                                  SizedBox(
                                    width:
                                        _analysisColumnMinWidth(columnas[i]) *
                                        factor,
                                    child: Align(
                                      alignment: Alignment.centerLeft,
                                      child: celdas[i],
                                    ),
                                  ),
                              ],
                            ),
                          );
                        }

                        return Scrollbar(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: SizedBox(
                              width: ancho,
                              child: Column(
                                children: [
                                  fila(
                                    [
                                      for (final id in columnas)
                                        Text(
                                          _analysisColumnLabel(id),
                                          style: const TextStyle(
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                    ],
                                    fondo: AppColors.primary.withValues(
                                      alpha: 0.06,
                                    ),
                                  ),
                                  Expanded(
                                    child: ListView.builder(
                                      itemCount: _productAnalysis.length,
                                      itemBuilder: (context, index) {
                                        final analysis =
                                            _productAnalysis[index];
                                        return fila([
                                          for (final id in columnas)
                                            _buildAnalysisCell(id, analysis),
                                        ]);
                                      },
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  _buildColumnVisibilityBar(
                    ids: _analysisColumnIds,
                    labelFor: _analysisColumnLabel,
                    isVisible: _isAnalysisColumnVisible,
                    mandatoryId: 'producto',
                    onToggle: _toggleAnalysisColumn,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildResumenUsuarioCard(ResumenTpvUsuario resumen) {
    final vendor = resumen.resumen;
    final statusColor = _getVendorStatusColor(vendor.status);
    final statusIcon = _getVendorStatusIcon(vendor.status);
    final variasMonedas = _hayVariasMonedasEnFilas(vendor.desgloseMonedas);
    final abiertos = resumen.turnosAbiertos;
    final etiquetaAbiertos = abiertos == 1 ? '1 abierto' : '$abiertos abiertos';
    final tpvs = resumen.nombresTpv;
    final cierre = vendor.fechaCierre;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: ExpansionTile(
        leading: CircleAvatar(
          backgroundColor: statusColor.withOpacity(0.1),
          child: Icon(Icons.point_of_sale, color: statusColor),
        ),
        title: Text(
          vendor.nombreCompleto,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${resumen.turnos.length} turnos · $etiquetaAbiertos',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.primary,
              ),
            ),
            if (tpvs.isNotEmpty)
              Text(
                tpvs.join(' · '),
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppColors.primary,
                ),
              ),
            Text(
              '${_formatDateTime(vendor.periodoInicio)}'
              ' → '
              '${cierre != null ? _formatDateTime(cierre) : 'en curso'}',
              style: const TextStyle(
                fontSize: 11,
                color: AppColors.textSecondary,
              ),
            ),
            Text(
              variasMonedas
                  ? '${vendor.totalVentas} ventas • '
                        '${_formatDesglosePorMoneda({for (final f in vendor.desgloseMonedas) f.moneda: f.importeNativo})}'
                  : '${vendor.totalVentas} ventas • \$${vendor.totalDineroGeneral.toStringAsFixed(2)}',
            ),
            Text(
              '${vendor.totalProductosVendidos.toStringAsFixed(0)} productos vendidos',
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ),
        trailing: Icon(statusIcon, color: statusColor),
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                ..._filasMedioTurno(vendor, variasMonedas),
                _buildVendorDetailRow(
                  'Productos diferentes',
                  '${vendor.productosDiferentesVendidos}',
                  AppColors.primary,
                ),
                _buildVendorDetailRow(
                  'Primera venta',
                  vendor.totalVentas > 0
                      ? _formatDateTime(vendor.primeraVenta)
                      : '—',
                  AppColors.textSecondary,
                ),
                _buildVendorDetailRow(
                  'Última venta',
                  vendor.totalVentas > 0
                      ? _formatDateTime(vendor.ultimaVenta)
                      : '—',
                  AppColors.textSecondary,
                ),
                if (vendor.egresosPorMoneda.isNotEmpty)
                  for (final e in vendor.egresosPorMoneda.entries)
                    _buildVendorDetailRow(
                      'Total egresos (${e.key})',
                      _formatMontoNativo(e.value, e.key),
                      AppColors.error,
                    )
                else
                  _buildVendorDetailRow(
                    'Total Egresos',
                    '\$${vendor.totalEgresos.toStringAsFixed(2)}',
                    AppColors.error,
                  ),
                if (variasMonedas) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    decoration: BoxDecoration(
                      border: Border.all(color: AppColors.border),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Padding(
                          padding: EdgeInsets.fromLTRB(12, 12, 12, 4),
                          child: Text(
                            'Desglose por divisa',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        _buildPorMonedaTable(vendor.desgloseMonedas),
                        _buildPorMonedaConsolidado(vendor.desgloseMonedas),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () => _showTurnosDeUsuario(resumen),
                    icon: const Icon(Icons.list_alt, size: 16),
                    label: Text('Ver turnos (${resumen.turnos.length})'),
                  ),
                ),
                const SizedBox(height: 8),
                _botonesDetalleVendedor(vendor, turnos: resumen.turnos),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _showTurnosDeUsuario(ResumenTpvUsuario resumen) {
    final nombre = resumen.resumen.nombreCompleto;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => DraggableScrollableSheet(
        initialChildSize: 0.85,
        maxChildSize: 0.95,
        minChildSize: 0.45,
        builder: (context, scrollController) => Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
          ),
          child: Column(
            children: [
              Container(
                margin: const EdgeInsets.symmetric(vertical: 8),
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey[300],
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Turnos de $nombre',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: ListView.builder(
                  controller: scrollController,
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                  itemCount: resumen.turnos.length,
                  itemBuilder: (context, index) =>
                      _buildVendorCard(resumen.turnos[index]),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildVendorCard(SalesVendorReport vendor) {
    final statusColor = _getVendorStatusColor(vendor.status);
    final statusIcon = _getVendorStatusIcon(vendor.status);
    final turnoLabel = vendor.esPorTurno
        ? '${vendor.turnoAbierto ? 'Turno abierto' : 'Turno cerrado'}'
              '${vendor.tpvNombre != null ? ' · ${vendor.tpvNombre}' : ''}'
        : null;
    final turnoRango = vendor.esPorTurno
        ? '${_formatDateTime(vendor.periodoInicio)}'
              ' → '
              '${vendor.fechaCierre != null ? _formatDateTime(vendor.fechaCierre!) : 'en curso'}'
        : null;

    // Con más de una divisa el subtítulo y el efectivo/transferencia salen del
    // desglose. `totalDineroEfectivo` suma montos nativos (90.200 CUP + 132 USD
    // = 90.332) y el `$` de esa cifra se lee como CUP. El pie de la tabla es
    // el único total: suma `importeConsolidado`, que ya está en una divisa.
    final variasMonedas = _hayVariasMonedasEnFilas(vendor.desgloseMonedas);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: ExpansionTile(
        leading: CircleAvatar(
          backgroundColor: statusColor.withOpacity(0.1),
          child: Icon(
            vendor.esPorTurno ? Icons.point_of_sale : Icons.person,
            color: statusColor,
          ),
        ),
        title: Text(
          vendor.nombreCompleto,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (turnoLabel != null)
              Text(
                turnoLabel,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppColors.primary,
                ),
              ),
            if (turnoRango != null)
              Text(
                turnoRango,
                style: const TextStyle(
                  fontSize: 11,
                  color: AppColors.textSecondary,
                ),
              ),
            Text(
              variasMonedas
                  // Cada divisa con su importe nativo: las monedas no se
                  // mezclan en una sola cifra. El consolidado queda solo en el
                  // pie de la tabla «Desglose por divisa».
                  ? '${vendor.totalVentas} ventas • '
                        '${_formatDesglosePorMoneda({for (final f in vendor.desgloseMonedas) f.moneda: f.importeNativo})}'
                  : '${vendor.totalVentas} ventas • \$${vendor.totalDineroGeneral.toStringAsFixed(2)}',
            ),
            Text(
              '${vendor.totalProductosVendidos.toStringAsFixed(0)} productos vendidos',
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ),
        trailing: Icon(statusIcon, color: statusColor),
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                if (vendor.esPorTurno) ...[
                  _buildVendorDetailRow(
                    'TPV',
                    vendor.tpvNombre ?? 'TPV #${vendor.idTpv}',
                    AppColors.primary,
                  ),
                  _buildVendorDetailRow(
                    'Turno #${vendor.idTurno}',
                    vendor.turnoAbierto ? 'Abierto' : 'Cerrado',
                    vendor.turnoAbierto
                        ? AppColors.success
                        : AppColors.textSecondary,
                  ),
                  _buildVendorDetailRow(
                    'Apertura',
                    _formatDateTime(vendor.periodoInicio),
                    AppColors.textSecondary,
                  ),
                  _buildVendorDetailRow(
                    'Cierre',
                    vendor.fechaCierre != null
                        ? _formatDateTime(vendor.fechaCierre!)
                        : 'En curso',
                    AppColors.textSecondary,
                  ),
                ],
                ..._filasMedioTurno(vendor, variasMonedas),
                _buildVendorDetailRow(
                  'Productos diferentes',
                  '${vendor.productosDiferentesVendidos}',
                  AppColors.primary,
                ),
                _buildVendorDetailRow(
                  'Primera venta',
                  vendor.totalVentas > 0
                      ? _formatDateTime(vendor.primeraVenta)
                      : '—',
                  AppColors.textSecondary,
                ),
                _buildVendorDetailRow(
                  'Última venta',
                  vendor.totalVentas > 0
                      ? _formatDateTime(vendor.ultimaVenta)
                      : '—',
                  AppColors.textSecondary,
                ),
                // Los egresos van siempre por divisa nativa. Antes, con una sola
                // moneda de venta (p. ej. solo USD) se pintaba `totalEgresos`
                // que solo guarda CUP → un egreso de 20 USD salía como $0.00.
                if (vendor.egresosPorMoneda.isNotEmpty)
                  for (final e in vendor.egresosPorMoneda.entries)
                    _buildVendorDetailRow(
                      'Total egresos (${e.key})',
                      _formatMontoNativo(e.value, e.key),
                      AppColors.error,
                    )
                else
                  _buildVendorDetailRow(
                    'Total Egresos',
                    '\$${vendor.totalEgresos.toStringAsFixed(2)}',
                    AppColors.error,
                  ),
                // Desglose por divisa del turno. Reutiliza la misma tabla y el
                // mismo pie consolidado que la pestaña «Por moneda», pero con
                // las filas del informe del turno. Solo se pinta con más de una
                // divisa: con una sola la tarjeta queda como estaba.
                if (variasMonedas) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    decoration: BoxDecoration(
                      border: Border.all(color: AppColors.border),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Padding(
                          padding: EdgeInsets.fromLTRB(12, 12, 12, 4),
                          child: Text(
                            'Desglose por divisa',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        _buildPorMonedaTable(vendor.desgloseMonedas),
                        _buildPorMonedaConsolidado(vendor.desgloseMonedas),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                _botonesDetalleVendedor(vendor),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Efectivo y transferencia de la tarjeta.
  ///
  /// Si hay `desglose_monedas` o egresos por divisa, cada moneda va en su fila
  /// (también cuando solo hubo USD): así un egreso USD se resta del efectivo
  /// USD y no del total CUP vacío. Sin desglose se conservan las dos cifras
  /// escalares de siempre.
  List<Widget> _filasMedioTurno(SalesVendorReport vendor, bool variasMonedas) {
    final usarDesglose =
        vendor.desgloseMonedas.isNotEmpty || vendor.egresosPorMoneda.isNotEmpty;
    if (!usarDesglose) {
      return [
        _buildVendorDetailRow(
          'Efectivo en Caja',
          '\$${(vendor.totalDineroEfectivo - vendor.totalEgresos).toStringAsFixed(2)}',
          AppColors.success,
        ),
        _buildVendorDetailRow(
          'Transferencia',
          '\$${vendor.totalDineroTransferencia.toStringAsFixed(2)}',
          AppColors.info,
        ),
      ];
    }

    final efectivos = efectivoCobradoPorDivisa(
      vendor.desgloseMonedas,
      egresos: vendor.totalEgresos,
      monedaBase: _monedaBase,
      egresosPorMoneda: vendor.egresosPorMoneda,
    );
    final digitales = digitalCobradoPorDivisa(vendor.desgloseMonedas);
    // Una sola divisa: etiquetas cortas como antes, con el código al monto.
    final etiquetaEfectivo = variasMonedas
        ? (String m) => 'Efectivo en caja ($m)'
        : (_) => 'Efectivo en Caja';
    final etiquetaDigital = variasMonedas
        ? (String m) => 'Transferencia ($m)'
        : (_) => 'Transferencia';
    return [
      for (final linea in efectivos)
        _buildVendorDetailRow(
          etiquetaEfectivo(linea.moneda),
          _formatMontoNativo(linea.importe, linea.moneda),
          AppColors.success,
        ),
      if (efectivos.isEmpty)
        _buildVendorDetailRow(
          'Efectivo en Caja',
          _formatMontoNativo(-vendor.totalEgresos, _monedaBase),
          AppColors.success,
        ),
      for (final linea in digitales)
        _buildVendorDetailRow(
          etiquetaDigital(linea.moneda),
          _formatMontoNativo(linea.importe, linea.moneda),
          AppColors.info,
        ),
      if (digitales.isEmpty)
        _buildVendorDetailRow(
          'Transferencia',
          _formatMontoNativo(0, _monedaBase),
          AppColors.info,
        ),
    ];
  }

  Widget _buildVendorDetailRow(String label, String value, Color color) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(color: AppColors.textSecondary)),
          Text(
            value,
            style: TextStyle(fontWeight: FontWeight.w600, color: color),
          ),
        ],
      ),
    );
  }

  Color _getVendorStatusColor(String status) {
    switch (status) {
      case 'activo':
        return AppColors.success;
      case 'reciente':
        return AppColors.warning;
      case 'inactivo':
        return AppColors.error;
      default:
        return AppColors.textSecondary;
    }
  }

  IconData _getVendorStatusIcon(String status) {
    switch (status) {
      case 'activo':
        return Icons.check_circle;
      case 'reciente':
        return Icons.schedule;
      case 'inactivo':
        return Icons.cancel;
      default:
        return Icons.help_outline;
    }
  }

  String _formatDateTime(DateTime dateTime) {
    final localDateTime = dateTime.toLocal();
    return DateFormat('dd/MM/yyyy HH:mm').format(localDateTime);
  }

  Widget _buildSalesChart() {
    return Container(
      height: 200,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Tendencia de Ventas',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 16),
          Expanded(
            child: LineChart(
              LineChartData(
                gridData: FlGridData(show: false),
                titlesData: FlTitlesData(show: false),
                borderData: FlBorderData(show: false),
                lineBarsData: [
                  LineChartBarData(
                    spots: List.generate(
                      7,
                      (index) => FlSpot(
                        index.toDouble(),
                        (index * 100 + 200).toDouble(),
                      ),
                    ),
                    isCurved: true,
                    color: AppColors.primary,
                    barWidth: 3,
                    dotData: FlDotData(show: false),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopProducts() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'Productos Más Vendidos',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
          ),
          ...List.generate(
            5,
            (index) => ListTile(
              leading: CircleAvatar(
                backgroundColor: AppColors.primary.withOpacity(0.1),
                child: Text(
                  '${index + 1}',
                  style: const TextStyle(
                    color: AppColors.primary,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              title: Text('Producto ${index + 1}'),
              subtitle: Text('${50 - index * 5} unidades vendidas'),
              trailing: Text(
                '\$${(1000 - index * 100).toStringAsFixed(2)}',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPeriodSelector({
    bool showDateBasisFilter = false,
    bool? expanded,
    VoidCallback? onToggle,
  }) {
    final plegable = showDateBasisFilter || onToggle != null;
    final isExpanded =
        expanded ?? (showDateBasisFilter ? _filtersExpanded : true);
    final dateBasisLabel = switch (_productDateFilterMode) {
      'completado' => 'Fecha de completado',
      'turnos_abiertos' => 'Turnos abiertos',
      _ => 'Fecha de creación',
    };

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap:
                onToggle ??
                (showDateBasisFilter
                    ? () => setState(() => _filtersExpanded = !_filtersExpanded)
                    : null),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  const Icon(Icons.filter_list, color: AppColors.primary),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Filtros',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          showDateBasisFilter
                              ? '${_formatDateRangeLabel()} · $dateBasisLabel'
                              : _formatDateRangeLabel(),
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey[600],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (plegable)
                    Icon(
                      isExpanded ? Icons.expand_less : Icons.expand_more,
                      color: AppColors.primary,
                    )
                  else
                    const Icon(Icons.date_range, color: AppColors.primary),
                ],
              ),
            ),
          ),
          if (isExpanded) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Rango de fechas',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  GestureDetector(
                    onTap: _showDateRangePicker,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        vertical: 10,
                        horizontal: 12,
                      ),
                      decoration: BoxDecoration(
                        border: Border.all(color: AppColors.border),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            _formatDateRangeLabel(),
                            style: const TextStyle(fontSize: 14),
                          ),
                          const Icon(
                            Icons.calendar_today,
                            size: 18,
                            color: AppColors.primary,
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (showDateBasisFilter) ...[
                    const SizedBox(height: 16),
                    const Text(
                      'Filtrar ventas por',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: _buildDateBasisChip(
                            label: 'Creación',
                            subtitle: 'Fecha de la orden',
                            value: 'creacion',
                            icon: Icons.add_circle_outline,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _buildDateBasisChip(
                            label: 'Completado',
                            subtitle: 'Hist. de estados',
                            value: 'completado',
                            icon: Icons.check_circle_outline,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _buildDateBasisChip(
                            label: 'Turnos',
                            subtitle: 'Igual que TPVs',
                            value: 'turnos_abiertos',
                            icon: Icons.point_of_sale,
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDateBasisChip({
    required String label,
    required String subtitle,
    required String value,
    required IconData icon,
  }) {
    final active = _productDateFilterMode == value;
    return GestureDetector(
      onTap: () {
        if (_productDateFilterMode == value) return;
        setState(() => _productDateFilterMode = value);
        _loadProductSalesData();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: active ? AppColors.primary.withOpacity(0.12) : Colors.grey[50],
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: active ? AppColors.primary : AppColors.border,
            width: active ? 1.5 : 1,
          ),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 18,
              color: active ? AppColors.primary : Colors.grey[600],
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: active
                          ? AppColors.primary
                          : const Color(0xFF374151),
                    ),
                  ),
                  Text(
                    subtitle,
                    style: TextStyle(fontSize: 11, color: Colors.grey[600]),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showDateRangePicker() async {
    final DateTimeRange? picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 365)),
      initialDateRange: DateTimeRange(start: _startDate, end: _endDate),
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: Theme.of(
              context,
            ).colorScheme.copyWith(primary: AppColors.primary),
          ),
          child: child!,
        );
      },
    );

    if (picked != null) {
      setState(() {
        // Ensure start date is at 00:00:00
        _startDate = DateTime(
          picked.start.year,
          picked.start.month,
          picked.start.day,
          0,
          0,
          0,
        );
        // Ensure end date is at 23:59:59
        _endDate = DateTime(
          picked.end.year,
          picked.end.month,
          picked.end.day,
          23,
          59,
          59,
        );
      });

      // Reload data with new date range
      _loadProductSalesData(); // encadena _loadSupplierReports internamente
      _loadVendorReports();
      _loadProductAnalysis();
      // El bloque «Por moneda» de «Tiempo Real»/«Proveedores» cachea el período:
      // si no se invalida, mostraría las divisas del rango anterior. La recarga
      // la vuelve a pedir el propio bloque en cuanto la pestaña se repinta.
      setState(() {
        _monedasCompartidasFuture = null;
        _consultaMonedasCompartida = null;
      });
      // Solo se recarga si el usuario está mirando la pestaña: si no, se pide al
      // abrirla (_onTabChanged) y no se paga una RPC que nadie va a mirar.
      if (_logicalTabIndex == _monedaTabIndex) {
        _loadVentasPorMoneda();
      }
    }
  }

  Widget _botonesDetalleVendedor(
    SalesVendorReport vendor, {
    List<SalesVendorReport>? turnos,
  }) {
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: ElevatedButton.icon(
                onPressed: () =>
                    _showVendorEgresosDetail(vendor, turnos: turnos),
                icon: const Icon(Icons.receipt_long, size: 16),
                label: const Text('Egresos', style: TextStyle(fontSize: 12)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: ElevatedButton.icon(
                onPressed: () =>
                    _showVendorOrdersDetail(vendor, turnos: turnos),
                icon: const Icon(Icons.shopping_cart, size: 16),
                label: const Text('Órdenes', style: TextStyle(fontSize: 12)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.info,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: ElevatedButton.icon(
                onPressed: () =>
                    _showVendorTransferenciasDetail(vendor, turnos: turnos),
                icon: const Icon(Icons.account_balance, size: 16),
                label: const Text(
                  'Transferencias',
                  style: TextStyle(fontSize: 12),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.success,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: ElevatedButton.icon(
                onPressed: () =>
                    _showVendorOrdenesPendientesDetail(vendor, turnos: turnos),
                icon: const Icon(Icons.pending_actions, size: 16),
                label: const Text(
                  'Órdenes Pendientes',
                  style: TextStyle(fontSize: 12),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.warning,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Future<List<CashDelivery>> _entregasDelAlcance(
    SalesVendorReport vendor, {
    List<SalesVendorReport>? turnos,
  }) async {
    if (turnos == null || turnos.length < 2) {
      return SalesService.getCashDeliveries(
        fechaInicio: vendor.periodoInicio,
        fechaFin: vendor.periodoFin,
        uuidUsuario: vendor.uuidUsuario,
        turnoId: vendor.idTurno,
      );
    }

    final listas = await Future.wait(
      turnos.map(
        (turno) => SalesService.getCashDeliveries(
          fechaInicio: turno.periodoInicio,
          fechaFin: turno.periodoFin,
          uuidUsuario: turno.uuidUsuario,
          turnoId: turno.idTurno,
        ),
      ),
    );
    return unirEntregasDeTurnos(listas.expand((entregas) => entregas));
  }

  /// Órdenes que caen en alguno de [turnos]. La ventana de la consulta es la
  /// unión de las ventanas; el corte fino es un rango por turno.
  Future<List<VendorOrder>> _ordenesUnionTurnos(
    List<SalesVendorReport> turnos, {
    int? idEstado,
  }) async {
    final rangosLista = await Future.wait(turnos.map(_rangoOperacionesTurno));
    final rangos = <int, RangoOperacionesTurno?>{};
    DateTime? desde;
    DateTime? hasta;
    for (var i = 0; i < turnos.length; i++) {
      final turno = turnos[i];
      final rango = rangosLista[i];
      final id = turno.idTurno;
      if (id != null) rangos[id] = rango;
      final inicio = turno.periodoInicio;
      final fin = _fechaHastaOrdenesTurno(turno, rango);
      if (desde == null || inicio.isBefore(desde)) desde = inicio;
      if (hasta == null || fin.isAfter(hasta)) hasta = fin;
    }

    final idsTpv = turnos
        .map((turno) => turno.idTpv)
        .whereType<int>()
        .where((id) => id > 0)
        .toSet();
    final raw = await SalesService.getVendorOrders(
      fechaDesde: desde!,
      fechaHasta: hasta!,
      uuidUsuario: turnos.first.uuidUsuario,
      idEstado: idEstado,
      idTpv: idsTpv.length == 1 ? idsTpv.single : null,
    );
    return raw
        .where(
          (order) => ordenCaeEnAlgunTurno(
            idOperacion: order.idOperacion,
            fechaOperacion: order.fechaOperacion,
            idTpv: order.idTpv,
            turnos: turnos,
            rangosPorTurno: rangos,
          ),
        )
        .toList();
  }

  void _showVendorEgresosDetail(
    SalesVendorReport vendor, {
    List<SalesVendorReport>? turnos,
  }) async {
    try {
      final deliveries = await _entregasDelAlcance(vendor, turnos: turnos);

      if (!mounted) return;

      showEgresosTurnoDialog(
        context: context,
        titulo: 'Egresos de ${vendor.nombreCompleto}',
        egresos: deliveries,
        monedaBase: _monedaBase,
        formatMonto: _formatMontoNativo,
        formatFecha: _formatDateTime,
      );
    } catch (e) {
      print('Error loading vendor egresos detail: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Error al cargar los egresos del vendedor'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  void _showVendorOrdersDetail(
    SalesVendorReport vendor, {
    List<SalesVendorReport>? turnos,
  }) async {
    try {
      final List<VendorOrder> orders;
      if (turnos != null && turnos.length > 1) {
        orders = await _ordenesUnionTurnos(turnos);
      } else {
        final rango = await _rangoOperacionesTurno(vendor);
        final ordersRaw = await SalesService.getVendorOrders(
          fechaDesde: vendor.periodoInicio,
          fechaHasta: _fechaHastaOrdenesTurno(vendor, rango),
          uuidUsuario: vendor.uuidUsuario,
        );
        orders = _filterOrdersForVendorTurno(ordersRaw, vendor, rango: rango);
      }

      if (!mounted) return;

      final completedOrders = orders.where(_isVendorOrderCompleted).toList();
      final paymentTotals = _calculateVendorPaymentTotals(completedOrders);
      final totalEfectivoOferta = paymentTotals.efectivoOferta;
      final totalEfectivoRegular = paymentTotals.efectivoRegular;
      final totalTransferencias = paymentTotals.transferencias;

      showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (context) => DraggableScrollableSheet(
          initialChildSize: 0.8,
          maxChildSize: 0.95,
          minChildSize: 0.5,
          builder: (context, scrollController) => Container(
            decoration: const BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
            ),
            child: Column(
              children: [
                // Handle
                Container(
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey[300],
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                // Header
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Órdenes de ${vendor.nombreCompleto}',
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF1F2937),
                              ),
                            ),
                            Text(
                              '${orders.length} órdenes encontradas',
                              style: TextStyle(
                                fontSize: 14,
                                color: Colors.grey[600],
                              ),
                            ),
                            const SizedBox(height: 8),
                            // Totales separados por tipo de pago
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                // Efectivo Oferta (tipo_pago = 1)
                                if (totalEfectivoOferta > 0)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.green.shade700.withOpacity(
                                        0.1,
                                      ),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: Colors.green.shade700
                                            .withOpacity(0.3),
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.local_offer,
                                          size: 16,
                                          color: Colors.green.shade700,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          'Efectivo (Oferta): \$${totalEfectivoOferta.toStringAsFixed(2)}',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: Colors.green.shade700,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                // Efectivo Regular (tipo_pago = 2)
                                if (totalEfectivoRegular > 0)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppColors.success.withOpacity(0.1),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: AppColors.success.withOpacity(
                                          0.3,
                                        ),
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.attach_money,
                                          size: 16,
                                          color: AppColors.success,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          'Efectivo (Regular): \$${totalEfectivoRegular.toStringAsFixed(2)}',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: AppColors.success,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                // Transferencias
                                if (totalTransferencias > 0)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppColors.info.withOpacity(0.1),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: AppColors.info.withOpacity(0.3),
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.account_balance,
                                          size: 16,
                                          color: AppColors.info,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          'Transfer: \$${totalTransferencias.toStringAsFixed(2)}',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: AppColors.info,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                            // Desglose por divisa: los tres chips de arriba
                            // suman importes nativos de divisas distintas, así
                            // que solo dicen la verdad mientras haya una única
                            // divisa. Con dos o más se añade el desglose; con
                            // una sola no se pinta nada y la cabecera queda
                            // exactamente como estaba.
                            if (_hayVariasMonedas(paymentTotals.totalPorMoneda))
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Por divisa',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.grey[700],
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      'Efectivo: ${_formatDesglosePorMoneda(paymentTotals.efectivoPorMoneda)}',
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                    Text(
                                      'Transferencias: ${_formatDesglosePorMoneda(paymentTotals.transferenciasPorMoneda)}',
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Exportar PDF',
                        onPressed: orders.isEmpty
                            ? null
                            : () => _exportVendorOrdersToPdf(
                                vendor: vendor,
                                orders: orders,
                              ),
                        icon: const Icon(
                          Icons.picture_as_pdf_outlined,
                          color: Colors.red,
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                // Content
                Expanded(
                  child: orders.isEmpty
                      ? const Center(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.shopping_cart_outlined,
                                size: 64,
                                color: Colors.grey,
                              ),
                              SizedBox(height: 16),
                              Text(
                                'No hay órdenes',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w500,
                                  color: Colors.grey,
                                ),
                              ),
                              SizedBox(height: 8),
                              Text(
                                'No se encontraron órdenes para este vendedor\nen el período seleccionado',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: Colors.grey),
                              ),
                            ],
                          ),
                        )
                      : ListView.builder(
                          controller: scrollController,
                          padding: const EdgeInsets.all(16),
                          itemCount: orders.length,
                          itemBuilder: (context, index) {
                            final order = orders[index];
                            return Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: Colors.grey[200]!),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withOpacity(0.05),
                                    blurRadius: 4,
                                    offset: const Offset(0, 2),
                                  ),
                                ],
                              ),
                              child: ExpansionTile(
                                tilePadding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 8,
                                ),
                                childrenPadding: const EdgeInsets.fromLTRB(
                                  16,
                                  0,
                                  16,
                                  16,
                                ),
                                title: Row(
                                  children: [
                                    Expanded(
                                      child: Row(
                                        children: [
                                          Flexible(
                                            child: Text(
                                              'Orden #${order.idOperacion}',
                                              style: const TextStyle(
                                                fontWeight: FontWeight.w600,
                                                fontSize: 16,
                                              ),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          _buildVendorPackageBadge(order),
                                        ],
                                      ),
                                    ),
                                    Flexible(
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: _getStatusColor(
                                            _estadoNombreOrden(order),
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            12,
                                          ),
                                        ),
                                        child: Text(
                                          _estadoNombreOrden(order),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                subtitle: Padding(
                                  padding: const EdgeInsets.only(top: 8),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      _buildDiscountRow(order),
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Row(
                                              children: [
                                                Icon(
                                                  Icons.attach_money,
                                                  size: 16,
                                                  color: AppColors.success,
                                                ),
                                                const SizedBox(width: 4),
                                                Flexible(
                                                  child: Text(
                                                    // Importe de la operación:
                                                    // CUP por construcción.
                                                    MonedaConsolidacionService.formatear(
                                                      order.totalOperacion,
                                                    ),
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: const TextStyle(
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      fontSize: 15,
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 8),
                                                Icon(
                                                  Icons.shopping_bag,
                                                  size: 16,
                                                  color: AppColors.info,
                                                ),
                                                const SizedBox(width: 4),
                                                Flexible(
                                                  child: Text(
                                                    '${order.cantidadItems} prod.',
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: const TextStyle(
                                                      fontSize: 14,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          Text(
                                            _formatOrderDate(
                                              order.fechaOperacion,
                                            ),
                                            style: TextStyle(
                                              color: Colors.grey[600],
                                              fontSize: 12,
                                            ),
                                          ),
                                        ],
                                      ),
                                      // Medios de pago
                                      if (order.detalles['pagos'] != null &&
                                          (order.detalles['pagos'] as List)
                                              .isNotEmpty) ...[
                                        const SizedBox(height: 8),
                                        Wrap(
                                          spacing: 6,
                                          runSpacing: 4,
                                          children: _buildPaymentMethodChips(
                                            order.detalles['pagos'] as List,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                children: [
                                  const Divider(),
                                  const SizedBox(height: 8),

                                  // Paquete (si hay paqueteria)
                                  _buildVendorPackageSection(order),

                                  // Cliente (oculto si hay paqueteria)
                                  if (order.detalles['cliente'] != null &&
                                      _getPackageInfoFromOrder(order) ==
                                          null) ...[
                                    Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Icon(
                                          Icons.person,
                                          size: 20,
                                          color: AppColors.primary,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              const Text(
                                                'Cliente:',
                                                style: TextStyle(
                                                  fontWeight: FontWeight.w600,
                                                  fontSize: 14,
                                                ),
                                              ),
                                              const SizedBox(height: 2),
                                              Text(
                                                order.detalles['cliente']['nombre_completo'] ??
                                                    'N/A',
                                                style: const TextStyle(
                                                  fontSize: 14,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 16),
                                  ],

                                  // Productos
                                  Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Icon(
                                        Icons.inventory_2,
                                        size: 20,
                                        color: AppColors.primary,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            const Text(
                                              'Productos:',
                                              style: TextStyle(
                                                fontWeight: FontWeight.w600,
                                                fontSize: 14,
                                              ),
                                            ),
                                            const SizedBox(height: 8),
                                            if (order.detalles['items'] != null)
                                              ...() {
                                                final uniqueItems =
                                                    _filterUniqueOrderItems(
                                                      order.detalles['items']
                                                          as List,
                                                    );

                                                return uniqueItems.map((item) {
                                                  final meta = _metaLineaOrden(
                                                    item,
                                                  );
                                                  return Container(
                                                    margin:
                                                        const EdgeInsets.only(
                                                          bottom: 6,
                                                        ),
                                                    padding:
                                                        const EdgeInsets.all(
                                                          12,
                                                        ),
                                                    decoration: BoxDecoration(
                                                      color: Colors.grey[50],
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                            8,
                                                          ),
                                                      border: Border.all(
                                                        color:
                                                            Colors.grey[200]!,
                                                      ),
                                                    ),
                                                    child: Row(
                                                      children: [
                                                        Expanded(
                                                          flex: 3,
                                                          child: Column(
                                                            crossAxisAlignment:
                                                                CrossAxisAlignment
                                                                    .start,
                                                            children: [
                                                              Text(
                                                                item['producto_nombre'] ??
                                                                    item['nombre'] ??
                                                                    'Producto',
                                                                style: const TextStyle(
                                                                  fontSize: 13,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .w500,
                                                                ),
                                                              ),
                                                              if (meta !=
                                                                  null) ...[
                                                                const SizedBox(
                                                                  height: 2,
                                                                ),
                                                                Text(
                                                                  meta,
                                                                  style: TextStyle(
                                                                    fontSize:
                                                                        11,
                                                                    color: Colors
                                                                        .grey[600],
                                                                  ),
                                                                ),
                                                              ],
                                                            ],
                                                          ),
                                                        ),
                                                        Expanded(
                                                          flex: 1,
                                                          child: Text(
                                                            'x${_formatCantidadDecimal(item['cantidad'])}',
                                                            textAlign: TextAlign
                                                                .center,
                                                            style: TextStyle(
                                                              fontSize: 13,
                                                              color: Colors
                                                                  .grey[600],
                                                            ),
                                                          ),
                                                        ),
                                                        Expanded(
                                                          flex: 1,
                                                          child: Text(
                                                            _formatoImporteLineaOrden(
                                                              item,
                                                            ),
                                                            textAlign:
                                                                TextAlign.right,
                                                            style:
                                                                const TextStyle(
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .w600,
                                                                  fontSize: 13,
                                                                  color: Color(
                                                                    0xFF4A90E2,
                                                                  ),
                                                                ),
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  );
                                                }).toList();
                                              }(),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),

                                  // Desglose de Pagos
                                  if (order.detalles['pagos'] != null &&
                                      (order.detalles['pagos'] as List)
                                          .isNotEmpty) ...[
                                    const SizedBox(height: 16),
                                    Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Icon(
                                          Icons.payment,
                                          size: 20,
                                          color: AppColors.primary,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              const Text(
                                                'Desglose de Pagos:',
                                                style: TextStyle(
                                                  fontWeight: FontWeight.w600,
                                                  fontSize: 14,
                                                ),
                                              ),
                                              const SizedBox(height: 8),
                                              ...List.generate(
                                                (order.detalles['pagos']
                                                        as List)
                                                    .length,
                                                (paymentIndex) {
                                                  final payment = order
                                                      .detalles['pagos'][paymentIndex];
                                                  return Container(
                                                    margin:
                                                        const EdgeInsets.only(
                                                          bottom: 6,
                                                        ),
                                                    padding:
                                                        const EdgeInsets.all(
                                                          12,
                                                        ),
                                                    decoration: BoxDecoration(
                                                      color: _getPaymentColorByType(
                                                        payment['es_efectivo'] ??
                                                            false,
                                                        payment['es_digital'] ??
                                                            false,
                                                      ).withOpacity(0.1),
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                            8,
                                                          ),
                                                      border: Border.all(
                                                        color: _getPaymentColorByType(
                                                          payment['es_efectivo'] ??
                                                              false,
                                                          payment['es_digital'] ??
                                                              false,
                                                        ).withOpacity(0.3),
                                                      ),
                                                    ),
                                                    child: Row(
                                                      children: [
                                                        Icon(
                                                          _getPaymentIconByType(
                                                            payment['es_efectivo'] ??
                                                                false,
                                                            payment['es_digital'] ??
                                                                false,
                                                          ),
                                                          size: 16,
                                                          color: _getPaymentColorByType(
                                                            payment['es_efectivo'] ??
                                                                false,
                                                            payment['es_digital'] ??
                                                                false,
                                                          ),
                                                        ),
                                                        const SizedBox(
                                                          width: 8,
                                                        ),
                                                        Expanded(
                                                          child: Text(
                                                            () {
                                                              String
                                                              metodoPago =
                                                                  payment['medio_pago'] ??
                                                                  'N/A';
                                                              bool esEfectivo =
                                                                  payment['es_efectivo'] ??
                                                                  false;
                                                              int tipoPago =
                                                                  payment['tipo_pago'] ??
                                                                  1;

                                                              // Si es efectivo, diferenciar según tipo_pago
                                                              if (esEfectivo &&
                                                                  metodoPago
                                                                      .toLowerCase()
                                                                      .contains(
                                                                        'efectivo',
                                                                      )) {
                                                                if (tipoPago ==
                                                                    1) {
                                                                  return 'Pago Oferta (Efectivo)';
                                                                } else if (tipoPago ==
                                                                    2) {
                                                                  return 'Pago Regular (Efectivo)';
                                                                }
                                                              }
                                                              return metodoPago;
                                                            }(),
                                                            style: TextStyle(
                                                              fontSize: 13,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w500,
                                                              color: _getPaymentColorByType(
                                                                payment['es_efectivo'] ??
                                                                    false,
                                                                payment['es_digital'] ??
                                                                    false,
                                                              ),
                                                            ),
                                                          ),
                                                        ),
                                                        Text(
                                                          '\$${(payment['total'] ?? 0.0).toStringAsFixed(2)}',
                                                          style: TextStyle(
                                                            fontWeight:
                                                                FontWeight.w600,
                                                            fontSize: 13,
                                                            color: _getPaymentColorByType(
                                                              payment['es_efectivo'] ??
                                                                  false,
                                                              payment['es_digital'] ??
                                                                  false,
                                                            ),
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  );
                                                },
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],

                                  // Observaciones
                                  if (order.observaciones != null &&
                                      order.observaciones!.isNotEmpty) ...[
                                    const SizedBox(height: 16),
                                    Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Icon(
                                          Icons.note,
                                          size: 20,
                                          color: AppColors.primary,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              const Text(
                                                'Observaciones:',
                                                style: TextStyle(
                                                  fontWeight: FontWeight.w600,
                                                  fontSize: 14,
                                                ),
                                              ),
                                              const SizedBox(height: 4),
                                              Container(
                                                width: double.infinity,
                                                padding: const EdgeInsets.all(
                                                  12,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: Colors.blue[50],
                                                  borderRadius:
                                                      BorderRadius.circular(8),
                                                  border: Border.all(
                                                    color: Colors.blue[200]!,
                                                  ),
                                                ),
                                                child: Text(
                                                  order.observaciones ?? '',
                                                  style: const TextStyle(
                                                    fontSize: 13,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],

                                  // Cancelar una venta completada: dueño o gerente.
                                  FutureBuilder<UserRole>(
                                    future: PermissionsService().getUserRole(),
                                    builder: (context, snapshot) {
                                      final userRole =
                                          snapshot.data ?? UserRole.none;
                                      final puedeCancelar =
                                          userRole == UserRole.gerente ||
                                          userRole == UserRole.dueno;

                                      if (!puedeCancelar) {
                                        return const SizedBox.shrink();
                                      }

                                      return Column(
                                        children: [
                                          const SizedBox(height: 16),
                                          SizedBox(
                                            width: double.infinity,
                                            child: OutlinedButton.icon(
                                              onPressed: () =>
                                                  _showCancelOrderDialog(order),
                                              icon: const Icon(
                                                Icons.cancel_outlined,
                                              ),
                                              label: const Text(
                                                'Cancelar Operación',
                                              ),
                                              style: OutlinedButton.styleFrom(
                                                foregroundColor: Colors.red,
                                                side: const BorderSide(
                                                  color: Colors.red,
                                                ),
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      vertical: 12,
                                                    ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      );
                                    },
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
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al cargar órdenes: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Color _getStatusColor(String estadoNombre) {
    switch (estadoNombre) {
      case 'Pendiente':
        return AppColors.warning;
      case 'Completado':
      case 'Completada':
      case 'Facturada':
      case 'Despachada':
        return AppColors.success;
      case 'Cancelado':
      case 'Cancelada':
      case 'Anulada':
        return AppColors.error;
      case 'En Proceso':
      case 'Por Despachar':
      case 'En Preparación':
        return AppColors.info;
      default:
        return AppColors.textSecondary;
    }
  }

  String _formatOrderDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year} ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
  }

  Map<String, DateTime> _getDateRange() {
    return {'start': _startDate, 'end': _endDate};
  }

  List<Widget> _buildPaymentMethodChips(List<dynamic> pagos) {
    // Agrupar pagos por método de pago y tipo
    Map<String, Map<String, dynamic>> paymentSummary = {};
    for (var pago in pagos) {
      String metodoPago = pago['medio_pago'] ?? 'N/A';
      double monto = (pago['total'] ?? 0.0).toDouble();
      bool esEfectivo = pago['es_efectivo'] ?? false;
      bool esDigital = pago['es_digital'] ?? false;
      int tipoPago = pago['tipo_pago'] ?? 1; // Obtener tipo_pago, por defecto 1

      // Si es efectivo, diferenciar según tipo_pago
      if (esEfectivo && metodoPago.toLowerCase().contains('efectivo')) {
        if (tipoPago == 1) {
          metodoPago = 'Pago Oferta (Efectivo)';
        } else if (tipoPago == 2) {
          metodoPago = 'Pago Regular (Efectivo)';
        }
      }

      String key = '$metodoPago-$esEfectivo-$esDigital-$tipoPago';
      if (paymentSummary.containsKey(key)) {
        paymentSummary[key]!['total'] += monto;
      } else {
        paymentSummary[key] = {
          'medio_pago': metodoPago,
          'total': monto,
          'es_efectivo': esEfectivo,
          'es_digital': esDigital,
          'tipo_pago': tipoPago,
        };
      }
    }

    return paymentSummary.values.map((payment) {
      Color color = _getPaymentColorByType(
        payment['es_efectivo'],
        payment['es_digital'],
      );
      IconData icon = _getPaymentIconByType(
        payment['es_efectivo'],
        payment['es_digital'],
      );

      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: color.withOpacity(0.1),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withOpacity(0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4),
            Text(
              payment['medio_pago'],
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: color,
              ),
            ),
          ],
        ),
      );
    }).toList();
  }

  // Nuevos métodos basados en los campos es_efectivo y es_digital
  Color _getPaymentColorByType(bool esEfectivo, bool esDigital) {
    if (esEfectivo) {
      return AppColors.success; // Verde para efectivo
    } else if (esDigital) {
      return Colors.teal; // Verde azulado para pagos digitales
    } else {
      return AppColors.info; // Azul para transferencias/otros
    }
  }

  IconData _getPaymentIconByType(bool esEfectivo, bool esDigital) {
    if (esEfectivo) {
      return Icons.money; // Ícono de dinero en efectivo
    } else if (esDigital) {
      return Icons.smartphone; // Ícono de smartphone para pagos digitales
    } else {
      return Icons.account_balance; // Ícono de banco para transferencias
    }
  }

  // Métodos legacy mantenidos por compatibilidad
  Color _getPaymentMethodColor(String? metodoPago) {
    switch (metodoPago?.toLowerCase()) {
      case 'efectivo':
        return AppColors.success;
      case 'transferencia':
      case 'transferencia bancaria':
        return AppColors.info;
      case 'tarjeta de crédito':
      case 'tarjeta de credito':
      case 'tarjeta credito':
        return AppColors.warning;
      case 'tarjeta de débito':
      case 'tarjeta de debito':
      case 'tarjeta debito':
        return AppColors.primary;
      case 'cheque':
        return Colors.purple;
      case 'digital':
      case 'pago digital':
        return Colors.teal;
      default:
        return AppColors.textSecondary;
    }
  }

  IconData _getPaymentMethodIcon(String? metodoPago) {
    switch (metodoPago?.toLowerCase()) {
      case 'efectivo':
        return Icons.money;
      case 'transferencia':
      case 'transferencia bancaria':
        return Icons.account_balance;
      case 'tarjeta de crédito':
      case 'tarjeta de credito':
      case 'tarjeta credito':
        return Icons.credit_card;
      case 'tarjeta de débito':
      case 'tarjeta de debito':
      case 'tarjeta debito':
        return Icons.payment;
      case 'cheque':
        return Icons.receipt;
      case 'digital':
      case 'pago digital':
        return Icons.smartphone;
      default:
        return Icons.payment;
    }
  }

  /// Construye una fila resumen de descuentos por orden.
  /// Muestra total original, total cobrado, total descontado y tipo de descuento.
  Widget _buildDiscountRow(VendorOrder order) {
    final summary = _calculateDiscountSummary(order);
    if (summary['visible'] != true) return const SizedBox.shrink();

    final double original = summary['original'] ?? 0.0;
    final double cobrado = summary['cobrado'] ?? 0.0;
    final double descuento = summary['descuento'] ?? 0.0;
    final String tipo = summary['tipo'] ?? 'N/A';

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          _buildDiscountChip(
            label: 'Cobrado',
            value: cobrado,
            color: AppColors.success,
          ),
          _buildDiscountChip(
            label: 'Descuento',
            value: descuento,
            color: AppColors.warning,
          ),
          _buildDiscountChip(
            label: 'Original',
            value: original,
            color: AppColors.info,
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.grey.shade200,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.sell, size: 14, color: Colors.grey),
                const SizedBox(width: 4),
                Text(
                  'Tipo: $tipo',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF4B5563),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Map<String, dynamic> _calculateDiscountSummary(VendorOrder order) {
    final detalles = order.detalles;
    final pagos = (detalles['pagos'] as List?) ?? [];
    // Nuevo campo plural "descuentos" o fallback al campo anterior "descuento"
    Map<String, dynamic>? descuentoDetalle;
    final dynamic descuentos = detalles['descuentos'] ?? detalles['descuento'];
    if (descuentos is Map<String, dynamic>) {
      descuentoDetalle = descuentos;
    } else if (descuentos is List && descuentos.isNotEmpty) {
      // Tomar el primero de la lista si viene como arreglo
      final first = descuentos.first;
      if (first is Map<String, dynamic>) {
        descuentoDetalle = first;
      }
    }

    double cobrado = 0.0;
    double originalPagos = 0.0;
    bool hasTotalSinDescuento = false;

    for (final pago in pagos) {
      cobrado += _toDoubleSafe(pago['total']);
      final tsd = _toDoubleSafe(pago['total_sin_descuento']);
      originalPagos += tsd;
      if (tsd > 0) hasTotalSinDescuento = true;
    }

    double original = 0.0;
    if (hasTotalSinDescuento) {
      original = originalPagos;
    } else if (descuentoDetalle != null) {
      original = _toDoubleSafe(descuentoDetalle['monto_real']);
    }

    double descuento = 0.0;
    if (original > 0) {
      descuento = original - cobrado;
    }
    if (descuento <= 0 && descuentoDetalle != null) {
      descuento = _toDoubleSafe(descuentoDetalle['monto_descontado']);
    }
    if (descuento < 0) descuento = 0.0;

    String tipo = 'N/A';
    final tipoDescuento = descuentoDetalle?['tipo_descuento'];
    if (tipoDescuento != null) {
      switch (tipoDescuento) {
        case 1:
          tipo = 'Porcentaje';
          break;
        case 2:
          tipo = 'Monto fijo';
          break;
        default:
          tipo = 'Personalizado';
      }
    }

    final bool shouldShow =
        hasTotalSinDescuento || descuentoDetalle != null || descuento > 0;

    return {
      'original': original,
      'cobrado': cobrado == 0 ? order.totalOperacion : cobrado,
      'descuento': descuento,
      'tipo': tipo,
      'visible': shouldShow && (original > 0 || descuento > 0),
    };
  }

  Widget _buildDiscountChip({
    required String label,
    required double value,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withOpacity(0.2)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.price_check, size: 14, color: color),
          const SizedBox(width: 4),
          Text(
            // Los tres importes son descuentos y totales de la operación: CUP
            // por construcción, así que salen en la divisa de consolidación.
            '$label: ${MonedaConsolidacionService.formatear(value)}',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  /// Total de la orden en la auditoría. Con desglose v1 muestra el neto
  /// nativo por moneda; si no, el `total_operacion` legacy en CUP.
  String _etiquetaTotalOrden(Map orden, dynamic totalLegacy) {
    return ReporteOrdenes.totalesNativos(orden) ??
        MonedaConsolidacionService.formatear(_toDoubleSafe(totalLegacy));
  }

  String _etiquetaImporteLinea(dynamic item) {
    if (item is Map) {
      final nativo = ReporteOrdenes.importeLineaNativo(item);
      if (nativo != null) return nativo;
    }
    return MonedaConsolidacionService.formatear(_toDoubleSafe(item['importe']));
  }

  String _etiquetaPrecioLinea(dynamic item) {
    if (item is Map) {
      final nativo = ReporteOrdenes.precioUnitarioNativo(item);
      if (nativo != null) return nativo;
    }
    return MonedaConsolidacionService.formatear(
      _toDoubleSafe(item['precio_unitario']),
    );
  }

  double _toDoubleSafe(dynamic value) {
    if (value == null) return 0.0;
    if (value is num) return value.toDouble();
    if (value is String) {
      return double.tryParse(value) ?? 0.0;
    }
    return 0.0;
  }

  /// Formatea una cantidad que puede ser entera o decimal:
  /// - Entera (10.0) -> "10"
  /// - Fraccionaria (10.2) -> "10.2"
  /// - Trim ceros sobrantes (10.20 -> "10.2")
  String _formatCantidadDecimal(dynamic value) {
    final d = _toDoubleSafe(value);
    if (d == d.truncateToDouble()) return d.toInt().toString();
    final s = d.toStringAsFixed(2);
    return s.endsWith('0') ? s.substring(0, s.length - 1) : s;
  }

  int? _toIntSafe(dynamic value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  void _showVendorOrdenesPendientesDetail(
    SalesVendorReport vendor, {
    List<SalesVendorReport>? turnos,
  }) async {
    try {
      final List<VendorOrder> pendingOrders;
      if (turnos != null && turnos.length > 1) {
        pendingOrders = await _ordenesUnionTurnos(turnos, idEstado: 1);
      } else {
        // Llamar al método getVendorOrders con id_estado_param = 1 para órdenes pendientes
        final rango = await _rangoOperacionesTurno(vendor);
        final response = await Supabase.instance.client.rpc(
          'listar_ordenes',
          params: {
            'con_inventario_param': false,
            'fecha_desde_param': vendor.periodoInicio.toIso8601String().split(
              'T',
            )[0],
            'fecha_hasta_param': _fechaHastaOrdenesTurno(
              vendor,
              rango,
            ).toIso8601String().split('T')[0],
            'id_estado_param': 1, // Solo órdenes pendientes
            'id_tienda_param': await UserPreferencesService().getIdTienda(),
            'id_tipo_operacion_param': null,
            'id_tpv_param': vendor.idTpv,
            'id_usuario_param': vendor.uuidUsuario,
            'limite_param': null,
            'pagina_param': null,
            'solo_pendientes_param': false,
          },
        );

        if (!mounted) return;

        final List<VendorOrder> pendingOrdersRaw = [];
        if (response != null) {
          for (final item in response) {
            try {
              final order = VendorOrder.fromJson(item);
              print(order.detalles);
              // Filtrar solo órdenes que contengan "Venta" en tipo_operacion
              final tipoOperacion = item['tipo_operacion']?.toString() ?? '';
              if (tipoOperacion.toLowerCase().contains('venta')) {
                pendingOrdersRaw.add(order);
              }
            } catch (e) {
              print('Error parsing pending order: $e');
            }
          }
        }

        // La RPC solo acota por fecha + TPV + usuario: sin este filtro entrarían
        // pendientes de otros turnos del mismo vendedor dentro del rango.
        pendingOrders = _filterOrdersForVendorTurno(
          pendingOrdersRaw,
          vendor,
          rango: rango,
        );
      }

      if (!mounted) return;

      // Calcular totales separados por tipo de pago
      double totalEfectivoOferta = 0.0; // tipo_pago = 1
      double totalEfectivoRegular = 0.0; // tipo_pago = 2
      double totalTransferencias = 0.0;

      // Desglose por divisa de las transferencias. El `total` de cada pago es
      // nativo, así que sumarlo entre divisas no significa nada; `pago['moneda']`
      // ya lo devuelve `listar_ordenes` y se normaliza con el helper común. Con
      // una sola divisa el mapa tiene una fila y el chip se pinta como siempre.
      final Map<String, double> transferenciasPorMoneda = <String, double>{};

      for (final order in pendingOrders.where(_isVendorOrderCompleted)) {
        if (order.detalles['pagos'] != null) {
          final pagos = order.detalles['pagos'] as List;
          for (final pago in pagos) {
            final metodoPago =
                pago['medio_pago']?.toString().toLowerCase() ?? '';
            final total = (pago['total'] ?? 0.0).toDouble();
            final esEfectivo = pago['es_efectivo'] ?? false;
            final tipoPago = pago['tipo_pago'] ?? 1;

            if (esEfectivo && metodoPago.contains('efectivo')) {
              // Separar efectivo por tipo_pago
              if (tipoPago == 1) {
                totalEfectivoOferta += total;
              } else if (tipoPago == 2) {
                totalEfectivoRegular += total;
              }
            } else if (metodoPago.contains('transferencia')) {
              totalTransferencias += total;
              final moneda = _monedaDePago(pago['moneda']);
              transferenciasPorMoneda[moneda] =
                  (transferenciasPorMoneda[moneda] ?? 0.0) + total;
            }
          }
        }
      }

      showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (context) => DraggableScrollableSheet(
          initialChildSize: 0.8,
          maxChildSize: 0.95,
          minChildSize: 0.5,
          builder: (context, scrollController) => Container(
            decoration: const BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
            ),
            child: Column(
              children: [
                // Handle
                Container(
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey[300],
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                // Header
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Órdenes Pendientes de ${vendor.nombreCompleto}',
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF1F2937),
                              ),
                            ),
                            Text(
                              '${pendingOrders.length} órdenes pendientes',
                              style: TextStyle(
                                fontSize: 14,
                                color: Colors.grey[600],
                              ),
                            ),
                            const SizedBox(height: 8),
                            // Totales separados por tipo de pago
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                // Efectivo Oferta (tipo_pago = 1)
                                if (totalEfectivoOferta > 0)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.green.shade700.withOpacity(
                                        0.1,
                                      ),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: Colors.green.shade700
                                            .withOpacity(0.3),
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.local_offer,
                                          size: 16,
                                          color: Colors.green.shade700,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          'Efectivo (Oferta): \$${totalEfectivoOferta.toStringAsFixed(2)}',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: Colors.green.shade700,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                // Efectivo Regular (tipo_pago = 2)
                                if (totalEfectivoRegular > 0)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppColors.success.withOpacity(0.1),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: AppColors.success.withOpacity(
                                          0.3,
                                        ),
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.attach_money,
                                          size: 16,
                                          color: AppColors.success,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          'Efectivo (Regular): \$${totalEfectivoRegular.toStringAsFixed(2)}',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: AppColors.success,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                // Transferencias. El chip suma importes
                                // nativos: con una sola divisa dice la verdad y
                                // se pinta exactamente como siempre; con dos o
                                // más se le añade debajo el desglose por
                                // divisa, igual que en «Transferencias».
                                if (totalTransferencias > 0)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppColors.info.withOpacity(0.1),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: AppColors.info.withOpacity(0.3),
                                      ),
                                    ),
                                    child:
                                        _hayVariasMonedas(
                                          transferenciasPorMoneda,
                                        )
                                        ? Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Icon(
                                                    Icons.account_balance,
                                                    size: 16,
                                                    color: AppColors.info,
                                                  ),
                                                  const SizedBox(width: 4),
                                                  Text(
                                                    'Transfer: \$${totalTransferencias.toStringAsFixed(2)}',
                                                    style: TextStyle(
                                                      fontSize: 12,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      color: AppColors.info,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              const SizedBox(height: 4),
                                              Text(
                                                'Por divisa: ${_formatDesglosePorMoneda(transferenciasPorMoneda)}',
                                                style: const TextStyle(
                                                  fontSize: 12,
                                                ),
                                              ),
                                            ],
                                          )
                                        : Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                Icons.account_balance,
                                                size: 16,
                                                color: AppColors.info,
                                              ),
                                              const SizedBox(width: 4),
                                              Text(
                                                'Transfer: \$${totalTransferencias.toStringAsFixed(2)}',
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w600,
                                                  color: AppColors.info,
                                                ),
                                              ),
                                            ],
                                          ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                // Content
                Expanded(
                  child: pendingOrders.isEmpty
                      ? const Center(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.pending_actions_outlined,
                                size: 64,
                                color: Colors.grey,
                              ),
                              SizedBox(height: 16),
                              Text(
                                'No hay órdenes pendientes',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w500,
                                  color: Colors.grey,
                                ),
                              ),
                              SizedBox(height: 8),
                              Text(
                                'No se encontraron órdenes pendientes\npara este vendedor en el período seleccionado',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: Colors.grey),
                              ),
                            ],
                          ),
                        )
                      : ListView.builder(
                          controller: scrollController,
                          padding: const EdgeInsets.all(16),
                          itemCount: pendingOrders.length,
                          itemBuilder: (context, index) {
                            final order = pendingOrders[index];

                            return Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: AppColors.warning.withOpacity(0.3),
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.grey.withOpacity(0.1),
                                    spreadRadius: 1,
                                    blurRadius: 3,
                                    offset: const Offset(0, 1),
                                  ),
                                ],
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Expanded(
                                        child: Row(
                                          children: [
                                            Flexible(
                                              child: Text(
                                                'Orden #${order.idOperacion}',
                                                style: const TextStyle(
                                                  fontSize: 16,
                                                  fontWeight: FontWeight.w600,
                                                  color: Color(0xFF1F2937),
                                                ),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            _buildVendorPackageBadge(order),
                                          ],
                                        ),
                                      ),
                                      Flexible(
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 4,
                                          ),
                                          decoration: BoxDecoration(
                                            color: AppColors.warning
                                                .withOpacity(0.1),
                                            borderRadius: BorderRadius.circular(
                                              6,
                                            ),
                                            border: Border.all(
                                              color: AppColors.warning
                                                  .withOpacity(0.3),
                                            ),
                                          ),
                                          child: Text(
                                            _estadoNombreOrden(order),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w500,
                                              color: AppColors.warning,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  _buildVendorPackageSection(order),
                                  const SizedBox(height: 8),
                                  Row(
                                    children: [
                                      Icon(
                                        Icons.access_time,
                                        size: 16,
                                        color: Colors.grey[600],
                                      ),
                                      const SizedBox(width: 4),
                                      Flexible(
                                        child: Text(
                                          _formatDateTime(order.fechaOperacion),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 14,
                                            color: Colors.grey[600],
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 16),
                                      Icon(
                                        Icons.shopping_cart,
                                        size: 16,
                                        color: Colors.grey[600],
                                      ),
                                      const SizedBox(width: 4),
                                      Flexible(
                                        child: Text(
                                          '${order.cantidadItems} items',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 14,
                                            color: Colors.grey[600],
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Expanded(
                                        child: Text(
                                          'TPV: ${order.tpvNombre}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 14,
                                            color: Colors.grey[700],
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        MonedaConsolidacionService.formatear(
                                          order.totalOperacion,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.w600,
                                          color: AppColors.primary,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  // Fila con observaciones y botón de productos
                                  Row(
                                    children: [
                                      // Observaciones (si existen)
                                      if (order.observaciones != null &&
                                          order.observaciones!.isNotEmpty)
                                        Expanded(
                                          child: Container(
                                            padding: const EdgeInsets.all(8),
                                            decoration: BoxDecoration(
                                              color: Colors.grey[100],
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                            ),
                                            child: Text(
                                              'Obs: ${order.observaciones}',
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: Colors.grey[700],
                                                fontStyle: FontStyle.italic,
                                              ),
                                            ),
                                          ),
                                        ),

                                      // Espaciado si hay observaciones
                                      if (order.observaciones != null &&
                                          order.observaciones!.isNotEmpty)
                                        const SizedBox(width: 8),

                                      // Botón de productos
                                      ElevatedButton.icon(
                                        onPressed: () =>
                                            _showOrderProductsDetail(order),
                                        icon: const Icon(
                                          Icons.inventory_2,
                                          size: 16,
                                        ),
                                        label: const Text(
                                          'Productos',
                                          style: TextStyle(fontSize: 12),
                                        ),
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor: AppColors.primary,
                                          foregroundColor: Colors.white,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 6,
                                          ),
                                          minimumSize: Size.zero,
                                        ),
                                      ),
                                    ],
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
        ),
      );
    } catch (e) {
      print('Error loading pending orders: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al cargar órdenes pendientes: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  void _showOrderProductsDetail(VendorOrder order) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => DraggableScrollableSheet(
        initialChildSize: 0.7,
        maxChildSize: 0.9,
        minChildSize: 0.4,
        builder: (context, scrollController) => Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
          ),
          child: Column(
            children: [
              // Handle
              Container(
                margin: const EdgeInsets.symmetric(vertical: 8),
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey[300],
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              // Header
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Productos - Orden #${order.idOperacion}',
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF1F2937),
                            ),
                          ),
                          Text(
                            'TPV: ${order.tpvNombre}',
                            style: TextStyle(
                              fontSize: 14,
                              color: Colors.grey[600],
                            ),
                          ),
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.primary.withOpacity(0.1),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: AppColors.primary.withOpacity(0.3),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.attach_money,
                                  size: 16,
                                  color: AppColors.primary,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  'Total: ${MonedaConsolidacionService.formatear(order.totalOperacion)}',
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.primary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              // Content
              Expanded(
                child: _buildOrderProductsAccordion(order, scrollController),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildOrderProductsAccordion(
    VendorOrder order,
    ScrollController scrollController,
  ) {
    // Extraer productos de order.detalles
    final items = _filterUniqueOrderItems(
      order.detalles['items'] as List<dynamic>? ?? [],
    );
    final pagos = order.detalles['pagos'] as List<dynamic>? ?? [];
    final cliente = order.detalles['cliente'] as Map<String, dynamic>? ?? {};

    if (items.isEmpty) {
      return const Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.inventory_2_outlined, size: 64, color: Colors.grey),
            SizedBox(height: 16),
            Text(
              'No hay productos',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w500,
                color: Colors.grey,
              ),
            ),
            SizedBox(height: 8),
            Text(
              'No se encontraron productos en esta orden',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey),
            ),
          ],
        ),
      );
    }

    return SingleChildScrollView(
      controller: scrollController,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Información del cliente
          if (cliente.isNotEmpty) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.info.withOpacity(0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.info.withOpacity(0.3)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.person, size: 16, color: AppColors.info),
                      const SizedBox(width: 6),
                      Text(
                        'Cliente',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: AppColors.info,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    cliente['nombre_completo']?.toString() ?? 'Sin nombre',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (cliente['telefono'] != null &&
                      cliente['telefono'].toString().isNotEmpty)
                    Text(
                      'Tel: ${cliente['telefono']}',
                      style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 16),
          ],

          // Productos
          Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.border),
            ),
            child: ExpansionTile(
              initiallyExpanded: true,
              leading: Icon(Icons.inventory_2, color: AppColors.primary),
              title: Text(
                'Productos (${items.length})',
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              children: [
                ListView.separated(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: items.length,
                  separatorBuilder: (context, index) =>
                      const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final item = items[index];
                    final cantidad = _toDoubleSafe(item['cantidad']);
                    final productoNombre =
                        item['producto_nombre']?.toString() ??
                        'Producto sin nombre';
                    final variante = item['variante']?.toString();
                    final presentacion = item['presentacion']?.toString();
                    final meta = _metaLineaOrden(item);

                    return Container(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Cantidad en círculo
                          Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                              color: AppColors.primary,
                              shape: BoxShape.circle,
                            ),
                            child: Center(
                              child: Text(
                                _formatCantidadDecimal(cantidad),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          // Información del producto
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  productoNombre,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600,
                                    color: Color(0xFF1F2937),
                                  ),
                                ),
                                if (meta != null) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    meta,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Colors.grey[600],
                                    ),
                                  ),
                                ],
                                if (variante != null &&
                                    variante.isNotEmpty) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    'Variante: $variante',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Colors.grey[600],
                                    ),
                                  ),
                                ],
                                if (presentacion != null &&
                                    presentacion.isNotEmpty) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    'Presentación: $presentacion',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Colors.grey[600],
                                    ),
                                  ),
                                ],
                                const SizedBox(height: 4),
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      'Precio unitario: ${_formatoPrecioUnitarioLinea(item)}',
                                      style: TextStyle(
                                        fontSize: 14,
                                        color: Colors.grey[700],
                                      ),
                                    ),
                                    Text(
                                      _formatoImporteLineaOrden(item),
                                      style: const TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w600,
                                        color: AppColors.primary,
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
                  },
                ),
              ],
            ),
          ),

          const SizedBox(height: 16),

          // Métodos de pago
          if (pagos.isNotEmpty) ...[
            Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.border),
              ),
              child: ExpansionTile(
                leading: Icon(Icons.payment, color: AppColors.success),
                title: Text(
                  'Métodos de Pago (${pagos.length})',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                children: [
                  ListView.separated(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: pagos.length,
                    separatorBuilder: (context, index) =>
                        const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final pago = pagos[index] as Map<String, dynamic>;
                      final total = (pago['total'] ?? 0.0).toDouble();
                      final medioPago =
                          pago['medio_pago']?.toString() ?? 'Sin especificar';
                      final esEfectivo = pago['es_efectivo'] == true;
                      final esDigital = pago['es_digital'] == true;
                      final referencia = pago['referencia_pago']?.toString();
                      final fechaPago = pago['fecha_pago']?.toString();

                      return Container(
                        padding: const EdgeInsets.all(16),
                        child: Row(
                          children: [
                            // Ícono del método de pago
                            Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                color: esEfectivo
                                    ? AppColors.success.withOpacity(0.1)
                                    : esDigital
                                    ? AppColors.info.withOpacity(0.1)
                                    : AppColors.warning.withOpacity(0.1),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Icon(
                                esEfectivo
                                    ? Icons.attach_money
                                    : esDigital
                                    ? Icons.smartphone
                                    : Icons.account_balance,
                                color: esEfectivo
                                    ? AppColors.success
                                    : esDigital
                                    ? AppColors.info
                                    : AppColors.warning,
                              ),
                            ),
                            const SizedBox(width: 12),
                            // Información del pago
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    medioPago,
                                    style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  if (referencia != null &&
                                      referencia.isNotEmpty) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      'Ref: $referencia',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: Colors.grey[600],
                                      ),
                                    ),
                                  ],
                                  if (fechaPago != null &&
                                      fechaPago.isNotEmpty) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      'Fecha: ${_formatDateTime(DateTime.parse(fechaPago))}',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: Colors.grey[600],
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            // Total del pago
                            Text(
                              '\$${total.toStringAsFixed(2)}',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                                color: AppColors.primary,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  void _showVendorTransferenciasDetail(
    SalesVendorReport vendor, {
    List<SalesVendorReport>? turnos,
  }) async {
    try {
      final List<VendorOrder> orders;
      if (turnos != null && turnos.length > 1) {
        orders = await _ordenesUnionTurnos(turnos);
      } else {
        final rango = await _rangoOperacionesTurno(vendor);
        final ordersRaw = await SalesService.getVendorOrders(
          fechaDesde: vendor.periodoInicio,
          fechaHasta: _fechaHastaOrdenesTurno(vendor, rango),
          uuidUsuario: vendor.uuidUsuario,
        );
        orders = _filterOrdersForVendorTurno(ordersRaw, vendor, rango: rango);
      }

      if (!mounted) return;

      // La lista muestra cualquier orden con pago por transferencia, incluidas
      // las canceladas/otros estados; el filtro de completadas solo aplica a
      // los totales (un pago de una orden no completada no entra en
      // `totalDineroTransferencia` del resumen del turno).
      final transferOrders = orders.where((order) {
        if (order.detalles['pagos'] == null) return false;
        final pagos = order.detalles['pagos'] as List;
        return pagos.any(_pagoEsNoEfectivo);
      }).toList();

      // Calcular total de transferencias y su desglose por divisa. El `total`
      // de cada pago es nativo: sumarlo entre divisas no significa nada, así que
      // el gran total solo es fiel con una divisa y el desglose lo acompaña.
      double totalTransferencias = 0.0;
      final Map<String, double> transferenciasPorMoneda = <String, double>{};
      for (final order in transferOrders.where(_isVendorOrderCompleted)) {
        if (order.detalles['pagos'] != null) {
          final pagos = order.detalles['pagos'] as List;
          for (final pago in pagos) {
            if (_pagoEsNoEfectivo(pago)) {
              final total = (pago['total'] ?? 0.0).toDouble();
              totalTransferencias += total;
              // Normalizada en un solo lugar: `usd` y `USD` son la misma fila.
              final moneda = _monedaDePago(pago['moneda']);
              transferenciasPorMoneda[moneda] =
                  (transferenciasPorMoneda[moneda] ?? 0.0) + total;
            }
          }
        }
      }

      showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (context) => DraggableScrollableSheet(
          initialChildSize: 0.8,
          maxChildSize: 0.95,
          minChildSize: 0.5,
          builder: (context, scrollController) => Container(
            decoration: const BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
            ),
            child: Column(
              children: [
                // Handle
                Container(
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey[300],
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                // Header
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Transferencias de ${vendor.nombreCompleto}',
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF1F2937),
                              ),
                            ),
                            Text(
                              '${transferOrders.length} órdenes con transferencias',
                              style: TextStyle(
                                fontSize: 14,
                                color: Colors.grey[600],
                              ),
                            ),
                            const SizedBox(height: 8),
                            // Con una sola divisa se pinta exactamente el mismo
                            // chip de siempre; con dos o más se le añade debajo
                            // el desglose, porque el «Total» pasa a ser una suma
                            // de importes nativos heterogéneos.
                            if (!_hayVariasMonedas(transferenciasPorMoneda))
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.success.withOpacity(0.1),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: AppColors.success.withOpacity(0.3),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.account_balance,
                                      size: 16,
                                      color: AppColors.success,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      'Total: \$${totalTransferencias.toStringAsFixed(2)}',
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: AppColors.success,
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            else
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.success.withOpacity(0.1),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: AppColors.success.withOpacity(0.3),
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Total: \$${totalTransferencias.toStringAsFixed(2)}',
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: AppColors.success,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      'Por divisa: ${_formatDesglosePorMoneda(transferenciasPorMoneda)}',
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                // Content
                Expanded(
                  child: transferOrders.isEmpty
                      ? const Center(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.account_balance_outlined,
                                size: 64,
                                color: Colors.grey,
                              ),
                              SizedBox(height: 16),
                              Text(
                                'No hay transferencias',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w500,
                                  color: Colors.grey,
                                ),
                              ),
                              SizedBox(height: 8),
                              Text(
                                'No se encontraron órdenes con transferencias\npara este vendedor en el período seleccionado',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: Colors.grey),
                              ),
                            ],
                          ),
                        )
                      : ListView.builder(
                          controller: scrollController,
                          padding: const EdgeInsets.all(16),
                          itemCount: transferOrders.length,
                          itemBuilder: (context, index) {
                            final order = transferOrders[index];

                            // Calcular total de transferencias para esta orden.
                            //
                            // Se agrupa por divisa: una misma orden puede tener
                            // transferencias en divisas distintas y sumarlas en
                            // un solo número no significaría nada. Con una sola
                            // divisa el texto sigue siendo `$X.XX`.
                            final Map<String, double> orderTransferPorMoneda =
                                <String, double>{};
                            if (order.detalles['pagos'] != null) {
                              final pagos = order.detalles['pagos'] as List;
                              for (final pago in pagos) {
                                if (_pagoEsNoEfectivo(pago)) {
                                  final moneda = _monedaDePago(pago['moneda']);
                                  orderTransferPorMoneda[moneda] =
                                      (orderTransferPorMoneda[moneda] ?? 0.0) +
                                      (pago['total'] ?? 0.0).toDouble();
                                }
                              }
                            }
                            final double orderTransferTotal =
                                orderTransferPorMoneda.values.fold(
                                  0.0,
                                  (a, b) => a + b,
                                );

                            // Las órdenes que no suman se distinguen por un
                            // tinte casi blanco + borde del color del estado.
                            final estadoLow = _estadoNombreOrden(
                              order,
                            ).toLowerCase();
                            final esCancelada =
                                estadoLow.contains('cancelad') ||
                                estadoLow.contains('anulad') ||
                                estadoLow.contains('devuel');
                            final esPendiente = estadoLow.contains('pendient');
                            final cardColor = esCancelada
                                ? const Color(0xFFFEF2F2)
                                : esPendiente
                                ? const Color(0xFFFFF7ED)
                                : Colors.white;
                            final cardBorder = esCancelada
                                ? const Color(0xFFFECACA)
                                : esPendiente
                                ? const Color(0xFFFED7AA)
                                : Colors.grey[200]!;

                            return Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              decoration: BoxDecoration(
                                color: cardColor,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: cardBorder),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withOpacity(0.05),
                                    blurRadius: 4,
                                    offset: const Offset(0, 2),
                                  ),
                                ],
                              ),
                              child: ExpansionTile(
                                tilePadding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 8,
                                ),
                                childrenPadding: const EdgeInsets.fromLTRB(
                                  16,
                                  0,
                                  16,
                                  16,
                                ),
                                title: Row(
                                  children: [
                                    Expanded(
                                      child: Row(
                                        children: [
                                          Flexible(
                                            child: Text(
                                              'Orden #${order.idOperacion}',
                                              style: const TextStyle(
                                                fontWeight: FontWeight.w600,
                                                fontSize: 16,
                                              ),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          _buildVendorPackageBadge(order),
                                        ],
                                      ),
                                    ),
                                    Flexible(
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: AppColors.success,
                                          borderRadius: BorderRadius.circular(
                                            12,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            const Icon(
                                              Icons.account_balance,
                                              size: 12,
                                              color: Colors.white,
                                            ),
                                            const SizedBox(width: 4),
                                            Flexible(
                                              child: Text(
                                                _hayVariasMonedas(
                                                      orderTransferPorMoneda,
                                                    )
                                                    ? _formatDesglosePorMoneda(
                                                        orderTransferPorMoneda,
                                                      )
                                                    : '\$${orderTransferTotal.toStringAsFixed(2)}',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w500,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                subtitle: Padding(
                                  padding: const EdgeInsets.only(top: 8),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      // Primera fila: Total y productos
                                      Row(
                                        children: [
                                          Icon(
                                            Icons.attach_money,
                                            size: 16,
                                            color: AppColors.textSecondary,
                                          ),
                                          const SizedBox(width: 4),
                                          Flexible(
                                            child: Text(
                                              'Total: ${MonedaConsolidacionService.formatear(order.totalOperacion)}',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontWeight: FontWeight.w600,
                                                fontSize: 15,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Icon(
                                            Icons.shopping_bag,
                                            size: 16,
                                            color: AppColors.info,
                                          ),
                                          const SizedBox(width: 4),
                                          Flexible(
                                            child: Text(
                                              '${order.cantidadItems} prod.',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontSize: 14,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 6),
                                      // Segunda fila: Fecha
                                      Row(
                                        children: [
                                          Icon(
                                            Icons.access_time,
                                            size: 14,
                                            color: Colors.grey[600],
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            _formatOrderDate(
                                              order.fechaOperacion,
                                            ),
                                            style: TextStyle(
                                              color: Colors.grey[600],
                                              fontSize: 12,
                                            ),
                                          ),
                                        ],
                                      ),
                                      // Órdenes no completadas: se listan pero
                                      // no entran en el total del turno.
                                      if (!_isVendorOrderCompleted(order)) ...[
                                        const SizedBox(height: 6),
                                        Text(
                                          'No suma en el total · ${_estadoNombreOrden(order)}',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontStyle: FontStyle.italic,
                                            color: Colors.grey[600],
                                          ),
                                        ),
                                      ],
                                      // Solo mostrar chips de transferencias
                                      if (order.detalles['pagos'] != null) ...[
                                        const SizedBox(height: 8),
                                        Wrap(
                                          spacing: 6,
                                          runSpacing: 4,
                                          children: _buildTransferPaymentChips(
                                            order.detalles['pagos'] as List,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                children: [
                                  _buildVendorPackageSection(order),
                                  // Aquí se puede agregar más detalle de la orden si es necesario
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.all(12),
                                    decoration: BoxDecoration(
                                      color: Colors.grey[50],
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'Estado: ${_estadoNombreOrden(order)}',
                                          style: const TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          'TPV: ${order.tpvNombre}',
                                          style: TextStyle(
                                            fontSize: 13,
                                            color: Colors.grey[600],
                                          ),
                                        ),
                                        if (order.observaciones != null) ...[
                                          const SizedBox(height: 4),
                                          Text(
                                            'Observaciones: ${order.observaciones}',
                                            style: TextStyle(
                                              fontSize: 13,
                                              color: Colors.grey[600],
                                            ),
                                          ),
                                        ],
                                      ],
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
        ),
      );
    } catch (e) {
      print('Error loading vendor transferencias detail: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Error al cargar las transferencias del vendedor'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  // Método para construir chips solo de transferencias
  List<Widget> _buildTransferPaymentChips(List pagos) {
    final transferPayments = pagos.where(_pagoEsNoEfectivo).toList();

    return transferPayments.map<Widget>((payment) {
      final metodoPago = payment['medio_pago'] ?? 'N/A';
      final total = (payment['total'] ?? 0.0).toDouble();

      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: AppColors.success.withOpacity(0.1),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.success.withOpacity(0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.account_balance, size: 12, color: AppColors.success),
            const SizedBox(width: 4),
            Text(
              metodoPago,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: AppColors.success,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              '\$${total.toStringAsFixed(2)}',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: AppColors.success,
              ),
            ),
          ],
        ),
      );
    }).toList();
  }

  // ───────────────── Helpers de paquetería (órdenes con paquete) ─────────────────

  /// Devuelve el número de paquete si la orden trae datos de paquetería.
  String? _getPackageNumberFromOrder(VendorOrder order) {
    final paq = order.detalles['paqueteria'];
    if (paq is! Map) return null;
    final numero =
        paq['numero_paquete']?.toString() ??
        (paq['paqueteria'] is Map
            ? (paq['paqueteria']['paquete'] is Map
                  ? paq['paqueteria']['paquete']['numero']?.toString()
                  : null)
            : null);
    if (numero == null || numero.trim().isEmpty) return null;
    return numero.trim();
  }

  /// Devuelve el sub-objeto interno con remitente/destinatario/paquete.
  Map<String, dynamic>? _getPackageInfoFromOrder(VendorOrder order) {
    final paq = order.detalles['paqueteria'];
    if (paq is! Map) return null;
    final inner = paq['paqueteria'];
    if (inner is Map<String, dynamic>) return inner;
    if (inner is Map) return Map<String, dynamic>.from(inner);
    return null;
  }

  /// Badge azul con icono de paquete y `#NUMERO` para mostrar al lado del título.
  Widget _buildVendorPackageBadge(VendorOrder order) {
    final numero = _getPackageNumberFromOrder(order);
    if (numero == null) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(left: 6),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.blue.withOpacity(0.1),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: Colors.blue.withOpacity(0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.local_shipping_outlined,
            size: 11,
            color: Colors.blue,
          ),
          const SizedBox(width: 3),
          Text(
            '#$numero',
            style: const TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.bold,
              color: Colors.blue,
            ),
          ),
        ],
      ),
    );
  }

  /// Bloque con foto, número y descripción del paquete + remitente/destinatario.
  Widget _buildVendorPackageSection(VendorOrder order) {
    final info = _getPackageInfoFromOrder(order);
    if (info == null) return const SizedBox.shrink();

    final paquete = info['paquete'];
    final paqueteMap = paquete is Map ? paquete : const {};
    final numero =
        paqueteMap['numero']?.toString() ??
        order.detalles['paqueteria']?['numero_paquete']?.toString();
    final descripcion =
        paqueteMap['descripcion']?.toString() ??
        order.detalles['paqueteria']?['descripcion']?.toString();
    final fotoUrl = paqueteMap['foto_url']?.toString();
    final fotosExtrasRaw = paqueteMap['fotos_extras'];
    final List<String> fotosExtras = fotosExtrasRaw is List
        ? fotosExtrasRaw
              .map((e) => e?.toString() ?? '')
              .where((e) => e.trim().isNotEmpty)
              .toList()
        : <String>[];
    final remitente = info['remitente'] is Map
        ? Map<String, dynamic>.from(info['remitente'] as Map)
        : null;
    final destinatario = info['destinatario'] is Map
        ? Map<String, dynamic>.from(info['destinatario'] as Map)
        : null;

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.blue.withOpacity(0.04),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.blue.withOpacity(0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.local_shipping_outlined,
                size: 16,
                color: Colors.blue,
              ),
              const SizedBox(width: 6),
              const Text(
                'Paquete',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  color: Colors.blue,
                ),
              ),
              if (numero != null && numero.trim().isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  '#${numero.trim()}',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Colors.blue,
                  ),
                ),
              ],
            ],
          ),
          if (fotoUrl != null && fotoUrl.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: GestureDetector(
                onTap: () => _showVendorPackagePhoto(fotoUrl),
                child: Image.network(
                  fotoUrl,
                  width: double.infinity,
                  height: 160,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => Container(
                    height: 100,
                    color: Colors.grey[100],
                    alignment: Alignment.center,
                    child: Icon(
                      Icons.broken_image_outlined,
                      color: Colors.grey[400],
                      size: 36,
                    ),
                  ),
                  loadingBuilder: (_, child, progress) {
                    if (progress == null) return child;
                    return Container(
                      height: 100,
                      color: Colors.grey[100],
                      alignment: Alignment.center,
                      child: const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
          if (fotosExtras.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              'Fotos adicionales (${fotosExtras.length})',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: Colors.grey[700],
              ),
            ),
            const SizedBox(height: 4),
            SizedBox(
              height: 72,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: fotosExtras.length,
                separatorBuilder: (_, __) => const SizedBox(width: 6),
                itemBuilder: (_, i) {
                  final url = fotosExtras[i];
                  return GestureDetector(
                    onTap: () => _showVendorPackagePhoto(url),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: Image.network(
                        url,
                        width: 72,
                        height: 72,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Container(
                          width: 72,
                          height: 72,
                          color: Colors.grey[100],
                          alignment: Alignment.center,
                          child: Icon(
                            Icons.broken_image_outlined,
                            color: Colors.grey[400],
                            size: 22,
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
          if (descripcion != null && descripcion.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              descripcion.trim(),
              style: TextStyle(fontSize: 13, color: Colors.grey[700]),
            ),
          ],
          if (remitente != null) ...[
            const SizedBox(height: 10),
            _buildVendorPartyBlock(
              title: 'Remitente',
              icon: Icons.outbox_outlined,
              color: AppColors.primary,
              data: remitente,
            ),
          ],
          if (destinatario != null) ...[
            const SizedBox(height: 8),
            _buildVendorPartyBlock(
              title: 'Destinatario',
              icon: Icons.move_to_inbox_outlined,
              color: AppColors.success,
              data: destinatario,
            ),
          ],
        ],
      ),
    );
  }

  void _showVendorPackagePhoto(String url) {
    showDialog(
      context: context,
      builder: (_) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(12),
        child: GestureDetector(
          onTap: () => Navigator.pop(context),
          child: InteractiveViewer(
            child: Image.network(url, fit: BoxFit.contain),
          ),
        ),
      ),
    );
  }

  Widget _buildVendorPartyBlock({
    required String title,
    required IconData icon,
    required Color color,
    required Map<String, dynamic> data,
  }) {
    final nombre = data['nombre']?.toString();
    final telefono = data['telefono']?.toString();
    final direccion = data['direccion']?.toString();
    // Formato nuevo (GeoNames): pais_nombre / estado_nombre / ciudad_nombre.
    // Formato antiguo (carnavalapp): provincia_nombre / municipio_nombre.
    final ciudad = (data['ciudad_nombre'] ?? data['municipio_nombre'])
        ?.toString();
    final estado = (data['estado_nombre'] ?? data['provincia_nombre'])
        ?.toString();
    final pais = data['pais_nombre']?.toString();
    final ubicacion = [
      if (ciudad != null && ciudad.trim().isNotEmpty) ciudad,
      if (estado != null && estado.trim().isNotEmpty) estado,
      if (pais != null && pais.trim().isNotEmpty) pais,
    ].join(', ');

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withOpacity(0.06),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withOpacity(0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 14, color: color),
              const SizedBox(width: 6),
              Text(
                title,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: color,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          if (nombre != null && nombre.trim().isNotEmpty)
            _buildVendorPartyRow('Nombre', nombre),
          if (telefono != null && telefono.trim().isNotEmpty)
            _buildVendorPartyRow('Teléfono', telefono),
          if (direccion != null && direccion.trim().isNotEmpty)
            _buildVendorPartyRow('Dirección', direccion),
          if (ubicacion.isNotEmpty)
            _buildVendorPartyRow('Ubicación', ubicacion),
        ],
      ),
    );
  }

  Widget _buildVendorPartyRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 80,
            child: Text(
              label,
              style: TextStyle(fontSize: 12, color: Colors.grey[600]),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: Color(0xFF1F2937),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showExportMenu() {
    showModalBottomSheet(
      context: context,
      builder: (BuildContext context) {
        return Container(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.picture_as_pdf, color: Colors.red),
                title: const Text('Exportar PDF'),
                onTap: () {
                  Navigator.pop(context);
                  _exportSupplierReportToPDF();
                },
              ),
              ListTile(
                leading: const Icon(Icons.table_chart, color: Colors.green),
                title: const Text('Exportar Excel'),
                onTap: () {
                  Navigator.pop(context);
                  _exportSupplierReportToExcel();
                },
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _showSupplierDetailDialog(SupplierSalesReport supplier) async {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(
        child: CircularProgressIndicator(color: AppColors.primary),
      ),
    );

    try {
      // Productos de esa moneda (misma fuente que Tiempo real / tabla).
      final products =
          _productSalesByMoneda
              .where(
                (p) =>
                    p.idProveedor == supplier.idProveedor &&
                    p.moneda == supplier.moneda,
              )
              .toList()
            ..sort(
              (a, b) => a.nombreProducto.toLowerCase().compareTo(
                b.nombreProducto.toLowerCase(),
              ),
            );

      String? ordersError;
      var orderDetails = <SupplierProductOrderDetail>[];
      try {
        orderDetails = await SalesService.getSupplierProductOrders(
          idProveedor: supplier.idProveedor,
          fechaDesde: _startDate,
          fechaHasta: _endDate,
          idAlmacen: _selectedWarehouseId,
        );
      } catch (e) {
        ordersError = e.toString();
        print('❌ Error cargando órdenes de proveedor: $e');
      }

      final ordersByProduct = <int, List<SupplierProductOrderDetail>>{};
      for (final order in orderDetails) {
        ordersByProduct.putIfAbsent(order.idProducto, () => []).add(order);
      }

      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pop(); // loading

      final expandedProducts = <int>{
        for (final p in products)
          if ((ordersByProduct[p.idProducto] ?? const []).isEmpty) p.idProducto,
      };

      showDialog(
        context: context,
        builder: (BuildContext context) {
          return StatefulBuilder(
            builder: (context, setDialogState) {
              return AlertDialog(
                title: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Detalle - ${supplier.nombreProveedor} · ${supplier.moneda}',
                    ),
                    if (_selectedWarehouseId != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          'Almacén: $_selectedWarehouseName',
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppColors.textSecondary,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      ),
                    if (ordersError != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          'Error al cargar órdenes: $ordersError',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.red,
                          ),
                        ),
                      ),
                  ],
                ),
                content: SizedBox(
                  width: double.maxFinite,
                  height: MediaQuery.of(context).size.height * 0.65,
                  child: Column(
                    children: [
                      Expanded(
                        child: products.isEmpty
                            ? const Center(
                                child: Text(
                                  'No hay productos para este proveedor',
                                ),
                              )
                            : ListView.separated(
                                itemCount: products.length,
                                separatorBuilder: (_, __) =>
                                    const SizedBox(height: 8),
                                itemBuilder: (context, index) {
                                  final product = products[index];
                                  final orders =
                                      ordersByProduct[product.idProducto] ??
                                      const <SupplierProductOrderDetail>[];
                                  final isExpanded = expandedProducts.contains(
                                    product.idProducto,
                                  );

                                  return Container(
                                    decoration: BoxDecoration(
                                      border: Border.all(
                                        color: AppColors.border,
                                      ),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Column(
                                      children: [
                                        InkWell(
                                          borderRadius: BorderRadius.circular(
                                            10,
                                          ),
                                          onTap: () {
                                            setDialogState(() {
                                              if (isExpanded) {
                                                expandedProducts.remove(
                                                  product.idProducto,
                                                );
                                              } else {
                                                expandedProducts.add(
                                                  product.idProducto,
                                                );
                                              }
                                            });
                                          },
                                          child: Padding(
                                            padding: const EdgeInsets.all(12),
                                            child: Row(
                                              children: [
                                                Icon(
                                                  isExpanded
                                                      ? Icons.expand_less
                                                      : Icons.expand_more,
                                                  color: AppColors.primary,
                                                ),
                                                const SizedBox(width: 8),
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      Text(
                                                        product.nombreProducto,
                                                        style: const TextStyle(
                                                          fontWeight:
                                                              FontWeight.w600,
                                                          fontSize: 14,
                                                        ),
                                                      ),
                                                      const SizedBox(height: 2),
                                                      Text(
                                                        '${product.moneda} · ${orders.length} orden${orders.length == 1 ? '' : 'es'}',
                                                        style: TextStyle(
                                                          fontSize: 12,
                                                          color: orders.isEmpty
                                                              ? Colors
                                                                    .orange[800]
                                                              : Colors
                                                                    .grey[600],
                                                          fontWeight:
                                                              orders.isEmpty
                                                              ? FontWeight.w600
                                                              : FontWeight
                                                                    .normal,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                                const SizedBox(width: 8),
                                                Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.end,
                                                  children: [
                                                    Text(
                                                      'Cant: ${product.totalVendido % 1 == 0 ? product.totalVendido.toInt() : product.totalVendido.toStringAsFixed(2)}',
                                                      style: const TextStyle(
                                                        fontSize: 12,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                      ),
                                                    ),
                                                    Text(
                                                      _formatearNativo(
                                                        product.ingresosNativos,
                                                        product.moneda,
                                                      ),
                                                      style: const TextStyle(
                                                        fontSize: 12,
                                                        color:
                                                            AppColors.primary,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                        if (isExpanded) ...[
                                          const Divider(height: 1),
                                          if (orders.isEmpty)
                                            Padding(
                                              padding: const EdgeInsets.all(12),
                                              child: Text(
                                                ordersError != null
                                                    ? 'No se pudieron cargar las órdenes. Revisa si aplicaste la migración SQL.'
                                                    : 'Sin órdenes detalladas para este producto en el período.',
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color: Colors.grey[700],
                                                ),
                                              ),
                                            )
                                          else
                                            SingleChildScrollView(
                                              scrollDirection: Axis.horizontal,
                                              child: DataTable(
                                                headingRowHeight: 36,
                                                dataRowMinHeight: 40,
                                                dataRowMaxHeight: 56,
                                                columns: const [
                                                  DataColumn(
                                                    label: Text(
                                                      'Orden',
                                                      style: TextStyle(
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        fontSize: 12,
                                                      ),
                                                    ),
                                                  ),
                                                  DataColumn(
                                                    label: Text(
                                                      'Creación',
                                                      style: TextStyle(
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        fontSize: 12,
                                                      ),
                                                    ),
                                                  ),
                                                  DataColumn(
                                                    label: Text(
                                                      'Completado',
                                                      style: TextStyle(
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        fontSize: 12,
                                                      ),
                                                    ),
                                                  ),
                                                  DataColumn(
                                                    label: Text(
                                                      'Cant.',
                                                      style: TextStyle(
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        fontSize: 12,
                                                      ),
                                                    ),
                                                  ),
                                                  DataColumn(
                                                    label: Text(
                                                      'Cliente',
                                                      style: TextStyle(
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        fontSize: 12,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                                rows: orders.map((order) {
                                                  return DataRow(
                                                    cells: [
                                                      DataCell(
                                                        Text(
                                                          '#${order.idOperacion}',
                                                          style:
                                                              const TextStyle(
                                                                fontSize: 12,
                                                              ),
                                                        ),
                                                      ),
                                                      DataCell(
                                                        Text(
                                                          _formatDateTime(
                                                            order.fechaCreacion,
                                                          ),
                                                          style:
                                                              const TextStyle(
                                                                fontSize: 12,
                                                              ),
                                                        ),
                                                      ),
                                                      DataCell(
                                                        Text(
                                                          _formatDateTime(
                                                            order
                                                                .fechaCompletado,
                                                          ),
                                                          style:
                                                              const TextStyle(
                                                                fontSize: 12,
                                                              ),
                                                        ),
                                                      ),
                                                      DataCell(
                                                        Text(
                                                          order.cantidad % 1 ==
                                                                  0
                                                              ? order.cantidad
                                                                    .toInt()
                                                                    .toString()
                                                              : order.cantidad
                                                                    .toStringAsFixed(
                                                                      2,
                                                                    ),
                                                          style:
                                                              const TextStyle(
                                                                fontSize: 12,
                                                              ),
                                                        ),
                                                      ),
                                                      DataCell(
                                                        ConstrainedBox(
                                                          constraints:
                                                              const BoxConstraints(
                                                                maxWidth: 140,
                                                              ),
                                                          child: Text(
                                                            order.nombreCliente,
                                                            overflow:
                                                                TextOverflow
                                                                    .ellipsis,
                                                            style:
                                                                const TextStyle(
                                                                  fontSize: 12,
                                                                ),
                                                          ),
                                                        ),
                                                      ),
                                                    ],
                                                  );
                                                }).toList(),
                                              ),
                                            ),
                                        ],
                                      ],
                                    ),
                                  );
                                },
                              ),
                      ),
                      const SizedBox(height: 16),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        alignment: WrapAlignment.center,
                        children: [
                          ElevatedButton.icon(
                            onPressed: () {
                              Navigator.pop(context);
                              _exportSupplierDetailToPDF(
                                supplier,
                                _asSupplierProducts(products),
                                _selectedWarehouseName,
                                ordersByProduct: ordersByProduct,
                              );
                            },
                            icon: const Icon(Icons.picture_as_pdf, size: 18),
                            label: const Text('PDF'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.red,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                            ),
                          ),
                          ElevatedButton.icon(
                            onPressed: () {
                              Navigator.pop(context);
                              _exportSupplierDetailToExcel(
                                supplier,
                                _asSupplierProducts(products),
                                _selectedWarehouseName,
                                ordersByProduct: ordersByProduct,
                              );
                            },
                            icon: const Icon(Icons.table_chart, size: 18),
                            label: const Text('Excel'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.green,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cerrar'),
                  ),
                ],
              );
            },
          );
        },
      );
    } catch (e) {
      print('Error al cargar detalles del proveedor: $e');
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop(); // loading
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al cargar detalles: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  /// Adapta filas producto×moneda al modelo legacy del export de detalle.
  List<ProductSalesWithSupplier> _asSupplierProducts(
    List<ProductSalesReportPorMoneda> rows,
  ) {
    return [
      for (final p in rows)
        ProductSalesWithSupplier(
          idTienda: p.idTienda,
          idProducto: p.idProducto,
          nombreProducto: p.nombreProducto,
          idProveedor: p.idProveedor,
          nombreProveedor: p.nombreProveedor,
          precioVentaCup: p.precioVentaNativo,
          precioCosto: p.precioCostoUsd,
          valorUsd: p.tasaPromedio ?? 0,
          precioCostoCup: p.precioCostoNativo,
          totalVendido: p.totalVendido,
          ingresosTotales: p.ingresosNativos,
          costoTotalVendido: p.costoNativo ?? 0,
          gananciaUnitaria: p.gananciaUnitaria ?? 0,
          gananciaTotal: p.gananciaNativa ?? 0,
        ),
    ];
  }

  Future<Map<int, List<SupplierProductOrderDetail>>>
  _resolveSupplierOrdersForExport({
    required SupplierSalesReport supplier,
    required List<ProductSalesWithSupplier> products,
    Map<int, List<SupplierProductOrderDetail>> ordersByProduct = const {},
  }) async {
    final hasAnyOrders = ordersByProduct.values.any((list) => list.isNotEmpty);
    if (hasAnyOrders) return ordersByProduct;

    final exportData = await SalesService.getSupplierDetailExportData(
      idProveedor: supplier.idProveedor,
      fechaDesde: _startDate,
      fechaHasta: _endDate,
      idAlmacen: _selectedWarehouseId,
    );

    return Map<int, List<SupplierProductOrderDetail>>.from(
      exportData['ordersByProduct'] as Map? ?? {},
    );
  }

  Future<void> _exportSupplierDetailToPDF(
    SupplierSalesReport supplier,
    List<ProductSalesWithSupplier> products,
    String? warehouseName, {
    Map<int, List<SupplierProductOrderDetail>> ordersByProduct = const {},
  }) async {
    try {
      setState(() => _isExportingPDF = true);

      // Siempre asegurar datos de órdenes por producto para la exportación.
      final resolvedOrders = await _resolveSupplierOrdersForExport(
        supplier: supplier,
        products: products,
        ordersByProduct: ordersByProduct,
      );
      var exportProducts = products;
      if (exportProducts.isEmpty) {
        final exportData = await SalesService.getSupplierDetailExportData(
          idProveedor: supplier.idProveedor,
          fechaDesde: _startDate,
          fechaHasta: _endDate,
          idAlmacen: _selectedWarehouseId,
        );
        exportProducts = List<ProductSalesWithSupplier>.from(
          exportData['products'] as List? ?? const [],
        );
      }

      final storeId = await UserPreferencesService().getIdTienda();
      Map<String, dynamic>? storeData;
      if (storeId != null) {
        storeData = await Supabase.instance.client
            .from('app_dat_tienda')
            .select('denominacion, direccion, ubicacion, phone, imagen_url')
            .eq('id', storeId)
            .maybeSingle();
      }

      final storeName = storeData?['denominacion'] as String? ?? 'Inventtia';
      final storeAddress = storeData?['direccion'] as String? ?? '';
      final storeLocation = storeData?['ubicacion'] as String? ?? '';
      final storePhone = storeData?['phone'] as String? ?? '';
      final storeLogoUrl = storeData?['imagen_url'] as String?;
      final logoBytes = await _downloadImageBytes(storeLogoUrl);

      final pdf = pw.Document();
      final dateLabel = _formatDateRangeLabel();

      pdf.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          build: (pw.Context context) {
            return [
              _buildPdfHeader(
                logoBytes: logoBytes,
                storeName: storeName,
                storeAddress: storeAddress,
                storeLocation: storeLocation,
                storePhone: storePhone,
                dateLabel: dateLabel,
              ),
              pw.SizedBox(height: 16),
              pw.Text(
                'Reporte de Proveedor',
                style: pw.TextStyle(
                  fontSize: 16,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColor.fromHex('#0F172A'),
                ),
              ),
              pw.SizedBox(height: 12),
              pw.Container(
                padding: const pw.EdgeInsets.all(12),
                decoration: pw.BoxDecoration(
                  color: PdfColor.fromHex('#F1F5F9'),
                  borderRadius: pw.BorderRadius.circular(6),
                  border: pw.Border.all(
                    color: PdfColor.fromHex('#CBD5E1'),
                    width: 0.8,
                  ),
                ),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      'Datos del Proveedor',
                      style: pw.TextStyle(
                        fontSize: 12,
                        fontWeight: pw.FontWeight.bold,
                        color: PdfColor.fromHex('#0F172A'),
                      ),
                    ),
                    pw.SizedBox(height: 8),
                    if (warehouseName != null) ...[
                      pw.Text(
                        'Almacén: $warehouseName',
                        style: pw.TextStyle(
                          fontSize: 11,
                          color: PdfColor.fromHex('#475569'),
                        ),
                      ),
                      pw.SizedBox(height: 8),
                    ],
                    pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        pw.Text(
                          'Nombre:',
                          style: const pw.TextStyle(fontSize: 11),
                        ),
                        pw.Text(
                          supplier.nombreProveedor,
                          style: pw.TextStyle(
                            fontSize: 11,
                            fontWeight: pw.FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                    pw.SizedBox(height: 4),
                    pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        pw.Text(
                          'Total Costo:',
                          style: const pw.TextStyle(fontSize: 11),
                        ),
                        pw.Text(
                          supplier.utilidadDisponible
                              ? _formatearNativo(
                                  supplier.totalCosto,
                                  supplier.moneda,
                                )
                              : '—',
                          style: pw.TextStyle(
                            fontSize: 11,
                            fontWeight: pw.FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              pw.SizedBox(height: 16),
              pw.Text(
                'Detalle de Productos',
                style: pw.TextStyle(
                  fontSize: 14,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColor.fromHex('#0F172A'),
                ),
              ),
              pw.SizedBox(height: 8),
              pw.Text(
                'Período: $dateLabel',
                style: const pw.TextStyle(fontSize: 12),
              ),
              pw.SizedBox(height: 16),
              pw.Table(
                border: pw.TableBorder(
                  horizontalInside: pw.BorderSide(
                    color: PdfColors.grey300,
                    width: 0.3,
                  ),
                  bottom: pw.BorderSide(color: PdfColors.grey300, width: 0.5),
                ),
                columnWidths: {
                  0: const pw.FlexColumnWidth(3.2),
                  1: const pw.FlexColumnWidth(1.2),
                  2: const pw.FlexColumnWidth(1.3),
                  3: const pw.FlexColumnWidth(1.2),
                },
                children: [
                  pw.TableRow(
                    children: [
                      _pdfHeaderCell('Producto'),
                      _pdfHeaderCell('Cantidad'),
                      _pdfHeaderCell('Monto'),
                      _pdfHeaderCell('Órdenes'),
                    ],
                  ),
                  ...exportProducts.map((product) {
                    final orderCount =
                        (resolvedOrders[product.idProducto] ?? const []).length;
                    return pw.TableRow(
                      children: [
                        _pdfBodyCell(product.nombreProducto),
                        _pdfBodyCell(product.totalVendido.toStringAsFixed(0)),
                        _pdfBodyCell(
                          _formatearNativo(
                            product.ingresosTotales,
                            supplier.moneda,
                          ),
                        ),
                        _pdfBodyCell('$orderCount'),
                      ],
                    );
                  }),
                ],
              ),
              pw.SizedBox(height: 16),
              pw.Divider(),
              pw.SizedBox(height: 8),
              pw.Container(
                padding: const pw.EdgeInsets.all(10),
                decoration: pw.BoxDecoration(
                  color: PdfColor.fromHex('#EEF2FF'),
                  borderRadius: pw.BorderRadius.circular(8),
                  border: pw.Border.all(
                    color: PdfColor.fromHex('#CBD5E1'),
                    width: 0.8,
                  ),
                ),
                child: pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text(
                      'TOTAL ${supplier.moneda}:',
                      style: pw.TextStyle(
                        fontWeight: pw.FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                    pw.Text(
                      _formatearNativo(supplier.totalVentas, supplier.moneda),
                      style: pw.TextStyle(
                        fontWeight: pw.FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              pw.SizedBox(height: 20),
              pw.Text(
                'Detalle de órdenes por producto',
                style: pw.TextStyle(
                  fontSize: 14,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColor.fromHex('#0F172A'),
                ),
              ),
              pw.SizedBox(height: 10),
              ...exportProducts.expand((product) {
                final orders =
                    resolvedOrders[product.idProducto] ??
                    const <SupplierProductOrderDetail>[];
                return [
                  pw.SizedBox(height: 8),
                  pw.Container(
                    width: double.infinity,
                    padding: const pw.EdgeInsets.all(8),
                    decoration: pw.BoxDecoration(
                      color: PdfColor.fromHex('#F8FAFC'),
                      borderRadius: pw.BorderRadius.circular(6),
                    ),
                    child: pw.Text(
                      '${product.nombreProducto} · ${orders.length} orden${orders.length == 1 ? '' : 'es'}',
                      style: pw.TextStyle(
                        fontSize: 11,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                  ),
                  pw.SizedBox(height: 6),
                  if (orders.isEmpty)
                    pw.Text(
                      'Sin órdenes detalle',
                      style: const pw.TextStyle(fontSize: 10),
                    )
                  else
                    pw.Table(
                      border: pw.TableBorder(
                        horizontalInside: pw.BorderSide(
                          color: PdfColors.grey300,
                          width: 0.3,
                        ),
                        bottom: pw.BorderSide(
                          color: PdfColors.grey300,
                          width: 0.5,
                        ),
                      ),
                      columnWidths: {
                        0: const pw.FlexColumnWidth(1.1),
                        1: const pw.FlexColumnWidth(1.6),
                        2: const pw.FlexColumnWidth(1.6),
                        3: const pw.FlexColumnWidth(1.0),
                        4: const pw.FlexColumnWidth(2.2),
                      },
                      children: [
                        pw.TableRow(
                          children: [
                            _pdfHeaderCell('Orden'),
                            _pdfHeaderCell('Creación'),
                            _pdfHeaderCell('Completado'),
                            _pdfHeaderCell('Cant.'),
                            _pdfHeaderCell('Cliente'),
                          ],
                        ),
                        ...orders.map((order) {
                          return pw.TableRow(
                            children: [
                              _pdfBodyCell('#${order.idOperacion}'),
                              _pdfBodyCell(
                                _formatDateTime(order.fechaCreacion),
                              ),
                              _pdfBodyCell(
                                _formatDateTime(order.fechaCompletado),
                              ),
                              _pdfBodyCell(
                                order.cantidad % 1 == 0
                                    ? order.cantidad.toInt().toString()
                                    : order.cantidad.toStringAsFixed(2),
                              ),
                              _pdfBodyCell(order.nombreCliente),
                            ],
                          );
                        }),
                      ],
                    ),
                ];
              }),
            ];
          },
        ),
      );

      final bytes = await pdf.save();
      final fileName =
          'detalle_proveedor_${supplier.idProveedor}_${DateTime.now().millisecondsSinceEpoch}.pdf';

      if (kIsWeb) {
        await Printing.sharePdf(bytes: bytes, filename: fileName);
      } else {
        try {
          final output = await getTemporaryDirectory();
          final file = File('${output.path}/$fileName');
          await file.writeAsBytes(bytes);

          await Share.shareXFiles([
            XFile(file.path, mimeType: 'application/pdf'),
          ], text: 'Detalle de proveedor ${supplier.nombreProveedor}');
        } catch (e) {
          print('Error al guardar en directorio temporal: $e');
          await Printing.sharePdf(bytes: bytes, filename: fileName);
        }
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('PDF generado correctamente'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      print('Error al exportar PDF: $e');
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Error al exportar: $e')));
      }
    } finally {
      if (mounted) {
        setState(() => _isExportingPDF = false);
      }
    }
  }

  Future<void> _exportSupplierDetailToExcel(
    SupplierSalesReport supplier,
    List<ProductSalesWithSupplier> products,
    String? warehouseName, {
    Map<int, List<SupplierProductOrderDetail>> ordersByProduct = const {},
  }) async {
    try {
      setState(() => _isExportingPDF = true);

      // Siempre asegurar datos de órdenes por producto para la exportación.
      final resolvedOrders = await _resolveSupplierOrdersForExport(
        supplier: supplier,
        products: products,
        ordersByProduct: ordersByProduct,
      );
      var exportProducts = products;
      if (exportProducts.isEmpty) {
        final exportData = await SalesService.getSupplierDetailExportData(
          idProveedor: supplier.idProveedor,
          fechaDesde: _startDate,
          fechaHasta: _endDate,
          idAlmacen: _selectedWarehouseId,
        );
        exportProducts = List<ProductSalesWithSupplier>.from(
          exportData['products'] as List? ?? const [],
        );
      }

      final excelSheet = excel.Excel.createExcel();
      excelSheet.delete('Sheet1');
      final sheet = excelSheet['Detalle'];
      // Segunda hoja dedicada solo a órdenes (más fácil de revisar).
      final ordersSheet = excelSheet['Ordenes'];

      if (warehouseName != null) {
        sheet.appendRow([excel.TextCellValue('Almacén: $warehouseName')]);
        sheet.appendRow([]);
      }

      sheet.appendRow([
        excel.TextCellValue('Proveedor: ${supplier.nombreProveedor}'),
      ]);
      sheet.appendRow([
        excel.TextCellValue('Período: ${_formatDateRangeLabel()}'),
      ]);
      // Divisa de las columnas de dinero del informe: va declarada una vez en
      // cabecera porque las celdas son números (tienen que poder sumarse).
      sheet.appendRow([excel.TextCellValue('Moneda: ${supplier.moneda}')]);
      sheet.appendRow([]);

      sheet.appendRow([
        excel.TextCellValue('Producto'),
        excel.TextCellValue('Cantidad'),
        excel.TextCellValue('Ventas (${supplier.moneda})'),
        excel.TextCellValue('Órdenes'),
      ]);

      for (var product in exportProducts) {
        final orderCount =
            (resolvedOrders[product.idProducto] ?? const []).length;
        sheet.appendRow([
          excel.TextCellValue(product.nombreProducto),
          excel.IntCellValue(product.totalVendido.toInt()),
          excel.DoubleCellValue(product.ingresosTotales),
          excel.IntCellValue(orderCount),
        ]);
      }

      sheet.appendRow([]);
      sheet.appendRow([
        excel.TextCellValue('TOTAL ${supplier.moneda}'),
        excel.TextCellValue(''),
        excel.DoubleCellValue(supplier.totalVentas),
        excel.TextCellValue(''),
      ]);

      sheet.appendRow([]);
      sheet.appendRow([excel.TextCellValue('Detalle de órdenes por producto')]);
      sheet.appendRow([]);
      sheet.appendRow([
        excel.TextCellValue('Producto'),
        excel.TextCellValue('ID Orden'),
        excel.TextCellValue('Fecha creación'),
        excel.TextCellValue('Fecha completado'),
        excel.TextCellValue('Cantidad'),
        excel.TextCellValue('Cliente'),
      ]);

      ordersSheet.appendRow([
        excel.TextCellValue('Proveedor: ${supplier.nombreProveedor}'),
      ]);
      ordersSheet.appendRow([
        excel.TextCellValue('Período: ${_formatDateRangeLabel()}'),
      ]);
      ordersSheet.appendRow([]);
      ordersSheet.appendRow([
        excel.TextCellValue('Producto'),
        excel.TextCellValue('ID Orden'),
        excel.TextCellValue('Fecha creación'),
        excel.TextCellValue('Fecha completado'),
        excel.TextCellValue('Cantidad'),
        excel.TextCellValue('Cliente'),
      ]);

      for (final product in exportProducts) {
        final orders =
            resolvedOrders[product.idProducto] ??
            const <SupplierProductOrderDetail>[];
        if (orders.isEmpty) {
          sheet.appendRow([
            excel.TextCellValue(product.nombreProducto),
            excel.TextCellValue('Sin órdenes'),
            excel.TextCellValue(''),
            excel.TextCellValue(''),
            excel.TextCellValue(''),
            excel.TextCellValue(''),
          ]);
          ordersSheet.appendRow([
            excel.TextCellValue(product.nombreProducto),
            excel.TextCellValue('Sin órdenes'),
            excel.TextCellValue(''),
            excel.TextCellValue(''),
            excel.TextCellValue(''),
            excel.TextCellValue(''),
          ]);
          continue;
        }

        for (final order in orders) {
          final row = [
            excel.TextCellValue(product.nombreProducto),
            excel.IntCellValue(order.idOperacion),
            excel.TextCellValue(_formatDateTime(order.fechaCreacion)),
            excel.TextCellValue(_formatDateTime(order.fechaCompletado)),
            excel.DoubleCellValue(order.cantidad),
            excel.TextCellValue(order.nombreCliente),
          ];
          sheet.appendRow(row);
          ordersSheet.appendRow(row);
        }
      }

      final fileName =
          'detalle_proveedor_${supplier.idProveedor}_${DateTime.now().millisecondsSinceEpoch}.xlsx';

      if (kIsWeb) {
        final bytes = excelSheet.encode();
        if (bytes != null) {
          web_download.downloadFileWeb(
            Uint8List.fromList(bytes),
            fileName,
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
          );
        }
      } else {
        try {
          final output = await getApplicationDocumentsDirectory();
          final file = File('${output.path}/$fileName');
          await file.writeAsBytes(excelSheet.encode() ?? []);

          await Share.shareXFiles([
            XFile(
              file.path,
              mimeType:
                  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
            ),
          ], text: 'Detalle de proveedor ${supplier.nombreProveedor}');
        } catch (e) {
          print('Error al guardar Excel: $e');
        }
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Excel generado correctamente'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      print('Error al exportar Excel: $e');
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Error al exportar: $e')));
      }
    } finally {
      if (mounted) {
        setState(() => _isExportingPDF = false);
      }
    }
  }

  Future<void> _exportSupplierReportToPDF() async {
    if (!mounted) return;

    setState(() => _isExportingPDF = true);

    try {
      final storeId = await UserPreferencesService().getIdTienda();
      Map<String, dynamic>? storeData;
      if (storeId != null) {
        storeData = await Supabase.instance.client
            .from('app_dat_tienda')
            .select('denominacion, direccion, ubicacion, phone, imagen_url')
            .eq('id', storeId)
            .maybeSingle();
      }

      final storeName = storeData?['denominacion'] as String? ?? 'Inventtia';
      final storeAddress = storeData?['direccion'] as String? ?? '';
      final storeLocation = storeData?['ubicacion'] as String? ?? '';
      final storePhone = storeData?['phone'] as String? ?? '';
      final storeLogoUrl = storeData?['imagen_url'] as String?;
      final logoBytes = await _downloadImageBytes(storeLogoUrl);

      final pdf = pw.Document();
      final dateLabel = _formatDateRangeLabel();
      // Desglose de lo cobrado por divisa. Vacío con una sola divisa, y entonces
      // el PDF sale exactamente como antes de existir este bloque.
      final porMoneda = await _porMonedaCobradoParaExport();

      pdf.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          build: (context) => [
            _buildPdfHeader(
              logoBytes: logoBytes,
              storeName: storeName,
              storeAddress: storeAddress,
              storeLocation: storeLocation,
              storePhone: storePhone,
              dateLabel: dateLabel,
            ),
            pw.SizedBox(height: 16),
            pw.Text(
              'Resumen de Ventas por Proveedor',
              style: pw.TextStyle(
                fontSize: 16,
                fontWeight: pw.FontWeight.bold,
                color: PdfColor.fromHex('#0F172A'),
              ),
            ),
            if (_selectedWarehouseId != null) ...[
              pw.SizedBox(height: 8),
              pw.Text(
                'Almacén: $_selectedWarehouseName',
                style: pw.TextStyle(
                  fontSize: 11,
                  color: PdfColor.fromHex('#475569'),
                  fontStyle: pw.FontStyle.italic,
                ),
              ),
            ],
            pw.SizedBox(height: 8),
            pw.Table(
              border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.8),
              columnWidths: {
                0: const pw.FlexColumnWidth(3),
                1: const pw.FlexColumnWidth(1.2),
                2: const pw.FlexColumnWidth(2),
                3: const pw.FlexColumnWidth(2),
                4: const pw.FlexColumnWidth(2),
              },
              children: [
                // Encabezado
                pw.TableRow(
                  decoration: pw.BoxDecoration(
                    color: PdfColor.fromHex('#F1F5F9'),
                  ),
                  children: [
                    _pdfHeaderCell('Proveedor'),
                    _pdfHeaderCell('Moneda'),
                    _pdfHeaderCell('Ventas'),
                    if (_canViewGanancias) ...[
                      _pdfHeaderCell('Costo'),
                      _pdfHeaderCell('Ganancia'),
                    ],
                  ],
                ),
                // Filas proveedor × moneda (nunca mezclar divisas).
                ..._supplierReports.map((report) {
                  return pw.TableRow(
                    children: [
                      _pdfBodyCell(report.nombreProveedor),
                      _pdfBodyCell(report.moneda),
                      _pdfBodyCell(
                        _formatearNativo(report.totalVentas, report.moneda),
                      ),
                      if (_canViewGanancias) ...[
                        _pdfBodyCell(
                          report.utilidadDisponible
                              ? _formatearNativo(
                                  report.totalCosto,
                                  report.moneda,
                                )
                              : '—',
                        ),
                        _pdfBodyCell(
                          report.utilidadDisponible
                              ? _formatearNativo(
                                  report.totalGanancia,
                                  report.moneda,
                                )
                              : '—',
                        ),
                      ],
                    ],
                  );
                }),
                for (final t in _totalesPorMoneda)
                  pw.TableRow(
                    decoration: pw.BoxDecoration(
                      color: PdfColor.fromHex('#E2E8F0'),
                    ),
                    children: [
                      _pdfBodyCell('TOTAL ${t.moneda}', isBold: true),
                      _pdfBodyCell(t.moneda, isBold: true),
                      _pdfBodyCell(
                        _formatearNativo(t.ingresos, t.moneda),
                        isBold: true,
                      ),
                      if (_canViewGanancias) ...[
                        _pdfBodyCell(
                          t.utilidadCompleta
                              ? _formatearNativo(t.costo, t.moneda)
                              : '—',
                          isBold: true,
                        ),
                        _pdfBodyCell(
                          t.utilidadCompleta
                              ? _formatearNativo(t.ganancia, t.moneda)
                              : '—',
                          isBold: true,
                        ),
                      ],
                    ],
                  ),
              ],
            ),
            // Mismas columnas y mismo formato que el bloque de la pestaña.
            ..._porMonedaPdfBlock(porMoneda),
            pw.SizedBox(height: 16),
            pw.Divider(),
            pw.SizedBox(height: 8),
            pw.Container(
              padding: const pw.EdgeInsets.all(12),
              decoration: pw.BoxDecoration(
                color: PdfColor.fromHex('#F8FAFC'),
                borderRadius: pw.BorderRadius.circular(8),
                border: pw.Border.all(color: PdfColors.grey300, width: 0.8),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                    'Resumen por moneda',
                    style: pw.TextStyle(
                      fontSize: 12,
                      fontWeight: pw.FontWeight.bold,
                      color: PdfColor.fromHex('#0F172A'),
                    ),
                  ),
                  for (final t in _totalesPorMoneda) ...[
                    pw.SizedBox(height: 8),
                    pw.Text(
                      t.moneda,
                      style: pw.TextStyle(
                        fontSize: 11,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                    pw.SizedBox(height: 4),
                    pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        pw.Text(
                          'Ventas:',
                          style: const pw.TextStyle(fontSize: 11),
                        ),
                        pw.Text(
                          _formatearNativo(t.ingresos, t.moneda),
                          style: pw.TextStyle(
                            fontSize: 11,
                            fontWeight: pw.FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                    if (_canViewGanancias) ...[
                      pw.SizedBox(height: 4),
                      pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                        children: [
                          pw.Text(
                            'Ganancia:',
                            style: const pw.TextStyle(fontSize: 11),
                          ),
                          pw.Text(
                            t.utilidadCompleta
                                ? _formatearNativo(t.ganancia, t.moneda)
                                : '—',
                            style: pw.TextStyle(
                              fontSize: 11,
                              fontWeight: pw.FontWeight.bold,
                              color: PdfColor.fromHex('#16A34A'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ],
        ),
      );

      final fileName =
          'Reporte_Proveedores_${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}.pdf';

      if (kIsWeb) {
        await Printing.sharePdf(bytes: await pdf.save(), filename: fileName);
      } else {
        final output = await getTemporaryDirectory();
        final file = File('${output.path}/$fileName');
        await file.writeAsBytes(await pdf.save());

        await Share.shareXFiles([
          XFile(file.path, mimeType: 'application/pdf'),
        ], text: 'Reporte de proveedores $dateLabel');
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Reporte exportado correctamente'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      print('Error al exportar PDF: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al exportar: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isExportingPDF = false);
      }
    }
  }

  Future<void> _exportSupplierReportToExcel() async {
    if (!mounted) return;

    setState(() => _isExportingPDF = true);

    try {
      // Crear un nuevo Excel
      var excelSheet = excel.Excel.createExcel();
      var sheet = excelSheet['Sheet1'];

      // Agregar encabezado
      sheet.appendRow([excel.TextCellValue('Reporte de Ventas por Proveedor')]);
      sheet.appendRow([
        excel.TextCellValue(
          'Período: ${_startDate.day}/${_startDate.month}/${_startDate.year} - ${_endDate.day}/${_endDate.month}/${_endDate.year}',
        ),
      ]);
      if (_selectedWarehouseId != null) {
        sheet.appendRow([
          excel.TextCellValue('Almacén: $_selectedWarehouseName'),
        ]);
      }
      sheet.appendRow([
        excel.TextCellValue(
          'Importes nativos por moneda de venta (no se mezclan CUP y USD)',
        ),
      ]);
      sheet.appendRow([]); // Fila vacía

      // Agregar encabezados de columnas
      sheet.appendRow([
        excel.TextCellValue('Proveedor'),
        excel.TextCellValue('Moneda'),
        excel.TextCellValue('Ventas'),
        if (_canViewGanancias) ...[
          excel.TextCellValue('Costo'),
          excel.TextCellValue('Ganancia'),
        ],
      ]);

      for (var report in _supplierReports) {
        sheet.appendRow([
          excel.TextCellValue(report.nombreProveedor),
          excel.TextCellValue(report.moneda),
          excel.DoubleCellValue(report.totalVentas),
          if (_canViewGanancias) ...[
            excel.DoubleCellValue(
              report.utilidadDisponible ? report.totalCosto : 0,
            ),
            excel.DoubleCellValue(
              report.utilidadDisponible ? report.totalGanancia : 0,
            ),
          ],
        ]);
      }

      for (final t in _totalesPorMoneda) {
        sheet.appendRow([
          excel.TextCellValue('TOTAL ${t.moneda}'),
          excel.TextCellValue(t.moneda),
          excel.DoubleCellValue(t.ingresos),
          if (_canViewGanancias) ...[
            excel.DoubleCellValue(t.utilidadCompleta ? (t.costo ?? 0) : 0),
            excel.DoubleCellValue(t.utilidadCompleta ? (t.ganancia ?? 0) : 0),
          ],
        ]);
      }

      // Desglose de lo cobrado por divisa, con las mismas columnas y el mismo
      // pie que la tabla de la pestaña. Vacío con una sola divisa, y entonces el
      // Excel sale exactamente como antes.
      _porMonedaExcelBlock(sheet, await _porMonedaCobradoParaExport());

      // Guardar archivo
      final fileName =
          'Reporte_Proveedores_${DateTime.now().toString().split(' ')[0]}.xlsx';
      final bytes = excelSheet.encode();

      if (bytes != null) {
        // Convertir a Uint8List
        final uint8bytes = Uint8List.fromList(bytes);

        // Mostrar diálogo de guardado
        await Printing.sharePdf(bytes: uint8bytes, filename: fileName);

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Reporte exportado a Excel correctamente'),
              backgroundColor: Colors.green,
            ),
          );
        }
      }
    } catch (e) {
      print('Error al exportar Excel: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al exportar: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isExportingPDF = false);
      }
    }
  }

  void _onBottomNavTap(int index) {
    switch (index) {
      case 0: // Dashboard
        Navigator.pushNamedAndRemoveUntil(
          context,
          '/dashboard',
          (route) => false,
        );
        break;
      case 1: // Ventas (current)
        break;
      case 2: // Productos
        Navigator.pushNamed(context, '/products-dashboard');
        break;
      case 3: // Inventario
        Navigator.pushNamed(context, '/inventory');
        break;
      case 4: // Configuración
        Navigator.pushNamed(context, '/settings');
        break;
    }
  }

  void _showCancelOrderDialog(VendorOrder order) {
    final commentController = TextEditingController();

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Row(
          children: [
            const Icon(Icons.cancel_outlined, color: Colors.red, size: 24),
            const SizedBox(width: 8),
            const Text('Cancelar Operación'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '¿Está seguro de cancelar la operación #${order.idOperacion}?',
              style: const TextStyle(fontSize: 16),
            ),
            const SizedBox(height: 8),
            const Text(
              'Esta acción no se puede deshacer.',
              style: TextStyle(
                fontSize: 14,
                color: Colors.red,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: commentController,
              decoration: const InputDecoration(
                labelText: 'Motivo de cancelación',
                hintText: 'Ingrese el motivo por el cual cancela la operación',
                border: OutlineInputBorder(),
              ),
              maxLines: 3,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('No, mantener'),
          ),
          ElevatedButton(
            onPressed: () => _cancelOrder(order, commentController.text),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('Sí, cancelar'),
          ),
        ],
      ),
    );
  }

  Future<void> _cancelOrder(VendorOrder order, String comment) async {
    try {
      Navigator.pop(context); // Close dialog

      // Show loading
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (context) => const AlertDialog(
          content: Row(
            children: [
              CircularProgressIndicator(),
              SizedBox(width: 16),
              Text('Cancelando operación...'),
            ],
          ),
        ),
      );

      // Use the RPC fn_registrar_cambio_estado_operacion with estado 3 (cancelada)
      final supabase = Supabase.instance.client;
      final result = await supabase.rpc(
        'fn_registrar_cambio_estado_operacion',
        params: {
          'p_id_operacion': order.idOperacion,
          'p_nuevo_estado': 3, // Estado cancelada
        },
      );

      Navigator.pop(context); // Close loading dialog

      if (result != null && result['success'] == true) {
        // Show success message
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Operación cancelada exitosamente'),
              backgroundColor: Colors.orange,
            ),
          );
        }

        // Refresh the data
        _loadVendorReports();
      } else {
        // Show error message
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                result?['message'] ?? 'Error al cancelar la operación',
              ),
              backgroundColor: Colors.red,
            ),
          );
        }
      }
    } catch (e) {
      Navigator.pop(context); // Close loading dialog if still open

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }
}

class _AnalystFeatureChip extends StatelessWidget {
  final IconData icon;
  final String label;

  const _AnalystFeatureChip({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.primary.withOpacity(0.08),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.primary.withOpacity(0.2)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: AppColors.primary),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}
