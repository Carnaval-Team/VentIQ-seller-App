import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../config/app_colors.dart';
import '../../models/fdi_inversiones.dart';
import '../../models/fondo_inversion.dart';
import '../../models/pendientes.dart';
import '../../services/fondo_inversion_service.dart';
import '../../services/pendientes_service.dart';
import '../../services/reportes_service.dart';
import '../../utils/navigation_guard.dart';
import '../../widgets/motion/motion.dart';
import '../inventory_reception_screen.dart';
import 'resumen_calculos.dart';
import 'resumen_graficos.dart';
import 'resumen_widgets.dart';

/// Pestaña «Resumen» del Fondo de Inversión: acciones rápidas, cifras y (fase 2)
/// gráficos del ciclo dinero → compra → recepción.
///
/// Carga sus datos aparte de la pantalla para que un fallo de una RPC no tumbe
/// las demás pestañas: cada bloque muestra su propio error con reintento. La
/// ventana de fechas **es la que devuelve el servidor** en `fn_fdi_reporte_caja`
/// y se reenvía a las RPC que la aceptan; no se inventa en cliente.
class FondoResumenTab extends StatefulWidget {
  const FondoResumenTab({
    super.key,
    required this.idTienda,
    this.onIrA,
    this.onIrASaldos,
    this.onIrAInversores,
    this.onIrAInversiones,
    this.onDatosCambiaron,
  });

  final int? idTienda;

  /// Navegación inyectable para pruebas de widget. Sin ella se usa
  /// [NavigationGuard.navigateWithPermission].
  final void Function(String ruta)? onIrA;

  /// Cambia a la pestaña Saldos del Fondo. Lo cablea
  /// [FondoInversionScreen]; si falta, el KPI de disponible no navega.
  final VoidCallback? onIrASaldos;

  /// Cambia a la pestaña Inversores (cabecera de «Saldo por inversor y medio»).
  final VoidCallback? onIrAInversores;

  /// Abre la pestaña Inversiones con el detalle de compras e inventario.
  final VoidCallback? onIrAInversiones;

  /// Tras liquidar (u otra escritura), el padre debe recargar Saldos/Movimientos.
  final VoidCallback? onDatosCambiaron;

  @override
  State<FondoResumenTab> createState() => _FondoResumenTabState();
}

class _FondoResumenTabState extends State<FondoResumenTab> {
  final _reportes = ReportesService();
  final _pendientes = PendientesService();
  final _fondo = FondoInversionService();

  /// Secciones que participan de la entrada escalonada: cinco KPI, Inversiones
  /// y cuatro bloques (los tres gráficos y los pendientes).
  static const int _seccionesReveladas = 10;

  bool _cargando = true;

  /// `true` desde que llegaron los datos por primera vez. La entrada escalonada
  /// se monta con ellos, y a partir de ahí no se vuelve a montar: un refresco
  /// (o un cambio de tienda) recarga cifras sin reanimar el resumen entero.
  bool _revelado = false;

  Map<String, dynamic>? _caja;
  Map<String, dynamic>? _comprasPorEstado;
  Map<String, dynamic>? _movimientos;
  PendientesPanel? _panel;
  FacturasVista? _facturas;
  List<FdiLiquidacion> _liquidaciones = const [];
  FdiInversionesResumen? _inversiones;
  final Map<String, String> _errores = {};
  DateTime? _actualizado;

