import 'package:flutter/material.dart';

import '../config/app_colors.dart';
import '../services/financial_service.dart';
import '../services/gastos_service.dart';
import '../utils/gastos_utils.dart';
import '../widgets/admin_drawer.dart';
import '../widgets/admin_navigation_chrome.dart';
import '../widgets/financial_menu_widget.dart';
import 'finanzas/finance_ui.dart';

/// Historial de actividades financieras (fase 5).
///
/// El filtro por tipo se aplica también a la paginación (R6). Los errores se
/// muestran con reintento en lugar de confundirse con «sin actividades».
class FinancialActivityHistoryScreen extends StatefulWidget {
  const FinancialActivityHistoryScreen({super.key});

  @override
  State<FinancialActivityHistoryScreen> createState() =>
      _FinancialActivityHistoryScreenState();
}

class _FinancialActivityHistoryScreenState
    extends State<FinancialActivityHistoryScreen> {
  final FinancialService _financialService = FinancialService();
  final ScrollController _scrollController = ScrollController();

  List<Map<String, dynamic>> _activities = [];
  bool _isLoading = true;
  bool _isLoadingMore = false;
  bool _hasMore = true;
  int _currentPage = 1;
  int _generacion = 0;
  String? _selectedFilter;
  String? _error;

  final List<Map<String, String?>> _filterOptions = [
    {'value': null, 'label': 'Todas las actividades'},
    {'value': 'gasto_registrado', 'label': 'Gastos registrados'},
    {'value': 'gasto_actualizado', 'label': 'Gastos actualizados'},
    {'value': 'gasto_anulado', 'label': 'Gastos anulados'},
    {'value': 'gasto_eliminado', 'label': 'Gastos eliminados'},
    {'value': 'egreso_clasificado', 'label': 'Egresos clasificados'},
    {'value': 'operacion_procesada', 'label': 'Operaciones procesadas'},
    {'value': 'operacion_omitida', 'label': 'Operaciones omitidas'},
    {'value': 'operacion_eliminada', 'label': 'Operaciones eliminadas'},
  ];

  @override
  void initState() {
    super.initState();
    _loadActivities();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.pixels >=
            _scrollController.position.maxScrollExtent - 200 &&
        !_isLoadingMore &&
        _hasMore) {
      _loadMoreActivities();
    }
  }

  Future<void> _loadActivities() async {
    final gen = ++_generacion;
    setState(() {
      _isLoading = true;
      _error = null;
      _currentPage = 1;
      _activities = [];
    });
    try {
      final result = await _financialService.getActivityHistory(
        page: 1,
        tipoActividad: _selectedFilter,
      );
      if (!mounted || gen != _generacion) return;
      setState(() {
        _activities = List<Map<String, dynamic>>.from(
          result['data'] as List? ?? const [],
        );
        _hasMore = result['hasMore'] == true;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted || gen != _generacion) return;
      setState(() {
        _error = errorGastos(e).mensaje;
        _isLoading = false;
      });
    }
  }

  Future<void> _loadMoreActivities() async {
    if (_isLoadingMore || !_hasMore || _isLoading) return;
    final gen = _generacion;
    setState(() => _isLoadingMore = true);
    try {
      final result = await _financialService.getActivityHistory(
        page: _currentPage + 1,
        tipoActividad: _selectedFilter,
      );
      if (!mounted || gen != _generacion) return;
      setState(() {
        _activities.addAll(
          List<Map<String, dynamic>>.from(result['data'] as List? ?? const []),
        );
        _hasMore = result['hasMore'] == true;
        _currentPage++;
        _isLoadingMore = false;
      });
    } catch (e) {
      if (!mounted || gen != _generacion) return;
      setState(() => _isLoadingMore = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'No se pudieron cargar más actividades: ${errorGastos(e).mensaje}',
          ),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 720;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        leading: const AdminBackButton(color: Colors.white),
        titleSpacing: 0,
        title: Text(
          compact ? 'Historial' : 'Historial de actividades',
          style: TextStyle(
            fontSize: compact ? 19 : 20,
            fontWeight: FontWeight.w700,
            color: Colors.white,
          ),
        ),
        actions: const [
          FinancialMenuWidget(),
          EndDrawerButton(),
          SizedBox(width: 2),
        ],
      ),
      endDrawer: const AdminDrawer(),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1100),
          child: Column(
            children: [
              _buildFilterSection(compact),
              if (_isLoading && _activities.isNotEmpty)
                const LinearProgressIndicator(
                  minHeight: 2,
                  color: AppColors.primary,
                ),
              Expanded(child: _buildBody(compact)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFilterSection(bool compact) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        compact ? 16 : 24,
        compact ? 14 : 18,
        compact ? 16 : 24,
        8,
      ),
      child: FinanceCard(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            const FinanceIconTile(
              icon: Icons.filter_list,
              accent: AppColors.primary,
              size: 36,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: DropdownButtonFormField<String?>(
                value: _selectedFilter,
                isExpanded: true,
                decoration: _inputDecoration('Filtrar por tipo'),
                items: _filterOptions
                    .map(
                      (option) => DropdownMenuItem<String?>(
                        value: option['value'],
                        child: Text(
                          option['label']!,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    )
                    .toList(),
                onChanged: (value) {
                  if (value == _selectedFilter) return;
                  setState(() => _selectedFilter = value);
                  _loadActivities();
                },
              ),
            ),
            const SizedBox(width: 6),
            IconButton(
              tooltip: 'Actualizar',
              onPressed: _isLoading ? null : _loadActivities,
              icon: const Icon(Icons.refresh, size: 20),
              style: IconButton.styleFrom(
                foregroundColor: AppColors.textSecondary,
                backgroundColor: Colors.white,
                side: const BorderSide(color: AppColors.border),
                minimumSize: const Size(42, 42),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  InputDecoration _inputDecoration(String label) {
    return InputDecoration(
      labelText: label,
      isDense: true,
      filled: true,
      fillColor: Colors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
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

  Widget _buildBody(bool compact) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return ListView(
        padding: EdgeInsets.all(compact ? 16 : 24),
        children: [
          FinanceCard(
            accent: AppColors.error,
            padding: const EdgeInsets.all(20),
            child: Column(
              children: [
                const FinanceIconTile(
                  icon: Icons.cloud_off_outlined,
                  accent: AppColors.error,
                  size: 52,
                ),
                const SizedBox(height: 12),
                const Text(
                  'No se pudo cargar el historial',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 14),
                ElevatedButton.icon(
                  onPressed: _loadActivities,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('Reintentar'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }
    if (_activities.isEmpty) {
      return ListView(
        padding: EdgeInsets.all(compact ? 16 : 24),
        children: [
          FinanceCard(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 30),
            child: Column(
              children: [
                const FinanceIconTile(
                  icon: Icons.history,
                  accent: AppColors.primary,
                  size: 52,
                ),
                const SizedBox(height: 12),
                Text(
                  _selectedFilter == null
                      ? 'No hay actividades registradas'
                      : 'No hay actividades de este tipo',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  _selectedFilter == null
                      ? 'Las actividades aparecerán aquí cuando se registren gastos, clasifiquen egresos o se resuelvan aprobaciones.'
                      : 'Pruebe con otro filtro o vuelva a todas las actividades.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }
    return RefreshIndicator(
      onRefresh: _loadActivities,
      child: ListView.builder(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          compact ? 16 : 24,
          4,
          compact ? 16 : 24,
          24,
        ),
        itemCount: _activities.length + (_isLoadingMore ? 1 : 0),
        itemBuilder: (context, index) {
          if (index >= _activities.length) {
            return const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(child: CircularProgressIndicator()),
            );
          }
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _buildActivityCard(_activities[index], compact),
          );
        },
      ),
    );
  }

  Widget _buildActivityCard(Map<String, dynamic> activity, bool compact) {
    final tipoActividad =
        activity['tipo_actividad']?.toString() ?? 'desconocido';
    final descripcion =
        activity['descripcion']?.toString() ?? 'Sin descripción';
    final fechaActividad = DateTime.tryParse(
      activity['fecha_actividad']?.toString() ?? '',
    );
    final monto = activity['monto'];
    final metadataRaw = activity['metadata'];
    final metadata = metadataRaw is Map
        ? Map<String, dynamic>.from(metadataRaw)
        : <String, dynamic>{};
    final moneda = metadata['moneda']?.toString();
    final montoCup = metadata['monto_cup'];
    final visual = _activityVisual(tipoActividad);
    final amountText = monto is num
        ? formatoMonto(monto, moneda)
        : (monto == null ? null : formatoMonto(num.tryParse('$monto'), moneda));
    final montoCupText = (moneda != null && moneda != 'CUP' && montoCup is num)
        ? '≈ ${formatoMonto(montoCup, 'CUP')}'
        : null;

    final detalle = <String>[];
    if ((metadata['anterior'] ?? '').toString().isNotEmpty &&
        (metadata['nueva'] ?? '').toString().isNotEmpty) {
      detalle.add(
        '${etiquetaClasificacionSalida(metadata['anterior']?.toString())} → '
        '${etiquetaClasificacionSalida(metadata['nueva']?.toString())}',
      );
    }
    if ((metadata['nota'] ?? '').toString().isNotEmpty) {
      detalle.add('Nota: ${metadata['nota']}');
    }
    for (final entry in metadata.entries) {
      if (const {
        'moneda',
        'monto_cup',
        'anterior',
        'nueva',
        'nota',
        'id_gasto',
        'id_gasto_anulado',
        'fuente',
      }.contains(entry.key)) {
        continue;
      }
      if (entry.value == null || '${entry.value}'.trim().isEmpty) continue;
      detalle.add('${entry.key}: ${entry.value}');
    }

    return FinanceCard(
      padding: EdgeInsets.all(compact ? 12 : 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FinanceIconTile(
                icon: visual.icon,
                accent: visual.color,
                size: compact ? 36 : 40,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      descripcion,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                        height: 1.25,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        FinanceStatusPill(
                          label: visual.label,
                          color: visual.color,
                        ),
                        if (fechaActividad != null)
                          Text(
                            _formatDateTime(fechaActividad),
                            style: const TextStyle(
                              fontSize: 11,
                              color: AppColors.textSecondary,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              if (amountText != null) ...[
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: compact ? 108 : 160),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: Text(
                          amountText,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: visual.color,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      if (montoCupText != null)
                        Text(
                          montoCupText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 10.5,
                            color: AppColors.textSecondary,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ],
          ),
          if (detalle.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final linea in detalle.take(4))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Text(
                        linea,
                        maxLines: 2,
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
          ],
        ],
      ),
    );
  }

  _ActivityVisual _activityVisual(String tipo) {
    switch (tipo) {
      case 'gasto_registrado':
        return const _ActivityVisual(
          Icons.receipt_long_outlined,
          AppColors.primary,
          'Registrado',
        );
      case 'gasto_actualizado':
        return const _ActivityVisual(
          Icons.edit_outlined,
          AppColors.primary,
          'Editado',
        );
      case 'gasto_anulado':
        return const _ActivityVisual(Icons.block, AppColors.error, 'Anulado');
      case 'gasto_eliminado':
        return const _ActivityVisual(
          Icons.remove_circle_outline,
          AppColors.error,
          'Eliminado',
        );
      case 'egreso_clasificado':
        return const _ActivityVisual(
          Icons.swap_horiz,
          AppColors.info,
          'Clasificado',
        );
      case 'operacion_procesada':
        return const _ActivityVisual(
          Icons.check_circle_outline,
          AppColors.success,
          'Procesado',
        );
      case 'operacion_omitida':
      case 'operacion_eliminada':
        return const _ActivityVisual(
          Icons.remove_circle_outline,
          AppColors.textSecondary,
          'Omitido',
        );
      default:
        return const _ActivityVisual(
          Icons.info_outline,
          AppColors.textSecondary,
          'Actividad',
        );
    }
  }

  String _formatDateTime(DateTime dateTime) {
    final local = dateTime.toLocal();
    final dd = local.day.toString().padLeft(2, '0');
    final mm = local.month.toString().padLeft(2, '0');
    final hh = local.hour.toString().padLeft(2, '0');
    final min = local.minute.toString().padLeft(2, '0');
    return '$dd/$mm/${local.year} $hh:$min';
  }
}

class _ActivityVisual {
  final IconData icon;
  final Color color;
  final String label;

  const _ActivityVisual(this.icon, this.color, this.label);
}
