import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../config/app_colors.dart';
import '../models/fondo_inversion.dart';

/// Resumen por inversor: retorno de inversión y ganancia, por moneda.
class FdiLiqInversorCard {
  FdiLiqInversorCard({
    required this.keyInversor,
    required this.nombre,
    this.porcentaje,
  });

  final Object keyInversor;
  final String nombre;
  double? porcentaje;
  final Map<String, double> inversion = {};
  final Map<String, double> ganancia = {};

  void sumarInversion(String moneda, double monto) {
    inversion.update(moneda, (v) => v + monto, ifAbsent: () => monto);
  }

  void sumarGanancia(String moneda, double monto) {
    ganancia.update(moneda, (v) => v + monto, ifAbsent: () => monto);
  }
}

/// Agrupa filas de capital y ganancia en una card por inversor.
List<FdiLiqInversorCard> agruparLiquidacionInversores({
  required List<Map<String, dynamic>> capital,
  required List<Map<String, dynamic>> ganancia,
}) {
  final map = <Object, FdiLiqInversorCard>{};

  FdiLiqInversorCard cardDe(Map<String, dynamic> r) {
    final id = (r['id_inversor'] as num?)?.toInt();
    final nombre = r['nombre_snapshot']?.toString() ?? 'Inversor';
    final key = id ?? nombre;
    return map.putIfAbsent(
      key,
      () => FdiLiqInversorCard(keyInversor: key, nombre: nombre),
    );
  }

  for (final r in capital) {
    final card = cardDe(r);
    final moneda = r['moneda']?.toString() ?? '';
    final monto = (r['monto'] as num?)?.toDouble() ?? 0;
    if (moneda.isEmpty || monto == 0) continue;
    card.sumarInversion(moneda, monto);
  }

  for (final r in ganancia) {
    final card = cardDe(r);
    final pct = (r['porcentaje_snapshot'] as num?)?.toDouble();
    card.porcentaje ??= pct;
    final moneda = r['moneda']?.toString() ?? '';
    final monto = (r['monto'] as num?)?.toDouble() ?? 0;
    if (moneda.isEmpty || monto == 0) continue;
    card.sumarGanancia(moneda, monto);
  }

  final items = map.values.toList()
    ..sort((a, b) => a.nombre.toLowerCase().compareTo(b.nombre.toLowerCase()));
  return items;
}

class FdiLiquidacionDetalleDialog extends StatefulWidget {
  final FdiLiquidacion liquidacion;
  final Future<({
    List<Map<String, dynamic>> capital,
    List<Map<String, dynamic>> ganancia,
  })> Function() cargarDistribucion;

  const FdiLiquidacionDetalleDialog({
    super.key,
    required this.liquidacion,
    required this.cargarDistribucion,
  });

  @override
  State<FdiLiquidacionDetalleDialog> createState() =>
      _FdiLiquidacionDetalleDialogState();
}

