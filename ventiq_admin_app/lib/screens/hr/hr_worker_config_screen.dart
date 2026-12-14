import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../config/app_colors.dart';
import '../../models/worker_models.dart';
import '../../models/hr/hr_audit_log.dart';
import '../../services/worker_service.dart';
import '../../services/store_service.dart';
import '../../services/hr/hr_salary_report_service.dart';
import '../../utils/navigation_guard.dart';
import '../../widgets/hr/hr_drawer.dart';
import '../../widgets/hr/hr_modalidad_badge.dart';
import '../../widgets/admin_navigation_chrome.dart';

class HRWorkerConfigScreen extends StatefulWidget {
  const HRWorkerConfigScreen({super.key});

  @override
  State<HRWorkerConfigScreen> createState() => _HRWorkerConfigScreenState();
}

class _HRWorkerConfigScreenState extends State<HRWorkerConfigScreen> {
  bool _isLoading = true;
  int? _storeId;
  String? _userUuid;
  bool _canDeleteWorkers = false;

  List<WorkerData> _workers = [];
  List<WorkerRole> _roles = [];
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _initializeData();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _initializeData() async {
    try {
      final storeData = await StoreService.getWorkerRequiredData();
      if (storeData == null) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }
      final canDelete =
          await NavigationGuard.canPerformAction('worker.delete');
      setState(() {
        _storeId = storeData['storeId'] as int?;
        _userUuid = storeData['userUuid'] as String?;
        _canDeleteWorkers = canDelete;
      });
      await _loadWorkers();
    } catch (e) {
      print('❌ Error inicializando config: $e');
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _loadWorkers() async {
    if (_storeId == null || _userUuid == null) return;
    setState(() => _isLoading = true);

    try {
      final workers = await WorkerService.getWorkersByStore(_storeId!, _userUuid!);
      final roles = await WorkerService.getRolesByStore(_storeId!);
      if (mounted) {
        setState(() {
          _workers = workers;
          _roles = roles;
          _isLoading = false;
        });
      }
    } catch (e) {
      print('❌ Error cargando trabajadores: $e');
      if (mounted) {
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error: $e'), backgroundColor: AppColors.error),
        );
      }
    }
  }

  List<WorkerData> get _filteredWorkers {
    if (_searchQuery.isEmpty) return _workers;
    final query = _searchQuery.toLowerCase();
    return _workers.where((w) {
      return w.nombreCompleto.toLowerCase().contains(query) ||
          w.rolNombre.toLowerCase().contains(query);
    }).toList();
  }

  // Convierte un nombre de rol interno (p.ej. 'vendedor') al ID del rol
  // organizacional (seg_roll) de la tienda, buscando por denominación.
  int? _getRoleIdFromName(String? roleName) {
    if (roleName == null) return null;
    try {
      final display = _getRoleDisplayName(roleName).toLowerCase();
      final key = roleName.toLowerCase();
      final role = _roles.firstWhere(
        (r) {
          final d = r.denominacion.toLowerCase();
          if (d == display || d == key) return true;
          if (key == 'vendedor' &&
              (d.contains('vendedor') || d.contains('dependiente'))) {
            return true;
          }
          return false;
        },
        orElse: () => WorkerRole(
          id: 0,
          denominacion: '',
          descripcion: null,
          createdAt: DateTime.now(),
        ),
      );
      return role.id > 0 ? role.id : null;
    } catch (e) {
      print('⚠️ No se encontró rol con nombre: $roleName');
      return null;
    }
  }

  String _getRoleDisplayName(String role) {
    switch (role.toLowerCase()) {
      case 'gerente':
        return 'Gerente';
      case 'supervisor':
        return 'Supervisor';
      case 'auditor':
        return 'Auditor';
      case 'vendedor':
        return 'Dependiente';
      case 'almacenero':
        return 'Almacenero';
      case 'recursos_humanos':
        return 'Recursos Humanos';
      default:
        if (role.isEmpty) return 'Trabajador';
        return role[0].toUpperCase() + role.substring(1);
    }
  }

