import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../config/app_colors.dart';
import '../services/customer_service.dart';
import '../services/marketing_service.dart';
import '../utils/screen_protection_mixin.dart';
import '../widgets/admin_ui/admin_ui.dart';
import '../widgets/marketing_menu_widget.dart';
import '../widgets/store_selector_widget.dart';
import '../widgets/admin_navigation_chrome.dart';
import '../widgets/admin_drawer.dart';

/// Dashboard de Marketing.
///
/// Antes era una maqueta: KPIs literales ('12', '3', '1.245') y una actividad
/// reciente inventada. Ahora todo sale de `fn_marketing_dashboard_resumen`,
/// `CustomerService.getCustomerMetrics` y `fn_listar_comunicaciones`; si una
/// fuente falla se muestra el error, y si no hay filas se muestra vacío.
class MarketingDashboardScreen extends StatefulWidget {
  const MarketingDashboardScreen({super.key});

  @override
  State<MarketingDashboardScreen> createState() =>
      _MarketingDashboardScreenState();
}

class _MarketingDashboardScreenState extends State<MarketingDashboardScreen>
    with ScreenProtectionMixin {
  @override
  String get protectedRoute => '/marketing-dashboard';

  final MarketingService _marketing = MarketingService();
  final NumberFormat _numero = NumberFormat.decimalPattern('es');

  Map<String, dynamic> _resumen = const {};
  Map<String, dynamic> _clientes = const {};
  List<Map<String, dynamic>> _comunicaciones = const [];
  bool _cargando = true;
  String? _error;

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
    var resumen = <String, dynamic>{};
    var clientes = <String, dynamic>{};
    var comunicaciones = <List<Map<String, dynamic>>>[];

    try {
      resumen = await _marketing.getDashboardSummary();
    } catch (_) {
      fallos.add('resumen de marketing');
    }
    try {
      clientes = await CustomerService.getCustomerMetrics();
    } catch (_) {
      fallos.add('métricas de clientes');
    }
    try {
      comunicaciones = [await _marketing.listCommunications()];
    } catch (_) {
      fallos.add('comunicaciones');
    }

    if (!mounted) return;
    setState(() {
      _resumen = resumen;
      _clientes = clientes;
      _comunicaciones = comunicaciones.isEmpty ? const [] : comunicaciones.first;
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
        title: const Text('Marketing'),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        actions: const [
          const EndDrawerButton(),
          AppBarStoreSelectorWidget(),
          MarketingMenuWidget(),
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
                  title: 'Marketing',
                  subtitle:
                      'Promociones, campañas, comunicaciones y clientes de la tienda',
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
                _buildKpis(),
                const SizedBox(height: 16),
                _buildModulos(),
                const SizedBox(height: 16),
                _buildActividad(),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildKpis() {
    final promociones = _resumen['promociones_activas'];
    final campanas = _resumen['campanas_activas'];
    final clientes =
        _clientes['active_customers'] ?? _clientes['total_customers'];

    final tarjetas = [
      KpiCard(
        label: 'Promociones activas',
        value: _formatoNumero(promociones),
        note: promociones == null ? 'Sin datos del periodo' : 'Vigentes hoy',
        accent: AppColors.success,
        icon: Icons.local_offer_outlined,
      ),
      KpiCard(
        label: 'Campañas en curso',
        value: _formatoNumero(campanas),
        note: campanas == null ? 'Sin datos del periodo' : 'Activas hoy',
        accent: AppColors.primary,
        icon: Icons.campaign_outlined,
      ),
      KpiCard(
        label: 'Clientes activos',
        value: _formatoNumero(clientes),
        note: clientes == null ? 'Sin datos del periodo' : 'Con compras recientes',
        accent: AppColors.warning,
        icon: Icons.people_outline,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 760) {
          return Row(
            children: [
              for (var i = 0; i < tarjetas.length; i++) ...[
                if (i > 0) const SizedBox(width: 12),
                Expanded(child: tarjetas[i]),
              ],
            ],
          );
        }
        return Column(
          children: [
            for (var i = 0; i < tarjetas.length; i++) ...[
              if (i > 0) const SizedBox(height: 12),
              tarjetas[i],
            ],
          ],
        );
      },
    );
  }

  Widget _buildModulos() {
    final modulos = <_Modulo>[
      const _Modulo(
        titulo: 'Promociones',
        descripcion: 'Descuentos y ofertas con vigencia',
        icono: Icons.local_offer_outlined,
        ruta: '/promotions',
        color: AppColors.success,
      ),
      const _Modulo(
        titulo: 'Campañas',
        descripcion: 'Planifica y sigue cada campaña',
        icono: Icons.campaign_outlined,
        ruta: '/campaigns',
        color: AppColors.primary,
      ),
      const _Modulo(
        titulo: 'Comunicaciones',
        descripcion: 'Mensajes a clientes y su estado',
        icono: Icons.email_outlined,
        ruta: '/communications',
        color: Color(0xFF4A90E2),
      ),
      const _Modulo(
        titulo: 'Segmentos',
        descripcion: 'Agrupa clientes por criterios',
        icono: Icons.groups_outlined,
        ruta: '/segments',
        color: AppColors.warning,
      ),
      const _Modulo(
        titulo: 'Fidelización',
        descripcion: 'Puntos, reglas y canjes',
        icono: Icons.stars_outlined,
        ruta: '/loyalty',
        color: Color(0xFFD97706),
      ),
      const _Modulo(
        titulo: 'Análisis',
        descripcion: 'Rendimiento de las acciones',
        icono: Icons.analytics_outlined,
        ruta: '/analytics',
        color: Color(0xFF0D9488),
      ),
    ];

    return PanelSeccion(
      title: 'Módulos',
      subtitle: 'Todo el marketing de la tienda en un lugar',
      child: LayoutBuilder(
        builder: (context, constraints) {
          final columnas = constraints.maxWidth >= 900
              ? 3
              : constraints.maxWidth >= 560
                  ? 2
                  : 1;
          final ancho =
              (constraints.maxWidth - (columnas - 1) * 12) / columnas;
          return Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final m in modulos)
                SizedBox(
                  width: ancho.isFinite && ancho > 0
                      ? ancho
                      : constraints.maxWidth,
                  child: _TarjetaModulo(modulo: m),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildActividad() {
    final recientes = _comunicaciones.take(3).toList();

    return PanelSeccion(
      title: 'Últimas comunicaciones',
      subtitle: 'Lo más reciente enviado o programado',
      child: recientes.isEmpty
          ? const EstadoVacio(
              icon: Icons.mark_email_unread_outlined,
              title: 'Sin actividad todavía',
              message:
                  'Cuando envíes o programes una comunicación aparecerá aquí.',
            )
          : Column(
              children: [
                for (var i = 0; i < recientes.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _FilaComunicacion(datos: recientes[i]),
                ],
              ],
            ),
    );
  }

  String _formatoNumero(dynamic valor) {
    if (valor == null) return '—';
    if (valor is num) return _numero.format(valor);
    final parsed = num.tryParse(valor.toString());
    return parsed == null ? '—' : _numero.format(parsed);
  }
}

class _Modulo {
  const _Modulo({
    required this.titulo,
    required this.descripcion,
    required this.icono,
    required this.ruta,
    required this.color,
  });

  final String titulo;
  final String descripcion;
  final IconData icono;
  final String ruta;
  final Color color;
}

class _TarjetaModulo extends StatelessWidget {
  const _TarjetaModulo({required this.modulo});

  final _Modulo modulo;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: const BorderSide(color: Color(0xFFE5E7EB)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => Navigator.pushNamed(context, modulo.ruta),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: modulo.color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(modulo.icono, size: 20, color: modulo.color),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      modulo.titulo,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF1F2937),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      modulo.descripcion,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xFF6B7280),
                        height: 1.25,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, size: 18, color: Color(0xFF9CA3AF)),
            ],
          ),
        ),
      ),
    );
  }
}

