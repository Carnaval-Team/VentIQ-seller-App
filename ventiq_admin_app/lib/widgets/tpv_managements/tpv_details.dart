import 'package:flutter/material.dart';
import '../../services/cxc_service.dart';
import '../../services/tpv_service.dart';
import '../../config/app_colors.dart';

/// Clase con métodos estáticos para diálogos de TPV
/// Responsabilidades:
/// - Diálogo de edición
/// - Diálogo de estadísticas
/// - Diálogo de confirmación de eliminación
class TpvDetailsDialog {
  /// Muestra diálogo para editar TPV (nombre y almacén).
  static void showEditDialog({
    required BuildContext context,
    required Map<String, dynamic> tpv,
    required VoidCallback onSuccess,
  }) {
    final denominacionController =
        TextEditingController(text: tpv['denominacion']?.toString() ?? '');
    final idActual = () {
      final directo = tpv['id_almacen'];
      if (directo is num) return directo.toInt();
      final anidado = tpv['almacen'];
      if (anidado is Map && anidado['id'] is num) {
        return (anidado['id'] as num).toInt();
      }
      return null;
    }();
    int? selectedAlmacenId = idActual;

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.edit, color: AppColors.primary),
              SizedBox(width: 8),
              Text('Editar TPV'),
            ],
          ),
          content: SizedBox(
            width: double.maxFinite,
            child: FutureBuilder<List<Map<String, dynamic>>>(
              future: TpvService.getAlmacenesByStore(),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const SizedBox(
                    height: 80,
                    child: Center(
                      child: CircularProgressIndicator(color: AppColors.primary),
                    ),
                  );
                }
                if (snapshot.hasError) {
                  return Text('Error: ${snapshot.error}');
                }
                final almacenes = snapshot.data ?? [];
                final ids = {
                  for (final a in almacenes)
                    if (a['id'] is num) (a['id'] as num).toInt(),
                };
                final valorDropdown =
                    selectedAlmacenId != null && ids.contains(selectedAlmacenId)
                        ? selectedAlmacenId
                        : null;

                return SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextField(
                        controller: denominacionController,
                        decoration: const InputDecoration(
                          labelText: 'Denominación *',
                          border: OutlineInputBorder(),
                          prefixIcon: Icon(Icons.point_of_sale),
                        ),
                        onChanged: (_) => setState(() {}),
                      ),
                      const SizedBox(height: 16),
                      const Text(
                        'Almacén *',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(height: 8),
                      if (almacenes.isEmpty)
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: Colors.orange.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: Colors.orange.withValues(alpha: 0.3),
                            ),
                          ),
                          child: const Row(
                            children: [
                              Icon(Icons.warning_amber, color: Colors.orange),
                              SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  'No hay almacenes disponibles',
                                  style: TextStyle(fontSize: 14),
                                ),
                              ),
                            ],
                          ),
                        )
                      else
                        DropdownButtonFormField<int>(
                          value: valorDropdown,
                          decoration: const InputDecoration(
                            border: OutlineInputBorder(),
                            prefixIcon: Icon(Icons.warehouse_outlined),
                          ),
                          hint: const Text('Seleccione un almacén'),
                          items: [
                            for (final almacen in almacenes)
                              DropdownMenuItem<int>(
                                value: (almacen['id'] as num).toInt(),
                                child: Text(
                                  almacen['denominacion']?.toString() ??
                                      'Sin nombre',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: (id) {
                            setState(() => selectedAlmacenId = id);
                          },
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancelar'),
            ),
            ElevatedButton(
              onPressed: denominacionController.text.trim().isEmpty ||
                      selectedAlmacenId == null
                  ? null
                  : () async {
                      final success = await TpvService.updateTpv(
                        id: tpv['id'] is int
                            ? tpv['id'] as int
                            : int.parse(tpv['id'].toString()),
                        denominacion: denominacionController.text.trim(),
                        idAlmacen: selectedAlmacenId!,
                      );
                      if (!context.mounted) return;
                      Navigator.pop(context);
                      if (success) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('TPV actualizado exitosamente'),
                            backgroundColor: Colors.green,
                          ),
                        );
                        onSuccess();
                      } else {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Error al actualizar TPV'),
                            backgroundColor: Colors.red,
                          ),
                        );
                      }
                    },
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
              ),
              child: const Text('Guardar'),
            ),
          ],
        ),
      ),
    );
  }

  /// Habilita solicitudes de CxC y la llave maestra de este TPV.
  static void showCxcDialog({
    required BuildContext context,
    required Map<String, dynamic> tpv,
    required VoidCallback onSuccess,
  }) {
    final idTpv =
        tpv['id'] is int ? tpv['id'] as int : int.parse(tpv['id'].toString());
    var puede = tpv['puede_crear_solicitud_cxc'] == true;
    final llaveController = TextEditingController();
    final tieneLlave = (tpv['llave_maestra_cxc']?.toString() ?? '').isNotEmpty;

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Text('Solicitudes de CxC'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Puede crear solicitudes de CxC'),
                value: puede,
                onChanged: (v) => setState(() => puede = v),
              ),
              Text(
                tieneLlave
                    ? 'Este TPV ya tiene llave maestra. Déjala vacía para conservarla.'
                    : 'Sin llave, el TPV no podrá crear CxC en modo offline.',
                style: const TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: llaveController,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Llave maestra CxC',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancelar'),
            ),
            ElevatedButton(
              onPressed: () async {
                try {
                  await CxcService.configurarTpvCxc(
                    idTpv: idTpv,
                    puede: puede,
                    llave: llaveController.text.trim().isEmpty
                        ? null
                        : llaveController.text.trim(),
                  );
                  if (!context.mounted) return;
                  Navigator.pop(context);
                  onSuccess();
                } catch (e) {
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('No se pudo guardar: $e')),
                  );
                }
              },
              child: const Text('Guardar'),
            ),
          ],
        ),
      ),
    );
  }

  /// Muestra diálogo con estadísticas del TPV
  static void showStatsDialog({
    required BuildContext context,
    required Map<String, dynamic> tpv,
  }) async {
    // Mostrar loading
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => const AlertDialog(
        title: Text('Cargando estadísticas...'),
        content: Center(
          heightFactor: 1,
          child: CircularProgressIndicator(),
        ),
      ),
    );

    try {
      final stats = await TpvService.getTpvStatistics(
        tpv['id'] is int ? tpv['id'] : int.parse(tpv['id'].toString()),
      );

      Navigator.pop(context); // Cerrar loading

      if (stats['error'] != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('No se pudieron cargar las estadísticas: ${stats['error']}'),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }

      showDialog(
        context: context,
        builder: (context) => AlertDialog(
          title: Row(
            children: [
              Icon(Icons.analytics, color: AppColors.info),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Estadísticas - ${tpv['denominacion']}',
                  style: const TextStyle(fontSize: 18),
                ),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildStatRow(
                context,
                'Lista de precios:',
                stats['tiene_lista'] == true
                    ? '${stats['lista_nombre'] ?? 'Sin nombre'}'
                    : 'Sin lista (precio general)',
                Icons.price_change_outlined,
                stats['tiene_lista'] == true
                    ? AppColors.success
                    : AppColors.textSecondary,
              ),
              const SizedBox(height: 8),
              _buildStatRow(
                context,
                'Productos en la lista:',
                '${stats['productos_lista'] ?? 0}',
                Icons.inventory,
                AppColors.primary,
              ),
              const SizedBox(height: 8),
              _buildStatRow(
                context,
                'Última venta:',
                stats['last_sale'] != null
                    ? DateTime.parse(stats['last_sale']).toString().split(' ')[0]
                    : 'Sin ventas',
                Icons.calendar_today,
                AppColors.info,
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cerrar'),
            ),
          ],
        ),
      );
    } catch (e) {
      Navigator.pop(context); // Cerrar loading
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Error cargando estadísticas: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  /// Muestra diálogo de confirmación para eliminar TPV
  static void showDeleteConfirmation({
    required BuildContext context,
    required Map<String, dynamic> tpv,
    required VoidCallback onSuccess,
  }) async {
    try {
      final tpvId = tpv['id'];
      if (tpvId == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Error: ID de TPV no válido'),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }

      // Validar si se puede eliminar
      final validation = await TpvService.validateTpvDeletion(
        tpvId is int ? tpvId : int.parse(tpvId.toString()),
      );

      if (!validation['can_delete']) {
        showDialog(
          context: context,
          builder: (context) => AlertDialog(
            title: Row(
              children: [
                Icon(Icons.warning, color: Colors.orange),
                const SizedBox(width: 8),
                const Text('No se puede eliminar'),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Este TPV no puede ser eliminado por las siguientes razones:',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                ...(validation['reasons'] as List<dynamic>? ?? [])
                    .map<Widget>(
                      (reason) => Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('• ', style: TextStyle(fontSize: 16)),
                            Expanded(child: Text(reason.toString())),
                          ],
                        ),
                      ),
                    )
                    .toList(),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Entendido'),
              ),
            ],
          ),
        );
        return;
      }

      // Mostrar confirmación de eliminación
      showDialog(
        context: context,
        builder: (context) => AlertDialog(
          title: Row(
            children: [
              Icon(Icons.warning, color: AppColors.error),
              const SizedBox(width: 8),
              const Text('Confirmar Eliminación'),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '¿Está seguro de eliminar el TPV "${tpv['denominacion']}"?',
                style: const TextStyle(fontSize: 16),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.red[50],
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.red[200]!),
                ),
                child: Row(
                  children: [
                    Icon(Icons.info_outline, color: Colors.red[700]),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Esta acción no se puede deshacer',
                        style: TextStyle(fontSize: 13),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancelar'),
            ),
            ElevatedButton(
              onPressed: () async {
                Navigator.pop(context);
                
                // Mostrar loading
                showDialog(
                  context: context,
                  barrierDismissible: false,
                  builder: (context) => const AlertDialog(
                    content: Row(
                      children: [
                        CircularProgressIndicator(),
                        SizedBox(width: 16),
                        Text('Eliminando TPV...'),
                      ],
                    ),
                  ),
                );

                final success = await TpvService.deleteTpv(
                  tpvId is int ? tpvId : int.parse(tpvId.toString()),
                );
                
                Navigator.pop(context); // Cerrar loading

                if (success) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('TPV eliminado exitosamente'),
                      backgroundColor: Colors.green,
                    ),
                  );
                  onSuccess();
                } else {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Error al eliminar TPV'),
                      backgroundColor: Colors.red,
                    ),
                  );
                }
              },
              style: ElevatedButton.styleFrom(backgroundColor: AppColors.error),
              child: const Text('Eliminar'),
            ),
          ],
        ),
      );
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Error: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  /// Widget auxiliar para mostrar una fila de estadística
  static Widget _buildStatRow(
    BuildContext context,
    String label,
    String value,
    IconData icon,
    Color color,
  ) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.grey[600],
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 16,
                    color: color,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}