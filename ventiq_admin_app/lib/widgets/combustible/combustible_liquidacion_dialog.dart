/// Diálogo de liquidación de un isotanque (fase 7).
///
/// Reutiliza la fuente de cuentas del fondo y la estructura visual del wizard
/// global (`fdi_liquidacion_dialog.dart`) sin tocar su contrato: aquí el periodo
/// y el isotanque ya vienen fijados por la pestaña, y no se elige compra.
///
/// Honestidad de las cifras:
/// - Todo lo que se muestra (vendido, costo, ganancia, ventas asignadas) sale
///   del preview del servidor; no se calcula en el cliente.
/// - Si el preview dice que no se puede liquidar, se dice por qué y no se envía.
/// - Un replay idempotente se presenta como «ya se había registrado».
library;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../config/app_colors.dart';
import '../../models/combustible.dart';
import '../../models/combustible_liquidacion.dart';
import '../../models/fondo_inversion.dart';
import '../../screens/compras/compras_widgets.dart';
import '../../services/combustible_service.dart';
import '../../services/fondo_inversion_service.dart';
import '../../utils/combustible_liquidacion.dart';
import '../../utils/formato_combustible.dart';
import 'combustible_dialogos_comunes.dart';

/// Abre el diálogo. Devuelve el resultado del servidor, o `null` si se canceló.
Future<CombustibleLiquidacionResultado?> showCombustibleLiquidacionDialog({
  required BuildContext context,
  required int idTienda,
  required CombustibleProducto producto,
  required String isotanque,
  required DateTime desde,
  required DateTime hasta,
  bool esDueno = false,
}) {
  return showDialog<CombustibleLiquidacionResultado>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _CombustibleLiquidacionDialog(
      idTienda: idTienda,
      producto: producto,
      isotanque: isotanque,
      desde: desde,
      hasta: hasta,
      esDueno: esDueno,
    ),
  );
}

class _CombustibleLiquidacionDialog extends StatefulWidget {
  const _CombustibleLiquidacionDialog({
    required this.idTienda,
    required this.producto,
    required this.isotanque,
    required this.desde,
    required this.hasta,
    required this.esDueno,
  });

  final int idTienda;
  final CombustibleProducto producto;
  final String isotanque;
  final DateTime desde;
  final DateTime hasta;
  final bool esDueno;

  @override
  State<_CombustibleLiquidacionDialog> createState() =>
      _CombustibleLiquidacionDialogState();
}

