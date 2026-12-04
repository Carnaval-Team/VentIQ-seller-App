import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../models/fondo_inversion.dart';
import '../services/fondo_inversion_service.dart';
import '../services/sales_service.dart';
import '../services/user_preferences_service.dart';

/// Diálogo "Crear liquidación" del Fondo de Inversión.
///
/// Paso 1: por moneda, cada monto y debajo cómo se reparte.
/// Paso 2: la cuenta de cada inversor. No hay una cuenta única del fondo.
class FdiLiquidacionDialog extends StatefulWidget {
  final DateTime desde;
  final DateTime hasta;
  final List<TotalesPorMonedaProducto> totalesPorMoneda;

  const FdiLiquidacionDialog({
    super.key,
    required this.desde,
    required this.hasta,
    this.totalesPorMoneda = const [],
  });

  @override
  State<FdiLiquidacionDialog> createState() => _FdiLiquidacionDialogState();
}

class _FdiLiquidacionDialogState extends State<FdiLiquidacionDialog> {
  final _service = FondoInversionService();
  final _fmt = NumberFormat('#,##0.00');
  final _formKey = GlobalKey<FormState>();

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
  List<Map<String, dynamic>> _pendiente = [];
  List<FdiLiquidacion> _liquidadas = [];
  final Map<int, String> _destinoCapital = {};
  final Map<int, int?> _cuentaCapital = {};
  final Map<int, String> _destinoGanancia = {};
  final Map<int, bool> _saldarPendiente = {};
  final Map<String, _ConversionFaltante> _conversiones = {};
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
    _idemKey = _service.newIdempotencyKey();
    _load();
  }

  @override
  void dispose() {
    for (final r in _repartos.values) {
      r.dispose();
    }
    for (final c in _conversiones.values) {
      c.tasaCtrl.dispose();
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
      // Depósito FDI = inversión a cuenta + ganancia a fondo de inversión.
      final ganancias = _repartirEntreMedios(r.gananciaALiquidacion, medios);
      // Con capital por inversor, la inversión no entra en la cuenta única:
      // cada quien recibe su parte en la moneda del aporte.
      final depositar = _capital.isEmpty ? r.montoADepositar : r.gananciaAFondo;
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
          desde: widget.desde,
          hasta: widget.hasta,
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
        _loading = false;
      });
      await _cargarCapital(idTienda);
      await _cargarLiquidadas(idTienda);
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
        desde: widget.desde,
        hasta: widget.hasta,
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
        desde: widget.desde,
        hasta: widget.hasta,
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

  Future<void> _cargarLiquidadas(int idTienda) async {
    try {
      final todas = await _service.listLiquidaciones(idTienda);
      if (!mounted) return;
      final desde = DateTime(
        widget.desde.year,
        widget.desde.month,
        widget.desde.day,
      );
      final hasta = DateTime(
        widget.hasta.year,
        widget.hasta.month,
        widget.hasta.day,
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

  VoidCallback? get _accionPrincipal {
    final sinVentas =
        _confirming ||
        _loading ||
        !_repartosValidos ||
        _ventas == null ||
        _ventas!.ordenesElegibles == 0;
    if (_paso == 0) {
      if (sinVentas) return null;
      return () => setState(() => _paso = 1);
    }
    if (sinVentas || !_participacionValida || _idCuentaEnvio == null) {
      return null;
    }
    return _confirmar;
  }

  int? get _medioReferencia =>
      _ventas == null || _ventas!.medios.isEmpty
      ? null
      : _ventas!.medios.first.idMedioPago;

  Object _detalleEnvio(List<Map<String, dynamic>> pagos) {
    if (_capital.isEmpty && _pendiente.isEmpty) return pagos;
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
        for (final id in inversores)
          destino(id, _destinoGanancia[id] ?? 'efectivo'),
      ],
    };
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
    if (ventas == null ||
        idTienda == null ||
        _confirming ||
        _loading ||
        !_participacionValida) {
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
        desde: widget.desde,
        hasta: widget.hasta,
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
          desde: widget.desde,
          hasta: widget.hasta,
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
    final periodo =
        '${DateFormat('dd/MM/yyyy').format(widget.desde)} - '
        '${DateFormat('dd/MM/yyyy').format(widget.hasta)}';

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: const Text('Crear liquidación'),
      content: SizedBox(
        width: 640,
        child: _loading
            ? const Padding(
                padding: EdgeInsets.all(40),
                child: Center(child: CircularProgressIndicator()),
              )
            : _error != null && _ventas == null
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'No se pudieron cargar los datos de la liquidación.',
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
              )
            : Form(key: _formKey, child: _buildContent(periodo)),
      ),
      actions: [
        TextButton(
          onPressed: _confirming
              ? null
              : () => Navigator.of(context).pop(false),
          child: const Text('Cancelar'),
        ),
        if (_paso == 1)
          TextButton(
            onPressed: _confirming ? null : () => setState(() => _paso = 0),
            child: const Text('Atrás'),
          ),
        FilledButton(
          onPressed: _accionPrincipal,
          child: _confirming
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(_paso == 0 ? 'Siguiente' : 'Confirmar'),
        ),
      ],
    );
  }

  Widget _capitalYPendiente() {
    if (_capital.isEmpty && _pendiente.isEmpty) {
      return const SizedBox.shrink();
    }
    final inversores = <int, String>{};
    for (final fila in _capital) {
      inversores[(fila['id_inversor'] as num).toInt()] =
          (fila['nombre'] ?? 'Inversor').toString();
    }
    for (final fila in _pendiente) {
      inversores.putIfAbsent(
        (fila['id_inversor'] as num).toInt(),
        () => (fila['inversor'] ?? 'Inversor').toString(),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _titulo('Capital y pendiente'),
        if (_capital.isEmpty)
          const Text('Estas ventas no devuelven capital de inversores.')
        else
          for (final fila in _capital)
            _importe(
              '${fila['nombre']} · ${fila['cantidad']} uds',
              '${fila['monto']} ${fila['moneda']}',
            ),
        for (final fila in _pendiente)
          _importe(
            'Pendiente de ${fila['inversor'] ?? 'inversor'}',
            '${fila['pendiente']} ${fila['moneda']}',
            destacado: true,
          ),
        for (final entry in inversores.entries) ...[
          const SizedBox(height: 8),
          Text(entry.value, style: Theme.of(context).textTheme.titleSmall),
          DropdownButtonFormField<String>(
            initialValue: _destinoCapital[entry.key] ?? 'efectivo',
            decoration: const InputDecoration(
              labelText: 'Capital',
              isDense: true,
            ),
            items: const [
              DropdownMenuItem(value: 'efectivo', child: Text('Efectivo')),
              DropdownMenuItem(value: 'cuenta', child: Text('Abonar a su cuenta')),
            ],
            onChanged: (v) => setState(
              () => _destinoCapital[entry.key] = v ?? 'efectivo',
            ),
          ),
          DropdownButtonFormField<String>(
            initialValue: _destinoGanancia[entry.key] ?? 'efectivo',
            decoration: const InputDecoration(
              labelText: 'Ganancia y pendiente',
              isDense: true,
            ),
            items: const [
              DropdownMenuItem(value: 'efectivo', child: Text('Efectivo')),
              DropdownMenuItem(value: 'cuenta', child: Text('Abonar a su cuenta')),
            ],
            onChanged: (v) => setState(() {
              _destinoGanancia[entry.key] = v ?? 'efectivo';
              if (v == 'cuenta') _saldarPendiente[entry.key] = true;
            }),
          ),
          if ((_destinoCapital[entry.key] ?? 'efectivo') == 'cuenta' ||
              (_destinoGanancia[entry.key] ?? 'efectivo') == 'cuenta')
            DropdownButtonFormField<int>(
              initialValue: _cuentaCapital[entry.key],
              decoration: const InputDecoration(
                labelText: 'Cuenta',
                isDense: true,
              ),
              items: [
                for (final c in _cuentas.where((c) => c.idInversor == entry.key))
                  DropdownMenuItem(value: c.id, child: Text(c.nombre)),
              ],
              onChanged: (v) => setState(() => _cuentaCapital[entry.key] = v),
            ),
        ],
        const Divider(height: 32),
      ],
    );
  }

  Widget _titulo(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium),
  );

  Widget _importe(String label, String value, {bool destacado = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: Text(label)),
            const SizedBox(width: 16),
            Flexible(
              child: Text(
                value,
                textAlign: TextAlign.end,
                style: TextStyle(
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
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Text(
              disponible ? '${_fmt.format(value ?? 0)} $moneda' : '—',
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
                fontSize: 20,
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

  Widget _desgloseBajoMonto({
    required String labelA,
    required String labelB,
    required double total,
    required String moneda,
    required TextEditingController ctrlA,
    required TextEditingController ctrlB,
    required void Function({required bool desdeA}) onEdit,
    required bool valido,
  }) {
    final theme = Theme.of(context);
    final suma =
        (_RepartoMoneda.parse(ctrlA.text) ?? 0) +
        (_RepartoMoneda.parse(ctrlB.text) ?? 0);
    return Padding(
      padding: const EdgeInsets.only(left: 12, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _campoReparto(
            label: labelA,
            controller: ctrlA,
            moneda: moneda,
            onEdited: () => onEdit(desdeA: true),
          ),
          const SizedBox(height: 8),
          _campoReparto(
            label: labelB,
            controller: ctrlB,
            moneda: moneda,
            onEdited: () => onEdit(desdeA: false),
          ),
          const SizedBox(height: 6),
          Text(
            valido
                ? 'Suma: ${_fmt.format(suma)} $moneda ✓'
                : 'Suma: ${_fmt.format(suma)} $moneda — debe ser ${_fmt.format(total)}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: valido
                  ? theme.colorScheme.primary
                  : theme.colorScheme.error,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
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
            ),
            if (_capital.isEmpty) ...[
              _lineaMonto(
                label: 'Inversión',
                value: t.inversion,
                moneda: t.moneda,
                disponible: t.utilidadCompleta,
              ),
              _desgloseBajoMonto(
                labelA: 'A cuenta del fondo',
                labelB: 'A liquidación directa',
                total: r.inversionTotal,
                moneda: t.moneda,
                ctrlA: r.inversionCuentaCtrl,
                ctrlB: r.inversionLiquidacionCtrl,
                onEdit: ({required bool desdeA}) =>
                    r.completarPar(inversion: true, desdeA: desdeA),
                valido: r.inversionValida,
              ),
            ],
            _lineaMonto(
              label: 'Ganancia',
              value: t.ganancia,
              moneda: t.moneda,
              disponible: t.utilidadCompleta,
            ),
            _desgloseBajoMonto(
              labelA: 'A liquidación',
              labelB: 'A fondo de inversión',
              total: r.gananciaTotal,
              moneda: t.moneda,
              ctrlA: r.gananciaLiquidacionCtrl,
              ctrlB: r.gananciaFondoCtrl,
              onEdit: ({required bool desdeA}) =>
                  r.completarPar(inversion: false, desdeA: desdeA),
              valido: r.gananciaValida,
            ),
          ],
        ),
      ),
    );
  }

  Widget _cuentasDelPaso() {
    if (_inversores.isEmpty) {
      return const Text(
        'Agrega inversores activos en Fondo de Inversión para asignar las cuentas.',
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
        for (final inv in _inversores) _filaCuentaInversor(inv),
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
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(periodo, style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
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
            if (v.ordenesExcluidas > 0) ...[
              _yaLiquidado(),
              const SizedBox(height: 16),
            ],
            if (_paso == 0) ...[
              if (_capital.isNotEmpty) ...[
                _inversionPorInversor(),
                const SizedBox(height: 12),
              ],
              for (final t in _totalesUi) _bloqueMoneda(t),
              Text(
                _capital.isEmpty
                    ? 'Debajo de cada monto va su reparto. '
                          'En cada moneda, los dos importes deben sumar el total.'
                    : 'La inversión va a la cuenta de cada inversor, según su '
                          'participación y en la moneda del aporte. '
                          'La ganancia se reparte debajo de su monto.',
                style: theme.textTheme.bodySmall,
              ),
            ] else ...[
              _capitalYPendiente(),
              _cuentasDelPaso(),
              const Divider(height: 32),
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
