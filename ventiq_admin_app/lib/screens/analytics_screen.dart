import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../config/app_colors.dart';
import '../models/puntos.dart';
import '../services/marketing_service.dart';
import '../services/puntos_admin_service.dart';
import '../services/store_selector_service.dart';
import '../widgets/admin_ui/admin_ui.dart';
import '../widgets/marketing_menu_widget.dart';
import '../widgets/store_selector_widget.dart';
import '../widgets/admin_navigation_chrome.dart';
import '../widgets/admin_drawer.dart';

/// Análisis de marketing.
///
/// Antes: cuatro mapas literales (`total_promociones: 45`,
/// `tasa_apertura: 34.2`, ...) y un gráfico "pendiente". Ahora usa
/// `fn_marketing_metricas_rendimiento`, `fn_analisis_promociones`,
/// `fn_analisis_clientes` y el pasivo real de puntos. Lo que no devuelve una
/// fuente no se pinta: no hay tasa de apertura ni ROI inventados.
class AnalyticsScreen extends StatefulWidget {
  const AnalyticsScreen({super.key});

  @override
  State<AnalyticsScreen> createState() => _AnalyticsScreenState();
}

class _AnalyticsScreenState extends State<AnalyticsScreen> {
  final StoreSelectorService _storeService = StoreSelectorService();
  int? _idTiendaCargada;
  int _cargaActual = 0;
  final MarketingService _marketing = MarketingService();
  final NumberFormat _numero = NumberFormat.decimalPattern('es');