class _CombustibleLiquidacionDialogState
    extends State<_CombustibleLiquidacionDialog> {
  final _fondo = FondoInversionService();
  final _fmtFecha = DateFormat('dd/MM/yyyy');

  late final String _idemKey;

  bool _cargando = true;
  bool _enviando = false;
  bool _pidiendoConfirmacion = false;
  String? _error;
  String? _errorEnvio;

  CombustibleLiquidacionPreview? _preview;
  List<CombustiblePagoMedio> _pagos = const [];
  List<FdiCuenta> _cuentas = const [];
  List<FdiConcepto> _conceptos = const [];
  List<Map<String, dynamic>> _inversores = const [];
  FdiCuenta? _cuenta;
  RepartoLiquidacionCombustible _reparto =
      RepartoLiquidacionCombustible.todoAlFondo;
  bool _repartirIgual = false;
  final Map<int, String> _destinoCapital = {};
  final Map<int, int?> _cuentaCapital = {};

  String get _unidad => unidadCombustibleDe(widget.producto.um);

  String get _producto {
    final delPreview = (_preview?.producto ?? '').trim();
    return delPreview.isEmpty ? widget.producto.producto : delPreview;
  }

  String get _periodo =>
      '${_fmtFecha.format(widget.desde)} - ${_fmtFecha.format(widget.hasta)}';

  bool get _puedeEnviar =>
      !_cargando &&
      !_enviando &&
      (_preview?.puedeLiquidar ?? false) &&
      _cuenta != null &&
      _pagos.isNotEmpty &&
      _destinosCapitalOk &&
      (!_retiraGanancia || _participacionValida);

  /// ¿El dueño eligió retirar la ganancia en vez de dejarla en el fondo?
  bool get _retiraGanancia =>
      widget.esDueno &&
      _reparto == RepartoLiquidacionCombustible.retirarGanancia;

  /// Misma regla que el wizard global: con reparto igual no hacen falta
  /// porcentajes; sin él, los inversores activos deben sumar 100 %.
  bool get _participacionValida {
    if (_inversores.isEmpty) return false;
    if (_repartirIgual) return true;
    final suma = _inversores.fold<double>(
      0,
      (total, inversor) =>
          total + (((inversor['porcentaje'] as num?) ?? 0).toDouble()),
    );
    return (suma - 100).abs() < 0.00001;
  }

  @override
  void initState() {
    super.initState();
    // Una sola clave por ventana: reintentar no duplica la liquidación.
    _idemKey = _fondo.newIdempotencyKey();
    _cargar();
  }

  Future<void> _cargar() async {
    setState(() {
      _cargando = true;
      _error = null;
      _errorEnvio = null;
    });
    try {
      final preview = await CombustibleService.liquidacionPreview(
        idTienda: widget.idTienda,
        idProducto: widget.producto.idProducto,
        isotanque: widget.isotanque,
        desde: widget.desde,
        hasta: widget.hasta,
      );
      if (!mounted) return;

      final respuestas = await Future.wait([
        CombustibleService.pagosLiquidacion(
          idsOperacion: preview.ordenes.map((o) => o.idOperacionVenta),
        ),
        _fondo.listCuentas(widget.idTienda, soloActivas: true),
        _fondo.listConceptos(widget.idTienda, soloActivos: true),
        _fondo.listInversores(widget.idTienda),
      ]);
      if (!mounted) return;

      final cuentas = respuestas[1] as List<FdiCuenta>;
      setState(() {
        _preview = preview;
        _pagos = respuestas[0] as List<CombustiblePagoMedio>;
        _cuentas = cuentas;
        _conceptos = respuestas[2] as List<FdiConcepto>;
        _inversores = (respuestas[3] as List<Map<String, dynamic>>)
            .where((inversor) => inversor['activo'] == true)
            .toList(growable: false);
        _cuenta = cuentas.isEmpty ? null : cuentas.first;
        _cargarDestinos(preview, cuentas);
        _cargando = false;
      });
    } on CombustibleException catch (e) {
      if (!mounted) return;
      setState(() {
        _cargando = false;
        _error = e.mensaje;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _cargando = false;
        _error = 'No se pudo comprobar la liquidación del isotanque. '
            'Reintenta en un momento.';
      });
    }
  }

  List<Map<String, dynamic>> _detalle() {
    final preview = _preview;
    if (preview == null) return const [];
    return construirDetalleLiquidacionCombustible(
      reparto: _reparto,
      pagos: _pagos,
      gananciaCup: preview.ganancia,
      ventaCup: preview.ventaTotal,
    );
  }

  void _cargarDestinos(
    CombustibleLiquidacionPreview preview,
    List<FdiCuenta> cuentas,
  ) {
    for (final fila in preview.capital) {
      _destinoCapital.putIfAbsent(fila.idInversor, () => 'efectivo');
      _cuentaCapital.putIfAbsent(fila.idInversor, () {
        for (final cuenta in cuentas) {
          if (cuenta.idInversor == fila.idInversor) return cuenta.id;
        }
        return null;
      });
    }
  }

  Set<int> get _inversoresConCapital => {
    for (final fila in _preview?.capital ?? const <CapitalADevolver>[])
      fila.idInversor,
  };

  int? get _medioDelCapital =>
      _pagos.isEmpty ? null : _pagos.first.idMedioPago;

  bool get _destinosCapitalOk {
    for (final id in _inversoresConCapital) {
      if ((_destinoCapital[id] ?? 'efectivo') != 'cuenta') continue;
      if (_cuentaCapital[id] == null || _medioDelCapital == null) return false;
    }
    return true;
  }

  Object _detalleEnvio() {
    final pagos = _detalle();
    final capital = [..._preview?.capital ?? const <CapitalADevolver>[]];
    if (capital.isEmpty) return pagos;
    final destinos = <Map<String, dynamic>>[];
    for (final id in _inversoresConCapital) {
      final destino = _destinoCapital[id] ?? 'efectivo';
      final mapa = <String, dynamic>{
        'id_inversor': id,
        'destino': destino,
      };
      if (destino == 'cuenta') {
        mapa['id_cuenta'] = _cuentaCapital[id];
        mapa['id_medio_pago'] = _medioDelCapital;
      }
      destinos.add(mapa);
    }
    return {'pagos': pagos, 'destinos_capital': destinos};
  }

  String _nombreInversor(int id, String desdeFila) {
    if (desdeFila.trim().isNotEmpty) return desdeFila.trim();
    for (final inversor in _inversores) {
      if (inversor['id'] == id) {
        return (inversor['nombre'] ?? '').toString();
      }
    }
    return 'Inversor $id';
  }

  String _nombreCuenta(FdiCuenta cuenta) {
    final inversor = _nombreInversor(cuenta.idInversor ?? 0, '');
    if (cuenta.idInversor != null &&
        inversor.isNotEmpty &&
        !inversor.startsWith('Inversor ')) {
      return '$inversor · ${cuenta.nombre}';
    }
    final concepto = _conceptos
        .where((c) => c.id == cuenta.idConcepto)
        .map((c) => c.denominacion)
        .firstOrNull;
    return (concepto == null || concepto.trim().isEmpty)
        ? cuenta.nombre
        : '$concepto · ${cuenta.nombre}';
  }

  Future<bool?> _pedirConfirmacion(
    CombustibleLiquidacionPreview preview,
    FdiCuenta cuenta,
  ) {
    final retirada = gananciaRetiradaLiquidacion(
      reparto: _reparto,
      pagos: _pagos,
      gananciaCup: preview.ganancia,
    );
    final ordenes = preview.cantidadOrdenes;
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('¿Liquidar ${widget.isotanque}?'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              textoMetaCompras(
                '$ordenes ${ordenes == 1 ? 'venta' : 'ventas'} de '
                '$_producto · $_periodo',
              ),
              const SizedBox(height: 10),
              _lineaImporte(
                'Vendido',
                formatearValorCombustible(
                  preview.ventaTotal,
                  monedaLiquidacionCombustible,
                ),
              ),
              _lineaImporte(
                'Ganancia',
                formatearValorCombustible(
                  preview.ganancia,
                  monedaLiquidacionCombustible,
                ),
              ),
              if (preview.tieneCapitalCompra)
                _lineaImporte(
                  'Capital compra',
                  formatearValorCombustible(
                    preview.capitalCompraTotal,
                    monedaLiquidacionCombustible,
                  ),
                ),
              if (preview.tieneCapitalRecepcion)
                _lineaImporte(
                  'Capital costos de recepción',
                  formatearValorCombustible(
                    preview.capitalRecepcionTotal,
                    monedaLiquidacionCombustible,
                  ),
                ),
              const SizedBox(height: 10),
              textoMetaCompras(
                retirada > 0
                    ? 'Se retira la ganancia de '
                          '${formatearValorCombustible(retirada, monedaLiquidacionCombustible)} '
                          'para los inversores'
                          '${_repartirIgual ? ' a partes iguales' : ' según sus porcentajes'} '
                          'y el resto se deposita en «${_nombreCuenta(cuenta)}».'
                    : 'Todo el importe se deposita en «${_nombreCuenta(cuenta)}».',
              ),
              if (_salidasConfirmacion(preview, retirada).isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  'Va a salir para cada uno',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 6),
                for (final linea in _salidasConfirmacion(preview, retirada))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: textoMetaCompras(linea),
                  ),
              ],
              const SizedBox(height: 6),
              textoMetaCompras(
                'Lo liquidado aquí no vuelve a contarse en la liquidación '
                'general.',
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Confirmar liquidación'),
          ),
        ],
      ),
    );
  }

  List<SalidaInversorCombustible> _salidas(
    CombustibleLiquidacionPreview preview, {
    required double retirada,
  }) {
    return resumenSalidaInversoresCombustible(
      capital: preview.capital,
      inversores: _inversores,
      gananciaRetiradaCup: retirada,
      repartirIgual: _repartirIgual,
    );
  }

  List<String> _salidasConfirmacion(
    CombustibleLiquidacionPreview preview,
    double retirada,
  ) {
    final lineas = <String>[];
    for (final s in _salidas(preview, retirada: retirada)) {
      final partes = <String>[];
      for (final c in s.capital) {
        partes.add(
          '${formatearPctSalidaCombustible(c.pct)} capital '
          '${formatearValorCombustible(c.monto, c.moneda)}',
        );
      }
      if (s.tieneGanancia) {
        partes.add(
          '${formatearPctSalidaCombustible(s.gananciaPct)} ganancia '
          '${formatearValorCombustible(s.gananciaCup, monedaLiquidacionCombustible)}',
        );
      }
      if (partes.isEmpty) continue;
      lineas.add('${s.nombre}: ${partes.join(' · ')}');
    }
    return lineas;
  }

  Widget _salidaParaCadaUno(
    CombustibleLiquidacionPreview preview, {
    required double retirada,
  }) {
    final theme = Theme.of(context);
    final salidas = _salidas(preview, retirada: retirada);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Va a salir para cada uno', style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
        textoMetaCompras(
          'Capital de este isotanque (quién lo financió) y, si retiras '
          'ganancia, la parte de utilidad de cada inversor.',
        ),
        const SizedBox(height: 8),
        for (final s in salidas)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.nombre,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                for (final c in s.capital)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      'Capital · ${formatearPctSalidaCombustible(c.pct)} · '
                      '${formatearValorCombustible(c.monto, c.moneda)}',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                if (s.tieneGanancia)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      'Ganancia · ${formatearPctSalidaCombustible(s.gananciaPct)} · '
                      '${formatearValorCombustible(s.gananciaCup, monedaLiquidacionCombustible)}',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: AppColors.success,
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Future<void> _confirmar() async {
    if (_enviando || _pidiendoConfirmacion) return;
    final preview = _preview;
    final cuenta = _cuenta;
    if (preview == null || !preview.puedeLiquidar) return;

    if (cuenta == null) {
      setState(
        () => _errorEnvio =
            'Elige la cuenta del fondo donde registrar la liquidación.',
      );
      return;
    }
    final detalle = _detalleEnvio();
    final pagosVacios = detalle is Map
        ? (detalle['pagos'] as List?)?.isEmpty ?? true
        : (detalle as List).isEmpty;
    if (_pagos.isEmpty || pagosVacios) {
      setState(
        () => _errorEnvio =
            'Las ventas de este isotanque no tienen pagos registrados: no hay '
            'importe que depositar. Revisa la venta en Órdenes.',
      );
      return;
    }
    if (preview.ventaTotal <= 0) {
      setState(
        () => _errorEnvio =
            'El importe vendido del isotanque es 0.00 CUP: no hay nada que '
            'liquidar.',
      );
      return;
    }
    if (_retiraGanancia && !_participacionValida) {
      setState(
        () => _errorEnvio = _inversores.isEmpty
            ? 'No hay inversores activos para repartir la ganancia. Agrégalos '
                  'en Fondo de Inversión → Config o deja todo el importe en el '
                  'fondo.'
            : 'Los porcentajes de los inversores no suman 100 %. Corrígelos en '
                  'Config o marca «Repartir a partes iguales».',
      );
      return;
    }

    _pidiendoConfirmacion = true;
    final confirmado = await _pedirConfirmacion(preview, cuenta);
    _pidiendoConfirmacion = false;
    if (!mounted || confirmado != true) return;

    setState(() {
      _enviando = true;
      _errorEnvio = null;
    });
    try {
      final resultado = await CombustibleService.liquidarIsotanque(
        idTienda: widget.idTienda,
        idProducto: widget.producto.idProducto,
        isotanque: widget.isotanque,
        desde: widget.desde,
        hasta: widget.hasta,
        idCuentaDestino: cuenta.id,
        detalle: detalle,
        idempotencyKey: _idemKey,
        // Solo afecta al reparto de la ganancia retirada; con todo al fondo no
        // hay inversores a los que repartir.
        repartirIgual: _retiraGanancia && _repartirIgual,
      );
      if (!mounted) return;
      if (resultado.ok) {
        Navigator.of(context).pop(resultado);
        return;
      }
      setState(() {
        _enviando = false;
        _errorEnvio = resultado.requiereConfirmacion
            ? (resultado.mensaje.isEmpty
                  ? 'El servidor pide una confirmación adicional que esta '
                        'liquidación por isotanque no admite.'
                  : resultado.mensaje)
            : (resultado.mensaje.isEmpty
                  ? 'El servidor no confirmó la liquidación. Reintenta.'
                  : resultado.mensaje);
      });
    } on CombustibleException catch (e) {
      if (!mounted) return;
      setState(() {
        _enviando = false;
        _errorEnvio = e.mensaje;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: Text(
        'Liquidar isotanque ${widget.isotanque}'
        '${_producto.isEmpty ? '' : ' · $_producto'}',
        maxLines: 2,
      ),
      content: SizedBox(width: 560, child: _contenido()),
      actions: [
        TextButton(
          onPressed: _enviando ? null : () => Navigator.of(context).pop(),
          child: const Text('Cerrar'),
        ),
        combustibleBotonConfirmar(
          etiqueta: 'Liquidar',
          onPressed: _puedeEnviar ? _confirmar : null,
          enCurso: _enviando,
        ),
      ],
    );
  }

  Widget _contenido() {
    if (_cargando) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 44),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 14),
            Text('Comprobando las ventas del isotanque...'),
          ],
        ),
      );
    }
    final preview = _preview;
    if (_error != null || preview == null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          combustibleError(
            _error ?? 'No se pudo comprobar la liquidación del isotanque.',
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: _cargar,
              child: const Text('Reintentar'),
            ),
          ),
        ],
      );
    }
    return SingleChildScrollView(child: _formulario(preview));
  }

  Widget _formulario(CombustibleLiquidacionPreview preview) {
    final theme = Theme.of(context);
    final retirada = gananciaRetiradaLiquidacion(
      reparto: _reparto,
      pagos: _pagos,
      gananciaCup: preview.ganancia,
    );
    final ordenes = preview.cantidadOrdenes;
    final mixtas = preview.ventasMixtas.isNotEmpty
        ? preview.ventasMixtas.length
        : preview.ordenes.where((o) => o.esMixta).length;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(_periodo, style: theme.textTheme.titleSmall),
        const SizedBox(height: 2),
        textoMetaCompras(
          '$ordenes ${ordenes == 1 ? 'venta asignada' : 'ventas asignadas'} al '
          'isotanque en el periodo',
        ),
        const SizedBox(height: 14),
        _cifras(preview),
        if (!preview.puedeLiquidar) ...[
          const SizedBox(height: 12),
          avisoCompras(
            mensajeMotivoNoLiquidable(
              motivo: preview.motivoNoLiquidable,
              yaLiquidadas: preview.ordenesYaLiquidadas.length,
              ventasMixtas: preview.ventasMixtas.length,
            ),
            icono: Icons.lock_outline,
            color: AppColors.warning,
          ),
        ],
        if (preview.tieneVentasMixtas || preview.tieneSinAsignar) ...[
          const SizedBox(height: 12),
          avisoCompras(
            [
              if (preview.tieneVentasMixtas)
                '$mixtas ${mixtas == 1 ? 'venta incluye' : 'ventas incluyen'} '
                    'otros productos: no se pueden liquidar por isotanque y no '
                    'entran en estas cifras.',
              if (preview.tieneSinAsignar)
                '${formatearCantidadCombustible(preview.sinAsignar, _unidad)} '
                    'se vendieron sin isotanque en el periodo y tampoco entran '
                    'en este cálculo.',
            ].join(' '),
            icono: Icons.warning_amber_rounded,
          ),
        ],
        if (preview.puedeLiquidar) ...[
          if (_pagos.isEmpty) ...[
            const SizedBox(height: 12),
            avisoCompras(
              'Las ventas de este isotanque no tienen pagos registrados: no '
              'hay importe que depositar. Revisa esas órdenes antes de '
              'liquidar.',
              icono: Icons.error_outline,
              color: AppColors.error,
            ),
          ],
          const SizedBox(height: 16),
          _capitalADevolver(),
          const SizedBox(height: 14),
          _destinoCuenta(),
          const SizedBox(height: 14),
          _selectorReparto(retirada: retirada),
          if (_salidas(preview, retirada: retirada).isNotEmpty) ...[
            const SizedBox(height: 16),
            _salidaParaCadaUno(preview, retirada: retirada),
          ],
          const SizedBox(height: 14),
          Text(
            'Las ventas se asignan por orden de llegada. Lo liquidado aquí no '
            'vuelve a contarse en la liquidación global.',
            style: const TextStyle(
              fontSize: 11,
              height: 1.3,
              color: AppColors.textLight,
            ),
          ),
        ],
        if (_errorEnvio != null) ...[
          const SizedBox(height: 14),
          combustibleError(_errorEnvio!),
        ],
      ],
    );
  }

  Widget _cifras(CombustibleLiquidacionPreview preview) {
    final cifras = <Widget>[
      cifraCompra(
        'Vendido',
        formatearValorCombustible(
          preview.ventaTotal,
          monedaLiquidacionCombustible,
        ),
      ),
      cifraCompra(
        'Costo',
        formatearValorCombustible(
          preview.costoTotal,
          monedaLiquidacionCombustible,
        ),
      ),
      cifraCompra(
        'Ganancia',
        formatearValorCombustible(
          preview.ganancia,
          monedaLiquidacionCombustible,
        ),
        color: preview.ganancia < 0 ? AppColors.error : null,
      ),
      if (preview.tieneCapitalCompra)
        cifraCompra(
          'Capital compra',
          formatearValorCombustible(
            preview.capitalCompraTotal,
            monedaLiquidacionCombustible,
          ),
        ),
      if (preview.tieneCapitalRecepcion)
        cifraCompra(
          'Capital recepción',
          formatearValorCombustible(
            preview.capitalRecepcionTotal,
            monedaLiquidacionCombustible,
          ),
        ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final ancho = constraints.maxWidth;
        final porFila = ancho < 420 ? 2 : (ancho < 720 ? 3 : 4);
        final filas = <Widget>[];
        for (var i = 0; i < cifras.length; i += porFila) {
          final trozo = cifras.sublist(
            i,
            i + porFila > cifras.length ? cifras.length : i + porFila,
          );
          filas.add(
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var j = 0; j < trozo.length; j++) ...[
                  if (j > 0) const SizedBox(width: 12),
                  Expanded(child: trozo[j]),
                ],
                for (var j = trozo.length; j < porFila; j++) ...[
                  const SizedBox(width: 12),
                  const Expanded(child: SizedBox.shrink()),
                ],
              ],
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < filas.length; i++) ...[
              if (i > 0) const SizedBox(height: 10),
              filas[i],
            ],
          ],
        );
      },
    );
  }

  Widget _capitalADevolver() {
    final preview = _preview;
    final theme = Theme.of(context);
    final hayAlgo = preview != null && preview.tieneCapital;
    if (!hayAlgo) {
      return textoMetaCompras(
        'Estas ventas no devuelven capital de inversores.',
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Capital a devolver', style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
        textoMetaCompras(
          'El primer capital que entra al tanque es el primero que sale: '
          'compra y costos de recepción sobre lo vendido. Las mermas se '
          'gestionan fuera de la liquidación. Efectivo queda declarado; '
          'la cuenta se abona al liquidar.',
        ),
        if (preview!.tieneCapitalCompra) ...[
          const SizedBox(height: 10),
          Text('Capital compra', style: theme.textTheme.labelLarge),
          _bloqueCapitalPorInversor(preview.capitalCompra),
        ],
        if (preview.tieneCapitalRecepcion) ...[
          const SizedBox(height: 10),
          Text(
            'Capital costos de recepción',
            style: theme.textTheme.labelLarge,
          ),
          _bloqueCapitalPorInversor(preview.capitalRecepcion),
        ],
        ..._destinosCapitalWidgets(),
      ],
    );
  }

  Widget _bloqueCapitalPorInversor(List<CapitalADevolver> filas) {
    final theme = Theme.of(context);
    final porInversor = <int, List<CapitalADevolver>>{};
    for (final fila in filas) {
      porInversor.putIfAbsent(fila.idInversor, () => []).add(fila);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final entry in porInversor.entries) ...[
          const SizedBox(height: 6),
          for (final fila in entry.value)
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Text(
                '${_nombreInversor(fila.idInversor, fila.nombre)} · '
                '${formatearValorCombustible(fila.monto, fila.moneda)}'
                ' sobre ${formatearCantidadCombustible(fila.cantidad, _unidad)}',
                style: theme.textTheme.bodyMedium,
              ),
            ),
        ],
      ],
    );
  }

  List<Widget> _destinosCapitalWidgets() {
    final ids = _inversoresConCapital.toList()..sort();
    if (ids.isEmpty) return const [];
    return [
      const SizedBox(height: 12),
      Text(
        'Destino del capital por inversor',
        style: Theme.of(context).textTheme.labelLarge,
      ),
      for (final id in ids) ...[
        RadioListTile<String>(
          value: 'efectivo',
          // ignore: deprecated_member_use
          groupValue: _destinoCapital[id] ?? 'efectivo',
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text('Efectivo · ${_nombreInversor(id, '')}'),
          subtitle: const Text('Se declara y el dueño lo entrega después.'),
          // ignore: deprecated_member_use
          onChanged: _enviando
              ? null
              : (valor) => setState(
                  () => _destinoCapital[id] = valor ?? 'efectivo',
                ),
        ),
        RadioListTile<String>(
          value: 'cuenta',
          // ignore: deprecated_member_use
          groupValue: _destinoCapital[id] ?? 'efectivo',
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text('Abonar a cuenta · ${_nombreInversor(id, '')}'),
          subtitle: Text(
            _medioDelCapital == null
                ? 'Hace falta un medio de pago en las ventas.'
                : 'Entra en la cuenta con el medio de estas ventas.',
          ),
          // ignore: deprecated_member_use
          onChanged: _enviando
              ? null
              : (valor) => setState(
                  () => _destinoCapital[id] = valor ?? 'efectivo',
                ),
        ),
        if ((_destinoCapital[id] ?? 'efectivo') == 'cuenta')
          _cuentaDelInversor(id),
      ],
    ];
  }

  Widget _cuentaDelInversor(int idInversor) {
    final cuentas = [
      for (final cuenta in _cuentas)
        if (cuenta.idInversor == idInversor) cuenta,
    ];
    if (cuentas.isEmpty) {
      return avisoCompras(
        'Este inversor no tiene una cuenta activa. Elige efectivo o créale '
        'una en Fondo de Inversión.',
        icono: Icons.account_balance_wallet_outlined,
        color: AppColors.warning,
      );
    }
    final elegida = cuentas.cast<FdiCuenta?>().firstWhere(
      (cuenta) => cuenta?.id == _cuentaCapital[idInversor],
      orElse: () => cuentas.first,
    );
    return DropdownButtonFormField<FdiCuenta>(
      initialValue: elegida,
      isExpanded: true,
      decoration: const InputDecoration(
        labelText: 'Cuenta del inversor',
        border: OutlineInputBorder(),
        isDense: true,
      ),
      items: [
        for (final cuenta in cuentas)
          DropdownMenuItem(
            value: cuenta,
            child: Text(cuenta.nombre, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: _enviando
          ? null
          : (cuenta) => setState(() => _cuentaCapital[idInversor] = cuenta?.id),
    );
  }

  Widget _destinoCuenta() {
    if (_cuentas.isEmpty) {
      return avisoCompras(
        'Crea una cuenta activa en Fondo de Inversión → Config para poder '
        'registrar la liquidación.',
        icono: Icons.account_balance_outlined,
        color: AppColors.warning,
      );
    }
    return DropdownButtonFormField<FdiCuenta>(
      initialValue: _cuenta,
      isExpanded: true,
      decoration: const InputDecoration(
        labelText: 'Cuenta del fondo (destino)',
        border: OutlineInputBorder(),
        isDense: true,
      ),
      items: [
        for (final cuenta in _cuentas)
          DropdownMenuItem(
            value: cuenta,
            child: Text(
              _nombreCuenta(cuenta),
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: _enviando
          ? null
          : (cuenta) => setState(() => _cuenta = cuenta),
    );
  }

  Widget _selectorReparto({required double retirada}) {
    final theme = Theme.of(context);
    final gananciaTexto = formatearValorCombustible(
      _preview?.ganancia ?? 0,
      monedaLiquidacionCombustible,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Reparto', style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
        RadioListTile<RepartoLiquidacionCombustible>(
          value: RepartoLiquidacionCombustible.todoAlFondo,
          // ignore: deprecated_member_use
          groupValue: _reparto,
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('Todo al fondo'),
          subtitle: const Text(
            'El importe vendido se deposita en la cuenta del fondo; no se '
            'retira ganancia.',
          ),
          // ignore: deprecated_member_use
          onChanged: _enviando
              ? null
              : (valor) => setState(
                  () => _reparto =
                      valor ?? RepartoLiquidacionCombustible.todoAlFondo,
                ),
        ),
        if (widget.esDueno)
          RadioListTile<RepartoLiquidacionCombustible>(
            value: RepartoLiquidacionCombustible.retirarGanancia,
            // ignore: deprecated_member_use
            groupValue: _reparto,
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('Retirar la ganancia'),
            subtitle: Text(
              'Se retiran $gananciaTexto de ganancia para los inversores y se '
              'deposita el costo en el fondo.',
            ),
            // ignore: deprecated_member_use
            onChanged: _enviando
                ? null
                : (valor) => setState(
                    () => _reparto = valor ??
                        RepartoLiquidacionCombustible.todoAlFondo,
                  ),
          )
        else
          Padding(
            padding: const EdgeInsets.only(left: 4, top: 2),
            child: textoMetaCompras(
              'Solo el dueño puede retirar la ganancia; con tu rol, todo el '
              'importe se deposita en el fondo.',
            ),
          ),
        if (widget.esDueno && _retiraGanancia) ...[
          Padding(
            padding: const EdgeInsets.only(left: 4, top: 4),
            child: textoMetaCompras(
              'Ganancia a retirar: '
              '${formatearValorCombustible(retirada, monedaLiquidacionCombustible)} '
              '· se deposita el resto del vendido.',
            ),
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            dense: true,
            title: const Text('Repartir a partes iguales'),
            subtitle: Text(
              _repartirIgual
                  ? '${_inversores.length} inversores activos'
                  : 'Usar los porcentajes configurados',
            ),
            value: _repartirIgual,
            onChanged: _enviando || _inversores.isEmpty
                ? null
                : (valor) => setState(() => _repartirIgual = valor == true),
          ),
          if (!_participacionValida)
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 4),
              child: Text(
                _inversores.isEmpty
                    ? 'No hay inversores activos: agrégalos en Fondo de '
                          'Inversión → Config o deja todo el importe en el fondo.'
                    : 'Los porcentajes de los inversores no suman 100 %. '
                          'Corrígelos en Config o marca «Repartir a partes '
                          'iguales».',
                style: TextStyle(
                  fontSize: 12,
                  height: 1.3,
                  color: theme.colorScheme.error,
                ),
              ),
            ),
        ],
      ],
    );
  }

  Widget _lineaImporte(String etiqueta, String valor) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(child: textoMetaCompras(etiqueta)),
          Text(
            valor,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AppColors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}