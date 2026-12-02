import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../services/puntos_admin_service.dart';
import '../../widgets/app_drawer.dart';

/// Programa global de puntos para el superadmin.
///
/// Gobierna el valor del punto, la caducidad, los topes, los interruptores por
/// app y el pasivo. El servidor es quien manda: esta pantalla solo llama a
/// `public.fn_pts_*` y pinta lo que devuelve.
class PuntosScreen extends StatefulWidget {
  const PuntosScreen({super.key});

  @override
  State<PuntosScreen> createState() => _PuntosScreenState();
}

class _PuntosScreenState extends State<PuntosScreen> {
  static final NumberFormat _entero = NumberFormat('#,###');
  static final NumberFormat _decimal = NumberFormat('#,##0.00');

  static const List<String> _apps = [
    'ventiq',
    'flow',
    'muevete',
    'marketplace',
    'licencer',
  ];

  static const Map<String, String> _nombreApp = {
    'ventiq': 'VentIQ (TPV)',
    'flow': 'Flow (reservas)',
    'muevete': 'Muévete',
    'marketplace': 'Marketplace',
    'licencer': 'Lencería / Express',
  };

  bool _cargando = true;
  String? _error;

  Trazabilidad? _traza;
  PuntosConfig? _config;
  List<EntidadPuntos> _entidades = const [];

  final TextEditingController _valor = TextEditingController();
  final TextEditingController _vigencia = TextEditingController();
  final TextEditingController _tope = TextEditingController();
  final TextEditingController _reclamo = TextEditingController();
  bool _activo = true;
  bool _guardando = false;

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  @override
  void dispose() {
    _valor.dispose();
    _vigencia.dispose();
    _tope.dispose();
    _reclamo.dispose();
    super.dispose();
  }

  Future<void> _cargar() async {
    setState(() {
      _cargando = true;
      _error = null;
    });

    final config = await PuntosAdminService.obtenerConfig();
    final traza = await PuntosAdminService.trazabilidad();
    final entidades = await PuntosAdminService.listarEntidades();

    if (!mounted) return;
    setState(() {
      _config = config;
      _traza = traza;
      _entidades = entidades;
      _cargando = false;

      if (config != null) {
        _valor.text = config.valorPuntoUsd.toString();
        _vigencia.text = config.vigenciaDias.toString();
        _tope.text = config.maxPuntosPorVenta.toString();
        _reclamo.text = config.reclamoVigenciaHoras.toString();
        _activo = config.activo;
      }

      if (config == null) {
        _error = 'No se pudo leer la configuración del programa. '
            '¿Está aplicada la migración 01 y 08?';
      } else if (!traza.ok) {
        _error = traza.motivo ?? 'No se pudo leer el pasivo.';
      }
    });
  }

  Future<void> _guardarConfig() async {
    final config = _config;
    if (config == null) return;

    final valor = double.tryParse(_valor.text.trim());
    final vigencia = int.tryParse(_vigencia.text.trim());
    final tope = int.tryParse(_tope.text.trim());
    final reclamo = int.tryParse(_reclamo.text.trim());

    if (valor == null || valor < 0 ||
        vigencia == null || vigencia <= 0 ||
        tope == null || tope < 0 ||
        reclamo == null || reclamo <= 0) {
      _avisar('Revisa los valores: no puede haber importes negativos ni cero.',
          error: true);
      return;
    }

    setState(() => _guardando = true);

    final r = await PuntosAdminService.guardarConfig(
      config.copyWith(
        activo: _activo,
        valorPuntoUsd: valor,
        vigenciaDias: vigencia,
        maxPuntosPorVenta: tope,
        reclamoVigenciaHoras: reclamo,
      ),
    );

    if (!mounted) return;
    setState(() => _guardando = false);
    _avisar(r.mensaje, error: !r.ok);
    if (r.ok) await _cargar();
  }

