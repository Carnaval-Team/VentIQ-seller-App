import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/config/app_colors.dart';
import 'package:ventiq_admin_app/screens/finanzas/finance_ui.dart';

/// Regresiones de layout de los componentes visuales de Finanzas: deben caber
/// en un móvil estrecho (320 px) sin desbordes, con y sin acción/badge.
void main() {
  Future<void> fijarPantalla(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('KPI con acción y etiqueta larga cabe en 320 px', (tester) async {
    await fijarPantalla(tester, const Size(320, 800));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: FinanceKpiCard(
              label: 'Salidas pendientes',
              value: '12',
              icon: Icons.pending_actions,
              accent: AppColors.warning,
              caption: 'Requieren clasificación',
              actionLabel: 'Procesar',
              onAction: () {},
              onTap: () {},
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('KPI de estado con texto largo cabe en media columna móvil', (
    tester,
  ) async {
    await fijarPantalla(tester, const Size(320, 800));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: FinanceKpiCard(
                    label: 'Estado del sistema',
                    value: 'Configurado',
                    valueSize: 22,
                    icon: Icons.verified_outlined,
                    accent: AppColors.success,
                    valueColor: AppColors.success,
                    caption: 'Parámetros contables activos',
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FinanceKpiCard(
                    label: 'Actividad reciente',
                    value: '5',
                    icon: Icons.history,
                    accent: AppColors.primary,
                    valueColor: AppColors.primary,
                    caption: 'Movimientos registrados',
                    actionLabel: 'Ver todo',
                    onAction: () {},
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Tarjeta de módulo compacta con badge cabe en 138 px', (
    tester,
  ) async {
    await fijarPantalla(tester, const Size(320, 800));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 138,
              height: 132,
              child: FinanceModuleCard(
                title: 'Gastos',
                subtitle: 'Gestión de gastos operativos',
                icon: Icons.receipt_long_outlined,
                accent: AppColors.warning,
                badge: '3',
                compact: true,
                onTap: () {},
              ),
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Tarjeta de módulo de escritorio con badge cabe en 270 px', (
    tester,
  ) async {
    await fijarPantalla(tester, const Size(1200, 800));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 270,
              height: 96,
              child: FinanceModuleCard(
                title: 'Gastos',
                subtitle: 'Gestión de gastos operativos',
                icon: Icons.receipt_long_outlined,
                accent: AppColors.warning,
                badge: '3 pendientes',
                onTap: () {},
              ),
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  });
}
