import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../config/app_colors.dart';
import '../widgets/marketing_menu_widget.dart';
import '../widgets/store_selector_widget.dart';
import '../services/marketing_service.dart';
import '../services/store_selector_service.dart';
import '../widgets/admin_ui/admin_ui.dart';
import '../widgets/admin_navigation_chrome.dart';
import '../widgets/admin_drawer.dart';

class CampaignsScreen extends StatefulWidget {
  const CampaignsScreen({super.key});

  @override
  State<CampaignsScreen> createState() => _CampaignsScreenState();
}

class _CampaignsScreenState extends State<CampaignsScreen> {
  final MarketingService _marketingService = MarketingService();
  List<Map<String, dynamic>> _campaigns = [];
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadCampaigns();
  }

  Future<void> _loadCampaigns() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final campaigns = await _marketingService.listCampaigns();
      if (!mounted) return;
      setState(() {
        _campaigns = campaigns.map(_normalizar).toList(growable: false);
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _campaigns = const [];
        _isLoading = false;
        _error = 'No se pudieron cargar las campañas: $e';
      });
    }
  }

  /// La RPC devuelve `fecha_inicio`/`fecha_fin` como texto ISO y `estado` como
  /// 'activa'/'inactiva'. Se normaliza aquí para que la UI no tenga que saberlo.
  Map<String, dynamic> _normalizar(Map<String, dynamic> raw) {
    final estadoTexto = raw['estado']?.toString().toLowerCase();
    return {
      ...raw,
      'estado': estadoTexto == 'activa' || raw['estado'] == 1,
      'fecha_inicio': DateTime.tryParse('${raw['fecha_inicio'] ?? ''}'),
      'fecha_fin': DateTime.tryParse('${raw['fecha_fin'] ?? ''}'),
    };
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        title: const Text('Gestión de Campañas'),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        actions: const [
          const EndDrawerButton(),
          AppBarStoreSelectorWidget(),
          MarketingMenuWidget(),
        ],
      ),
      endDrawer: const AdminDrawer(),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _loadCampaigns,
              child: Column(
                children: [
                  _buildStatsCards(),
                  Expanded(
                    child: _buildCampaignsList(),
                  ),
                ],
              ),
            ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _showCreateCampaignDialog(),
        backgroundColor: AppColors.primary,
        child: const Icon(Icons.add, color: Colors.white),
      ),
    );
  }

  Widget _buildStatsCards() {
    final ahora = DateTime.now();
    final activas = _campaigns.where((c) => c['estado'] == true).length;
    final programadas = _campaigns.where((c) {
      final inicio = c['fecha_inicio'] as DateTime?;
      return c['estado'] == true && inicio != null && inicio.isAfter(ahora);
    }).length;
    final finalizadas = _campaigns.where((c) {
      final fin = c['fecha_fin'] as DateTime?;
      return fin != null && fin.isBefore(ahora);
    }).length;
    final presupuesto = _campaigns.fold<double>(
      0,
      (suma, c) => suma + ((c['presupuesto'] as num?)?.toDouble() ?? 0),
    );

    final tarjetas = [
      KpiCard(
        label: 'Total',
        value: _campaigns.length.toString(),
        note: 'Campañas creadas',
        accent: AppColors.primary,
        icon: Icons.campaign_outlined,
      ),
      KpiCard(
        label: 'Activas',
        value: activas.toString(),
        note: 'Vigentes hoy',
        accent: AppColors.success,
        icon: Icons.play_circle_outline,
      ),
      KpiCard(
        label: 'Programadas',
        value: programadas.toString(),
        note: 'Empiezan más adelante',
        accent: AppColors.info,
        icon: Icons.schedule_outlined,
      ),
      KpiCard(
        label: 'Finalizadas',
        value: finalizadas.toString(),
        note: 'Fecha fin pasada',
        accent: AppColors.textSecondary,
        icon: Icons.check_circle_outline,
      ),
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final columnas = constraints.maxWidth >= 900 ? 4 : 2;
              final ancho =
                  (constraints.maxWidth - (columnas - 1) * 12) / columnas;
              return Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  for (final tarjeta in tarjetas)
                    SizedBox(width: ancho, child: tarjeta),
                ],
              );
            },
          ),
          const SizedBox(height: 12),
          Text(
            'Presupuesto total: \$${NumberFormat('#,###').format(presupuesto)}',
            style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _buildCampaignsList() {
    if (_campaigns.isEmpty) {
      if (_error != null) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              _error!,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.error),
            ),
          ),
        );
      }
      return const EstadoVacio(
        icon: Icons.campaign_outlined,
        title: 'No hay campañas todavía',
        message:
            'Cuando crees la primera aparecerá aquí con su estado y presupuesto.',
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: _campaigns.length,
      itemBuilder: (context, index) {
        final campaign = _campaigns[index];
        return _buildCampaignCard(campaign);
      },
    );
  }

  Widget _buildCampaignCard(Map<String, dynamic> campaign) {
    final isActive = campaign['estado'] == true;
    final startDate = campaign['fecha_inicio'] as DateTime?;
    final endDate = campaign['fecha_fin'] as DateTime?;
    final now = DateTime.now();
    final isOngoing = isActive &&
        startDate != null &&
        now.isAfter(startDate) &&
        (endDate == null || now.isBefore(endDate));
    final budgetUsedPercent = campaign['presupuesto'] > 0 
        ? 0
        : 0;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        campaign['nombre'],
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        campaign['descripcion'],
                        style: TextStyle(
                          fontSize: 14,
                          color: Colors.grey[600],
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                _buildStatusChip(isActive, isOngoing),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                _buildInfoChip(
                  Icons.category,
                  campaign['tipo_campana'],
                  Colors.blue,
                ),
                const SizedBox(width: 8),
                _buildInfoChip(
                  Icons.calendar_today,
                  '${startDate != null ? DateFormat('dd/MM/yyyy').format(startDate) : '—'} - ${endDate != null ? DateFormat('dd/MM/yyyy').format(endDate) : 'sin fin'}',
                  Colors.grey,
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Presupuesto: \$${NumberFormat('#,###').format(campaign['presupuesto'])}',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 4),
                      LinearProgressIndicator(
                        value: budgetUsedPercent / 100,
                        backgroundColor: Colors.grey[300],
                        valueColor: AlwaysStoppedAnimation<Color>(
                          budgetUsedPercent > 80 ? Colors.red : Colors.green,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Gasto real: sin datos en la RPC',
                        style: TextStyle(fontSize: 10, color: Colors.grey[600]),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      (campaign['tipo_campana'] ?? 'General').toString(),
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.primary,
                      ),
                    ),
                    const Text(
                      'Las métricas de alcance y conversión no existen',
                      textAlign: TextAlign.end,
                      style: TextStyle(fontSize: 11, color: Color(0xFF6B7280)),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton.icon(
                  onPressed: () => _showCampaignDetails(campaign),
                  icon: const Icon(Icons.visibility, size: 16),
                  label: const Text('Ver detalles'),
                ),
                TextButton.icon(
                  onPressed: () => _editCampaign(campaign),
                  icon: const Icon(Icons.edit, size: 16),
                  label: const Text('Editar'),
                ),
                TextButton.icon(
                  onPressed: () => _toggleCampaignStatus(campaign),
                  icon: Icon(
                    isActive ? Icons.pause : Icons.play_arrow,
                    size: 16,
                  ),
                  label: Text(isActive ? 'Pausar' : 'Activar'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusChip(bool isActive, bool isOngoing) {
    Color color;
    String text;

    if (isOngoing) {
      color = Colors.green;
      text = 'En curso';
    } else if (isActive) {
      color = Colors.blue;
      text = 'Programada';
    } else {
      color = Colors.grey;
      text = 'Pausada';
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withOpacity(0.3)),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 12,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }

  Widget _buildInfoChip(IconData icon, String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withOpacity(0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Text(
            text,
            style: TextStyle(fontSize: 12, color: color),
          ),
        ],
      ),
    );
  }

  void _showCreateCampaignDialog() {
    final nameController = TextEditingController();
    final descriptionController = TextEditingController();
    final budgetController = TextEditingController();
    DateTime startDate = DateTime.now();
    DateTime? endDate;

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Nueva Campaña'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameController,
                  decoration: const InputDecoration(
                    labelText: 'Nombre de la campaña',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: descriptionController,
                  decoration: const InputDecoration(
                    labelText: 'Descripción',
                    border: OutlineInputBorder(),
                  ),
                  maxLines: 3,
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: budgetController,
                  decoration: const InputDecoration(
                    labelText: 'Presupuesto',
                    border: OutlineInputBorder(),
                    prefixText: '\$',
                  ),
                  keyboardType: TextInputType.number,
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: ListTile(
                        title: const Text('Fecha inicio'),
                        subtitle: Text(DateFormat('dd/MM/yyyy').format(startDate)),
                        onTap: () async {
                          final date = await showDatePicker(
                            context: context,
                            initialDate: startDate,
                            firstDate: DateTime.now(),
                            lastDate: DateTime.now().add(const Duration(days: 365)),
                          );
                          if (date != null) {
                            setDialogState(() {
                              startDate = date;
                            });
                          }
                        },
                      ),
                    ),
                    Expanded(
                      child: ListTile(
                        title: const Text('Fecha fin'),
                        subtitle: Text(endDate != null ? DateFormat('dd/MM/yyyy').format(endDate!) : 'Sin fecha'),
                        onTap: () async {
                          final date = await showDatePicker(
                            context: context,
                            initialDate: endDate ?? startDate.add(const Duration(days: 30)),
                            firstDate: startDate,
                            lastDate: DateTime.now().add(const Duration(days: 365)),
                          );
                          setDialogState(() {
                            endDate = date;
                          });
                        },
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancelar'),
            ),
            ElevatedButton(
              onPressed: () async {
                if (nameController.text.isEmpty || descriptionController.text.isEmpty) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Por favor complete todos los campos'),
                      backgroundColor: Colors.red,
                    ),
                  );
                  return;
                }

                try {
                  final storeId =
                      StoreSelectorService().getSelectedStoreId();
                  if (storeId == null) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'Selecciona una tienda antes de crear la campaña',
                        ),
                      ),
                    );
                    return;
                  }
                  final budget = double.tryParse(budgetController.text) ?? 0.0;
                  await _marketingService.createCampaign(
                    storeId: storeId,
                    nombre: nameController.text,
                    descripcion: descriptionController.text,
                    idTipoCampana: 1, // Default campaign type
                    fechaInicio: startDate,
                    fechaFin: endDate,
                    presupuesto: budget,
                  );

                  Navigator.pop(context);
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Campaña creada exitosamente'),
                      backgroundColor: Colors.green,
                    ),
                  );
                  _loadCampaigns();
                } catch (e) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('Error al crear campaña: $e'),
                      backgroundColor: Colors.red,
                    ),
                  );
                }
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
              ),
              child: const Text('Crear'),
            ),
          ],
        ),
      ),
    );
  }

  void _showCampaignDetails(Map<String, dynamic> campaign) {
    final inicio = campaign['fecha_inicio'] as DateTime?;
    final fin = campaign['fecha_fin'] as DateTime?;
    final presupuesto = (campaign['presupuesto'] as num?)?.toDouble() ?? 0;

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text((campaign['nombre'] ?? 'Campaña').toString()),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Descripción: ${campaign['descripcion'] ?? '—'}'),
              const SizedBox(height: 8),
              Text('Tipo: ${campaign['tipo_campana'] ?? 'General'}'),
              const SizedBox(height: 8),
              Text('Fecha inicio: ${inicio != null ? DateFormat('dd/MM/yyyy').format(inicio) : '—'}'),
              const SizedBox(height: 8),
              Text('Fecha fin: ${fin != null ? DateFormat('dd/MM/yyyy').format(fin) : 'sin fin'}'),
              const SizedBox(height: 8),
              Text('Presupuesto: \$${NumberFormat('#,###').format(presupuesto)}'),
              const SizedBox(height: 8),
              const Text(
                'Alcance, conversiones y ROI no existen en app_mkt_campanas; '
                'no se muestran para no inventar cifras.',
                style: TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cerrar'),
          ),
        ],
      ),
    );
  }

  void _editCampaign(Map<String, dynamic> campaign) async {
    final nameController = TextEditingController(text: campaign['nombre']);
    final descriptionController = TextEditingController(text: campaign['descripcion']);
    final budgetController = TextEditingController(text: campaign['presupuesto']?.toString() ?? '');
    DateTime startDate = campaign['fecha_inicio'] ?? DateTime.now();
    DateTime? endDate = campaign['fecha_fin'];

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Editar Campaña'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameController,
                  decoration: const InputDecoration(
                    labelText: 'Nombre de la campaña',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: descriptionController,
                  decoration: const InputDecoration(
                    labelText: 'Descripción',
                    border: OutlineInputBorder(),
                  ),
                  maxLines: 3,
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: budgetController,
                  decoration: const InputDecoration(
                    labelText: 'Presupuesto',
                    border: OutlineInputBorder(),
                    prefixText: '\$',
                  ),
                  keyboardType: TextInputType.number,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancelar'),
            ),
            ElevatedButton(
              onPressed: () async {
                try {
                  final budget = double.tryParse(budgetController.text) ?? 0.0;
                  await _marketingService.updateCampaign(
                    id: campaign['id'],
                    nombre: nameController.text,
                    descripcion: descriptionController.text,
                    idTipoCampana: campaign['id_tipo_campana'] ?? 1,
                    fechaInicio: startDate,
                    fechaFin: endDate,
                    presupuesto: budget,
                  );

                  Navigator.pop(context);
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Campaña actualizada exitosamente'),
                      backgroundColor: Colors.green,
                    ),
                  );
                  _loadCampaigns();
                } catch (e) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('Error al actualizar campaña: $e'),
                      backgroundColor: Colors.red,
                    ),
                  );
                }
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
              ),
              child: const Text('Actualizar'),
            ),
          ],
        ),
      ),
    );
  }

  void _toggleCampaignStatus(Map<String, dynamic> campaign) async {
    try {
      final newStatus = !(campaign['estado'] ?? false);
      await _marketingService.updateCampaign(
        id: campaign['id'],
        nombre: campaign['nombre'],
        descripcion: campaign['descripcion'],
        idTipoCampana: campaign['id_tipo_campana'] ?? 1,
        fechaInicio: campaign['fecha_inicio'] ?? DateTime.now(),
        fechaFin: campaign['fecha_fin'],
        presupuesto: campaign['presupuesto']?.toDouble(),
        estado: newStatus ? 1 : 0,
      );
      
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            newStatus 
              ? 'Campaña activada exitosamente'
              : 'Campaña pausada exitosamente'
          ),
          backgroundColor: Colors.green,
        ),
      );
      _loadCampaigns();
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Error al cambiar estado: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }
}
