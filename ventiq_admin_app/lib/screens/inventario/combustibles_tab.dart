import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../models/combustible.dart';
import '../../services/combustible_service.dart';
import '../../services/permissions_service.dart';
import '../../utils/combustible_acciones.dart';
import '../../utils/combustible_liquidacion.dart';
import '../../utils/formato_combustible.dart';
import '../../widgets/combustible/combustible_detalle_sheet.dart';
import '../../widgets/combustible/combustible_inicial_dialog.dart';
import '../../widgets/combustible/combustible_liquidacion_dialog.dart';
import '../../widgets/combustible/combustible_mermar_dialog.dart';
import '../../widgets/combustible/combustible_recibir_mas_dialog.dart';
import '../compras/compras_widgets.dart';
import '../inventory_reception_screen.dart';

/// Pestañas del Inventario según la tienda.
///
/// Es una función pura a propósito: la decisión de mostrar u ocultar
/// «Combustibles» se prueba sin montar la pantalla ni tocar Supabase.
List<Tab> tabsInventario({
  required bool tieneCombustibles,
  required bool angosto,
}) {
  final iconSize = angosto ? 16.0 : 18.0;
  final iconMargin = EdgeInsets.only(bottom: angosto ? 2 : 4);
  return [
    Tab(
      text: 'Dashboard',
      icon: Icon(Icons.dashboard, size: iconSize),
      iconMargin: iconMargin,
    ),
    Tab(
      text: 'Stock',
      icon: Icon(Icons.inventory_2, size: iconSize),
      iconMargin: iconMargin,
    ),
    Tab(
      text: 'Movimientos',
      icon: Icon(Icons.swap_horiz, size: iconSize),
      iconMargin: iconMargin,
    ),
    Tab(
      text: 'Almacenes',
      icon: Icon(Icons.warehouse, size: iconSize),
      iconMargin: iconMargin,
    ),
    if (tieneCombustibles)
      Tab(
        text: 'Combustibles',
        icon: Icon(Icons.local_gas_station, size: iconSize),
        iconMargin: iconMargin,
      ),
  ];
}

/// Pestaña con el estado de cada combustible por isotanque y sus acciones.
///
/// Las cifras las manda el servidor en todo momento: después de cada acción se
/// vuelve a pedir `fn_combustible_resumen` (nada de optimismo) y se muestra el
/// resultado real que devolvió la RPC.
///
/// Jerarquía: card del producto (cabecera + totales del producto) y, dentro,
/// una card por isotanque con sus cifras y **sus** acciones, sin preguntar
/// sobre qué tanque actuar.
///
/// «Liquidar» (fase 7) se apoya en el preview del servidor: si no hay ventas
/// pendientes, si ya se liquidaron o si la venta es mixta, el botón de ese
/// isotanque queda deshabilitado con el motivo escrito. La card del isotanque
/// lleva el chip «Liquidado» solo cuando el servidor confirma ventas ya
/// liquidadas.
class CombustiblesTab extends StatefulWidget {
  const CombustiblesTab({super.key, required this.idTienda});

  final int idTienda;

  @override
  State<CombustiblesTab> createState() => _CombustiblesTabState();
}

/// Qué hacer cuando el combustible tiene una compra con pendiente.
enum _CaminoRecepcion { recepcion, libre, cancelar }

class _CombustiblesTabState extends State<CombustiblesTab> {
  PeriodoCombustible _periodo = PeriodoCombustible.esteMes;
  DateTime? _inicioPersonalizado;
  DateTime? _finPersonalizado;

  CombustibleResumen? _resumen;
  bool _cargando = true;
  String? _error;

  /// Permisos de escritura del rol actual (`inventory.receive_fuel` /
  /// `inventory.shrink_fuel`). Mientras no se resuelvan, las acciones van
  /// deshabilitadas en vez de abrir un diálogo que el servidor va a rechazar.
  bool _permisosListos = false;
  bool _puedeRecibir = false;
  bool _puedeMermar = false;

  /// «Liquidar» exige gerente/superadmin en servidor (y el dueño pasa siempre).
  bool _puedeLiquidar = false;

  /// Solo el dueño puede retirar la ganancia; el resto liquida todo al fondo.
  bool _esDueno = false;

  /// Estado del preview de cada `(producto, isotanque)` del periodo visible.
  final Map<String, EstadoLiquidacionIsotanque> _estadosLiquidacion = {};
  bool _cargandoLiquidacion = false;

  /// Evita dos comprobaciones de compra pendiente a la vez (doble toque).
  bool _verificandoPendiente = false;

