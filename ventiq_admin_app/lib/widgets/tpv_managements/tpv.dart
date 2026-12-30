import 'package:flutter/material.dart';
import '../../services/tpv_service.dart';
import '../../services/price_list_service.dart';
import '../../services/drawer_menu_service.dart';
import '../../models/price_list.dart';
import '../../config/app_colors.dart';
import '../../screens/price_lists/price_lists_screen.dart';
import '../../screens/price_lists/price_list_editor_screen.dart';
import '../../screens/servicentro_management_screen.dart';
import 'tpv_details.dart';
import '../../utils/navigation_guard.dart';

/// Widget principal para la lista de TPVs
/// Responsabilidades:
/// - Cargar y mostrar TPVs
/// - Filtrar por búsqueda
/// - Mostrar estadísticas
/// - Delegar acciones a TpvDetails
class TpvListWidget extends StatefulWidget {
  final String searchQuery;
  final VoidCallback onRefresh;

  const TpvListWidget({
    Key? key,
    required this.searchQuery,
    required this.onRefresh,
  }) : super(key: key);

  @override
  State<TpvListWidget> createState() => _TpvListWidgetState();
}

class _TpvListWidgetState extends State<TpvListWidget> {
  List<Map<String, dynamic>> _tpvs = [];
  bool _isLoading = true;

  /// Lista de precios asignada a cada TPV (`fn_lista_precio_listar` invertido).
  /// Un TPV sin entrada aquí no tiene lista y vende con el precio general.
  Map<int, TpvPriceAssignment> _asignaciones = const {};
  String? _errorAsignaciones;

  bool _canEditTpv = false;
  bool _canDeleteTpv = false;

  @override
  void initState() {
    super.initState();
    _loadPermissions();
    _loadTpvs();
  }

  Future<void> _loadPermissions() async {
    final permissions = await Future.wait([
      NavigationGuard.canPerformAction('tpv.edit'),
      NavigationGuard.canPerformAction('tpv.delete'),
    ]);

    if (!mounted) return;
    setState(() {
      _canEditTpv = permissions[0];
      _canDeleteTpv = permissions[1];
    });
  }

