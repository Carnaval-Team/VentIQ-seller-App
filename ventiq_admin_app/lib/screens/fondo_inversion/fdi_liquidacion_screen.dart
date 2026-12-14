import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../config/app_colors.dart';
import '../../models/fondo_inversion.dart';
import '../../services/fondo_inversion_service.dart';
import '../../services/sales_service.dart';
import '../../services/user_preferences_service.dart';
import '../../widgets/admin_drawer.dart';
import '../../widgets/admin_navigation_chrome.dart';

/// Vista «Crear liquidación» del Fondo de Inversión.
///
/// Accesible desde Ventas → Proveedores (con el rango ya elegido) y desde el
/// resumen del Fondo (con selector de fechas arriba).
///
/// Paso 1: cada inversor, su parte, y si extrae inversión o manda ganancia al fondo.
/// Paso 2: la cuenta del fondo que recibe lo que no se extrae.
/// Paso 3: cómo se reparte la ganancia de esta liquidación y si cada quien
/// la extrae o la deposita en su cuenta.
class FdiLiquidacionScreen extends StatefulWidget {
  /// Rango inicial. Si no viene y [mostrarSelectorFechas] es true, se usa
  /// la última semana hasta hoy.
  final DateTime? desde;
  final DateTime? hasta;
  final List<TotalesPorMonedaProducto> totalesPorMoneda;

  /// Desde el resumen del Fondo: muestra el selector de rango arriba.
  /// Desde Proveedores: false — el rango ya viene fijado.
  final bool mostrarSelectorFechas;

  const FdiLiquidacionScreen({
    super.key,
    this.desde,
    this.hasta,
    this.totalesPorMoneda = const [],
    this.mostrarSelectorFechas = false,
  });

  @override
  State<FdiLiquidacionScreen> createState() => _FdiLiquidacionScreenState();
}

class _FdiLiquidacionScreenState extends State<FdiLiquidacionScreen> {
  final _service = FondoInversionService();
  final _fmt = NumberFormat('#,##0.00');
  final _formKey = GlobalKey<FormState>();

  late DateTime _desde;
  late DateTime _hasta;

  bool _loading = true;
  bool _confirming = false;
  String? _error;
  int? _idTienda;
  int _paso = 0;

  FdiVentasPeriodo? _ventas;
  List<FdiCuenta> _cuentas = [];
  List<Map<String, dynamic>> _inversores = [];
  final _seleccion = FdiSeleccionGanancia();

  /// Reparto editable por moneda.
  final Map<String, _RepartoMoneda> _repartos = {};

  bool _repartirIgual = false;
  List<Map<String, dynamic>> _capital = [];
  List<Map<String, dynamic>> _aportes = [];
  List<Map<String, dynamic>> _pendiente = [];
  List<FdiLiquidacion> _liquidadas = [];
  final Map<int, String> _destinoCapital = {};
  final Map<int, int?> _cuentaCapital = {};
  final Map<int, String> _destinoGanancia = {};
  final Map<int, bool> _saldarPendiente = {};
  final Map<String, _ConversionFaltante> _conversiones = {};
  final Map<String, TextEditingController> _extraerCtrl = {};
  final Set<String> _extraerMarcados = {};
  final Set<String> _extraerMoneda = {};
  final Set<String> _fondoMarcados = {};
  final Map<String, _ParteFondo> _fondoPartes = {};
  final Map<String, double> _fondoTotal = {};
  late final String _idemKey;
  static const _modo = 'creacion';

  bool get _participacionValida =>
      _inversores.isNotEmpty &&
      (_repartirIgual ||
          (_inversores.fold<double>(
                        0,
                        (s, i) => s + (i['porcentaje'] as num).toDouble(),
                      ) -
                      100)
                  .abs() <
              0.00001);

  bool get _repartosValidos =>
      _totalesUi.every((t) => _repartos[t.moneda]?.esValido ?? false);

  List<FdiTotalMoneda> get _totalesUi {
    if (widget.totalesPorMoneda.isNotEmpty) {
      return [
        for (final t in widget.totalesPorMoneda)
          FdiTotalMoneda(
            moneda: t.moneda,
            venta: t.ingresos,
            inversion: t.utilidadCompleta ? (t.costo ?? 0) : 0,
            ganancia: t.utilidadCompleta ? (t.ganancia ?? 0) : 0,
            utilidadCompleta: t.utilidadCompleta,
          ),
      ];
    }
    final v = _ventas;
    if (v == null) return const [];
    return [
      FdiTotalMoneda(
        moneda: 'CUP',
        venta: v.ventaTotalCup,
        inversion: v.costoTotalCup,
        ganancia: v.gananciaCup,
      ),
    ];
  }

  @override
  void initState() {
    super.initState();
    final hoy = DateTime.now();
    final fin = DateTime(hoy.year, hoy.month, hoy.day);
    _desde = widget.desde ?? fin.subtract(const Duration(days: 6));
    _hasta = widget.hasta ?? fin;
    _idemKey = _service.newIdempotencyKey();
    _load();
  }

