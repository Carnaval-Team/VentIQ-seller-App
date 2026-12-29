import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../config/app_colors.dart';
import '../models/fondo_inversion.dart';
import '../services/fondo_inversion_service.dart';
import '../services/user_preferences_service.dart';
import '../widgets/admin_drawer.dart';
import '../widgets/fdi_inversores_section.dart';
import '../widgets/fdi_liquidacion_detalle_dialog.dart';
import 'fondo_inversion/fondo_inversiones_tab.dart';
import 'fondo_inversion/fondo_resumen_tab.dart';
import '../widgets/admin_navigation_chrome.dart';

/// Vista principal del Fondo de Inversión (solo gerente).
/// Tabs: Resumen · Inversiones · Saldos · Movimientos · Liquidaciones ·
/// Transferencias · Ganancia · Configuración.
class FondoInversionScreen extends StatefulWidget {
  const FondoInversionScreen({super.key});

  @override
  State<FondoInversionScreen> createState() => _FondoInversionScreenState();
}

class _FondoInversionScreenState extends State<FondoInversionScreen>
    with SingleTickerProviderStateMixin {
  final _service = FondoInversionService();
  late final TabController _tabs;

  int? _idTienda;
  bool _loading = true;
  String? _error;

  FdiSaldosResult _saldos = const FdiSaldosResult([], {});
  List<FdiMovimiento> _movimientos = [];
  List<FdiLiquidacion> _liquidaciones = [];
  List<FdiTransferencia> _transferencias = [];
  List<FdiCuenta> _cuentas = [];
  List<Map<String, dynamic>> _inversores = [];
  /// Repartos de ganancia (pendientes y pagados) para el resumen en Saldos.
  List<Map<String, dynamic>> _repartos = [];
  List<Map<String, dynamic>> _medios = [];
  List<String> _monedas = [];
  final _diasCtrl = TextEditingController(text: '15');
  final _diasFocus = FocusNode();
  String? _diasError;
  bool _guardandoDias = false;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 8, vsync: this);
    _tabs.addListener(() {
      // Reconstruye el FAB al cambiar de tab (Transferir).
      if (mounted) setState(() {});
    });
    _load();
  }

  @override
  void dispose() {
    _tabs.dispose();
    _diasCtrl.dispose();
    _diasFocus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      _idTienda ??= await UserPreferencesService().getIdTienda();
      final id = _idTienda;
      if (id == null) throw Exception('Sin tienda asignada');
      final r = await Future.wait([
        _service.saldos(id),
        _service.movimientos(id),
        _service.listLiquidaciones(id),
        _service.listTransferencias(id),
        _service.listCuentas(id),
        _service.listMediosPago(),
        _service.listMonedas(),
        _service.getDiasAlertaRevision(id),
        _service.listInversores(id),
        _service.historialInversores(id),
      ]);
      if (!mounted) return;
      final dias = r[7] as int;
      if (!_diasFocus.hasFocus) _diasCtrl.text = '$dias';
      setState(() {
        _saldos = r[0] as FdiSaldosResult;
        _movimientos = r[1] as List<FdiMovimiento>;
        _liquidaciones = r[2] as List<FdiLiquidacion>;
        _transferencias = r[3] as List<FdiTransferencia>;
        _cuentas = r[4] as List<FdiCuenta>;
        _medios = r[5] as List<Map<String, dynamic>>;
        _monedas = r[6] as List<String>;
        _inversores = r[8] as List<Map<String, dynamic>>;
        _repartos = r[9] as List<Map<String, dynamic>>;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  String _conceptoDe(int idCuenta) {
    final c = _cuentas.where((x) => x.id == idCuenta).firstOrNull;
    final id = c?.idInversor;
    for (final inv in _inversores) {
      if ((inv['id'] as num?)?.toInt() == id) {
        return inv['nombre']?.toString() ?? '';
      }
    }
    return '';
  }

  String _cuentaNombre(int id) =>
      _cuentas.where((x) => x.id == id).firstOrNull?.nombre ?? '#$id';

  String _medioNombre(int? id) =>
      _medios
          .where((m) => (m['id'] as num?)?.toInt() == id)
          .firstOrNull?['denominacion']
          ?.toString() ??
      (id?.toString() ?? '');

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        title: const Text(
          'Fondo de Inversión',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
        ),
        backgroundColor: AppColors.primary,
        iconTheme: const IconThemeData(color: Colors.white),
        actions: const [EndDrawerButton()],
        bottom: TabBar(
          controller: _tabs,
          isScrollable: true,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white70,
          indicatorColor: Colors.white,
          tabs: const [
            Tab(text: 'Resumen'),
            Tab(text: 'Inversiones'),
            Tab(text: 'Saldos'),
            Tab(text: 'Movimientos'),
            Tab(text: 'Liquidaciones'),
            Tab(text: 'Transferencias'),
            Tab(text: 'Ganancia disponible por cobrar'),
            Tab(text: 'Config'),
          ],
        ),
      ),
      endDrawer: const AdminDrawer(),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(color: AppColors.primary),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: _error != null
                  ? LayoutBuilder(
                      builder: (ctx, c) => SingleChildScrollView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(minHeight: c.maxHeight),
                          child: Center(child: Text('Error: $_error')),
                        ),
                      ),
                    )
                  : TabBarView(
                      controller: _tabs,
                      children: [
                        FondoResumenTab(
                          idTienda: _idTienda,
                          onIrASaldos: () {
                            _load();
                            _tabs.animateTo(2);
                          },
                          onIrAInversiones: () {
                            _tabs.animateTo(1);
                          },
                          onIrAInversores: () {
                            _load();
                            _tabs.animateTo(6);
                          },
                          onDatosCambiaron: _load,
                        ),
                        FondoInversionesTab(idTienda: _idTienda),
                        _tabSaldos(),
                        _tabMovimientos(),
                        _tabLiquidaciones(),
                        _tabTransferencias(),
                        _tabInversores(),
                        _tabConfig(),
                      ],
                    ),
            ),
      floatingActionButton: _fab(),
    );
  }

  Widget? _fab() {
    final i = _tabs.index;
    // 0 Resumen · 1 Inversiones · 2 Saldos · 3 Movimientos · 4 Liquidaciones
    // 5 Transferencias
    if (i == 5) {
      return FloatingActionButton.extended(
        onPressed: _nuevaTransferencia,
        icon: const Icon(Icons.swap_horiz),
        label: const Text('Transferir'),
      );
    }
    return null;
  }

  // ==========================================================================
  // Layout helpers — jerarquía compartida entre tabs operativos
  // ==========================================================================

  static const _padTab = EdgeInsets.fromLTRB(16, 16, 16, 32);
  static const _gapSection = 24.0;
  static const _gapGroup = 12.0;

  Widget _fdiPanel({required List<Widget> children}) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ),
      ),
    );
  }

  Widget _fdiMonto(
    String label,
    String valor, {
    Color? color,
    double valueFontSize = 18,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 13,
            color: AppColors.textSecondary,
            height: 1.2,
          ),
        ),
        Text(
          valor,
          style: TextStyle(
            fontSize: valueFontSize,
            fontWeight: FontWeight.w700,
            color: color ?? AppColors.textPrimary,
            height: 1.25,
            fontFeatures: _cifras,
          ),
        ),
      ],
    );
  }

  Widget _fdiSeccion(String titulo) {
    return Text(
      titulo,
      style: const TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w700,
        color: AppColors.textPrimary,
      ),
    );
  }

  Widget _fdiMeta(String texto) {
    return Text(
      texto,
      style: const TextStyle(
        fontSize: 13,
        height: 1.35,
        color: AppColors.textSecondary,
      ),
    );
  }

  Widget _fdiVacio(String texto) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: Center(
        child: Text(
          texto,
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontSize: 14,
            height: 1.4,
            color: AppColors.textSecondary,
          ),
        ),
      ),
    );
  }

  // ==========================================================================
  // SALDOS
  // ==========================================================================

  /// Miles con espacio (`1 234.50`), igual que el resumen del Fondo.
  String _fmtEspacio(num value) {
    final negativo = value < 0;
    final texto = value.abs().toStringAsFixed(2);
    final partes = texto.split('.');
    final entero = partes.first;
    final buffer = StringBuffer();
    for (var i = 0; i < entero.length; i++) {
      if (i > 0 && (entero.length - i) % 3 == 0) buffer.write(' ');
      buffer.write(entero[i]);
    }
    return '${negativo ? '-' : ''}$buffer.${partes.last}';
  }

  /// Saldos agrupados por inversor, con total por moneda.
  List<_SaldoPorInversor> _saldosAgrupadosPorInversor() {
    final idInversorDeCuenta = <int, int>{
      for (final c in _cuentas)
        if (c.idInversor != null) c.id: c.idInversor!,
    };
    final grupos = <int, _SaldoPorInversor>{};

    void asegurar(int idInversor, String nombre) {
      grupos.putIfAbsent(
        idInversor,
        () => _SaldoPorInversor(idInversor: idInversor, nombre: nombre),
      );
    }

    for (final inv in _inversores) {
      if (inv['activo'] == false) continue;
      final id = (inv['id'] as num?)?.toInt();
      if (id == null) continue;
      asegurar(id, inv['nombre']?.toString() ?? 'Inversor');
    }

    for (final s in _saldos.saldos) {
      if (s.saldo.abs() <= 0.009) continue;
      final idInv = idInversorDeCuenta[s.idCuenta];
      if (idInv == null) continue;
      asegurar(idInv, s.concepto.isEmpty ? 'Inversor' : s.concepto);
      final g = grupos[idInv]!;
      g.porMoneda[s.moneda] = (g.porMoneda[s.moneda] ?? 0) + s.saldo;
      g.filas.add(s);
    }

    // Inversores con cuenta activa pero sin filas de saldo.
    for (final c in _cuentas) {
      if (!c.activo || c.idInversor == null) continue;
      asegurar(c.idInversor!, _conceptoDe(c.id).isEmpty ? 'Inversor' : _conceptoDe(c.id));
    }

    final out = grupos.values.toList()
      ..sort((a, b) => a.nombre.toLowerCase().compareTo(b.nombre.toLowerCase()));
    return out;
  }

  Widget _tabSaldos() {
    final grupos = _saldosAgrupadosPorInversor();
    final totalesMap = <String, double>{};
    for (final g in grupos) {
      for (final e in g.porMoneda.entries) {
        totalesMap[e.key] = (totalesMap[e.key] ?? 0) + e.value;
      }
    }
    final totales = totalesMap.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final nConSaldo = grupos.where((g) => g.tieneSaldo).length;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: _padTab,
      children: [
        _fdiSeccion('Disponible'),
        const SizedBox(height: 4),
        _fdiMeta(
          nConSaldo == 0
              ? 'Totales por moneda en el fondo.'
              : 'Totales por moneda · $nConSaldo '
                    '${nConSaldo == 1 ? 'inversor con saldo' : 'inversores con saldo'}.',
        ),
        const SizedBox(height: _gapGroup),
        if (totales.isEmpty)
          _fdiPanel(
            children: [
              Text(
                '0.00',
                style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              _fdiMeta('Sin saldos registrados todavía.'),
            ],
          )
        else
          _fdiPanel(
            children: [
              Wrap(
                spacing: 32,
                runSpacing: 16,
                children: [
                  for (final e in totales)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ExcludeSemantics(
                          child: Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              color: _colorMoneda(e.key).withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(
                              _iconoMoneda(e.key),
                              size: 24,
                              color: _colorMoneda(e.key),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        _fdiMonto(
                          e.key,
                          _fmtEspacio(e.value),
                          valueFontSize: 28,
                        ),
                      ],
                    ),
                ],
              ),
            ],
          ),
        const SizedBox(height: _gapGroup),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _dialogoIngreso,
                icon: const Icon(Icons.add),
                label: const Text('Ingreso'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _dialogoGasto,
                icon: const Icon(Icons.remove),
                label: const Text('Gasto'),
              ),
            ),
          ],
        ),
        const SizedBox(height: _gapGroup),
        if (grupos.isEmpty)
          _fdiVacio('Sin inversores activos. Configúralos en Inversores.')
        else
          LayoutBuilder(
            builder: (context, constraints) {
              const gap = 12.0;
              const minCardWidth = 280.0;
              final cols = (constraints.maxWidth / (minCardWidth + gap))
                  .floor()
                  .clamp(1, grupos.length);
              final cardWidth =
                  (constraints.maxWidth - gap * (cols - 1)) / cols;
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final g in grupos)
                    SizedBox(width: cardWidth, child: _cardSaldoInversor(g)),
                ],
              );
            },
          ),
        const SizedBox(height: _gapSection),
        _resumenPagosSaldos(),
      ],
    );
  }

  /// Totales de ganancia liquidada: pendiente de pago vs ya pagado.
  ({
    Map<String, double> pendiente,
    Map<String, double> pagado,
    List<({String nombre, Map<String, double> monedas})> porInversor,
    int nPendientes,
    int nPagados,
  }) _resumenRepartos() {
    final pendiente = <String, double>{};
    final pagado = <String, double>{};
    final porInv = <int, ({String nombre, Map<String, double> monedas})>{};
    var nPendientes = 0;
    var nPagados = 0;

    for (final r in _repartos) {
      final monto = (r['monto'] as num?)?.toDouble() ?? 0;
      if (monto <= 0.009) continue;
      final moneda = (r['moneda']?.toString() ?? 'CUP').trim().toUpperCase();
      final claveMoneda = moneda.isEmpty ? 'CUP' : moneda;
      final estaPagado = r['pagado_at'] != null;
      if (estaPagado) {
        nPagados++;
        pagado[claveMoneda] = (pagado[claveMoneda] ?? 0) + monto;
      } else {
        nPendientes++;
        pendiente[claveMoneda] = (pendiente[claveMoneda] ?? 0) + monto;
        final id = (r['id_inversor'] as num?)?.toInt();
        if (id == null) continue;
        var nombre = r['nombre_snapshot']?.toString();
        if (nombre == null || nombre.isEmpty) {
          nombre = 'Inversor';
          for (final inv in _inversores) {
            if ((inv['id'] as num?)?.toInt() == id) {
              nombre = inv['nombre']?.toString() ?? 'Inversor';
              break;
            }
          }
        }
        final prev = porInv.putIfAbsent(
          id,
          () => (nombre: nombre!, monedas: <String, double>{}),
        );
        prev.monedas[claveMoneda] = (prev.monedas[claveMoneda] ?? 0) + monto;
      }
    }

    final lista = porInv.values.toList()
      ..sort(
        (a, b) => a.nombre.toLowerCase().compareTo(b.nombre.toLowerCase()),
      );
    return (
      pendiente: pendiente,
      pagado: pagado,
      porInversor: lista,
      nPendientes: nPendientes,
      nPagados: nPagados,
    );
  }

  Widget _resumenPagosSaldos() {
    final r = _resumenRepartos();
    final pend = r.pendiente.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final pag = r.pagado.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: _fdiSeccion('Pagos a inversores')),
            TextButton(
              onPressed: () => _tabs.animateTo(6),
              child: const Text('Ver pagos'),
            ),
          ],
        ),
        const SizedBox(height: 4),
        _fdiMeta(
          r.nPendientes == 0 && r.nPagados == 0
              ? 'Ganancias liquidadas: pendientes de pago y ya abonadas.'
              : '${r.nPendientes} pendiente${r.nPendientes == 1 ? '' : 's'} · '
                    '${r.nPagados} pagado${r.nPagados == 1 ? '' : 's'}.',
        ),
        const SizedBox(height: _gapGroup),
        if (r.nPendientes == 0 && r.nPagados == 0)
          _fdiPanel(
            children: [
              _fdiMeta('Todavía no hay repartos de ganancia.'),
            ],
          )
        else
          _fdiPanel(
            children: [
              Text(
                'Pendiente de pagar',
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  color: AppColors.warning,
                ),
              ),
              const SizedBox(height: 8),
              if (pend.isEmpty)
                _fdiMeta('Nada pendiente.')
              else ...[
                Wrap(
                  spacing: 24,
                  runSpacing: 8,
                  children: [
                    for (final e in pend)
                      _fdiMonto(
                        e.key,
                        _fmtEspacio(e.value),
                        color: AppColors.warning,
                      ),
                  ],
                ),
                if (r.porInversor.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  const Divider(height: 1, color: AppColors.border),
                  const SizedBox(height: 8),
                  for (final inv in r.porInversor) ...[
                    Text(
                      inv.nombre,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    for (final e
                        in (inv.monedas.entries.toList()
                          ..sort((a, b) => a.key.compareTo(b.key))))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 2),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                e.key,
                                style: const TextStyle(
                                  color: AppColors.textSecondary,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            Text(
                              _fmtEspacio(e.value),
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                color: AppColors.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 8),
                  ],
                ],
              ],
              const Divider(height: 1, color: AppColors.border),
              const SizedBox(height: 12),
              const Text(
                'Ya pagado',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: AppColors.success,
                ),
              ),
              const SizedBox(height: 8),
              if (pag.isEmpty)
                _fdiMeta('Aún no hay pagos registrados.')
              else
                Wrap(
                  spacing: 24,
                  runSpacing: 8,
                  children: [
                    for (final e in pag)
                      _fdiMonto(
                        e.key,
                        _fmtEspacio(e.value),
                        color: AppColors.success,
                      ),
                  ],
                ),
            ],
          ),
      ],
    );
  }

  static IconData _iconoMoneda(String moneda) {
    switch (moneda.trim().toUpperCase()) {
      case 'USD':
        return Icons.attach_money;
      case 'EUR':
        return Icons.euro;
      case 'CUP':
        return Icons.payments_outlined;
      default:
        return Icons.currency_exchange;
    }
  }

  static Color _colorMoneda(String moneda) {
    switch (moneda.trim().toUpperCase()) {
      case 'USD':
        return AppColors.success;
      case 'EUR':
        return const Color(0xFF7C3AED);
      default:
        return AppColors.primary;
    }
  }

  static IconData _iconoMedio(String medio) {
    final m = medio.toLowerCase();
    if (m.contains('efectivo') || m.contains('cash')) {
      return Icons.payments_outlined;
    }
    if (m.contains('transfer') || m.contains('banco') || m.contains('bancari')) {
      return Icons.account_balance_outlined;
    }
    if (m.contains('tarjeta') || m.contains('card')) {
      return Icons.credit_card;
    }
    if (m.contains('zelle') ||
        m.contains('digital') ||
        m.contains('qvapay') ||
        m.contains('móvil') ||
        m.contains('movil')) {
      return Icons.phone_iphone;
    }
    return Icons.account_balance_wallet_outlined;
  }

  static const _cifras = [FontFeature.tabularFigures()];

  Widget _cardSaldoInversor(_SaldoPorInversor g) {
    final monedas = g.porMoneda.entries
        .where((e) => e.value.abs() > 0.009)
        .toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final inicial = g.nombre.trim().isEmpty
        ? '?'
        : g.nombre.trim().characters.first.toUpperCase();
    final acento = g.tieneSaldo ? AppColors.primary : AppColors.border;

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(height: 3, color: acento),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    ExcludeSemantics(
                      child: CircleAvatar(
                        radius: 18,
                        backgroundColor: AppColors.primary.withValues(alpha: 0.10),
                        child: Text(
                          inicial,
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            color: AppColors.primary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        g.nombre,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 16,
                          color: AppColors.textPrimary,
                          height: 1.25,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (monedas.isEmpty)
                  Row(
                    children: [
                      const ExcludeSemantics(
                        child: Icon(
                          Icons.account_balance_wallet_outlined,
                          size: 18,
                          color: AppColors.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: _fdiMeta('Sin saldo en el fondo')),
                    ],
                  )
                else
                  for (var i = 0; i < monedas.length; i++) ...[
                    if (i > 0)
                      const Divider(height: 20, color: AppColors.border),
                    _bloqueMonedaInversor(g, monedas[i].key, monedas[i].value),
                  ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _bloqueMonedaInversor(
    _SaldoPorInversor g,
    String moneda,
    double total,
  ) {
    final color = _colorMoneda(moneda);
    final porMedio = <String, double>{};
    for (final s in g.filas) {
      if (s.moneda != moneda) continue;
      final medio = s.medioPago.trim().isEmpty ? 'Sin medio' : s.medioPago.trim();
      porMedio[medio] = (porMedio[medio] ?? 0) + s.saldo;
    }
    final medios = porMedio.entries.where((e) => e.value.abs() > 0.009).toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            ExcludeSemantics(
              child: Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(_iconoMoneda(moneda), size: 18, color: color),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    moneda,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.4,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      _fmtEspacio(total),
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: total < 0 ? AppColors.error : AppColors.textPrimary,
                        fontFeatures: _cifras,
                        height: 1.2,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (total > 0.009)
              Tooltip(
                message: 'Extraer $moneda de ${g.nombre}',
                child: TextButton.icon(
                  onPressed: () {
                    final fila = g.filaParaExtraer(moneda);
                    if (fila != null) _dialogoExtraccion(fila);
                  },
                  icon: const Icon(Icons.north_east, size: 16),
                  label: const Text('Extraer'),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                ),
              ),
          ],
        ),
        if (medios.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final m in medios)
                Semantics(
                  label: '${m.key}: ${_fmtEspacio(m.value)} $moneda',
                  child: ExcludeSemantics(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.background,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: AppColors.border),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _iconoMedio(m.key),
                            size: 14,
                            color: AppColors.textSecondary,
                          ),
                          const SizedBox(width: 4),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 110),
                            child: Text(
                              m.key,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            _fmtEspacio(m.value),
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textPrimary,
                              fontFeatures: _cifras,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }

  InputDecoration _decoMontoConMoneda({
    required String moneda,
    required bool enabled,
    required ValueChanged<String> onMoneda,
  }) {
    return InputDecoration(
      labelText: 'Monto',
      border: const OutlineInputBorder(),
      prefixIconConstraints: const BoxConstraints(minWidth: 0, minHeight: 0),
      prefix: Padding(
        padding: const EdgeInsets.only(right: 8),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            value: moneda,
            isDense: true,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
            items: [
              for (final mo in _monedas.isNotEmpty ? _monedas : const ['CUP'])
                DropdownMenuItem(value: mo, child: Text(mo)),
            ],
            onChanged: enabled
                ? (v) {
                    if (v != null) onMoneda(v);
                  }
                : null,
          ),
        ),
      ),
    );
  }

  Future<void> _dialogoIngreso() async {
    FdiCuenta? cuenta;
    int? medio = _medios.isNotEmpty
        ? (_medios.first['id'] as num).toInt()
        : null;
    String moneda = _monedas.isNotEmpty ? _monedas.first : 'CUP';
    final montoCtrl = TextEditingController();
    final motivoCtrl = TextEditingController();
    final form = GlobalKey<FormState>();
    final idem = _service.newIdempotencyKey();
    var guardando = false;
    String? error;

    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          Future<void> guardar() async {
            if (guardando) return;
            error = null;
            if (!(form.currentState?.validate() ?? false)) {
              setD(() {});
              return;
            }
            final monto = double.parse(montoCtrl.text.replaceAll(',', '.'));
            setD(() => guardando = true);
            try {
              await _service.ingresoManual(
                idTienda: _idTienda!,
                idCuenta: cuenta!.id,
                idMedioPago: medio!,
                moneda: moneda,
                monto: monto,
                motivo: motivoCtrl.text.trim().isEmpty
                    ? null
                    : motivoCtrl.text.trim(),
                idempotencyKey: idem,
              );
              if (ctx.mounted) Navigator.pop(ctx, true);
            } catch (e) {
              if (ctx.mounted) {
                setD(() {
                  guardando = false;
                  error = '$e';
                });
              }
            }
          }

          return AlertDialog(
            title: const Text('Ingreso'),
            content: SizedBox(
              width: 420,
              child: Form(
                key: form,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        'Suma dinero a una cuenta del fondo. Usa esto también para correcciones positivas.',
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.4,
                          color: AppColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 16),
                      DropdownButtonFormField<FdiCuenta>(
                        initialValue: cuenta,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Cuenta',
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          for (final c in _cuentas.where((c) => c.activo))
                            DropdownMenuItem(
                              value: c,
                              child: Text(
                                '${_conceptoDe(c.id)} · ${c.nombre}',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: guardando
                            ? null
                            : (v) => setD(() => cuenta = v),
                        validator: (v) =>
                            v == null ? 'Selecciona una cuenta' : null,
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<int>(
                        initialValue: medio,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Medio de pago',
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          for (final m in _medios)
                            DropdownMenuItem(
                              value: (m['id'] as num).toInt(),
                              child: Text(
                                m['denominacion']?.toString() ?? '',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: guardando
                            ? null
                            : (v) => setD(() => medio = v),
                        validator: (v) =>
                            v == null ? 'Selecciona un medio' : null,
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: montoCtrl,
                        enabled: !guardando,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        textInputAction: TextInputAction.next,
                        decoration: _decoMontoConMoneda(
                          moneda: moneda,
                          enabled: !guardando,
                          onMoneda: (v) => setD(() => moneda = v),
                        ),
                        validator: (s) {
                          final monto = double.tryParse(
                            (s ?? '').replaceAll(',', '.'),
                          );
                          if (monto == null || !monto.isFinite || monto <= 0) {
                            return 'Indica un monto mayor que cero';
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: motivoCtrl,
                        enabled: !guardando,
                        textInputAction: TextInputAction.done,
                        onFieldSubmitted: (_) => guardar(),
                        decoration: const InputDecoration(
                          labelText: 'Motivo',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      if (error != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          error!,
                          style: const TextStyle(
                            color: AppColors.error,
                            height: 1.35,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            actions: [
          const EndDrawerButton(),
              TextButton(
                onPressed: guardando ? null : () => Navigator.pop(ctx, false),
                child: const Text('Cancelar'),
              ),
              FilledButton(
                onPressed: guardando ? null : guardar,
                child: Text(guardando ? 'Guardando…' : 'Guardar'),
              ),
            ],
          );
        },
      ),
    );
    montoCtrl.dispose();
    motivoCtrl.dispose();
    if (ok == true) _load();
  }

  Future<void> _dialogoGasto() async {
    FdiCuenta? cuenta;
    int? medio = _medios.isNotEmpty
        ? (_medios.first['id'] as num).toInt()
        : null;
    String moneda = _monedas.isNotEmpty ? _monedas.first : 'CUP';
    final montoCtrl = TextEditingController();
    final destinoCtrl = TextEditingController();
    final motivoCtrl = TextEditingController();
    final form = GlobalKey<FormState>();
    final idem = _service.newIdempotencyKey();
    var guardando = false;
    String? error;

    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          Future<void> guardar() async {
            if (guardando) return;
            error = null;
            if (!(form.currentState?.validate() ?? false)) {
              setD(() {});
              return;
            }
            final monto = double.parse(montoCtrl.text.replaceAll(',', '.'));
            setD(() => guardando = true);
            try {
              await _service.gasto(
                idTienda: _idTienda!,
                idCuenta: cuenta!.id,
                idMedioPago: medio!,
                moneda: moneda,
                monto: monto,
                destino: destinoCtrl.text.trim(),
                motivo: motivoCtrl.text.trim().isEmpty
                    ? null
                    : motivoCtrl.text.trim(),
                idempotencyKey: idem,
              );
              if (ctx.mounted) Navigator.pop(ctx, true);
            } catch (e) {
              if (ctx.mounted) {
                setD(() {
                  guardando = false;
                  error = '$e';
                });
              }
            }
          }

          return AlertDialog(
            title: const Text('Gasto'),
            content: SizedBox(
              width: 420,
              child: Form(
                key: form,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        'Descuenta dinero del fondo hacia un destino que no sea una inversión. Requiere saldo disponible.',
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.4,
                          color: AppColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 16),
                      DropdownButtonFormField<FdiCuenta>(
                        initialValue: cuenta,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Cuenta',
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          for (final c in _cuentas.where((c) => c.activo))
                            DropdownMenuItem(
                              value: c,
                              child: Text(
                                '${_conceptoDe(c.id)} · ${c.nombre}',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: guardando
                            ? null
                            : (v) => setD(() => cuenta = v),
                        validator: (v) =>
                            v == null ? 'Selecciona una cuenta' : null,
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<int>(
                        initialValue: medio,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Medio de pago',
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          for (final m in _medios)
                            DropdownMenuItem(
                              value: (m['id'] as num).toInt(),
                              child: Text(
                                m['denominacion']?.toString() ?? '',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: guardando
                            ? null
                            : (v) => setD(() => medio = v),
                        validator: (v) =>
                            v == null ? 'Selecciona un medio' : null,
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: montoCtrl,
                        enabled: !guardando,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        textInputAction: TextInputAction.next,
                        decoration: _decoMontoConMoneda(
                          moneda: moneda,
                          enabled: !guardando,
                          onMoneda: (v) => setD(() => moneda = v),
                        ),
                        validator: (s) {
                          final monto = double.tryParse(
                            (s ?? '').replaceAll(',', '.'),
                          );
                          if (monto == null || !monto.isFinite || monto <= 0) {
                            return 'Indica un monto mayor que cero';
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: destinoCtrl,
                        enabled: !guardando,
                        textInputAction: TextInputAction.next,
                        decoration: const InputDecoration(
                          labelText: 'Destino',
                          hintText: 'Ej. alquiler, servicios, proveedor',
                          border: OutlineInputBorder(),
                        ),
                        validator: (s) => s == null || s.trim().isEmpty
                            ? 'Indica el destino del gasto'
                            : null,
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: motivoCtrl,
                        enabled: !guardando,
                        textInputAction: TextInputAction.done,
                        onFieldSubmitted: (_) => guardar(),
                        decoration: const InputDecoration(
                          labelText: 'Detalle (opcional)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      if (error != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          error!,
                          style: const TextStyle(
                            color: AppColors.error,
                            height: 1.35,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: guardando ? null : () => Navigator.pop(ctx, false),
                child: const Text('Cancelar'),
              ),
              FilledButton(
                onPressed: guardando ? null : guardar,
                child: Text(guardando ? 'Guardando…' : 'Registrar gasto'),
              ),
            ],
          );
        },
      ),
    );
    montoCtrl.dispose();
    destinoCtrl.dispose();
    motivoCtrl.dispose();
    if (ok == true) _load();
  }

  // ==========================================================================
  // MOVIMIENTOS
  // ==========================================================================

  Widget _tabMovimientos() {
    if (_movimientos.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: _padTab,
        children: [_fdiVacio('Sin movimientos todavía.')],
      );
    }
    final filas = <Object>[];
    String? diaActual;
    for (final m in _movimientos) {
      final dia = m.createdAt != null
          ? DateFormat('dd/MM/yyyy').format(m.createdAt!)
          : 'Sin fecha';
      if (dia != diaActual) {
        filas.add(dia);
        diaActual = dia;
      }
      filas.add(m);
    }
    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: _padTab,
      itemCount: filas.length,
      itemBuilder: (_, i) {
        final f = filas[i];
        if (f is String) {
          return Padding(
            padding: EdgeInsets.only(top: i == 0 ? 0 : 16, bottom: 8),
            child: Semantics(
              header: true,
              child: Text(
                f,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.6,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: _cardMovimiento(f as FdiMovimiento),
        );
      },
    );
  }

  static ({String label, IconData icono, Color color}) _tipoMovimiento(
    String tipo,
  ) {
    const azul = AppColors.primary;
    const verde = AppColors.success;
    const naranja = AppColors.warning;
    const rojo = AppColors.error;
    const morado = Color(0xFF7C3AED);
    const gris = AppColors.textSecondary;
    switch (tipo) {
      case 'liquidacion':
        return (label: 'Liquidación', icono: Icons.receipt_long_outlined, color: azul);
      case 'devolucion_capital':
        return (label: 'Devolución de capital', icono: Icons.keyboard_return, color: verde);
      case 'reparto_ganancia':
        return (label: 'Reparto de ganancia', icono: Icons.pie_chart_outline, color: morado);
      case 'abono_inversor':
        return (label: 'Aporte del inversor', icono: Icons.savings_outlined, color: verde);
      case 'ingreso_manual':
        return (label: 'Ingreso', icono: Icons.add_circle_outline, color: verde);
      case 'gasto':
        return (label: 'Gasto', icono: Icons.remove_circle_outline, color: rojo);
      case 'retiro':
        return (label: 'Retiro', icono: Icons.north_east, color: naranja);
      case 'extraccion_inversion':
        return (label: 'Extracción para inversión', icono: Icons.inventory_2_outlined, color: naranja);
      case 'devolucion_inversion':
        return (label: 'Devolución de inversión', icono: Icons.undo, color: verde);
      case 'pago_compra':
        return (label: 'Pago de compra', icono: Icons.shopping_cart_outlined, color: naranja);
      case 'devolucion_compra':
        return (label: 'Devolución de compra', icono: Icons.remove_shopping_cart_outlined, color: verde);
      case 'transferencia_salida':
        return (label: 'Transferencia enviada', icono: Icons.call_made, color: naranja);
      case 'transferencia_entrada':
        return (label: 'Transferencia recibida', icono: Icons.call_received, color: verde);
      case 'comision_transferencia':
        return (label: 'Comisión de transferencia', icono: Icons.percent, color: rojo);
      case 'ajuste':
        return (label: 'Ajuste', icono: Icons.tune, color: gris);
      case 'ajuste_correccion':
        return (label: 'Corrección', icono: Icons.edit_note, color: gris);
      default:
        final t = tipo.replaceAll('_', ' ').trim();
        return (
          label: t.isEmpty ? 'Movimiento' : '${t[0].toUpperCase()}${t.substring(1)}',
          icono: Icons.swap_vert,
          color: gris,
        );
    }
  }

  Widget _cardMovimiento(FdiMovimiento m) {
    final tipo = _tipoMovimiento(m.tipo);
    final neg = m.monto < 0;
    final hora = m.createdAt != null
        ? DateFormat('HH:mm').format(m.createdAt!)
        : null;
    final quien = [
      if (m.concepto.trim().isNotEmpty) m.concepto.trim(),
      if (m.cuenta.trim().isNotEmpty) m.cuenta.trim(),
    ].join(' · ');
    final obs = m.observacion?.trim() ?? '';
    final medio = m.medioPago.trim();

    Widget chip(IconData icono, String texto, {Color? color}) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: (color ?? AppColors.textSecondary).withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icono, size: 13, color: color ?? AppColors.textSecondary),
            const SizedBox(width: 4),
            Text(
              texto,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: color ?? AppColors.textSecondary,
              ),
            ),
          ],
        ),
      );
    }

    return Semantics(
      label: '${tipo.label}, ${neg ? '' : 'más '}${_fmtEspacio(m.monto)} ${m.moneda}'
          '${quien.isEmpty ? '' : ', $quien'}${hora == null ? '' : ', $hora'}',
      child: ExcludeSemantics(
        child: Container(
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.border),
          ),
          padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: tipo.color.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(tipo.icono, size: 20, color: tipo.color),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tipo.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                        height: 1.25,
                      ),
                    ),
                    if (quien.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        quien,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        chip(
                          _iconoMoneda(m.moneda),
                          m.moneda.isEmpty ? '—' : m.moneda,
                          color: _colorMoneda(m.moneda),
                        ),
                        if (medio.isNotEmpty) chip(_iconoMedio(medio), medio),
                        if (hora != null) chip(Icons.schedule, hora),
                      ],
                    ),
                    if (obs.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        obs,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          height: 1.35,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '${neg ? '−' : '+'}${_fmtEspacio(m.monto.abs())}',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      color: neg ? AppColors.error : AppColors.success,
                      fontFeatures: _cifras,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Saldo ${_fmtEspacio(m.saldoNuevo)}',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textSecondary,
                      fontFeatures: _cifras,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ==========================================================================
  // LIQUIDACIONES
  // ==========================================================================

  /// Mini-estadística de una liquidación: etiqueta pequeña secundaria
  /// encima del monto, que es lo que realmente importa. Sin ellipsis:
  /// los montos pueden ser grandes y deben leerse completos.
  Widget _liqStat(String label, double valor, String moneda, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label.toUpperCase(),
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.7,
            color: AppColors.textSecondary,
          ),
        ),
        const SizedBox(height: 2),
        Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(
              _fmtEspacio(valor),
              style: TextStyle(
                fontSize: 25,
                fontWeight: FontWeight.w800,
                color: color,
                fontFeatures: _cifras,
                height: 1.15,
              ),
            ),
            const SizedBox(width: 4),
            Text(
              moneda,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: color.withValues(alpha: 0.75),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _tabLiquidaciones() {
    if (_liquidaciones.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: _padTab,
        children: [_fdiVacio('Sin liquidaciones registradas todavía.')],
      );
    }
    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: _padTab,
      itemCount: _liquidaciones.length,
      separatorBuilder: (_, __) => const SizedBox(height: 12),
      itemBuilder: (_, i) {
        final l = _liquidaciones[i];
        // Agregados por moneda: vendido, para inversión y ganancia de socios.
        final porMoneda = <String, List<double>>{};
        for (final d in l.detalle) {
          final moneda = d['moneda']?.toString() ?? '';
          final v = porMoneda.putIfAbsent(moneda, () => [0, 0, 0]);
          v[0] += (d['monto_vendido'] as num?)?.toDouble() ?? 0;
          v[1] += (d['monto_inversion'] as num?)?.toDouble() ?? 0;
          v[2] += (d['monto_ganancia_retirada'] as num?)?.toDouble() ?? 0;
        }
        final monedas = porMoneda.entries.toList()
          ..sort((a, b) => a.key.compareTo(b.key));
        return Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.border),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: () => showDialog<void>(
                context: context,
                builder: (_) => FdiLiquidacionDetalleDialog(
                  liquidacion: l,
                  cargarDistribucion: () => _service.distribucionLiquidacion(
                    idTienda: _idTienda!,
                    idLiquidacion: l.id,
                    desde: l.fechaDesde,
                    hasta: l.fechaHasta,
                  ),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(height: 3, color: AppColors.primary),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const ExcludeSemantics(
                              child: Icon(
                                Icons.date_range_outlined,
                                size: 16,
                                color: AppColors.textSecondary,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '${DateFormat('dd/MM/yy').format(l.fechaDesde)} – '
                                '${DateFormat('dd/MM/yy').format(l.fechaHasta)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 15,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '#${l.id} · ${l.cantidadOrdenes} órdenes',
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: AppColors.textSecondary,
                              ),
                            ),
                            const SizedBox(width: 4),
                            const ExcludeSemantics(
                              child: Icon(
                                Icons.chevron_right,
                                size: 18,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        if (monedas.isEmpty)
                          _liqStat(
                            'Vendido',
                            l.ventaTotal,
                            'CUP',
                            AppColors.textPrimary,
                          )
                        else
                          for (var idx = 0; idx < monedas.length; idx++) ...[
                            if (idx > 0)
                              const Divider(height: 20, color: AppColors.border),
                            Wrap(
                              spacing: 28,
                              runSpacing: 10,
                              children: [
                                _liqStat(
                                  'Vendido',
                                  monedas[idx].value[0],
                                  monedas[idx].key,
                                  AppColors.textPrimary,
                                ),
                                _liqStat(
                                  'Inversión',
                                  monedas[idx].value[1],
                                  monedas[idx].key,
                                  AppColors.primary,
                                ),
                                _liqStat(
                                  'Socios',
                                  monedas[idx].value[2],
                                  monedas[idx].key,
                                  AppColors.success,
                                ),
                              ],
                            ),
                          ],
                        if (l.diferenciaGanancia != null &&
                            l.diferenciaGanancia != 0)
                          Padding(
                            padding: const EdgeInsets.only(top: 10),
                            child: Row(
                              children: [
                                const ExcludeSemantics(
                                  child: Icon(
                                    Icons.info_outline,
                                    size: 14,
                                    color: AppColors.warning,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    'Diferencia de ganancia: '
                                    '${_fmtEspacio(l.diferenciaGanancia!)} CUP'
                                    '${l.confirmadaConDiferencia ? ' (confirmada)' : ''}',
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w500,
                                      color: AppColors.warning,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  // ==========================================================================
  // TRANSFERENCIAS
  // ==========================================================================

  Widget _tabTransferencias() {
    if (_transferencias.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: _padTab,
        children: [
          _fdiVacio(
            'Sin transferencias. Usa el botón Transferir para mover fondos entre cuentas.',
          ),
        ],
      );
    }
    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: _padTab,
      itemCount: _transferencias.length,
      separatorBuilder: (_, __) =>
          const Divider(height: 1, color: AppColors.border),
      itemBuilder: (_, i) {
        final t = _transferencias[i];
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      '${_cuentaNombre(t.idCuentaOrigen)} → ${_cuentaNombre(t.idCuentaDestino)}',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                        color: AppColors.textPrimary,
                        height: 1.3,
                      ),
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.undo),
                    tooltip: 'Corregir (transferencia inversa al 0%)',
                    onPressed: () => _nuevaTransferencia(corregir: t),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 24,
                runSpacing: 12,
                children: [
                  _fdiMonto(
                    'Salieron',
                    '${_fmtEspacio(t.montoTotalOrigen)} ${t.monedaOrigen}',
                  ),
                  _fdiMonto(
                    'Llegaron',
                    '${_fmtEspacio(t.montoDestino)} ${t.monedaDestino}',
                    color: AppColors.primary,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              _fdiMeta(
                'Base ${_fmtEspacio(t.montoBaseOrigen)} + comisión ${_fmtEspacio(t.montoComision)}'
                '${t.porcentajeCosto > 0 ? ' (${_fmtEspacio(t.porcentajeCosto)}%)' : ''}',
              ),
              if (t.observacion != null && t.observacion!.isNotEmpty) ...[
                const SizedBox(height: 4),
                _fdiMeta(t.observacion!),
              ],
              if (t.createdAt != null) ...[
                const SizedBox(height: 4),
                _fdiMeta(DateFormat('dd/MM/yyyy HH:mm').format(t.createdAt!)),
              ],
            ],
          ),
        );
      },
    );
  }

  Future<void> _nuevaTransferencia({FdiTransferencia? corregir}) async {
    FdiCuenta? cOri;
    FdiCuenta? cDes;
    int? mOri, mDes;
    String? moOri, moDes;
    final montoCtrl = TextEditingController();
    final tasaCtrl = TextEditingController(text: '1');
    final pctCtrl = TextEditingController(text: corregir != null ? '0' : '0');
    final obsCtrl = TextEditingController(
      text: corregir != null ? 'Corrección de #${corregir.id}' : '',
    );
    final idem = _service.newIdempotencyKey();

    if (corregir != null) {
      cOri = _cuentas
          .where((c) => c.id == corregir.idCuentaDestino)
          .firstOrNull;
      cDes = _cuentas.where((c) => c.id == corregir.idCuentaOrigen).firstOrNull;
      mDes = corregir.idMedioPagoOrigen;
      moDes = corregir.monedaOrigen;
      mOri = corregir.idMedioPagoDestino;
      moOri = corregir.monedaDestino;
      montoCtrl.text = corregir.montoBaseOrigen.toStringAsFixed(2);
    }

    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          final montoD =
              double.tryParse(montoCtrl.text.replaceAll(',', '.')) ?? 0;
          final tasa = double.tryParse(tasaCtrl.text.replaceAll(',', '.')) ?? 1;
          final pct = double.tryParse(pctCtrl.text.replaceAll(',', '.')) ?? 0;
          final base = montoD * tasa;
          final comi = base * pct / 100;

          // Disponibilidad real del fondo (saldo por cuenta+medio+moneda).
          final saldos = _saldos.saldos;
          double? disp(int? idCta, int? medio, String? moneda) {
            if (idCta == null || medio == null || moneda == null) return null;
            return saldos
                .where(
                  (s) =>
                      s.idCuenta == idCta &&
                      s.idMedioPago == medio &&
                      s.moneda == moneda,
                )
                .firstOrNull
                ?.saldo;
          }

          // Origen en cascada: solo opciones con saldo > 0.
          final cuentasOrigen = [
            for (final c in _cuentas)
              if (saldos.any((s) => s.idCuenta == c.id && s.saldo > 0) ||
                  c.id == cOri?.id)
                c,
          ];
          final mediosOrigen = <int, Map<String, dynamic>>{
            for (final s in saldos)
              if (cOri != null &&
                  s.idCuenta == cOri!.id &&
                  s.idMedioPago != null &&
                  s.saldo > 0)
                s.idMedioPago!: {
                  'id': s.idMedioPago!,
                  'denominacion': s.medioPago,
                },
          }.values.toList();
          final monedasOrigen = <String>{
            for (final s in saldos)
              if (cOri != null &&
                  mOri != null &&
                  s.idCuenta == cOri!.id &&
                  s.idMedioPago == mOri &&
                  s.saldo > 0)
                s.moneda,
          }.toList();
          final dispOri = disp(cOri?.id, mOri, moOri);
          final dispDes = disp(cDes?.id, mDes, moDes);

          Widget disponibleText(String label, double? v, String? moneda) {
            if (v == null) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '$label disponible: ${_fmtEspacio(v)} ${moneda ?? ''}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: v > 0 ? AppColors.primary : AppColors.textSecondary,
                  ),
                ),
              ),
            );
          }

          Widget cuentaDrop(
            String label,
            FdiCuenta? v,
            List<FdiCuenta> opciones,
            ValueChanged<FdiCuenta?> onC,
          ) => DropdownButtonFormField<FdiCuenta>(
            initialValue: v,
            isExpanded: true,
            decoration: InputDecoration(labelText: label),
            items: [
              for (final c in opciones)
                DropdownMenuItem(
                  value: c,
                  child: Text(
                    '${_conceptoDe(c.id)} · ${c.nombre}',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: onC,
          );
          Widget medioDrop(
            String label,
            int? v,
            List<Map<String, dynamic>> opciones,
            ValueChanged<int?> onC,
          ) => DropdownButtonFormField<int>(
            initialValue: v,
            isExpanded: true,
            decoration: InputDecoration(labelText: label),
            items: [
              for (final m in opciones)
                DropdownMenuItem(
                  value: (m['id'] as num).toInt(),
                  child: Text(m['denominacion']?.toString() ?? ''),
                ),
            ],
            onChanged: onC,
          );
          Widget monedaDrop(
            String label,
            String? v,
            List<String> opciones,
            ValueChanged<String?> onC,
          ) => DropdownButtonFormField<String>(
            initialValue: v,
            isExpanded: true,
            decoration: InputDecoration(labelText: label),
            items: [
              for (final mo in opciones)
                DropdownMenuItem(value: mo, child: Text(mo)),
            ],
            onChanged: onC,
          );
          return AlertDialog(
            title: Text(
              corregir != null
                  ? 'Corregir transferencia #${corregir.id}'
                  : 'Nueva transferencia',
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  cuentaDrop(
                    'Cuenta origen',
                    cOri,
                    cuentasOrigen,
                    (v) => setD(() {
                      cOri = v;
                      mOri = null;
                      moOri = null;
                    }),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: medioDrop(
                          'Medio origen',
                          mOri,
                          mediosOrigen,
                          (v) => setD(() {
                            mOri = v;
                            moOri = null;
                          }),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: monedaDrop(
                          'Moneda origen',
                          moOri,
                          monedasOrigen,
                          (v) => setD(() => moOri = v),
                        ),
                      ),
                    ],
                  ),
                  disponibleText('Origen', dispOri, moOri),
                  cuentaDrop(
                    'Cuenta destino',
                    cDes,
                    _cuentas,
                    (v) => setD(() => cDes = v),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: medioDrop(
                          'Medio destino',
                          mDes,
                          _medios,
                          (v) => setD(() => mDes = v),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: monedaDrop(
                          'Moneda destino',
                          moDes,
                          _monedas,
                          (v) => setD(() => moDes = v),
                        ),
                      ),
                    ],
                  ),
                  disponibleText('Destino', dispDes, moDes),
                  TextField(
                    controller: montoCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Monto que llega (moneda destino)',
                    ),
                    onChanged: (_) => setD(() {}),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: tasaCtrl,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Tasa (destino→origen)',
                          ),
                          onChanged: (_) => setD(() {}),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: pctCtrl,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: '% costo',
                          ),
                          onChanged: (_) => setD(() {}),
                        ),
                      ),
                    ],
                  ),
                  TextField(
                    controller: obsCtrl,
                    decoration: const InputDecoration(labelText: 'Observación'),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Sale: ${_fmtEspacio(base + comi)} ${moOri ?? ''} '
                    '(base ${_fmtEspacio(base)} + com. ${_fmtEspacio(comi)})\n'
                    'Llega: ${_fmtEspacio(montoD)} ${moDes ?? ''}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancelar'),
              ),
              FilledButton(
                onPressed: () async {
                  if (cOri == null ||
                      cDes == null ||
                      mOri == null ||
                      mDes == null ||
                      moOri == null ||
                      moDes == null ||
                      montoD <= 0) {
                    return;
                  }
                  try {
                    await _service.transferir(
                      idTienda: _idTienda!,
                      idCuentaOrigen: cOri!.id,
                      idMedioPagoOrigen: mOri!,
                      monedaOrigen: moOri!,
                      idCuentaDestino: cDes!.id,
                      idMedioPagoDestino: mDes!,
                      monedaDestino: moDes!,
                      montoDestino: montoD,
                      tasa: tasa,
                      porcentajeCosto: pct,
                      idTransferenciaCorregida: corregir?.id,
                      observacion: obsCtrl.text,
                      idempotencyKey: idem,
                    );
                    if (ctx.mounted) Navigator.pop(ctx, true);
                  } catch (e) {
                    if (ctx.mounted) {
                      ScaffoldMessenger.of(
                        ctx,
                      ).showSnackBar(SnackBar(content: Text('Error: $e')));
                    }
                  }
                },
                child: const Text('Transferir'),
              ),
            ],
          );
        },
      ),
    );
    if (ok == true) _load();
  }

  // ==========================================================================
  // CONFIG
  // ==========================================================================

  Widget _tabInversores() {
    final id = _idTienda;
    if (id == null) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: const [
          Text(
            'Sin tienda asignada.',
            style: TextStyle(color: Color(0xFF374151), height: 1.4),
          ),
        ],
      );
    }
    return FdiInversoresSection(
      idTienda: id,
      vista: FdiInversoresVista.pagos,
      nombreMedio: _medioNombre,
    );
  }

  Future<void> _guardarDias() async {
    final id = _idTienda;
    final dias = int.tryParse(_diasCtrl.text.trim());
    if (id == null || dias == null || dias <= 0) {
      setState(() => _diasError = 'Indica un número entero mayor que cero');
      return;
    }
    setState(() {
      _diasError = null;
      _guardandoDias = true;
    });
    try {
      await _service.setDiasAlertaRevision(id, dias);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Días de alerta actualizados')),
      );
    } catch (e) {
      _snackError(e);
    } finally {
      if (mounted) setState(() => _guardandoDias = false);
    }
  }

  Widget _tabConfig() {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        const Text('Revisión de inversiones', style: _configTitulo),
        const SizedBox(height: 4),
        const Text(
          'Días sin completarse para marcar una inversión como vencida. '
          'La revisión ocurre al consultar el fondo.',
          style: _configAyuda,
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          crossAxisAlignment: WrapCrossAlignment.start,
          children: [
            SizedBox(
              width: 180,
              child: TextField(
                controller: _diasCtrl,
                focusNode: _diasFocus,
                keyboardType: TextInputType.number,
                onChanged: (_) {
                  if (_diasError != null) setState(() => _diasError = null);
                },
                decoration: InputDecoration(
                  labelText: 'Días',
                  border: const OutlineInputBorder(),
                  errorText: _diasError,
                ),
              ),
            ),
            FilledButton(
              onPressed: _guardandoDias ? null : _guardarDias,
              child: Text(_guardandoDias ? 'Guardando…' : 'Guardar'),
            ),
          ],
        ),
        const SizedBox(height: 28),
        const Text('Inversores y cuentas', style: _configTitulo),
        const SizedBox(height: 4),
        const Text(
          'La gestión de inversores, sus cuentas y el historial de pagos '
          'está en la pestaña Inversores.',
          style: _configAyuda,
        ),
      ],
    );
  }

  Future<void> _dialogoExtraccion(FdiSaldo saldo) async {
    final idTienda = _idTienda;
    final medio = saldo.idMedioPago;
    if (idTienda == null || medio == null) return;
    final montoCtrl = TextEditingController(
      text: saldo.saldo.toStringAsFixed(2),
    );
    final motivoCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final clave = _service.newIdempotencyKey();
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Extraer'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${saldo.cuenta} · ${saldo.medioPago} · ${saldo.moneda}. '
                'Disponible ${_fmtEspacio(saldo.saldo)}.',
                style: _configAyuda,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: montoCtrl,
                decoration: const InputDecoration(labelText: 'Monto *'),
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
              ),
              TextField(
                controller: motivoCtrl,
                decoration: const InputDecoration(labelText: 'Motivo *'),
              ),
              TextField(
                controller: descCtrl,
                decoration: const InputDecoration(labelText: 'Descripción *'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Extraer'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final monto = double.tryParse(montoCtrl.text.trim().replaceAll(',', '.'));
    if (monto == null || motivoCtrl.text.trim().isEmpty || descCtrl.text.trim().isEmpty) {
      _snackError('Indica monto, motivo y descripción.');
      return;
    }
    try {
      await _service.extraer(
        idTienda: idTienda,
        idCuenta: saldo.idCuenta,
        idMedioPago: medio,
        moneda: saldo.moneda,
        monto: double.parse(monto.toStringAsFixed(2)),
        motivo: motivoCtrl.text.trim(),
        descripcion: descCtrl.text.trim(),
        idempotencyKey: clave,
      );
      _load();
    } catch (e) {
      _snackError(e);
    }
  }

  void _snackError(Object e) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Error: $e'), backgroundColor: AppColors.error),
    );
  }
}

/// Agrupa filas de `fn_fdi_saldos` por inversor para la pestaña Saldos.
class _SaldoPorInversor {
  final int idInversor;
  final String nombre;
  final Map<String, double> porMoneda = {};
  final List<FdiSaldo> filas = [];

  _SaldoPorInversor({required this.idInversor, required this.nombre});

  bool get tieneSaldo => porMoneda.values.any((v) => v.abs() > 0.009);

  /// Fila concreta (cuenta/medio) de la que sacar al extraer esa moneda.
  FdiSaldo? filaParaExtraer(String moneda) {
    final candidatas = [
      for (final s in filas)
        if (s.moneda == moneda && s.saldo > 0.009) s,
    ]..sort((a, b) => b.saldo.compareTo(a.saldo));
    return candidatas.isEmpty ? null : candidatas.first;
  }
}

const _configTitulo = TextStyle(
  fontSize: 16,
  fontWeight: FontWeight.w700,
  color: AppColors.textPrimary,
);

const _configAyuda = TextStyle(
  fontSize: 13,
  height: 1.4,
  color: Color(0xFF374151),
);
