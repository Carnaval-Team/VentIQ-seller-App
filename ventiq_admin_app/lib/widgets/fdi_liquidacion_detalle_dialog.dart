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

  @override
  void initState() {
    super.initState();
    _carga = widget.cargarDistribucion();
  }

  String _monto(num value, String moneda) => '${_fmtEspacio(value)} $moneda';

  Widget _dato(String label, String value) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        label,
        style: const TextStyle(
          fontSize: 12,
          color: AppColors.textSecondary,
        ),
      ),
      const SizedBox(height: 4),
      Text(
        value,
        style: const TextStyle(
          fontWeight: FontWeight.w600,
          color: AppColors.textPrimary,
        ),
      ),
    ],
  );

  Widget _montosPorMoneda(Map<String, double> porMoneda) {
    if (porMoneda.isEmpty) {
      return const Text(
        '—',
        style: TextStyle(color: AppColors.textSecondary),
      );
    }
    final keys = porMoneda.keys.toList()..sort();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final m in keys)
          Text(
            _monto(porMoneda[m]!, m),
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
              height: 1.35,
            ),
          ),
      ],
    );
  }

  Widget _cardInversor(FdiLiqInversorCard card) {
    final pct = card.porcentaje;
    final pctTxt = pct == null
        ? null
        : '${pct.toStringAsFixed(pct == pct.roundToDouble() ? 0 : 2)}%';
    return DecoratedBox(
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
            Text(
              pctTxt == null ? card.nombre : '${card.nombre} · $pctTxt',
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 15,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              'Inversión',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 4),
            _montosPorMoneda(card.inversion),
            const SizedBox(height: 10),
            const Text(
              'Ganancia',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 4),
            _montosPorMoneda(card.ganancia),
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
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 4),
        const Text(
          'Cuánto retornó de inversión y cuánto de ganancia, por moneda.',
          style: TextStyle(
            fontSize: 13,
            height: 1.35,
            color: AppColors.textSecondary,
          ),
        ),
        const SizedBox(height: 12),
        if (cards.isEmpty)
          const Text(
            'Esta liquidación no tiene capital ni ganancia registrados por inversor.',
            style: TextStyle(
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
    return porMoneda;
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.liquidacion;
    final fecha = DateFormat('dd/MM/yyyy');
    final porMoneda = _totalesPorMoneda(l);
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: Text('Liquidación #${l.id}'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              _dato(
                'Período',
                '${fecha.format(l.fechaDesde)} – ${fecha.format(l.fechaHasta)}',
              ),
              const SizedBox(height: 12),
              _dato(
                'Creada',
                l.createdAt == null
                    ? 'No registrada'
                    : DateFormat(
                        'dd/MM/yyyy HH:mm',
                      ).format(l.createdAt!.toLocal()),
              ),
              const SizedBox(height: 12),
              _dato('Órdenes', '${l.cantidadOrdenes}'),
              if (porMoneda.isNotEmpty) ...[
                const Divider(height: 28),
                for (final e in porMoneda.entries) ...[
                  Text(
                    e.key,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: _dato('Vendido', _monto(e.value[0], e.key)),
                      ),
                      Expanded(
                        child: _dato('Inversión', _monto(e.value[1], e.key)),
                      ),
                      Expanded(
                        child: _dato('Ganancia', _monto(e.value[2], e.key)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                ],
              ] else ...[
                const Divider(height: 28),
                Row(
                  children: [
                    Expanded(
                      child: _dato('Venta', _monto(l.ventaTotal, 'CUP')),
                    ),
                    Expanded(
                      child: _dato('Costo', _monto(l.costoTotal, 'CUP')),
                    ),
                  ],
                ),
              ],
              const Divider(height: 28),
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