  String _periodo = '30d';
  Map<String, dynamic> _metricas = const {};
  Map<String, dynamic> _promociones = const {};
  Map<String, dynamic> _clientes = const {};
  PuntosPasivo? _pasivo;
  bool _cargando = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _storeService.addListener(_alCambiarTienda);
    _cargar();
  }

  @override
  void dispose() {
    _storeService.removeListener(_alCambiarTienda);
    super.dispose();
  }

  void _alCambiarTienda() {
    final id = _storeService.selectedStore?.id;
    if (!mounted || id == _idTiendaCargada) return;
    _cargar();
  }

  ({DateTime desde, DateTime hasta}) get _rango {
    final hasta = DateTime.now();
    final dias = switch (_periodo) {
      '7d' => 7,
      '90d' => 90,
      '1y' => 365,
      _ => 30,
    };
    return (desde: hasta.subtract(Duration(days: dias)), hasta: hasta);
  }

  Future<void> _cargar() async {
    final carga = ++_cargaActual;
    setState(() {
      _cargando = true;
      _error = null;
      _metricas = const {};
      _promociones = const {};
      _clientes = const {};
      _pasivo = null;
    });

    int? idTienda;
    try {
      idTienda = await _storeService.resolveSelectedStoreId();
      if (idTienda == null) throw StateError('No hay tienda seleccionada');
    } catch (_) {
      if (!mounted || carga != _cargaActual) return;
      setState(() {
        _cargando = false;
        _error = 'No se pudo resolver la tienda seleccionada.';
      });
      return;
    }
    if (!mounted || carga != _cargaActual) return;
    _idTiendaCargada = idTienda;

    final rango = _rango;
    final fallos = <String>[];
    var metricas = <String, dynamic>{};
    var promociones = <String, dynamic>{};
    var clientes = <String, dynamic>{};

    try {
      metricas = await _marketing.getPerformanceMetrics(
        storeId: idTienda,
        fechaDesde: rango.desde,
        fechaHasta: rango.hasta,
      );
    } catch (_) {
      fallos.add('métricas del periodo');
    }
    try {
      promociones = await _marketing.getPromotionAnalysis(
        storeId: idTienda,
        fechaDesde: rango.desde,
        fechaHasta: rango.hasta,
      );
    } catch (_) {
      fallos.add('análisis de promociones');
    }
    try {
      clientes = await _marketing.getClientAnalysis(storeId: idTienda);
    } catch (_) {
      fallos.add('análisis de clientes');
    }

    PuntosPasivo? pasivo;
    try {
      final resultado = await PuntosAdminService().pasivo(idTienda);
      if (resultado.ok) pasivo = resultado;
    } catch (_) {
      // Sin programa de puntos instalado: la tarjeta queda vacía.
    }

    if (!mounted ||
        carga != _cargaActual ||
        _storeService.selectedStore?.id != idTienda) {
      return;
    }
    setState(() {
      _metricas = metricas;
      _promociones = promociones;
      _clientes = clientes;
      _pasivo = pasivo;
      _cargando = false;
      _error = fallos.isEmpty ? null : 'No se pudo cargar: ${fallos.join(', ')}.';
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        title: const Text('Análisis'),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        actions: const [
          const EndDrawerButton(),
          AppBarStoreSelectorWidget(),
          MarketingMenuWidget(),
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
                  title: 'Análisis',
                  subtitle: 'Rendimiento de promociones, campañas y clientes',
                  actions: [
                    DropdownButton<String>(
                      value: _periodo,
                      underline: const SizedBox.shrink(),
                      items: const [
                        DropdownMenuItem(value: '7d', child: Text('Últimos 7 días')),
                        DropdownMenuItem(value: '30d', child: Text('Últimos 30 días')),
                        DropdownMenuItem(value: '90d', child: Text('Últimos 90 días')),
                        DropdownMenuItem(value: '1y', child: Text('Último año')),
                      ],
                      onChanged: (valor) {
                        if (valor == null) return;
                        setState(() => _periodo = valor);
                        _cargar();
                      },
                    ),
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
                LayoutBuilder(
                  builder: (context, constraints) {
                    final dosColumnas = constraints.maxWidth >= 900;
                    final izquierda = _panelPromociones();
                    final derecha = _panelClientes();
                    if (!dosColumnas) {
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
                _panelPeriodo(),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildKpis() {
    final tarjetas = [
      KpiCard(
        label: 'Pasivo de puntos',
        value: _pasivo == null ? '—' : _numero.format(_pasivo!.saldoVivo),
        note: _pasivo == null ? 'Sin programa de puntos' : 'Puntos vivos',
        accent: AppColors.primary,
        icon: Icons.stars_outlined,
      ),
      KpiCard(
        label: 'Valor del pasivo',
        value: _pasivo == null
            ? '—'
            : '\$${_pasivo!.valorUsdVivo.toStringAsFixed(2)}',
        note: _pasivo == null ? 'Sin programa de puntos' : 'En USD',
        accent: AppColors.success,
        icon: Icons.payments_outlined,
      ),
      KpiCard(
        label: 'Promociones creadas',
        value: _valor(_metricas['promociones_creadas']),
        note: 'En el periodo',
        accent: AppColors.warning,
        icon: Icons.local_offer_outlined,
      ),
      KpiCard(
        label: 'Comunicaciones enviadas',
        value: _valor(_metricas['comunicaciones_enviadas']),
        note: 'En el periodo',
        accent: AppColors.info,
        icon: Icons.send_outlined,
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

  Widget _panelPromociones() {
    final usadas = _lista(_promociones['promociones_mas_usadas']);
    return PanelSeccion(
      title: 'Promociones más usadas',
      subtitle: 'Por número de canjes en el periodo',
      child: usadas.isEmpty
          ? const EstadoVacio(
              compact: true,
              icon: Icons.local_offer_outlined,
              title: 'Sin canjes en el periodo',
              message:
                  'Cuando una promoción se use aparecerá aquí con sus usos y descuento.',
            )
          : Column(
              children: [
                for (var i = 0; i < usadas.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _FilaSimple(
                    titulo: (usadas[i]['promocion'] ?? 'Promoción').toString(),
                    detalle:
                        '${_valor(usadas[i]['usos'])} usos · \$${_numero.format((usadas[i]['descuento_total'] as num?) ?? 0)}',
                  ),
                ],
              ],
            ),
    );
  }

  Widget _panelClientes() {
    final niveles = _lista(_clientes['distribucion_por_nivel']);
    return PanelSeccion(
      title: 'Clientes por nivel',
      subtitle:
          '${_valor(_clientes['total_clientes'])} clientes · ${_valor(_clientes['clientes_activos'])} activos',
      child: niveles.isEmpty
          ? const EstadoVacio(
              compact: true,
              icon: Icons.people_outline,
              title: 'Sin clientes clasificados',
              message:
                  'Los niveles de fidelidad aparecerán cuando haya clientes con compras.',
            )
          : Column(
              children: [
                for (var i = 0; i < niveles.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _FilaSimple(
                    titulo: (niveles[i]['nivel'] ?? 'Sin nivel').toString(),
                    detalle: '${_valor(niveles[i]['cantidad'])} clientes',
                  ),
                ],
              ],
            ),
    );
  }

  Widget _panelPeriodo() {
    final filas = <({String etiqueta, String valor})>[
      (
        etiqueta: 'Campañas ejecutadas',
        valor: _valor(_metricas['campanas_ejecutadas'])
      ),
      (
        etiqueta: 'Comunicaciones enviadas',
        valor: _valor(_metricas['comunicaciones_enviadas'])
      ),
      (
        etiqueta: 'Eventos de fidelización',
        valor: _valor(_metricas['eventos_fidelizacion'])
      ),
      (
        etiqueta: 'Clientes nuevos este mes',
        valor: _valor(_clientes['nuevos_clientes_mes'])
      ),
    ];

    return PanelSeccion(
      title: 'Resumen del periodo',
      subtitle: _periodo == '7d'
          ? 'Últimos 7 días'
          : _periodo == '90d'
              ? 'Últimos 90 días'
              : _periodo == '1y'
                  ? 'Último año'
                  : 'Últimos 30 días',
      child: Wrap(
        spacing: 24,
        runSpacing: 12,
        children: [
          for (final fila in filas)
            SizedBox(
              width: 200,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    fila.etiqueta.toUpperCase(),
                    style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textSecondary,
                      letterSpacing: 0.4,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    fila.valor,
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1F2937),
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  String _valor(dynamic valor) {
    if (valor == null) return '—';
    if (valor is num) return _numero.format(valor);
    final parseado = num.tryParse(valor.toString());
    return parseado == null ? valor.toString() : _numero.format(parseado);
  }

  List<Map<String, dynamic>> _lista(dynamic valor) {
    if (valor is List) {
      return valor
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(growable: false);
    }
    return const [];
  }
}

class _FilaSimple extends StatelessWidget {
  const _FilaSimple({required this.titulo, required this.detalle});

  final String titulo;
  final String detalle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              titulo,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: Color(0xFF1F2937),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            detalle,
            style: const TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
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
