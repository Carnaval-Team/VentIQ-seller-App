import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../config/app_colors.dart';
import '../../models/aportes_resumen.dart';
import '../../models/compra.dart';
import '../../utils/costo_recepcion.dart';
import '../../services/compra_service.dart';
import '../../services/financial_service.dart';
import '../../services/fondo_inversion_service.dart';
import '../../widgets/admin_drawer.dart';
import '../../widgets/compra_aportes_panel.dart';
import '../../widgets/linea_recuperacion_inversion.dart';
import 'compra_ayuda.dart';
import 'compra_form_screen.dart';
import 'compra_liquidacion_screen.dart';
import 'compra_tutorial.dart';
import 'compras_widgets.dart';
import '../inventory_reception_screen.dart';

/// Detalle de una compra (`fn_fdi_compra_detalle`).
class CompraDetailScreen extends StatefulWidget {
  const CompraDetailScreen({super.key, required this.idCompra});

  final int idCompra;

  @override
  State<CompraDetailScreen> createState() => _CompraDetailScreenState();
}

class _CompraDetailScreenState extends State<CompraDetailScreen> {
  final _service = CompraService();

  bool _cargando = true;
  bool _cancelando = false;
  double _saldoProveedor = 0;

  /// Modo inversores: true cuando `fn_fdi_compra_aportes` deja pagar.
  bool _aportesPuedePagar = false;
  String? _error;
  CompraDetalle? _detalle;

  /// Resumen del costo aterrizado (`fn_fdi_compra_costo_resumen`). Es
  /// opcional: si falla, el detalle se muestra igual sin el panel.
  Map<String, dynamic>? _costoResumen;

  // Claves de los paneles que resalta el tutorial.
  final _claveCabecera = GlobalKey();
  final _claveCifras = GlobalKey();
  final _claveLineasDetalle = GlobalKey();
  final _claveAjustesDetalle = GlobalKey();
  final _claveCostoAterrizado = GlobalKey();
  final _claveRecepciones = GlobalKey();
  final _claveTasa = GlobalKey();
  final _claveBotonTutorialDetalle = GlobalKey();

  AvisoTutorial? _avisoTutorial;
  bool _avisoTutorialAbierto = false;
  bool _avisoTutorialMostrado = false;

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  @override
  void dispose() {
    _cerrarAvisoTutorial();
    super.dispose();
  }

