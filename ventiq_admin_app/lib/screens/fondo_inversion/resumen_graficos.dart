import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../config/app_colors.dart';
import '../../widgets/motion/motion.dart';
import 'resumen_calculos.dart';
import 'resumen_widgets.dart';

/// Paleta de la dona: parte de los colores del admin y no inventa una nueva.
const List<Color> _paletaDona = [
  AppColors.primary,
  AppColors.info,
  AppColors.success,
  AppColors.warning,
  Color(0xFF7C3AED),
  Color(0xFF0EA5E9),
  Color(0xFF64748B),
];

/// Cifra corta para los ejes: `1.2K`, `800`.
String cifraEje(double valor) {
  final abs = valor.abs();
  if (abs >= 1000000) return '${(valor / 1000000).toStringAsFixed(1)}M';
  if (abs >= 1000) return '${(valor / 1000).toStringAsFixed(1)}K';
  return valor.toStringAsFixed(0);
}

/// Facturado contra pagado por estado de compra (barras agrupadas).
class ResumenGraficoEstados extends StatelessWidget {
  const ResumenGraficoEstados({
    super.key,
    required this.estados,
    required this.moneda,
    this.alto = 210,
  });

  /// Filas ya filtradas a [moneda] por quien construye el widget.
  final List<EstadoCompras> estados;
  final String moneda;
  final double alto;

  @override
  Widget build(BuildContext context) {
    if (estados.isEmpty) {
      return const ResumenEstado(texto: 'Sin compras en el período', alto: 110);
    }

    var maximo = 0.0;
    for (final e in estados) {
      maximo = math.max(maximo, math.max(e.facturado, e.pagado));
    }
    if (maximo <= 0) {
      return const ResumenEstado(texto: 'Sin importes en el período', alto: 110);
    }
    final intervalo = maximo / 2;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 14,
          runSpacing: 6,
          children: const [
            _PuntoLeyenda(color: AppColors.primary, texto: 'Facturado'),
            _PuntoLeyenda(color: AppColors.success, texto: 'Pagado'),
          ],
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: alto,
          // `animate: false`: el resumen no tiene selector de período. El
          // gráfico se dibuja una vez al montarse y una recarga no lo redibuja,
          // igual que las tarjetas no vuelven a entrar.
          child: ChartReveal(
            animate: false,
            builder: (context, t) => BarChart(
              BarChartData(
                alignment: BarChartAlignment.spaceAround,
                minY: 0,
                maxY: maximo * 1.16,
                barTouchData: BarTouchData(enabled: false),
                gridData: FlGridData(
                  show: true,
                  drawVerticalLine: false,
                  horizontalInterval: intervalo,
                  getDrawingHorizontalLine: (_) =>
                      const FlLine(color: AppColors.border, strokeWidth: 1),
                ),
                borderData: FlBorderData(show: false),
                titlesData: FlTitlesData(
                  topTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  rightTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  leftTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 46,
                      interval: intervalo,
                      getTitlesWidget: (value, meta) => Text(
                        cifraEje(value),
                        style: const TextStyle(
                          fontSize: 10,
                          color: AppColors.textLight,
                        ),
                      ),
                    ),
                  ),
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 28,
                      getTitlesWidget: (value, meta) {
                        final i = value.round();
                        if (i < 0 || i >= estados.length) {
                          return const SizedBox.shrink();
                        }
                        return Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            estados[i].etiqueta,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 10.5,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
                // El eje queda fijo con los valores reales y las barras crecen
                // hasta él: así el gráfico no reescala mientras se dibuja.
                barGroups: [
                  for (var i = 0; i < estados.length; i++)
                    BarChartGroupData(
                      x: i,
                      barsSpace: 4,
                      barRods: [
                        BarChartRodData(
                          toY: estados[i].facturado * t,
                          color: AppColors.primary,
                          width: 12,
                        ),
                        BarChartRodData(
                          toY: estados[i].pagado * t,
                          color: AppColors.success,
                          width: 12,
                        ),
                      ],
                    ),
                ],
              ),
              // Cero y no los 150 ms por defecto de `fl_chart`: el retarget
              // implícito arrancaría en el valor final y se comería el dibujo
              // de `ChartReveal` (doble animación sobre la misma geometría).
              swapAnimationDuration: Duration.zero,
            ),
          ),
        ),
      ],
    );
  }
}

/// Saldo por cuenta y medio de pago (dona con total al centro).
class ResumenGraficoSaldo extends StatelessWidget {
  const ResumenGraficoSaldo({
    super.key,
    required this.porciones,
    required this.moneda,
    this.compact = false,
  });

  final List<PorcionFondo> porciones;
  final String moneda;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    if (porciones.isEmpty) {
      return const ResumenEstado(texto: 'Sin saldo por cuenta', alto: 120);
    }

    final total = porciones.fold<double>(0, (a, p) => a + p.valor);
    // El diámetro total de la dona es 2 * (centro + anillo).
    const centro = 44.0;
    const anillo = 26.0;

