import 'package:flutter/material.dart';

import '../config/app_colors.dart';
import '../services/fondo_inversion_service.dart';

/// Lo que queda de un producto, atribuido a cada inversor.
class FdiParticipacionProductoDialog extends StatefulWidget {
  const FdiParticipacionProductoDialog({
    super.key,
    required this.idTienda,
    required this.idProducto,
    required this.nombreProducto,
  });

  final int idTienda;
  final int idProducto;
  final String nombreProducto;

  @override
  State<FdiParticipacionProductoDialog> createState() =>
      _FdiParticipacionProductoDialogState();
}

class _FdiParticipacionProductoDialogState
    extends State<FdiParticipacionProductoDialog> {
  final _service = FondoInversionService();
  bool _cargando = true;
  String? _error;
  Map<String, dynamic> _datos = const {};

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  Future<void> _cargar() async {
    try {
      final datos = await _service.participacionProducto(
        idTienda: widget.idTienda,
        idProducto: widget.idProducto,
      );
      if (!mounted) return;
      setState(() {
        _datos = datos;
        _cargando = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _cargando = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final inversores = (_datos['por_inversor'] as List?) ?? const [];
    final filas = (_datos['filas'] as List?) ?? const [];
    final restante = (_datos['stock_restante'] as num?)?.toDouble() ?? 0;
    final sinDueno = (_datos['stock_sin_inversor'] as num?)?.toDouble() ?? 0;
    final combustible = _datos['es_combustible'] == true;
    return AlertDialog(
      title: Text('Participación · ${widget.nombreProducto}'),
      content: SizedBox(
        width: 520,
        child: _cargando
            ? const SizedBox(
                height: 80,
                child: Center(child: CircularProgressIndicator()),
              )
            : _error != null
            ? Text(_error!, style: const TextStyle(color: AppColors.error))
            : SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Quedan ${restante.toStringAsFixed(restante == restante.roundToDouble() ? 0 : 2)} '
                      '${combustible ? 'en los tanques' : 'en las líneas de compra'}.',
                      style: const TextStyle(color: AppColors.textPrimary),
                    ),
                    if (sinDueno > 0) ...[
                      const SizedBox(height: 6),
                      Text(
                        '${sinDueno.toStringAsFixed(2)} no tiene inversor: es existencia anterior a las compras.',
                        style: const TextStyle(color: AppColors.textSecondary),
                      ),
                    ],
                    const SizedBox(height: 12),
                    if (inversores.isEmpty)
                      const Text('Ningún inversor tiene unidades de este producto.')
                    else
                      for (final raw in inversores)
                        _inversor(Map<String, dynamic>.from(raw as Map)),
                    if (filas.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      Text(
                        combustible ? 'Por tanque' : 'Por línea',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      for (final raw in filas)
                        _fila(Map<String, dynamic>.from(raw as Map), combustible),
                    ],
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

  Widget _inversor(Map<String, dynamic> fila) {
    final eqs = (fila['equivalentes'] as List?) ?? const [];
    final montos = [
      for (final e in eqs)
        '${(e as Map)['monto']} ${e['moneda']}',
    ].join(' · ');
    final unidades = (fila['unidades'] as num?)?.toDouble() ?? 0;
    final pct = (fila['pct_stock'] as num?)?.toDouble() ?? 0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${fila['nombre'] ?? ''} · ${unidades.toStringAsFixed(2)} · ${pct.toStringAsFixed(2)} %',
            style: const TextStyle(
              fontWeight: FontWeight.w600,
              color: AppColors.textPrimary,
            ),
          ),
          if (montos.isNotEmpty)
            Text(montos, style: const TextStyle(color: AppColors.textSecondary)),
        ],
      ),
    );
  }

  Widget _fila(Map<String, dynamic> fila, bool combustible) {
    final titulo = combustible
        ? (fila['isotanque']?.toString() ?? 'Sin tanque')
        : 'Línea ${fila['id_compra_linea']}';
    final restante = (fila['cantidad_restante'] as num?)?.toDouble() ?? 0;
    final duenos = (fila['inversores'] as List?) ?? const [];
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$titulo · quedan ${restante.toStringAsFixed(2)}'),
          for (final raw in duenos)
            Text(
              '  ${(raw as Map)['nombre'] ?? ''} · ${raw['unidades']} · ${raw['pct_linea']} %',
              style: const TextStyle(color: AppColors.textSecondary),
            ),
        ],
      ),
    );
  }
}
