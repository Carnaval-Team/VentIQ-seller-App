import 'package:flutter/material.dart';

import '../services/permissions_service.dart';

/// Muestra [child] solo a quien tiene permiso. Sin [action] exige el rol
/// Dueño (ganancias); con [action] usa la matriz de acciones del Admin.
class ProfitGate extends StatefulWidget {
  const ProfitGate({super.key, required this.child, this.title, this.action});

  final Widget child;
  final String? title;
  final String? action;

  @override
  State<ProfitGate> createState() => _ProfitGateState();
}

class _ProfitGateState extends State<ProfitGate> {
  bool? _allowed;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final permissions = PermissionsService();
    final allowed = widget.action == null
        ? await permissions.canViewGanancias()
        : await permissions.canPerformAction(widget.action!) ||
              await permissions.isSuperAdmin();
    if (!mounted) return;
    setState(() => _allowed = allowed);
  }

  @override
  Widget build(BuildContext context) {
    if (_allowed == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_allowed == true) return widget.child;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lock_outline, size: 40, color: Colors.grey.shade500),
            const SizedBox(height: 12),
            Text(
              widget.title ?? 'Información de ganancias restringida',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(
              widget.action == null
                  ? 'Solo el Dueño de la tienda puede ver ganancias, márgenes y rentabilidad.'
                  : 'Tu rol no tiene permiso para ver esta sección financiera.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey.shade700),
            ),
          ],
        ),
      ),
    );
  }
}
