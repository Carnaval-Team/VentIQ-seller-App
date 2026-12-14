import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:intl/intl.dart';
import '../../config/app_colors.dart';
import '../../models/hr/hr_attendance.dart';
import '../../models/hr/hr_dashboard_data.dart';
import '../../services/hr/hr_attendance_service.dart';
import '../../services/hr/hr_dashboard_service.dart';
import '../../services/store_service.dart';
import '../../services/subscription_service.dart';
import '../../widgets/hr/hr_drawer.dart';
import '../../widgets/hr/hr_kpi_card.dart';
import '../../widgets/hr/hr_modalidad_badge.dart';
import '../../widgets/admin_navigation_chrome.dart';

class HRDashboardScreen extends StatefulWidget {
  const HRDashboardScreen({super.key});

  @override
  State<HRDashboardScreen> createState() => _HRDashboardScreenState();
}

class _HRDashboardScreenState extends State<HRDashboardScreen> {
  bool _isLoading = true;
  int? _storeId;
  bool _fromGerente = false;

  HRDashboardSummary? _summary;
  List<HRTopWorker> _topWorkers = [];
  List<HRAttendance> _currentlyWorking = [];

  // Selector de mes
  late DateTime _selectedMonth;
  late DateTime _fechaDesde;
  late DateTime _fechaHasta;