class _FilaComunicacion extends StatelessWidget {
  const _FilaComunicacion({required this.datos});

  final Map<String, dynamic> datos;

  @override
  Widget build(BuildContext context) {
    final asunto = (datos['asunto'] ?? 'Sin asunto').toString();
    final estado = _estado(datos);
    final fecha = _fecha(datos);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: const Color(0xFFF3F4F6),
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Icon(Icons.mail_outline,
                size: 16, color: Color(0xFF6B7280)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  asunto,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: Color(0xFF1F2937),
                  ),
                ),
                if (fecha != null)
                  Text(
                    fecha,
                    style: const TextStyle(
                        fontSize: 11, color: Color(0xFF6B7280)),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: estado.color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              estado.texto,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                color: estado.color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  ({String texto, Color color}) _estado(Map<String, dynamic> datos) {
    final nombre = datos['estado_nombre']?.toString().toLowerCase();
    if (nombre != null && nombre.isNotEmpty) {
      if (nombre.contains('enviad')) {
        return (texto: 'Enviado', color: const Color(0xFF10B981));
      }
      if (nombre.contains('program')) {
        return (texto: 'Programado', color: const Color(0xFF4A90E2));
      }
      if (nombre.contains('cancel')) {
        return (texto: 'Cancelado', color: const Color(0xFFFF6B35));
      }
      return (texto: 'Borrador', color: const Color(0xFF6B7280));
    }
    switch (datos['estado']) {
      case 2:
        return (texto: 'Enviado', color: const Color(0xFF10B981));
      case 3:
        return (texto: 'Programado', color: const Color(0xFF4A90E2));
      case 4:
        return (texto: 'Cancelado', color: const Color(0xFFFF6B35));
      default:
        return (texto: 'Borrador', color: const Color(0xFF6B7280));
    }
  }

  String? _fecha(Map<String, dynamic> datos) {
    final raw = datos['fecha_programada'] ??
        datos['fecha_envio'] ??
        datos['created_at'];
    if (raw == null) return null;
    final fecha = DateTime.tryParse(raw.toString());
    if (fecha == null) return null;
    return DateFormat('dd/MM/yyyy HH:mm').format(fecha.toLocal());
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
        border: Border.all(color: const Color(0xFFFF6B35).withValues(alpha: 0.35)),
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