  Future<void> _cambiarRango() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 1)),
      initialDateRange: DateTimeRange(start: _desde, end: _hasta),
      helpText: 'Período a liquidar',
      cancelText: 'Cancelar',
      confirmText: 'Aplicar',
    );
    if (picked == null || !mounted) return;
    if (picked.start == _desde && picked.end == _hasta) return;
    setState(() {
      _desde = DateTime(
        picked.start.year,
        picked.start.month,
        picked.start.day,
      );
      _hasta = DateTime(picked.end.year, picked.end.month, picked.end.day);
      _loading = true;
      _error = null;
      _paso = 0;
      _ventas = null;
      _capital = [];
      _pendiente = [];
      _liquidadas = [];
      _repartos.clear();
      _destinoCapital.clear();
      _cuentaCapital.clear();
      _destinoGanancia.clear();
      _saldarPendiente.clear();
      _idemKey = _service.newIdempotencyKey();
    });
    await _load();
  }

  @override
  void dispose() {
    for (final r in _repartos.values) {
      r.dispose();
    }
    for (final c in _conversiones.values) {
      c.tasaCtrl.dispose();
    }
    for (final c in _extraerCtrl.values) {
      c.dispose();
    }
    for (final p in _fondoPartes.values) {
      p.dispose();
    }
    super.dispose();
  }

  void _inicializarRepartos() {
    for (final t in _totalesUi) {
      final existente = _repartos[t.moneda];
      if (existente != null) {
        existente.actualizarTotales(
          inversion: t.utilidadCompleta ? t.inversion : 0,
          ganancia: t.utilidadCompleta ? t.ganancia : 0,
        );
        continue;
      }
      // Default: todo a liquidación (comportamiento previo).
      _repartos[t.moneda] = _RepartoMoneda(
        moneda: t.moneda,
        inversionTotal: t.utilidadCompleta ? t.inversion : 0,
        gananciaTotal: t.utilidadCompleta ? t.ganancia : 0,
      );
    }
  }

  /// Reparte un total entre medios de la misma moneda según vendido.
  List<double> _repartirEntreMedios(
    double monto,
    List<FdiVentaMedioMoneda> medios,
  ) {
    if (medios.isEmpty) return const [];
    final vendido = medios.fold<double>(0, (s, m) => s + m.montoVendido);
    if (monto <= 0 || vendido <= 0) {
      return List<double>.filled(medios.length, 0);
    }
    final out = <double>[];
    var restante = monto;
    for (var i = 0; i < medios.length; i++) {
      if (i == medios.length - 1) {
        out.add(
          double.parse(
            restante.clamp(0.0, medios[i].montoVendido).toStringAsFixed(2),
          ),
        );
      } else {
        final parte = double.parse(
          (monto * (medios[i].montoVendido / vendido))
              .clamp(0.0, medios[i].montoVendido)
              .toStringAsFixed(2),
        );
        out.add(parte);
        restante = double.parse((restante - parte).toStringAsFixed(2));
      }
    }
    return out;
  }

  void _aplicarRepartosAMedios() {
    final ventas = _ventas;
    if (ventas == null) return;
    _seleccion.origenes
      ..clear()
      ..addAll(ventas.medios);

    final porMoneda = <String, List<FdiVentaMedioMoneda>>{};
    for (final m in ventas.medios) {
      porMoneda.putIfAbsent(m.moneda, () => []).add(m);
      m.montoGananciaRetirada = 0;
      m.montoInversionDepositar = 0;
    }

    for (final entry in porMoneda.entries) {
      final moneda = entry.key;
      final medios = entry.value;
      final r = _repartos[moneda];
      if (r == null || !r.esValido) continue;

      // Ganancia a liquidación → reparto inversores.
      // La ganancia que entra al fondo se acredita en la cuenta de cada
      // inversor y no se suma al depósito de una sola cuenta.
      final ganancias = _repartirEntreMedios(r.gananciaALiquidacion, medios);
      // Sin capital por inversor, la inversión a cuenta sigue al depósito
      // de la cuenta de envío. Con capital, cada quien recibe su parte.
      final depositar = _capital.isEmpty ? r.inversionACuenta : 0.0;
      final depositos = _repartirEntreMedios(depositar, medios);
      for (var i = 0; i < medios.length; i++) {
        medios[i].montoGananciaRetirada = ganancias[i];
        medios[i].montoInversionDepositar = depositos[i];
      }
    }
  }

  Future<void> _load() async {
    try {
      final idTienda = await UserPreferencesService().getIdTienda();
      if (idTienda == null) throw Exception('Sin tienda asignada');
      final results = await Future.wait([
        _service.ventasPorMedioMoneda(
          idTienda: idTienda,
          desde: _desde,
          hasta: _hasta,
          modo: _modo,
        ),
        _service.listCuentas(idTienda, soloActivas: true),
        _service.listInversores(idTienda),
      ]);
      if (!mounted) return;
      final ventas = results[0] as FdiVentasPeriodo;
      setState(() {
        _idTienda = idTienda;
        _ventas = ventas;
        _cuentas = results[1] as List<FdiCuenta>;
        _inversores = (results[2] as List<Map<String, dynamic>>)
            .where((i) => i['activo'] == true)
            .toList();
        _inicializarRepartos();
        _aplicarRepartosAMedios();
        _prefijarCuentas();
      });
      // Capital, aportes y lo ya liquidado también se piden al abrir.
      // El diálogo sigue en carga hasta que las tres respondan.
      await Future.wait([
        _cargarCapital(idTienda),
        _cargarAportes(idTienda),
        _cargarLiquidadas(idTienda),
      ]);
      if (!mounted) return;
      setState(() => _loading = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  Future<void> _reloadVentas() async {
    try {
      final ventas = await _service.ventasPorMedioMoneda(
        idTienda: _idTienda!,
        desde: _desde,
        hasta: _hasta,
        modo: _modo,
      );
      if (!mounted) return;
      setState(() {
        _ventas = ventas;
        _inicializarRepartos();
        _aplicarRepartosAMedios();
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

  Future<void> _cargarCapital(int idTienda) async {
    try {
      final preview = await _service.previewLiquidacionGeneral(
        idTienda: idTienda,
        desde: _desde,
        hasta: _hasta,
        modo: _modo,
      );
      if (!mounted) return;
      final capital = ((preview['capital_a_devolver'] as List?) ?? [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      final pendiente = ((preview['pendiente_anterior'] as List?) ?? [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      setState(() {
        _capital = capital;
        _pendiente = pendiente;
        for (final fila in capital) {
          final id = (fila['id_inversor'] as num).toInt();
          _destinoCapital.putIfAbsent(id, () => 'efectivo');
          final propias = _cuentas.where((c) => c.idInversor == id && c.activo);
          _cuentaCapital.putIfAbsent(
            id,
            () => propias.isEmpty ? null : propias.first.id,
          );
          if (propias.isNotEmpty) {
            _destinoCapital[id] = 'cuenta';
          }
        }
        for (final fila in pendiente) {
          final id = (fila['id_inversor'] as num).toInt();
          _destinoGanancia.putIfAbsent(id, () => 'efectivo');
          _saldarPendiente.putIfAbsent(id, () => false);
          _cuentaCapital.putIfAbsent(id, () {
            final propias = _cuentas.where((c) => c.idInversor == id);
            return propias.isEmpty ? null : propias.first.id;
          });
        }
        _prefijarCuentas();
      });
    } catch (_) {
      // El preview es nuevo: si la tienda aún no lo tiene, la liquidación sigue.
    }
  }

  Future<void> _cargarAportes(int idTienda) async {
    try {
      final aportes = await _service.listAportes(idTienda);
      if (!mounted) return;
      setState(() => _aportes = aportes);
    } catch (_) {
      // Sin aportes, el primer paso sigue con el monto por moneda.
    }
  }

  Future<void> _cargarLiquidadas(int idTienda) async {
    try {
      final todas = await _service.listLiquidaciones(idTienda);
      if (!mounted) return;
      final desde = DateTime(
        _desde.year,
        _desde.month,
        _desde.day,
      );
      final hasta = DateTime(
        _hasta.year,
        _hasta.month,
        _hasta.day,
      );
      setState(() {
        _liquidadas = [
          for (final l in todas)
            if (_periodoSolapa(l, desde, hasta)) l,
        ];
      });
    } catch (_) {
      // Sin el listado, el diálogo sigue y solo omite el detalle.
    }
  }

  bool _periodoSolapa(FdiLiquidacion l, DateTime desde, DateTime hasta) {
    final inicio = DateTime(
      l.fechaDesde.year,
      l.fechaDesde.month,
      l.fechaDesde.day,
    );
    final fin = DateTime(l.fechaHasta.year, l.fechaHasta.month, l.fechaHasta.day);
    return !inicio.isAfter(hasta) && !fin.isBefore(desde);
  }

  double _recaudado(String moneda) {
    var suma = 0.0;
    for (final medio in _ventas?.medios ?? const <FdiVentaMedioMoneda>[]) {
      if (medio.moneda == moneda) suma += medio.montoVendido;
    }
    return double.parse(suma.toStringAsFixed(2));
  }

  int? _medioDe(String moneda) {
    for (final medio in _ventas?.medios ?? const <FdiVentaMedioMoneda>[]) {
      if (medio.moneda == moneda && medio.idMedioPago != null) {
        return medio.idMedioPago;
      }
    }
    return _medioReferencia;
  }

  /// Parte de cada inversor en la moneda del aporte, y cuánto de eso
  /// cabe en lo recaudado de esa misma moneda.
  List<_TramoInversion> _tramosInversion() {
    final grupos = <String, _TramoInversion>{};
    for (final fila in _capital) {
      final id = (fila['id_inversor'] as num).toInt();
      final moneda = (fila['moneda'] ?? 'CUP').toString();
      final monto = (fila['monto'] as num?)?.toDouble() ?? 0;
      final key = '$id|$moneda';
      final previo = grupos[key];
      grupos[key] = _TramoInversion(
        idInversor: id,
        nombre: (fila['nombre'] ?? 'Inversor').toString(),
        moneda: moneda,
        monto: double.parse(((previo?.monto ?? 0) + monto).toStringAsFixed(2)),
        enOriginal: 0,
        faltante: 0,
      );
    }
    final porMoneda = <String, List<_TramoInversion>>{};
    for (final tramo in grupos.values) {
      porMoneda.putIfAbsent(tramo.moneda, () => []).add(tramo);
    }
    final out = <_TramoInversion>[];
    for (final entry in porMoneda.entries) {
      final tramos = entry.value
        ..sort((a, b) => a.idInversor.compareTo(b.idInversor));
      final debido = tramos.fold<double>(0, (s, t) => s + t.monto);
      final cabe = math.min(_recaudado(entry.key), debido);
      final partes = _repartirProporcional(
        cabe,
        [for (final t in tramos) t.monto],
      );
      for (var i = 0; i < tramos.length; i++) {
        final enOriginal = partes[i];
        out.add(
          _TramoInversion(
            idInversor: tramos[i].idInversor,
            nombre: tramos[i].nombre,
            moneda: tramos[i].moneda,
            monto: tramos[i].monto,
            enOriginal: enOriginal,
            faltante: double.parse(
              (tramos[i].monto - enOriginal).clamp(0, tramos[i].monto).toStringAsFixed(2),
            ),
          ),
        );
      }
    }
    return out;
  }

  /// Si el período no trae capital por venta, el monto de inversión de cada
  /// moneda se reparte con lo que cada inversor puso al inicio.
  List<_TramoInversion> _tramosAporte() {
    if (_capital.isNotEmpty || _aportes.isEmpty) return const [];
    final pesos = <int, double>{};
    for (final aporte in _aportes) {
      final id = (aporte['id_inversor'] as num?)?.toInt();
      if (id == null) continue;
      final peso = (aporte['monto_eq_total'] as num?)?.toDouble() ??
          (aporte['monto'] as num?)?.toDouble() ??
          0;
      if (peso <= 0) continue;
      pesos[id] = (pesos[id] ?? 0) + peso;
    }
    final ids = pesos.keys.toList()..sort();
    final totalPeso = pesos.values.fold<double>(0, (s, v) => s + v);
    if (ids.isEmpty || totalPeso <= 0) return const [];
    final out = <_TramoInversion>[];
    for (final total in _totalesUi) {
      if (!total.utilidadCompleta || total.inversion <= 0) continue;
      final partes = _repartirProporcional(
        total.inversion,
        [for (final id in ids) pesos[id]!],
      );
      for (var i = 0; i < ids.length; i++) {
        if (partes[i] <= 0) continue;
        out.add(
          _TramoInversion(
            idInversor: ids[i],
            nombre: _nombreInversor(ids[i]),
            moneda: total.moneda,
            monto: partes[i],
            enOriginal: partes[i],
            faltante: 0,
          ),
        );
      }
    }
    return out;
  }

  String _nombreInversor(int id) {
    for (final inv in _inversores) {
      if ((inv['id'] as num?)?.toInt() == id) {
        return inv['nombre']?.toString() ?? 'Inversor';
      }
    }
    return 'Inversor';
  }

  List<_TramoInversion> _tramosVisibles() {
    final reales = _tramosInversion();
    if (reales.isNotEmpty) return reales;
    return _tramosAporte();
  }

  List<double> _repartirProporcional(double total, List<double> pesos) {
    if (pesos.isEmpty) return const [];
    final suma = pesos.fold<double>(0, (a, b) => a + b);
    final tope = double.parse(total.toStringAsFixed(2));
    if (suma <= 0 || tope <= 0) return List<double>.filled(pesos.length, 0);
    final out = <double>[];
    var resto = tope;
    for (var i = 0; i < pesos.length; i++) {
      if (i == pesos.length - 1) {
        out.add(resto);
      } else {
        final parte = double.parse((tope * pesos[i] / suma).toStringAsFixed(2));
        out.add(parte);
        resto = double.parse((resto - parte).toStringAsFixed(2));
      }
    }
    return out;
  }

  double _debido(String moneda) => _tramosInversion()
      .where((t) => t.moneda == moneda)
      .fold<double>(0, (s, t) => s + t.monto);

  double _sobrante(String moneda) {
    final rec = _recaudado(moneda);
    return double.parse(
      (rec - math.min(rec, _debido(moneda))).clamp(0, rec).toStringAsFixed(2),
    );
  }

  List<String> _origenesPara(String monedaFaltante) {
    final monedas = <String>{
      for (final medio in _ventas?.medios ?? const <FdiVentaMedioMoneda>[])
        medio.moneda,
    };
    return [
      for (final moneda in monedas)
        if (moneda != monedaFaltante && _sobrante(moneda) > 0) moneda,
    ]..sort();
  }

  void _asegurarConversiones() {
    final faltantes = <String>{
      for (final tramo in _tramosInversion())
        if (tramo.faltante > 0.009) tramo.moneda,
    };
    for (final moneda in faltantes) {
      final conv = _conversiones.putIfAbsent(moneda, _ConversionFaltante.new);
      final origenes = _origenesPara(moneda);
      if (conv.monedaOrigen == null && origenes.length == 1) {
        conv.monedaOrigen = origenes.first;
      }
      if (conv.monedaOrigen != null && !origenes.contains(conv.monedaOrigen)) {
        conv.monedaOrigen = origenes.length == 1 ? origenes.first : null;
      }
    }
  }

  String? _errorCobertura() {
    if (_capital.isEmpty) return null;
    final tramos = _tramosInversion();
    final pedido = <String, double>{};
    for (final moneda in {for (final t in tramos) t.moneda}) {
      final falta = tramos
          .where((t) => t.moneda == moneda)
          .fold<double>(0, (s, t) => s + t.faltante);
      if (falta <= 0.009) continue;
      final conv = _conversiones[moneda];
      final origen = conv?.monedaOrigen;
      final tasa = conv == null ? null : _RepartoMoneda.parse(conv.tasaCtrl.text);
      if (origen == null || tasa == null || tasa <= 0) {
        return 'Faltan ${_fmt.format(falta)} $moneda. '
            'Conviértelos desde otra moneda recaudada.';
      }
      final equivalente = double.parse((falta * tasa).toStringAsFixed(2));
      pedido[origen] = (pedido[origen] ?? 0) + equivalente;
    }
    for (final entry in pedido.entries) {
      if (entry.value - _sobrante(entry.key) > 0.02) {
        return 'En ${entry.key} no alcanza para la conversión: '
            'hacen falta ${_fmt.format(entry.value)} y sobran ${_fmt.format(_sobrante(entry.key))}.';
      }
    }
    return null;
  }

  List<Map<String, dynamic>> _coberturasDe(int id) {
    final out = <Map<String, dynamic>>[];
    for (final tramo in _tramosInversion()) {
      if (tramo.idInversor != id) continue;
      final conv = tramo.faltante > 0.009 ? _conversiones[tramo.moneda] : null;
      final tasa = conv == null ? null : _RepartoMoneda.parse(conv.tasaCtrl.text);
      final convierte =
          conv?.monedaOrigen != null && tasa != null && tasa > 0 && tramo.faltante > 0.009;
      out.add({
        'moneda': tramo.moneda,
        'en_original': tramo.enOriginal,
        'monto_extraer': _montoExtraer(tramo),
        'id_medio_pago': _medioDe(tramo.moneda),
        if (convierte) 'moneda_entrega': conv!.monedaOrigen,
        if (convierte) 'tasa': tasa,
        if (convierte)
          'monto_entrega': double.parse((tramo.faltante * tasa!).toStringAsFixed(2)),
        if (convierte) 'id_medio_entrega': _medioDe(conv!.monedaOrigen!),
      });
    }
    return out;
  }

  void _prefijarCuentas() {
    for (final inv in _inversores) {
      final id = (inv['id'] as num?)?.toInt();
      if (id == null) continue;
      _destinoCapital.putIfAbsent(id, () => 'efectivo');
      _destinoGanancia.putIfAbsent(id, () => 'efectivo');
      _cuentaCapital.putIfAbsent(id, () {
        final propias = _cuentas.where((c) => c.idInversor == id && c.activo);
        return propias.isEmpty ? null : propias.first.id;
      });
    }
  }

  /// La firma de la liquidación sigue pidiendo una cuenta. Es la del inversor
  /// que recibe su parte, no una cuenta única del fondo.
  int? get _idCuentaEnvio {
    for (final id in _cuentaCapital.values) {
      if (id != null) return id;
    }
    return null;
  }

  List<FdiCuenta> _cuentasDe(int idInversor) => _cuentas
      .where((c) => c.idInversor == idInversor && c.activo)
      .toList();

  Future<void> _crearCuentaDe(int idInversor, String nombreInversor) async {
    final idTienda = _idTienda;
    if (idTienda == null || _confirming) return;
    final nombreCtrl = TextEditingController(text: 'Principal');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Cuenta de $nombreInversor'),
        content: TextField(
          controller: nombreCtrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Nombre'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Crear'),
          ),
        ],
      ),
    );
    final nombre = nombreCtrl.text.trim();
    nombreCtrl.dispose();
    if (ok != true || nombre.isEmpty || !mounted) return;
    try {
      final cuenta = await _service.crearCuenta(
        idTienda,
        idInversor: idInversor,
        nombre: nombre,
      );
      if (!mounted) return;
      setState(() {
        _cuentas = [..._cuentas, cuenta];
        _cuentaCapital[idInversor] = cuenta.id;
        _destinoCapital[idInversor] = 'cuenta';
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'No se pudo crear la cuenta: $e');
    }
  }

  bool get _pideCuentaFondo {
    if (_capital.isEmpty) {
      if (_repartos.values.any((r) => r.inversionACuenta > 0.009)) return true;
    } else if (_destinoCapital.values.any((d) => d == 'cuenta')) {
      return true;
    }
    if (_destinoGanancia.values.any((d) => d == 'cuenta')) return true;
    if (_repartos.values.any((r) => r.gananciaAFondo > 0.009)) return true;
    return false;
  }

  VoidCallback? get _accionPrincipal {
    final sinVentas =
        _confirming ||
        _loading ||
        !_repartosValidos ||
        _ventas == null ||
        _ventas!.ordenesElegibles == 0;
    final sinCuenta = _pideCuentaFondo && _idCuentaEnvio == null;
    if (_paso < 2) {
      if (sinVentas ||
          (_paso == 0 && _errorExtraccion() != null) ||
          (_paso == 1 && sinCuenta)) {
        return null;
      }
      return () => setState(() {
        _aplicarRepartosAMedios();
        _paso += 1;
      });
    }
    final hayLiquidacion = (_ventas?.medios ?? const <FdiVentaMedioMoneda>[])
        .any((m) => m.montoGananciaRetirada > 0);
    if (sinVentas ||
        (hayLiquidacion && !_participacionValida) ||
        sinCuenta ||
        _errorFondo() != null) {
      return null;
    }
    return _confirmar;
  }

  int? get _medioReferencia =>
      _ventas == null || _ventas!.medios.isEmpty
      ? null
      : _ventas!.medios.first.idMedioPago;

  bool get _hayGananciaAlFondo =>
      _repartos.values.any((r) => r.gananciaAFondo > 0.009);

  Object _detalleEnvio(List<Map<String, dynamic>> pagos) {
    if (_capital.isEmpty && _pendiente.isEmpty && !_hayGananciaAlFondo) {
      return pagos;
    }
    final medio = _medioReferencia;
    Map<String, dynamic> destino(int id, String cual) {
      final esCuenta = cual == 'cuenta';
      return {
        'id_inversor': id,
        'destino': esCuenta ? 'cuenta' : 'efectivo',
        if (esCuenta) 'id_cuenta': _cuentaCapital[id],
        if (esCuenta) 'id_medio_pago': medio,
        'saldar_pendiente': _saldarPendiente[id] == true && esCuenta,
      };
    }

    final inversores = <int>{
      for (final fila in _capital) (fila['id_inversor'] as num).toInt(),
      for (final fila in _pendiente) (fila['id_inversor'] as num).toInt(),
    };
    final deGanancia = <int>{
      ...inversores,
      if (_hayGananciaAlFondo)
        for (final inv in _inversores) (inv['id'] as num).toInt(),
    };
    return {
      'pagos': pagos,
      'destinos_capital': [
        for (final id in inversores)
          {
            ...destino(id, _destinoCapital[id] ?? 'efectivo'),
            if (_coberturasDe(id).isNotEmpty) 'coberturas': _coberturasDe(id),
          },
      ],
      'destinos_ganancia': [
        for (final id in deGanancia) _destinoGananciaDe(id, destino),
      ],
    };
  }

  Map<String, dynamic> _destinoGananciaDe(
    int id,
    Map<String, dynamic> Function(int, String) destino,
  ) {
    final base = destino(id, _destinoGanancia[id] ?? 'efectivo');
    final fondo = _lineasFondoDe(id);
    if (fondo.isEmpty) return base;
    return {
      ...base,
      if (_cuentaCapital[id] != null) 'id_cuenta': _cuentaCapital[id],
      'fondo': fondo,
    };
  }

  List<Map<String, dynamic>> _lineasFondoDe(int id) {
    _prepararFondo();
    final out = <Map<String, dynamic>>[];
    for (final entry in _repartos.entries) {
      if (entry.value.gananciaAFondo <= 0.009) continue;
      final parte = _fondoPartes['$id|${entry.key}'];
      final monto = parte == null
          ? 0.0
          : (_RepartoMoneda.parse(parte.montoCtrl.text) ?? 0);
      final pct = parte == null
          ? 0.0
          : (_RepartoMoneda.parse(parte.pctCtrl.text) ?? 0);
      if (monto <= 0.009) continue;
      out.add({
        'moneda': entry.key,
        'monto': double.parse(monto.toStringAsFixed(2)),
        'porcentaje': double.parse(pct.toStringAsFixed(2)),
        'id_medio_pago': _medioDe(entry.key),
        'id_cuenta': _cuentaCapital[id],
      });
    }
    return out;
  }

  void _prepararFondo() {
    final ids = [for (final inv in _inversores) (inv['id'] as num).toInt()];
    if (ids.isEmpty) return;
    for (final entry in _repartos.entries) {
      final moneda = entry.key;
      final total = double.parse(entry.value.gananciaAFondo.toStringAsFixed(2));
      if (total <= 0.009) continue;
      final previa = _fondoTotal[moneda];
      final completa = ids.every(
        (id) => _fondoPartes.containsKey('$id|$moneda'),
      );
      if (previa != null && (previa - total).abs() < 0.001 && completa) {
        continue;
      }
      final montos = _montosFondoIniciales(ids, total);
      for (var i = 0; i < ids.length; i++) {
        final parte = _fondoPartes.putIfAbsent(
          '${ids[i]}|$moneda',
          _ParteFondo.new,
        );
        parte.montoCtrl.text = montos[i].toStringAsFixed(2);
        parte.pctCtrl.text = (montos[i] / total * 100).toStringAsFixed(2);
      }
      _fondoTotal[moneda] = total;
    }
  }

  List<double> _montosFondoIniciales(List<int> ids, double total) {
    final pesos = <double>[];
    var sumaPct = 0.0;
    for (final id in ids) {
      final inv = _inversores.firstWhere(
        (i) => (i['id'] as num).toInt() == id,
      );
      final pct = (inv['porcentaje'] as num).toDouble();
      pesos.add(pct);
      sumaPct += pct;
    }
    final usarConfig = (sumaPct - 100).abs() < 0.05 && sumaPct > 0;
    final out = <double>[];
    var resto = total;
    for (var i = 0; i < ids.length; i++) {
      if (i == ids.length - 1) {
        out.add(double.parse(resto.clamp(0, total).toStringAsFixed(2)));
        break;
      }
      final peso = usarConfig ? pesos[i] / 100 : 1 / ids.length;
      final crudo = double.parse((total * peso).toStringAsFixed(2));
      final parte = double.parse(crudo.clamp(0, resto).toStringAsFixed(2));
      out.add(parte);
      resto = double.parse((resto - parte).toStringAsFixed(2));
    }
    return out;
  }

  String? _errorFondo() {
    if (!_hayGananciaAlFondo) return null;
    _prepararFondo();
    if (_inversores.isEmpty) {
      return 'Agrega inversores activos para repartir la ganancia del fondo.';
    }
    for (final entry in _repartos.entries) {
      final total = double.parse(entry.value.gananciaAFondo.toStringAsFixed(2));
      if (total <= 0.009) continue;
      var sumPct = 0.0;
      var sumMonto = 0.0;
      for (final inv in _inversores) {
        final id = (inv['id'] as num).toInt();
        final nombre = inv['nombre']?.toString() ?? 'Inversor';
        final parte = _fondoPartes['$id|${entry.key}'];
        final pct = parte == null
            ? null
            : _RepartoMoneda.parse(parte.pctCtrl.text);
        final monto = parte == null
            ? null
            : _RepartoMoneda.parse(parte.montoCtrl.text);
        if (pct == null || monto == null || pct < 0 || monto < 0) {
          return 'Completa el porcentaje y el monto de cada inversor en ${entry.key}.';
        }
        sumPct += pct;
        sumMonto += monto;
        if (monto > 0.009 && _cuentaCapital[id] == null) {
          return 'Elige la cuenta de $nombre para la ganancia que entra al fondo.';
        }
      }
      if ((sumPct - 100).abs() > 0.05) {
        return 'Los porcentajes de ${entry.key} deben sumar 100.';
      }
      if ((sumMonto - total).abs() > 0.02) {
        return 'Los montos de ${entry.key} deben sumar ${_fmt.format(total)} ${entry.key}.';
      }
    }
    return null;
  }

  double _montoInversor(FdiVentaMedioMoneda medio, int index) {
    if (!_participacionValida || medio.montoGananciaRetirada <= 0) return 0;
    if (_repartirIgual) {
      return repartirGanancia(
        medio.montoGananciaRetirada,
        _inversores.map((i) => (i['porcentaje'] as num).toDouble()).toList(),
        repartirIgual: true,
      )[index];
    }
    return repartirGanancia(
      medio.montoGananciaRetirada,
      _inversores.map((i) => (i['porcentaje'] as num).toDouble()).toList(),
    )[index];
  }

  Future<void> _confirmar() async {
    final ventas = _ventas;
    final idTienda = _idTienda;
    if (ventas == null || idTienda == null || _confirming || _loading) {
      return;
    }
    if (!_repartosValidos) {
      setState(
        () => _error =
            'En cada moneda, los destinos de la inversión (cuenta / liquidación) '
            'y de la ganancia (liquidación / fondo) deben sumar el total.',
      );
      return;
    }
    final cuentaId = _idCuentaEnvio;
    if (cuentaId == null) {
      setState(
        () => _error =
            'Elige o crea la cuenta de cada inversor que recibe dinero en el fondo.',
      );
      return;
    }
    final cobertura = _errorCobertura();
    if (cobertura != null) {
      setState(() => _error = cobertura);
      return;
    }
    if (_formKey.currentState?.validate() != true) return;

    _aplicarRepartosAMedios();
    final hayLiquidacion = ventas.medios.any((m) => m.montoGananciaRetirada > 0);
    if (hayLiquidacion && !_participacionValida) return;
    final fondoError = _errorFondo();
    if (fondoError != null) {
      setState(() => _error = fondoError);
      return;
    }
    final detalle = _detalleEnvio(_seleccion.detalleDe(ventas.medios));
    if (detalle is Map) {
      final pideCuenta = [
        ..._destinoCapital.entries,
        ..._destinoGanancia.entries,
      ].where((e) => e.value == 'cuenta');
      if (pideCuenta.any((e) => _cuentaCapital[e.key] == null) ||
          (pideCuenta.isNotEmpty && _medioReferencia == null)) {
        setState(
          () => _error =
              'Elige la cuenta del inversor para abonar el capital o la ganancia.',
        );
        return;
      }
    }
    setState(() => _confirming = true);
    try {
      // Montos en moneda nativa: sin tasa de conversión a CUP.
      var resp = await _service.crearLiquidacion(
        idTienda: idTienda,
        desde: _desde,
        hasta: _hasta,
        modo: _modo,
        idCuentaDestino: cuentaId,
        detalle: detalle,
        idempotencyKey: _idemKey,
        repartirIgual: _repartirIgual,
      );

      if (resp['status'] == 'requires_confirmation' &&
          resp['code'] == 'diferencia_ganancia') {
        final ok = await _confirmDiferencia(resp);
        if (ok != true) {
          if (mounted) setState(() => _confirming = false);
          return;
        }
        resp = await _service.crearLiquidacion(
          idTienda: idTienda,
          desde: _desde,
          hasta: _hasta,
          modo: _modo,
          idCuentaDestino: cuentaId,
          detalle: detalle,
          confirmarDiferencia: true,
          idempotencyKey: _idemKey,
          repartirIgual: _repartirIgual,
        );
      }

      if (!mounted) return;
      if (resp['status'] == 'ok') {
        Navigator.of(context).pop(true);
      } else {
        setState(() {
          _confirming = false;
          _error = resp['message']?.toString() ?? 'Respuesta inesperada';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _confirming = false;
        _error = '$e';
      });
    }
  }

  Future<bool?> _confirmDiferencia(Map<String, dynamic> resp) {
    final g = (resp['ganancia_reporte'] as num?)?.toDouble() ?? 0;
    final e = (resp['ganancia_retirada_equivalente'] as num?)?.toDouble() ?? 0;
    final d = (resp['diferencia'] as num?)?.toDouble() ?? 0;
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Diferencia de ganancia'),
        content: Text(
          'La ganancia retirada equivalente (${_fmt.format(e)} CUP) no coincide '
          'con la ganancia del reporte (${_fmt.format(g)} CUP).\n\n'
          'Diferencia: ${_fmt.format(d)} CUP. ¿Continuar de todas formas?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Confirmar'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context);
    final periodo =
        '${DateFormat('dd/MM/yyyy').format(_desde)} - '
        '${DateFormat('dd/MM/yyyy').format(_hasta)}';

    return Theme(
      data: base.copyWith(
        textTheme: base.textTheme.apply(fontSizeDelta: 2),
        primaryTextTheme: base.primaryTextTheme.apply(fontSizeDelta: 2),
      ),
      child: Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(
          leading: const AdminBackButton(color: Colors.white),
          title: const Text(
            'Crear liquidación',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
          ),
          backgroundColor: AppColors.primary,
          iconTheme: const IconThemeData(color: Colors.white),
          actions: const [EndDrawerButton()],
        ),
        endDrawer: const AdminDrawer(),
        body: Column(
          children: [
            if (widget.mostrarSelectorFechas) _barraFechas(periodo),
            Expanded(child: _cuerpo(periodo)),
          ],
        ),
        bottomNavigationBar: _barraAcciones(),
      ),
    );
  }

  Widget _barraFechas(String periodo) {
    return Material(
      color: AppColors.surface,
      child: InkWell(
        onTap: _confirming || _loading ? null : _cambiarRango,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: AppColors.border)),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.date_range,
                size: 20,
                color: AppColors.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Período a liquidar',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textSecondary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      periodo,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: _confirming || _loading ? null : _cambiarRango,
                child: const Text('Cambiar'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _cuerpo(String periodo) {
    if (_loading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: AppColors.primary),
            SizedBox(height: 16),
            Text('Cargando…'),
          ],
        ),
      );
    }
    if (_error != null && _ventas == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'No se pudieron cargar los datos de la liquidación.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
              ),
              TextButton(
                onPressed: () {
                  setState(() {
                    _loading = true;
                    _error = null;
                  });
                  _load();
                },
                child: const Text('Reintentar'),
              ),
            ],
          ),
        ),
      );
    }

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Form(
          key: _formKey,
          child: _buildContent(periodo),
        ),
      ),
    );
  }

  Widget _barraAcciones() {
    return SafeArea(
      child: Material(
        elevation: 8,
        color: AppColors.surface,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Row(
            children: [
              TextButton(
                onPressed: _confirming
                    ? null
                    : () => Navigator.of(context).pop(false),
                child: const Text('Cancelar'),
              ),
              if (_paso > 0) ...[
                const SizedBox(width: 8),
                TextButton(
                  onPressed:
                      _confirming ? null : () => setState(() => _paso -= 1),
                  child: const Text('Atrás'),
                ),
              ],
              const Spacer(),
              FilledButton(
                onPressed: _accionPrincipal,
                child: _confirming
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : Text(_paso < 2 ? 'Siguiente' : 'Confirmar'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _destinoGananciaLiquidacion() {
    if (_inversores.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _titulo('A dónde va su parte'),
        Text(
          'Extracción entrega el dinero ahora. '
          'Depósito al fondo lo deja en la cuenta de ese inversor.',
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: 12),
        for (var i = 0; i < _inversores.length; i++)
          _filaDestinoGanancia(_inversores[i], i),
      ],
    );
  }

  Widget _filaDestinoGanancia(Map<String, dynamic> inv, int index) {
    final id = (inv['id'] as num).toInt();
    final nombre = inv['nombre']?.toString() ?? 'Inversor';
    final destino = _destinoGanancia[id] ?? 'efectivo';
    final partes = _porMoneda((m) => _montoInversor(m, index));
    final montos = partes.entries
        .where((e) => e.value > 0)
        .map((e) => '${_fmt.format(e.value)} ${e.key}')
        .join(' · ');
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(nombre, style: theme.textTheme.titleSmall),
          if (montos.isNotEmpty)
            Text(
              montos,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
                fontWeight: FontWeight.w600,
              ),
            ),
          const SizedBox(height: 8),
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'efectivo', label: Text('Extracción')),
              ButtonSegment(value: 'cuenta', label: Text('Depósito al fondo')),
            ],
            selected: {destino},
            onSelectionChanged: _confirming
                ? null
                : (next) => setState(() => _destinoGanancia[id] = next.first),
          ),
          if (destino == 'cuenta') ...[
            const SizedBox(height: 8),
            _selectorCuentaFondo(id, nombre),
          ],
        ],
      ),
    );
  }

  Widget _titulo(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium),
  );

  Widget _importe(
    String label,
    String value, {
    bool destacado = false,
    Color? color,
  }) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(label, style: TextStyle(color: color)),
            ),
            const SizedBox(width: 16),
            Flexible(
              child: Text(
                value,
                textAlign: TextAlign.end,
                style: TextStyle(
                  color: color,
                  fontWeight: destacado ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      );

  Widget _lineaMonto({
    required String label,
    required double? value,
    required String moneda,
    required bool disponible,
    required Color color,
  }) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          SizedBox(
            width: 96,
            child: Text(
              label,
              style: theme.textTheme.titleSmall?.copyWith(
                color: color,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Expanded(
            child: Text(
              disponible ? '${_fmt.format(value ?? 0)} $moneda' : '—',
              style: theme.textTheme.titleLarge?.copyWith(
                color: color,
                fontWeight: FontWeight.w700,
                fontSize: 22,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _campoReparto({
    required String label,
    required TextEditingController controller,
    required String moneda,
    required VoidCallback onEdited,
  }) {
    return TextFormField(
      controller: controller,
      enabled: !_confirming,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [
        FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
      ],
      decoration: InputDecoration(
        labelText: label,
        suffixText: moneda,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
      onChanged: (_) {
        onEdited();
        setState(() {
          _aplicarRepartosAMedios();
          _error = null;
        });
      },
      validator: (_) => null,
    );
  }

  String _pct(double parte, double total) {
    if (total <= 0) return '0%';
    final p = parte * 100 / total;
    final texto = (p - p.roundToDouble()).abs() < 0.001
        ? p.toStringAsFixed(0)
        : p.toStringAsFixed(2);
    return '$texto%';
  }

  TextEditingController _ctrlExtraer(_TramoInversion tramo) {
    return _extraerCtrl.putIfAbsent(
      '${tramo.idInversor}|${tramo.moneda}',
      () => TextEditingController(text: '0.00'),
    );
  }

  double _montoExtraer(_TramoInversion tramo) {
    final n = _RepartoMoneda.parse(_ctrlExtraer(tramo).text);
    if (n == null || n <= 0) return 0;
    final tope = double.parse(tramo.monto.toStringAsFixed(2));
    if (n >= tope) return tope;
    return double.parse(n.toStringAsFixed(2));
  }

  double _alFondo(_TramoInversion tramo) {
    final resto = tramo.monto - _montoExtraer(tramo);
    return double.parse(resto.clamp(0, tramo.monto).toStringAsFixed(2));
  }

  void _syncDestinoExtraccion(int id) {
    final alFondo = _tramosVisibles()
        .where((t) => t.idInversor == id)
        .fold<double>(0, (s, t) => s + _alFondo(t));
    _destinoCapital[id] = alFondo > 0.009 ? 'cuenta' : 'efectivo';
  }

  String? _errorExtraccion() {
    for (final tramo in _tramosVisibles()) {
      final n = _RepartoMoneda.parse(_ctrlExtraer(tramo).text);
      if (n == null || n < 0 || n - tramo.monto > 0.009) {
        return 'La extracción de ${tramo.nombre} tiene que estar entre 0 y '
            '${_fmt.format(tramo.monto)} ${tramo.moneda}.';
      }
    }
    return null;
  }

  void _marcarExtraer(_TramoInversion tramo, bool on) {
    final key = '${tramo.idInversor}|${tramo.moneda}';
    if (on) {
      _extraerMarcados.add(key);
    } else {
      _extraerMarcados.remove(key);
      _ctrlExtraer(tramo).text = '0.00';
    }
    _syncDestinoExtraccion(tramo.idInversor);
    _volcarExtraccion(tramo.moneda);
  }

  void _marcarExtraccionMoneda(String moneda, bool on) {
    final r = _repartos[moneda];
    if (r == null) return;
    if (on) {
      _extraerMoneda.add(moneda);
    } else {
      _extraerMoneda.remove(moneda);
      r.inversionLiquidacionCtrl.text = '0.00';
      r.inversionCuentaCtrl.text = r.inversionTotal.toStringAsFixed(2);
    }
    _aplicarRepartosAMedios();
  }

  void _marcarFondo(String moneda, bool on) {
    final r = _repartos[moneda];
    if (r == null) return;
    if (on) {
      _fondoMarcados.add(moneda);
    } else {
      _fondoMarcados.remove(moneda);
      r.gananciaFondoCtrl.text = '0.00';
      r.gananciaLiquidacionCtrl.text = r.gananciaTotal.toStringAsFixed(2);
    }
    _aplicarRepartosAMedios();
  }

  Widget _casillaFinal({
    required bool value,
    required String label,
    required ValueChanged<bool>? onChanged,
  }) {
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onChanged == null ? null : () => onChanged(!value),
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IgnorePointer(
                child: Checkbox(
                  value: value,
                  onChanged: onChanged == null ? null : (_) {},
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
              Text(label),
            ],
          ),
        ),
      ),
    );
  }

  Widget _filasInversion(List<_TramoInversion> tramos) {
    final theme = Theme.of(context);
    final error = _errorExtraccion();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final tramo in tramos)
          Padding(
            key: ValueKey('extraer-${tramo.idInversor}-${tramo.moneda}'),
            padding: const EdgeInsets.only(top: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 4,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 220),
                child: Text(
                  tramo.nombre,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall,
                ),
              ),
              Text(
                _pct(
                  tramo.monto,
                  tramos
                      .where((t) => t.moneda == tramo.moneda)
                      .fold<double>(0, (s, t) => s + t.monto),
                ),
                style: theme.textTheme.titleSmall?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              Text(
                '${_fmt.format(tramo.monto)} ${tramo.moneda}',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              _casillaFinal(
                value: _extraerMarcados.contains(
                  '${tramo.idInversor}|${tramo.moneda}',
                ),
                label: 'Extraer inversión',
                onChanged: _confirming
                    ? null
                    : (v) => setState(() => _marcarExtraer(tramo, v)),
              ),
            ],
          ),
          if (_extraerMarcados.contains('${tramo.idInversor}|${tramo.moneda}'))
            Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _campoReparto(
                    label: 'Cantidad a extraer',
                    controller: _ctrlExtraer(tramo),
                    moneda: tramo.moneda,
                    onEdited: () {
                      _syncDestinoExtraccion(tramo.idInversor);
                      _volcarExtraccion(tramo.moneda);
                    },
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Queda en el fondo: ${_fmt.format(_alFondo(tramo))} ${tramo.moneda}',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
              ],
            ),
          ),
        if (error != null) ...[
          const SizedBox(height: 8),
          Text(error, style: TextStyle(color: theme.colorScheme.error)),
        ],
      ],
    );
  }

  Widget _extraerDeMoneda(_RepartoMoneda r) {
    final theme = Theme.of(context);
    final marcado = _extraerMoneda.contains(r.moneda);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: _casillaFinal(
            value: marcado,
            label: 'Extraer inversión',
            onChanged: _confirming
                ? null
                : (v) => setState(() => _marcarExtraccionMoneda(r.moneda, v)),
          ),
        ),
        if (marcado) ...[
          const SizedBox(height: 8),
          _campoReparto(
            label: 'Cantidad a extraer',
            controller: r.inversionLiquidacionCtrl,
            moneda: r.moneda,
            onEdited: () => r.completarPar(inversion: true, desdeA: false),
          ),
          if (!r.inversionValida)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'No puede pasar de ${_fmt.format(r.inversionTotal)} ${r.moneda}.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
        ],
      ],
    );
  }

  Widget _gananciaAlFondoDeMoneda(_RepartoMoneda r) {
    final theme = Theme.of(context);
    final marcado = _fondoMarcados.contains(r.moneda);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          controlAffinity: ListTileControlAffinity.leading,
          title: const Text('Parte al fondo'),
          subtitle: Text(
            marcado
                ? 'Indica cuánto de esta ganancia entra al fondo. El resto se reparte en el último paso.'
                : 'Toda la ganancia se reparte en el último paso.',
          ),
          value: marcado,
          onChanged: _confirming
              ? null
              : (v) => setState(() => _marcarFondo(r.moneda, v == true)),
        ),
        if (marcado)
          _campoReparto(
            label: 'Monto que entra al fondo',
            controller: r.gananciaFondoCtrl,
            moneda: r.moneda,
            onEdited: () => r.completarPar(inversion: false, desdeA: false),
          ),
        if (marcado && !r.gananciaValida)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'No puede pasar de ${_fmt.format(r.gananciaTotal)} ${r.moneda}.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
      ],
    );
  }

  void _volcarExtraccion(String moneda) {
    if (_capital.isNotEmpty) return;
    final reparto = _repartos[moneda];
    if (reparto == null) return;
    final tramos = _tramosVisibles().where((t) => t.moneda == moneda);
    final extraer = tramos.fold<double>(0, (s, t) => s + _montoExtraer(t));
    final fondo = tramos.fold<double>(0, (s, t) => s + _alFondo(t));
    reparto.inversionCuentaCtrl.text = extraer == 0 && fondo == 0
        ? reparto.inversionCuentaCtrl.text
        : fondo.toStringAsFixed(2);
    reparto.inversionLiquidacionCtrl.text = extraer.toStringAsFixed(2);
    _aplicarRepartosAMedios();
  }

  Widget _decisionInversion() {
    final enTarjetas = _totalesUi.map((t) => t.moneda).toSet();
    final tramos = [
      for (final tramo in _tramosVisibles())
        if (!enTarjetas.contains(tramo.moneda)) tramo,
    ];
    if (tramos.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _titulo('Cuánto puso cada inversor'),
        Text(
          'Cada línea es su parte. Marca Extraer inversión para indicar cuánto saca.',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 8),
        _filasInversion(tramos),
      ],
    );
  }

  Widget _inversionPorInversor() {
    _asegurarConversiones();
    final theme = Theme.of(context);
    final tramos = _tramosInversion();
    final vistas = <String>[];
    for (final t in tramos) {
      if (!vistas.contains(t.moneda)) vistas.add(t.moneda);
    }
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Inversión por inversor',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 8),
            for (final tramo in tramos)
              _importe(
                '${tramo.nombre} · ${_pct(tramo.monto, _debido(tramo.moneda))}',
                '${_fmt.format(tramo.monto)} ${tramo.moneda}',
                destacado: true,
                color: AppColors.textPrimary,
              ),
            for (final moneda in vistas) ...[
              const SizedBox(height: 8),
              Text(
                'Recaudado en $moneda: ${_fmt.format(_recaudado(moneda))}. '
                'La inversión es ${_fmt.format(_debido(moneda))} $moneda.',
                style: theme.textTheme.bodySmall,
              ),
              if (tramos
                      .where((t) => t.moneda == moneda)
                      .fold<double>(0, (s, t) => s + t.faltante) >
                  0.009)
                _faltanteMoneda(moneda),
            ],
          ],
        ),
      ),
    );
  }

  Widget _faltanteMoneda(String moneda) {
    final theme = Theme.of(context);
    final falta = _tramosInversion()
        .where((t) => t.moneda == moneda)
        .fold<double>(0, (s, t) => s + t.faltante);
    final origenes = _origenesPara(moneda);
    final conv = _conversiones[moneda];
    final tasa = conv == null ? null : _RepartoMoneda.parse(conv.tasaCtrl.text);
    final equivalente = conv?.monedaOrigen != null && tasa != null && tasa > 0
        ? double.parse((falta * tasa).toStringAsFixed(2))
        : null;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Faltan ${_fmt.format(falta)} $moneda.',
            style: theme.textTheme.titleSmall?.copyWith(
              color: theme.colorScheme.error,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          if (origenes.isEmpty)
            Text(
              'No hay otra moneda recaudada para cubrir ese faltante.',
              style: theme.textTheme.bodySmall,
            )
          else ...[
            DropdownButtonFormField<String>(
              initialValue: origenes.contains(conv?.monedaOrigen)
                  ? conv?.monedaOrigen
                  : null,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Convertir el faltante desde',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: [
                for (final origen in origenes)
                  DropdownMenuItem(
                    value: origen,
                    child: Text(
                      '$origen · sobran ${_fmt.format(_sobrante(origen))}',
                    ),
                  ),
              ],
              onChanged: _confirming
                  ? null
                  : (v) => setState(() => conv?.monedaOrigen = v),
            ),
            const SizedBox(height: 8),
            TextFormField(
              controller: conv?.tasaCtrl,
              enabled: !_confirming,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
              ],
              decoration: InputDecoration(
                labelText: 'Cuántos ${conv?.monedaOrigen ?? '…'} por 1 $moneda',
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
            if (equivalente != null) ...[
              const SizedBox(height: 6),
              Text(
                'Se convierten ${_fmt.format(falta)} $moneda '
                'desde ${_fmt.format(equivalente)} ${conv!.monedaOrigen}.',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _bloqueMoneda(FdiTotalMoneda t) {
    final theme = Theme.of(context);
    final r = _repartos[t.moneda];
    if (r == null) return const SizedBox.shrink();

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              t.moneda,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 8),
            _lineaMonto(
              label: 'Venta',
              value: t.venta,
              moneda: t.moneda,
              disponible: true,
              color: AppColors.primary,
            ),
            _lineaMonto(
              label: 'Inversión',
              value: t.inversion,
              moneda: t.moneda,
              disponible: t.utilidadCompleta,
              color: AppColors.textPrimary,
            ),
            if (_tramosVisibles().any((x) => x.moneda == t.moneda))
              _filasInversion([
                for (final tramo in _tramosVisibles())
                  if (tramo.moneda == t.moneda) tramo,
              ])
            else if (_capital.isEmpty)
              _extraerDeMoneda(r),
            _lineaMonto(
              label: 'Ganancia',
              value: t.ganancia,
              moneda: t.moneda,
              disponible: t.utilidadCompleta,
              color: AppColors.success,
            ),
            if (t.utilidadCompleta) _gananciaAlFondoDeMoneda(r),
          ],
        ),
      ),
    );
  }

  Widget _cuentasDelFondo() {
    final alFondo = [
      for (final inv in _inversores)
        if (_capital.isEmpty ||
            (_destinoCapital[(inv['id'] as num).toInt()] ?? 'efectivo') ==
                'cuenta')
          inv,
    ];
    if (alFondo.isEmpty) {
      return const Text(
        'Ningún inversor manda su inversión al fondo. No hay cuenta que elegir.',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _titulo('Cuenta de cada inversor'),
        Text(
          'El dinero que entra al fondo queda en la cuenta de quien lo puso. '
          'Si no tiene cuenta, créala aquí.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        for (final inv in alFondo) _filaCuentaInversor(inv),
      ],
    );
  }

  Widget _filaCuentaInversor(Map<String, dynamic> inv) {
    final id = (inv['id'] as num).toInt();
    final nombre = inv['nombre']?.toString() ?? 'Inversor';
    final propias = _cuentasDe(id);
    final elegida = _cuentaCapital[id];
    final valor = propias.any((c) => c.id == elegida) ? elegida : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(nombre, style: Theme.of(context).textTheme.titleSmall),
          for (final tramo in _tramosInversion())
            if (tramo.idInversor == id)
              Text(
                '${_pct(tramo.monto, _debido(tramo.moneda))} de la inversión · '
                '${_fmt.format(tramo.monto)} ${tramo.moneda}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
          const SizedBox(height: 6),
          if (propias.isEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: _confirming ? null : () => _crearCuentaDe(id, nombre),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Crear cuenta'),
              ),
            )
          else
            DropdownButtonFormField<int>(
              initialValue: valor,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Su cuenta',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: [
                for (final c in propias)
                  DropdownMenuItem(value: c.id, child: Text(c.nombre)),
              ],
              onChanged: _confirming
                  ? null
                  : (v) => setState(() => _cuentaCapital[id] = v),
            ),
        ],
      ),
    );
  }

  Widget _gananciaAlFondo() {
    final monedas = [
      for (final entry in _repartos.entries)
        if (entry.value.gananciaAFondo > 0.009) entry.key,
    ];
    if (monedas.isEmpty) return const SizedBox.shrink();
    _prepararFondo();
    final theme = Theme.of(context);
    final error = _errorFondo();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _titulo('Ganancia que entra al fondo'),
        Text(
          'Define el porcentaje y el monto de cada inversor. '
          'Los porcentajes suman 100 y los montos el total de la moneda.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        for (final moneda in monedas) ...[
          Text(
            '$moneda · ${_fmt.format(_repartos[moneda]!.gananciaAFondo)}',
            style: theme.textTheme.titleSmall?.copyWith(
              color: AppColors.success,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          for (final inv in _inversores) _filaFondo(inv, moneda),
          _sumaFondo(moneda),
          const SizedBox(height: 8),
        ],
        if (error != null)
          Text(error, style: TextStyle(color: theme.colorScheme.error)),
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _filaFondo(Map<String, dynamic> inv, String moneda) {
    final id = (inv['id'] as num).toInt();
    final nombre = inv['nombre']?.toString() ?? 'Inversor';
    final parte = _fondoPartes['$id|$moneda'];
    if (parte == null) return const SizedBox.shrink();
    final monto = _RepartoMoneda.parse(parte.montoCtrl.text) ?? 0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(nombre, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextFormField(
                  controller: parte.pctCtrl,
                  enabled: !_confirming,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                  ],
                  decoration: const InputDecoration(
                    labelText: 'Porcentaje',
                    suffixText: '%',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (_) => setState(() => _aplicarPctFondo(parte, moneda)),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextFormField(
                  controller: parte.montoCtrl,
                  enabled: !_confirming,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                  ],
                  decoration: InputDecoration(
                    labelText: 'Monto',
                    suffixText: moneda,
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (_) =>
                      setState(() => _aplicarMontoFondo(parte, moneda)),
                ),
              ),
            ],
          ),
          if (monto > 0.009) ...[
            const SizedBox(height: 6),
            _selectorCuentaFondo(id, nombre),
          ],
        ],
      ),
    );
  }

  void _aplicarPctFondo(_ParteFondo parte, String moneda) {
    final total = _repartos[moneda]?.gananciaAFondo ?? 0;
    final pct = _RepartoMoneda.parse(parte.pctCtrl.text);
    if (pct == null || total <= 0) return;
    final monto = (total * pct / 100).clamp(0.0, total);
    parte.montoCtrl.text = monto.toStringAsFixed(2);
  }

  void _aplicarMontoFondo(_ParteFondo parte, String moneda) {
    final total = _repartos[moneda]?.gananciaAFondo ?? 0;
    final monto = _RepartoMoneda.parse(parte.montoCtrl.text);
    if (monto == null || total <= 0) return;
    final pct = (monto / total * 100).clamp(0.0, 100.0);
    parte.pctCtrl.text = pct.toStringAsFixed(2);
  }

  Widget _selectorCuentaFondo(int id, String nombre) {
    final propias = _cuentasDe(id);
    final elegida = _cuentaCapital[id];
    final valor = propias.any((c) => c.id == elegida) ? elegida : null;
    if (propias.isEmpty) {
      return Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          onPressed: _confirming ? null : () => _crearCuentaDe(id, nombre),
          icon: const Icon(Icons.add, size: 18),
          label: const Text('Crear cuenta'),
        ),
      );
    }
    return DropdownButtonFormField<int>(
      initialValue: valor,
      isExpanded: true,
      decoration: const InputDecoration(
        labelText: 'Cuenta del inversor',
        border: OutlineInputBorder(),
        isDense: true,
      ),
      items: [
        for (final c in propias)
          DropdownMenuItem(value: c.id, child: Text(c.nombre)),
      ],
      onChanged: _confirming
          ? null
          : (v) => setState(() => _cuentaCapital[id] = v),
    );
  }

  Widget _sumaFondo(String moneda) {
    final total = _repartos[moneda]?.gananciaAFondo ?? 0;
    var sumPct = 0.0;
    var sumMonto = 0.0;
    var completo = true;
    for (final inv in _inversores) {
      final id = (inv['id'] as num).toInt();
      final parte = _fondoPartes['$id|$moneda'];
      final pct = parte == null ? null : _RepartoMoneda.parse(parte.pctCtrl.text);
      final monto = parte == null
          ? null
          : _RepartoMoneda.parse(parte.montoCtrl.text);
      if (pct == null || monto == null) {
        completo = false;
        continue;
      }
      sumPct += pct;
      sumMonto += monto;
    }
    final pctOk = completo && (sumPct - 100).abs() <= 0.05;
    final montoOk =
        completo && (sumMonto - total).abs() <= 0.02 && total > 0.009;
    final ok = pctOk && montoOk;
    final theme = Theme.of(context);
    return Text(
      'Porcentajes: ${sumPct.toStringAsFixed(2)}% · '
      'Montos: ${_fmt.format(sumMonto)} $moneda'
      '${ok ? ' ✓' : ''}',
      style: theme.textTheme.bodySmall?.copyWith(
        color: ok ? AppColors.success : theme.colorScheme.error,
        fontWeight: FontWeight.w600,
      ),
    );
  }

  Widget _repartoInversores() {
    final theme = Theme.of(context);
    final hayGananciaLiquidacion =
        (_ventas?.medios ?? const []).any((m) => m.montoGananciaRetirada > 0);
    if (!hayGananciaLiquidacion) {
      return Text(
        'No hay ganancia a liquidación: no se reparte a inversores.',
        style: theme.textTheme.bodyMedium,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _titulo('Reparto entre inversores'),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: const Text('Repartir a partes iguales'),
          subtitle: Text(
            _repartirIgual
                ? '${_inversores.length} inversores activos'
                : 'Usar los porcentajes configurados',
          ),
          value: _repartirIgual,
          onChanged: _confirming || _inversores.isEmpty
              ? null
              : (v) => setState(() => _repartirIgual = v == true),
        ),
        if (!_participacionValida)
          Text(
            _inversores.isEmpty
                ? 'Agrega inversores activos en Fondo de Inversión → Config.'
                : 'Los porcentajes no suman 100%. Usa partes iguales o corrígelos en Config.',
            style: TextStyle(color: theme.colorScheme.error),
          )
        else ...[
          for (var i = 0; i < _inversores.length; i++)
            _importe(
              _repartirIgual
                  ? '${_inversores[i]['nombre']}'
                  : '${_inversores[i]['nombre']} · ${_inversores[i]['porcentaje']}%',
              _porMoneda((m) => _montoInversor(m, i)).entries
                  .where((e) => e.value > 0)
                  .map(
                    (e) => '${NumberFormat('#,##0').format(e.value)} ${e.key}',
                  )
                  .join('\n'),
            ),
        ],
      ],
    );
  }

  Map<String, double> _porMoneda(double Function(FdiVentaMedioMoneda) monto) {
    final totales = <String, double>{};
    for (final medio in _ventas!.medios) {
      totales.update(
        medio.moneda,
        (v) => v + monto(medio),
        ifAbsent: () => monto(medio),
      );
    }
    return totales;
  }

  Widget _yaLiquidado() {
    if (_liquidadas.isEmpty) return const SizedBox.shrink();
    final fechas = DateFormat('dd/MM/yyyy');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _titulo('Ya liquidado en este período'),
        for (final l in _liquidadas)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '${fechas.format(l.fechaDesde)} – ${fechas.format(l.fechaHasta)}'
                    ' · ${l.cantidadOrdenes} '
                    '${l.cantidadOrdenes == 1 ? 'orden' : 'órdenes'}',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  _importe(
                    'Venta liquidada',
                    '${_fmt.format(l.ventaTotal)} CUP',
                  ),
                  _importe(
                    'Costo liquidado',
                    '${_fmt.format(l.costoTotal)} CUP',
                  ),
                  _importe(
                    'Ganancia liquidada',
                    '${_fmt.format(l.gananciaReporte)} CUP',
                    destacado: true,
                  ),
                  for (final d in l.detalle)
                    _importe(
                      d['moneda']?.toString() ?? 'CUP',
                      'Vendido ${_fmt.format((d['monto_vendido'] as num?)?.toDouble() ?? 0)}'
                      ' · inversión ${_fmt.format((d['monto_inversion'] as num?)?.toDouble() ?? 0)}'
                      ' · ganancia ${_fmt.format((d['monto_ganancia_retirada'] as num?)?.toDouble() ?? 0)}',
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildContent(String periodo) {
    final v = _ventas!;
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!widget.mostrarSelectorFechas) ...[
            Text(periodo, style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
          ],
          if (v.ordenesElegibles == 0) ...[
            const SizedBox(height: 8),
            Text(
              v.ordenesExcluidas > 0
                  ? 'Ya está liquidado todo lo de este período.'
                  : 'No hay ventas pendientes de liquidar en este período.',
              style: theme.textTheme.titleMedium,
            ),
            if (v.ordenesExcluidas > 0) ...[
              const SizedBox(height: 16),
              _yaLiquidado(),
            ],
          ] else ...[
            Text(
              '${v.ordenesElegibles} órdenes por liquidar'
              '${v.ordenesExcluidas > 0 ? ' · ${v.ordenesExcluidas} ya liquidadas' : ''}',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 16),
            if (_paso == 0 && v.ordenesExcluidas > 0) ...[
              _yaLiquidado(),
              const SizedBox(height: 16),
            ],
            Text(
              _paso == 0
                  ? 'Paso 1 de 3 · Hacia dónde va cada concepto'
                  : _paso == 1
                  ? 'Paso 2 de 3 · A dónde va la inversión'
                  : 'Paso 3 de 3 · A dónde va la ganancia',
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 12),
            if (_paso == 0) ...[
              for (final t in _totalesUi) _bloqueMoneda(t),
              if (_tramosVisibles().isNotEmpty) ...[
                const SizedBox(height: 8),
                _decisionInversion(),
              ],
              Text(
                'Marca Extraer inversión para sacar una parte. '
                'Marca Parte al fondo para dejar ganancia en el fondo; '
                'el resto se reparte en el último paso.',
                style: theme.textTheme.bodyMedium,
              ),
            ] else if (_paso == 1) ...[
              if (_capital.isNotEmpty) ...[
                _inversionPorInversor(),
                const SizedBox(height: 12),
              ],
              _cuentasDelFondo(),
            ] else ...[
              _repartoInversores(),
              const SizedBox(height: 16),
              _gananciaAlFondo(),
              _destinoGananciaLiquidacion(),
            ],
          ],
          if (_error != null) ...[
            const SizedBox(height: 16),
            Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
            TextButton(
              onPressed: _confirming
                  ? null
                  : () {
                      setState(() {
                        _loading = true;
                        _error = null;
                      });
                      _reloadVentas();
                    },
              child: const Text('Recargar montos'),
            ),
          ],
        ],
      ),
    );
  }
}