  /// Moneda elegida en la dona «Saldo por cuenta y medio» (no mezclar monedas).
  String? _monedaGraficoSaldo;

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  @override
  void didUpdateWidget(covariant FondoResumenTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.idTienda != widget.idTienda) _cargar();
  }

  Future<T?> _guardar<T>(
    String clave,
    Future<T> Function() leer,
    Map<String, String> errores,
  ) async {
    try {
      return await leer();
    } catch (e) {
      errores[clave] = _mensaje(e);
      return null;
    }
  }

  String _mensaje(Object e) {
    final texto = e.toString().replaceFirst('Exception: ', '').trim();
    return texto.isEmpty ? 'No se pudo cargar' : texto;
  }

  DateTime? _fecha(dynamic valor) {
    final texto = (valor ?? '').toString().trim();
    if (texto.isEmpty) return null;
    return DateTime.tryParse(texto);
  }

  Future<void> _cargar() async {
    final id = widget.idTienda;
    if (id == null) {
      if (mounted) {
        setState(() {
          _cargando = false;
          _errores['tienda'] = 'Sin tienda asignada';
        });
      }
      return;
    }

    setState(() {
      _cargando = true;
      _errores.clear();
    });

    final errores = <String, String>{};
    final caja = await _guardar(
      'caja',
      () => _reportes.caja(idTienda: id),
      errores,
    );

    // La ventana la fija el servidor; se reenvía tal cual a las RPC con fechas.
    final desde = _fecha(caja?['desde']);
    final hasta = _fecha(caja?['hasta']);

    final r = await Future.wait<Object?>([
      _guardar(
        'compras',
        () => _reportes.comprasPorEstado(
          idTienda: id,
          desde: desde,
          hasta: hasta,
        ),
        errores,
      ),
      _guardar(
        'movimientos',
        () => _reportes.movimientos(
          idTienda: id,
          desde: desde,
          hasta: hasta,
        ),
        errores,
      ),
      _guardar('panel', () => _pendientes.panel(idTienda: id), errores),
      _guardar('facturas', () => _pendientes.facturas(idTienda: id), errores),
      _guardar(
        'liquidaciones',
        () => _fondo.listLiquidaciones(id, desde: desde, hasta: hasta),
        errores,
      ),
      _guardar('inversiones', () => _fondo.inversionesResumen(id), errores),
    ]);

    if (!mounted) return;
    setState(() {
      _caja = caja;
      _comprasPorEstado = r[0] as Map<String, dynamic>?;
      _movimientos = r[1] as Map<String, dynamic>?;
      _panel = r[2] as PendientesPanel?;
      _facturas = r[3] as FacturasVista?;
      _liquidaciones = (r[4] as List<FdiLiquidacion>?) ?? const [];
      _inversiones = r[5] as FdiInversionesResumen?;
      _errores
        ..clear()
        ..addAll(errores);
      _cargando = false;
      // Aquí, y no en `build`: la bandera marca que el resumen ya tiene datos y
      // que la entrada puede montarse. Se queda encendida para siempre.
      _revelado = true;
      _actualizado = DateTime.now();
    });
  }

  void _ir(String ruta) {
    final inyectada = widget.onIrA;
    if (inyectada != null) {
      inyectada(ruta);
      return;
    }
    NavigationGuard.navigateWithPermission(context, ruta);
  }

  Future<void> _abrirRecepcion() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const InventoryReceptionScreen()),
    );
    if (mounted) _cargar();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final ancho = constraints.maxWidth;
        final compact = ancho < 620;
        // Mismo ancho y padding que el resto de dashboards del admin: el
        // resumen no debe quedar flotando en el centro de la pantalla.
        final pad = compact ? 12.0 : 24.0;

        return RefreshIndicator(
          onRefresh: _cargar,
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(pad, compact ? 12 : 16, pad, 28),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1800),
                child: _conEntrada(
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _header(compact),
                      SizedBox(height: compact ? 12 : 16),
                      // Primero las cifras; debajo, los atajos a operaciones.
                      _kpis(compact),
                      SizedBox(height: compact ? 12 : 16),
                      _cardInversiones(compact),
                      SizedBox(height: compact ? 14 : 18),
                      _accionesRapidas(compact),
                      SizedBox(height: compact ? 14 : 18),
                      _graficos(compact),
                      SizedBox(height: compact ? 14 : 18),
                      _bloquePendientes(compact),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Monta la entrada escalonada la primera vez que hay datos.
  ///
  /// Antes de eso devuelve el contenido tal cual: los estados de «Cargando…» no
  /// se revelan, porque todavía no hay nada que enseñar. Una recarga posterior
  /// encuentra `_revelado` en `true`, el `RevealGroup` ya está montado y su
  /// `AnimationController` no vuelve a arrancar.
  Widget _conEntrada(Widget contenido) {
    if (!_revelado) return contenido;
    return RevealGroup(count: _seccionesReveladas, child: contenido);
  }

  // ── Cabecera ────────────────────────────────────────────────────────────

  Widget _header(bool compact) {
    final ventana = _ventanaTexto();
    final hora = _actualizado == null
        ? ''
        : ' · Actualizado ${DateFormat('HH:mm').format(_actualizado!)}';

    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Resumen',
                style: TextStyle(
                  fontSize: compact ? 17 : 20,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.4,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '$ventana$hora',
                maxLines: 2,
                style: TextStyle(
                  fontSize: 11.5,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
        IconButton(
          tooltip: 'Actualizar',
          onPressed: _cargando ? null : _cargar,
          icon: _cargando
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 1.6),
                )
              : const Icon(
                  Icons.refresh_rounded,
                  size: 19,
                  color: AppColors.textSecondary,
                ),
        ),
      ],
    );
  }

  String _ventanaTexto() {
    if (_errores.containsKey('caja')) return 'Sin datos del período';
    final dias = _caja?['ventana_dias'];
    if (dias is num) return 'Últimos ${dias.toInt()} días';
    return 'Período del servidor';
  }

  // ── Acciones rápidas ────────────────────────────────────────────────────

  Future<void> _abrirLiquidacion() async {
    // Misma ventana que el resumen (caja); el selector permite cambiarla.
    final desde = _fecha(_caja?['desde']);
    final hasta = _fecha(_caja?['hasta']);
    final result = await Navigator.pushNamed(
      context,
      '/fondo-inversion/liquidacion',
      arguments: {
        'mostrarSelectorFechas': true,
        if (desde != null) 'desde': desde,
        if (hasta != null) 'hasta': hasta,
      },
    );
    if (result == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Liquidación creada correctamente'),
          backgroundColor: AppColors.success,
        ),
      );
      _cargar();
      widget.onDatosCambiaron?.call();
    }
  }

  Widget _accionesRapidas(bool compact) {
    final acciones = <_AccionRapida>[
      const _AccionRapida(
        ruta: '/compras',
        etiqueta: 'Compras',
        icono: Icons.shopping_cart_outlined,
        color: AppColors.primary,
      ),
      _AccionRapida(
        ruta: '/compras/pendientes',
        etiqueta: 'Pendientes de recepción',
        icono: Icons.hourglass_bottom,
        color: AppColors.warning,
        badge: _panel?.comprasAbiertas,
      ),
      _AccionRapida(
        ruta: '/compras/facturas',
        etiqueta: 'Facturas',
        icono: Icons.receipt_long,
        color: AppColors.info,
        badge: _facturas?.sinRecibir,
      ),
      const _AccionRapida(
        ruta: '/reportes',
        etiqueta: 'Reportes',
        icono: Icons.insights_outlined,
        color: AppColors.primaryDark,
      ),
      const _AccionRapida(
        ruta: null,
        etiqueta: 'Recepción',
        icono: Icons.input_rounded,
        color: AppColors.success,
      ),
    ];

    return LayoutBuilder(
      builder: (context, cc) {
        final columnas = compact ? 2 : 5;
        const gap = 10.0;
        final ancho = (cc.maxWidth - gap * (columnas - 1)) / columnas;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final a in acciones)
              SizedBox(
                width: ancho,
                child: ResumenQuickAction(
                  label: a.etiqueta,
                  icon: a.icono,
                  color: a.color,
                  badge: a.badge,
                  compact: compact,
                  onTap: () => a.ruta == null ? _abrirRecepcion() : _ir(a.ruta!),
                ),
              ),
          ],
        );
      },
    );
  }

  // ── Cifras ──────────────────────────────────────────────────────────────

  Widget _kpis(bool compact) {
    final disponible = disponibleFondo(_caja);
    final reservado = reservadoFondo(_caja);
    final pendientes = pendientePorMoneda(_panel);
    final facturas = conteoFacturas(_facturas);
    final ganancia = gananciaPeriodo(_liquidaciones);
    final errorCaja = _errores['caja'];
    final errorPanel = _errores['panel'];
    final errorFacturas = _errores['facturas'];
    final errorLiquidaciones = _errores['liquidaciones'];

    // Una moneda: cifra grande + código. Varias: monto por moneda a la vista
    // (nunca «N monedas» ni un total cruzado).
    final String valorDisponible;
    final String? monedaDisponible;
    if (disponible.length == 1) {
      valorDisponible = cifraMoneda(disponible.first.valor);
      monedaDisponible = disponible.first.moneda;
    } else if (disponible.length > 1) {
      valorDisponible = disponible
          .map((c) => '${cifraMoneda(c.valor)} ${c.moneda}')
          .join('\n');
      monedaDisponible = null;
    } else {
      valorDisponible = kSinDato;
      monedaDisponible = null;
    }
    final textoReservado = reservado.isEmpty
        ? null
        : reservado.length == 1
        ? '${cifraMoneda(reservado.first.valor)} ${reservado.first.moneda} reservado'
        : 'Reservado · ${reservado.map((c) => '${cifraMoneda(c.valor)} ${c.moneda}').join(' · ')}';
    final subtitleDisponible = [
      textoReservado,
      '${cuentasFondo(_caja)} cuentas',
    ].whereType<String>().join(' · ');

    final comprasAbiertas = _panel?.comprasAbiertas;
    final subtitlePendiente = pendientes.isEmpty
        ? (errorPanel == null ? 'Sin pedidos abiertos' : null)
        : pendientes
              .map((c) => '${c.moneda} ${cifraMoneda(c.valor)}')
              .join(' · ');

    final cards = <Widget>[
      ResumenKpiCard(
        label: 'Disponible del fondo',
        value: valorDisponible,
        // Solo cuenta cuando hay una única moneda: varias no son una cifra.
        valor: disponible.length == 1 ? disponible.first.valor : null,
        formato: disponible.length == 1 ? cifraMoneda : null,
        valorMoneda: monedaDisponible,
        subtitle: subtitleDisponible.isEmpty ? null : subtitleDisponible,
        icon: Icons.savings_outlined,
        accent: AppColors.success,
        compact: compact,
        cargando: _cargando && _caja == null,
        error: errorCaja,
        onReintentar: _cargar,
        onTap: widget.onIrASaldos,
      ),
      ResumenKpiCard(
        label: 'Pendiente de recibir',
        value: comprasAbiertas == null
            ? kSinDato
            : '$comprasAbiertas ${comprasAbiertas == 1 ? 'compra' : 'compras'}',
        valor: comprasAbiertas?.toDouble(),
        formato: comprasAbiertas == null
            ? null
            : (v) =>
                  '${v.round()} ${comprasAbiertas == 1 ? 'compra' : 'compras'}',
        subtitle: subtitlePendiente,
        icon: Icons.hourglass_bottom,
        accent: AppColors.warning,
        compact: compact,
        cargando: _cargando && _panel == null,
        error: errorPanel,
        onReintentar: _cargar,
        onTap: () => _ir('/compras/pendientes'),
      ),
      ResumenKpiCard(
        label: 'Facturas por recibir',
        value: _facturas == null ? kSinDato : '${facturas.sinRecibir}',
        valor: _facturas == null ? null : facturas.sinRecibir.toDouble(),
        formato: _facturas == null ? null : (v) => '${v.round()}',
        subtitle: _facturas == null || facturas.vacio
            ? (_facturas == null ? null : 'Sin facturas en el período')
            : '${facturas.parciales} parciales · ${facturas.completas} '
                  'completas de ${facturas.total}',
        icon: Icons.receipt_long,
        accent: AppColors.info,
        compact: compact,
        cargando: _cargando && _facturas == null,
        error: errorFacturas,
        onReintentar: _cargar,
        onTap: () => _ir('/compras/facturas'),
      ),
      ResumenKpiCard(
        label: 'Ganancia del período',
        value: ganancia.vacio
            ? kSinDato
            : ganancia.porMoneda.length == 1
            ? cifraMoneda(ganancia.porMoneda.first.valor)
            : ganancia.porMoneda
                  .map((c) => '${cifraMoneda(c.valor)} ${c.moneda}')
                  .join('\n'),
        valor: ganancia.porMoneda.length == 1
            ? ganancia.porMoneda.first.valor
            : null,
        formato: ganancia.porMoneda.length == 1 ? cifraMoneda : null,
        valorMoneda: ganancia.porMoneda.length == 1
            ? ganancia.porMoneda.first.moneda
            : null,
        subtitle: ganancia.vacio
            ? (errorLiquidaciones == null
                  ? 'Sin liquidaciones en el período'
                  : null)
            : '${ganancia.liquidaciones} '
                  '${ganancia.liquidaciones == 1 ? 'liquidación' : 'liquidaciones'}',
        icon: Icons.trending_up,
        accent: AppColors.primary,
        compact: compact,
        cargando: _cargando && _liquidaciones.isEmpty,
        error: errorLiquidaciones,
        onReintentar: _cargar,
      ),
      ResumenKpiCard(
        label: 'Liquidación',
        value: 'Crear',
        subtitle: 'Reparto de ventas del período',
        icon: Icons.account_balance_wallet_outlined,
        accent: AppColors.primaryDark,
        compact: compact,
        onTap: _abrirLiquidacion,
      ),
    ];

    return LayoutBuilder(
      builder: (context, cc) {
        const gap = 12.0;
        final columnas = cc.maxWidth >= 1100
            ? 5
            : (cc.maxWidth >= 860 ? 3 : (cc.maxWidth >= 520 ? 2 : 1));
        final ancho = (cc.maxWidth - gap * (columnas - 1)) / columnas;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (var i = 0; i < cards.length; i++)
              SizedBox(width: ancho, child: Reveal(index: i, child: cards[i])),
          ],
        );
      },
    );
  }

  Widget _cardInversiones(bool compact) {
    final datos = _inversiones;
    final error = _errores['inversiones'];
    final totales = datos?.totales ?? const <FdiInversionTotal>[];
    final vacio = datos != null && (totales.isEmpty || datos.vacio);
    final valor = datos == null || vacio
        ? kSinDato
        : totales.length == 1
        ? cifraMoneda(totales.first.total)
        : totales.map((t) => '${cifraMoneda(t.total)} ${t.moneda}').join('\n');
    final moneda = !vacio && totales.length == 1 ? totales.first.moneda : null;
    final desglose = vacio
        ? (error == null ? 'Sin capital invertido' : null)
        : totales.length == 1
        ? 'Compras ${cifraMoneda(totales.first.compras)} · '
              'Inventario ${cifraMoneda(totales.first.inventario)} ${totales.first.moneda}'
        : 'Compras e inventario, por moneda';
    final filas = datos?.inversores ?? const <FdiInversionInversor>[];

    return Reveal(
      index: 5,
      child: ResumenKpiCard(
        label: 'Inversiones',
        value: valor,
        valor: !vacio && totales.length == 1 ? totales.first.total : null,
        formato: !vacio && totales.length == 1 ? cifraMoneda : null,
        valorMoneda: moneda,
        subtitle: desglose,
        icon: Icons.account_balance_outlined,
        accent: AppColors.primary,
        compact: compact,
        cargando: _cargando && datos == null,
        error: error,
        onReintentar: _cargar,
        onTap: widget.onIrAInversiones,
        footer: filas.isEmpty
            ? null
            : Column(
                children: [
                  for (final f in filas)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              f.nombre,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                              ),
                            ),
                          ),
                          Text(
                            '${cifraMoneda(f.total)} ${f.moneda}',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
      ),
    );
  }

  // ── Gráficos ────────────────────────────────────────────────────────────

  /// Moneda con más compras del período: las barras nunca mezclan monedas.
  String? _monedaDominanteEstados(List<EstadoCompras> estados) {
    if (estados.isEmpty) return null;
    final conteo = <String, int>{};
    for (final e in estados) {
      conteo[e.moneda] = (conteo[e.moneda] ?? 0) + e.compras;
    }
    final ordenado = conteo.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return ordenado.first.key;
  }

  Widget _graficos(bool compact) {
    final saldos = saldoPorMoneda(_caja);
    final monedasDisponibles = [for (final s in saldos) s.moneda];
    // Conserva la elección del usuario si sigue existiendo; si no, la dominante.
    final monedaSaldo = () {
      final elegida = _monedaGraficoSaldo;
      if (elegida != null && monedasDisponibles.contains(elegida)) {
        return elegida;
      }
      return monedasDisponibles.isEmpty ? null : monedasDisponibles.first;
    }();
    final porciones = monedaSaldo == null
        ? const <PorcionFondo>[]
        : porcionesFondo(_caja, moneda: monedaSaldo);

    final estados = estadosCompras(_comprasPorEstado);
    final monedaEstados = _monedaDominanteEstados(estados);
    final estadosMoneda = monedaEstados == null
        ? const <EstadoCompras>[]
        : estados
              .where((e) => e.moneda == monedaEstados)
              .toList(growable: false);

    final monedaFlujo =
        monedaDominanteMovimientos(_movimientos) ?? monedaSaldo ?? '';
    final flujo = monedaFlujo.isEmpty
        ? const <PuntoFlujo>[]
        : flujoPorDia(_movimientos, moneda: monedaFlujo);
    final totalFlujo = flujoTotal(_movimientos, moneda: monedaFlujo);

    final tarjetaEstados = ResumenSeccion(
      titulo: 'Facturado vs pagado',
      subtitulo: monedaEstados == null
          ? 'Por estado de compra'
          : 'Por estado de compra · $monedaEstados',
      compact: compact,
      // 6..9: después de los cinco KPI y de Inversiones. El tope de
      // `MotionTokens.staggerCap` hace que las tres últimas secciones entren
      // casi a la vez.
      revealIndex: 6,
      child: _errores['compras'] != null
          ? ResumenEstado(
              texto: _errores['compras']!,
              onReintentar: _cargar,
            )
          : _cargando && _comprasPorEstado == null
          ? const ResumenEstado(texto: 'Cargando compras…', alto: 110)
          : ResumenGraficoEstados(
              estados: estadosMoneda,
              moneda: monedaEstados ?? '',
            ),
    );

    final tarjetaSaldo = ResumenSeccion(
      titulo: 'Saldo por inversor y medio',
      subtitulo: widget.onIrAInversores == null
          ? (monedaSaldo == null
                ? 'Saldos del fondo por inversor'
                : 'Saldos del fondo · $monedaSaldo')
          : 'Toca el título para ver inversores y cuentas'
                '${monedaSaldo == null ? '' : ' · gráfico en $monedaSaldo'}',
      compact: compact,
      revealIndex: 7,
      onTapCabecera: widget.onIrAInversores,
      child: _errores['caja'] != null
          ? ResumenEstado(texto: _errores['caja']!, onReintentar: _cargar)
          : _cargando && _caja == null
          ? const ResumenEstado(texto: 'Cargando saldos…', alto: 110)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (monedasDisponibles.length > 1) ...[
                  Text(
                    'Moneda del gráfico',
                    style: TextStyle(
                      fontSize: 11,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final m in monedasDisponibles)
                        ChoiceChip(
                          label: Text(m),
                          selected: m == monedaSaldo,
                          onSelected: (_) =>
                              setState(() => _monedaGraficoSaldo = m),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                ],
                ResumenGraficoSaldo(
                  porciones: porciones,
                  moneda: monedaSaldo ?? '',
                  compact: compact,
                ),
              ],
            ),
    );

    final tarjetaFlujo = ResumenSeccion(
      titulo: 'Flujo neto del período',
      subtitulo: monedaFlujo.isEmpty
          ? 'Entradas menos salidas por día'
          : 'Entradas ${cifraMoneda(totalFlujo.entradas)} · '
                'salidas ${cifraMoneda(totalFlujo.salidas)} · $monedaFlujo',
      compact: compact,
      revealIndex: 8,
      child: _errores['movimientos'] != null
          ? ResumenEstado(
              texto: _errores['movimientos']!,
              onReintentar: _cargar,
            )
          : _cargando && _movimientos == null
          ? const ResumenEstado(texto: 'Cargando movimientos…', alto: 110)
          : ResumenGraficoFlujo(puntos: flujo, moneda: monedaFlujo),
    );

    if (compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          tarjetaEstados,
          const SizedBox(height: 12),
          tarjetaSaldo,
          const SizedBox(height: 12),
          tarjetaFlujo,
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(flex: 3, child: tarjetaEstados),
            const SizedBox(width: 12),
            Expanded(flex: 2, child: tarjetaSaldo),
          ],
        ),
        const SizedBox(height: 12),
        tarjetaFlujo,
      ],
    );
  }

  // ── Pendientes más antiguos ─────────────────────────────────────────────

  Widget _bloquePendientes(bool compact) {
    final error = _errores['panel'];
    final filas = pendientesMasAntiguos(_panel, n: compact ? 3 : 5);

    Widget cuerpo;
    if (error != null) {
      cuerpo = ResumenEstado(texto: error, onReintentar: _cargar);
    } else if (_panel == null) {
      cuerpo = const ResumenEstado(texto: 'Cargando pendientes…', alto: 56);
    } else if (filas.isEmpty) {
      cuerpo = const ResumenEstado(
        texto: 'Nada pendiente de recibir en este momento',
        alto: 56,
      );
    } else {
      cuerpo = ResumenTablaPendientes(filas: filas, compact: compact);
    }

    return ResumenSeccion(
      titulo: 'Pendientes más antiguos',
      subtitulo: 'Lo pedido que lleva más días sin movimiento',
      compact: compact,
      revealIndex: 9,
      accion: _panel == null || filas.isEmpty
          ? null
          : TextButton(
              onPressed: () => _ir('/compras/pendientes'),
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 28),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('Ver todos', style: TextStyle(fontSize: 11.5)),
            ),
      child: cuerpo,
    );
  }
}

class _AccionRapida {
  final String? ruta;
  final String etiqueta;
  final IconData icono;
  final Color color;
  final int? badge;

  const _AccionRapida({
    required this.ruta,
    required this.etiqueta,
    required this.icono,
    required this.color,
    this.badge,
  });
}