  /// Descarta respuestas viejas si el usuario cambia de periodo dos veces.
  int _secuencia = 0;

  @override
  void initState() {
    super.initState();
    _cargar();
    _cargarPermisos();
  }

  @override
  void didUpdateWidget(covariant CombustiblesTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.idTienda != widget.idTienda) {
      _cargar();
      _cargarPermisos();
    }
  }

  Future<void> _cargarPermisos() async {
    var recibir = false;
    var mermar = false;
    var liquidar = false;
    var esDueno = false;
    try {
      final permisos = PermissionsService();
      final resultados = await Future.wait([
        permisos.canPerformAction('inventory.receive_fuel'),
        permisos.canPerformAction('inventory.shrink_fuel'),
        permisos.canPerformAction('inventory.liquidate_fuel'),
        permisos.canViewGanancias(),
        permisos.isSuperAdmin(),
      ]);
      recibir = resultados[0];
      mermar = resultados[1];
      // El superadmin también liquida aunque el rol de la tienda no lo diga:
      // el servidor lo vuelve a validar.
      liquidar = resultados[2] || resultados[4];
      esDueno = resultados[3];
    } catch (_) {
      // Sin rol legible se queda en solo lectura: el servidor valida igual.
      recibir = false;
      mermar = false;
      liquidar = false;
      esDueno = false;
    }
    if (!mounted) return;
    setState(() {
      _puedeRecibir = recibir;
      _puedeMermar = mermar;
      _puedeLiquidar = liquidar;
      _esDueno = esDueno;
      _permisosListos = true;
    });
  }

  Future<void> _cargar() async {
    final secuencia = ++_secuencia;
    setState(() {
      _cargando = true;
      _error = null;
      // El preview es del periodo: lo viejo no vale mientras se recarga.
      _estadosLiquidacion.clear();
      _cargandoLiquidacion = false;
    });

    try {
      final rango = _rangoActual();
      final resumen = await CombustibleService.resumen(
        idTienda: widget.idTienda,
        desde: rango.desde,
        hasta: rango.hasta,
      );
      if (!mounted || secuencia != _secuencia) return;
      setState(() {
        _resumen = resumen;
        _cargando = false;
      });
      await _cargarEstadosLiquidacion(
        resumen: resumen,
        rango: rango,
        secuencia: secuencia,
      );
    } catch (e) {
      if (!mounted || secuencia != _secuencia) return;
      setState(() {
        _resumen = null;
        _error = e.toString();
        _cargando = false;
      });
    }
  }

  RangoCombustible _rangoActual() => rangoDePeriodoCombustible(
    periodo: _periodo,
    ahora: DateTime.now(),
    inicioPersonalizado: _inicioPersonalizado,
    finPersonalizado: _finPersonalizado,
  );

  /// Pide el preview de cada isotanque del periodo visible.
  ///
  /// Es lo que decide si «Liquidar» se habilita y qué chip lleva la fila. Un
  /// fallo puntual no tumba la pestaña: ese isotanque queda «no comprobado» y el
  /// diálogo explicará el error real al abrirse.
  Future<void> _cargarEstadosLiquidacion({
    required CombustibleResumen resumen,
    required RangoCombustible rango,
    required int secuencia,
  }) async {
    final pares = <({int idProducto, String isotanque})>[
      for (final producto in resumen.productos)
        for (final isotanque in producto.isotanques)
          (idProducto: producto.idProducto, isotanque: isotanque.isotanque),
    ];
    if (pares.isEmpty) {
      if (!mounted || secuencia != _secuencia) return;
      setState(() {
        _estadosLiquidacion.clear();
        _cargandoLiquidacion = false;
      });
      return;
    }

    setState(() => _cargandoLiquidacion = true);
    final estados = await Future.wait(
      pares.map((par) async {
        try {
          final preview = await CombustibleService.liquidacionPreview(
            idTienda: widget.idTienda,
            idProducto: par.idProducto,
            isotanque: par.isotanque,
            desde: rango.desde,
            hasta: rango.hasta,
          );
          return (
            par: par,
            estado: EstadoLiquidacionIsotanque(
              isotanque: par.isotanque,
              preview: preview,
            ),
          );
        } on CombustibleException catch (e) {
          return (
            par: par,
            estado: EstadoLiquidacionIsotanque(
              isotanque: par.isotanque,
              error: e.mensaje,
            ),
          );
        } catch (_) {
          return (
            par: par,
            estado: EstadoLiquidacionIsotanque(
              isotanque: par.isotanque,
              error: 'No se pudo comprobar si hay ventas por liquidar.',
            ),
          );
        }
      }),
    );
    if (!mounted || secuencia != _secuencia) return;
    setState(() {
      for (final item in estados) {
        _estadosLiquidacion[_claveLiquidacion(
              item.par.idProducto,
              item.par.isotanque,
            )] =
            item.estado;
      }
      _cargandoLiquidacion = false;
    });
  }

  String _claveLiquidacion(int idProducto, String isotanque) =>
      '$idProducto|${isotanque.trim().toUpperCase()}';

  EstadoLiquidacionIsotanque? _estadoLiquidacion(
    int idProducto,
    String isotanque,
  ) => _estadosLiquidacion[_claveLiquidacion(idProducto, isotanque)];

  bool _estaLiquidado(int idProducto, String isotanque) =>
      _estadoLiquidacion(idProducto, isotanque)?.preview?.tieneYaLiquidadas ==
      true;

  /// Estado de liquidación de **un** isotanque.
  ///
  /// La decisión va por tanque y con una única entrada: que T-01 tenga ventas
  /// pendientes no habilita el botón de T-02, ni al revés.
  DecisionLiquidacionCombustible _decisionIsotanque(
    CombustibleProducto producto,
    CombustibleIsotanque isotanque,
  ) {
    final estado =
        _estadoLiquidacion(producto.idProducto, isotanque.isotanque) ??
        EstadoLiquidacionIsotanque(isotanque: isotanque.isotanque);
    return decidirLiquidacionCombustible(
      permisosListos: _permisosListos,
      puedeLiquidarRol: _puedeLiquidar,
      estados: [estado],
      comprobando: _cargandoLiquidacion,
    );
  }

  Future<void> _cambiarPeriodo(PeriodoCombustible modo) async {
    if (modo == PeriodoCombustible.personalizado) {
      final ahora = DateTime.now();
      final inicio =
          _inicioPersonalizado ?? DateTime(ahora.year, ahora.month, 1);
      final fin = _finPersonalizado ?? ahora;
      final elegido = await showDateRangePicker(
        context: context,
        firstDate: DateTime(ahora.year - 4),
        lastDate: DateTime(ahora.year + 2),
        initialDateRange: DateTimeRange(start: inicio, end: fin),
        helpText: 'Periodo de combustibles',
        saveText: 'Aplicar',
      );
      if (elegido == null || !mounted) return;
      setState(() {
        _periodo = modo;
        _inicioPersonalizado = elegido.start;
        _finPersonalizado = elegido.end;
        _resumen = null;
      });
    } else {
      setState(() {
        _periodo = modo;
        _resumen = null;
      });
    }
    await _cargar();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final tamano = comprasTamanoDe(constraints.maxWidth);
        final compacto = tamano == ComprasTamano.compacto;
        return ListView(
          padding: EdgeInsets.fromLTRB(
            compacto ? 12 : 16,
            12,
            compacto ? 12 : 16,
            96,
          ),
          children: [
            _cabecera(compacto: compacto),
            const SizedBox(height: 12),
            if (_cargando && _resumen == null)
              const Padding(
                padding: EdgeInsets.only(top: 48),
                child: Center(
                  child: CircularProgressIndicator(color: AppColors.primary),
                ),
              )
            else if (_error != null && _resumen == null)
              _panelError()
            else if (_resumen != null) ...[
              if (_cargando)
                const Padding(
                  padding: EdgeInsets.only(bottom: 8),
                  child: LinearProgressIndicator(
                    minHeight: 2,
                    color: AppColors.primary,
                    backgroundColor: AppColors.border,
                  ),
                ),
              _bandaTotales(
                _resumen!.totales,
                unidad: _unidadDe(_resumen!),
                compacto: compacto,
              ),
              const SizedBox(height: 12),
              if (_resumen!.vacio)
                _panelSinCombustibles()
              else
                for (final producto in _resumen!.productos) ...[
                  _tarjetaProducto(producto),
                  const SizedBox(height: 12),
                ],
            ],
          ],
        );
      },
    );
  }

  // =========================================================================
  // Cabecera
  // =========================================================================

  Widget _cabecera({required bool compacto}) {
    final titulos = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Combustibles',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 2),
        textoMetaCompras('Entradas, salidas y mermas por isotanque'),
      ],
    );

    final actualizar = IconButton(
      onPressed: _cargando ? null : _cargar,
      tooltip: 'Actualizar',
      icon: const Icon(Icons.refresh, size: 20),
      color: AppColors.textSecondary,
    );

    return panelCompras(
      children: [
        if (compacto) ...[
          Row(
            children: [
              Expanded(child: titulos),
              actualizar,
            ],
          ),
          const SizedBox(height: 10),
          Align(alignment: Alignment.centerLeft, child: _selectorPeriodo()),
        ] else
          Row(
            children: [
              Expanded(child: titulos),
              actualizar,
              const SizedBox(width: 4),
              _selectorPeriodo(),
            ],
          ),
      ],
    );
  }

  Widget _selectorPeriodo() {
    return PopupMenuButton<PeriodoCombustible>(
      tooltip: 'Periodo de combustibles',
      initialValue: _periodo,
      onSelected: _cambiarPeriodo,
      itemBuilder: (context) => [
        for (final opcion in PeriodoCombustible.values)
          PopupMenuItem<PeriodoCombustible>(
            value: opcion,
            child: Row(
              children: [
                Icon(
                  opcion == _periodo
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  size: 16,
                  color: opcion == _periodo
                      ? AppColors.primary
                      : AppColors.textLight,
                ),
                const SizedBox(width: 8),
                Text(
                  _etiquetaDeOpcion(opcion),
                  style: const TextStyle(fontSize: 13),
                ),
              ],
            ),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.calendar_today_outlined,
              size: 15,
              color: AppColors.textSecondary,
            ),
            const SizedBox(width: 8),
            Text(
              etiquetaDePeriodoCombustible(
                _periodo,
                inicioPersonalizado: _inicioPersonalizado,
                finPersonalizado: _finPersonalizado,
              ),
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(width: 4),
            const Icon(
              Icons.arrow_drop_down,
              size: 18,
              color: AppColors.textSecondary,
            ),
          ],
        ),
      ),
    );
  }

  String _etiquetaDeOpcion(PeriodoCombustible periodo) {
    switch (periodo) {
      case PeriodoCombustible.esteMes:
        return 'Este mes';
      case PeriodoCombustible.mesAnterior:
        return 'Mes anterior';
      case PeriodoCombustible.personalizado:
        return 'Rango personalizado…';
    }
  }

  // =========================================================================
  // Banda de cifras
  // =========================================================================

  Widget _bandaTotales(
    CombustibleTotales totales, {
    required String unidad,
    required bool compacto,
  }) {
    final cifras = <Widget>[
      cifraCompra(
        'Recibido',
        formatearCantidadCombustible(totales.recibido, unidad),
        helper:
            'Histórico: ${formatearCantidadCombustible(totales.recibidoTotal, unidad)}',
      ),
      cifraCompra(
        'Vendido',
        formatearCantidadCombustible(totales.vendido, unidad),
        helper:
            'Histórico: ${formatearCantidadCombustible(totales.vendidoTotal, unidad)}',
      ),
      cifraCompra(
        'Mermado',
        formatearCantidadCombustible(totales.mermado, unidad),
        helper:
            'Histórico: ${formatearCantidadCombustible(totales.mermadoTotal, unidad)}',
      ),
      cifraCompra(
        'Valor',
        formatearValorCombustible(totales.valor),
        helper: 'Existencia actual',
      ),
    ];

    if (compacto) {
      return panelCompras(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: cifras[0]),
              const SizedBox(width: 12),
              Expanded(child: cifras[1]),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: cifras[2]),
              const SizedBox(width: 12),
              Expanded(child: cifras[3]),
            ],
          ),
        ],
      );
    }

    return panelCompras(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < cifras.length; i++) ...[
              if (i > 0)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 14),
                  child: SizedBox(
                    height: 44,
                    child: VerticalDivider(
                      width: 1,
                      thickness: 1,
                      color: AppColors.border,
                    ),
                  ),
                ),
              Expanded(child: cifras[i]),
            ],
          ],
        ),
      ],
    );
  }

  // =========================================================================
  // Tarjeta por producto
  // =========================================================================

  /// Card del producto: cabecera, totales del producto y una card por tanque.
  Widget _tarjetaProducto(CombustibleProducto producto) {
    final unidad = unidadCombustibleDe(producto.um);

    final meta = [
      if (producto.sku.isNotEmpty) 'SKU ${producto.sku}',
      'Unidad $unidad',
    ].join(' · ');

    final textoDescuadre = textoDescuadreCombustible(
      descuadre: producto.descuadre,
      stockReal: producto.stockReal,
      existenciaTeorica: producto.existenciaTeorica,
      unidad: unidad,
    );
    final textoSinAsignar = textoSinAsignarCombustible(
      periodo: producto.sinAsignar,
      total: producto.sinAsignarTotal,
      unidad: unidad,
    );

    final mostrarInicial =
        _permisosListos &&
        _puedeRecibir &&
        mostrarExistenciaInicialCombustible(
          stockReal: producto.stockReal,
          inicialesPorIsotanque: producto.isotanques.map((i) => i.inicialTotal),
        );

    return panelCompras(
      children: [
        Text(
          producto.producto,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 2),
        textoMetaCompras(meta),
        const SizedBox(height: 14),
        _bloqueTotalesProducto(producto, unidad: unidad),
        const SizedBox(height: 14),
        if (producto.isotanques.isEmpty)
          _estadoVacio()
        else
          _tarjetasIsotanques(producto, unidad: unidad),
        if (textoDescuadre != null) ...[
          const SizedBox(height: 12),
          avisoCompras(textoDescuadre, icono: Icons.warning_amber_rounded),
        ],
        if (textoSinAsignar != null) ...[
          const SizedBox(height: 12),
          avisoCompras(textoSinAsignar, icono: Icons.alt_route),
        ],
        if (mostrarInicial) ...[
          const SizedBox(height: 14),
          _bloqueExistenciaInicial(producto),
        ],
      ],
    );
  }

  Widget _estadoVacio() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 18),
      decoration: BoxDecoration(
        color: AppColors.surfaceVariant,
        borderRadius: BorderRadius.circular(8),
      ),
      child: const Column(
        children: [
          Icon(
            Icons.local_gas_station_outlined,
            size: 26,
            color: AppColors.textLight,
          ),
          SizedBox(height: 8),
          Text(
            'Sin recepciones registradas',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AppColors.textPrimary,
            ),
          ),
          SizedBox(height: 4),
          Text(
            'Registra una compra con isotanque para empezar a controlar este '
            'combustible.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              height: 1.35,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  // =========================================================================
  // Totales del producto
  // =========================================================================

  /// Cifras del producto, rotuladas, dentro de su card.
  ///
  /// No es una tabla: son las cifras que antes cerraban la micro-tabla y ahora
  /// encabezan el producto. Se reparten en columnas según el ancho disponible
  /// para que ninguna se corte.
  Widget _bloqueTotalesProducto(
    CombustibleProducto producto, {
    required String unidad,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        tituloSeccionCompras('Totales del producto'),
        LayoutBuilder(
          builder: (context, constraints) {
            final cifras = <Widget>[
              cifraCompra(
                'Recibido',
                formatearCantidadCombustible(producto.recibido, unidad),
                helper:
                    'Histórico: '
                    '${formatearCantidadCombustible(producto.recibidoTotal, unidad)}',
              ),
              cifraCompra(
                'Vendido',
                formatearCantidadCombustible(producto.vendido, unidad),
                helper:
                    'Histórico: '
                    '${formatearCantidadCombustible(producto.vendidoTotal, unidad)}',
              ),
              cifraCompra(
                'Mermado',
                formatearCantidadCombustible(producto.mermado, unidad),
                helper:
                    'Histórico: '
                    '${formatearCantidadCombustible(producto.mermadoTotal, unidad)}',
              ),
              cifraCompra(
                'Existencia',
                formatearCantidadCombustible(
                  producto.existenciaTeorica,
                  unidad,
                ),
                helper:
                    'Real: '
                    '${formatearCantidadCombustible(producto.stockReal, unidad)}',
              ),
              cifraCompra(
                'Valor',
                formatearValorCombustible(producto.valor),
                helper: 'Existencia actual',
              ),
            ];
            final columnas = _columnasDeCifras(
              constraints.maxWidth,
              cifras.length,
            );
            final ancho =
                (constraints.maxWidth - (columnas - 1) * 12) / columnas;
            return Wrap(
              spacing: 12,
              runSpacing: 14,
              children: [
                for (final cifra in cifras)
                  SizedBox(width: ancho, child: cifra),
              ],
            );
          },
        ),
      ],
    );
  }

  /// Columnas que caben para una cifra sin cortarla (~120 px por columna).
  int _columnasDeCifras(double ancho, int total) {
    final deseadas = ancho < comprasAnchoCompacto
        ? 2
        : ancho <= comprasAnchoExpandido
        ? 3
        : 5;
    final posibles = ancho ~/ (120 + 12);
    var columnas = deseadas < posibles ? deseadas : posibles;
    if (columnas < 1) columnas = 1;
    return columnas > total ? total : columnas;
  }

  // =========================================================================
  // Tarjetas por isotanque
  // =========================================================================

  /// Una card por isotanque: 1 columna en móvil, 2 en tablet y 3 en PC.
  ///
  /// Sin tabla y sin scroll horizontal: las cards se reparten en filas de
  /// `Expanded` y sobran huecos cuando la última fila queda incompleta.
  Widget _tarjetasIsotanques(
    CombustibleProducto producto, {
    required String unidad,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columnas = _columnasDeTarjetas(constraints.maxWidth);
        final tarjetas = <Widget>[
          for (final isotanque in producto.isotanques)
            _cardIsotanque(producto, isotanque, unidad: unidad),
        ];
        final filas = <Widget>[];
        for (var i = 0; i < tarjetas.length; i += columnas) {
          final fin = i + columnas > tarjetas.length
              ? tarjetas.length
              : i + columnas;
          final faltan = columnas - (fin - i);
          if (filas.isNotEmpty) filas.add(const SizedBox(height: 12));
          filas.add(
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var j = i; j < fin; j++) ...[
                  if (j > i) const SizedBox(width: 12),
                  Expanded(child: tarjetas[j]),
                ],
                for (var k = 0; k < faltan; k++) ...[
                  const SizedBox(width: 12),
                  const Expanded(child: SizedBox.shrink()),
                ],
              ],
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: filas,
        );
      },
    );
  }

  /// Por debajo de este ancho una card de isotanque se apila en una columna.
  static const double _anchoMinimoTarjeta = 300;

  int _columnasDeTarjetas(double ancho) {
    final deseadas = ancho < comprasAnchoCompacto
        ? 1
        : ancho <= comprasAnchoExpandido
        ? 2
        : 3;
    final posibles = (ancho + 12) ~/ (_anchoMinimoTarjeta + 12);
    var columnas = deseadas < posibles ? deseadas : posibles;
    if (columnas < 1) columnas = 1;
    return columnas;
  }

  /// Card de un isotanque: nombre, chip «Liquidado», cifras y sus acciones.
  Widget _cardIsotanque(
    CombustibleProducto producto,
    CombustibleIsotanque isotanque, {
    required String unidad,
  }) {
    final liquidado = _estaLiquidado(producto.idProducto, isotanque.isotanque);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.local_gas_station_outlined,
                size: 16,
                color: AppColors.textSecondary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  isotanque.isotanque,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              if (liquidado) ...[
                const SizedBox(width: 6),
                pastillaCompras(
                  'Liquidado',
                  denso: true,
                  color: AppColors.success,
                  icono: Icons.check_circle_outline,
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          _cifrasEnDosColumnas([
            (
              'Recibido',
              formatearCantidadCombustible(isotanque.recibido, unidad),
            ),
            (
              'Vendido',
              formatearCantidadCombustible(isotanque.vendido, unidad),
            ),
            (
              'Mermado',
              formatearCantidadCombustible(isotanque.mermado, unidad),
            ),
            (
              'Existencia',
              formatearCantidadCombustible(isotanque.existenciaTeorica, unidad),
            ),
            ('Valor', formatearValorCombustible(isotanque.valor)),
          ]),
          _accionesIsotanque(producto, isotanque),
        ],
      ),
    );
  }

  /// «Existencia inicial» se queda a nivel de producto.
  ///
  /// Su caso es el combustible que ya estaba en los almacenes antes de
  /// controlarse por isotanque: cuando todavía no hay tanque, o ninguno tiene
  /// inicial, y solo se puede asignar una vez por tanque.
  Widget _bloqueExistenciaInicial(CombustibleProducto producto) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surfaceVariant,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Existencia inicial',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          textoMetaCompras(
            'Es del producto, no de un isotanque: sirve para el combustible que '
            'ya estaba en los almacenes antes de controlarse por tanque y solo '
            'se puede asignar una vez por isotanque.',
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              onPressed: () => _abrirExistenciaInicial(producto),
              child: const Text('Asignar existencia inicial'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _cifrasEnDosColumnas(List<(String, String)> cifras) {
    final filas = <Widget>[];
    for (var i = 0; i < cifras.length; i += 2) {
      if (i > 0) filas.add(const SizedBox(height: 10));
      filas.add(
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: cifraCompra(cifras[i].$1, cifras[i].$2)),
            const SizedBox(width: 12),
            Expanded(
              child: i + 1 < cifras.length
                  ? cifraCompra(cifras[i + 1].$1, cifras[i + 1].$2)
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      );
    }
    return Column(children: filas);
  }

  // =========================================================================
  // Acciones del isotanque
  // =========================================================================

  /// Acciones de **ese** isotanque, sin preguntar sobre qué tanque actuar.
  ///
  /// Lo que antes resolvía la barra única del producto (permisos y motivo del
  /// preview de liquidación) se calcula aquí con un solo estado: un botón
  /// deshabilitado siempre lleva su motivo escrito al lado, nunca queda como
  /// botón muerto. «Liquidar» es de la fase 7.
  Widget _accionesIsotanque(
    CombustibleProducto producto,
    CombustibleIsotanque isotanque,
  ) {
    final puedeRecibir = _permisosListos && _puedeRecibir;
    final puedeMermar = _permisosListos && _puedeMermar;
    final decision = _decisionIsotanque(producto, isotanque);

    final motivos = <String>[
      if (!_permisosListos) 'Comprobando tus permisos de escritura…',
      if (_permisosListos && !_puedeRecibir)
        'Recibir más necesita rol de gerente o dueño.',
      if (_permisosListos && !_puedeMermar)
        'Mermar necesita rol de gerente o dueño.',
      if (_permisosListos && !_puedeLiquidar)
        'Liquidar necesita rol de gerente, dueño o superadministrador.',
      // El motivo del preview solo se añade cuando el rol sí permite liquidar:
      // si no, ya está dicho arriba y repetirlo confunde.
      if (_permisosListos &&
          _puedeLiquidar &&
          !decision.habilitado &&
          decision.motivo != null)
        decision.motivo!,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        const Divider(height: 1, thickness: 1, color: AppColors.border),
        const SizedBox(height: 4),
        Wrap(
          spacing: 6,
          runSpacing: 0,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton(
              onPressed: () => _abrirDetalle(producto, isotanque),
              child: const Text('Detalle'),
            ),
            OutlinedButton(
              onPressed: puedeMermar
                  ? () => _abrirMermar(producto, isotanque)
                  : null,
              child: const Text('Mermar'),
            ),
            OutlinedButton(
              onPressed: puedeRecibir
                  ? () => _abrirRecibirMas(
                      producto,
                      isotanqueInicial: isotanque.isotanque,
                    )
                  : null,
              child: const Text('Recibir más'),
            ),
            FilledButton(
              onPressed: decision.habilitado
                  ? () => _abrirLiquidar(producto, isotanque)
                  : null,
              child: const Text('Liquidar'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        for (final motivo in motivos) _motivoDeshabilitado(motivo),
      ],
    );
  }

  Widget _motivoDeshabilitado(String texto) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: Icon(
              Icons.lock_outline,
              size: 12,
              color: AppColors.textLight,
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              texto,
              style: const TextStyle(
                fontSize: 11,
                height: 1.3,
                color: AppColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _abrirDetalle(
    CombustibleProducto producto,
    CombustibleIsotanque isotanque,
  ) async {
    await showCombustibleDetalleSheet(
      context: context,
      idTienda: widget.idTienda,
      producto: producto,
      isotanque: isotanque,
    );
  }

  Future<void> _abrirMermar(
    CombustibleProducto producto,
    CombustibleIsotanque isotanque,
  ) async {
    final resultado = await showCombustibleMermarDialog(
      context: context,
      idTienda: widget.idTienda,
      producto: producto,
      isotanque: isotanque.isotanque,
    );
    if (!mounted) return;
    await _refrescarConResultado(
      resultado,
      unidad: unidadCombustibleDe(producto.um),
    );
  }

  Future<void> _abrirExistenciaInicial(CombustibleProducto producto) async {
    final resultado = await showCombustibleInicialDialog(
      context: context,
      idTienda: widget.idTienda,
      producto: producto,
    );
    if (!mounted) return;
    await _refrescarConResultado(
      resultado,
      unidad: unidadCombustibleDe(producto.um),
    );
  }

  /// «Recibir más» del isotanque de la card: el formulario abre con ese
  /// isotanque ya escrito (y su chip marcado), sin preguntar cuál.
  ///
  /// Si el producto tiene una compra con pendiente, primero ofrece recibirla
  /// por el camino normal (que cierra el vínculo): duplicar ese flujo con una
  /// entrada libre dejaría el pendiente sin cerrar.
  Future<void> _abrirRecibirMas(
    CombustibleProducto producto, {
    String? isotanqueInicial,
  }) async {
    if (_verificandoPendiente) return;
    setState(() => _verificandoPendiente = true);

    CompraPendienteCombustible? pendiente;
    try {
      pendiente = await CombustibleService.compraPendienteDelProducto(
        idTienda: widget.idTienda,
        idProducto: producto.idProducto,
      );
    } finally {
      if (mounted) setState(() => _verificandoPendiente = false);
    }
    if (!mounted) return;

    final camino = pendiente == null
        ? _CaminoRecepcion.libre
        : await _preguntarCompraPendiente(producto, pendiente);
    if (!mounted) return;

    switch (camino) {
      case _CaminoRecepcion.cancelar:
        return;
      case _CaminoRecepcion.recepcion:
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const InventoryReceptionScreen(),
          ),
        );
        if (!mounted) return;
        // La recepción pudo mover el stock: se relee el resumen al volver.
        await _cargar();
        return;
      case _CaminoRecepcion.libre:
        break;
    }

    final resultado = await showCombustibleRecibirMasDialog(
      context: context,
      idTienda: widget.idTienda,
      producto: producto,
      isotanqueInicial: isotanqueInicial,
    );
    if (!mounted) return;
    await _refrescarConResultado(
      resultado,
      unidad: unidadCombustibleDe(producto.um),
    );
  }

  Future<_CaminoRecepcion> _preguntarCompraPendiente(
    CombustibleProducto producto,
    CompraPendienteCombustible pendiente,
  ) async {
    final unidad = unidadCombustibleDe(producto.um);
    final isotanque = (pendiente.isotanque ?? '').trim();
    final respuesta = await showDialog<_CaminoRecepcion>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Este combustible tiene una compra pendiente'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 470),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              textoMetaCompras(
                'La ${pendiente.referencia} tiene '
                '${formatearCantidadCombustible(pendiente.pendiente, unidad)} de '
                '${producto.producto} pendientes de recibir'
                '${isotanque.isEmpty ? '' : ' (isotanque $isotanque)'}.',
              ),
              const SizedBox(height: 8),
              textoMetaCompras(
                'Regístrala desde Recepción para que el vínculo con la compra se '
                'cierre y el isotanque se actualice por ese camino. «Entrada '
                'libre» es para combustible que no viene de una compra.',
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () =>
                Navigator.of(context).pop(_CaminoRecepcion.cancelar),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(_CaminoRecepcion.libre),
            child: const Text('Entrada libre'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(context).pop(_CaminoRecepcion.recepcion),
            child: const Text('Ir a Recepción'),
          ),
        ],
      ),
    );
    return respuesta ?? _CaminoRecepcion.cancelar;
  }

  /// «Liquidar»: abre el diálogo con el periodo y **ese** isotanque ya fijados.
  ///
  /// La decisión es del tanque, no del producto: si T-02 no tiene ventas
  /// pendientes, su botón queda deshabilitado aunque T-01 sí liquide. Al volver,
  /// se recarga el resumen y el preview: el chip «Liquidado» y el motivo del
  /// botón son datos del servidor.
  Future<void> _abrirLiquidar(
    CombustibleProducto producto,
    CombustibleIsotanque isotanque,
  ) async {
    final decision = _decisionIsotanque(producto, isotanque);
    if (!decision.habilitado) return;

    final rango = _rangoActual();
    final resultado = await showCombustibleLiquidacionDialog(
      context: context,
      idTienda: widget.idTienda,
      producto: producto,
      isotanque: isotanque.isotanque,
      desde: rango.desde,
      hasta: rango.hasta,
      esDueno: _esDueno,
    );
    if (!mounted || resultado == null) return;

    await _cargar();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(mensajeResultadoLiquidacionCombustible(resultado)),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 6),
      ),
    );
  }

  /// Refresca el resumen y muestra el resultado real de la RPC.
  ///
  /// Nada de optimismo: si el servidor dijo `idempotent_replay` se cuenta como
  /// reintento («ya se había registrado»), no como una operación nueva.
  Future<void> _refrescarConResultado(
    Map<String, dynamic>? resultado, {
    required String unidad,
  }) async {
    if (resultado == null) return; // cancelado: no hay nada que refrescar
    await _cargar();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(mensajeResultadoCombustible(resultado, unidad: unidad)),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 5),
      ),
    );
  }

  Widget _panelError() {
    return panelCompras(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.error_outline, size: 20, color: AppColors.error),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                'No se pudo cargar la información de combustibles.',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          _error ?? '',
          style: const TextStyle(
            fontSize: 12,
            height: 1.35,
            color: AppColors.textSecondary,
          ),
        ),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            onPressed: _cargar,
            child: const Text('Reintentar'),
          ),
        ),
      ],
    );
  }

  Widget _panelSinCombustibles() {
    return panelCompras(
      children: [
        const Row(
          children: [
            Icon(
              Icons.local_gas_station_outlined,
              size: 20,
              color: AppColors.textSecondary,
            ),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Sin combustibles configurados',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        textoMetaCompras(
          'Marca un producto como combustible para verlo en esta pestaña.',
        ),
      ],
    );
  }

  String _unidadDe(CombustibleResumen resumen) {
    if (resumen.productos.isEmpty) return unidadCombustiblePorDefecto;
    return unidadCombustibleDe(resumen.productos.first.um);
  }
}
