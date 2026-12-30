import 'dart:async';

import 'package:flutter/material.dart';

import '../services/cxc_solicitud_service.dart';
import '../services/order_service.dart';
import '../services/user_preferences_service.dart';
import '../theme/ventiq_home_theme.dart';

class CxcAutorizacionOffline {
  final String nombre;
  final String llaveHash;
  const CxcAutorizacionOffline({required this.nombre, required this.llaveHash});
}

Future<CxcAutorizacionOffline?> pedirAutorizacionCxcOffline(
  BuildContext context,
) async {
  if (!await CxcSolicitudService.tieneLlave()) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Este TPV no tiene llave maestra CxC sincronizada. No se puede crear la solicitud offline.',
          ),
        ),
      );
    }
    return null;
  }
  if (!context.mounted) return null;
  final datos = await showDialog<({String nombre, String llave})>(
    context: context,
    barrierDismissible: false,
    builder: (context) => const _AutorizarCxcOfflineDialog(),
  );
  if (datos == null) return null;
  final nombreTxt = datos.nombre.trim();
  if (nombreTxt.isEmpty) return null;
  if (!await CxcSolicitudService.llaveCoincide(datos.llave)) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('La llave maestra CxC no coincide.')),
      );
    }
    return null;
  }
  return CxcAutorizacionOffline(
    nombre: nombreTxt,
    llaveHash: CxcSolicitudService.hashLlave(datos.llave),
  );
}

/// Los controladores de un diálogo se liberan en `State.dispose`: liberarlos
/// al volver de `showDialog` rompe la animación de cierre.
class _AutorizarCxcOfflineDialog extends StatefulWidget {
  const _AutorizarCxcOfflineDialog();

  @override
  State<_AutorizarCxcOfflineDialog> createState() =>
      _AutorizarCxcOfflineDialogState();
}

class _AutorizarCxcOfflineDialogState
    extends State<_AutorizarCxcOfflineDialog> {
  final _nombre = TextEditingController();
  final _llave = TextEditingController();

  @override
  void dispose() {
    _nombre.dispose();
    _llave.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: const Text('Autorizar CxC offline'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Un administrador debe escribir su nombre y la llave maestra de este TPV.',
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _nombre,
            decoration: const InputDecoration(
              labelText: 'Nombre de quien autoriza',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _llave,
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
          onPressed: () => Navigator.pop(
            context,
            (nombre: _nombre.text, llave: _llave.text),
          ),
          child: const Text('Autorizar'),
        ),
      ],
    );
  }
}

Future<bool> _cxcUsaCacheLocal() async {
  final prefs = UserPreferencesService();
  return await prefs.shouldUseLocalData() ||
      await prefs.shouldStayFullyOffline() ||
      await prefs.isOfflineModeEnabled();
}

Future<bool> exigirClienteCxc(BuildContext context) async {
  final cliente = await elegirClienteCxc(context);
  if (cliente == null) return false;
  final cache = await CxcSolicitudService.clientesCache();
  final local = CxcSolicitudService.clienteEnCache(cache, cliente.id);
  if (local == null) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Ese cliente no está en el padrón de cuentas por cobrar.',
          ),
        ),
      );
    }
    return false;
  }
  if (local['bloqueado_cxc'] == true) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Este cliente CxC está bloqueado.')),
      );
    }
    return false;
  }
  CxcSolicitudService.pendingCliente = cliente;
  return true;
}

Future<CxcClienteElegido?> elegirClienteCxc(BuildContext context) async {
  final clientes = await CxcSolicitudService.clientesParaSelector();
  final offline = await _cxcUsaCacheLocal();
  if (!context.mounted) return null;
  if (offline && clientes.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'No hay clientes de CxC sincronizados. Sincroniza antes de fiar.',
        ),
      ),
    );
    return null;
  }
  return showDialog<CxcClienteElegido>(
    context: context,
    barrierDismissible: false,
    builder: (context) => _ElegirClienteCxcDialog(
      clientes: clientes,
      permiteCrear: !offline,
    ),
  );
}

Future<void> crearYEsperarSolicitudCxc(
  BuildContext context, {
  required int idOperacion,
  int? idClienteCxc,
}) async {
  final creada = await CxcSolicitudService.crearTrasVentaOnline(
    idOperacion: idOperacion,
    idClienteCxc: idClienteCxc ?? CxcSolicitudService.pendingCliente?.id,
  );
  CxcSolicitudService.pendingNombreOffline = null;
  CxcSolicitudService.pendingHashOffline = null;
  CxcSolicitudService.pendingCliente = null;
  if (!context.mounted) return;
  await Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => CxcSolicitudEsperaScreen(
        idOperacion: idOperacion,
        solicitudInicial: creada,
      ),
    ),
  );
}