class _FdiLiquidacionDetalleDialogState
    extends State<FdiLiquidacionDetalleDialog> {
  final _fmt = NumberFormat('#,##0.##');
  String _fmtEspacio(num v) => _fmt.format(v).replaceAll(',', ' ');
  late Future<({
    List<Map<String, dynamic>> capital,
    List<Map<String, dynamic>> ganancia,
  })> _carga;
  List<Map<String, dynamic>> _capitalCargado = const [];

  @override
  void initState() {
    super.initState();
    _carga = widget.cargarDistribucion().then((data) {
      if (mounted) {
        setState(() => _capitalCargado = data.capital);
      }
      return data;
    });
  }

  static const _cifras = [FontFeature.tabularFigures()];

  Widget _metaDato(String label, String value) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        label.toUpperCase(),
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.6,
          color: AppColors.textSecondary,
        ),
      ),
      const SizedBox(height: 2),
      Text(
        value,
        style: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: AppColors.textPrimary,
        ),
      ),
    ],
  );

  Widget _statMonto(String label, double value, String moneda, Color color) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label.toUpperCase(),
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.7,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 2),
          Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                _fmtEspacio(value),
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  color: color,
                  fontFeatures: _cifras,
                  height: 1.15,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                moneda,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: color.withValues(alpha: 0.75),
                ),
              ),
            ],
          ),
        ],
      );

  Widget _montosPorMoneda(Map<String, double> porMoneda, Color color) {
    if (porMoneda.isEmpty) {
      return const Text(
        '—',
        style: TextStyle(fontSize: 18, color: AppColors.textSecondary),
      );
    }
    final keys = porMoneda.keys.toList()..sort();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final m in keys)
          Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                _fmtEspacio(porMoneda[m]!),
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  color: color,
                  fontFeatures: _cifras,
                  height: 1.2,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                m,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: color.withValues(alpha: 0.75),
                ),
              ),
            ],
          ),
      ],
    );
  }

  Widget _cardInversor(FdiLiqInversorCard card) {
    final pct = card.porcentaje;
    final pctTxt = pct == null
        ? null
        : '${pct.toStringAsFixed(pct == pct.roundToDouble() ? 0 : 2)}%';
    final inicial = card.nombre.trim().isEmpty
        ? '?'
        : card.nombre.trim().characters.first.toUpperCase();
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                ExcludeSemantics(
                  child: CircleAvatar(
                    radius: 15,
                    backgroundColor: AppColors.primary.withValues(alpha: 0.10),
                    child: Text(
                      inicial,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: AppColors.primary,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    card.nombre,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
                if (pctTxt != null)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.primary.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      pctTxt,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppColors.primary,
                        fontFeatures: _cifras,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 28,
              runSpacing: 12,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'INVERSIÓN',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.7,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    _montosPorMoneda(card.inversion, AppColors.primary),
                  ],
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'GANANCIA',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.7,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    _montosPorMoneda(card.ganancia, AppColors.success),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _seccionInversores({
    required List<Map<String, dynamic>> capital,
    required List<Map<String, dynamic>> ganancia,
  }) {
    final cards = agruparLiquidacionInversores(
      capital: capital,
      ganancia: ganancia,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Por inversor',
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 2),
        const Text(
          'Retorno de inversión y ganancia por moneda.',
          style: TextStyle(
            fontSize: 12.5,
            height: 1.35,
            color: AppColors.textSecondary,
          ),
        ),
        const SizedBox(height: 10),
        if (cards.isEmpty)
          const Text(
            'Esta liquidación no tiene capital ni ganancia registrados por inversor.',
            style: TextStyle(
              fontSize: 13,
              color: AppColors.textSecondary,
              height: 1.35,
            ),
          )
        else
          for (var i = 0; i < cards.length; i++) ...[
            if (i > 0) const SizedBox(height: 10),
            _cardInversor(cards[i]),
          ],
      ],
    );
  }

  Map<String, List<double>> _totalesPorMoneda(FdiLiquidacion l) {
    final porMoneda = <String, List<double>>{};
    for (final d in l.detalle) {
      final moneda = d['moneda']?.toString() ?? '';
      final v = porMoneda.putIfAbsent(moneda, () => [0, 0, 0]);
      v[0] += (d['monto_vendido'] as num?)?.toDouble() ?? 0;
      v[1] += (d['monto_inversion'] as num?)?.toDouble() ?? 0;
      v[2] += (d['monto_ganancia_retirada'] as num?)?.toDouble() ?? 0;
    }
    if (_capitalCargado.isNotEmpty) {
      final capitalPorMoneda = <String, double>{};
      for (final c in _capitalCargado) {
        final moneda = c['moneda']?.toString() ?? '';
        final monto = (c['monto'] as num?)?.toDouble() ?? 0;
        if (moneda.isEmpty || monto == 0) continue;
        capitalPorMoneda.update(moneda, (v) => v + monto, ifAbsent: () => monto);
      }
      for (final e in porMoneda.entries) {
        if (e.value[1] == 0 && capitalPorMoneda.containsKey(e.key)) {
          e.value[1] = capitalPorMoneda[e.key]!;
        }
      }
    }
    return porMoneda;
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.liquidacion;
    final fecha = DateFormat('dd/MM/yyyy');
    final porMoneda = _totalesPorMoneda(l);
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: Text(
        'Liquidación #${l.id}',
        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
      ),
      content: SizedBox(
        width: 600,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Wrap(
                spacing: 24,
                runSpacing: 10,
                children: [
                  _metaDato(
                    'Período',
                    '${fecha.format(l.fechaDesde)} – ${fecha.format(l.fechaHasta)}',
                  ),
                  _metaDato(
                    'Creada',
                    l.createdAt == null
                        ? 'No registrada'
                        : DateFormat(
                            'dd/MM/yyyy HH:mm',
                          ).format(l.createdAt!.toLocal()),
                  ),
                  _metaDato('Órdenes', '${l.cantidadOrdenes}'),
                ],
              ),
              if (porMoneda.isNotEmpty) ...[
                const Divider(height: 24),
                for (final e in porMoneda.entries) ...[
                  Wrap(
                    spacing: 28,
                    runSpacing: 10,
                    children: [
                      _statMonto('Vendido', e.value[0], e.key, AppColors.textPrimary),
                      _statMonto('Inversión', e.value[1], e.key, AppColors.primary),
                      _statMonto('Ganancia', e.value[2], e.key, AppColors.success),
                    ],
                  ),
                  const SizedBox(height: 12),
                ],
              ] else ...[
                const Divider(height: 24),
                Wrap(
                  spacing: 28,
                  runSpacing: 10,
                  children: [
                    _statMonto('Venta', l.ventaTotal, 'CUP', AppColors.textPrimary),
                    _statMonto('Costo', l.costoTotal, 'CUP', AppColors.primary),
                  ],
                ),
              ],
              const Divider(height: 24),
              FutureBuilder<({
                List<Map<String, dynamic>> capital,
                List<Map<String, dynamic>> ganancia,
              })>(
                future: _carga,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Padding(
                      padding: EdgeInsets.all(16),
                      child: Center(
                        child: CircularProgressIndicator(
                          semanticsLabel: 'Cargando distribución',
                        ),
                      ),
                    );
                  }
                  if (snapshot.hasError) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'No se pudo cargar el desglose por inversor.',
                          style: TextStyle(color: AppColors.error),
                        ),
                        TextButton(
                          onPressed: () => setState(() {
                            _carga = widget.cargarDistribucion();
                          }),
                          child: const Text('Reintentar'),
                        ),
                      ],
                    );
                  }
                  final data = snapshot.data!;
                  return _seccionInversores(
                    capital: data.capital,
                    ganancia: data.ganancia,
                  );
                },
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cerrar'),
        ),
      ],
    );
  }
}
