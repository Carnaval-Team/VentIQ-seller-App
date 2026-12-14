import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../config/app_colors.dart';
import '../models/supplier.dart';
import '../services/interacciones_service.dart';
import '../services/supplier_service.dart';
import '../services/user_preferences_service.dart';
import '../widgets/admin_ui/admin_ui.dart';
import '../widgets/crm/crm_menu_widget.dart';
import '../widgets/store_selector_widget.dart';
import '../widgets/admin_navigation_chrome.dart';
import '../widgets/admin_drawer.dart';

/// Relaciones comerciales.
///
/// Antes: tres pestañas con listas literales ("Cliente Premium SA",
/// "Distribuidora Central", "Hace 2 días"), un `itemCount` fijo y una pestaña
/// "Oportunidades" que no tiene tabla. Ahora: proveedores reales y las últimas
/// interacciones reales. Sin oportunidades inventadas.
class CRMRelationshipsScreen extends StatefulWidget {
  const CRMRelationshipsScreen({super.key});

  @override
  State<CRMRelationshipsScreen> createState() => _CRMRelationshipsScreenState();
}

class _CRMRelationshipsScreenState extends State<CRMRelationshipsScreen> {
  final TextEditingController _busqueda = TextEditingController();

  bool _cargando = true;
  String? _error;
  List<Supplier> _proveedores = const [];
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
    var proveedores = <Supplier>[];
    var interacciones = <Map<String, dynamic>>[];

    try {
      proveedores = await SupplierService.getAllSuppliers();
    } catch (_) {
      fallos.add('proveedores');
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
      _proveedores = proveedores;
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
        title: const Text('Relaciones Comerciales'),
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
                  title: 'Relaciones comerciales',
                  subtitle: 'Proveedores de la tienda y últimas interacciones',
                  actions: [
                    SizedBox(
                      width: 240,
                      child: TextField(
                        controller: _busqueda,
                        onChanged: (_) => setState(() {}),
                        decoration: const InputDecoration(
                          isDense: true,
                          hintText: 'Buscar proveedor',
                          prefixIcon: Icon(Icons.search, size: 18),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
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
                LayoutBuilder(
                  builder: (context, constraints) {
                    final dos = constraints.maxWidth >= 900;
                    final izquierda = _panelProveedores();
                    final derecha = _panelInteracciones();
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
                        Expanded(flex: 3, child: izquierda),
                        const SizedBox(width: 16),
                        Expanded(flex: 2, child: derecha),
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

  Widget _panelProveedores() {
    final filtro = _busqueda.text.trim().toLowerCase();
    final visibles = filtro.isEmpty
        ? _proveedores
        : _proveedores
            .where((p) => p.denominacion.toLowerCase().contains(filtro))
            .toList(growable: false);

    return PanelSeccion(
      title: 'Proveedores',
      subtitle: '${visibles.length} de ${_proveedores.length}',
      child: _cargando
          ? const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Center(child: CircularProgressIndicator()),
            )
          : visibles.isEmpty
              ? const EstadoVacio(
                  compact: true,
                  icon: Icons.local_shipping_outlined,
                  title: 'Sin proveedores',
                  message:
                      'Los proveedores se crean en Compras › Proveedores y aparecerán aquí.',
                )
              : Column(
                  children: [
                    for (var i = 0; i < visibles.length; i++) ...[
                      if (i > 0) const Divider(height: 1),
                      _FilaProveedor(proveedor: visibles[i]),
                    ],
                  ],
                ),
    );
  }

  Widget _panelInteracciones() {
    return PanelSeccion(
      title: 'Interacciones',
      subtitle: 'Últimas valoraciones de clientes',
      child: _interacciones.isEmpty
          ? const EstadoVacio(
              compact: true,
              icon: Icons.forum_outlined,
              title: 'Sin interacciones',
              message: 'No hay valoraciones recientes de la tienda.',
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

class _FilaProveedor extends StatelessWidget {
  const _FilaProveedor({required this.proveedor});

  final Supplier proveedor;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: (proveedor.isActive
                      ? AppColors.success
                      : AppColors.textSecondary)
                  .withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              Icons.local_shipping_outlined,
              size: 16,
              color:
                  proveedor.isActive ? AppColors.success : AppColors.textSecondary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  proveedor.denominacion,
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
                    if (proveedor.skuCodigo.isNotEmpty) proveedor.skuCodigo,
                    if ((proveedor.direccion ?? '').isNotEmpty)
                      proveedor.direccion!,
                    if (proveedor.leadTime != null)
                      '${proveedor.leadTime} días de entrega',
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 11, color: Color(0xFF9CA3AF)),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: (proveedor.isActive
                      ? AppColors.success
                      : AppColors.textSecondary)
                  .withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              proveedor.isActive ? 'Activo' : 'Inactivo',
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                color: proveedor.isActive
                    ? AppColors.success
                    : AppColors.textSecondary,
              ),
            ),
          ),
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
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                rating == null ? '—' : '${rating.toStringAsFixed(1)} ★',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: AppColors.warning,
                ),
              ),
              const Spacer(),
              if (fecha != null)
                Text(
                  DateFormat('dd/MM/yyyy').format(fecha.toLocal()),
                  style: const TextStyle(
                      fontSize: 11, color: Color(0xFF9CA3AF)),
                ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            comentario.isEmpty ? 'Sin comentario' : comentario,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12.5, color: Color(0xFF1F2937)),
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
