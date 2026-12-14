import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../config/app_colors.dart';
import '../services/marketing_service.dart';
import '../services/store_selector_service.dart';
import '../widgets/admin_ui/admin_ui.dart';
import '../widgets/marketing_menu_widget.dart';
import '../widgets/store_selector_widget.dart';
import '../widgets/admin_navigation_chrome.dart';
import '../widgets/admin_drawer.dart';

/// Comunicaciones a clientes.
///
/// Antes era una lista literal de cinco correos inventados con aperturas y
/// clics que ninguna tabla guarda. Ahora lee `fn_listar_comunicaciones` y crea
/// de verdad con `fn_insertar_comunicacion`; las métricas que no existen
/// (aperturas, clics) no se muestran.
class CommunicationsScreen extends StatefulWidget {
  const CommunicationsScreen({super.key});

  @override
  State<CommunicationsScreen> createState() => _CommunicationsScreenState();
}

class _CommunicationsScreenState extends State<CommunicationsScreen> {
  final MarketingService _marketing = MarketingService();
  final NumberFormat _numero = NumberFormat.decimalPattern('es');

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
    try {
      final filas = await _marketing.listCommunications();
      if (!mounted) return;
      setState(() {
        _comunicaciones = filas;
        _cargando = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _comunicaciones = const [];
        _cargando = false;
        _error = 'No se pudieron cargar las comunicaciones: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        title: const Text('Comunicaciones'),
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
                  title: 'Comunicaciones',
                  subtitle: 'Mensajes enviados y programados a los clientes',
                  actions: [
                    OutlinedButton.icon(
                      onPressed: _cargando ? null : _cargar,
                      icon: const Icon(Icons.refresh, size: 18),
                      label: const Text('Actualizar'),
                    ),
                    FilledButton.icon(
                      onPressed: _abrirAlta,
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Nueva comunicación'),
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
                PanelSeccion(
                  title: 'Comunicaciones',
                  subtitle: '${_comunicaciones.length} en la tienda',
                  child: _cargando
                      ? const Padding(
                          padding: EdgeInsets.symmetric(vertical: 24),
                          child: Center(child: CircularProgressIndicator()),
                        )
                      : _comunicaciones.isEmpty
                          ? const EstadoVacio(
                              icon: Icons.mark_email_unread_outlined,
                              title: 'Sin comunicaciones todavía',
                              message:
                                  'Crea la primera y aparecerá aquí con su estado y destinatarios.',
                            )
                          : Column(
                              children: [
                                for (var i = 0;
                                    i < _comunicaciones.length;
                                    i++) ...[
                                  if (i > 0) const Divider(height: 1),
                                  _FilaComunicacion(
                                    datos: _comunicaciones[i],
                                    numero: _numero,
                                  ),
                                ],
                              ],
                            ),
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildKpis() {
    int enviadas = 0;
    int programadas = 0;
    int borradores = 0;
    int destinatarios = 0;
    for (final c in _comunicaciones) {
      switch (c['estado']) {
        case 2:
          enviadas++;
        case 3:
          programadas++;
        case 1:
          borradores++;
      }
      destinatarios += (c['destinatarios_total'] as num?)?.toInt() ?? 0;
    }

    final tarjetas = [
      KpiCard(
        label: 'Enviadas',
        value: enviadas.toString(),
        note: 'Con fecha de envío',
        accent: AppColors.success,
        icon: Icons.send_outlined,
      ),
      KpiCard(
        label: 'Programadas',
        value: programadas.toString(),
        note: 'Pendientes de envío',
        accent: AppColors.info,
        icon: Icons.schedule_outlined,
      ),
      KpiCard(
        label: 'Borradores',
        value: borradores.toString(),
        note: 'Sin programar',
        accent: AppColors.textSecondary,
        icon: Icons.edit_note_outlined,
      ),
      KpiCard(
        label: 'Destinatarios',
        value: _numero.format(destinatarios),
        note: 'Suma de las comunicaciones',
        accent: AppColors.warning,
        icon: Icons.people_outline,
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

  Future<void> _abrirAlta() async {
    final asunto = TextEditingController();
    final contenido = TextEditingController();
    DateTime? programada;
    final guardado = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          title: const Text('Nueva comunicación'),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: asunto,
                  decoration: const InputDecoration(labelText: 'Asunto'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: contenido,
                  minLines: 3,
                  maxLines: 6,
                  decoration: const InputDecoration(labelText: 'Mensaje'),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        programada == null
                            ? 'Sin programar (borrador)'
                            : 'Programada: ${DateFormat('dd/MM/yyyy HH:mm').format(programada!)}',
                        style: const TextStyle(
                            fontSize: 12, color: AppColors.textSecondary),
                      ),
                    ),
                    TextButton(
                      onPressed: () async {
                        final fecha = await showDatePicker(
                          context: context,
                          initialDate: DateTime.now(),
                          firstDate: DateTime.now(),
                          lastDate: DateTime.now()
                              .add(const Duration(days: 365)),
                        );
                        if (fecha != null) {
                          setDialog(() => programada = fecha);
                        }
                      },
                      child: const Text('Elegir fecha'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Crear'),
            ),
          ],
        ),
      ),
    );

    if (guardado != true) return;
    if (asunto.text.trim().isEmpty || contenido.text.trim().isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Asunto y mensaje son obligatorios')),
      );
      return;
    }

    try {
      await _marketing.createCommunication(
        storeId: _tiendaSeleccionada(),
        asunto: asunto.text.trim(),
        contenido: contenido.text.trim(),
        fechaProgramada: programada,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Comunicación creada')),
      );
      await _cargar();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo crear: $e')),
      );
    }
  }

  int _tiendaSeleccionada() {
    final id = StoreSelectorService().getSelectedStoreId();
    if (id == null) {
      throw StateError('No hay tienda seleccionada');
    }
    return id;
  }
}

class _FilaComunicacion extends StatelessWidget {
  const _FilaComunicacion({required this.datos, required this.numero});

  final Map<String, dynamic> datos;
  final NumberFormat numero;

  @override
  Widget build(BuildContext context) {
    final estado = _estado();
    final fecha = _fecha();
    final destinatarios = (datos['destinatarios_total'] as num?)?.toInt() ?? 0;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: estado.color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(Icons.mail_outline, size: 17, color: estado.color),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (datos['asunto'] ?? 'Sin asunto').toString(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: Color(0xFF1F2937),
                  ),
                ),
                Text(
                  [
                    if (fecha != null) fecha,
                    (datos['tipo_campana'] ?? 'General').toString(),
                    if (destinatarios > 0)
                      '${numero.format(destinatarios)} destinatarios',
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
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

  ({String texto, Color color}) _estado() {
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

  String? _fecha() {
    final raw =
        datos['fecha_envio'] ?? datos['fecha_programada'] ?? datos['created_at'];
    if (raw == null) return null;
    final fecha = DateTime.tryParse(raw.toString());
    return fecha == null
        ? null
        : DateFormat('dd/MM/yyyy HH:mm').format(fecha.toLocal());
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