  Future<void> _cargar() async {
    setState(() {
      _cargando = true;
      _error = null;
    });
    try {
      final detalle = await _service.detalle(widget.idCompra);
      Map<String, dynamic>? costoResumen;
      try {
        costoResumen = await _service.costoResumen(widget.idCompra);
      } catch (_) {
        // El detalle no depende del resumen: si la RPC falla se oculta el panel.
        costoResumen = null;
      }
      var saldo = 0.0;
      try {
        saldo = await _service.saldoProveedor(
          idTienda: detalle.compra.idTienda,
          idProveedor: detalle.compra.idProveedor,
          moneda: detalle.compra.monedaTotal,
        );
      } catch (_) {
        saldo = 0;
      }
      var aportesPuedePagar = false;
      if (detalle.compra.modoLiquidacion == 'inversores' &&
          detalle.compra.estado == 'creada') {
        try {
          final aportes = await _service.aportesCompra(widget.idCompra);
          aportesPuedePagar = aportes['puede_pagar'] == true;
        } catch (_) {
          aportesPuedePagar = false;
        }
      }
      if (!mounted) return;
      setState(() {
        _detalle = detalle;
        _costoResumen = costoResumen;
        _saldoProveedor = saldo;
        _aportesPuedePagar = aportesPuedePagar;
        _cargando = false;
      });
      _avisarUnaVez();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = _mensajeDe(e);
        _cargando = false;
      });
    }
  }

  String _mensajeDe(Object e) => _mensajeError(e);

  void _snack(String texto, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(texto),
        backgroundColor: error ? AppColors.error : AppColors.success,
      ),
    );
  }

  // ==========================================================================
  // Acciones
  // ==========================================================================

  Future<void> _editar() async {
    final detalle = _detalle;
    if (detalle == null) return;
    final cambio = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => CompraFormScreen(detalle: detalle)),
    );
    if (cambio == true && mounted) _cargar();
  }

  /// Abre el asistente de liquidación. El resultado es el mensaje a mostrar:
  /// `null` = se cerró sin reservar.
  Future<void> _reservar() async {
    final detalle = _detalle;
    if (detalle == null) return;
    final mensaje = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => CompraLiquidacionScreen(compra: detalle.compra),
      ),
    );
    if (!mounted || mensaje == null) return;
    _snack(mensaje);
    await _cargar();
  }

  Future<void> _pagar() async {
    final detalle = _detalle;
    if (detalle == null) return;
    final r = await showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _DialogoPago(compra: detalle.compra),
    );
    if (r == null || !mounted) return;
    _snack(
      r['duplicada'] == true
          ? 'La compra ya estaba pagada: no se descontó dos veces.'
          : 'Compra pagada: el dinero salió del fondo.',
    );
    await _cargar();
  }

  /// Pago en modo inversores (cobertura 100 % de aportes). Vive en Acciones.
  Future<void> _pagarConAportes() async {
    final detalle = _detalle;
    if (detalle == null || !_aportesPuedePagar) return;
    final c = detalle.compra;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Pagar compra'),
        content: SizedBox(
          width: 420,
          child: Text(
            'Se paga la compra #${c.numeroCompra} con los aportes de los '
            'inversores (${formatearImporteMoneda(c.totalFinanciado, c.monedaTotal)}). '
            'No sale dinero del fondo.',
            style: const TextStyle(fontSize: 13, height: 1.35),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Volver'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.payments, size: 18),
            label: const Text('Pagar compra'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final r = await _service.pagar(widget.idCompra);
      if (!mounted) return;
      _snack(
        r['duplicada'] == true
            ? 'La compra ya estaba pagada.'
            : 'Compra pagada con los aportes de los inversores.',
      );
      await _cargar();
    } catch (e) {
      if (!mounted) return;
      _snack(_mensajeDe(e), error: true);
    }
  }

  Future<void> _liberar() async {
    final detalle = _detalle;
    if (detalle == null) return;
    final c = detalle.compra;
    final r = await showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _DialogoMotivo(
        titulo: 'Liberar reserva',
        descripcion:
            'Se liberan las reservas de la compra #${c.numeroCompra} '
            '(${formatearImporteMoneda(c.totalFinanciado, c.monedaTotal)}) y la '
            'compra vuelve a «Creada». El disponible regresa a las cuentas del '
            'fondo y no se paga nada.',
        etiquetaConfirmar: 'Liberar reserva',
        colorConfirmar: AppColors.warning,
        pista: 'Escribe el motivo de la liberación.',
        accion: (motivo) => _service.liberar(widget.idCompra, motivo),
      ),
    );
    if (r == null || !mounted) return;
    _snack('Reserva liberada: la compra volvió a «Creada».');
    await _cargar();
  }

  Future<void> _anular() async {
    final detalle = _detalle;
    if (detalle == null) return;
    await _revertirCompra(
      detalle: detalle,
      anular: true,
      titulo: 'Anular compra',
      etiquetaConfirmar: 'Anular compra',
    );
  }

  Future<void> _cancelar() async {
    final detalle = _detalle;
    if (detalle == null || _cancelando) return;
    setState(() => _cancelando = true);
    try {
      await _revertirCompra(
        detalle: detalle,
        anular: false,
        titulo: 'Cancelar compra',
        etiquetaConfirmar: 'Cancelar compra',
      );
    } finally {
      if (mounted) setState(() => _cancelando = false);
    }
  }

  /// Anular (pagada) o cancelar (creada/reservada). Si hay aportes vigentes,
  /// pide confirmación, motivo de devolución, los devuelve y luego cierra.
  Future<void> _revertirCompra({
    required CompraDetalle detalle,
    required bool anular,
    required String titulo,
    required String etiquetaConfirmar,
  }) async {
    final c = detalle.compra;
    List<AporteInversor> vigentes = const [];
    if (c.modoLiquidacion == 'inversores') {
      try {
        final json = await _service.aportesCompra(widget.idCompra);
        vigentes = AportesResumen.fromJson(json).aportesVigentes;
      } catch (e) {
        if (!mounted) return;
        _snack(_mensajeDe(e), error: true);
        return;
      }
    }

    if (!mounted) return;
    final r = await showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _DialogoRevertirCompra(
        titulo: titulo,
        etiquetaConfirmar: etiquetaConfirmar,
        compra: c,
        anular: anular,
        aportesVigentes: vigentes,
        tieneRecepciones: detalle.tieneRecepciones,
        cantidadRecepciones: detalle.recepciones.length,
        accion: (motivo) async {
          for (final a in vigentes) {
            await _service.devolverAporte(idAporte: a.id, motivo: motivo);
          }
          if (anular) {
            return _service.anular(widget.idCompra, motivo);
          }
          return _service.cancelar(widget.idCompra, motivo);
        },
      ),
    );
    if (r == null || !mounted) return;

    if (r['duplicada'] == true) {
      _snack(
        anular
            ? 'La compra ya estaba anulada.'
            : 'La compra ya estaba cancelada.',
      );
    } else if (anular) {
      final devueltoFondo = (r['devuelto'] as num?)?.toDouble() ?? 0;
      final nAportes = vigentes.length;
      final partes = <String>['Compra anulada'];
      if (nAportes > 0) {
        partes.add(
          '$nAportes aporte${nAportes == 1 ? '' : 's'} '
          'devuelto${nAportes == 1 ? '' : 's'} a su origen',
        );
      }
      if (devueltoFondo > 0) {
        partes.add(
          '${formatearImporteMoneda(devueltoFondo, c.monedaTotal)} volvió al fondo',
        );
      }
      _snack('${partes.join(': ')}.');
    } else {
      final nAportes = vigentes.length;
      _snack(
        nAportes > 0
            ? 'Compra cancelada: $nAportes aporte'
                  '${nAportes == 1 ? '' : 's'} '
                  'devuelto${nAportes == 1 ? '' : 's'} a su origen.'
            : 'Compra cancelada.',
      );
    }
    await _cargar();
  }

  // ==========================================================================
  // Tutorial guiado
  // ==========================================================================

  /// Recorrido del detalle: qué significa cada bloque y en qué orden se lee.
  List<PasoTutorialCompra> _pasosTutorial() {
    return [
      PasoTutorialCompra(
        clave: _claveCabecera,
        titulo: 'La compra y su estado',
        icono: Icons.receipt_long_outlined,
        texto:
            'Arriba está el documento: número, proveedor, factura y estado. El '
            'estado avanza solo al reservar, pagar y recepcionar. Mientras diga '
            '«Creada» todavía puedes editarla.',
      ),
      PasoTutorialCompra(
        clave: _claveLineasDetalle,
        titulo: 'Productos y costo real',
        icono: Icons.list_alt,
        texto:
            'Cada producto muestra el costo real (factura + adicionales). El '
            'desglose de costos adicionales se abre en la fila del producto.',
      ),
      PasoTutorialCompra(
        clave: _claveCifras,
        titulo: 'Las cuatro cifras',
        icono: Icons.summarize_outlined,
        texto:
            'Mercancía es lo de factura. Costos adicionales es lo que costó '
            'traerlos. Financiado es lo del fondo. El aterrizado del documento '
            'es mercancía + adicionales. Nunca se suman entre sí.',
      ),
      if (((_detalle?.compra.tasaFactura ?? 1) - 1).abs() > 0.0000001)
        PasoTutorialCompra(
          clave: _claveTasa,
          titulo: 'La tasa de la factura',
          icono: Icons.currency_exchange,
          texto:
              'Cuántas unidades de la moneda de la factura equivalen a 1 USD. '
              'En monedas distintas de USD queda visible y congelada en esta '
              'compra.',
        ),
      PasoTutorialCompra(
        clave: _claveCostoAterrizado,
        titulo: 'Costo aterrizado',
        icono: Icons.calculate_outlined,
        texto:
            'Costo de los productos ya recibidos, con los adicionales '
            'incluidos. Solo aparece cuando hay recepción vinculada.',
      ),
      PasoTutorialCompra(
        clave: _claveRecepciones,
        titulo: 'Recepciones',
        icono: Icons.inventory_2_outlined,
        texto:
            'Cada recepción con su operación, fecha y valor recibido. Aquí ves '
            'qué entró y cuándo; la operación completa está en Recepción.',
      ),
    ];
  }

  void _abrirTutorial() {
    _cerrarAvisoTutorial();
    if (!mounted) return;
    mostrarTutorialCompra(context, pasos: _pasosTutorial());
  }

  void _mostrarAvisoTutorial() {
    if (_avisoTutorialAbierto) return;
    _avisoTutorialMostrado = true;
    final aviso = insertarAvisoTutorial(
      context,
      ancla: _claveBotonTutorialDetalle,
      alAceptar: () async => _abrirTutorial(),
      alCerrar: _alCerrarAvisoPorUsuario,
    );
    if (aviso == null) return;
    _avisoTutorial = aviso;
    setState(() => _avisoTutorialAbierto = true);
  }

  /// La burbuja ya se retiró sola: aquí solo se sincroniza el estado.
  void _alCerrarAvisoPorUsuario() {
    _avisoTutorial = null;
    if (!mounted || !_avisoTutorialAbierto) return;
    setState(() => _avisoTutorialAbierto = false);
  }

  /// Retirada programática; idempotente vía `AvisoTutorial.cerrar`.
  void _cerrarAvisoTutorial() {
    final aviso = _avisoTutorial;
    _avisoTutorial = null;
    if (aviso == null || aviso.cerrada) return;
    aviso.cerrar();
    if (mounted && _avisoTutorialAbierto) {
      setState(() => _avisoTutorialAbierto = false);
    }
  }

  /// Con el detalle ya cargado, se cuelga la burbuja una sola vez.
  void _avisarUnaVez() {
    if (_avisoTutorialMostrado) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _avisoTutorialMostrado) return;
      if (_claveBotonTutorialDetalle.currentContext == null) return;
      _mostrarAvisoTutorial();
    });
  }

  // ==========================================================================
  // Build
  // ==========================================================================

  @override
  Widget build(BuildContext context) {
    final detalle = _detalle;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        // Con `drawer` el AppBar muestra hamburguesa y se pierde la vuelta.
        leading: const BackButton(color: Colors.white),
        title: Text(
          detalle == null ? 'Compra' : 'Compra #${detalle.numeroCompra}',
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w600,
          ),
        ),
        backgroundColor: AppColors.primary,
        iconTheme: const IconThemeData(color: Colors.white),
        actions: [
          const EndDrawerButton(),
          IconButton(
            key: _claveBotonTutorialDetalle,
            icon: const Icon(Icons.school_outlined),
            tooltip: 'Tutorial de esta pantalla',
            onPressed: () {
              if (_avisoTutorialAbierto) {
                _cerrarAvisoTutorial();
              } else {
                _mostrarAvisoTutorial();
              }
            },
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Actualizar',
            onPressed: _cargando ? null : _cargar,
          ),
        ],
      ),
      endDrawer: const AdminDrawer(),
      body: _cuerpo(detalle),
    );
  }

  Widget _cuerpo(CompraDetalle? detalle) {
    if (_cargando) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null || detalle == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 56, color: Colors.red[300]),
              const SizedBox(height: 12),
              const Text(
                'No se pudo cargar la compra',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Text(
                _error ?? '',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 13,
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: _cargar,
                icon: const Icon(Icons.refresh),
                label: const Text('Reintentar'),
              ),
            ],
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final tamano = comprasTamanoDe(constraints.maxWidth);
        final acciones = _accionesDisponibles(detalle);
        final conLateral =
            constraints.maxWidth >= comprasAnchoExpandido &&
            acciones.isNotEmpty;

        final principal = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _panelCabecera(detalle),
            _panelLineas(detalle, tamano),
            const SizedBox(height: 12),
            _panelTotales(detalle),
            _panelAportes(detalle),
            _panelAjustesPendientes(detalle),
            KeyedSubtree(
              key: _claveRecepciones,
              child: _panelRecepciones(detalle),
            ),
            _panelHistorial(detalle),
            const SizedBox(height: 16),
          ],
        );

        // Columna derecha fija en viewport: las acciones siguen visibles al
        // revisar. En angosto van arriba del contenido.
        if (!conLateral) {
          return SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (acciones.isNotEmpty) ...[
                  _cardAcciones(detalle, acciones, lateral: false),
                  const SizedBox(height: 12),
                ],
                principal,
              ],
            ),
          );
        }

        final alto = constraints.maxHeight;
        return Padding(
          padding: const EdgeInsets.all(16),
          child: SizedBox(
            height: alto.isFinite ? alto - 32 : null,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: SingleChildScrollView(child: principal)),
                const SizedBox(width: 16),
                SizedBox(
                  width: 300,
                  child: SingleChildScrollView(
                    child: _cardAcciones(detalle, acciones, lateral: true),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Solo avisos informativos; las acciones de crédito van en Acciones.
  Widget _avisoCredito(Compra c) {
    final hay = _saldoProveedor > 0;
    if (!hay && !c.cierreCredito) return const SizedBox.shrink();
    final moneda = c.monedaTotal.isEmpty ? '' : ' ${c.monedaTotal}';
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (hay)
            Text(
              'Este proveedor tiene ${_saldoProveedor.toStringAsFixed(2)}$moneda a favor.',
              style: const TextStyle(color: AppColors.textPrimary),
            ),
          if (c.cierreCredito)
            const Text(
              'Esta compra quedó cerrada con crédito del proveedor: lo que falta no va a llegar.',
            ),
        ],
      ),
    );
  }

  Future<void> _recepcionar(Compra c) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => InventoryReceptionScreen(idCompraInicial: c.id),
      ),
    );
    if (!mounted) return;
    await _cargar();
  }

  Future<void> _declararCredito(Compra c) async {
    final detalle = _detalle;
    if (detalle == null) return;

    List<LineaPendiente> lineas;
    try {
      lineas = await _service.pendiente(c.id);
    } catch (e) {
      if (!mounted) return;
      _snack(_mensajeDe(e), error: true);
      return;
    }
    final pendientes = lineas.where((l) => l.tienePendiente).toList();
    if (pendientes.isEmpty) {
      _snack(
        'No queda mercadería pendiente: no hay crédito que declarar.',
        error: true,
      );
      return;
    }

    var valorRecibido = 0.0;
    final rawRecibido = _costoResumen?['valor_recibido'];
    if (rawRecibido is num) {
      valorRecibido = rawRecibido.toDouble();
    } else {
      for (final r in detalle.recepciones) {
        valorRecibido +=
            ((r['valor_recibido'] ?? r['monto_valorizado']) as num?)
                ?.toDouble() ??
            0;
      }
    }
    final montoCredito = redondear2(c.totalFinanciado - valorRecibido);
    if (montoCredito <= 0) {
      _snack('Lo recibido ya cubre lo pagado: no hay crédito.', error: true);
      return;
    }

    if (!mounted) return;
    final confirmar = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Declarar crédito del faltante'),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Lo que no llegó queda como crédito a favor con el '
                  'proveedor. No se esperan más recepciones de esta compra.',
                  style: TextStyle(fontSize: 13, height: 1.35),
                ),
                const SizedBox(height: 12),
                avisoCompras(
                  'Pendiente de recibir',
                  icono: Icons.inventory_2_outlined,
                  color: AppColors.warning,
                ),
                const SizedBox(height: 8),
                for (final l in pendientes)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            (l.producto.trim().isEmpty)
                                ? 'Producto #${l.idProducto}'
                                : l.producto,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${formatearCantidad(l.pendiente)} u · '
                          '${formatearImporteMoneda(l.valorPendiente, c.monedaTotal)}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppColors.textSecondary,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                const Divider(height: 20),
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Crédito que quedará a favor',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Text(
                      formatearImporteMoneda(montoCredito, c.monedaTotal),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: AppColors.primary,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                textoMetaCompras(
                  'Pagado ${formatearImporteMoneda(c.totalFinanciado, c.monedaTotal)} − '
                  'recibido ${formatearImporteMoneda(valorRecibido, c.monedaTotal)}.',
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.primary),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Confirmar crédito'),
          ),
        ],
      ),
    );
    if (confirmar != true || !mounted) return;

    try {
      final resp = await _service.declararCreditoProveedor(c.id);
      if (!mounted) return;
      final monto = resp['monto'];
      _snack(
        resp['duplicada'] == true
            ? 'El crédito ya estaba declarado.'
            : 'Crédito declarado: '
                  '${monto ?? formatearImporte(montoCredito)} ${c.monedaTotal}.',
      );
      await _cargar();
    } catch (e) {
      if (!mounted) return;
      _snack(_mensajeDe(e), error: true);
    }
  }

  Future<void> _usarCredito(Compra c) async {
    final monto = _saldoProveedor < c.totalFinanciado
        ? _saldoProveedor
        : c.totalFinanciado;
    try {
      await _service.usarCreditoProveedor(
        c.id,
        double.parse(monto.toStringAsFixed(2)),
      );
      if (!mounted) return;
      await _cargar();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(_mensajeDe(e))));
    }
  }

  // ==========================================================================
  // Cabecera
  // ==========================================================================

  Widget _panelCabecera(CompraDetalle detalle) {
    final c = detalle.compra;
    final factura = (c.numeroFactura ?? '').trim();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: KeyedSubtree(
        key: _claveCabecera,
        child: panelCompras(
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'Compra #${c.numeroCompra}',
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
                chipEstadoCompra(c.estado),
                pastillaCompras(
                  'Liquidación: ${CompraModoLiquidacion.etiquetaDe(c.modoLiquidacion).toUpperCase()}',
                  icono: Icons.account_balance,
                  color: AppColors.primary,
                ),
                pastillaCompras(
                  'Pago: ${c.politicaPagoLegible}',
                  icono: Icons.schedule,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 24,
              runSpacing: 8,
              children: [
                _datoCabecera(
                  'Proveedor',
                  detalle.proveedorNombre.isEmpty
                      ? '#${c.idProveedor}'
                      : detalle.proveedorNombre,
                ),
                _datoCabecera(
                  'Factura',
                  factura.isEmpty ? 'Sin número' : factura,
                ),
                _datoCabecera('Fecha factura', formatearFecha(c.fechaFactura)),
                _datoCabecera(
                  'Moneda',
                  c.monedaTotal.isEmpty ? '—' : c.monedaTotal,
                ),
                _datoCabecera('Creada', formatearFechaHora(c.createdAt)),
              ],
            ),
            _avisoCredito(c),
            if ((c.tasaFactura - 1).abs() > 0.0000001) ...[
              const SizedBox(height: 12),
              KeyedSubtree(key: _claveTasa, child: _chipTasa(c)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _datoCabecera(String etiqueta, String valor) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          etiqueta,
          style: const TextStyle(fontSize: 11, color: AppColors.textSecondary),
        ),
        const SizedBox(height: 2),
        Text(
          valor,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }

  /// Chip de tasa visible (el doc prohíbe esconderla en un `ExpansionTile`).
  Widget _chipTasa(Compra c) {
    final registrada = c.updatedAt ?? c.createdAt;
    final autor = (c.createdBy ?? '').trim();
    final autorCorto = autor.length > 8 ? autor.substring(0, 8) : autor;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.surfaceVariant,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const Icon(
            Icons.currency_exchange,
            size: 16,
            color: AppColors.primary,
          ),
          Text(
            'Tasa factura: ${formatearCantidad(c.tasaFactura)}',
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          Text(
            'registrada el ${formatearFechaHora(registrada)}',
            style: const TextStyle(
              fontSize: 11,
              color: AppColors.textSecondary,
            ),
          ),
          if (autorCorto.isNotEmpty)
            Tooltip(
              message: autor,
              child: Text(
                'usuario $autorCorto…',
                style: const TextStyle(
                  fontSize: 11,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ==========================================================================
  // Totales
  // ==========================================================================

  Widget _panelTotales(CompraDetalle detalle) {
    final c = detalle.compra;
    final totales = TotalesCompra.de(c);
    final resumen = _costoResumen;
    final vinculos = (resumen?['vinculos'] as List?) ?? const [];
    final tieneRecibido = resumen != null && vinculos.isNotEmpty;
    final totalRecibido = tieneRecibido
        ? (resumen['total_aterrizado'] is num
              ? (resumen['total_aterrizado'] as num).toDouble()
              : double.tryParse('${resumen['total_aterrizado']}') ?? 0.0)
        : null;
    final moneda = c.monedaTotal;

    return KeyedSubtree(
      key: _claveCifras,
      child: KeyedSubtree(
        key: _claveCostoAterrizado,
        child: panelCompras(
          children: [
            tituloSeccionCompras(
              tieneRecibido
                  ? 'Costo aterrizado (recibido)'
                  : 'Costo de la compra',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  pastillaCompras(
                    moneda.isEmpty ? '—' : moneda,
                    denso: true,
                    icono: Icons.payments_outlined,
                  ),
                  botonAyuda(
                    tieneRecibido ? ayudaCostoAterrizado : ayudaCifrasCompra,
                    tamano: 16,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: AppColors.primary.withValues(alpha: 0.2),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          tieneRecibido
                              ? 'Total aterrizado de lo recibido'
                              : 'Costo inicial de la factura (sin recepciones)',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textSecondary,
                          ),
                        ),
                        if (tieneRecibido)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: textoMetaCompras(
                              '${vinculos.length} recepción(es) vinculada(s)',
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    formatearImporteMoneda(
                      tieneRecibido ? totalRecibido! : totales.aterrizado,
                      moneda,
                    ),
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: AppColors.primary,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Theme(
              data: Theme.of(
                context,
              ).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(top: 8),
                title: const Text(
                  'Ver detalle: factura inicial vs. aterrizado recibido',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.primary,
                  ),
                ),
                children: [
                  // 1. Costo inicial de la factura y sus costos adicionales
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.background.withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          '1. Costo inicial de la factura y sus costos adicionales',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 8),
                        bloqueTotalesCompra(
                          totales: totales,
                          moneda: moneda,
                          apilado: true,
                          helperAterrizado:
                              'Mercancía + costos adicionales declarados en la compra.',
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          'Los cuatro importes son cifras distintas: no se suman entre sí.',
                          style: TextStyle(
                            fontSize: 11,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  // 2. Costo aterrizado de lo recibido
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.background.withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          '2. Costo aterrizado de lo recibido',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 8),
                        if (tieneRecibido)
                          _detalleCostoAterrizado(detalle)
                        else
                          textoMetaCompras(
                            'Todavía no hay recepciones vinculadas a esta compra.',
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
    );
  }

  // ==========================================================================
  // Aportes de inversores (fase 7)
  // ==========================================================================

  /// Panel de aportes. Solo se monta con `modo_liquidacion = 'inversores'`: en
  /// modo fondo el total lo paga el fondo y no hay nada que cubrir.
  ///
  /// El panel relee sus cifras con `fn_fdi_compra_aportes` y avisa por
  /// [CompraAportesPanel.onCambio] cuando registra un aporte, lo devuelve o
  /// paga la compra; aquí solo se recarga el detalle, igual que en el resto de
  /// acciones.
  Widget _panelAportes(CompraDetalle detalle) {
    final c = detalle.compra;
    if (c.modoLiquidacion != 'inversores') return const SizedBox.shrink();
    return CompraAportesPanel(
      idCompra: c.id,
      moneda: c.monedaTotal,
      estado: c.estado,
      modoLiquidacion: c.modoLiquidacion,
      idTienda: c.idTienda,
      onCambio: () => _cargar(),
    );
  }

  // ==========================================================================
  // Costo aterrizado (fase 6)
  // ==========================================================================

  /// Cifras que manda el servidor (`fn_fdi_compra_costo_resumen`): valor de
  /// factura vinculado, cargo de importadora con su desvío frente al % pactado,
  /// ajustes globales aplicados y pendientes, y el costo aterrizado por línea.
  /// Es solo lectura: el módulo muestra el desvío, no lo corrige.
  /// Aterriza a mano el cargo de un vínculo que quedó sin costo (por ejemplo,
  /// porque la recepción se registró sin compra y se vinculó después). Es la
  /// misma RPC que usa la recepción; idempotente por vínculo.
  Future<void> _aterrizarVinculo(int idCompraRecepcion) async {
    try {
      final r = await _service.repartirAterrizaje(idCompraRecepcion);
      final status = r['status']?.toString() ?? '?';
      _snack(
        status == 'ok'
            ? 'Cargo aterrizado en la recepción.'
            : 'No se aterrizó: $status',
        error: status != 'ok',
      );
      await _cargar();
    } catch (e) {
      _snack('No se pudo aterrizar el cargo: $e', error: true);
    }
  }

  /// Un vínculo necesita aterrizaje si todavía no tiene filas de costo y hay
  /// algo que repartir: el cargo declarado (cuando su origen capitaliza) o
  /// ajustes globales pendientes. Antes solo miraba el cargo, así que un
  /// flete sin cargo de importadora no se podía aterrizar desde aquí.
  bool _puedeAterrizar(Map<String, dynamic> vinculo) {
    final filas = num.tryParse('${vinculo['filas_costo']}') ?? 0;
    final cargo = num.tryParse('${vinculo['monto_importadora']}') ?? 0;
    final origen = '${vinculo['origen_pago'] ?? ''}';
    final estado = num.tryParse('${vinculo['estado_operacion']}');
    // Una recepción cancelada (3) o devuelta (4) no se vuelve a aterrizar.
    if (estado != null && (estado == 3 || estado == 4)) return false;
    if (filas > 0) return false;
    final porAsignar =
        num.tryParse('${_costoResumen?['ajustes_por_asignar']}') ?? 0;
    if (porAsignar > 0.005) return true;
    // Sin cargo no hay nada que capitalizar por el vínculo; el origen solo
    // decide cuando de verdad hay un cargo (ver 18).
    if (cargo <= 0) return false;
    return origen == 'wallet_importadora' || origen == 'externo';
  }

  // ==========================================================================
  // Costos adicionales de la factura después del pago
  // ==========================================================================

  /// Agrega un costo adicional de la factura. Entra en el total financiado y
  /// se cubre en el mismo acto: aportes de inversores o una fuente del fondo.
  Future<void> _agregarAjuste() async {
    final detalle = _detalle;
    if (detalle == null) return;
    if (detalle.compra.cierreCredito) {
      _snack(
        'Esta compra cerró con crédito del proveedor: no se pueden agregar '
        'costos adicionales.',
        error: true,
      );
      return;
    }
    List<Map<String, dynamic>> tipos;
    try {
      tipos = await FinancialService().getCostTypes(
        idTienda: detalle.compra.idTienda,
      );
    } catch (e) {
      _snack('No se pudieron cargar los tipos de costo: $e', error: true);
      return;
    }
    final modoInversores = detalle.compra.modoLiquidacion == 'inversores';
    List<Map<String, dynamic>> inversores = const [];
    if (modoInversores) {
      try {
        final todos = await FondoInversionService().listInversores(
          detalle.compra.idTienda,
        );
        inversores = todos.where((i) => i['activo'] != false).toList();
      } catch (e) {
        _snack('No se pudieron cargar los inversores: $e', error: true);
        return;
      }
      if (inversores.isEmpty) {
        _snack(
          'No hay inversores activos para indicar quién pagó este costo.',
          error: true,
        );
        return;
      }
    }
    if (!mounted) return;
    final cantidadTotal = detalle.lineas.fold<double>(
      0,
      (suma, linea) => suma + linea.cantidad,
    );
    final datos = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _DialogoAjusteCompra(
        tipos: tipos,
        moneda: detalle.compra.monedaTotal,
        inversores: inversores,
        modoInversores: modoInversores,
        totalMercancia: detalle.compra.totalMercancia,
        cantidadTotal: cantidadTotal,
      ),
    );
    if (datos == null || !mounted) return;

    List<Map<String, dynamic>>? fuentes;
    if (!modoInversores) {
      final monto = (datos['monto'] as num).toDouble();
      final moneda = detalle.compra.monedaTotal;
      try {
        final disponibles = (await _service.disponible(detalle.compra.idTienda))
            .where((f) => f.moneda == moneda && f.disponible >= monto)
            .toList();
        if (!mounted) return;
        if (disponibles.isEmpty) {
          _snack(
            'No hay fuente en $moneda con '
            '${formatearImporteMoneda(monto, moneda)} disponible.',
            error: true,
          );
          return;
        }
        final elegida = await showDialog<DisponibleFondo>(
          context: context,
          builder: (_) => _DialogoFuenteAjuste(
            ajuste: CompraAjuste(valor: monto, montoCapitalizado: monto),
            fuentes: disponibles,
          ),
        );
        if (elegida == null || !mounted) return;
        fuentes = [
          {
            'id_cuenta': elegida.idCuenta,
            'id_medio_pago': elegida.idMedioPago,
            'moneda': elegida.moneda,
            'monto': monto,
            'tasa': 1,
          },
        ];
      } catch (e) {
        _snack('No se pudieron cargar las fuentes del fondo: $e', error: true);
        return;
      }
    }

    try {
      await _service.agregarAjuste(
        idCompra: widget.idCompra,
        idTipoCosto: datos['id_tipo_costo'] as int,
        base: datos['base'] as String,
        valor: datos['valor'] as double,
        aportes: modoInversores
            ? (datos['aportes'] as List).cast<Map<String, dynamic>>()
            : null,
        fuentes: fuentes,
      );
      _snack('Costo adicional agregado a la factura.');
      await _cargar();
    } catch (e) {
      _snack('No se pudo agregar el costo: $e', error: true);
    }
  }

  /// Financia el ajuste con una fuente del fondo en la moneda de la compra.
  /// (El diálogo no convierte monedas: elige una fuente de la misma moneda.)
  Future<void> _financiarAjuste(CompraAjuste ajuste) async {
    final detalle = _detalle;
    if (detalle == null || ajuste.id == null) return;
    final moneda = detalle.compra.monedaTotal;
    if (detalle.compra.modoLiquidacion == 'inversores') {
      if (ajuste.idInversor == null) {
        _snack(
          'Este costo no dice qué inversor lo aportó. No se puede financiar.',
          error: true,
        );
        return;
      }
      try {
        final r = await _service.financiarAjuste(
          idAjuste: ajuste.id!,
          fuentes: const [],
        );
        _snack(
          r['duplicada'] == true
              ? 'El ajuste ya estaba financiado.'
              : 'Aporte registrado y costo repartido en lo recibido.',
        );
        await _cargar();
      } catch (e) {
        _snack('No se pudo financiar el ajuste: $e', error: true);
      }
      return;
    }
    try {
      final todos = await _service.disponible(detalle.compra.idTienda);
      final cuentasInversor = ajuste.idInversor == null
          ? null
          : (await FondoInversionService().listCuentas(
                  detalle.compra.idTienda,
                  idInversor: ajuste.idInversor,
                  soloActivas: true,
                ))
                .map((c) => c.id)
                .toSet();
      final fuentes = todos
          .where(
            (f) =>
                f.moneda == moneda &&
                f.disponible >= ajuste.montoCapitalizado &&
                (cuentasInversor == null || cuentasInversor.contains(f.idCuenta)),
          )
          .toList();
      if (!mounted) return;
      if (fuentes.isEmpty) {
        _snack(
          'No hay fuente en $moneda con '
          '${formatearImporteMoneda(ajuste.montoCapitalizado, moneda)} '
          'disponible.',
          error: true,
        );
        return;
      }
      final elegida = await showDialog<DisponibleFondo>(
        context: context,
        builder: (_) => _DialogoFuenteAjuste(ajuste: ajuste, fuentes: fuentes),
      );
      if (elegida == null || !mounted) return;
      final r = await _service.financiarAjuste(
        idAjuste: ajuste.id!,
        fuentes: [
          {
            'id_cuenta': elegida.idCuenta,
            'id_medio_pago': elegida.idMedioPago,
            'moneda': elegida.moneda,
            'monto': ajuste.montoCapitalizado,
            'tasa': 1,
          },
        ],
      );
      _snack(
        r['duplicada'] == true
            ? 'El ajuste ya estaba financiado.'
            : 'Ajuste financiado y repartido en lo recibido.',
      );
      await _cargar();
    } catch (e) {
      _snack('No se pudo financiar el ajuste: $e', error: true);
    }
  }

  Widget _detalleCostoAterrizado(CompraDetalle detalle) {
    final resumen = _costoResumen;
    if (resumen == null) return const SizedBox.shrink();
    final moneda = detalle.compra.monedaTotal;

    num numero(String clave) {
      final v = resumen[clave];
      if (v is num) return v;
      return num.tryParse('$v') ?? 0;
    }

    num? opcional(String clave) {
      final v = resumen[clave];
      if (v == null) return null;
      if (v is num) return v;
      return num.tryParse('$v');
    }

    final lineas = (resumen['lineas'] as List?) ?? const [];
    final vinculos = (resumen['vinculos'] as List?) ?? const [];
    final pctDecl = opcional('pct_importadora_declarado');
    final pctEf = opcional('pct_importadora_efectivo');
    final desvio = opcional('desvio_importadora');
    final ajustes = numero('ajustes_globales');

    // Agrega los costos adicionales reales de las líneas recibidas por concepto
    // (Transporte, Aduana, Importadora, etc.) en lugar de agrupar todo bajo
    // «Cargo de importadora».
    final costosPorConcepto = <String, double>{};
    for (final raw in lineas) {
      if (raw is! Map) continue;
      for (final c in (raw['conceptos'] as List?) ?? const []) {
        if (c is! Map) continue;
        final den = (c['denominacion']?.toString() ?? '').trim();
        final nombre = den.isEmpty ? 'Costo adicional' : den;
        final monto = (c['monto'] as num?)?.toDouble() ?? 0;
        if (monto == 0) continue;
        costosPorConcepto[nombre] = redondear2(
          (costosPorConcepto[nombre] ?? 0) + monto,
        );
      }
    }

    Widget fila(
      String etiqueta,
      String valor, {
      bool destacada = false,
      Color? color,
    }) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            Expanded(
              child: Text(
                etiqueta,
                style: const TextStyle(
                  fontSize: 13,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
            Text(
              valor,
              style: TextStyle(
                fontSize: destacada ? 18 : 14,
                fontWeight: destacada ? FontWeight.w700 : FontWeight.w600,
                color: color ?? AppColors.textPrimary,
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        textoMetaCompras(
          'Costo de los productos ya recibidos. Los costos adicionales van '
          'incluidos aquí y en el desglose de cada producto.',
        ),
        const SizedBox(height: 8),
        fila(
          'Valor recibido',
          formatearImporteMoneda(numero('valor_vinculado'), moneda),
        ),
        if (costosPorConcepto.isNotEmpty) ...[
          for (final entry in costosPorConcepto.entries)
            fila(entry.key, formatearImporteMoneda(entry.value, moneda)),
        ] else if (numero('cargo_importadora') > 0)
          fila(
            'Costos adicionales',
            formatearImporteMoneda(numero('cargo_importadora'), moneda),
          ),
        if (numero('reembolso_importadora') > 0) ...[
          fila(
            'Cargo bruto',
            formatearImporteMoneda(numero('cargo_bruto_importadora'), moneda),
          ),
          fila(
            'Devolución',
            formatearImporteMoneda(numero('reembolso_importadora'), moneda),
          ),
        ],
        if (pctDecl != null)
          textoMetaCompras(
            'Importadora: declarado ${formatearCantidad(pctDecl)} % · '
            'efectivo ${pctEf == null ? '—' : '${formatearCantidad(pctEf)} %'}',
          ),
        if (desvio != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: avisoCompras(
              desvio == 0
                  ? 'Desvío de importadora: el cargo coincide con lo declarado.'
                  : 'Desvío de importadora: ${desvio > 0 ? '+' : ''}'
                        '${formatearImporteMoneda(desvio, moneda)} '
                        '(${desvio < 0 ? 'el cargo quedó por debajo de lo pactado' : 'el cargo superó lo pactado'}). '
                        'No se corrige solo: decida si reembolsa o ajusta el %.',
              color: desvio == 0 ? AppColors.success : AppColors.warning,
              icono: desvio == 0
                  ? Icons.check_circle_outline
                  : Icons.warning_amber_rounded,
            ),
          ),
        if (ajustes > 0) ...[
          if (numero('ajustes_por_asignar') > 0.005) ...[
            fila('Costos adicionales', formatearImporteMoneda(ajustes, moneda)),
            fila(
              'Aplicado (${formatearCantidad(numero('pct_recibido') * 100)} % recibido)',
              formatearImporteMoneda(numero('ajustes_aplicados'), moneda),
            ),
            fila(
              'Por asignar',
              formatearImporteMoneda(numero('ajustes_por_asignar'), moneda),
            ),
          ] else
            fila(
              'Costos adicionales aplicados',
              formatearImporteMoneda(numero('ajustes_aplicados'), moneda),
            ),
        ],
        const Divider(height: 20),
        fila(
          'Total aterrizado',
          formatearImporteMoneda(numero('total_aterrizado'), moneda),
          destacada: true,
        ),
        if (lineas.isNotEmpty) ...[
          const SizedBox(height: 8),
          textoMetaCompras(
            'El costo real por producto está en la lista de arriba. '
            'Aquí solo el resumen de recepción (${lineas.length} línea(s) '
            'recibida(s)).',
          ),
        ],
        if (vinculos.isNotEmpty) ...[
          const SizedBox(height: 10),
          textoMetaCompras('Recepciones vinculadas (${vinculos.length})'),
          for (final v in vinculos)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Recepción #${v['id_operacion']} · base '
                      '${formatearImporteMoneda(num.tryParse('${v['base_importadora']}') ?? 0, moneda)}'
                      ' · cargo '
                      '${formatearImporteMoneda(num.tryParse('${v['monto_importadora']}') ?? 0, moneda)}',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                  if ((num.tryParse('${v['filas_revertidas']}') ?? 0) > 0)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Tooltip(
                        message:
                            'Costo revertido: la recepción se canceló o devolvió',
                        child: Icon(
                          Icons.undo,
                          size: 16,
                          color: AppColors.warning,
                        ),
                      ),
                    ),
                  if (_puedeAterrizar(v))
                    TextButton(
                      onPressed: () => _aterrizarVinculo(
                        (v['id_compra_recepcion'] as num).toInt(),
                      ),
                      child: const Text('Aterrizar cargo'),
                    ),
                ],
              ),
            ),
        ],
      ],
    );
  }

  // ==========================================================================
  // Líneas
  // ==========================================================================

  /// Costo real por producto desde el resumen de recepción (si ya hay vínculo).
  Map<int, _CostoRealProducto> _costosRealesPorProducto() {
    final map = <int, _CostoRealProducto>{};
    for (final raw in (_costoResumen?['lineas'] as List?) ?? const []) {
      if (raw is! Map) continue;
      final m = Map<String, dynamic>.from(raw);
      final id = (m['id_producto'] as num?)?.toInt();
      if (id == null) continue;
      final actual = _CostoRealProducto.fromResumen(m);
      final prev = map[id];
      // Si hubo varias recepciones del mismo producto, queda la última.
      if (prev == null || actual.tieneAterrizado) map[id] = actual;
    }
    return map;
  }

  /// Costo real de una línea: aterrizado de recepción si existe; si no,
  /// factura + parte proporcional de los costos adicionales del documento.
  /// Los conceptos individuales solo se ven en «Ver desglose».
  _CostoRealProducto _costoRealDe(CompraLinea l, Compra c) {
    final deRecepcion = _costosRealesPorProducto()[l.idProducto];
    if (deRecepcion != null && deRecepcion.tieneAterrizado) {
      return deRecepcion;
    }
    final factura = l.costoUnitario;
    final conceptos = <(String, double)>[];
    var adicionalesUnit = 0.0;
    if (c.totalMercancia > 0.009 && l.cantidad > 0) {
      final share = l.costoLinea / c.totalMercancia;
      final ajustes = _detalle?.ajustes ?? const <CompraAjuste>[];
      for (final a in ajustes) {
        if (!a.afectaInventario || a.montoCapitalizado.abs() < 0.0005) {
          continue;
        }
        final parteLinea = a.montoCapitalizado * share;
        if (parteLinea.abs() < 0.0005) continue;
        conceptos.add((a.baseLegible, parteLinea));
        adicionalesUnit += parteLinea / l.cantidad;
      }
      if (adicionalesUnit.abs() < 0.0005 && c.totalAjustes > 0.009) {
        adicionalesUnit = (c.totalAjustes * share) / l.cantidad;
      }
    }
    return _CostoRealProducto(
      facturaUnit: factura,
      adicionalesUnit: adicionalesUnit,
      aterrizadoUnit: factura + adicionalesUnit,
      conceptos: conceptos,
      desdeRecepcion: false,
    );
  }

  Widget _panelLineas(CompraDetalle detalle, ComprasTamano tamano) {
    final c = detalle.compra;
    final compacto = tamano == ComprasTamano.compacto;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: KeyedSubtree(
        key: _claveLineasDetalle,
        child: panelCompras(
          children: [
            tituloSeccionCompras(
              'Productos',
              trailing: pastillaCompras(
                '${detalle.lineas.length} '
                '${detalle.lineas.length == 1 ? 'producto' : 'productos'}',
                denso: true,
              ),
            ),
            if (detalle.lineas.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: textoMetaCompras('La compra no tiene productos.'),
              )
            else if (compacto)
              for (final l in detalle.lineas) _lineaTarjeta(detalle, l, c)
            else ...[
              const Padding(
                padding: EdgeInsets.fromLTRB(14, 0, 14, 8),
                child: Row(
                  children: [
                    Expanded(
                      flex: 5,
                      child: Text('Producto', style: _estiloCabeceraDetalle),
                    ),
                    SizedBox(
                      width: 130,
                      child: Text(
                        'Cantidad',
                        textAlign: TextAlign.right,
                        style: _estiloCabeceraDetalle,
                      ),
                    ),
                    SizedBox(
                      width: 175,
                      child: Text(
                        'Costo real /u',
                        textAlign: TextAlign.right,
                        style: _estiloCabeceraDetalle,
                      ),
                    ),
                    SizedBox(
                      width: 185,
                      child: Text(
                        'Costo real',
                        textAlign: TextAlign.right,
                        style: _estiloCabeceraDetalle,
                      ),
                    ),
                  ],
                ),
              ),
              for (final l in detalle.lineas) _lineaFila(detalle, l, c),
            ],
            const SizedBox(height: 6),
            textoMetaCompras(
              'Costo real = factura + costos adicionales'
              '${_costoResumen != null ? ' (y aterrizaje de recepción si aplica)' : ''}. '
              'Abre el desglose en cada producto si lo necesitas.',
            ),
          ],
        ),
      ),
    );
  }

  /// «Isotanque: X» bajo el producto. Solo lo llevan las líneas de combustible;
  /// el resto de líneas no muestran nada.
  Widget? _textoIsotanque(CompraLinea l) {
    final isotanque = normalizarIsotanque(l.isotanque);
    if (isotanque == null) return null;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(
        'Isotanque: $isotanque',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          color: AppColors.primary,
        ),
      ),
    );
  }

  Widget _desgloseCosto(CompraLinea l, _CostoRealProducto costo) {
    final tieneExtra =
        costo.adicionalesUnit.abs() > 0.0005 || costo.conceptos.isNotEmpty;
    if (!tieneExtra && !costo.desdeRecepcion) {
      return const SizedBox.shrink();
    }
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 4),
        dense: true,
        visualDensity: VisualDensity.compact,
        title: Text(
          costo.conceptos.isEmpty
              ? 'Ver desglose'
              : 'Ver desglose (${costo.conceptos.length} costos adicionales)',
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: AppColors.primary,
          ),
        ),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Factura: ${formatearImporte(costo.facturaUnit)} /u',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                ),
                if (costo.adicionalesUnit.abs() > 0.0005)
                  Text(
                    'Costos adicionales: '
                    '${formatearImporte(costo.adicionalesUnit)} /u',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textSecondary,
                    ),
                  ),
                for (final c in costo.conceptos)
                  Padding(
                    padding: const EdgeInsets.only(left: 8, top: 2),
                    child: Text(
                      '· ${c.$1}: ${formatearImporte(c.$2)} '
                      '(línea)',
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                Text(
                  'Costo real: ${formatearImporte(costo.aterrizadoUnit)} /u · '
                  'línea ${formatearImporte(costo.aterrizadoUnit * l.cantidad)}'
                  '${costo.desdeRecepcion ? ' (recibido)' : ''}',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static const bool _mostrarEstudioInversion = false;

  /// Estudio de inversión de la línea (solo Dueño, lo valida el widget).
  /// Con isotanque se acota a ese tanque; sin él, es el estudio del producto
  /// en la tienda. Solo se muestra una vez recepcionada la compra.
  Widget _estudioInversionLinea(CompraDetalle detalle, CompraLinea l) {
    if (!_mostrarEstudioInversion || !detalle.tieneRecepciones) {
      return const SizedBox.shrink();
    }
    final nombre = (l.producto ?? '').trim().isEmpty
        ? 'Producto #${l.idProducto}'
        : l.producto!;
    return LineaRecuperacionInversion(
      idProducto: l.idProducto,
      nombreProducto: nombre,
      compacta: true,
      isotanque: normalizarIsotanque(l.isotanque),
      abrirAlTocar: true,
    );
  }

  Widget _lineaFila(CompraDetalle detalle, CompraLinea l, Compra c) {
    final isotanque = _textoIsotanque(l);
    final costo = _costoRealDe(l, c);
    final costoLinea = costo.aterrizadoUnit * l.cantidad;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.background.withValues(alpha: 0.45),
        border: Border.all(color: AppColors.border, width: 1.5),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                flex: 5,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      (l.producto ?? '').trim().isEmpty
                          ? 'Producto #${l.idProducto}'
                          : l.producto!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 23,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (isotanque != null) isotanque,
                    Text(
                      'Producto #${l.idProducto}',
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(
                width: 130,
                child: Text(
                  formatearCantidad(l.cantidad),
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontSize: 23,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              SizedBox(
                width: 175,
                child: Text(
                  formatearImporte(costo.aterrizadoUnit),
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontSize: 23,
                    fontWeight: FontWeight.w600,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              SizedBox(
                width: 185,
                child: Text(
                  formatearImporte(costoLinea),
                  textAlign: TextAlign.right,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 23,
                    fontWeight: FontWeight.w700,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
          _desgloseCosto(l, costo),
          _estudioInversionLinea(detalle, l),
        ],
      ),
    );
  }

  Widget _lineaTarjeta(CompraDetalle detalle, CompraLinea l, Compra c) {
    final isotanque = _textoIsotanque(l);
    final costo = _costoRealDe(l, c);
    final costoLinea = costo.aterrizadoUnit * l.cantidad;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.background.withValues(alpha: 0.45),
          border: Border.all(color: AppColors.border, width: 1.5),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              (l.producto ?? '').trim().isEmpty
                  ? 'Producto #${l.idProducto}'
                  : l.producto!,
              style: const TextStyle(fontSize: 23, fontWeight: FontWeight.w600),
            ),
            if (isotanque != null) isotanque,
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${formatearCantidad(l.cantidad)} × '
                    '${formatearImporte(costo.aterrizadoUnit)}',
                    style: const TextStyle(
                      fontSize: 22,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
                Text(
                  formatearImporteMoneda(costoLinea, c.monedaTotal),
                  style: const TextStyle(
                    fontSize: 23,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            _desgloseCosto(l, costo),
            _estudioInversionLinea(detalle, l),
          ],
        ),
      ),
    );
  }

  // ==========================================================================
  // Ajustes
  // ==========================================================================

  /// Solo costos posteriores pendientes de financiar. El resto del desglose
  /// vive en cada producto («Ver desglose»).
  Widget _panelAjustesPendientes(CompraDetalle detalle) {
    if (detalle.compra.cierreCredito) return const SizedBox.shrink();
    final pendientes = detalle.ajustes
        .where((a) => a.estado == 'por_financiar')
        .toList();
    if (pendientes.isEmpty) return const SizedBox.shrink();
    final moneda = detalle.compra.monedaTotal;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: KeyedSubtree(
        key: _claveAjustesDetalle,
        child: panelCompras(
          children: [
            tituloSeccionCompras(
              'Costos por financiar',
              trailing: pastillaCompras(
                '${pendientes.length}',
                denso: true,
                color: AppColors.warning,
                icono: Icons.schedule,
              ),
            ),
            textoMetaCompras(
              'Costos adicionales que llegaron después del pago. El detalle '
              'completo está en el desglose de cada producto.',
            ),
            const SizedBox(height: 8),
            for (final a in pendientes)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${a.baseLegible} · '
                        '${formatearImporteMoneda(a.montoCapitalizado, moneda)}',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (detalle.compra.estado == 'completada')
                      TextButton(
                        onPressed: () => _financiarAjuste(a),
                        child: const Text('Financiar ahora'),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ==========================================================================
  // Recepciones
  // ==========================================================================

  /// Último estado de la operación de cada recepción vinculada, por
  /// `id_compra_recepcion` (`fn_fdi_compra_costo_resumen.vinculos`).
  Map<int, int> _estadosRecepcion() {
    final mapa = <int, int>{};
    for (final raw in (_costoResumen?['vinculos'] as List?) ?? const []) {
      if (raw is! Map) continue;
      final id = (raw['id_compra_recepcion'] as num?)?.toInt();
      final estado = (raw['estado_operacion'] as num?)?.toInt();
      if (id != null && estado != null) mapa[id] = estado;
    }
    return mapa;
  }

  Widget _chipEstadoRecepcion(int? estado) {
    final (texto, color) = switch (estado) {
      1 => ('Pendiente', AppColors.warning),
      2 => ('Completada', AppColors.success),
      3 || 4 => ('Cancelada', AppColors.textSecondary),
      5 => ('Anulada', AppColors.error),
      _ => (null, AppColors.textSecondary),
    };
    if (texto == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: pastillaCompras(texto, denso: true, color: color),
    );
  }

  Widget _panelRecepciones(CompraDetalle detalle) {
    if (!detalle.tieneRecepciones) return const SizedBox.shrink();
    final moneda = detalle.compra.monedaTotal;
    final estados = _estadosRecepcion();
    final pendientes = detalle.recepciones
        .where((r) => estados[(r['id'] as num?)?.toInt()] == 1)
        .length;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: panelCompras(
        children: [
          tituloSeccionCompras(
            'Recepciones',
            trailing: pastillaCompras(
              '${detalle.recepciones.length}',
              denso: true,
              icono: Icons.local_shipping_outlined,
            ),
          ),
          if (pendientes > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: avisoCompras(
                pendientes == 1
                    ? 'Hay 1 recepción pendiente de completar: su inventario '
                          'y su costo no se aplican hasta completarla.'
                    : 'Hay $pendientes recepciones pendientes de completar: '
                          'su inventario y su costo no se aplican hasta '
                          'completarlas.',
                icono: Icons.pending_actions_outlined,
              ),
            ),
          for (final r in detalle.recepciones)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  const Icon(
                    Icons.local_shipping_outlined,
                    size: 14,
                    color: AppColors.secondary,
                    semanticLabel: 'Recepción',
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Recepción #${r['id'] ?? '—'} · operación '
                      '${r['id_operacion'] ?? '—'} · '
                      '${_fechaRecepcion(r)}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Builder(
                    builder: (_) {
                      final monedaRecepcion = (r['moneda'] ?? moneda)
                          .toString();
                      final aterrizado = valorRecepcionAterrizado(r);
                      final factura = valorRecepcionFactura(r);
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            formatearImporteMoneda(aterrizado, monedaRecepcion),
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                          if ((aterrizado - factura).abs() > 0.004)
                            Text(
                              'factura ${formatearImporteMoneda(factura, monedaRecepcion)}',
                              style: const TextStyle(
                                fontSize: 10,
                                color: AppColors.textSecondary,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                  _chipEstadoRecepcion(estados[(r['id'] as num?)?.toInt()]),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // ==========================================================================
  // Historial
  // ==========================================================================

  String _fechaRecepcion(Map<String, dynamic> r) {
    final crudo = r['created_at'];
    if (crudo == null) return 'sin fecha';
    return formatearFechaHora(DateTime.tryParse(crudo.toString()));
  }

  Widget _panelHistorial(CompraDetalle detalle) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: panelCompras(
        children: [
          tituloSeccionCompras(
            'Historial de estados',
            trailing: pastillaCompras(
              '${detalle.historial.length}',
              denso: true,
              icono: Icons.history,
            ),
          ),
          if (detalle.historial.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: textoMetaCompras('Sin movimientos de estado.'),
            )
          else
            for (var i = 0; i < detalle.historial.length; i++)
              _filaHistorial(
                detalle.historial[i],
                i == detalle.historial.length - 1,
              ),
        ],
      ),
    );
  }

  Widget _filaHistorial(CompraHistorico h, bool esUltimo) {
    final color = colorEstadoCompra(h.estadoNuevo);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            children: [
              Container(
                width: 10,
                height: 10,
                margin: const EdgeInsets.only(top: 4),
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              if (!esUltimo)
                Container(width: 2, height: 26, color: AppColors.border),
            ],
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  h.estadoAnterior == null
                      ? h.estadoNuevoLegible
                      : '${h.estadoAnteriorLegible} → ${h.estadoNuevoLegible}',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  [
                    formatearFechaHora(h.createdAt),
                    h.origen == 'automatico' ? 'automático' : 'manual',
                    if ((h.motivo ?? '').trim().isNotEmpty) h.motivo!,
                  ].join(' · '),
                  style: const TextStyle(
                    fontSize: 11,
                    height: 1.3,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ==========================================================================
  // Acciones
  // ==========================================================================

  /// Solo las acciones habilitadas en el estado actual. Vacía ⇒ no se muestra.
  List<Widget> _accionesDisponibles(CompraDetalle detalle) {
    final c = detalle.compra;
    final acciones = <Widget>[];

    if (c.estado == 'creada') {
      // En modo inversores no hay reserva del fondo: se paga cuando los
      // aportes cubren el total (botón abajo o pago automático al completar).
      if (c.modoLiquidacion != 'inversores') {
        acciones.add(
          _botonAccion(
            icono: Icons.lock_open_outlined,
            etiqueta: 'Reservar del fondo',
            onPressed: _reservar,
          ),
        );
      } else if (_aportesPuedePagar) {
        acciones.add(
          _botonAccion(
            icono: Icons.payments_outlined,
            etiqueta: 'Pagar compra',
            onPressed: _pagarConAportes,
          ),
        );
      }
      if (_saldoProveedor > 0) {
        acciones.add(
          _botonAccion(
            icono: Icons.account_balance_wallet_outlined,
            etiqueta: 'Usar crédito en esta compra',
            onPressed: () => _usarCredito(c),
            outlined: true,
          ),
        );
      }
      acciones.add(
        _botonAccion(
          icono: Icons.edit_outlined,
          etiqueta: 'Editar compra',
          onPressed: _editar,
          outlined: true,
        ),
      );
      if (!_cancelando) {
        acciones.add(
          _botonAccion(
            icono: Icons.cancel_outlined,
            etiqueta: 'Cancelar compra',
            onPressed: _cancelar,
            outlined: true,
            color: AppColors.error,
          ),
        );
      }
    } else if (c.estado == 'reservada') {
      acciones.add(
        _botonAccion(
          icono: Icons.payments_outlined,
          etiqueta: 'Pagar al proveedor',
          onPressed: _pagar,
        ),
      );
      acciones.add(
        _botonAccion(
          icono: Icons.lock_open_outlined,
          etiqueta: 'Liberar reserva',
          onPressed: _liberar,
          outlined: true,
          color: AppColors.warning,
        ),
      );
    } else if (c.estado == 'pagada' || c.estado == 'entrega_parcial') {
      if (!c.cierreCredito) {
        acciones.add(
          _botonAccion(
            icono: Icons.inventory_2_outlined,
            etiqueta: 'Recepcionar',
            onPressed: () => _recepcionar(c),
          ),
        );
      }
      if (c.estado == 'pagada') {
        acciones.add(
          _botonAccion(
            icono: Icons.block,
            etiqueta: 'Anular compra',
            onPressed: _anular,
            outlined: true,
            color: AppColors.error,
          ),
        );
      }
    }

    final puedeDeclararCredito =
        !c.cierreCredito &&
        (c.estado == 'pagada' || c.estado == 'entrega_parcial');
    if (puedeDeclararCredito) {
      acciones.add(
        _botonAccion(
          icono: Icons.handshake_outlined,
          etiqueta: 'Declarar crédito del faltante',
          onPressed: () => _declararCredito(c),
          outlined: true,
        ),
      );
    }

    // Costo posterior: no aplica si la compra cerró con crédito del proveedor.
    if (!c.cierreCredito &&
        (c.estado == 'pagada' ||
            c.estado == 'entrega_parcial' ||
            c.estado == 'completada')) {
      acciones.add(
        _botonAccion(
          icono: Icons.add_circle_outline,
          etiqueta: 'Agregar costo adicional',
          onPressed: _agregarAjuste,
          outlined: true,
        ),
      );
    }

    return acciones;
  }

  Widget _cardAcciones(
    CompraDetalle detalle,
    List<Widget> acciones, {
    required bool lateral,
  }) {
    final c = detalle.compra;
    return panelCompras(
      children: [
        const Text(
          'Acciones',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 10),
        if (lateral)
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < acciones.length; i++) ...[
                if (i > 0) const SizedBox(height: 8),
                acciones[i],
              ],
            ],
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final a in acciones)
                SizedBox(
                  width: MediaQuery.sizeOf(context).width >= 720
                      ? 280
                      : double.infinity,
                  child: a,
                ),
            ],
          ),
        const SizedBox(height: 8),
        textoMetaCompras(
          _notaAcciones(c.estado, modoLiquidacion: c.modoLiquidacion),
        ),
      ],
    );
  }

  Widget _botonAccion({
    required IconData icono,
    required String etiqueta,
    required VoidCallback? onPressed,
    bool outlined = false,
    Color? color,
  }) {
    if (outlined) {
      return SizedBox(
        height: 44,
        child: OutlinedButton.icon(
          onPressed: onPressed,
          icon: Icon(icono, size: 18),
          label: Text(etiqueta),
          style: color == null
              ? null
              : OutlinedButton.styleFrom(
                  foregroundColor: color,
                  side: BorderSide(color: color),
                ),
        ),
      );
    }
    return SizedBox(
      height: 44,
      child: FilledButton.icon(
        onPressed: onPressed,
        icon: Icon(icono, size: 18),
        label: Text(etiqueta),
        style: color == null
            ? null
            : FilledButton.styleFrom(backgroundColor: color),
      ),
    );
  }

  /// Qué hace cada acción, en una línea. No se explica el «¿seguro?»: se
  /// explica la consecuencia. En modo inversores el dinero no es del fondo, así
  /// que el texto cambia con el modo.
  String _notaAcciones(String estado, {String modoLiquidacion = 'fondo'}) {
    final inversores = modoLiquidacion == 'inversores';
    switch (estado) {
      case 'creada':
        if (inversores) {
          return 'Registra aportes hasta cubrir el total: al completar se paga '
              'sola. Si ya está cubierta, «Pagar compra» queda en Acciones. '
              'Solo se edita y se cancela en «Creada» y sin recepciones.';
        }
        return 'Reservar congela el disponible del fondo según las fuentes que '
            'elijas. Solo se edita y se cancela en «Creada» y sin recepciones; '
            'el servidor valida ambas cosas.';
      case 'reservada':
        return 'Pagar descuenta el dinero del fondo y deja la compra en '
            '«Pagada». Liberar devuelve el disponible sin pagar y la compra '
            'vuelve a «Creada»; ambas exigen confirmación.';
      case 'pagada':
        if (inversores) {
          return 'Anular exige que los aportes estén devueltos: no se acredita '
              'al fondo dinero que nunca salió de él. Queda en el historial y '
              'no se puede deshacer.';
        }
        return 'Anular devuelve al fondo lo pagado y exige motivo. Queda en el '
            'historial y no se puede deshacer.';
      default:
        return 'El servidor decide qué transiciones están permitidas.';
    }
  }
}

/// Costo real de un producto en la compra (factura + adicionales / aterrizado).
class _CostoRealProducto {
  const _CostoRealProducto({
    required this.facturaUnit,
    required this.adicionalesUnit,
    required this.aterrizadoUnit,
    required this.conceptos,
    required this.desdeRecepcion,
  });

  final double facturaUnit;
  final double adicionalesUnit;
  final double aterrizadoUnit;
  final List<(String, double)> conceptos;
  final bool desdeRecepcion;

  bool get tieneAterrizado => aterrizadoUnit > 0;

  factory _CostoRealProducto.fromResumen(Map<String, dynamic> m) {
    num? n(String k) {
      final v = m[k];
      if (v is num) return v;
      return num.tryParse('$v');
    }

    final factura = (n('costo_factura_unit') ?? 0).toDouble();
    final aterrizado = (n('costo_aterrizado_unit') ?? factura).toDouble();
    final conceptos = <(String, double)>[];
    for (final c in (m['conceptos'] as List?) ?? const []) {
      if (c is! Map) continue;
      final den = c['denominacion']?.toString() ?? 'Costo';
      final monto = (c['monto'] as num?)?.toDouble() ?? 0;
      if (monto == 0) continue;
      conceptos.add((den, monto));
    }
    return _CostoRealProducto(
      facturaUnit: factura,
      adicionalesUnit: aterrizado - factura,
      aterrizadoUnit: aterrizado,
      conceptos: conceptos,
      desdeRecepcion: true,
    );
  }
}

const TextStyle _estiloCabeceraDetalle = TextStyle(
  fontSize: 21,
  fontWeight: FontWeight.w700,
  color: AppColors.textSecondary,
);

/// Las RPC lanzan `RAISE EXCEPTION` con texto útil en español: se muestra tal
/// cual, sin el envoltorio `PostgrestException(...)`.
String _mensajeError(Object e) {
  if (e is PostgrestException && e.message.trim().isNotEmpty) return e.message;
  final texto = e.toString().replaceFirst('Exception: ', '');
  return texto.isEmpty ? 'No se pudo completar la operación.' : texto;
}

// ===========================================================================
// Diálogos de dinero
// ===========================================================================

/// Confirmación del pago: el dinero sale del fondo.
///
/// La llamada la hace el diálogo, no la pantalla: si el servidor falla, el
/// diálogo se queda abierto con el mensaje a la vista en vez de cerrarse y
/// tragarse el error.
class _DialogoPago extends StatefulWidget {
  const _DialogoPago({required this.compra});

  final Compra compra;

  @override
  State<_DialogoPago> createState() => _DialogoPagoState();
}

class _DialogoPagoState extends State<_DialogoPago> {
  final _service = CompraService();
  bool _enviando = false;
  String? _error;

  Future<void> _confirmar() async {
    setState(() {
      _enviando = true;
      _error = null;
    });
    try {
      final r = await _service.pagar(widget.compra.id);
      if (!mounted) return;
      Navigator.pop(context, r);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _enviando = false;
        _error = _mensajeError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.compra;
    return AlertDialog(
      title: const Text('Pagar la compra'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'El dinero sale del fondo: se descuentan '
                '${formatearImporteMoneda(c.totalFinanciado, c.monedaTotal)} de '
                'las cuentas reservadas y la compra #${c.numeroCompra} pasa a '
                '«Pagada».',
                style: const TextStyle(fontSize: 13, height: 1.35),
              ),
              const SizedBox(height: 10),
              avisoCompras(
                'La reserva deja de estar congelada y se convierte en pago. '
                'Esta acción no se deshace: para revertirla hay que anular la '
                'compra, y el importe vuelve al fondo.',
                icono: Icons.account_balance,
                color: AppColors.warning,
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                avisoCompras(
                  _error!,
                  icono: Icons.error_outline,
                  color: AppColors.error,
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _enviando ? null : () => Navigator.pop(context),
          child: const Text('Volver'),
        ),
        FilledButton.icon(
          onPressed: _enviando ? null : _confirmar,
          icon: _enviando
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.payments, size: 18),
          label: Text(_enviando ? 'Pagando…' : 'Pagar y descontar del fondo'),
        ),
      ],
    );
  }
}

/// Anular/cancelar compra. Si hay aportes vigentes, confirma su devolución,
/// pide el motivo (vale para devoluciones y cierre) y los ejecuta antes.
class _DialogoRevertirCompra extends StatefulWidget {
  const _DialogoRevertirCompra({
    required this.titulo,
    required this.etiquetaConfirmar,
    required this.compra,
    required this.anular,
    required this.aportesVigentes,
    required this.tieneRecepciones,
    required this.cantidadRecepciones,
    required this.accion,
  });

  final String titulo;
  final String etiquetaConfirmar;
  final Compra compra;
  final bool anular;
  final List<AporteInversor> aportesVigentes;
  final bool tieneRecepciones;
  final int cantidadRecepciones;
  final Future<Map<String, dynamic>> Function(String motivo) accion;

  @override
  State<_DialogoRevertirCompra> createState() => _DialogoRevertirCompraState();
}

class _DialogoRevertirCompraState extends State<_DialogoRevertirCompra> {
  final _ctrl = TextEditingController();
  bool _enviando = false;
  String? _errorLocal;
  String? _errorServidor;

  bool get _hayAportes => widget.aportesVigentes.isNotEmpty;

  double get _totalAportes {
    var suma = 0.0;
    for (final a in widget.aportesVigentes) {
      suma += a.montoEqTotal;
    }
    return redondear2(suma);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _confirmar() async {
    final motivo = _ctrl.text.trim();
    if (motivo.length < 5) {
      setState(
        () => _errorLocal =
            'Escribe el motivo (mínimo 5 caracteres). '
            '${_hayAportes ? 'Se usará también en las devoluciones.' : ''}',
      );
      return;
    }
    setState(() {
      _enviando = true;
      _errorLocal = null;
      _errorServidor = null;
    });
    try {
      final r = await widget.accion(motivo);
      if (!mounted) return;
      Navigator.pop(context, r);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _enviando = false;
        _errorServidor = _mensajeError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.compra;
    final moneda = c.monedaTotal;
    final verb = widget.anular ? 'anula' : 'cancela';
    final estadoFinal = widget.anular ? 'Anulada' : 'Cancelada';

    return AlertDialog(
      title: Text(widget.titulo),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Se $verb la compra #${c.numeroCompra} y queda en «$estadoFinal».',
                style: const TextStyle(fontSize: 13, height: 1.35),
              ),
              if (_hayAportes) ...[
                const SizedBox(height: 10),
                avisoCompras(
                  'Hay ${widget.aportesVigentes.length} aporte'
                  '${widget.aportesVigentes.length == 1 ? '' : 's'} vigente'
                  '${widget.aportesVigentes.length == 1 ? '' : 's'} por '
                  '${formatearImporteMoneda(_totalAportes, moneda)}. '
                  'Al confirmar se devuelven y después se '
                  '${widget.anular ? 'anula' : 'cancela'} la compra.',
                  icono: Icons.groups_outlined,
                  color: AppColors.warning,
                ),
                const SizedBox(height: 10),
                avisoCompras(
                  'Los montos vuelven a su lugar de origen: los aportes de '
                  'inversores (pago directo) se liberan; lo que haya salido '
                  'del fondo regresa al fondo.',
                  icono: Icons.info_outline,
                  color: AppColors.secondary,
                ),
                const SizedBox(height: 10),
                const Text(
                  'Aportes a devolver',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                for (final a in widget.aportesVigentes)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      '· ${a.inversor.isEmpty ? 'Inversor' : a.inversor}: '
                      '${formatearImporteMoneda(a.montoEqTotal, moneda)}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
              ] else if (widget.anular) ...[
                const SizedBox(height: 10),
                avisoCompras(
                  'El importe pagado desde el fondo vuelve a las cuentas del '
                  'fondo. Si la compra se cubrió solo con aportes ya '
                  'devueltos, no hay movimiento de dinero.',
                  icono: Icons.account_balance_wallet_outlined,
                  color: AppColors.secondary,
                ),
              ],
              if (widget.tieneRecepciones) ...[
                const SizedBox(height: 10),
                avisoCompras(
                  'Esta compra ya tiene ${widget.cantidadRecepciones} '
                  '${widget.cantidadRecepciones == 1 ? 'recepción' : 'recepciones'}. '
                  'El servidor rechazará la operación.',
                  icono: Icons.warning_amber_outlined,
                  color: AppColors.error,
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _ctrl,
                autofocus: true,
                minLines: 2,
                maxLines: 4,
                enabled: !_enviando,
                onChanged: (_) {
                  if (_errorLocal != null) {
                    setState(() => _errorLocal = null);
                  }
                },
                decoration: InputDecoration(
                  labelText: _hayAportes
                      ? 'Motivo de las devoluciones y del cierre *'
                      : 'Motivo *',
                  helperText: _hayAportes
                      ? 'Mínimo 5 caracteres. Se aplica a cada devolución y '
                            'queda en el historial de la compra.'
                      : null,
                  errorText: _errorLocal,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
              if (_errorServidor != null) ...[
                const SizedBox(height: 10),
                avisoCompras(
                  _errorServidor!,
                  icono: Icons.error_outline,
                  color: AppColors.error,
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _enviando ? null : () => Navigator.pop(context),
          child: const Text('Volver'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: AppColors.error),
          onPressed: _enviando ? null : _confirmar,
          child: Text(
            _enviando
                ? (_hayAportes ? 'Devolviendo…' : 'Procesando…')
                : (_hayAportes
                      ? 'Devolver aportes y ${widget.etiquetaConfirmar.toLowerCase()}'
                      : widget.etiquetaConfirmar),
          ),
        ),
      ],
    );
  }
}

/// Liberar: exige motivo y no deja confirmar en blanco. La llamada vive aquí
/// para no cerrarse ante un error del servidor.
class _DialogoMotivo extends StatefulWidget {
  const _DialogoMotivo({
    required this.titulo,
    required this.descripcion,
    required this.etiquetaConfirmar,
    required this.colorConfirmar,
    required this.pista,
    required this.accion,
  });

  final String titulo;
  final String descripcion;
  final String etiquetaConfirmar;
  final Color colorConfirmar;
  final String pista;
  final Future<Map<String, dynamic>> Function(String motivo) accion;

  @override
  State<_DialogoMotivo> createState() => _DialogoMotivoState();
}

class _DialogoMotivoState extends State<_DialogoMotivo> {
  final _ctrl = TextEditingController();
  bool _enviando = false;
  String? _errorLocal;
  String? _errorServidor;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _confirmar() async {
    final motivo = _ctrl.text.trim();
    if (motivo.isEmpty) {
      setState(() => _errorLocal = widget.pista);
      return;
    }
    setState(() {
      _enviando = true;
      _errorLocal = null;
      _errorServidor = null;
    });
    try {
      final r = await widget.accion(motivo);
      if (!mounted) return;
      Navigator.pop(context, r);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _enviando = false;
        _errorServidor = _mensajeError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.titulo),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.descripcion,
                style: const TextStyle(fontSize: 13, height: 1.35),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _ctrl,
                autofocus: true,
                minLines: 2,
                maxLines: 4,
                enabled: !_enviando,
                onChanged: (_) {
                  if (_errorLocal != null) {
                    setState(() => _errorLocal = null);
                  }
                },
                decoration: InputDecoration(
                  labelText: 'Motivo *',
                  errorText: _errorLocal,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
              if (_errorServidor != null) ...[
                const SizedBox(height: 10),
                avisoCompras(
                  _errorServidor!,
                  icono: Icons.error_outline,
                  color: AppColors.error,
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _enviando ? null : () => Navigator.pop(context),
          child: const Text('Volver'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: widget.colorConfirmar),
          onPressed: _enviando ? null : _confirmar,
          child: Text(_enviando ? 'Procesando…' : widget.etiquetaConfirmar),
        ),
      ],
    );
  }
}

/// Agregar un costo adicional de la factura. El importe lo calcula el
/// servidor. Quién lo pagó se registra igual que el aporte de la factura:
/// un inversor y un monto por cada aporte.
class _DialogoAjusteCompra extends StatefulWidget {
  const _DialogoAjusteCompra({
    required this.tipos,
    required this.moneda,
    required this.inversores,
    required this.modoInversores,
    required this.totalMercancia,
    required this.cantidadTotal,
  });

  final List<Map<String, dynamic>> tipos;
  final String moneda;
  final List<Map<String, dynamic>> inversores;
  final bool modoInversores;
  final double totalMercancia;
  final double cantidadTotal;

  @override
  State<_DialogoAjusteCompra> createState() => _DialogoAjusteCompraState();
}

class _AporteCostoFila {
  _AporteCostoFila() : monto = TextEditingController();

  int? idInversor;
  final TextEditingController monto;

  void dispose() => monto.dispose();
}

class _DialogoAjusteCompraState extends State<_DialogoAjusteCompra> {
  final _formKey = GlobalKey<FormState>();
  final _valor = TextEditingController();
  final _aportes = <_AporteCostoFila>[];
  int? _tipo;
  String _base = 'global';
  String? _errorAportes;

  @override
  void initState() {
    super.initState();
    if (widget.modoInversores) {
      _aportes.add(_AporteCostoFila());
    }
  }

  @override
  void dispose() {
    _valor.dispose();
    for (final fila in _aportes) {
      fila.dispose();
    }
    super.dispose();
  }

  String get _etiquetaValor => switch (_base) {
    'porcentaje' => 'Porcentaje sobre la mercancía (%)',
    'unidad' => 'Importe por unidad',
    _ => 'Importe (${widget.moneda})',
  };

  double _redondear2(double valor) =>
      valor.isFinite ? (valor * 100).round() / 100 : 0;

  double? get _monto {
    final valor = double.tryParse(_valor.text.replaceAll(',', '.'));
    if (valor == null || valor <= 0) return null;
    return switch (_base) {
      'porcentaje' => _redondear2(widget.totalMercancia * valor / 100),
      'unidad' => _redondear2(valor * widget.cantidadTotal),
      _ => _redondear2(valor),
    };
  }

  double get _aportado {
    var suma = 0.0;
    for (final fila in _aportes) {
      final parte = double.tryParse(fila.monto.text.replaceAll(',', '.'));
      if (parte != null && parte > 0) suma += _redondear2(parte);
    }
    return _redondear2(suma);
  }

  void _guardar() {
    if (!_formKey.currentState!.validate()) return;
    final valor = double.tryParse(_valor.text.replaceAll(',', '.'));
    final monto = _monto;
    if (valor == null || valor <= 0 || _tipo == null || monto == null) return;

    List<Map<String, dynamic>> aportes = const [];
    if (widget.modoInversores) {
      if (_aportes.isEmpty) {
        setState(() => _errorAportes = 'Registre quién pagó este costo');
        return;
      }
      aportes = [];
      for (final fila in _aportes) {
        final parte = double.tryParse(fila.monto.text.replaceAll(',', '.'));
        if (fila.idInversor == null || parte == null || parte <= 0) {
          setState(
            () => _errorAportes = 'Cada aporte necesita inversor y monto',
          );
          return;
        }
        aportes.add({
          'id_inversor': fila.idInversor,
          'monto': _redondear2(parte),
        });
      }
      if (_aportado != monto) {
        setState(
          () => _errorAportes =
              'Los aportes deben cubrir ${monto.toStringAsFixed(2)} ${widget.moneda}',
        );
        return;
      }
    }

    Navigator.pop(context, {
      'id_tipo_costo': _tipo,
      'base': _base,
      'valor': valor,
      'monto': monto,
      'aportes': aportes,
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Agregar costo adicional'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.modoInversores
                      ? 'Entra en la factura y sube el total financiado. '
                          'Registre quién pagó este costo, igual que el '
                          'aporte de la factura: un inversor y un monto.'
                      : 'Entra en la factura y sube el total financiado. '
                          'Después se elige la fuente del fondo que lo paga.',
                  style: const TextStyle(fontSize: 12, height: 1.35),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<int>(
                  initialValue: _tipo,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Concepto',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    for (final t in widget.tipos)
                      DropdownMenuItem(
                        value: (t['id'] as num).toInt(),
                        child: Text(t['denominacion']?.toString() ?? ''),
                      ),
                  ],
                  validator: (v) => v == null ? 'Elija el concepto' : null,
                  onChanged: (v) => setState(() => _tipo = v),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: _base,
                  decoration: const InputDecoration(
                    labelText: 'Base',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: 'global',
                      child: Text('Importe global'),
                    ),
                    DropdownMenuItem(
                      value: 'porcentaje',
                      child: Text('Porcentaje de la mercancía'),
                    ),
                    DropdownMenuItem(
                      value: 'unidad',
                      child: Text('Importe por unidad'),
                    ),
                  ],
                  onChanged: (v) => setState(() => _base = v ?? 'global'),
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: _valor,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: _etiquetaValor,
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  validator: (v) {
                    final t = double.tryParse((v ?? '').replaceAll(',', '.'));
                    return t == null || t <= 0 ? 'Mayor que 0' : null;
                  },
                  onChanged: (_) => setState(() => _errorAportes = null),
                ),
                if (widget.modoInversores) ...[
                  const SizedBox(height: 12),
                  Text(
                    _monto == null
                        ? 'Aportes de este costo'
                        : 'Aportes de este costo · faltan '
                            '${(_monto! - _aportado).clamp(0, _monto!).toStringAsFixed(2)} '
                            '${widget.moneda}',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (var i = 0; i < _aportes.length; i++) ...[
                    if (i > 0) const SizedBox(height: 8),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          flex: 3,
                          child: DropdownButtonFormField<int>(
                            key: ValueKey('inv_costo_$i-${_aportes[i].idInversor}'),
                            initialValue: _aportes[i].idInversor,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Inversor *',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                            hint: const Text('Elige el inversor'),
                            items: [
                              for (final inv in widget.inversores)
                                DropdownMenuItem<int>(
                                  value: (inv['id'] as num).toInt(),
                                  child: Text(
                                    inv['nombre']?.toString() ?? '—',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            onChanged: (v) => setState(() {
                              _aportes[i].idInversor = v;
                              _errorAportes = null;
                            }),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 2,
                          child: TextFormField(
                            controller: _aportes[i].monto,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: InputDecoration(
                              labelText: 'Monto *',
                              suffixText: widget.moneda,
                              border: const OutlineInputBorder(),
                              isDense: true,
                            ),
                            onChanged: (_) =>
                                setState(() => _errorAportes = null),
                          ),
                        ),
                        if (_aportes.length > 1)
                          IconButton(
                            tooltip: 'Quitar aporte',
                            onPressed: () => setState(() {
                              _aportes.removeAt(i).dispose();
                              _errorAportes = null;
                            }),
                            icon: const Icon(Icons.close, size: 18),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => setState(() {
                        _aportes.add(_AporteCostoFila());
                        _errorAportes = null;
                      }),
                      icon: const Icon(Icons.add_circle_outline, size: 18),
                      label: const Text('Registrar aporte'),
                    ),
                  ),
                  if (_errorAportes != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      _errorAportes!,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.error,
                      ),
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton(onPressed: _guardar, child: const Text('Agregar')),
      ],
    );
  }
}

/// Elegir la fuente del fondo que cubre el ajuste. Solo lista fuentes de la
/// moneda de la compra con disponible suficiente (sin conversión).
class _DialogoFuenteAjuste extends StatefulWidget {
  const _DialogoFuenteAjuste({required this.ajuste, required this.fuentes});

  final CompraAjuste ajuste;
  final List<DisponibleFondo> fuentes;

  @override
  State<_DialogoFuenteAjuste> createState() => _DialogoFuenteAjusteState();
}

class _DialogoFuenteAjusteState extends State<_DialogoFuenteAjuste> {
  int? _sel;

  @override
  Widget build(BuildContext context) {
    final moneda = widget.fuentes.first.moneda;
    return AlertDialog(
      title: const Text('Financiar ajuste'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Se descuentan '
                '${formatearImporteMoneda(widget.ajuste.montoCapitalizado, moneda)} '
                'de la fuente elegida y el costo se reparte sobre lo recibido. '
                'La valoración del producto se actualiza al confirmar.',
                style: const TextStyle(fontSize: 13, height: 1.35),
              ),
              const SizedBox(height: 10),
              for (var i = 0; i < widget.fuentes.length; i++)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    _sel == i
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    color: _sel == i ? AppColors.primary : AppColors.textLight,
                  ),
                  title: Text(
                    widget.fuentes[i].etiqueta,
                    style: const TextStyle(fontSize: 13),
                  ),
                  subtitle: Text(
                    'Disponible '
                    '${formatearImporteMoneda(widget.fuentes[i].disponible, moneda)}',
                    style: const TextStyle(fontSize: 11),
                  ),
                  onTap: () => setState(() => _sel = i),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _sel == null
              ? null
              : () => Navigator.pop(context, widget.fuentes[_sel!]),
          child: const Text('Financiar'),
        ),
      ],
    );
  }
}
