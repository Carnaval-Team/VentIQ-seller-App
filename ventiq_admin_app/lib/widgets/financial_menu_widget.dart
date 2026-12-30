import 'package:flutter/material.dart';
import '../config/app_colors.dart';
import '../utils/navigation_guard.dart';
import '../services/permissions_service.dart';
import '../screens/cost_assignments_screen.dart';
import '../screens/financial_configuration_screen.dart';
import '../screens/financial_reports_screen.dart';

class FinancialMenuWidget extends StatefulWidget {
  final Color iconColor;

  const FinancialMenuWidget({super.key, this.iconColor = Colors.white});

  @override
  State<FinancialMenuWidget> createState() => _FinancialMenuWidgetState();
}

class _FinancialMenuWidgetState extends State<FinancialMenuWidget> {
  bool _canViewGanancias = false;
  bool _canViewReports = false;

  @override
  void initState() {
    super.initState();
    PermissionsService().canViewGanancias().then((allowed) {
      if (!mounted) return;
      setState(() => _canViewGanancias = allowed);
    });
    Future.wait([
      NavigationGuard.canPerformAction('financial.view'),
      PermissionsService().isSuperAdmin(),
    ]).then((resultados) {
      if (!mounted) return;
      setState(() => _canViewReports = resultados[0] || resultados[1]);
    });
  }

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      icon: Icon(Icons.apps, color: widget.iconColor),
      tooltip: 'Módulo Financiero',
      onSelected: (value) => _navigateToModule(context, value),
      itemBuilder: (context) => [
        if (_canViewReports) ...[
          const PopupMenuItem(
            value: 'dashboard',
            child: Row(
              children: [
                Icon(Icons.dashboard, color: AppColors.primary),
                SizedBox(width: 12),
                Text('Dashboard Financiero'),
              ],
            ),
          ),
          const PopupMenuItem(
            value: 'reports',
            child: Row(
              children: [
                Icon(Icons.analytics, color: AppColors.primary),
                SizedBox(width: 12),
                Text('Reportes Avanzados'),
              ],
            ),
          ),
          const PopupMenuDivider(),
        ],
        if (_canViewGanancias)
          const PopupMenuItem(
            value: 'setup',
            child: Row(
              children: [
                Icon(Icons.settings, color: AppColors.primary),
                SizedBox(width: 12),
                Text('Configuración'),
              ],
            ),
          ),
        const PopupMenuItem(
          value: 'expenses',
          child: Row(
            children: [
              Icon(Icons.receipt_long, color: AppColors.primary),
              SizedBox(width: 12),
              Text('Gestión de Gastos'),
            ],
          ),
        ),
        if (_canViewReports)
          const PopupMenuItem(
            value: 'budgets',
            child: Row(
              children: [
                Icon(Icons.account_balance, color: AppColors.primary),
                SizedBox(width: 12),
                Text('Presupuestos'),
              ],
            ),
          ),
        if (_canViewReports)
          const PopupMenuItem(
            value: 'projections',
            child: Row(
              children: [
                Icon(Icons.trending_up, color: AppColors.primary),
                SizedBox(width: 12),
                Text('Proyecciones'),
              ],
            ),
          ),
        const PopupMenuItem(
          value: 'cost_assignments',
          child: Row(
            children: [
              Icon(Icons.attach_money, color: AppColors.primary),
              SizedBox(width: 12),
              Text('Asignación de Costos'),
            ],
          ),
        ),
        const PopupMenuItem(
          value: 'configuration',
          child: Row(
            children: [
              Icon(Icons.settings, color: AppColors.primary),
              SizedBox(width: 12),
              Text('Configuración del sistema'),
            ],
          ),
        ),
      ],
    );
  }

  void _navigateToModule(BuildContext context, String module) async {
    switch (module) {
      case 'dashboard':
        NavigationGuard.navigateWithPermission(context, '/financial-dashboard');
        break;
      case 'setup':
        NavigationGuard.navigateWithPermission(context, '/financial-setup');
        break;
      case 'reports':
        await _abrirReportes(context, 0);
        break;
      case 'expenses':
        NavigationGuard.navigateWithPermission(context, '/financial-expenses');
        break;
      case 'budgets':
        // Navegar a la pestaña de presupuestos en reportes
        await _abrirReportes(context, 2);
        break;
      case 'projections':
        // Navegar a la pestaña de proyecciones en reportes
        await _abrirReportes(context, 1);
        break;
      case 'cost_assignments':
        final canNavigate = await NavigationGuard.canNavigate(
          '/cost-assignments',
          context,
        );
        if (canNavigate) {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) => const CostAssignmentsScreen(),
            ),
          );
        }
        break;
      case 'configuration':
        final canNavigate = await NavigationGuard.canNavigate(
          '/financial-configuration',
          context,
        );
        if (canNavigate) {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) => const FinancialConfigurationScreen(),
            ),
          );
        }
        break;
    }
  }

  Future<void> _abrirReportes(BuildContext context, int tab) async {
    final puede = await NavigationGuard.canNavigate(
      '/financial-reports',
      context,
    );
    if (!puede || !context.mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => FinancialReportsScreen(initialTab: tab),
      ),
    );
  }
}
