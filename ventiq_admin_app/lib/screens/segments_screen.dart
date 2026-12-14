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

/// Segmentos de clientes.
///
/// Antes: cinco segmentos literales con tasa de conversión y valor medio de
/// compra que no existen en `app_mkt_segmentos`. Ahora lee de
/// `fn_listar_segmentos`, crea/edita/borra de verdad y muestra "—" en el
/// conteo de clientes, que la RPC devuelve NULL porque el evaluador de
/// criterios JSONB todavía no existe (antes devolvía `RANDOM()`).
class SegmentsScreen extends StatefulWidget {
  const SegmentsScreen({super.key});

  @override
  State<SegmentsScreen> createState() => _SegmentsScreenState();
}

class _SegmentsScreenState extends State<SegmentsScreen> {
  final MarketingService _marketing = MarketingService();

  List<Map<String, dynamic>> _segmentos = const [];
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
      final filas = await _marketing.listSegments();
      if (!mounted) return;
      setState(() {
        _segmentos = filas;
        _cargando = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _segmentos = const [];
        _cargando = false;
        _error = 'No se pudieron cargar los segmentos: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        title: const Text('Segmentos'),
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
                  title: 'Segmentos',
                  subtitle: 'Agrupa clientes por criterios para tus campañas',
                  actions: [
                    OutlinedButton.icon(
                      onPressed: _cargando ? null : _cargar,
                      icon: const Icon(Icons.refresh, size: 18),
                      label: const Text('Actualizar'),
                    ),
                    FilledButton.icon(
                      onPressed: () => _abrirFormulario(),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Nuevo segmento'),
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
                  title: 'Segmentos',
                  subtitle: '${_segmentos.length} definidos',
                  child: _cargando
                      ? const Padding(
                          padding: EdgeInsets.symmetric(vertical: 24),
                          child: Center(child: CircularProgressIndicator()),
                        )
                      : _segmentos.isEmpty
                          ? const EstadoVacio(
                              icon: Icons.groups_outlined,
                              title: 'Sin segmentos todavía',
                              message:
                                  'Crea el primero para agrupar clientes por sus criterios.',
                            )
                          : Column(
                              children: [
                                for (var i = 0; i < _segmentos.length; i++) ...[
                                  if (i > 0) const Divider(height: 1),
                                  _FilaSegmento(
                                    datos: _segmentos[i],
                                    onEditar: () =>
                                        _abrirFormulario(datos: _segmentos[i]),
                                    onEliminar: () =>
                                        _eliminar(_segmentos[i]),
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
    final conCriterios = _segmentos.where((s) {
      final criterios = s['criterios'];
      return criterios is Map && criterios.isNotEmpty;
    }).length;
    final sinEvaluar =
        _segmentos.where((s) => s['total_clientes'] == null).length;

    final tarjetas = [
      KpiCard(
        label: 'Segmentos',
        value: _segmentos.length.toString(),
        note: 'Definidos en la tienda',
        accent: AppColors.primary,
        icon: Icons.groups_outlined,
      ),
      KpiCard(
        label: 'Con criterios',
        value: conCriterios.toString(),
        note: 'Tienen reglas guardadas',
        accent: AppColors.success,
        icon: Icons.rule_outlined,
      ),
      KpiCard(
        label: 'Sin evaluar',
        value: sinEvaluar.toString(),
        note: 'Conteo de clientes pendiente',
        accent: AppColors.warning,
        icon: Icons.pending_outlined,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final columnas = constraints.maxWidth >= 760 ? 3 : 1;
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

  Future<void> _abrirFormulario({Map<String, dynamic>? datos}) async {
    final nombre = TextEditingController(
      text: (datos?['nombre'] ?? '').toString(),
    );
    final descripcion = TextEditingController(
      text: (datos?['descripcion'] ?? '').toString(),
    );

    final guardar = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(datos == null ? 'Nuevo segmento' : 'Editar segmento'),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nombre,
                decoration: const InputDecoration(labelText: 'Nombre'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: descripcion,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(labelText: 'Descripción'),
              ),
              if (datos != null) ...[
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Criterios actuales: ${_criteriosTexto(datos['criterios'])}',
                    style: const TextStyle(
                        fontSize: 11, color: AppColors.textSecondary),
                  ),
                ),
              ],
              const SizedBox(height: 8),
              const Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'El constructor de criterios llegará con el evaluador; '
                  'por ahora el segmento se guarda sin reglas nuevas.',
                  style:
                      TextStyle(fontSize: 11, color: AppColors.textSecondary),
                ),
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
            child: const Text('Guardar'),
          ),
        ],
      ),
    );

    if (guardar != true) return;
    final textoNombre = nombre.text.trim();
    if (textoNombre.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('El nombre es obligatorio')),
      );
      return;
    }

    try {
      final criterios = datos?['criterios'];
      if (datos == null) {
        await _marketing.createSegment(
          storeId: _tiendaSeleccionada(),
          nombre: textoNombre,
          descripcion: descripcion.text.trim(),
          criterios: criterios is Map
              ? Map<String, dynamic>.from(criterios)
              : const {},
        );
      } else {
        await _marketing.updateSegment(
          id: (datos['id'] as num).toInt(),
          nombre: textoNombre,
          descripcion: descripcion.text.trim(),
          criterios: criterios is Map
              ? Map<String, dynamic>.from(criterios)
              : const {},
        );
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Segmento guardado')),
      );
      await _cargar();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo guardar: $e')),
      );
    }
  }