/// Reparto editable por moneda.
///
/// Inversión: cuenta del fondo (depósito) + liquidación directa.
/// Ganancia: liquidación (inversores) + fondo de inversión (depósito).
class _RepartoMoneda {
  final String moneda;
  double inversionTotal;
  double gananciaTotal;

  final inversionCuentaCtrl = TextEditingController();
  final inversionLiquidacionCtrl = TextEditingController();
  final gananciaLiquidacionCtrl = TextEditingController();
  final gananciaFondoCtrl = TextEditingController();

  _RepartoMoneda({
    required this.moneda,
    required this.inversionTotal,
    required this.gananciaTotal,
  }) {
    _setDefaults();
  }

  void _setDefaults() {
    // Default: inversión a cuenta; ganancia a liquidación.
    inversionCuentaCtrl.text = _fmt(inversionTotal);
    inversionLiquidacionCtrl.text = _fmt(0);
    gananciaLiquidacionCtrl.text = _fmt(gananciaTotal);
    gananciaFondoCtrl.text = _fmt(0);
  }

  void actualizarTotales({
    required double inversion,
    required double ganancia,
  }) {
    inversionTotal = inversion;
    gananciaTotal = ganancia;
    if (_enDefault) {
      _setDefaults();
    }
  }

  bool get _enDefault {
    final invC = parse(inversionCuentaCtrl.text) ?? -1;
    final invL = parse(inversionLiquidacionCtrl.text) ?? -1;
    final ganL = parse(gananciaLiquidacionCtrl.text) ?? -1;
    final ganF = parse(gananciaFondoCtrl.text) ?? -1;
    return invL == 0 && ganF == 0 && invC >= 0 && ganL >= 0;
  }

