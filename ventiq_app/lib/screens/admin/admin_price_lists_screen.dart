import 'package:flutter/material.dart';

import '../../services/admin_access_service.dart';
import '../../services/admin_inventory_service.dart';
import '../../services/auto_sync_service.dart';
import '../../theme/ventiq_home_theme.dart';
import 'admin_price_list_editor_screen.dart';

/// Listas de precios por TPV — Admin Lite (F6, §4.4 del plan).
///
/// Sustituye `AdminTpvPricesScreen`. La importación/exportación de Excel queda
/// solo en el admin; aquí solo se gestiona la lista y su cola offline.
/// Permisos: gerente y dueño (el servidor lo vuelve a validar; un supervisor no
/// entra).
class AdminPriceListsScreen extends StatefulWidget {
  const AdminPriceListsScreen({super.key});

  @override
  State<AdminPriceListsScreen> createState() => _AdminPriceListsScreenState();
}

class _AdminPriceListsScreenState extends State<AdminPriceListsScreen> {
  final _service = AdminInventoryService();

  List<Map<String, dynamic>> _listas = [];
  bool _loading = true;
  bool _syncing = false;
  int _pendientes = 0;
  bool? _permitido;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final role = await AdminAccessService().resolveRole();
      final permitido = role == CajaAdminRole.gerente;
      final listas =
          permitido
              ? await _service.listCachedPriceLists()
              : <Map<String, dynamic>>[];
      final pendientes =
          permitido
              ? (await AutoSyncService().contarPendientesSubida())
                  .operacionesAdmin
              : 0;
      if (!mounted) return;
      setState(() {
        _permitido = permitido;
        _listas = listas;
        _pendientes = pendientes;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _descargar() async {
    setState(() => _syncing = true);
    try {
      final n = await _service.refreshPriceListsFromServer();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$n lista(s) descargadas del servidor')),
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

  Future<void> _subir() async {
    setState(() => _syncing = true);
    try {
      final sync = AutoSyncService();
      final antes = (await sync.contarPendientesSubida()).operacionesAdmin;
      final resultado = await sync.subirPendientes(
        modulos: {SyncModule.uploadAdminOps},
      );
      if (!mounted) return;
      if (!resultado.success && resultado.errors.isNotEmpty) {
        throw Exception(resultado.errors.join('; '));
      }
      final faltan = (await sync.contarPendientesSubida()).operacionesAdmin;
      if (!mounted) return;
      final subidas = antes - faltan;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            subidas > 0
                ? 'Subidas $subidas operación(es)'
                : (faltan > 0
                    ? 'Quedan $faltan en cola (sin red o rechazadas)'
                    : 'Nada que subir'),
          ),
          backgroundColor: subidas > 0 ? Colors.green : Colors.orange,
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

  Future<void> _crearLista() async {
    final nombreCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    var activa = true;
    final datos = await showDialog<Map<String, dynamic>>(
      context: context,
      builder:
          (ctx) => StatefulBuilder(
            builder:
                (ctx, setLocal) => AlertDialog(
                  title: const Text('Nueva lista de precios'),
                  content: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextField(
                          controller: nombreCtrl,
                          textCapitalization: TextCapitalization.sentences,
                          decoration: const InputDecoration(
                            labelText: 'Nombre',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: descCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Descripción (opcional)',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 8),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Activa'),
                          subtitle: const Text(
                            'Una lista inactiva no aplica: sus TPV usan el '
                            'precio general',
                          ),
                          value: activa,
                          onChanged: (v) => setLocal(() => activa = v),
                        ),
                      ],
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Cancelar'),
                    ),
                    FilledButton(
                      onPressed:
                          () => Navigator.pop(ctx, {
                            'nombre': nombreCtrl.text,
                            'descripcion': descCtrl.text,
                            'es_activa': activa,
                          }),
                      child: const Text('Crear'),
                    ),
                  ],
                ),
          ),
    );
    if (datos == null) return;
    try {
      final resultado = await _service.savePriceList(
        nombre: datos['nombre']?.toString() ?? '',
        descripcion: datos['descripcion']?.toString(),
        esActiva: datos['es_activa'] == true,
      );
      if (!mounted) return;
      _avisarResultado(resultado);
      await _load();
      final id = (resultado['id_lista'] as num?)?.toInt();
      if (id != null) {
        await _abrirEditor(id, datos['nombre']?.toString());
      }
    } on AdminOpRechazada catch (e) {
      if (!mounted) return;
      _avisarRechazo(e.motivo);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error: $e'), backgroundColor: Colors.red),
      );
    }
  }

  Future<void> _abrirEditor(int idLista, String? nombre) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder:
            (_) => AdminPriceListEditorScreen(
              idLista: idLista,
              nombreInicial: nombre,
            ),
      ),
    );
    if (mounted) await _load();
  }

  void _avisarResultado(Map<String, dynamic> resultado) {
    final texto =
        resultado['idempotent'] == true
            ? 'Ya estaba aplicado (replay idempotente del servidor)'
            : resultado['pendiente'] == true
            ? 'Guardado en cola: se sube al sincronizar'
            : 'Guardado';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(texto),
        backgroundColor:
            resultado['idempotent'] == true ? Colors.blue : Colors.green,
      ),
    );
  }

  void _avisarRechazo(String motivo) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Rechazada: $motivo'),
        backgroundColor: Colors.red,
        duration: const Duration(seconds: 8),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Listas de precios'),
          backgroundColor: VentiqHomeTheme.primary,
          foregroundColor: Colors.white,
          actions: [
            IconButton(
              tooltip: 'Subir operaciones pendientes',
              onPressed: _syncing ? null : _subir,
              icon: const Icon(Icons.cloud_upload_outlined),
            ),
            IconButton(
              tooltip: 'Descargar listas del servidor',
              onPressed: _syncing ? null : _descargar,
              icon:
                  _syncing
                      ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                      : const Icon(Icons.cloud_download_outlined),
            ),
            IconButton(
              tooltip: 'Actualizar',
              onPressed: _loading ? null : _load,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        floatingActionButton:
            _permitido == true
                ? FloatingActionButton.extended(
                  onPressed: _crearLista,
                  backgroundColor: VentiqHomeTheme.primary,
                  foregroundColor: Colors.white,
                  icon: const Icon(Icons.add),
                  label: const Text('Nueva lista'),
                )
                : null,
        body: _cuerpo(),
      ),
    );
  }

  Widget _cuerpo() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_permitido == false) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'Solo gerente y dueño pueden editar listas de precios.',
            textAlign: TextAlign.center,
            style: TextStyle(color: VentiqHomeTheme.textSecondary, fontSize: 16),
          ),
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(color: VentiqHomeTheme.textSecondary),
              ),
              const SizedBox(height: 12),
              FilledButton(onPressed: _load, child: const Text('Reintentar')),
            ],
          ),
        ),
      );
    }
    return Column(
      children: [
        Material(
          color:
              _pendientes > 0
                  ? VentiqHomeTheme.warning.withValues(alpha: 0.1)
                  : Colors.green.shade50,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                Icon(
                  _pendientes > 0
                      ? Icons.cloud_off_outlined
                      : Icons.cloud_done_outlined,
                  size: 18,
                  color:
                      _pendientes > 0
                          ? Colors.orange.shade900
                          : Colors.green.shade800,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _pendientes > 0
                        ? '$_pendientes operación(es) de Admin Lite en cola'
                        : 'Sin operaciones pendientes',
                    style: TextStyle(
                      color:
                          _pendientes > 0
                              ? Colors.orange.shade900
                              : Colors.green.shade900,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child:
              _listas.isEmpty
                  ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        'Sin listas en caché. Descarga del servidor o crea una '
                        'nueva; el primer sync la sube.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: VentiqHomeTheme.textSecondary),
                      ),
                    ),
                  )
                  : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
                    itemCount: _listas.length,
                    itemBuilder: (context, i) => _tarjetaLista(_listas[i]),
                  ),
        ),
      ],
    );
  }

  Widget _tarjetaLista(Map<String, dynamic> lista) {
    final idLista = (lista['id_lista'] as num?)?.toInt();
    final nombre = lista['nombre']?.toString() ?? 'Lista';
    final activa = lista['es_activa'] == true;
    final productos = (lista['productos'] as num?)?.toInt() ?? 0;
    final pendiente = lista['pending_local'] == true;
    final error = lista['error_local']?.toString();
    final tpvs = lista['tpvs'];
    final nombresTpv =
        tpvs is List
            ? tpvs
                .whereType<Map>()
                .map((t) => t['denominacion']?.toString() ?? '')
                .where((s) => s.isNotEmpty)
                .join(', ')
            : '';

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap:
            idLista == null
                ? null
                : () => _abrirEditor(idLista, nombre),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      nombre,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 16,
                      ),
                    ),
                  ),
                  _chip(
                    activa ? 'Activa' : 'Inactiva',
                    activa ? Colors.green : Colors.grey,
                  ),
                  if (pendiente) ...[
                    const SizedBox(width: 6),
                    _chip('pendiente sync', Colors.orange),
                  ],
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '$productos producto(s) · '
                '${nombresTpv.isEmpty ? 'sin TPV asignado' : 'TPV: $nombresTpv'}',
                style: TextStyle(
                  fontSize: 12,
                  color: VentiqHomeTheme.textSecondary,
                ),
              ),
              if (lista['descripcion'] != null &&
                  lista['descripcion'].toString().trim().isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  lista['descripcion'].toString(),
                  style: TextStyle(
                    fontSize: 12,
                    color: VentiqHomeTheme.textSecondary,
                  ),
                ),
              ],
              if (error != null && error.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  error,
                  style: TextStyle(fontSize: 12, color: Colors.red[700]),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(String texto, MaterialColor color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        texto,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color.shade800,
        ),
      ),
    );
  }
}