    final dona = SizedBox(
      width: (centro + anillo) * 2,
      height: (centro + anillo) * 2,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // La dona no tiene «dibujo» por valor: el barrido de cada sección es
          // `360 · valor / Σvalor`, así que multiplicar los valores por `t` deja
          // las porciones idénticas (y en `t = 0` sería 0/0). Lo que crece con
          // `t` es el radio del anillo: aparece desde el centro del hueco.
          ChartReveal(
            animate: false,
            builder: (context, t) => PieChart(
              PieChartData(
                startDegreeOffset: -90,
                centerSpaceRadius: centro,
                sectionsSpace: 2,
                pieTouchData: PieTouchData(enabled: false),
                sections: [
                  for (var i = 0; i < porciones.length; i++)
                    PieChartSectionData(
                      value: porciones[i].valor.abs(),
                      color: _paletaDona[i % _paletaDona.length],
                      radius: anillo * t,
                      showTitle: false,
                    ),
                ],
              ),
              swapAnimationDuration: Duration.zero,
            ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                cifraEje(total),
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              Text(
                moneda,
                style: const TextStyle(
                  fontSize: 10,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ],
      ),
    );

    final leyenda = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < porciones.length; i++) ...[
          if (i > 0) const SizedBox(height: 8),
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: _paletaDona[i % _paletaDona.length],
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  porciones[i].etiqueta,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                cifraMoneda(porciones[i].valor),
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
            ],
          ),
        ],
      ],
    );

    if (compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [dona, const SizedBox(height: 14), leyenda],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        dona,
        const SizedBox(width: 18),
        Expanded(child: leyenda),
      ],
    );
  }
}

/// Flujo neto del fondo por día (área con línea de cero).
class ResumenGraficoFlujo extends StatelessWidget {
  const ResumenGraficoFlujo({
    super.key,
    required this.puntos,
    required this.moneda,
    this.alto = 190,
  });

  final List<PuntoFlujo> puntos;
  final String moneda;
  final double alto;

  @override
  Widget build(BuildContext context) {
    if (puntos.length < 2) {
      return const ResumenEstado(
        texto: 'Sin movimientos suficientes para ver la tendencia',
        alto: 110,
      );
    }

    var minY = 0.0;
    var maxY = 0.0;
    for (final p in puntos) {
      minY = math.min(minY, p.neto);
      maxY = math.max(maxY, p.neto);
    }
    if (minY == 0 && maxY == 0) {
      return const ResumenEstado(texto: 'Los movimientos se compensan', alto: 110);
    }
    final rango = (maxY - minY).abs() * 1.15;
    final intervalo = rango / 3;
    final paso = (puntos.length / 4).ceil().clamp(1, puntos.length);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _PuntoLeyenda(
          color: AppColors.primary,
          texto: 'Neto por día · $moneda',
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: alto,
          child: ChartReveal(
            animate: false,
            builder: (context, t) => LineChart(
              LineChartData(
                minY: minY - intervalo * 0.2,
                maxY: maxY + intervalo * 0.2,
                lineTouchData: const LineTouchData(enabled: false),
                gridData: FlGridData(
                  show: true,
                  drawVerticalLine: false,
                  horizontalInterval: intervalo == 0 ? null : intervalo,
                  getDrawingHorizontalLine: (_) =>
                      const FlLine(color: AppColors.border, strokeWidth: 1),
                ),
                borderData: FlBorderData(show: false),
                titlesData: FlTitlesData(
                  topTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  rightTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  leftTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 46,
                      interval: intervalo == 0 ? null : intervalo,
                      getTitlesWidget: (value, meta) => Text(
                        cifraEje(value),
                        style: const TextStyle(
                          fontSize: 10,
                          color: AppColors.textLight,
                        ),
                      ),
                    ),
                  ),
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 26,
                      getTitlesWidget: (value, meta) {
                        final i = value.round();
                        if (i < 0 || i >= puntos.length) {
                          return const SizedBox.shrink();
                        }
                        if (i % paso != 0 && i != puntos.length - 1) {
                          return const SizedBox.shrink();
                        }
                        return Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            DateFormat('d/M').format(puntos[i].dia),
                            style: const TextStyle(
                              fontSize: 10,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
                lineBarsData: [
                  LineChartBarData(
                    spots: [
                      for (var i = 0; i < puntos.length; i++)
                        FlSpot(i.toDouble(), puntos[i].neto * t),
                    ],
                    isCurved: true,
                    curveSmoothness: 0.2,
                    color: AppColors.primary,
                    barWidth: 2,
                    dotData: const FlDotData(show: false),
                    belowBarData: BarAreaData(
                      show: true,
                      color: AppColors.primary.withValues(alpha: 0.10),
                    ),
                  ),
                ],
              ),
              // Cero: el trazo lo dibuja `ChartReveal`, no el retarget interno
              // de `fl_chart`. Con su duración por defecto habría dos
              // animaciones peleando por la misma geometría.
              duration: Duration.zero,
            ),
          ),
        ),
      ],
    );
  }
}

class _PuntoLeyenda extends StatelessWidget {
  const _PuntoLeyenda({required this.color, required this.texto});

  final Color color;
  final String texto;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 6),
        Text(
          texto,
          style: const TextStyle(fontSize: 11, color: AppColors.textSecondary),
        ),
      ],
    );
  }
}