  static String _fmt(double v) => v.toStringAsFixed(2);

  static double? parse(String raw) {
    final t = raw.trim().replaceAll(',', '.');
    if (t.isEmpty) return null;
    return double.tryParse(t);
  }

  /// Al editar un destino, completa el otro para que sumen el total.
  void completarPar({
    required bool inversion,
    required bool desdeA,
  }) {
    final total = inversion ? inversionTotal : gananciaTotal;
    final aCtrl = inversion
        ? (desdeA ? inversionCuentaCtrl : inversionLiquidacionCtrl)
        : (desdeA ? gananciaLiquidacionCtrl : gananciaFondoCtrl);
    final bCtrl = inversion
        ? (desdeA ? inversionLiquidacionCtrl : inversionCuentaCtrl)
        : (desdeA ? gananciaFondoCtrl : gananciaLiquidacionCtrl);
    final a = parse(aCtrl.text);
    if (a == null || a < 0) return;
    final b = double.parse((total - a).clamp(0.0, total).toStringAsFixed(2));
    bCtrl.text = _fmt(b);
  }

  double get inversionACuenta => parse(inversionCuentaCtrl.text) ?? 0;
  double get inversionALiquidacion => parse(inversionLiquidacionCtrl.text) ?? 0;
  double get gananciaALiquidacion => parse(gananciaLiquidacionCtrl.text) ?? 0;
  double get gananciaAFondo => parse(gananciaFondoCtrl.text) ?? 0;

