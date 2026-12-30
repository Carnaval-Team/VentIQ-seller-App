import 'dart:convert';

import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../services/gastos_service.dart';

/// Historial de un gasto: quién lo creó, editó o anuló, cuándo y por qué.
class GastosHistorialDialog extends StatefulWidget {
  final int idGasto;
  final String descripcion;

  const GastosHistorialDialog({
    super.key,
    required this.idGasto,
    required this.descripcion,
  });

  @override
  State<GastosHistorialDialog> createState() => _GastosHistorialDialogState();
}

class _GastosHistorialDialogState extends State<GastosHistorialDialog> {
  final _service = GastosService();
  late Future<List<Map<String, dynamic>>> _futuro;

  @override
  void initState() {
    super.initState();
    _futuro = _service.historial(widget.idGasto);
  }

  void _reintentar() {
    setState(() => _futuro = _service.historial(widget.idGasto));
  }

  String _accion(String? a) {
    switch (a) {
      case 'CREACION':
        return 'Creado';
      case 'EDICION':
        return 'Editado';
      case 'ANULACION':
        return 'Anulado';
      case 'APROBACION':
        return 'Aprobado';
      default:
        return (a ?? '—').toString();
    }
  }

  String _fechaHora(String? raw) {
    final d = DateTime.tryParse((raw ?? '').toString());
    if (d == null) return (raw ?? '').toString();
    String dos(int n) => n.toString().padLeft(2, '0');
    return '${dos(d.day)}/${dos(d.month)}/${d.year} ${dos(d.hour)}:${dos(d.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.border),
      ),
      titleTextStyle: const TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w700,
        color: AppColors.textPrimary,
      ),
      title: const Text('Historial del gasto'),
      content: SizedBox(
        width: 560,
        height: 400,
        child: FutureBuilder<List<Map<String, dynamic>>>(
          future: _futuro,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              final msg = errorGastos(snapshot.error!).mensaje;
              return Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.error_outline,
                      color: AppColors.error,
                      size: 36,
                    ),
                    const SizedBox(height: 8),
                    Text(msg, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    OutlinedButton(
                      onPressed: _reintentar,
                      child: const Text('Reintentar'),
                    ),
                  ],
                ),
              );
            }
            final filas = snapshot.data ?? const [];
            if (filas.isEmpty) {
              return const Center(child: Text('Sin movimientos registrados'));
            }
            return ListView.separated(
              itemCount: filas.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final h = filas[i];
                final detalle = h['detalle'];
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            h['accion'] == 'ANULACION'
                                ? Icons.block
                                : (h['accion'] == 'EDICION'
                                    ? Icons.edit
                                    : Icons.add_circle_outline),
                            size: 18,
                            color: AppColors.primary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _accion(h['accion']?.toString()),
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Text(
                            _fechaHora(h['fecha']?.toString()),
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey[600],
                            ),
                          ),
                        ],
                      ),
                      if ((h['usuario'] ?? '').toString().isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          'Por: ${h['usuario']}',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey[700],
                          ),
                        ),
                      ],
                      if ((h['descripcion'] ?? '').toString().isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text((h['descripcion'] ?? '').toString()),
                      ],
                      if (detalle is Map && detalle.isNotEmpty)
                        Theme(
                          data: Theme.of(context).copyWith(
                            dividerColor: Colors.transparent,
                          ),
                          child: ExpansionTile(
                            tilePadding: EdgeInsets.zero,
                            childrenPadding: const EdgeInsets.only(
                              bottom: 8,
                            ),
                            title: const Text(
                              'Ver cambios',
                              style: TextStyle(fontSize: 12),
                            ),
                            children: [
                              Align(
                                alignment: Alignment.centerLeft,
                                child: SelectableText(
                                  const JsonEncoder.withIndent(
                                    '  ',
                                  ).convert(detalle),
                                  style: const TextStyle(fontSize: 11),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                );
              },
            );
          },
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