  final _currencyFormat = NumberFormat('#,##0.00');

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _selectedMonth = DateTime(now.year, now.month, 1);
    _updateDateRange();
    _initializeData();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final args = ModalRoute.of(context)?.settings.arguments;
    if (args is Map<String, dynamic>) {
      _fromGerente = args['fromGerente'] as bool? ?? false;
    }
  }

  void _updateDateRange() {
    _fechaDesde = DateTime(_selectedMonth.year, _selectedMonth.month, 1);
    _fechaHasta = DateTime(_selectedMonth.year, _selectedMonth.month + 1, 0);
  }

  void _changeMonth(int delta) {
    setState(() {
      _selectedMonth = DateTime(
        _selectedMonth.year,
        _selectedMonth.month + delta,
        1,
      );
      _updateDateRange();
    });
    _loadData();
  }

  Future<void> _initializeData() async {
    try {
      // Verificar que tiene plan Pro o Avanzado
      final hasPlan = await SubscriptionService().hasProPlanInAnyStore();
      if (!hasPlan) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('El módulo de Recursos Humanos requiere plan Pro o Avanzado'),
              backgroundColor: Colors.orange,
            ),
          );
          Navigator.pop(context);
        }
        return;
      }

      final storeData = await StoreService.getWorkerRequiredData();
      if (storeData == null) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }
      setState(() {
        _storeId = storeData['storeId'] as int?;
      });
      await _loadData();
    } catch (e) {
      print('❌ Error inicializando datos HR: $e');
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _loadData() async {
    if (_storeId == null) return;
    setState(() => _isLoading = true);

    try {
      final results = await Future.wait([
        HRDashboardService.getDashboardSummary(
          storeId: _storeId!,
          fechaDesde: _fechaDesde,
          fechaHasta: _fechaHasta,
        ),
        HRDashboardService.getTopWorkersByPay(
          storeId: _storeId!,
          fechaDesde: _fechaDesde,
          fechaHasta: _fechaHasta,
        ),
        HRAttendanceService.getWorkersCurrentlyWorking(_storeId!),
      ]);

      if (mounted) {
        setState(() {
          _summary = results[0] as HRDashboardSummary;
          _topWorkers = results[1] as List<HRTopWorker>;
          _currentlyWorking = results[2] as List<HRAttendance>;
          _isLoading = false;
        });
      }
    } catch (e) {
      print('❌ Error cargando datos HR: $e');
      if (mounted) {
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al cargar datos: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        title: const Text(
          'Dashboard RR.HH.',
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
            icon: const Icon(Icons.refresh, color: Colors.white),
            onPressed: _loadData,
            tooltip: 'Actualizar',
          ),
          Builder(
            builder: (context) => IconButton(
              icon: const Icon(Icons.menu, color: Colors.white),
              onPressed: () => Scaffold.of(context).openEndDrawer(),
              tooltip: 'Menu',
            ),
          ),
        ],
      ),
      endDrawer: HRDrawer(isFromGerente: _fromGerente),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _loadData,
              child: SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildMonthSelector(),
                    const SizedBox(height: 16),
                    _buildKPICards(),
                    const SizedBox(height: 20),
                    _buildHoursChart(),
                    const SizedBox(height: 20),
                    _buildSalaryChart(),
                    const SizedBox(height: 20),
                    _buildTopWorkersSection(),
                    const SizedBox(height: 20),
                    _buildCurrentlyWorkingSection(),
                  ],
                ),
              ),
            ),
    );
  }

  Widget _buildMonthSelector() {
    final monthName = DateFormat('MMMM yyyy').format(_selectedMonth);
    return Card(
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              icon: const Icon(Icons.chevron_left),
              onPressed: () => _changeMonth(-1),
            ),
            Text(
              monthName.substring(0, 1).toUpperCase() + monthName.substring(1),
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
              ),
            ),
            IconButton(
              icon: const Icon(Icons.chevron_right),
              onPressed: () => _changeMonth(1),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildKPICards() {
    return GridView.count(
      crossAxisCount: 2,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 8,
      crossAxisSpacing: 8,
      childAspectRatio: 1.3,
      children: [
        // KPI de tiempo: se adapta a la modalidad predominante del período.
        // Con plantilla mixta se muestran días arriba y horas como subtítulo,
        // porque los días sí son sumables entre ambas modalidades.
        if (_summary?.tieneDias ?? false)
          HRKpiCard(
            title: 'Total Dias',
            value: _formatDias(_summary?.totalDias ?? 0),
            icon: Icons.today,
            color: AppColors.info,
            subtitle: (_summary?.esMixto ?? false)
                ? '+ ${_summary!.totalHoras.toStringAsFixed(1)}h por hora'
                : '${_summary?.totalRegistros ?? 0} registros',
          )
        else
          HRKpiCard(
            title: 'Total Horas',
            value: '${_summary?.totalHoras.toStringAsFixed(1) ?? "0"}h',
            icon: Icons.access_time,
            color: AppColors.info,
            subtitle: '${_summary?.totalRegistros ?? 0} registros',
          ),
        HRKpiCard(
          title: 'Salario Base',
          value: '\$${_currencyFormat.format(_summary?.totalSalarioBase ?? 0)}',
          icon: Icons.attach_money,
          color: AppColors.primary,
        ),
        HRKpiCard(
          title: 'PPR Total',
          value: '\$${_currencyFormat.format(_summary?.totalPPR ?? 0)}',
          icon: Icons.emoji_events,
          color: AppColors.warning,
        ),
        HRKpiCard(
          title: 'Total General',
          value: '\$${_currencyFormat.format(_summary?.totalGeneral ?? 0)}',
          icon: Icons.account_balance_wallet,
          color: AppColors.success,
        ),
      ],
    );
  }

  /// Formatea una cantidad de días sin decimales innecesarios: 12 / 12.5
  String _formatDias(double dias) => dias == dias.roundToDouble()
      ? dias.toStringAsFixed(0)
      : dias.toStringAsFixed(2);

  Widget _buildHoursChart() {
    final dailyData = _summary?.dailyData ?? [];
    // Si en el período hay jornadas por día, el gráfico pasa a medir días:
    // sumar horas de quien cobra por día sugeriría que de ahí sale su pago.
    final porDia = _summary?.tieneDias ?? false;
    final titulo = porDia ? 'Dias Trabajados por Fecha' : 'Horas Trabajadas por Dia';
    final sufijo = porDia ? 'd' : 'h';
    double valorDe(HRDailyData d) => porDia ? d.dias : d.horas;

    if (dailyData.isEmpty) {
      return _buildEmptyChartCard(titulo, 'Sin datos para este periodo');
    }

    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              titulo,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: 200,
              child: BarChart(
                BarChartData(
                  alignment: BarChartAlignment.spaceAround,
                  maxY: dailyData.map(valorDe).fold(0.0, (a, b) => a > b ? a : b) * 1.2,
                  barTouchData: BarTouchData(
                    touchTooltipData: BarTouchTooltipData(
                      getTooltipItem: (group, groupIndex, rod, rodIndex) {
                        return BarTooltipItem(
                          '${valorDe(dailyData[groupIndex]).toStringAsFixed(1)}$sufijo',
                          const TextStyle(color: Colors.white, fontSize: 12),
                        );
                      },
                    ),
                  ),
                  titlesData: FlTitlesData(
                    show: true,
                    bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        getTitlesWidget: (value, meta) {
                          final idx = value.toInt();
                          if (idx >= 0 && idx < dailyData.length) {
                            final day = dailyData[idx].fecha.split('-').last;
                            return Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(day, style: const TextStyle(fontSize: 9)),
                            );
                          }
                          return const SizedBox.shrink();
                        },
                        reservedSize: 24,
                      ),
                    ),
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 32,
                        getTitlesWidget: (value, meta) {
                          return Text(
                            '${value.toInt()}$sufijo',
                            style: const TextStyle(fontSize: 10),
                          );
                        },
                      ),
                    ),
                    topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                    rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                  ),
                  borderData: FlBorderData(show: false),
                  gridData: FlGridData(
                    show: true,
                    drawVerticalLine: false,
                    horizontalInterval: 2,
                  ),
                  barGroups: List.generate(dailyData.length, (index) {
                    return BarChartGroupData(
                      x: index,
                      barRods: [
                        BarChartRodData(
                          toY: valorDe(dailyData[index]),
                          color: AppColors.info,
                          width: dailyData.length > 20 ? 6 : 12,
                          borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                        ),
                      ],
                    );
                  }),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSalaryChart() {
    final dailyData = _summary?.dailyData ?? [];
    if (dailyData.isEmpty) {
      return _buildEmptyChartCard('Salario Acumulado', 'Sin datos para este periodo');
    }

    // Calcular acumulados
    double acumulado = 0;
    final acumulados = <double>[];
    for (final d in dailyData) {
      acumulado += d.total;
      acumulados.add(acumulado);
    }
    final maxY = acumulados.isEmpty ? 100.0 : acumulados.last * 1.1;

    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Salario Acumulado del Mes',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: 200,
              child: LineChart(
                LineChartData(
                  minY: 0,
                  maxY: maxY,
                  lineTouchData: LineTouchData(
                    touchTooltipData: LineTouchTooltipData(
                      getTooltipItems: (spots) {
                        return spots.map((spot) {
                          return LineTooltipItem(
                            '\$${_currencyFormat.format(spot.y)}',
                            const TextStyle(color: Colors.white, fontSize: 12),
                          );
                        }).toList();
                      },
                    ),
                  ),
                  titlesData: FlTitlesData(
                    bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        getTitlesWidget: (value, meta) {
                          final idx = value.toInt();
                          if (idx >= 0 && idx < dailyData.length) {
                            final day = dailyData[idx].fecha.split('-').last;
                            return Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(day, style: const TextStyle(fontSize: 9)),
                            );
                          }
                          return const SizedBox.shrink();
                        },
                        reservedSize: 24,
                      ),
                    ),
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 48,
                        getTitlesWidget: (value, meta) {
                          return Text(
                            '\$${_currencyFormat.format(value)}',
                            style: const TextStyle(fontSize: 9),
                          );
                        },
                      ),
                    ),
                    topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                    rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                  ),
                  borderData: FlBorderData(show: false),
                  gridData: FlGridData(show: true, drawVerticalLine: false),
                  lineBarsData: [
                    LineChartBarData(
                      spots: List.generate(acumulados.length, (i) {
                        return FlSpot(i.toDouble(), acumulados[i]);
                      }),
                      isCurved: true,
                      color: AppColors.success,
                      barWidth: 3,
                      dotData: const FlDotData(show: false),
                      belowBarData: BarAreaData(
                        show: true,
                        color: AppColors.success.withOpacity(0.1),
                      ),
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

  Widget _buildEmptyChartCard(String title, String message) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 16),
            Icon(Icons.bar_chart, size: 48, color: Colors.grey[300]),
            const SizedBox(height: 8),
            Text(message, style: TextStyle(color: Colors.grey[500])),
          ],
        ),
      ),
    );
  }

  Widget _buildTopWorkersSection() {
    // Calcular promedios para datos de interes
    final totalWorkers = _topWorkers.length;
    double avgDiasPerWorker = 0;
    double avgSalarioPerDia = 0;
    double avgHorasPerWorker = 0;
    double avgSalarioPerHour = 0;
    // Con plantilla mixta los promedios por hora solo se calculan sobre quienes
    // realmente cobran por hora; mezclarlos falsearía la tarifa media.
    final workersPorHora = _topWorkers.where((w) => !w.esPorDia).toList();
    if (totalWorkers > 0) {
      final sumDias = _topWorkers.fold<double>(0, (a, w) => a + w.totalDias);
      final sumBase = _topWorkers.fold<double>(0, (a, w) => a + w.totalSalarioBase);
      avgDiasPerWorker = sumDias / totalWorkers;
      avgSalarioPerDia = sumDias > 0 ? sumBase / sumDias : 0;
    }
    if (workersPorHora.isNotEmpty) {
      final sumHoras = workersPorHora.fold<double>(0, (a, w) => a + w.totalHoras);
      final sumBaseHora =
          workersPorHora.fold<double>(0, (a, w) => a + w.totalSalarioBase);
      avgHorasPerWorker = sumHoras / workersPorHora.length;
      avgSalarioPerHour = sumHoras > 0 ? sumBaseHora / sumHoras : 0;
    }
    final hayPorDia = _topWorkers.any((w) => w.esPorDia);

    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Trabajadores Destacados',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                ),
                if (totalWorkers > 0)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppColors.info.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '$totalWorkers trabajadores',
                      style: const TextStyle(fontSize: 11, color: AppColors.info, fontWeight: FontWeight.w500),
                    ),
                  ),
              ],
            ),
            // Stats resumen
            if (totalWorkers > 0) ...[
              const SizedBox(height: 10),
              // Los promedios se expresan en la unidad predominante para que
              // el número tenga un significado real y no una mezcla de ambas.
              Row(
                children: [
                  if (hayPorDia) ...[
                    _buildMiniStat('Prom. dias/persona', _formatDias(avgDiasPerWorker)),
                    const SizedBox(width: 16),
                    _buildMiniStat('Prom. \$/dia', '\$${_currencyFormat.format(avgSalarioPerDia)}'),
                  ] else ...[
                    _buildMiniStat('Prom. horas/persona', '${avgHorasPerWorker.toStringAsFixed(1)}h'),
                    const SizedBox(width: 16),
                    _buildMiniStat('Prom. \$/hora', '\$${_currencyFormat.format(avgSalarioPerHour)}'),
                  ],
                  const SizedBox(width: 16),
                  _buildMiniStat('Costo total', '\$${_currencyFormat.format(_summary?.totalGeneral ?? 0)}'),
                ],
              ),
            ],
            const SizedBox(height: 12),
            if (_topWorkers.isEmpty)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    children: [
                      Icon(Icons.people_outline, size: 48, color: Colors.grey[300]),
                      const SizedBox(height: 8),
                      Text(
                        'Sin datos para este periodo',
                        style: TextStyle(color: Colors.grey[500]),
                      ),
                    ],
                  ),
                ),
              )
            else
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: MediaQuery.of(context).size.width - 64,
                  ),
                  child: DataTable(
                    columnSpacing: 12,
                    headingTextStyle: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 11,
                      color: AppColors.textPrimary,
                    ),
                    dataTextStyle: const TextStyle(fontSize: 11),
                    headingRowColor: WidgetStateProperty.all(
                      AppColors.primary.withOpacity(0.05),
                    ),
                    columns: const [
                      DataColumn(label: Text('#')),
                      DataColumn(label: Text('Nombre')),
                      DataColumn(label: Text('Rol')),
                      DataColumn(label: Text('Mod.')),
                      DataColumn(label: Text('Dias'), numeric: true),
                      DataColumn(label: Text('Horas'), numeric: true),
                      DataColumn(label: Text('Base'), numeric: true),
                      DataColumn(label: Text('PPR'), numeric: true),
                      DataColumn(label: Text('Total'), numeric: true),
                      DataColumn(label: Text('Prom.'), numeric: true),
                      DataColumn(label: Text('')),
                    ],
                    rows: List.generate(_topWorkers.length, (i) {
                      final w = _topWorkers[i];
                      // El promedio se expresa en la unidad de SU modalidad:
                      // $/día para quien cobra por día, $/hora para el resto.
                      final avgPorUnidad = w.esPorDia
                          ? (w.totalDias > 0 ? w.totalGeneral / w.totalDias : 0.0)
                          : (w.totalHoras > 0 ? w.totalGeneral / w.totalHoras : 0.0);
                      return DataRow(
                        color: i == 0
                            ? WidgetStateProperty.all(AppColors.success.withOpacity(0.05))
                            : null,
                        cells: [
                          DataCell(Text(
                            '${i + 1}',
                            style: TextStyle(
                              fontWeight: i < 3 ? FontWeight.w700 : FontWeight.normal,
                              color: i == 0 ? AppColors.success : null,
                            ),
                          )),
                          DataCell(Text(
                            w.nombreCompleto,
                            style: const TextStyle(fontWeight: FontWeight.w500),
                          )),
                          DataCell(Text(
                            w.rolNombre ?? '-',
                            style: TextStyle(fontSize: 10, color: Colors.grey[600]),
                          )),
                          DataCell(HRModalidadBadge(
                            tipoSalario: w.tipoSalario,
                            fontSize: 8,
                          )),
                          DataCell(Text(w.diasFormatted)),
                          DataCell(Text(
                            w.horasFormatted,
                            style: w.esPorDia
                                ? TextStyle(color: Colors.grey[400])
                                : null,
                          )),
                          DataCell(Text('\$${_currencyFormat.format(w.totalSalarioBase)}')),
                          DataCell(Text(
                            '\$${_currencyFormat.format(w.totalPPR)}',
                            style: TextStyle(
                              color: w.totalPPR > 0 ? AppColors.success : null,
                            ),
                          )),
                          DataCell(Text(
                            '\$${_currencyFormat.format(w.totalGeneral)}',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          )),
                          DataCell(Text(
                            '\$${avgPorUnidad.toStringAsFixed(2)}${w.tipoSalario.tarifaSufijo}',
                            style: TextStyle(fontSize: 10, color: Colors.grey[600]),
                          )),
                          DataCell(
                            w.tienePPR
                                ? Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: AppColors.success.withOpacity(0.1),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: const Text(
                                      'PPR',
                                      style: TextStyle(
                                        fontSize: 9,
                                        color: AppColors.success,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  )
                                : const SizedBox.shrink(),
                          ),
                        ],
                      );
                    }),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildMiniStat(String label, String value) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(fontSize: 10, color: Colors.grey[500]),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  String _formatDuration(double hours) {
    final h = hours.floor();
    final m = ((hours - h) * 60).round();
    return '${h}h ${m}m';
  }

  Widget _buildCurrentlyWorkingSection() {
    final timeFormat = DateFormat('HH:mm');
    final totalWorking = _currentlyWorking.length;

    // Acumulados
    double totalHorasAcum = 0;
    double totalGanadoAcum = 0;
    double totalProyectado = 0; // suponiendo hasta 8h tope (solo por hora)
    for (final w in _currentlyWorking) {
      final horas = w.horasTranscurridas ?? 0;
      totalHorasAcum += horas;
      if (w.esPorDia) {
        // Quien cobra por día devenga la jornada completa desde que ficha:
        // sus horas transcurridas no modifican el importe.
        totalGanadoAcum += w.salarioHora;
        totalProyectado += w.salarioHora + w.pagoPorResultado;
      } else {
        totalGanadoAcum += horas * w.salarioHora;
        final horasProyectadas = horas.clamp(0, 8).toDouble();
        totalProyectado += horasProyectadas * w.salarioHora +
            (w.pagoPorResultado > 0 ? w.pagoPorResultado : 0);
      }
    }

    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.work_history, size: 18, color: AppColors.primary),
                const SizedBox(width: 6),
                const Expanded(
                  child: Text(
                    'Trabajadores Activos Ahora',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                ),
                if (totalWorking > 0)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppColors.success.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 6,
                          height: 6,
                          decoration: const BoxDecoration(
                            color: AppColors.success,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '$totalWorking activos',
                          style: const TextStyle(
                            fontSize: 11,
                            color: AppColors.success,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            if (totalWorking > 0) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  _buildMiniStat('Horas acum.', _formatDuration(totalHorasAcum)),
                  const SizedBox(width: 16),
                  _buildMiniStat('Ganado ahora', '\$${_currencyFormat.format(totalGanadoAcum)}'),
                  const SizedBox(width: 16),
                  _buildMiniStat('Proy. (8h+PPR)', '\$${_currencyFormat.format(totalProyectado)}'),
                ],
              ),
            ],
            const SizedBox(height: 12),
            if (_currentlyWorking.isEmpty)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    children: [
                      Icon(Icons.person_off, size: 48, color: Colors.grey[300]),
                      const SizedBox(height: 8),
                      Text(
                        'No hay trabajadores activos en este momento',
                        style: TextStyle(color: Colors.grey[500]),
                      ),
                    ],
                  ),
                ),
              )
            else
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: MediaQuery.of(context).size.width - 64,
                  ),
                  child: DataTable(
                    columnSpacing: 12,
                    headingTextStyle: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 11,
                      color: AppColors.textPrimary,
                    ),
                    dataTextStyle: const TextStyle(fontSize: 11),
                    headingRowColor: WidgetStateProperty.all(
                      AppColors.success.withOpacity(0.05),
                    ),
                    columns: const [
                      DataColumn(label: Text('Nombre')),
                      DataColumn(label: Text('Rol')),
                      DataColumn(label: Text('Mod.')),
                      DataColumn(label: Text('Entrada')),
                      DataColumn(label: Text('Tiempo'), numeric: true),
                      DataColumn(label: Text('Tarifa'), numeric: true),
                      DataColumn(label: Text('Ganado'), numeric: true),
                      DataColumn(label: Text('Proy.'), numeric: true),
                      DataColumn(label: Text('PPR'), numeric: true),
                      DataColumn(label: Text('Total proy.'), numeric: true),
                    ],
                    rows: List.generate(_currentlyWorking.length, (i) {
                      final w = _currentlyWorking[i];
                      final horas = w.horasTranscurridas ?? 0;
                      // Por día: la jornada completa se devenga al fichar, así
                      // que ganado y proyectado coinciden con la tarifa diaria.
                      final ganado =
                          w.esPorDia ? w.salarioHora : horas * w.salarioHora;
                      final proyBase = w.esPorDia
                          ? w.salarioHora
                          : horas.clamp(0, 8).toDouble() * w.salarioHora;
                      final totalProy = proyBase +
                          (w.pagoPorResultado > 0 ? w.pagoPorResultado : 0);
                      return DataRow(
                        cells: [
                          DataCell(Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              CircleAvatar(
                                radius: 10,
                                backgroundColor: AppColors.primary.withOpacity(0.1),
                                child: Text(
                                  w.nombres.isNotEmpty
                                      ? w.nombres[0].toUpperCase()
                                      : '?',
                                  style: const TextStyle(
                                    fontSize: 10,
                                    color: AppColors.primary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                w.nombreCompleto,
                                style: const TextStyle(fontWeight: FontWeight.w500),
                              ),
                            ],
                          )),
                          DataCell(Text(
                            w.rolNombre ?? '-',
                            style: TextStyle(fontSize: 10, color: Colors.grey[600]),
                          )),
                          DataCell(HRModalidadBadge(
                            tipoSalario: w.tipoSalario,
                            fontSize: 8,
                          )),
                          DataCell(Text(
                            w.horaEntrada != null
                                ? timeFormat.format(w.horaEntrada!)
                                : '--:--',
                          )),
                          DataCell(Text(_formatDuration(horas))),
                          DataCell(Text(w.tarifaFormatted)),
                          DataCell(Text(
                            '\$${_currencyFormat.format(ganado)}',
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              color: AppColors.success,
                            ),
                          )),
                          DataCell(Text('\$${_currencyFormat.format(proyBase)}')),
                          DataCell(
                            w.pagoPorResultado > 0
                                ? Text(
                                    '\$${_currencyFormat.format(w.pagoPorResultado)}',
                                    style: const TextStyle(
                                      color: AppColors.warning,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  )
                                : Text(
                                    '-',
                                    style: TextStyle(color: Colors.grey[400]),
                                  ),
                          ),
                          DataCell(Text(
                            '\$${_currencyFormat.format(totalProy)}',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          )),
                        ],
                      );
                    }),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
