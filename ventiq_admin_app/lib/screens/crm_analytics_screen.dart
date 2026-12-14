import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../config/app_colors.dart';
import '../models/crm/crm_metrics.dart';
import '../services/dashboard_service.dart';
import '../services/interacciones_service.dart';
import '../services/user_preferences_service.dart';
import '../widgets/admin_ui/admin_ui.dart';
import '../widgets/crm/crm_kpi_cards.dart';
import '../widgets/crm/crm_menu_widget.dart';
import '../widgets/store_selector_widget.dart';
import '../widgets/admin_navigation_chrome.dart';
import '../widgets/admin_drawer.dart';

/// Análisis del CRM.
///
/// Antes: una línea de tendencia con `FlSpot` fijos, deltas `+12 %` literales y
/// barras sobre `uniqueProducts = 0`. Ahora solo se pinta lo que devuelven
/// `getCRMMetrics`, `get_estadisticas_tienda_rating` y las últimas
/// interacciones. Sin series inventadas: si no hay datos, estado vacío.
class CRMAnalyticsScreen extends StatefulWidget {
  const CRMAnalyticsScreen({super.key});

  @override
  State<CRMAnalyticsScreen> createState() => _CRMAnalyticsScreenState();
}

class _CRMAnalyticsScreenState extends State<CRMAnalyticsScreen> {
  final NumberFormat _numero = NumberFormat.decimalPattern('es');

  bool _cargando = true;
  String? _error;
  CRMMetrics _metricas = const CRMMetrics();
  Map<String, dynamic> _ratings = const {};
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
    var ratings = <String, dynamic>{};
    var interacciones = <Map<String, dynamic>>[];

    try {
      metricas = await DashboardService.getCRMMetrics();
    } catch (_) {
      fallos.add('métricas');
    }

    try {
      final idTienda = await UserPreferencesService().getIdTienda();
      if (idTienda != null) {
        ratings = await InteraccionesService().getEstadisticasTiendaRating(idTienda);
        interacciones =
            await InteraccionesService().getUltimasInteraccionesTienda(idTienda);
      }
    } catch (_) {
      fallos.add('valoraciones');
    }

    if (!mounted) return;
    setState(() {
      _metricas = metricas;
      _ratings = ratings;
      _interacciones = interacciones;
      _cargando = false;
      _error = fallos.isEmpty ? null : 'No se pudo cargar: ${fallos.join(', ')}.';
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        title: const Text('Análisis CRM'),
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
                  title: 'Análisis CRM',
                  subtitle: 'Composición de contactos y valoraciones reales',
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
                    final dos = constraints.maxWidth >= 900;
                    final izquierda = _panelComposicion();
                    final derecha = _panelValoraciones();
                    if (!dos) {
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
                        Expanded(child: izquierda),
                        const SizedBox(width: 16),
                        Expanded(child: derecha),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 16),
                _panelInteracciones(),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _panelComposicion() {
    final clientes = _metricas.totalCustomers;
    final proveedores = _metricas.totalSuppliers;
    final total = clientes + proveedores;

    Widget barra(String etiqueta, int valor, Color color) {
      final fraccion = total == 0 ? 0.0 : valor / total;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    etiqueta,
                    style: const TextStyle(
                        fontSize: 12.5, color: Color(0xFF1F2937)),
                  ),
                ),
                Text(
                  '${_numero.format(valor)} · ${(fraccion * 100).toStringAsFixed(0)}%',
                  style: const TextStyle(
                      fontSize: 12, color: Color(0xFF6B7280)),
                ),
              ],
            ),
            const SizedBox(height: 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: fraccion,
                minHeight: 6,
                backgroundColor: const Color(0xFFF3F4F6),
                valueColor: AlwaysStoppedAnimation<Color>(color),
              ),
            ),
          ],
        ),
      );
    }

    return PanelSeccion(
      title: 'Composición de contactos',
      subtitle: total == 0 ? 'Sin contactos registrados' : '$total en total',
      child: Column(
        children: [
          barra('Clientes', clientes, AppColors.success),
          barra('Proveedores', proveedores, AppColors.warning),
        ],
      ),
    );
  }

  Widget _panelValoraciones() {
    final cantidad = (_ratings['cantidad_ratings'] as num?)?.toInt() ?? 0;
    final promedio = (_ratings['promedio_rating'] as num?)?.toDouble() ?? 0.0;

    if (cantidad == 0) {
      return const PanelSeccion(
        title: 'Valoraciones de la tienda',
        child: EstadoVacio(
          compact: true,
          icon: Icons.star_border,
          title: 'Sin valoraciones todavía',
          message: 'Cuando los clientes valoren la tienda aparecerá el promedio.',
        ),
      );
    }

    final filas = <({String etiqueta, int valor, Color color})>[
      (etiqueta: '5 estrellas', valor: (_ratings['cantidad_5_estrellas'] as num?)?.toInt() ?? 0, color: AppColors.success),
      (etiqueta: '4 estrellas', valor: (_ratings['cantidad_4_estrellas'] as num?)?.toInt() ?? 0, color: const Color(0xFF34D399)),
      (etiqueta: '3 estrellas', valor: (_ratings['cantidad_3_estrellas'] as num?)?.toInt() ?? 0, color: AppColors.warning),
      (etiqueta: '2 estrellas', valor: (_ratings['cantidad_2_estrellas'] as num?)?.toInt() ?? 0, color: const Color(0xFFF97316)),
      (etiqueta: '1 estrella', valor: (_ratings['cantidad_1_estrella'] as num?)?.toInt() ?? 0, color: AppColors.error),
    ];

    return PanelSeccion(
      title: 'Valoraciones de la tienda',
      subtitle:
          '${promedio.toStringAsFixed(1)} de 5 · ${_numero.format(cantidad)} valoraciones',
      child: Column(
        children: [
          for (final fila in filas)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  SizedBox(
                    width: 84,
                    child: Text(
                      fila.etiqueta,
                      style: const TextStyle(
                          fontSize: 12, color: Color(0xFF6B7280)),
                    ),
                  ),
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: cantidad == 0 ? 0 : fila.valor / cantidad,
                        minHeight: 6,
                        backgroundColor: const Color(0xFFF3F4F6),
                        valueColor: AlwaysStoppedAnimation<Color>(fila.color),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 28,
                    child: Text(
                      '${fila.valor}',
                      textAlign: TextAlign.right,
                      style: const TextStyle(
                          fontSize: 12, color: Color(0xFF1F2937)),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _panelInteracciones() {
    return PanelSeccion(
      title: 'Últimas interacciones',
      subtitle: 'Las cinco más recientes',
      child: _interacciones.isEmpty
          ? const EstadoVacio(
              compact: true,
              icon: Icons.forum_outlined,
              title: 'Sin interacciones registradas',
              message: 'No hay valoraciones ni comentarios recientes.',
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
        children: [
          SizedBox(
            width: 40,
            child: Text(
              rating == null ? '—' : rating.toStringAsFixed(1),
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AppColors.primary,
              ),
            ),
          ),
          Expanded(
            child: Text(
              comentario.isEmpty ? 'Sin comentario' : comentario,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, color: Color(0xFF1F2937)),
            ),
          ),
          if (fecha != null)
            Text(
              DateFormat('dd/MM/yyyy').format(fecha.toLocal()),
              style: const TextStyle(fontSize: 11, color: Color(0xFF9CA3AF)),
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
