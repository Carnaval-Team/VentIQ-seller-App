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
  String _fmtEspacio(num v) => _fmt.format(v).replaceAll(',', ' ');
  final _formKey = GlobalKey<FormState>();

  late DateTime _desde;
  late DateTime _hasta;

  bool _loading = true;
  bool _confirming = false;
  String? _error;
  int? _idTienda;
  int _paso = 0;

  /// Totales venta/costo/ganancia por moneda. Desde Proveedores llegan en el
  /// widget; desde el Fondo se cargan con el mismo reporte producto×moneda.
  List<TotalesPorMonedaProducto> _totalesPorMoneda = [];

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

  /// Se renueva al cambiar el rango: no puede ser `final`.
  late String _idemKey;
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
    if (_totalesPorMoneda.isNotEmpty) {
      return [
        for (final t in _totalesPorMoneda)
          FdiTotalMoneda(
            moneda: t.moneda,
            venta: t.ingresos,
            inversion: t.utilidadCompleta ? (t.costo ?? 0) : 0,
            ganancia: t.utilidadCompleta ? (t.ganancia ?? 0) : 0,
            utilidadCompleta: t.utilidadCompleta,
          ),
      ];
    }
    // Respaldo si el reporte producto×moneda falló: solo el agregado CUP FDI.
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
    _totalesPorMoneda = List.of(widget.totalesPorMoneda);
    _idemKey = _service.newIdempotencyKey();
    _load();
  }

  /// Misma fuente que Ventas → Proveedores: producto×moneda del período.
  Future<void> _asegurarTotalesPorMoneda() async {
    // Ruta Proveedores: totales ya vienen del filtro; no recalcular.
    if (widget.totalesPorMoneda.isNotEmpty && !widget.mostrarSelectorFechas) {
      _totalesPorMoneda = widget.totalesPorMoneda;
      return;
    }
    try {
      final filas = await SalesService.getProductSalesReportPorMoneda(
        fechaDesde: _desde,
        fechaHasta: _hasta,
        filtroFecha: _modo,
      );
      _totalesPorMoneda = agregarTotalesPorMoneda(filas);
    } catch (_) {
      // Sin este reporte se mantiene el respaldo CUP de `_ventas`.
      _totalesPorMoneda = const [];
    }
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
      _totalesPorMoneda = const [];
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

  /// Tope real de la liquidación FDI: Σ pagos elegibles de esa moneda.
  /// El reporte de productos puede traer costo+ganancia mayores que lo cobrado.
  double _vendidoMedios(String moneda) {
    final medios = _ventas?.medios ?? const <FdiVentaMedioMoneda>[];
    return medios
        .where((m) => m.moneda == moneda)
        .fold<double>(0, (s, m) => s + m.montoVendido);
  }

  (double inversion, double ganancia) _caparAVendido(
    String moneda, {
    required double inversion,
    required double ganancia,
  }) {
    final tope = _vendidoMedios(moneda);
    if (tope <= 0) return (0, 0);
    var gan = ganancia;
    var inv = inversion;
    if (gan > tope) {
      gan = tope;
      inv = 0;
    } else if (inv + gan > tope) {
      inv = tope - gan;
    }
    return (
      double.parse(inv.toStringAsFixed(2)),
      double.parse(gan.toStringAsFixed(2)),
    );
  }

  /// Capital que el servidor devolverá en [moneda]. Con capital por inversor,
  /// la ganancia es lo vendido menos este capital: el costo del reporte usa el
  /// precio promedio y no coincide con el costo de las compras.
  double _capitalEnMoneda(String moneda) => _capital
      .where((f) => (f['moneda'] ?? 'CUP').toString() == moneda)
      .fold<double>(0, (s, f) => s + ((f['monto'] as num?)?.toDouble() ?? 0));

  void _inicializarRepartos() {
    for (final t in _totalesUi) {
      var rawInv = t.utilidadCompleta ? t.inversion : 0.0;
      var rawGan = t.utilidadCompleta ? t.ganancia : 0.0;
      if (_capital.isNotEmpty) {
        rawInv = _capitalEnMoneda(t.moneda);
        final vendido = _vendidoMedios(t.moneda);
        rawGan = vendido > rawInv ? vendido - rawInv : 0.0;
      }
      final capped = _caparAVendido(
        t.moneda,
        inversion: rawInv,
        ganancia: rawGan,
      );
      final existente = _repartos[t.moneda];
      if (existente != null) {
        existente.actualizarTotales(inversion: capped.$1, ganancia: capped.$2);
        continue;
      }
      // Default: todo a liquidación (comportamiento previo).
      _repartos[t.moneda] = _RepartoMoneda(
        moneda: t.moneda,
        inversionTotal: capped.$1,
        gananciaTotal: capped.$2,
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
      // de la cuenta de envío. Con capital, cada quien recibe su parte
      // vía destinos_capital (no va en monto_inversion del pago).
      final depositar = _capital.isEmpty ? r.inversionACuenta : 0.0;
      final depositos = _repartirEntreMedios(depositar, medios);
      for (var i = 0; i < medios.length; i++) {
        final m = medios[i];
        // La RPC exige inversión + ganancia ≤ vendido del medio/moneda.
        final ganancia = double.parse(
          ganancias[i].clamp(0.0, m.montoVendido).toStringAsFixed(2),
        );
        final topeInv = double.parse(
          (m.montoVendido - ganancia)
              .clamp(0.0, m.montoVendido)
              .toStringAsFixed(2),
        );
        m.montoGananciaRetirada = ganancia;
        m.montoInversionDepositar = double.parse(
          depositos[i].clamp(0.0, topeInv).toStringAsFixed(2),
        );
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
        _asegurarTotalesPorMoneda(),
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
      // Capital, aportes (para el desglose del paso 1) y lo ya liquidado.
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
      await _asegurarTotalesPorMoneda();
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
          _saldarPendiente.putIfAbsent(id, () => false);
          _cuentaCapital.putIfAbsent(id, () {
            final propias = _cuentas.where(
              (c) => c.idInversor == id && c.activo,
            );
            return propias.isEmpty ? null : propias.first.id;
          });
          _destinoGanancia.putIfAbsent(id, () => 'efectivo');
        }
        _prefijarCuentas();
        _inicializarRepartos();
        // Los repartos se aplicaron antes de conocer el capital: sin esto
        // monto_inversion sigue lleno y choca con la ganancia en el servidor.
        _aplicarRepartosAMedios();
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
      // Sin aportes, el paso 1 sigue con el monto por moneda.
    }
  }

  Future<void> _cargarLiquidadas(int idTienda) async {
    try {
      final todas = await _service.listLiquidaciones(idTienda);
      if (!mounted) return;
      final desde = DateTime(_desde.year, _desde.month, _desde.day);
      final hasta = DateTime(_hasta.year, _hasta.month, _hasta.day);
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
    final fin = DateTime(
      l.fechaHasta.year,
      l.fechaHasta.month,
      l.fechaHasta.day,
    );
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
      final partes = _repartirProporcional(cabe, [
        for (final t in tramos) t.monto,
      ]);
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
              (tramos[i].monto - enOriginal)
                  .clamp(0, tramos[i].monto)
                  .toStringAsFixed(2),
            ),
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

  /// Pesos de participación para el % del paso 1 (igual en CUP y USD).
  /// Prioriza aportes en equivalente; si no hay, el capital de la moneda con
  /// más volumen. El combustible fino sigue liquidándose por isotanque.
  Map<int, double> _pesosParticipacionPaso1() {
    final desdeAportes = <int, double>{};
    for (final aporte in _aportes) {
      final id = (aporte['id_inversor'] as num?)?.toInt();
      if (id == null) continue;
      final peso =
          (aporte['monto_eq_total'] as num?)?.toDouble() ??
          (aporte['monto'] as num?)?.toDouble() ??
          0;
      if (peso <= 0) continue;
      desdeAportes[id] = (desdeAportes[id] ?? 0) + peso;
    }
    if (desdeAportes.isNotEmpty) return desdeAportes;

    final porMoneda = <String, Map<int, double>>{};
    for (final fila in _capital) {
      final id = (fila['id_inversor'] as num?)?.toInt();
      if (id == null) continue;
      final moneda = (fila['moneda'] ?? 'CUP').toString();
      final monto = (fila['monto'] as num?)?.toDouble() ?? 0;
      if (monto <= 0) continue;
      final grupo = porMoneda.putIfAbsent(moneda, () => <int, double>{});
      grupo[id] = (grupo[id] ?? 0) + monto;
    }
    if (porMoneda.isEmpty) return const {};
    String? mejor;
    var mejorTot = -1.0;
    for (final entry in porMoneda.entries) {
      final tot = entry.value.values.fold<double>(0, (s, v) => s + v);
      if (tot > mejorTot) {
        mejorTot = tot;
        mejor = entry.key;
      }
    }
    return Map<int, double>.from(porMoneda[mejor]!);
  }

  String _pctParticipacion(int idInversor) {
    final pesos = _pesosParticipacionPaso1();
    final total = pesos.values.fold<double>(0, (s, v) => s + v);
    if (total > 0) return _pct(pesos[idInversor] ?? 0, total);
    return '0%';
  }

  /// Parte del tramo dentro de la inversión de su moneda. No coincide con el %
  /// de aporte cuando un inversor financió solo él un costo (p. ej. recepción).
  String _pctTramo(_TramoInversion tramo) {
    final total = _tramosInversion()
        .where((t) => t.moneda == tramo.moneda)
        .fold<double>(0, (s, t) => s + t.monto);
    return total > 0
        ? _pct(tramo.monto, total)
        : _pctParticipacion(tramo.idInversor);
  }

  /// Si el período no trae capital FIFO, el monto de inversión de cada moneda
  /// se reparte en el paso 1 según lo que cada inversor aportó (misma base
  /// de % en CUP y USD).
  List<_TramoInversion> _tramosAporte() {
    if (_capital.isNotEmpty || _aportes.isEmpty) return const [];
    final pesos = _pesosParticipacionPaso1();
    final ids = pesos.keys.toList()..sort();
    final totalPeso = pesos.values.fold<double>(0, (s, v) => s + v);
    if (ids.isEmpty || totalPeso <= 0) return const [];
    final out = <_TramoInversion>[];
    for (final total in _totalesUi) {
      if (!total.utilidadCompleta || total.inversion <= 0) continue;
      final partes = _repartirProporcional(total.inversion, [
        for (final id in ids) pesos[id]!,
      ]);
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
      final tasa = conv == null
          ? null
          : _RepartoMoneda.parse(conv.tasaCtrl.text);
      if (origen == null || tasa == null || tasa <= 0) {
        return 'Faltan ${_fmtEspacio(falta)} $moneda. '
            'Conviértelos desde otra moneda recaudada.';
      }
      final equivalente = double.parse((falta * tasa).toStringAsFixed(2));
      pedido[origen] = (pedido[origen] ?? 0) + equivalente;
    }
    for (final entry in pedido.entries) {
      if (entry.value - _sobrante(entry.key) > 0.02) {
        return 'En ${entry.key} no alcanza para la conversión: '
            'hacen falta ${_fmtEspacio(entry.value)} y sobran ${_fmtEspacio(_sobrante(entry.key))}.';
      }
    }
    return null;
  }

  List<Map<String, dynamic>> _coberturasDe(int id) {
    final out = <Map<String, dynamic>>[];
    for (final tramo in _tramosInversion()) {
      if (tramo.idInversor != id) continue;
      final conv = tramo.faltante > 0.009 ? _conversiones[tramo.moneda] : null;
      final tasa = conv == null
          ? null
          : _RepartoMoneda.parse(conv.tasaCtrl.text);
      final convierte =
          conv?.monedaOrigen != null &&
          tasa != null &&
          tasa > 0 &&
          tramo.faltante > 0.009;
      out.add({
        'moneda': tramo.moneda,
        'en_original': tramo.enOriginal,
        'monto_extraer': _montoExtraer(tramo),
        'id_medio_pago': _medioDe(tramo.moneda),
        if (convierte) 'moneda_entrega': conv!.monedaOrigen,
        if (convierte) 'tasa': tasa,
        if (convierte)
          'monto_entrega': double.parse(
            (tramo.faltante * tasa!).toStringAsFixed(2),
          ),
        if (convierte) 'id_medio_entrega': _medioDe(conv!.monedaOrigen!),
      });
    }
    return out;
  }

  void _prefijarCuentas() {
    for (final inv in _inversores) {
      final id = (inv['id'] as num?)?.toInt();
      if (id == null) continue;
      final propias = _cuentas.where((c) => c.idInversor == id && c.activo);
      _cuentaCapital.putIfAbsent(
        id,
        () => propias.isEmpty ? null : propias.first.id,
      );
      // Inversión al fondo → cuenta del inversor. Ganancia → pendiente de pago
      // (se abona después en Inversores → Pagos), no al saldo del fondo.
      final tieneCuenta = (_cuentaCapital[id] != null) || propias.isNotEmpty;
      _destinoCapital.putIfAbsent(
        id,
        () => tieneCuenta ? 'cuenta' : 'efectivo',
      );
      _destinoGanancia.putIfAbsent(id, () => 'efectivo');
    }
  }

  /// La RPC sigue exigiendo una cuenta de cabecera; el dinero real va a la
  /// cuenta de cada inversor vía destinos_capital.depositos / destinos_ganancia.
  int? get _idCuentaEnvio {
    for (final id in _cuentaCapital.values) {
      if (id != null) return id;
    }
    return null;
  }

  List<FdiCuenta> _cuentasDe(int idInversor) =>
      _cuentas.where((c) => c.idInversor == idInversor && c.activo).toList();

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
    for (final inv in _inversores) {
      final id = (inv['id'] as num?)?.toInt();
      if (id != null && _destinoGananciaDeInversor(id) == 'cuenta') {
        return true;
      }
    }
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

  int? get _medioReferencia => _ventas == null || _ventas!.medios.isEmpty
      ? null
      : _ventas!.medios.first.idMedioPago;

  bool get _hayGananciaAlFondo =>
      _repartos.values.any((r) => r.gananciaAFondo > 0.009);

  bool get _hayGananciaALiquidacion =>
      _repartos.values.any((r) => r.gananciaALiquidacion > 0.009);

  bool get _hayInversionACuenta =>
      _capital.isEmpty &&
      _repartos.values.any((r) => r.inversionACuenta > 0.009);

  /// Sin capital FIFO ni aportes: reparte inversionACuenta por % de inversores.
  List<_TramoInversion> _tramosDepositosSinCapital() {
    final visibles = _tramosVisibles();
    if (visibles.isNotEmpty) return visibles;
    final ids = [for (final inv in _inversores) (inv['id'] as num).toInt()];
    if (ids.isEmpty) return const [];
    final out = <_TramoInversion>[];
    for (final entry in _repartos.entries) {
      final total = double.parse(
        entry.value.inversionACuenta.toStringAsFixed(2),
      );
      if (total <= 0.009) continue;
      final montos = _montosFondoIniciales(ids, total);
      for (var i = 0; i < ids.length; i++) {
        if (montos[i] <= 0.009) continue;
        out.add(
          _TramoInversion(
            idInversor: ids[i],
            nombre: _nombreInversor(ids[i]),
            moneda: entry.key,
            monto: montos[i],
            enOriginal: montos[i],
            faltante: 0,
          ),
        );
      }
    }
    return out;
  }

  /// Depósitos de inversión por inversor cuando no hay capital FIFO.
  /// El servidor los acredita en cada cuenta (no en p_id_cuenta_destino).
  List<Map<String, dynamic>> _depositosInversionDe(int id) {
    if (_capital.isNotEmpty) return const [];
    final out = <Map<String, dynamic>>[];
    for (final entry in _repartos.entries) {
      final total = double.parse(
        entry.value.inversionACuenta.toStringAsFixed(2),
      );
      if (total <= 0.009) continue;
      final tramos = _tramosDepositosSinCapital()
          .where((t) => t.moneda == entry.key)
          .toList();
      if (tramos.isEmpty) continue;
      final pesos = [
        for (final t in tramos)
          _tramosVisibles().isEmpty ? t.monto : _alFondo(t),
      ];
      if (pesos.every((p) => p <= 0.009)) continue;
      final partes = _repartirProporcional(total, pesos);
      final idx = tramos.indexWhere((t) => t.idInversor == id);
      if (idx < 0 || partes[idx] <= 0.009) continue;
      out.add({
        'moneda': entry.key,
        'monto': partes[idx],
        'id_medio_pago': _medioDe(entry.key),
        'id_cuenta': _cuentaCapital[id],
      });
    }
    return out;
  }

  Object _detalleEnvio(List<Map<String, dynamic>> pagos) {
    // Sin destinos el servidor vuelca toda la inversión a una sola cuenta.
    // Con inversores mandamos el objeto: inversión por cuenta; ganancia
    // pendiente de pago (efectivo) salvo que elijan dejarla en el fondo.
    if (_capital.isEmpty &&
        _pendiente.isEmpty &&
        !_hayGananciaAlFondo &&
        !_hayGananciaALiquidacion &&
        !_hayInversionACuenta) {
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
      if (_capital.isEmpty)
        for (final inv in _inversores) (inv['id'] as num).toInt(),
    };
    final deGanancia = <int>{
      ...inversores,
      if (_hayGananciaAlFondo || _hayGananciaALiquidacion)
        for (final inv in _inversores) (inv['id'] as num).toInt(),
    };
    return {
      'pagos': pagos,
      'destinos_capital': [
        for (final id in inversores)
          {
            ...destino(
              id,
              _capital.isEmpty
                  ? (_depositosInversionDe(id).isEmpty ? 'efectivo' : 'cuenta')
                  : (_destinoCapital[id] ?? 'efectivo'),
            ),
            if (_coberturasDe(id).isNotEmpty) 'coberturas': _coberturasDe(id),
            if (_depositosInversionDe(id).isNotEmpty)
              'depositos': _depositosInversionDe(id),
          },
      ],
      'destinos_ganancia': [
        for (final id in deGanancia) _destinoGananciaDe(id, destino),
      ],
    };
  }

  /// La ganancia liquidada queda pendiente de pago salvo que elijan dejarla
  /// en su cuenta del fondo.
  String _destinoGananciaDeInversor(int id) =>
      _destinoGanancia[id] ?? 'efectivo';

  Map<String, dynamic> _destinoGananciaDe(
    int id,
    Map<String, dynamic> Function(int, String) destino,
  ) {
    final base = destino(id, _destinoGananciaDeInversor(id));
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
      final pcts = _porcentajesFondoIniciales(ids);
      for (var i = 0; i < ids.length; i++) {
        final parte = _fondoPartes.putIfAbsent(
          '${ids[i]}|$moneda',
          _ParteFondo.new,
        );
        parte.montoCtrl.text = montos[i].toStringAsFixed(2);
        parte.pctCtrl.text = pcts[i].toStringAsFixed(2);
      }
      _fondoTotal[moneda] = total;
    }
  }

  List<double> _porcentajesFondoIniciales(List<int> ids) {
    final pesos = <double>[
      for (final id in ids)
        (_inversores.firstWhere(
                  (i) => (i['id'] as num).toInt() == id,
                )['porcentaje']
                as num)
            .toDouble(),
    ];
    final sumaPct = pesos.fold<double>(0, (s, p) => s + p);
    final usarConfig =
        !_repartirIgual && (sumaPct - 100).abs() < 0.05 && sumaPct > 0;
    if (usarConfig) return pesos;
    final igual = 100.0 / ids.length;
    return [
      for (var i = 0; i < ids.length; i++)
        i == ids.length - 1
            ? double.parse(
                (100.0 - igual * (ids.length - 1)).toStringAsFixed(2),
              )
            : double.parse(igual.toStringAsFixed(2)),
    ];
  }

  List<double> _montosFondoIniciales(List<int> ids, double total) {
    final pesos = <double>[
      for (final id in ids)
        (_inversores.firstWhere(
                  (i) => (i['id'] as num).toInt() == id,
                )['porcentaje']
                as num)
            .toDouble(),
    ];
    final sumaPct = pesos.fold<double>(0, (s, p) => s + p);
    final usarConfig =
        !_repartirIgual && (sumaPct - 100).abs() < 0.05 && sumaPct > 0;
    return repartirGanancia(
      total,
      usarConfig ? pesos : List<double>.filled(ids.length, 100 / ids.length),
      repartirIgual: !usarConfig,
    );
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
      if (sumMonto > total + 0.02) {
        return 'Los montos de ${entry.key} no pueden superar ${_fmtEspacio(total)} ${entry.key}.';
      }
      if (total - sumMonto > (_inversores.length * 0.01) + 0.02) {
        return 'Los montos de ${entry.key} deben sumar ${_fmtEspacio(total)} ${entry.key}.';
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
    _prefijarCuentas();
    final hayLiquidacion = ventas.medios.any(
      (m) => m.montoGananciaRetirada > 0,
    );
    if (hayLiquidacion && !_participacionValida) return;
    final fondoError = _errorFondo();
    if (fondoError != null) {
      setState(() => _error = fondoError);
      return;
    }
    final detalle = _detalleEnvio(_seleccion.detalleDe(ventas.medios));
    if (detalle is Map) {
      final idsGanancia = <int>{
        for (final inv in _inversores) (inv['id'] as num).toInt(),
      };
      final pideCuenta = <int>{
        for (final e in _destinoCapital.entries)
          if (e.value == 'cuenta') e.key,
        for (final id in idsGanancia)
          if (_destinoGananciaDeInversor(id) == 'cuenta') id,
      };
      if (pideCuenta.any((id) => _cuentaCapital[id] == null) ||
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
          'La ganancia retirada equivalente (${_fmtEspacio(e)} CUP) no coincide '
          'con la ganancia del reporte (${_fmtEspacio(g)} CUP).\n\n'
          'Diferencia: ${_fmtEspacio(d)} CUP. ¿Continuar de todas formas?',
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

  /// Mismo techo que el resumen del Fondo / dashboards del admin.
  static const double _maxContenido = 1800;

  Widget _barraFechas(String periodo) {
    return Material(
      color: AppColors.surface,
      child: InkWell(
        onTap: _confirming || _loading ? null : _cambiarRango,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: AppColors.border)),
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: _maxContenido),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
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

    return Form(
      key: _formKey,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 620;
          final pad = compact ? 12.0 : 24.0;
          return SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(pad, compact ? 12 : 16, pad, 24),
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: _maxContenido),
                child: _buildContent(periodo),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _barraAcciones() {
    return SafeArea(
      child: Material(
        elevation: 8,
        color: AppColors.surface,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final pad = constraints.maxWidth < 620 ? 12.0 : 24.0;
            return Padding(
              padding: EdgeInsets.fromLTRB(pad, 10, pad, 10),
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
                      onPressed: _confirming
                          ? null
                          : () => setState(() => _paso -= 1),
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
            );
          },
        ),
      ),
    );
  }

  Widget _cardInversorGanancia(Map<String, dynamic> inv, int index) {
    final id = (inv['id'] as num).toInt();
    final nombre = inv['nombre']?.toString() ?? 'Inversor';
    final destino = _destinoGananciaDeInversor(id);
    final partes = _porMoneda((m) => _montoInversor(m, index));
    final theme = Theme.of(context);
    final pct = _repartirIgual ? null : (inv['porcentaje'] as num?)?.toDouble();
    return _marco(
      acento: AppColors.success,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _cabeceraInversor(nombre, pct == null ? null : '${_fmtPct(pct)}%'),
          const SizedBox(height: 12),
          if (partes.entries.every((e) => e.value <= 0.009))
            Text(
              'Sin ganancia en esta liquidación',
              style: theme.textTheme.bodySmall?.copyWith(
                color: AppColors.textSecondary,
              ),
            )
          else
            for (final e in partes.entries)
              if (e.value > 0.009)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _cifra(
                    etiqueta: 'Ganancia ${e.key}',
                    valor: e.value,
                    moneda: e.key,
                    tamano: 26,
                    color: AppColors.success,
                  ),
                ),
          const SizedBox(height: 8),
          Text('PAGO DE LA GANANCIA', style: _etiqueta(theme)),
          const SizedBox(height: 6),
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: 'efectivo',
                label: Text('Pendiente de pago'),
              ),
              ButtonSegment(value: 'cuenta', label: Text('Dejar en el fondo')),
            ],
            selected: {destino},
            onSelectionChanged: _confirming
                ? null
                : (next) => setState(() {
                    _destinoGanancia[id] = next.first;
                    if (next.first == 'cuenta' && _cuentaCapital[id] == null) {
                      final propias = _cuentasDe(id);
                      if (propias.isNotEmpty) {
                        _cuentaCapital[id] = propias.first.id;
                      }
                    }
                  }),
          ),
          const SizedBox(height: 6),
          Text(
            destino == 'efectivo'
                ? 'Se controla y abona después en Inversores → Pagos.'
                : 'Se acredita ya en su cuenta del fondo (no sale como pago).',
            style: theme.textTheme.bodySmall?.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
          if (destino == 'cuenta') ...[
            const SizedBox(height: 8),
            _selectorCuentaFondo(id, nombre),
          ],
        ],
      ),
    );
  }

  String _fmtPct(double p) => (p - p.roundToDouble()).abs() < 0.001
      ? p.toStringAsFixed(0)
      : p.toStringAsFixed(2);

  /// En pantallas anchas reparte hijos en columnas; en angostas apila.
  Widget _rejillaResponsive(
    List<Widget> hijos, {
    double minAncho = 360,
    double gap = 12,
  }) {
    if (hijos.isEmpty) return const SizedBox.shrink();
    if (hijos.length == 1) return hijos.first;
    return LayoutBuilder(
      builder: (context, cc) {
        final cols = math.max(
          1,
          math.min(hijos.length, (cc.maxWidth / minAncho).floor()),
        );
        if (cols <= 1) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < hijos.length; i++) ...[
                if (i > 0) SizedBox(height: gap),
                hijos[i],
              ],
            ],
          );
        }
        final ancho = (cc.maxWidth - gap * (cols - 1)) / cols;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final hijo in hijos) SizedBox(width: ancho, child: hijo),
          ],
        );
      },
    );
  }

  Widget _bloquesMoneda() {
    final bloques = [for (final t in _totalesUi) _bloqueMoneda(t)];
    return _rejillaResponsive(bloques, minAncho: 420);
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
  }) => Padding(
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
        children: [
          SizedBox(
            width: 104,
            child: Text(label.toUpperCase(), style: _etiqueta(theme)),
          ),
          Expanded(
            child: disponible
                ? Wrap(
                    crossAxisAlignment: WrapCrossAlignment.end,
                    children: [
                      Text(
                        _fmtEspacio(value ?? 0),
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: color,
                          height: 1.1,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(width: 4),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 2),
                        child: Text(
                          moneda,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: color.withValues(alpha: 0.7),
                          ),
                        ),
                      ),
                    ],
                  )
                : Text(
                    '—',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: color,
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
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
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
            '${_fmtEspacio(tramo.monto)} ${tramo.moneda}.';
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
    final totalTramos = tramos.fold<double>(0, (s, t) => s + t.monto);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final tramo in tramos) ...[
          const SizedBox(height: 10),
          _subMarco(
            key: ValueKey('extraer-${tramo.idInversor}-${tramo.moneda}'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _cabeceraInversor(
                  tramo.nombre,
                  totalTramos > 0
                      ? _pct(tramo.monto, totalTramos)
                      : _pctParticipacion(tramo.idInversor),
                ),
                const SizedBox(height: 10),
                  _cifra(
                    etiqueta: 'Inversión ${tramo.moneda}',
                    valor: tramo.monto,
                    moneda: tramo.moneda,
                    tamano: 24,
                    color: AppColors.textPrimary,
                  ),
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.centerLeft,
                  child: _casillaFinal(
                    value: _extraerMarcados.contains(
                      '${tramo.idInversor}|${tramo.moneda}',
                    ),
                    label: 'Extraer inversión',
                    onChanged: _confirming
                        ? null
                        : (v) => setState(() => _marcarExtraer(tramo, v)),
                  ),
                ),
                if (_extraerMarcados.contains(
                  '${tramo.idInversor}|${tramo.moneda}',
                ))
                  Padding(
                    padding: const EdgeInsets.only(top: 10, bottom: 4),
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
                        const SizedBox(height: 6),
                        Text(
                          'Queda en el fondo: ${_fmtEspacio(_alFondo(tramo))} ${tramo.moneda}',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: AppColors.success,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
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
                'No puede pasar de ${_fmtEspacio(r.inversionTotal)} ${r.moneda}.',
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
              'No puede pasar de ${_fmtEspacio(r.gananciaTotal)} ${r.moneda}.',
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
        _titulo('Capital atribuido por inversor'),
        Text(
          'Solo lo financiado en las compras que cubrieron estas ventas '
          '(el primer capital que entra es el primero que sale). '
          'Marca Extraer inversión para indicar cuánto saca.',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 8),
        _filasInversion(tramos),
      ],
    );
  }

  /// Resumen del paso 1: cuánto sale para cada inversor en cada moneda.
  Widget _vaASalirParaCadaUno() {
    final tramos = _tramosVisibles();
    if (tramos.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final porInversor = <int, List<_TramoInversion>>{};
    for (final t in tramos) {
      porInversor.putIfAbsent(t.idInversor, () => []).add(t);
    }
    final ids = porInversor.keys.toList()..sort();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _titulo('Va a salir para cada uno'),
        Text(
          'Mismo % en CUP y USD (según aportes o capital del período).',
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: 8),
        for (final id in ids)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  porInversor[id]!.first.nombre,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                for (final t in porInversor[id]!)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      '${_pctTramo(t)} · '
                      '${_fmtEspacio(t.monto)} ${t.moneda}'
                      '${_extraerMarcados.contains('${t.idInversor}|${t.moneda}') ? ' · extrae ${_fmtEspacio(_montoExtraer(t))}' : ''}',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
            ),
          ),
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
    final bloques = [
      for (final moneda in vistas)
        _marco(
          acento: AppColors.primary,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('INVERSIÓN EN $moneda', style: _etiqueta(theme)),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _cifra(
                      etiqueta: 'Recaudado',
                      valor: _recaudado(moneda),
                      moneda: moneda,
                      tamano: 22,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _cifra(
                      etiqueta: 'A devolver',
                      valor: _debido(moneda),
                      moneda: moneda,
                      tamano: 22,
                      color: AppColors.primary,
                    ),
                  ),
                ],
              ),
              if (tramos
                      .where((t) => t.moneda == moneda)
                      .fold<double>(0, (s, t) => s + t.faltante) >
                  0.009) ...[
                const SizedBox(height: 4),
                const Divider(height: 24),
                _faltanteMoneda(moneda),
              ],
            ],
          ),
        ),
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: _rejillaResponsive(bloques, minAncho: 340),
    );
  }

  TextStyle? _etiqueta(ThemeData theme) => theme.textTheme.labelSmall?.copyWith(
    color: AppColors.textSecondary,
    fontWeight: FontWeight.w700,
    letterSpacing: 0.6,
  );

  Widget _marco({required Widget child, required Color acento}) {
    return Material(
      color: AppColors.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(height: 3, color: acento),
          Padding(padding: const EdgeInsets.all(16), child: child),
        ],
      ),
    );
  }

  /// Tarjeta interior (dentro de un [_marco]): un inversor dentro de una moneda.
  Widget _subMarco({required Widget child, Key? key}) {
    return Material(
      key: key,
      color: AppColors.background,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.border),
      ),
      child: Padding(padding: const EdgeInsets.all(14), child: child),
    );
  }

  Widget _cabeceraInversor(String nombre, String? pct) {
    final inicial = nombre.trim().isEmpty
        ? '?'
        : nombre.trim().characters.first.toUpperCase();
    return Row(
      children: [
        CircleAvatar(
          radius: 18,
          backgroundColor: AppColors.primary.withValues(alpha: 0.1),
          child: Text(
            inicial,
            style: const TextStyle(
              color: AppColors.primary,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            nombre,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
          ),
        ),
        if (pct != null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              pct,
              style: const TextStyle(
                color: AppColors.primary,
                fontWeight: FontWeight.w800,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
      ],
    );
  }

  Widget _cifra({
    required String etiqueta,
    required double valor,
    required String moneda,
    required double tamano,
    required Color color,
  }) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(etiqueta.toUpperCase(), style: _etiqueta(theme)),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                _fmtEspacio(valor),
                style: TextStyle(
                  fontSize: tamano,
                  fontWeight: FontWeight.w800,
                  color: color,
                  height: 1.1,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 4),
              Text(
                moneda,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: color.withValues(alpha: 0.7),
                ),
              ),
            ],
          ),
        ),
      ],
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
            'Faltan ${_fmtEspacio(falta)} $moneda.',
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
                      '$origen · sobran ${_fmtEspacio(_sobrante(origen))}',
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
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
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
                'Se convierten ${_fmtEspacio(falta)} $moneda '
                'desde ${_fmtEspacio(equivalente)} ${conv!.monedaOrigen}.',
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

    return _marco(
      acento: AppColors.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('LIQUIDACIÓN EN ${t.moneda}', style: _etiqueta(theme)),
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
            value: _capital.isNotEmpty ? r.inversionTotal : t.inversion,
            moneda: t.moneda,
            disponible: _capital.isNotEmpty || t.utilidadCompleta,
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
            value: _capital.isNotEmpty ? r.gananciaTotal : t.ganancia,
            moneda: t.moneda,
            disponible: _capital.isNotEmpty || t.utilidadCompleta,
            color: AppColors.success,
          ),
          if (t.utilidadCompleta) _gananciaAlFondoDeMoneda(r),
        ],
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
    final idsAlFondo = {for (final inv in alFondo) (inv['id'] as num).toInt()};
    final tramos = _tramosVisibles();
    final visibles = [
      for (final inv in _inversores)
        if (idsAlFondo.contains((inv['id'] as num).toInt()) ||
            tramos.any((t) => t.idInversor == (inv['id'] as num).toInt()))
          inv,
    ];
    if (visibles.isEmpty) {
      return const Text(
        'Ningún inversor manda su inversión al fondo. No hay cuenta que elegir.',
      );
    }
    final cards = [
      for (final inv in visibles)
        _filaCuentaInversor(
          inv,
          eligeCuenta: idsAlFondo.contains((inv['id'] as num).toInt()),
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _titulo('Cada inversor'),
        Text(
          'Lo que entra al fondo queda en la cuenta de quien lo puso. '
          'Si no tiene cuenta, créala aquí.',
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: AppColors.textSecondary),
        ),
        const SizedBox(height: 12),
        _rejillaResponsive(cards, minAncho: 340),
      ],
    );
  }

  Widget _filaCuentaInversor(
    Map<String, dynamic> inv, {
    bool eligeCuenta = true,
  }) {
    final id = (inv['id'] as num).toInt();
    final nombre = inv['nombre']?.toString() ?? 'Inversor';
    final propias = _cuentasDe(id);
    final elegida = _cuentaCapital[id];
    final valor = propias.any((c) => c.id == elegida) ? elegida : null;
    final tramos = [
      for (final t in _tramosVisibles())
        if (t.idInversor == id) t,
    ];
    final pct = tramos.isEmpty
        ? _pctParticipacion(id)
        : _pctTramo(tramos.first);
    return _marco(
      acento: AppColors.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _cabeceraInversor(nombre, pct),
          for (final tramo in tramos) ...[
            const SizedBox(height: 16),
            _tramoPaso2(tramo),
          ],
          if (eligeCuenta) ...[
            const SizedBox(height: 16),
            if (propias.isEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: _confirming
                      ? null
                      : () => _crearCuentaDe(id, nombre),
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
        ],
      ),
    );
  }

  Widget _tramoPaso2(_TramoInversion tramo) {
    final alFondo = _alFondo(tramo);
    final extrae = _montoExtraer(tramo);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _cifra(
          etiqueta: 'Inversión ${tramo.moneda}',
          valor: tramo.monto,
          moneda: tramo.moneda,
          tamano: 28,
          color: AppColors.textPrimary,
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _parte(
                etiqueta: 'Al fondo',
                valor: alFondo,
                moneda: tramo.moneda,
                color: AppColors.success,
              ),
            ),
            if (extrae > 0.009) ...[
              const SizedBox(width: 8),
              Expanded(
                child: _parte(
                  etiqueta: 'Se extrae',
                  valor: extrae,
                  moneda: tramo.moneda,
                  color: AppColors.warning,
                ),
              ),
            ],
          ],
        ),
        if (tramo.faltante > 0.009) ...[
          const SizedBox(height: 6),
          Text(
            'Falta ${_fmtEspacio(tramo.faltante)} ${tramo.moneda} por cubrir',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.error,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ],
    );
  }

  Widget _parte({
    required String etiqueta,
    required double valor,
    required String moneda,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
      ),
      child: _cifra(
        etiqueta: etiqueta,
        valor: valor,
        moneda: moneda,
        tamano: 18,
        color: color,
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
          _marco(
            acento: AppColors.success,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _cifra(
                  etiqueta: 'Al fondo en $moneda',
                  valor: _repartos[moneda]!.gananciaAFondo,
                  moneda: moneda,
                  tamano: 26,
                  color: AppColors.success,
                ),
                const SizedBox(height: 12),
                _rejillaResponsive([
                  for (final inv in _inversores) _filaFondo(inv, moneda),
                ], minAncho: 320),
                const SizedBox(height: 10),
                _sumaFondo(moneda),
              ],
            ),
          ),
          const SizedBox(height: 12),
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
    return _subMarco(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _cabeceraInversor(nombre, null),
          const SizedBox(height: 10),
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
                  onChanged: (_) =>
                      setState(() => _aplicarPctFondo(parte, moneda)),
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
            const SizedBox(height: 8),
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
      final pct = parte == null
          ? null
          : _RepartoMoneda.parse(parte.pctCtrl.text);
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
    final diff = double.parse((total - sumMonto).toStringAsFixed(2));
    final montoOk =
        completo &&
        sumMonto <= total + 0.02 &&
        diff <= (_inversores.length * 0.01) + 0.02 &&
        total > 0.009;
    final ok = pctOk && montoOk;
    final theme = Theme.of(context);
    return Text(
      'Porcentajes: ${sumPct.toStringAsFixed(2)}% · '
      'Montos: ${_fmtEspacio(sumMonto)} $moneda'
      '${ok ? ' ✓' : ''}',
      style: theme.textTheme.bodySmall?.copyWith(
        color: ok ? AppColors.success : theme.colorScheme.error,
        fontWeight: FontWeight.w600,
      ),
    );
  }

  Widget _checkboxRepartirIgual() {
    return CheckboxListTile(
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
          : (v) => setState(() {
              _repartirIgual = v == true;
              _fondoTotal.clear();
              _prepararFondo();
            }),
    );
  }

  Widget _repartoInversores() {
    final theme = Theme.of(context);
    final hayGananciaLiquidacion = (_ventas?.medios ?? const []).any(
      (m) => m.montoGananciaRetirada > 0,
    );
    if (!hayGananciaLiquidacion) {
      return Text(
        'No hay ganancia a liquidación: no se reparte a inversores.',
        style: theme.textTheme.bodyMedium,
      );
    }
    final cards = [
      for (var i = 0; i < _inversores.length; i++)
        _cardInversorGanancia(_inversores[i], i),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _titulo('Reparto entre inversores'),
        Text(
          'Cada tarjeta es lo que le toca de ganancia por moneda. '
          'Eso queda pendiente de pago; la inversión al fondo ya entró a su cuenta.',
          style: theme.textTheme.bodyMedium,
        ),
        if (!_participacionValida)
          Text(
            _inversores.isEmpty
                ? 'Agrega inversores activos en Fondo de Inversión → Config.'
                : 'Los porcentajes no suman 100%. Usa partes iguales o corrígelos en Config.',
            style: TextStyle(color: theme.colorScheme.error),
          )
        else ...[
          const SizedBox(height: 8),
          _rejillaResponsive(cards, minAncho: 300),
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

  /// Agrega el detalle de una liquidación por moneda (varios medios → una fila).
  Map<String, List<double>> _detallePorMoneda(FdiLiquidacion l) {
    final porMoneda = <String, List<double>>{};
    for (final d in l.detalle) {
      final moneda = (d['moneda']?.toString() ?? 'CUP').trim().toUpperCase();
      final clave = moneda.isEmpty ? 'CUP' : moneda;
      final v = porMoneda.putIfAbsent(clave, () => [0, 0, 0]);
      v[0] += (d['monto_vendido'] as num?)?.toDouble() ?? 0;
      v[1] += (d['monto_inversion'] as num?)?.toDouble() ?? 0;
      v[2] += (d['monto_ganancia_retirada'] as num?)?.toDouble() ?? 0;
    }
    return porMoneda;
  }

  Widget _yaLiquidado() {
    if (_liquidadas.isEmpty) return const SizedBox.shrink();
    final fechas = DateFormat('dd/MM/yyyy');
    final theme = Theme.of(context);
    final cards = [
      for (final l in _liquidadas)
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${fechas.format(l.fechaDesde)} – ${fechas.format(l.fechaHasta)}'
                  ' · ${l.cantidadOrdenes} '
                  '${l.cantidadOrdenes == 1 ? 'orden' : 'órdenes'}',
                  style: theme.textTheme.titleSmall,
                ),
                ..._bloquesLiquidacionPorMoneda(l),
              ],
            ),
          ),
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _titulo('Ya liquidado en este período'),
        _rejillaResponsive(cards, minAncho: 360),
      ],
    );
  }

  /// Una sección por moneda: vendido / inversión / ganancia. Sin totales CUP
  /// cruzados arriba.
  List<Widget> _bloquesLiquidacionPorMoneda(FdiLiquidacion l) {
    final porMoneda = _detallePorMoneda(l);
    if (porMoneda.isEmpty) {
      // Legado sin detalle: solo el encabezado CUP.
      return [
        const SizedBox(height: 8),
        Text('CUP', style: Theme.of(context).textTheme.titleSmall),
        _importe('Vendido', '${_fmtEspacio(l.ventaTotal)} CUP'),
        _importe('Inversión', '${_fmtEspacio(l.costoTotal)} CUP'),
        _importe(
          'Ganancia',
          '${_fmtEspacio(l.gananciaReporte)} CUP',
          destacado: true,
        ),
      ];
    }
    final monedas = porMoneda.keys.toList()..sort();
    return [
      for (final moneda in monedas) ...[
        const SizedBox(height: 10),
        Text(moneda, style: Theme.of(context).textTheme.titleSmall),
        _importe('Vendido', '${_fmtEspacio(porMoneda[moneda]![0])} $moneda'),
        _importe('Inversión', '${_fmtEspacio(porMoneda[moneda]![1])} $moneda'),
        _importe(
          'Ganancia',
          '${_fmtEspacio(porMoneda[moneda]![2])} $moneda',
          destacado: true,
        ),
      ],
    ];
  }

  Widget _buildContent(String periodo) {
    final v = _ventas!;
    final theme = Theme.of(context);
    return Column(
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
            _bloquesMoneda(),
            if (_tramosVisibles().isNotEmpty) ...[
              const SizedBox(height: 12),
              _decisionInversion(),
              const SizedBox(height: 12),
              // _vaASalirParaCadaUno(),
            ],
            const SizedBox(height: 8),
            Text(
              'En el paso 1 ves la parte de cada inversor (mismo % en CUP y '
              'USD). Se usa primero el capital de las compras más antiguas '
              'que aún no se han recuperado; si no hay, la inversión del '
              'período según aportes. El combustible se liquida por '
              'isotanque en Combustibles. '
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
            _checkboxRepartirIgual(),
            const SizedBox(height: 8),
            if (_hayGananciaAlFondo) ...[
              _gananciaAlFondo(),
              const SizedBox(height: 16),
            ],
            _repartoInversores(),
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
  void completarPar({required bool inversion, required bool desdeA}) {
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

  bool _parValido(
    double total,
    TextEditingController a,
    TextEditingController b,
  ) {
    final va = parse(a.text);
    final vb = parse(b.text);
    if (va == null || vb == null || va < 0 || vb < 0) return false;
    return (va + vb - total).abs() < 0.015;
  }

  bool get inversionValida =>
      _parValido(inversionTotal, inversionCuentaCtrl, inversionLiquidacionCtrl);

  bool get gananciaValida =>
      _parValido(gananciaTotal, gananciaLiquidacionCtrl, gananciaFondoCtrl);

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
