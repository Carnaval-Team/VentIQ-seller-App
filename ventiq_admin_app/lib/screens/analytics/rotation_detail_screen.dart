import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../config/app_colors.dart';
import '../../models/analytics/product_rotation.dart';
import '../../services/analytics_service.dart';
import '../../services/export_service.dart';
import '../../services/user_preferences_service.dart';
import '../../widgets/admin_navigation_chrome.dart';
import '../../widgets/admin_drawer.dart';

/// Rotación de productos con datos reales (unidades vendidas en ventas
/// completadas ÷ stock actual, anualizado), período 30/90/180 días y
/// exportación a Excel/PDF de la tabla visible. Ordenada de menor a mayor
/// rotación para revisar primero el bajo movimiento.
class RotationDetailScreen extends StatefulWidget {
  const RotationDetailScreen({super.key});

  @override
  State<RotationDetailScreen> createState() => _RotationDetailScreenState();
}

class _RotationDetailScreenState extends State<RotationDetailScreen> {
  static final _fmtCantidad = NumberFormat('#,##0.##');
  static final _fmtFecha = DateFormat('dd/MM/yyyy');

  int _dias = 90;
  RotationReport? _report;
  bool _isLoading = true;
  String? _error;
  bool _exporting = false;
  String? _exportingFormat;
  String _query = '';
  final _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final report = await AnalyticsService.getRotationByProduct(dias: _dias);
      if (!mounted) return;
      setState(() {
        _report = report;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _isLoading = false;
      });
    }
  }

  List<ProductRotation> get _filasVisible {
    final productos = _report?.productos ?? const <ProductRotation>[];
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return productos;
    return productos
        .where(
          (p) =>
              p.denominacion.toLowerCase().contains(q) ||
              (p.sku ?? '').toLowerCase().contains(q) ||
              p.categoria.toLowerCase().contains(q),
        )
        .toList();
  }

  Future<String> _nombreTienda() async {
    try {
      final idTienda = await UserPreferencesService().getIdTienda();
      if (idTienda == null) return 'Tienda';
      final row = await Supabase.instance.client
          .from('app_dat_tienda')
          .select('denominacion')
          .eq('id', idTienda)
          .maybeSingle();
      return row?['denominacion']?.toString() ?? 'Tienda $idTienda';
    } catch (_) {
      return 'Tienda';
    }
  }

  Future<void> _exportar(String format) async {
    final filas = _filasVisible;
    if (filas.isEmpty || _exporting) return;
    setState(() {
      _exporting = true;
      _exportingFormat = format;
    });
    try {
      final report = _report!;
      await ExportService().exportRotationReport(
        context: context,
        storeName: await _nombreTienda(),
        dias: _dias,
        filas: filas.map((p) => p.toExportRow()).toList(),
        format: format,
        resumenLinea:
            '${report.totalProductos} productos · '
            '${report.sinMovimiento} sin movimiento · '
            '${report.lenta} lentos · '
            'rotación promedio ${report.rotacionPromedio == null ? '—' : '${report.rotacionPromedio!.toStringAsFixed(2)}/año'}',
      );
    } finally {
      if (mounted) {
        setState(() {
          _exporting = false;
          _exportingFormat = null;
        });
      }
    }
  }

  Color _colorClasificacion(String c) {
    switch (c) {
      case 'Alta':
        return AppColors.success;
      case 'Buena':
        return AppColors.primary;
      case 'Regular':
        return AppColors.warning;
      case 'Lenta':
      case 'Agotado':
        return AppColors.error;
      default:
        return AppColors.textSecondary;
    }
  }

  String _num(double v) => _fmtCantidad.format(v);
  String _numOrNull(double? v, String pattern) =>
      v == null ? '—' : NumberFormat(pattern).format(v);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        actions: const [EndDrawerButton()],
        title: const Text('Rotación de productos'),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
      ),
      endDrawer: const AdminDrawer(),
      body: _isLoading
          ? const Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 16),
                  Text('Cargando rotación…'),
                ],
              ),
            )
          : _error != null
          ? _buildError()
          : _buildContent(),
    );
  }

  Widget _buildError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(
              Icons.cloud_off_outlined,
              size: 40,
              color: AppColors.textSecondary,
            ),
            const SizedBox(height: 12),
            const Text(
              'No se pudo cargar la rotación de productos.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textSecondary),
            ),
            const SizedBox(height: 4),
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 11, color: AppColors.textLight),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _load,
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Reintentar'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _card({required Widget child, Color accent = AppColors.primary}) {
    return Material(
      color: AppColors.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(height: 3, color: accent),
          Padding(padding: const EdgeInsets.all(16), child: child),
        ],
      ),
    );
  }

  Widget _resumenChip(String etiqueta, String valor, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            etiqueta.toUpperCase(),
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            valor,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildContent() {
    final report = _report!;
    final filas = _filasVisible;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1200),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: SegmentedButton<int>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(value: 30, label: Text('30 días')),
                        ButtonSegment(value: 90, label: Text('90 días')),
                        ButtonSegment(value: 180, label: Text('180 días')),
                      ],
                      selected: {_dias},
                      onSelectionChanged: _isLoading
                          ? null
                          : (next) {
                              setState(() => _dias = next.first);
                              _load();
                            },
                    ),
                  ),
                  const SizedBox(width: 12),
                  FilledButton.icon(
                    onPressed: (_exporting || filas.isEmpty)
                        ? null
                        : () => _exportar('excel'),
                    icon: _exportingFormat == 'excel'
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.table_chart_outlined, size: 18),
                    label: const Text('Excel'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonalIcon(
                    onPressed: (_exporting || filas.isEmpty)
                        ? null
                        : () => _exportar('pdf'),
                    icon: _exportingFormat == 'pdf'
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.picture_as_pdf_outlined, size: 18),
                    label: const Text('PDF'),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              _card(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        _resumenChip(
                          'Con stock',
                          '${report.conStock}',
                          AppColors.primary,
                        ),
                        _resumenChip(
                          'Sin movimiento',
                          '${report.sinMovimiento}',
                          AppColors.textSecondary,
                        ),
                        _resumenChip(
                          'Lenta',
                          '${report.lenta}',
                          AppColors.error,
                        ),
                        _resumenChip(
                          'Alta',
                          '${report.alta}',
                          AppColors.success,
                        ),
                        _resumenChip(
                          'Rotación promedio/año',
                          report.rotacionPromedio == null
                              ? '—'
                              : report.rotacionPromedio!.toStringAsFixed(2),
                          AppColors.primary,
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Rotación (${_dias}d) = vendidas ÷ stock actual (1.00× = '
                      'vendiste una vez tu stock en estos $_dias días; < 1× = '
                      'aún no se vendió completo). Rotación/año = ese mismo '
                      'ritmo proyectado a 12 meses. Cobertura = días que dura '
                      'el stock actual al ritmo de ventas del período.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _searchCtrl,
                decoration: const InputDecoration(
                  hintText: 'Buscar producto, SKU o categoría…',
                  prefixIcon: Icon(Icons.search, size: 20),
                  border: OutlineInputBorder(),
                  isDense: true,
                  filled: true,
                  fillColor: AppColors.surface,
                ),
                onChanged: (v) => setState(() => _query = v),
              ),
              const SizedBox(height: 12),
              _card(
                accent: AppColors.success,
                child: filas.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.symmetric(vertical: 24),
                        child: Center(
                          child: Text(
                            'Sin productos para mostrar en este período.',
                            style: TextStyle(color: AppColors.textSecondary),
                          ),
                        ),
                      )
                    : SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: DataTable(
                          columns: [
                            const DataColumn(label: Text('Producto')),
                            const DataColumn(label: Text('Categoría')),
                            const DataColumn(label: Text('Stock'), numeric: true),
                            const DataColumn(
                              label: Text('Vendidas'),
                              numeric: true,
                            ),
                            DataColumn(
                              label: Text('Rotación (${_dias}d)'),
                              tooltip:
                                  'Veces que vendiste tu stock actual en los '
                                  'últimos $_dias días (vendidas ÷ stock).',
                              numeric: true,
                            ),
                            DataColumn(
                              label: const Text('Rotación/año'),
                              tooltip:
                                  'Veces que renovarías tu stock en un año si '
                                  'mantienes el ritmo de los últimos $_dias días.',
                              numeric: true,
                            ),
                            const DataColumn(
                              label: Text('Cobertura días'),
                              tooltip:
                                  'Días que alcanza el stock actual al ritmo '
                                  'de ventas del período.',
                              numeric: true,
                            ),
                            const DataColumn(label: Text('Última venta')),
                            const DataColumn(label: Text('Estado')),
                          ],
                          rows: [
                            for (final p in filas)
                              DataRow(
                                cells: [
                                  DataCell(
                                    SizedBox(
                                      width: 230,
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Text(
                                            p.denominacion,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                          if ((p.sku ?? '').isNotEmpty)
                                            Text(
                                              p.sku!,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontSize: 11,
                                                color: AppColors.textSecondary,
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  DataCell(Text(p.categoria)),
                                  DataCell(Text(_num(p.stockActual))),
                                  DataCell(Text(_num(p.unidadesVendidas))),
                                  DataCell(
                                    Text(
                                      p.rotacionPeriodo == null
                                          ? '—'
                                          : '${_numOrNull(p.rotacionPeriodo, '#,##0.00')}×',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontFeatures: [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ),
                                  DataCell(
                                    Text(
                                      p.rotacionAnual == null
                                          ? '—'
                                          : '${_numOrNull(p.rotacionAnual, '#,##0.00')}×',
                                      style: const TextStyle(
                                        fontFeatures: [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ),
                                  DataCell(
                                    Text(_numOrNull(p.diasCobertura, '#,##0')),
                                  ),
                                  DataCell(
                                    Text(
                                      p.ultimaVenta == null
                                          ? '—'
                                          : _fmtFecha.format(p.ultimaVenta!),
                                    ),
                                  ),
                                  DataCell(
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 4,
                                      ),
                                      decoration: BoxDecoration(
                                        color: _colorClasificacion(
                                          p.clasificacion,
                                        ).withValues(alpha: 0.1),
                                        borderRadius: BorderRadius.circular(
                                          999,
                                        ),
                                      ),
                                      child: Text(
                                        p.clasificacion,
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: _colorClasificacion(
                                            p.clasificacion,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                          ],
                        ),
                      ),
              ),
              const SizedBox(height: 8),
              Text(
                '${filas.length} de ${report.totalProductos} productos · '
                'La exportación incluye las filas visibles con el filtro actual.',
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: AppColors.textSecondary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