  Future<void> _alternarApp(String app, {bool? gana, bool? gasta}) async {
    final actual = _entidades.where((e) => e.app == app && e.idEntidad == null);
    final base = actual.isEmpty ? null : actual.first;

    final r = await PuntosAdminService.guardarEntidad(
      app: app,
      gana: gana ?? base?.gana ?? true,
      gasta: gasta ?? base?.gasta ?? true,
      convierteAMoneda: base?.convierteAMoneda ?? false,
    );

    if (!mounted) return;
    _avisar(r.mensaje, error: !r.ok);
    if (r.ok) await _cargar();
  }

  Future<void> _ajusteManual() async {
    final uuid = TextEditingController();
    final puntos = TextEditingController();
    final motivo = TextEditingController();

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Ajuste manual de puntos'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: uuid,
                decoration: const InputDecoration(
                  labelText: 'UUID del usuario',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: puntos,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Puntos (negativo para restar)',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: motivo,
                decoration: const InputDecoration(
                  labelText: 'Motivo (obligatorio)',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Aplicar'),
          ),
        ],
      ),
    );

    if (ok != true) return;

    final r = await PuntosAdminService.ajustarPuntos(
      uuidUsuario: uuid.text.trim(),
      puntos: int.tryParse(puntos.text.trim()) ?? 0,
      motivo: motivo.text.trim(),
    );
    if (!mounted) return;
    _avisar(r.mensaje, error: !r.ok);
    if (r.ok) await _cargar();
  }

  void _avisar(String mensaje, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(mensaje),
        backgroundColor: error ? Colors.red.shade700 : Colors.green.shade700,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      drawer: const AppDrawer(),
      appBar: AppBar(
        title: const Text('Programa de Puntos'),
        actions: [
          IconButton(
            tooltip: 'Ajuste manual',
            icon: const Icon(Icons.tune),
            onPressed: _config == null ? null : _ajusteManual,
          ),
          IconButton(
            tooltip: 'Recargar',
            icon: const Icon(Icons.refresh),
            onPressed: _cargar,
          ),
        ],
      ),
      body: _cargando
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _cargar,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (_error != null) _bannerError(_error!),
                  if (_traza != null && _traza!.ok) _kpis(_traza!),
                  const SizedBox(height: 16),
                  _configCard(),
                  const SizedBox(height: 16),
                  if (_traza != null && _traza!.ok) ...[
                    _porOrigen(_traza!),
                    const SizedBox(height: 16),
                    _porTienda(_traza!),
                    const SizedBox(height: 16),
                  ],
                  _interruptores(),
                ],
              ),
            ),
    );
  }

  Widget _bannerError(String texto) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFEE2E2),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline, color: Color(0xFFB91C1C)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(texto, style: const TextStyle(color: Color(0xFFB91C1C))),
          ),
        ],
      ),
    );
  }

  Widget _kpis(Trazabilidad t) {
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        _kpi('Puntos emitidos', _entero.format(t.emitidos), Icons.add_circle,
            const Color(0xFF10B981)),
        _kpi('Puntos canjeados', _entero.format(t.canjeados),
            Icons.remove_circle, const Color(0xFFEF4444)),
        _kpi('Saldo vivo', _entero.format(t.saldoVivo), Icons.savings_outlined,
            const Color(0xFF4F46E5)),
        _kpi('Valor en USD', '\$${_decimal.format(t.valorUsdVivo)}',
            Icons.attach_money, const Color(0xFFB78103)),
        _kpi('Vencidos', _entero.format(t.vencidos), Icons.timer_off_outlined,
            const Color(0xFF64748B)),
        _kpi('Ajustes', _entero.format(t.ajustes), Icons.tune,
            const Color(0xFF0EA5E9)),
      ],
    );
  }

  /// `gasta` configurado para la app a nivel global (`id_entidad` nulo).
  /// Por defecto `true`: sin fila, la app puede gastar.
  bool _gastaDe(String app) {
    for (final e in _entidades) {
      if (e.app == app && e.idEntidad == null) return e.gasta;
    }
    return true;
  }

  Widget _kpi(String titulo, String valor, IconData icono, Color color) {
    return Container(
      width: 190,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icono, size: 20, color: color),
          const SizedBox(height: 8),
          Text(
            valor,
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
          ),
          Text(titulo,
              style: const TextStyle(fontSize: 12, color: Color(0xFF64748B))),
        ],
      ),
    );
  }

  Widget _configCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Text('Configuración global',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const Spacer(),
                Switch(
                  value: _activo,
                  onChanged: _config == null
                      ? null
                      : (v) => setState(() => _activo = v),
                ),
                const Text('Activo'),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                _campo(_valor, 'Valor del punto (USD)', 180),
                _campo(_vigencia, 'Caducidad (días)', 160),
                _campo(_tope, 'Tope de puntos por venta', 200),
                _campo(_reclamo, 'Vigencia del QR de reclamo (horas)', 240),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF7ED),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Text(
                'Cambiar el valor del punto NO revaloriza lo ya emitido: cada lote '
                'guardó su valor al generarse. Bajar la tasa reduce lo que valdrá '
                'lo que se gane desde ahora, no lo que el cliente ya tiene.',
                style: TextStyle(fontSize: 12, color: Color(0xFF92400E)),
              ),
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                onPressed: _guardando || _config == null ? null : _guardarConfig,
                child: Text(_guardando ? 'Guardando…' : 'Guardar configuración'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _campo(TextEditingController c, String label, double ancho) {
    return SizedBox(
      width: ancho,
      child: TextField(
        controller: c,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
      ),
    );
  }

  Widget _porOrigen(Trazabilidad t) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('De dónde vienen los puntos',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            if (t.porOrigen.isEmpty)
              const Text('Sin movimientos todavía.',
                  style: TextStyle(color: Color(0xFF64748B))),
            for (final o in t.porOrigen)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Expanded(child: Text(o.etiqueta)),
                    Text(_entero.format(o.puntos),
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _porTienda(Trazabilidad t) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Por tienda (quién emite y quién canjea)',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            const Text(
              'Informativo: no calcula deuda entre entidades.',
              style: TextStyle(fontSize: 11, color: Color(0xFF64748B)),
            ),
            const SizedBox(height: 8),
            if (t.porTienda.isEmpty)
              const Text('Sin movimientos todavía.',
                  style: TextStyle(color: Color(0xFF64748B)))
            else
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: DataTable(
                  columns: const [
                    DataColumn(label: Text('Tienda')),
                    DataColumn(label: Text('Emitidos'), numeric: true),
                    DataColumn(label: Text('Canjeados'), numeric: true),
                    DataColumn(label: Text('Saldo vivo'), numeric: true),
                  ],
                  rows: [
                    for (final r in t.porTienda)
                      DataRow(cells: [
                        DataCell(Text(r.tienda)),
                        DataCell(Text(_entero.format(r.emitidos))),
                        DataCell(Text(_entero.format(r.canjeados))),
                        DataCell(Text(_entero.format(r.saldo))),
                      ]),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _interruptores() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Interruptores por app',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            const Text(
              'Si una app tiene "gasta" apagado, sus productos no se podrán pagar '
              'con puntos.',
              style: TextStyle(fontSize: 11, color: Color(0xFF64748B)),
            ),
            const SizedBox(height: 8),
            for (final app in _apps)
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(_nombreApp[app] ?? app),
                subtitle: Text(
                  _entidades
                          .where((e) => e.app == app && e.idEntidad == null)
                          .isEmpty
                      ? 'Sin configurar: gana y gasta activos por defecto'
                      : 'Configurado',
                  style: const TextStyle(fontSize: 11),
                ),
                value: _gastaDe(app),
                onChanged: (v) => _alternarApp(app, gasta: v),
              ),
          ],
        ),
      ),
    );
  }
}