class _ElegirClienteCxcDialog extends StatefulWidget {
  final List<Map<String, dynamic>> clientes;
  final bool permiteCrear;
  const _ElegirClienteCxcDialog({
    required this.clientes,
    required this.permiteCrear,
  });

  @override
  State<_ElegirClienteCxcDialog> createState() => _ElegirClienteCxcDialogState();
}

class _ElegirClienteCxcDialogState extends State<_ElegirClienteCxcDialog> {
  final _busqueda = TextEditingController();
  final _nombreNuevo = TextEditingController();
  final _telefonoNuevo = TextEditingController();
  late List<Map<String, dynamic>> _clientes;
  bool _creando = false;
  bool _guardando = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _clientes = List<Map<String, dynamic>>.from(widget.clientes);
  }

  @override
  void dispose() {
    _busqueda.dispose();
    _nombreNuevo.dispose();
    _telefonoNuevo.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> get _filtrados {
    final q = _busqueda.text.trim().toLowerCase();
    if (q.isEmpty) return _clientes;
    return _clientes.where((c) {
      final nombre = (c['nombre_completo'] ?? '').toString().toLowerCase();
      final codigo = (c['codigo_cliente'] ?? '').toString().toLowerCase();
      final telefono = (c['telefono'] ?? '').toString().toLowerCase();
      return nombre.contains(q) || codigo.contains(q) || telefono.contains(q);
    }).toList();
  }

  CxcClienteElegido? _elegido(Map<String, dynamic> cliente) {
    final id = cliente['id'] is num
        ? (cliente['id'] as num).toInt()
        : int.tryParse('${cliente['id'] ?? ''}');
    final nombre = (cliente['nombre_completo'] ?? '').toString().trim();
    if (id == null || nombre.isEmpty) return null;
    return CxcClienteElegido(
      id: id,
      nombre: nombre,
      telefono: cliente['telefono']?.toString(),
    );
  }

  Future<void> _crear() async {
    final nombre = _nombreNuevo.text.trim();
    if (nombre.isEmpty) {
      setState(() => _error = 'Indica el nombre del cliente CxC.');
      return;
    }
    setState(() {
      _guardando = true;
      _error = null;
    });
    try {
      final idTienda = await UserPreferencesService().getIdTienda();
      if (idTienda == null) {
        throw Exception('No se encontró la tienda.');
      }
      final id = await CxcSolicitudService.asegurarCliente(
        idTienda: idTienda,
        nombre: nombre,
        telefono: _telefonoNuevo.text.trim(),
      );
      await CxcSolicitudService.upsertClienteCache({
        'id': id,
        'nombre_completo': nombre,
        'telefono': _telefonoNuevo.text.trim(),
        'bloqueado_cxc': false,
      });
      try {
        await CxcSolicitudService.syncClientes();
      } catch (_) {}
      final cache = await CxcSolicitudService.clientesCache();
      final local = CxcSolicitudService.clienteEnCache(cache, id);
      if (local == null) {
        throw Exception('El cliente CxC no quedó en el padrón.');
      }
      if (local['bloqueado_cxc'] == true) {
        throw Exception('Este cliente CxC está bloqueado.');
      }
      if (!mounted) return;
      Navigator.pop(
        context,
        CxcClienteElegido(
          id: id,
          nombre: nombre,
          telefono: _telefonoNuevo.text.trim(),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _guardando = false;
        _error = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: const Text('Cliente de la cuenta por cobrar'),
      content: SizedBox(
        width: 420,
        child: _creando
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: _nombreNuevo,
                    decoration: const InputDecoration(
                      labelText: 'Nombre del cliente CxC',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _telefonoNuevo,
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(
                      labelText: 'Teléfono (opcional)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: _busqueda,
                    decoration: const InputDecoration(
                      labelText: 'Buscar cliente CxC',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 240,
                    child: _filtrados.isEmpty
                        ? const Center(
                            child: Text('No hay clientes CxC para elegir.'),
                          )
                        : ListView.builder(
                            itemCount: _filtrados.length,
                            itemBuilder: (context, index) {
                              final cliente = _filtrados[index];
                              final bloqueado = cliente['bloqueado_cxc'] == true;
                              return ListTile(
                                enabled: !bloqueado,
                                title: Text(
                                  (cliente['nombre_completo'] ?? '').toString(),
                                ),
                                subtitle: Text(
                                  bloqueado
                                      ? 'Bloqueado'
                                      : (cliente['telefono'] ??
                                              cliente['codigo_cliente'] ??
                                              '')
                                          .toString(),
                                ),
                                onTap: bloqueado
                                    ? null
                                    : () {
                                        final elegido = _elegido(cliente);
                                        if (elegido != null) {
                                          Navigator.pop(context, elegido);
                                        }
                                      },
                              );
                            },
                          ),
                  ),
                ],
              ),
      ),
      actions: [
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Text(
              _error!,
              style: TextStyle(color: VentiqHomeTheme.danger),
            ),
          ),
        TextButton(
          onPressed: _guardando ? null : () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        if (widget.permiteCrear && !_creando)
          TextButton(
            onPressed: () => setState(() => _creando = true),
            child: const Text('Crear cliente CxC'),
          ),
        if (_creando)
          ElevatedButton(
            onPressed: _guardando ? null : _crear,
            child: const Text('Crear y usar'),
          ),
      ],
    );
  }
}

class CxcSolicitudEsperaScreen extends StatefulWidget {
  final int idOperacion;

  /// Respuesta de la creación: la vista arranca con estado conocido.
  final Map<String, dynamic>? solicitudInicial;
  const CxcSolicitudEsperaScreen({
    super.key,
    required this.idOperacion,
    this.solicitudInicial,
  });

  @override
  State<CxcSolicitudEsperaScreen> createState() =>
      _CxcSolicitudEsperaScreenState();
}

class _CxcSolicitudEsperaScreenState extends State<CxcSolicitudEsperaScreen> {
  Timer? _timer;
  Map<String, dynamic>? _solicitud;
  String? _error;
  bool _consultando = false;

  @override
  void initState() {
    super.initState();
    _solicitud = widget.solicitudInicial;
    _timer = Timer.periodic(const Duration(seconds: 4), (_) => _consultar());
    _consultar();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _consultar() async {
    // Una sola consulta a la vez: en redes lentas no se acumulan.
    if (_consultando || !mounted) return;
    _consultando = true;
    try {
      final row = await CxcSolicitudService.porOperacion(widget.idOperacion);
      if (!mounted) return;
      if (row == null) {
        setState(() {
          _error = 'Todavía no hay información de esta solicitud. Se volverá a consultar.';
        });
        return;
      }
      setState(() {
        _solicitud = row;
        _error = null;
      });
      final estado = row['estado']?.toString();
      if (estado == 'aprobada' || estado == 'denegada') {
        _timer?.cancel();
      }
      if (estado == 'aprobada') {
        await OrderService().completarOrdenCxcAprobada(widget.idOperacion);
      }
    } catch (e) {
      debugPrint('No se pudo consultar la solicitud CxC: $e');
      if (!mounted) return;
      setState(() {
        _error = 'No se pudo consultar el estado de la solicitud. Revisa la conexión.';
      });
    } finally {
      _consultando = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final estado = _solicitud?['estado']?.toString();
    final autorizo = _solicitud?['autorizado_por_nombre']?.toString();
    final motivo = _solicitud?['motivo_denegacion']?.toString();
    final cargando = estado == null && _error == null;
    final titulo = switch (estado) {
      'aprobada' => 'Solicitud aprobada',
      'denegada' => 'Solicitud denegada',
      null => cargando ? 'Consultando solicitud…' : 'Estado no disponible',
      _ => 'Esperando aprobación de administración',
    };
    return Scaffold(
      appBar: AppBar(title: const Text('Solicitud de CxC')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        titulo,
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text('Orden #${widget.idOperacion}'),
                      if (cargando) ...[
                        const SizedBox(height: 16),
                        const CircularProgressIndicator(),
                      ],
                      if (autorizo != null && autorizo.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text('Autorizó: $autorizo'),
                      ],
                      if (motivo != null && motivo.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text('Motivo: $motivo'),
                      ],
                      if (_error != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          _error!,
                          style: const TextStyle(color: VentiqHomeTheme.danger),
                        ),
                        TextButton(
                          onPressed: _consultar,
                          child: const Text('Reintentar'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => Navigator.pop(context, estado),
                  child: Text(
                    estado == null || estado == 'pendiente'
                        ? 'Seguir esperando después'
                        : 'Continuar',
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
