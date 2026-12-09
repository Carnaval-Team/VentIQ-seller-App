import 'package:flutter/material.dart';

import '../../models/crm/crm_metrics.dart';
import '../admin_ui/admin_ui.dart';

/// KPIs del CRM.
///
/// Solo se pintan cifras con fuente real: clientes, proveedores e
/// interacciones. Se retiraron "Puntos" (clientes × 50), "Productos" (0),
/// "T. Entrega" (5.0 fijo) y "Diversificación"/"Score" (derivados de esos
/// valores inventados).
class CRMKPICards extends StatelessWidget {
  final CRMMetrics metrics;
  final bool isLoading;

  const CRMKPICards({
    super.key,
    required this.metrics,
    this.isLoading = false,
  });

  @override
  Widget build(BuildContext context) {
    if (isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    final activos = metrics.activeContactsPercentage;

    final tarjetas = [
      KpiCard(
        label: 'Contactos',
        value: '${metrics.totalContactsCalculated}',
        note: '${activos.toStringAsFixed(0)}% activos',
        accent: const Color(0xFF194B8C),
        icon: Icons.contacts_outlined,
      ),
      KpiCard(
        label: 'Clientes',
        value: '${metrics.totalCustomers}',
        note:
            '${metrics.activeCustomers} activos · ${metrics.vipCustomers} VIP',
        accent: const Color(0xFF10B981),
        icon: Icons.people_outline,
      ),
      KpiCard(
        label: 'Proveedores',
        value: '${metrics.totalSuppliers}',
        note: '${metrics.activeSuppliers} activos',
        accent: const Color(0xFFFF6B35),
        icon: Icons.local_shipping_outlined,
      ),
      KpiCard(
        label: 'Interacciones',
        value: '${metrics.recentInteractions}',
        note: 'Últimas registradas',
        accent: const Color(0xFF4A90E2),
        icon: Icons.forum_outlined,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final columnas = constraints.maxWidth >= 900 ? 4 : 2;
        final ancho = (constraints.maxWidth - (columnas - 1) * 12) / columnas;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final t in tarjetas) SizedBox(width: ancho, child: t),
          ],
        );
      },
    );
  }
}

/// Detalle usado por otras pantallas del CRM.
class KPIDetail {
  final String label;
  final String value;
  final Color color;

  KPIDetail(this.label, this.value, this.color);
}