  // Diálogo para que Recursos Humanos agregue un trabajador SIN crear
  // usuario de acceso al sistema (solo registro en la tabla de trabajadores).
  void _showAddWorkerDialog() {
    final nombresController = TextEditingController();
    final apellidosController = TextEditingController();
    final salarioController = TextEditingController(text: '0');
    String? selectedRole;
    // Modalidad de pago del nuevo trabajador. Por hora por defecto, que es
    // el comportamiento histórico del módulo.
    TipoSalario tipoSalario = TipoSalario.hora;
    bool isSaving = false;

    showDialog(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Row(
            children: [
              Icon(Icons.person_add, color: AppColors.primary),
              const SizedBox(width: 12),
              const Expanded(child: Text('Agregar Trabajador')),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: nombresController,
                  decoration: const InputDecoration(
                    labelText: 'Nombres *',
                    prefixIcon: Icon(Icons.person),
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: apellidosController,
                  decoration: const InputDecoration(
                    labelText: 'Apellidos *',
                    prefixIcon: Icon(Icons.person_outline),
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                SegmentedButton<TipoSalario>(
                  segments: const [
                    ButtonSegment(
                      value: TipoSalario.hora,
                      label: Text('Por hora'),
                      icon: Icon(Icons.schedule, size: 18),
                    ),
                    ButtonSegment(
                      value: TipoSalario.dia,
                      label: Text('Por día'),
                      icon: Icon(Icons.today, size: 18),
                    ),
                  ],
                  selected: {tipoSalario},
                  onSelectionChanged: (sel) =>
                      setDialogState(() => tipoSalario = sel.first),
                  style: ButtonStyle(
                    visualDensity: VisualDensity.compact,
                    textStyle: WidgetStateProperty.all(
                      const TextStyle(fontSize: 13),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: salarioController,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: tipoSalario.esPorDia
                        ? 'Salario por Día'
                        : 'Salario por Hora',
                    prefixIcon: const Icon(Icons.attach_money),
                    suffixText: tipoSalario.tarifaSufijo,
                    border: const OutlineInputBorder(),
                    hintText: '0.00',
                    helperText: tipoSalario.esPorDia
                        ? 'Salario en moneda local por día trabajado'
                        : 'Salario en moneda local por hora trabajada',
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: selectedRole,
                  decoration: const InputDecoration(
                    labelText: 'Rol *',
                    prefixIcon: Icon(Icons.badge),
                    border: OutlineInputBorder(),
                    helperText: 'Rol organizacional del trabajador',
                  ),
                  items: const [
                    'gerente',
                    'supervisor',
                    'auditor',
                    'vendedor',
                    'almacenero',
                    'recursos_humanos',
                  ]
                      .map(
                        (role) => DropdownMenuItem(
                          value: role,
                          child: Text(_getRoleDisplayName(role)),
                        ),
                      )
                      .toList(),
                  onChanged: (value) =>
                      setDialogState(() => selectedRole = value),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.orange.shade50,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.orange.shade200),
                  ),
                  child: const Row(
                    children: [
                      Icon(Icons.info_outline, color: Colors.orange),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'El trabajador se creará sin usuario de acceso al '
                          'sistema. Un gerente o supervisor podrá crearle uno '
                          'después si es necesario.',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
          const EndDrawerButton(),
            TextButton(
              onPressed:
                  isSaving ? null : () => Navigator.pop(dialogContext),
              child: const Text('Cancelar'),
            ),
            ElevatedButton.icon(
              onPressed: isSaving
                  ? null
                  : () async {
                      final nombres = nombresController.text.trim();
                      final apellidos = apellidosController.text.trim();

                      if (nombres.isEmpty || apellidos.isEmpty) {
                        ScaffoldMessenger.of(dialogContext).showSnackBar(
                          const SnackBar(
                            content: Text('Ingresa nombres y apellidos'),
                            backgroundColor: AppColors.error,
                          ),
                        );
                        return;
                      }
                      if (selectedRole == null) {
                        ScaffoldMessenger.of(dialogContext).showSnackBar(
                          const SnackBar(
                            content: Text('Selecciona un rol'),
                            backgroundColor: AppColors.error,
                          ),
                        );
                        return;
                      }

                      setDialogState(() => isSaving = true);

                      try {
                        final success =
                            await WorkerService.createWorkerBasic(
                          storeId: _storeId!,
                          nombres: nombres,
                          apellidos: apellidos,
                          usuarioUuid: null,
                          rolId: _getRoleIdFromName(selectedRole),
                          // La tarifa escrita se guarda en el campo de su
                          // modalidad; la otra queda en 0 hasta que se defina.
                          tipoSalario: tipoSalario,
                          salarioHoras: tipoSalario.esPorDia
                              ? 0.0
                              : double.tryParse(salarioController.text) ?? 0.0,
                          salarioDia: tipoSalario.esPorDia
                              ? double.tryParse(salarioController.text) ?? 0.0
                              : 0.0,
                        );

                        if (!success) {
                          throw Exception('No se pudo crear el trabajador');
                        }

                        if (dialogContext.mounted) {
                          Navigator.pop(dialogContext);
                        }
                        if (mounted) {
                          ScaffoldMessenger.of(this.context).showSnackBar(
                            const SnackBar(
                              content: Text('Trabajador creado exitosamente'),
                              backgroundColor: AppColors.success,
                            ),
                          );
                          await _loadWorkers();
                        }
                      } catch (e) {
                        setDialogState(() => isSaving = false);
                        if (dialogContext.mounted) {
                          ScaffoldMessenger.of(dialogContext).showSnackBar(
                            SnackBar(
                              content: Text('Error: $e'),
                              backgroundColor: AppColors.error,
                            ),
                          );
                        }
                      }
                    },
              icon: isSaving
                  ? const SizedBox(
                      height: 16,
                      width: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        valueColor:
                            AlwaysStoppedAnimation<Color>(Colors.white),
                      ),
                    )
                  : const Icon(Icons.add),
              label: const Text('Agregar'),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmDeleteWorker(WorkerData worker) async {
    if (_storeId == null) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Eliminar Trabajador'),
        content: Text(
          '¿Estás seguro de que deseas eliminar a ${worker.nombreCompleto}?\n\n'
          'Se eliminarán todos sus roles en el sistema (gerente, supervisor, '
          'dependiente, almacenero, recursos humanos, auditor).\n\n'
          'Esta acción no se puede deshacer.',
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

    if (confirmed != true || !mounted) return;

    try {
      final success = await WorkerService.deleteWorker(
        worker.trabajadorId,
        _storeId!,
      );
      if (!mounted) return;
      if (success) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Trabajador eliminado exitosamente'),
            backgroundColor: Colors.green,
          ),
        );
        await _loadWorkers();
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Error al eliminar: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  void _showEditSheet(WorkerData worker) {
    final salarioHoraController = TextEditingController(
      text: worker.salarioHoras.toStringAsFixed(2),
    );
    final salarioDiaController = TextEditingController(
      text: worker.salarioDia.toStringAsFixed(2),
    );
    final pprController = TextEditingController(
      text: worker.pagoPorResultado.toStringAsFixed(2),
    );
    final motivoController = TextEditingController();
    // Modalidad seleccionada en el sheet. Las dos tarifas se guardan siempre,
    // así que alternar de modalidad no borra la tarifa de la otra.
    TipoSalario tipoSalario = worker.tipoSalario;
    bool isSaving = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return Padding(
              padding: EdgeInsets.only(
                left: 20,
                right: 20,
                top: 20,
                bottom: MediaQuery.of(context).viewInsets.bottom + 20,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Header
                    Row(
                      children: [
                        CircleAvatar(
                          radius: 20,
                          backgroundColor: AppColors.primary.withOpacity(0.1),
                          child: Text(
                            worker.nombres.isNotEmpty ? worker.nombres[0].toUpperCase() : '?',
                            style: TextStyle(
                              color: AppColors.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                worker.nombreCompleto,
                                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                              ),
                              Text(
                                worker.rolNombre,
                                style: TextStyle(fontSize: 13, color: Colors.grey[600]),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close),
                          onPressed: () => Navigator.pop(ctx),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    const Divider(),
                    const SizedBox(height: 12),

                    // Modalidad de pago
                    const Text(
                      'Modalidad de pago',
                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                    ),
                    const SizedBox(height: 8),
                    SegmentedButton<TipoSalario>(
                      segments: const [
                        ButtonSegment(
                          value: TipoSalario.hora,
                          label: Text('Por hora'),
                          icon: Icon(Icons.schedule, size: 18),
                        ),
                        ButtonSegment(
                          value: TipoSalario.dia,
                          label: Text('Por día'),
                          icon: Icon(Icons.today, size: 18),
                        ),
                      ],
                      selected: {tipoSalario},
                      onSelectionChanged: (sel) =>
                          setSheetState(() => tipoSalario = sel.first),
                      style: ButtonStyle(
                        visualDensity: VisualDensity.compact,
                        textStyle: WidgetStateProperty.all(
                          const TextStyle(fontSize: 13),
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      tipoSalario.esPorDia
                          ? 'Se paga por día trabajado, sin importar las horas.'
                          : 'Se paga por hora efectivamente trabajada.',
                      style: TextStyle(fontSize: 11, color: Colors.grey[600]),
                    ),
                    const SizedBox(height: 16),

                    // Tarifa de la modalidad activa. Se muestra solo la que
                    // aplica para no confundir, pero ambas se conservan.
                    Text(
                      tipoSalario.esPorDia
                          ? 'Salario por día (\$/d)'
                          : 'Salario por hora (\$/h)',
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      key: ValueKey('tarifa_${tipoSalario.dbValue}'),
                      controller: tipoSalario.esPorDia
                          ? salarioDiaController
                          : salarioHoraController,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(
                        prefixText: '\$ ',
                        suffixText: tipoSalario.tarifaSufijo,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                      ),
                    ),
                    const SizedBox(height: 16),

                    // Pago por resultado
                    const Text(
                      'Pago por resultado (PPR)',
                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: pprController,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(
                        prefixText: '\$ ',
                        helperText: 'Bono fijo que se suma una vez por jornada',
                        helperStyle: const TextStyle(fontSize: 11),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                      ),
                    ),
                    const SizedBox(height: 16),

                    // Motivo
                    const Text(
                      'Motivo del cambio',
                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: motivoController,
                      maxLines: 2,
                      decoration: InputDecoration(
                        hintText: 'Opcional: motivo del ajuste...',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                      ),
                    ),
                    const SizedBox(height: 20),

                    // Boton guardar
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed: isSaving
                            ? null
                            : () async {
                                final newSalarioHora =
                                    double.tryParse(salarioHoraController.text) ?? 0;
                                final newSalarioDia =
                                    double.tryParse(salarioDiaController.text) ?? 0;
                                final newPPR = double.tryParse(pprController.text) ?? 0;
                                final motivo = motivoController.text.trim().isEmpty
                                    ? null
                                    : motivoController.text.trim();

                                setSheetState(() => isSaving = true);

                                try {
                                  await HRSalaryReportService.updateWorkerSalary(
                                    workerId: worker.trabajadorId,
                                    storeId: _storeId!,
                                    salarioHoras: newSalarioHora,
                                    salarioDia: newSalarioDia,
                                    tipoSalario: tipoSalario,
                                    pagoPorResultado: newPPR,
                                    modificadoPor: _userUuid!,
                                    motivo: motivo,
                                  );

                                  if (ctx.mounted) Navigator.pop(ctx);
                                  if (mounted) {
                                    ScaffoldMessenger.of(this.context).showSnackBar(
                                      const SnackBar(
                                        content: Text('Salario actualizado exitosamente'),
                                        backgroundColor: AppColors.success,
                                      ),
                                    );
                                    await _loadWorkers();
                                  }
                                } catch (e) {
                                  setSheetState(() => isSaving = false);
                                  if (ctx.mounted) {
                                    ScaffoldMessenger.of(ctx).showSnackBar(
                                      SnackBar(content: Text('Error: $e'), backgroundColor: AppColors.error),
                                    );
                                  }
                                }
                              },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.primary,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        child: isSaving
                            ? const SizedBox(
                                height: 20,
                                width: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                                ),
                              )
                            : const Text('Guardar Cambios', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                      ),
                    ),
                    const SizedBox(height: 16),

                    // Historial de auditoria
                    const Text(
                      'Historial de cambios',
                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                    ),
                    const SizedBox(height: 8),
                    FutureBuilder<List<HRAuditLog>>(
                      future: HRSalaryReportService.getAuditLog(
                        workerId: worker.trabajadorId,
                        storeId: _storeId!,
                      ),
                      builder: (context, snapshot) {
                        if (snapshot.connectionState == ConnectionState.waiting) {
                          return const Center(
                            child: Padding(
                              padding: EdgeInsets.all(16),
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          );
                        }

                        final logs = snapshot.data ?? [];
                        if (logs.isEmpty) {
                          return Padding(
                            padding: const EdgeInsets.all(12),
                            child: Text(
                              'Sin cambios registrados',
                              style: TextStyle(color: Colors.grey[500], fontSize: 13),
                            ),
                          );
                        }

                        return ListView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: logs.length > 10 ? 10 : logs.length,
                          itemBuilder: (context, index) {
                            final log = logs[index];
                            final dateStr = DateFormat('dd/MM/yy HH:mm').format(log.createdAt);
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(Icons.history, size: 16, color: Colors.grey[400]),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '${log.campoLabel}: ${log.valorAnteriorLabel} -> ${log.valorNuevoLabel}',
                                          style: const TextStyle(fontSize: 12),
                                        ),
                                        Row(
                                          children: [
                                            Text(
                                              dateStr,
                                              style: TextStyle(fontSize: 10, color: Colors.grey[500]),
                                            ),
                                            if (log.motivo != null && log.motivo!.isNotEmpty) ...[
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: Text(
                                                  '- ${log.motivo}',
                                                  style: TextStyle(fontSize: 10, color: Colors.grey[500]),
                                                  overflow: TextOverflow.ellipsis,
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        );
                      },
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        title: const Text(
          'Configurar Trabajador',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 20),
        ),
        centerTitle: true,
        backgroundColor: AppColors.primary,
        elevation: 0,
        iconTheme: const IconThemeData(color: Colors.white),
        actions: [
          IconButton(
            icon: const Icon(Icons.person_add, color: Colors.white),
            onPressed: _showAddWorkerDialog,
            tooltip: 'Agregar Trabajador',
          ),
          IconButton(
            icon: const Icon(Icons.refresh, color: Colors.white),
            onPressed: _loadWorkers,
          ),
          Builder(
            builder: (context) => IconButton(
              icon: const Icon(Icons.menu, color: Colors.white),
              onPressed: () => Scaffold.of(context).openEndDrawer(),
            ),
          ),
        ],
      ),
      endDrawer: const HRDrawer(),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                // Search bar
                Container(
                  padding: const EdgeInsets.all(12),
                  color: Colors.white,
                  child: TextField(
                    controller: _searchController,
                    decoration: InputDecoration(
                      hintText: 'Buscar trabajador...',
                      prefixIcon: const Icon(Icons.search),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      contentPadding: const EdgeInsets.symmetric(vertical: 10),
                      filled: true,
                      fillColor: AppColors.background,
                    ),
                    onChanged: (value) => setState(() => _searchQuery = value),
                  ),
                ),

                // Workers list
                Expanded(
                  child: _filteredWorkers.isEmpty
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.people_outline, size: 64, color: Colors.grey[300]),
                              const SizedBox(height: 12),
                              Text(
                                _searchQuery.isNotEmpty
                                    ? 'Sin resultados para "$_searchQuery"'
                                    : 'No hay trabajadores',
                                style: TextStyle(color: Colors.grey[500], fontSize: 15),
                              ),
                            ],
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.only(top: 8, bottom: 16),
                          itemCount: _filteredWorkers.length,
                          itemBuilder: (context, index) {
                            final worker = _filteredWorkers[index];
                            return Card(
                              margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: ListTile(
                                onTap: () => _showEditSheet(worker),
                                leading: CircleAvatar(
                                  radius: 20,
                                  backgroundColor: AppColors.primary.withOpacity(0.1),
                                  child: Text(
                                    worker.nombres.isNotEmpty ? worker.nombres[0].toUpperCase() : '?',
                                    style: TextStyle(
                                      color: AppColors.primary,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                title: Text(
                                  worker.nombreCompleto,
                                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                                ),
                                subtitle: Row(
                                  children: [
                                    HRModalidadBadge(
                                      tipoSalario: worker.tipoSalario,
                                      fontSize: 9,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      worker.tarifaFormatted,
                                      style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                                    ),
                                    if (worker.pagoPorResultado > 0) ...[
                                      const SizedBox(width: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                        decoration: BoxDecoration(
                                          color: AppColors.success.withOpacity(0.1),
                                          borderRadius: BorderRadius.circular(4),
                                        ),
                                        child: Text(
                                          'PPR \$${worker.pagoPorResultado.toStringAsFixed(2)}',
                                          style: TextStyle(
                                            fontSize: 10,
                                            color: AppColors.success,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (_canDeleteWorkers)
                                      IconButton(
                                        icon: const Icon(Icons.delete_outline, color: Colors.red),
                                        tooltip: 'Eliminar trabajador',
                                        onPressed: () => _confirmDeleteWorker(worker),
                                      ),
                                    const Icon(Icons.chevron_right, color: AppColors.textSecondary),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
    );
  }
}