  Future<void> _eliminar(Map<String, dynamic> datos) async {
    final confirmar = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Eliminar segmento'),
        content: Text(
          '¿Eliminar "${datos['nombre']}"? Las campañas que lo usen dejarán '
          'de tener segmento.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (confirmar != true) return;

    try {
      await _marketing.deleteSegment((datos['id'] as num).toInt());
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Segmento eliminado')),
      );
      await _cargar();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo eliminar: $e')),
      );
    }
  }

  int _tiendaSeleccionada() {
    final id = StoreSelectorService().getSelectedStoreId();
    if (id == null) throw StateError('No hay tienda seleccionada');
    return id;
  }
}

class _FilaSegmento extends StatelessWidget {
  const _FilaSegmento({
    required this.datos,
    required this.onEditar,
    required this.onEliminar,
  });

  final Map<String, dynamic> datos;
  final VoidCallback onEditar;
  final VoidCallback onEliminar;

  @override
  Widget build(BuildContext context) {
    final creado = DateTime.tryParse('${datos['created_at'] ?? ''}');
    final clientes = datos['total_clientes'];

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Icon(Icons.groups_outlined,
                size: 17, color: AppColors.primary),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (datos['nombre'] ?? 'Segmento').toString(),
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF1F2937),
                  ),
                ),
                if ((datos['descripcion'] ?? '').toString().isNotEmpty)
                  Text(
                    datos['descripcion'].toString(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 12, color: Color(0xFF6B7280)),
                  ),
                const SizedBox(height: 2),
                Text(
                  [
                    'Criterios: ${_criteriosTexto(datos['criterios'])}',
                    'Clientes: ${clientes == null ? '—' : clientes}',
                    if (creado != null)
                      'Creado: ${DateFormat('dd/MM/yyyy').format(creado.toLocal())}',
                  ].join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 11, color: Color(0xFF9CA3AF)),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Editar',
            onPressed: onEditar,
            icon: const Icon(Icons.edit_outlined, size: 18),
          ),
          IconButton(
            tooltip: 'Eliminar',
            onPressed: onEliminar,
            icon: const Icon(Icons.delete_outline, size: 18),
          ),
        ],
      ),
    );
  }
}

String _criteriosTexto(dynamic criterios) {
  if (criterios is Map && criterios.isNotEmpty) {
    return criterios.entries
        .map((e) => '${e.key}: ${e.value}')
        .join(', ');
  }
  if (criterios is List && criterios.isNotEmpty) {
    return criterios.join(', ');
  }
  return 'ninguno';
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
