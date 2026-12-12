import 'package:flutter/material.dart';

import '../../services/admin_inventory_service.dart';
import '../../services/auto_sync_service.dart';
import '../../services/offline_database_service.dart';
import '../../theme/ventiq_home_theme.dart';

/// Cola e historial local de operaciones Admin Lite (offline-first).
class AdminPendingOpsScreen extends StatefulWidget {
  const AdminPendingOpsScreen({super.key, this.database});

  /// Inyectable en pruebas; en la app se usa el singleton.
  final OfflineDatabaseService? database;

  @override
  State<AdminPendingOpsScreen> createState() => _AdminPendingOpsScreenState();
}

class _AdminPendingOpsScreenState extends State<AdminPendingOpsScreen> {
  OfflineDatabaseService get _db =>
      widget.database ?? OfflineDatabaseService();

  List<Map<String, dynamic>> _ops = [];
  bool _loading = true;
  bool _syncing = false;
  int _pendingCount = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    // Las operaciones de tipos retirados (p. ej. `tpv_price_upsert`) no se
    // borran ni se reintentan: pasan a descartadas con su motivo.
    await _db.descartarOperacionesRetiradas();
    final history = await _db.getAdminOpsHistory(limit: 150);
    final pending = await _db.countPendingAdminOps();
    if (!mounted) return;
    setState(() {
      _ops = history;
      _pendingCount = pending;
      _loading = false;
    });
  }

  Future<void> _syncNow() async {
    setState(() => _syncing = true);
    try {
      final antes = await _db.countPendingAdminOps();
      final result = await AutoSyncService().subirPendientes(
        modulos: {SyncModule.uploadAdminOps},
      );
      if (!result.success && result.errors.isNotEmpty) {
        throw Exception(result.errors.join('; '));
      }
      final n = antes - await _db.countPendingAdminOps();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            n > 0
                ? 'Sincronizadas $n operación(es)'
                : 'No hay operaciones pendientes o sin red/sesión',
          ),
          backgroundColor: n > 0 ? Colors.green : Colors.orange,
        ),
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error: $e'), backgroundColor: Colors.red),
      );
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  String _typeLabel(String? type) {
    switch (type) {
      case AdminOpType.priceUpdate:
        return 'Precio';
      case AdminOpType.stockAdjustment:
        return 'Ajuste';
      case AdminOpType.reception:
        return 'Recepción';
      case AdminOpType.productCreate:
        return 'Alta producto';
      case AdminOpType.extraction:
        return 'Extracción';
      case AdminOpType.transfer:
        return 'Transferencia';
      case AdminOpType.saleByAgreement:
        return 'Venta acuerdo';
      case AdminOpType.priceListSave:
        return 'Lista de precios';
      case AdminOpType.priceListItemsSave:
        return 'Precios de lista';
      case AdminOpType.priceListAddCategory:
        return 'Lista por categoría';
      case AdminOpType.priceListAdjustPercent:
        return 'Ajuste % de lista';
      case AdminOpType.priceListAssignTpv:
        return 'Asignar lista a TPV';
      case AdminOpType.tpvCreate:
        return 'Alta TPV';
      case AdminOpType.tpvUpdate:
        return 'Editar TPV';
      case AdminOpType.vendorAssignTpv:
        return 'Asignar TPV';
      case AdminOpType.vendorUpdateFlags:
        return 'Flags vendedor';
      default:
        if (type == OfflineDatabaseService.opTpvPriceRetirada) {
          return 'Precio TPV (retirado)';
        }
        return type ?? 'Op';
    }
  }

  IconData _typeIcon(String? type) {
    switch (type) {
      case AdminOpType.priceUpdate:
        return Icons.sell_outlined;
      case AdminOpType.stockAdjustment:
        return Icons.tune;
      case AdminOpType.reception:
        return Icons.move_to_inbox;
      case AdminOpType.productCreate:
        return Icons.add_box_outlined;
      case AdminOpType.extraction:
        return Icons.outbox;
      case AdminOpType.transfer:
        return Icons.swap_horiz;
      case AdminOpType.saleByAgreement:
        return Icons.handshake_outlined;
      case AdminOpType.priceListSave:
        return Icons.playlist_add;
      case AdminOpType.priceListItemsSave:
        return Icons.price_change_outlined;
      case AdminOpType.priceListAddCategory:
        return Icons.category_outlined;
      case AdminOpType.priceListAdjustPercent:
        return Icons.percent;
      case AdminOpType.priceListAssignTpv:
        return Icons.point_of_sale;
      case AdminOpType.tpvCreate:
      case AdminOpType.tpvUpdate:
        return Icons.storefront_outlined;
      case AdminOpType.vendorAssignTpv:
      case AdminOpType.vendorUpdateFlags:
        return Icons.person_outline;
      default:
        return Icons.pending_actions;
    }
  }

  String _summary(Map<String, dynamic> op) {
    final payload = op['payload'];
    if (payload is! Map) return '';
    final map = Map<String, dynamic>.from(payload);
    final type = op['op_type']?.toString();
    switch (type) {
      case AdminOpType.priceUpdate:
        return 'Producto #${map['id_producto']} · venta ${map['precio_venta_cup'] ?? '-'}';
      case AdminOpType.stockAdjustment:
        return 'Producto #${map['id_producto']} · ${map['cantidad_anterior']} → ${map['cantidad_nueva']}';
      case AdminOpType.reception:
        final prods = map['productos'];
        final n = prods is List ? prods.length : 0;
        return '$n producto(s) · ${map['entregado_por'] ?? ''}';
      case AdminOpType.productCreate:
        return '${map['denominacion'] ?? ''} · ${map['precio_venta_cup'] ?? ''} CUP';
      case AdminOpType.extraction:
        final prods = map['productos'];
        final n = prods is List ? prods.length : 0;
        return '$n producto(s) · motivo ${map['id_motivo_operacion'] ?? '-'}';
      case AdminOpType.transfer:
        final prods = map['productos'];
        final n = prods is List ? prods.length : 0;
        return '$n producto(s) · ${map['id_layout_origen']} → ${map['id_layout_destino']}';
      case AdminOpType.saleByAgreement:
        final prods = map['productos'];
        final n = prods is List ? prods.length : 0;
        return '$n producto(s) · \$${map['monto_total'] ?? 0} · ${map['cliente'] ?? ''}';
      case AdminOpType.priceListSave:
        return '${map['nombre'] ?? 'Lista'} · '
            '${map['es_activa'] == false ? 'inactiva' : 'activa'}';
      case AdminOpType.priceListItemsSave:
        final items = map['items'];
        final n = items is List ? items.length : 0;
        return '$n producto(s) · lista ${map['id_lista']}';
      case AdminOpType.priceListAddCategory:
        return 'categoría ${map['id_categoria']} · '
            '${(map['local_items'] as List?)?.length ?? 0} producto(s)';
      case AdminOpType.priceListAdjustPercent:
        return '${map['porcentaje']}% · '
            '${(map['local_items'] as List?)?.length ?? 0} producto(s)';
      case AdminOpType.priceListAssignTpv:
        final tpvs = map['ids_tpv'];
        final n = tpvs is List ? tpvs.length : 0;
        return '$n TPV · lista ${map['id_lista']}';
      case AdminOpType.tpvCreate:
        return '${map['denominacion'] ?? ''} · almacén ${map['id_almacen']}';
      case AdminOpType.tpvUpdate:
        return 'TPV #${map['id']} · ${map['denominacion'] ?? ''}';
      case AdminOpType.vendorAssignTpv:
        return 'Vend #${map['id_vendedor']} → TPV ${map['id_tpv']}';
      case AdminOpType.vendorUpdateFlags:
        return 'Vend #${map['id_vendedor']} · customizar=${map['permitir_customizar_precio_venta']}';
      default:
        return map.keys.take(3).join(', ');
    }
  }

  Future<void> _deleteOp(Map<String, dynamic> op) async {
    final uuid = op['client_uuid']?.toString();
    if (uuid == null || uuid.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (context) => AlertDialog(
            title: const Text('Eliminar operación'),
            content: const Text(
              '¿Seguro que quieres eliminar esta operación local? '
              'No se sincronizará.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancelar'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(context, true),
                style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
                child: const Text('Eliminar'),
              ),
            ],
          ),
    );
    if (confirmed != true) return;
    await _db.deleteAdminOp(uuid);
    if (!mounted) return;
    await _load();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Operación eliminada'),
        backgroundColor: Colors.red,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
        top: false,
        child: Scaffold(
      appBar: AppBar(
        title: const Text('Ops / movimientos'),
        backgroundColor: VentiqHomeTheme.primary,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Sincronizar pendientes',
            onPressed: _syncing ? null : _syncNow,
            icon:
                _syncing
                    ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                    : const Icon(Icons.cloud_upload_outlined),
          ),
          IconButton(
            tooltip: 'Actualizar',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body:
          _loading
              ? const Center(child: CircularProgressIndicator())
              : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Material(
                    color:
                        _pendingCount > 0
                            ? VentiqHomeTheme.warning.withValues(alpha: 0.08)
                            : Colors.green.shade50,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      child: Text(
                        _pendingCount > 0
                            ? '$_pendingCount operación(es) pendiente(s) de sync'
                            : 'Sin pendientes — historial local reciente',
                        style: TextStyle(
                          color:
                              _pendingCount > 0
                                  ? Colors.orange.shade900
                                  : Colors.green.shade900,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child:
                        _ops.isEmpty
                            ? Center(
                              child: Text(
                                'Aún no hay operaciones admin en este dispositivo',
                                style: TextStyle(
                                  color: VentiqHomeTheme.textSecondary,
                                ),
                                textAlign: TextAlign.center,
                              ),
                            )
                            : ListView.separated(
                              itemCount: _ops.length,
                              separatorBuilder:
                                  (_, __) => const Divider(height: 1),
                              itemBuilder: (context, i) {
                                final op = _ops[i];
                                final synced =
                                    op['synced'] == true || op['synced'] == 1;
                                final descartada =
                                    op['discarded'] == true ||
                                    op['discarded'] == 1;
                                final rechazada =
                                    descartada &&
                                    op['discard_kind']?.toString() ==
                                        'rechazada';
                                final motivo =
                                    op['discard_reason']?.toString() ??
                                    '';
                                final err = op['last_error']?.toString();
                                final colorAvatar =
                                    descartada
                                        ? Colors.grey.shade200
                                        : synced
                                        ? Colors.green.shade50
                                        : (err != null && err.isNotEmpty
                                            ? Colors.red.shade50
                                            : VentiqHomeTheme.warning
                                                .withValues(alpha: 0.08));
                                final colorIcono =
                                    descartada
                                        ? (rechazada
                                            ? Colors.red.shade700
                                            : Colors.grey.shade700)
                                        : synced
                                        ? Colors.green.shade700
                                        : (err != null && err.isNotEmpty
                                            ? Colors.red.shade700
                                            : Colors.orange.shade800);
                                final etiqueta =
                                    descartada
                                        ? (rechazada
                                            ? 'Rechazada'
                                            : 'Descartada')
                                        : (synced ? 'OK' : 'Pendiente');
                                return ListTile(
                                  leading: CircleAvatar(
                                    backgroundColor: colorAvatar,
                                    child: Icon(
                                      _typeIcon(op['op_type']?.toString()),
                                      color: colorIcono,
                                    ),
                                  ),
                                  title: Text(
                                    _typeLabel(op['op_type']?.toString()),
                                  ),
                                  subtitle: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(_summary(op)),
                                      Text(
                                        op['created_at']?.toString() ?? '',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: VentiqHomeTheme.textSecondary,
                                        ),
                                      ),
                                      if (err != null && err.isNotEmpty)
                                        Text(
                                          err,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: Colors.red[700],
                                          ),
                                        ),
                                      // El motivo del descarte/rechazo es visible
                                      // y la operación no se reintenta.
                                      if (descartada && motivo.isNotEmpty)
                                        Text(
                                          motivo,
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color:
                                                rechazada
                                                    ? Colors.red[700]
                                                    : Colors.grey.shade800,
                                          ),
                                        ),
                                    ],
                                  ),
                                  isThreeLine: true,
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (!synced && !descartada)
                                        IconButton(
                                          icon: const Icon(
                                            Icons.delete_outline,
                                            color: Colors.red,
                                            size: 20,
                                          ),
                                          onPressed: () => _deleteOp(op),
                                        ),
                                      Text(
                                        etiqueta,
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color:
                                              descartada
                                                  ? (rechazada
                                                      ? Colors.red[700]
                                                      : Colors.grey[700])
                                                  : (synced
                                                      ? Colors.green[700]
                                                      : Colors.orange[800]),
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                  ),
                ],
              ),
    ));
  }
}
