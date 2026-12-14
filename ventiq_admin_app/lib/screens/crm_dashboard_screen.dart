import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../config/app_colors.dart';
import '../models/crm/crm_metrics.dart';
import '../services/dashboard_service.dart';
import '../services/interacciones_service.dart';
import '../services/user_preferences_service.dart';
import '../utils/navigation_guard.dart';
import '../utils/screen_protection_mixin.dart';
import '../widgets/admin_ui/admin_ui.dart';
import '../widgets/crm/crm_kpi_cards.dart';
import '../widgets/crm/crm_menu_widget.dart';
import '../widgets/store_selector_widget.dart';
import '../widgets/admin_navigation_chrome.dart';
import '../widgets/admin_drawer.dart';

/// Dashboard del CRM.
///
/// Antes tenía una "Actividad Reciente" literal ("Nuevo cliente VIP
/// registrado") y KPIs derivados de valores fijos. Ahora pinta las métricas
/// reales de `DashboardService.getCRMMetrics` y las últimas interacciones de
/// `get_ultimas_interacciones_tienda`.
class CRMDashboardScreen extends StatefulWidget {
  const CRMDashboardScreen({super.key});

  @override
  State<CRMDashboardScreen> createState() => _CRMDashboardScreenState();
}

class _CRMDashboardScreenState extends State<CRMDashboardScreen>
    with ScreenProtectionMixin {
  @override
  String get protectedRoute => '/crm-dashboard';

  bool _cargando = true;
  String? _error;
  CRMMetrics _metricas = const CRMMetrics();
  List<Map<String, dynamic>> _interacciones = const [];

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  Future<void> _cargar() async {
    setState(() {
      _cargando = true;
      _error = null;
    });

    final fallos = <String>[];
    var metricas = const CRMMetrics();
    var interacciones = <Map<String, dynamic>>[];

    try {
      metricas = await DashboardService.getCRMMetrics();
    } catch (_) {
      fallos.add('métricas');
    }

    try {
      final idTienda = await UserPreferencesService().getIdTienda();
      if (idTienda != null) {
        interacciones =
            await InteraccionesService().getUltimasInteraccionesTienda(idTienda);
      }
    } catch (_) {
      fallos.add('interacciones');
    }

    if (!mounted) return;
    setState(() {
      _metricas = metricas;
      _interacciones = interacciones;
      _cargando = false;
      _error = fallos.isEmpty ? null : 'No se pudo cargar: ${fallos.join(', ')}.';
    });
  }

  @override
  Widget build(BuildContext context) {
    if (isCheckingPermissions) return buildPermissionLoadingWidget();
    if (!hasAccess) return buildAccessDeniedWidget();

    return Scaffold(
      appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        title: const Text('CRM Empresarial'),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        actions: const [
          const EndDrawerButton(),
          AppBarStoreSelectorWidget(),
          CRMMenuWidget(),
          SizedBox(width: 8),
        ],
      ),
      endDrawer: const AdminDrawer(),
      body: RefreshIndicator(
        onRefresh: _cargar,
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: AdminContenido(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AdminPageHeader(
                  title: 'CRM Empresarial',
                  subtitle: 'Clientes, proveedores y su relación con la tienda',
                  actions: [
                    OutlinedButton.icon(
                      onPressed: _cargando ? null : _cargar,
                      icon: const Icon(Icons.refresh, size: 18),
                      label: const Text('Actualizar'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (_error != null) ...[
                  _BannerError(mensaje: _error!, onReintentar: _cargar),
                  const SizedBox(height: 16),
                ],
                CRMKPICards(metrics: _metricas, isLoading: _cargando),
                const SizedBox(height: 16),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final ancho = constraints.maxWidth >= 900;
                    final izquierda = _panelInteracciones();
                    final derecha = _panelAccesos();
                    if (!ancho) {
                      return Column(
                        children: [
                          izquierda,
                          const SizedBox(height: 16),
                          derecha,
                        ],
                      );
                    }
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(flex: 2, child: izquierda),
                        const SizedBox(width: 16),
                        Expanded(flex: 1, child: derecha),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _panelInteracciones() {
    return PanelSeccion(
      title: 'Últimas interacciones',
      subtitle: 'Valoraciones y comentarios de la tienda',
      trailing: TextButton(
        onPressed: () => NavigationGuard.navigateWithPermission(
          context,
          '/interacciones-clientes',
        ),
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 28),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: const Text('Ver todas'),
      ),
      child: _interacciones.isEmpty
          ? const EstadoVacio(
              compact: true,
              icon: Icons.forum_outlined,
              title: 'Sin interacciones registradas',
              message:
                  'Cuando un cliente valore la tienda aparecerá aquí con su comentario.',
            )
          : Column(
              children: [
                for (var i = 0; i < _interacciones.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _FilaInteraccion(datos: _interacciones[i]),
                ],
              ],
            ),
    );
  }

  Widget _panelAccesos() {
    final accesos = <({IconData icono, String titulo, String ruta})>[
      (icono: Icons.people_outline, titulo: 'Clientes', ruta: '/customers'),
      (icono: Icons.local_shipping_outlined, titulo: 'Proveedores', ruta: '/suppliers'),
      (icono: Icons.handshake_outlined, titulo: 'Relaciones', ruta: '/relationships'),
      (
        icono: Icons.chat_bubble_outline,
        titulo: 'Interacciones',
        ruta: '/interacciones-clientes'
      ),
      (icono: Icons.analytics_outlined, titulo: 'Análisis CRM', ruta: '/crm-analytics'),
    ];

    return PanelSeccion(
      title: 'Accesos rápidos',
      child: Column(
        children: [
          for (var i = 0; i < accesos.length; i++) ...[
            if (i > 0) const Divider(height: 1),
            InkWell(
              onTap: () => NavigationGuard.navigateWithPermission(
                context,
                accesos[i].ruta,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(accesos[i].icono,
                          size: 16, color: AppColors.primary),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        accesos[i].titulo,
                        style: const TextStyle(
                          fontSize: 13,
                          color: Color(0xFF1F2937),
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    const Icon(Icons.chevron_right,
                        size: 18, color: Color(0xFF9CA3AF)),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _FilaInteraccion extends StatelessWidget {
  const _FilaInteraccion({required this.datos});

  final Map<String, dynamic> datos;

  @override
  Widget build(BuildContext context) {
    final rating = (datos['rating'] as num?)?.toDouble();
    final comentario = (datos['comentario'] ?? '').toString();
    final fecha = DateTime.tryParse('${datos['created_at'] ?? ''}');

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: (rating == null
                      ? const Color(0xFF6B7280)
                      : (rating >= 4 ? const Color(0xFF10B981) : AppColors.warning))
                  .withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              rating == null ? '—' : rating.toStringAsFixed(1),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: rating == null
                    ? const Color(0xFF6B7280)
                    : (rating >= 4
                        ? const Color(0xFF10B981)
                        : AppColors.warning),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  comentario.isEmpty ? 'Sin comentario' : comentario,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    color: Color(0xFF1F2937),
                  ),
                ),
                if (fecha != null)
                  Text(
                    DateFormat('dd/MM/yyyy HH:mm').format(fecha.toLocal()),
                    style: const TextStyle(
                        fontSize: 11, color: Color(0xFF9CA3AF)),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _BannerError extends StatelessWidget {
  const _BannerError({required this.mensaje, required this.onReintentar});

  final String mensaje;
  final VoidCallback onReintentar;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7ED),
        borderRadius: BorderRadius.circular(10),
        border:
            Border.all(color: const Color(0xFFFF6B35).withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          const Icon(Icons.warning_amber_rounded,
              size: 18, color: Color(0xFFFF6B35)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              mensaje,
              style: const TextStyle(fontSize: 12.5, color: Color(0xFF7C2D12)),
            ),
          ),
          TextButton(
            onPressed: onReintentar,
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 28),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('Reintentar'),
          ),
        ],
      ),
    );
  }
}
