import 'package:flutter/material.dart';

import '../config/app_colors.dart';
import '../services/store_selector_service.dart';
import '../widgets/admin_drawer.dart';
import '../widgets/admin_navigation_chrome.dart';
import '../widgets/store_selector_widget.dart';
import 'finanzas/gastos_tab.dart';
import 'finanzas/salidas_caja_tab.dart';

/// Pantalla de Finanzas → Gastos y Salidas de caja (fases 2 a 4).
///
/// La pantalla se dividió en piezas pequeñas:
///  - [GastosTab]: alta/edición/anulación, filtros, totales, historial, export.
///  - [SalidasCajaTab]: bandeja de egresos del TPV y movimientos del Fondo.
class FinancialExpensesScreen extends StatefulWidget {
  final int initialTab;
  final bool abrirNuevoGasto;

  const FinancialExpensesScreen({
    super.key,
    this.initialTab = 0,
    this.abrirNuevoGasto = false,
  });

  @override
  State<FinancialExpensesScreen> createState() =>
      _FinancialExpensesScreenState();
}

class _FinancialExpensesScreenState extends State<FinancialExpensesScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  final ValueNotifier<int> _cambios = ValueNotifier<int>(0);
  final ValueNotifier<int> _pendientes = ValueNotifier<int>(0);
  final StoreSelectorService _store = StoreSelectorService();

  @override
  void initState() {
    super.initState();
    final initial = widget.initialTab < 0
        ? 0
        : (widget.initialTab > 1 ? 1 : widget.initialTab);
    _tabs = TabController(length: 2, vsync: this, initialIndex: initial);
    _tabs.addListener(_alCambiarPestana);
    _store.addListener(_alCambiarTienda);
    _store.initialize();
  }

  @override
  void dispose() {
    _store.removeListener(_alCambiarTienda);
    _tabs.removeListener(_alCambiarPestana);
    _tabs.dispose();
    _cambios.dispose();
    _pendientes.dispose();
    super.dispose();
  }

  void _alCambiarPestana() {
    if (mounted) setState(() {});
  }

  void _alCambiarTienda() {
    if (mounted) _notificarCambio();
  }

  void _notificarCambio() {
    _cambios.value++;
  }

  void _seleccionarPestana(int index) {
    if (_tabs.index == index) return;
    _tabs.animateTo(index);
  }

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 720;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: AppColors.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        leading: const AdminBackButton(color: AppColors.textPrimary),
        titleSpacing: 0,
        title: Text(
          compact ? 'Gastos' : 'Gastos y salidas de caja',
          style: TextStyle(
            fontSize: compact ? 19 : 20,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        actions: const [
          AppBarStoreSelectorWidget(
            showStoreName: true,
            foregroundColor: AppColors.textPrimary,
            backgroundColor: Colors.white,
            borderColor: AppColors.border,
          ),
          EndDrawerButton(),
          SizedBox(width: 2),
        ],
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1, thickness: 1, color: AppColors.border),
        ),
      ),
      endDrawer: const AdminDrawer(),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1520),
          child: Column(
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(
                  compact ? 16 : 24,
                  14,
                  compact ? 16 : 24,
                  0,
                ),
                child: ValueListenableBuilder<int>(
                  valueListenable: _pendientes,
                  builder: (context, pendientes, _) => _SegmentedTabs(
                    indice: _tabs.index,
                    pendientes: pendientes,
                    onTap: _seleccionarPestana,
                  ),
                ),
              ),
              Expanded(
                child: TabBarView(
                  controller: _tabs,
                  children: [
                    GastosTab(
                      cambios: _cambios,
                      onCambio: _notificarCambio,
                      abrirNuevoGasto: widget.abrirNuevoGasto,
                    ),
                    SalidasCajaTab(
                      cambios: _cambios,
                      onCambio: _notificarCambio,
                      pendientesCount: _pendientes,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SegmentedTabs extends StatelessWidget {
  final int indice;
  final int pendientes;
  final ValueChanged<int> onTap;

  const _SegmentedTabs({
    required this.indice,
    required this.pendientes,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 46,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: const Color(0xFFF1F3F6),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Expanded(child: _buildTab(0, 'Gastos', null)),
          Expanded(
            child: _buildTab(
              1,
              'Salidas de caja',
              pendientes > 0 ? '$pendientes' : null,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTab(int index, String label, String? badge) {
    final activo = indice == index;
    return Material(
      color: activo ? Colors.white : Colors.transparent,
      borderRadius: BorderRadius.circular(9),
      elevation: activo ? 0.5 : 0,
      shadowColor: const Color(0xFF1F2937).withValues(alpha: 0.12),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: () => onTap(index),
        child: Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: activo ? FontWeight.w700 : FontWeight.w600,
                    color: activo
                        ? AppColors.primary
                        : AppColors.textSecondary,
                  ),
                ),
              ),
              if (badge != null) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFB42318).withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    badge,
                    style: const TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFFB42318),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