  /// Lo que se deposita en la cuenta FDI seleccionada.
  double get montoADepositar =>
      double.parse((inversionACuenta + gananciaAFondo).toStringAsFixed(2));

  bool _parValido(double total, TextEditingController a, TextEditingController b) {
    final va = parse(a.text);
    final vb = parse(b.text);
    if (va == null || vb == null || va < 0 || vb < 0) return false;
    return (va + vb - total).abs() < 0.015;
  }

  bool get inversionValida => _parValido(
    inversionTotal,
    inversionCuentaCtrl,
    inversionLiquidacionCtrl,
  );

  bool get gananciaValida => _parValido(
    gananciaTotal,
    gananciaLiquidacionCtrl,
    gananciaFondoCtrl,
  );

  bool get esValido => inversionValida && gananciaValida;

  void dispose() {
    inversionCuentaCtrl.dispose();
    inversionLiquidacionCtrl.dispose();
    gananciaLiquidacionCtrl.dispose();
    gananciaFondoCtrl.dispose();
  }
}

class _TramoInversion {
  final int idInversor;
  final String nombre;
  final String moneda;
  final double monto;
  final double enOriginal;
  final double faltante;

  const _TramoInversion({
    required this.idInversor,
    required this.nombre,
    required this.moneda,
    required this.monto,
    required this.enOriginal,
    required this.faltante,
  });
}

class _ConversionFaltante {
  String? monedaOrigen;
  final tasaCtrl = TextEditingController();
}

class _ParteFondo {
  final pctCtrl = TextEditingController();
  final montoCtrl = TextEditingController();

  void dispose() {
    pctCtrl.dispose();
    montoCtrl.dispose();
  }
}