  @override
  void didUpdateWidget(TpvListWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.searchQuery != widget.searchQuery) {
      setState(() {}); // Refrescar filtrado
    }
  }

  Future<void> _loadTpvs() async {
    setState(() => _isLoading = true);
    try {
      final tpvs = await TpvService.getTpvsByStore();
      // La lista asignada es información complementaria: si falla la lectura
      // se avisa en la ficha, no se supone «sin lista».
      Map<int, TpvPriceAssignment> asignaciones = const {};
      String? errorAsignaciones;
      try {
        final resumen = await PriceListService.listar();
        asignaciones = {
          for (final asignada in resumen.tpvs) asignada.idTpv: asignada,
        };
      } on PriceListException catch (error) {
        errorAsignaciones = error.mensaje;
      } catch (_) {
        errorAsignaciones = 'No se pudo leer la lista de precios del TPV';
      }
      if (mounted) {
        setState(() {
          _tpvs = tpvs;
          _asignaciones = asignaciones;
          _errorAsignaciones = errorAsignaciones;
          _isLoading = false;
        });
      }
    } catch (e) {
      print('❌ Error cargando TPVs: $e');
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  List<Map<String, dynamic>> get _filteredTpvs {
    if (widget.searchQuery.isEmpty) return _tpvs;
    return _tpvs.where((tpv) {
      final denominacion = tpv['denominacion']?.toString().toLowerCase() ?? '';
      final query = widget.searchQuery.toLowerCase();
      return denominacion.contains(query);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    return Column(
      children: [_buildStatsCard(), Expanded(child: _buildTpvsList())],
    );
  }

  Widget _buildStatsCard() {
    final totalTpvs = _tpvs.length;
    final tpvsConVendedor =
        _tpvs.where((t) {
          try {
            final vendedores = t['vendedor'] as List<dynamic>?;
            return vendedores != null && vendedores.isNotEmpty;
          } catch (e) {
            return false;
          }
        }).length;

    return Container(
      margin: const EdgeInsets.all(16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [AppColors.primary, AppColors.primary.withOpacity(0.8)],
        ),
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: AppColors.primary.withOpacity(0.3),
            blurRadius: 8,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: [
          _buildStatItem(
            'Total TPVs',
            totalTpvs.toString(),
            Icons.point_of_sale,
          ),
          _buildStatItem(
            'Con Vendedor',
            tpvsConVendedor.toString(),
            Icons.person,
          ),
          _buildStatItem(
            'Disponibles',
            (totalTpvs - tpvsConVendedor).toString(),
            Icons.check_circle,
          ),
        ],
      ),
    );
  }

  Widget _buildStatItem(String label, String value, IconData icon) {
    return Column(
      children: [
        Icon(icon, color: Colors.white, size: 32),
        const SizedBox(height: 8),
        Text(
          value,
          style: const TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.bold,
            color: Colors.white,
          ),
        ),
        Text(
          label,
          style: const TextStyle(fontSize: 12, color: Colors.white70),
        ),
      ],
    );
  }

  Widget _buildTpvsList() {
    final filteredTpvs = _filteredTpvs;

    if (filteredTpvs.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.point_of_sale, size: 64, color: Colors.grey[400]),
            const SizedBox(height: 16),
            Text(
              widget.searchQuery.isEmpty
                  ? 'No hay TPVs registrados'
                  : 'No se encontraron TPVs',
              style: TextStyle(fontSize: 16, color: Colors.grey[600]),
            ),
          ],
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      itemCount: filteredTpvs.length,
      itemBuilder: (context, index) => _buildTpvCard(filteredTpvs[index]),
    );
  }

  Widget _buildTpvCard(Map<String, dynamic> tpv) {
    final vendedores = tpv['vendedor'] as List<dynamic>? ?? [];
    final hasVendedor = vendedores.isNotEmpty;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(Icons.point_of_sale, color: AppColors.primary),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        tpv['denominacion'] ?? 'Sin nombre',
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      if (tpv['descripcion'] != null)
                        Text(
                          tpv['descripcion'],
                          style: TextStyle(
                            color: Colors.grey[600],
                            fontSize: 13,
                          ),
                        ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  onSelected: (value) => _handleTpvAction(value, tpv),
                  itemBuilder:
                      (context) => [
                        if (_canEditTpv)
                          const PopupMenuItem(
                            value: 'cxc',
                            child: Row(
                              children: [
                                Icon(Icons.account_balance_wallet_outlined, size: 20),
                                SizedBox(width: 8),
                                Text('Configurar CxC'),
                              ],
                            ),
                          ),
                        if (_canEditTpv)
                          const PopupMenuItem(
                            value: 'cxc_inbox',
                            child: Row(
                              children: [
                                Icon(Icons.pending_actions_outlined, size: 20),
                                SizedBox(width: 8),
                                Text('Ver solicitudes pendientes'),
                              ],
                            ),
                          ),
                        if (_canEditTpv)
                          const PopupMenuItem(
                            value: 'edit',
                            child: Row(
                              children: [
                                Icon(Icons.edit, size: 20),
                                SizedBox(width: 8),
                                Text('Editar'),
                              ],
                            ),
                          ),
                        if (DrawerMenuService.visible('/price-lists'))
                          PopupMenuItem(
                            value: 'pricelist',
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.price_change_outlined,
                                  size: 20,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  _asignaciones[_idTpvDe(tpv)] == null
                                      ? 'Asignar lista de precios'
                                      : 'Abrir lista de precios',
                                ),
                              ],
                            ),
                          ),
                        const PopupMenuItem(
                          value: 'servicentro',
                          child: Row(
                            children: [
                              Icon(Icons.local_gas_station, size: 20),
                              SizedBox(width: 8),
                              Text('Servicentro'),
                            ],
                          ),
                        ),
                        const PopupMenuItem(
                          value: 'stats',
                          child: Row(
                            children: [
                              Icon(Icons.analytics, size: 20),
                              SizedBox(width: 8),
                              Text('Estadísticas'),
                            ],
                          ),
                        ),
                        if (_canDeleteTpv)
                          const PopupMenuItem(
                            value: 'delete',
                            child: Row(
                              children: [
                                Icon(Icons.delete, size: 20, color: Colors.red),
                                SizedBox(width: 8),
                                Text(
                                  'Eliminar',
                                  style: TextStyle(color: Colors.red),
                                ),
                              ],
                            ),
                          ),
                      ],
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _buildInfoChip('ID: ${tpv['id']}', Icons.tag),
                if (tpv['almacen'] != null)
                  _buildInfoChip(
                    'Almacén: ${tpv['almacen']['denominacion'] ?? 'Sin nombre'}',
                    Icons.warehouse,
                    color: AppColors.info,
                  ),
                _buildInfoChipLista(_idTpvDe(tpv)),
                _buildInfoChip(
                  hasVendedor
                      ? '${vendedores.length} Vendedor(es)'
                      : 'Sin vendedor',
                  hasVendedor ? Icons.person : Icons.person_off,
                  color: hasVendedor ? AppColors.success : Colors.orange,
                ),
              ],
            ),
            if (hasVendedor) ...[
              const SizedBox(height: 12),
              const Divider(),
              const SizedBox(height: 8),
              ...vendedores.map((vendedor) {
                final trabajador =
                    vendedor['trabajador'] as Map<String, dynamic>?;
                if (trabajador != null) {
                  final email = trabajador['user_mail'] as String?;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.person, size: 16, color: AppColors.info),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '${trabajador['nombres']} ${trabajador['apellidos'] ?? ''}',
                                style: TextStyle(
                                  color: AppColors.info,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (email != null && email.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(left: 24, top: 2),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.email_outlined,
                                  size: 13,
                                  color: Colors.grey[600],
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    email,
                                    style: TextStyle(
                                      color: Colors.grey[700],
                                      fontSize: 12,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  );
                }
                return const SizedBox.shrink();
              }).toList(),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildInfoChip(String label, IconData icon, {Color? color}) {
    final chipColor = color ?? AppColors.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: chipColor.withOpacity(0.1),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: chipColor),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              color: chipColor,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  int _idTpvDe(Map<String, dynamic> tpv) {
    final id = tpv['id'];
    if (id is int) return id;
    return int.tryParse('$id') ?? 0;
  }

  /// Ficha del TPV: la lista de precios asignada (plan §4.1.1).
  ///
  /// Si la lectura de listas falló se dice «no disponible» en vez de «sin
  /// lista»: un error no puede parecer un dato.
  Widget _buildInfoChipLista(int idTpv) {
    if (_errorAsignaciones != null) {
      return _buildInfoChip(
        'Lista no disponible',
        Icons.help_outline,
        color: Colors.orange,
      );
    }
    final asignada = _asignaciones[idTpv];
    if (asignada == null) {
      return _buildInfoChip(
        'Sin lista de precios',
        Icons.price_change_outlined,
        color: Colors.grey,
      );
    }
    return _buildInfoChip(
      'Lista: ${asignada.listaNombre ?? 'sin nombre'}'
      '${asignada.listaActiva ? '' : ' (inactiva)'}',
      Icons.price_change_outlined,
      color: asignada.listaActiva ? AppColors.success : Colors.grey,
    );
  }

  Future<void> _abrirListaDePrecios(Map<String, dynamic> tpv) async {
    final idLista = _asignaciones[_idTpvDe(tpv)]?.idLista;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => idLista == null
            ? const PriceListsScreen()
            : PriceListEditorScreen(idLista: idLista),
      ),
    );
    // La lista pudo asignarse o cambiar desde la otra pantalla.
    await _loadTpvs();
  }

  Future<void> _handleTpvAction(String action, Map<String, dynamic> tpv) async {
    switch (action) {
      case 'cxc_inbox':
        NavigationGuard.navigateWithPermission(
          context,
          '/cuentas-por-cobrar',
        );
        break;
      case 'cxc':
        if (!_canEditTpv) {
          NavigationGuard.showActionDeniedMessage(context, 'Configurar CxC');
          return;
        }
        TpvDetailsDialog.showCxcDialog(
          context: context,
          tpv: tpv,
          onSuccess: () {
            _loadTpvs();
            widget.onRefresh();
          },
        );
        break;
      case 'edit':
        if (!_canEditTpv) {
          NavigationGuard.showActionDeniedMessage(context, 'Editar TPV');
          return;
        }
        TpvDetailsDialog.showEditDialog(
          context: context,
          tpv: tpv,
          onSuccess: () {
            _loadTpvs();
            widget.onRefresh();
          },
        );
        break;
      case 'pricelist':
        if (!DrawerMenuService.visible('/price-lists')) {
          NavigationGuard.showActionDeniedMessage(
            context,
            'Gestionar listas de precios',
          );
          return;
        }
        await _abrirListaDePrecios(tpv);
        break;
      case 'servicentro':
        final idTpv =
            tpv['id'] is int ? tpv['id'] as int : int.parse(tpv['id'].toString());
        Navigator.push(
          context,
          MaterialPageRoute(
            builder:
                (context) => ServicentroManagementScreen(
                  idTpv: idTpv,
                  tpvNombre: tpv['denominacion']?.toString(),
                ),
          ),
        );
        break;
      case 'stats':
        TpvDetailsDialog.showStatsDialog(context: context, tpv: tpv);
        break;
      case 'delete':
        if (!_canDeleteTpv) {
          NavigationGuard.showActionDeniedMessage(context, 'Eliminar TPV');
          return;
        }
        TpvDetailsDialog.showDeleteConfirmation(
          context: context,
          tpv: tpv,
          onSuccess: () {
            _loadTpvs();
            widget.onRefresh();
          },
        );
        break;
    }
  }
}
