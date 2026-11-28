import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../models/combustible.dart';
import '../../services/combustible_service.dart';
import '../../services/permissions_service.dart';
import '../../utils/combustible_acciones.dart';
import '../../utils/combustible_liquidacion.dart';
import '../../utils/formato_combustible.dart';
import '../../widgets/combustible/combustible_detalle_sheet.dart';
import '../../widgets/combustible/combustible_dialogos_comunes.dart';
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
/// «Liquidar» (fase 7) se apoya en el preview del servidor: si no hay ventas
/// pendientes, si ya se liquidaron o si la venta es mixta, el botón queda
/// deshabilitado con el motivo escrito. La fila del isotanque lleva el chip
/// «Liquidado» solo cuando el servidor confirma ventas ya liquidadas.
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
        )] = item.estado;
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

  /// Estado de liquidación del producto, ya con lo que se sabe del servidor.
  DecisionLiquidacionCombustible _decisionLiquidacion(
    CombustibleProducto producto,
  ) {
    final estados = <EstadoLiquidacionIsotanque>[
      for (final isotanque in producto.isotanques)
        _estadoLiquidacion(producto.idProducto, isotanque.isotanque) ??
            EstadoLiquidacionIsotanque(isotanque: isotanque.isotanque),
    ];
    return decidirLiquidacionCombustible(
      permisosListos: _permisosListos,
      puedeLiquidarRol: _puedeLiquidar,
      estados: estados,
      comprobando: _cargandoLiquidacion,
    );
  }

  Future<void> _cambiarPeriodo(PeriodoCombustible modo) async {
    if (modo == PeriodoCombustible.personalizado) {
      final ahora = DateTime.now();
      final inicio = _inicioPersonalizado ?? DateTime(ahora.year, ahora.month, 1);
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
                  _tarjetaProducto(producto, tamano: tamano),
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
                Text(_etiquetaDeOpcion(opcion), style: const TextStyle(fontSize: 13)),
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
        helper: 'Histórico: ${formatearCantidadCombustible(totales.recibidoTotal, unidad)}',
      ),
      cifraCompra(
        'Vendido',
        formatearCantidadCombustible(totales.vendido, unidad),
        helper: 'Histórico: ${formatearCantidadCombustible(totales.vendidoTotal, unidad)}',
      ),
      cifraCompra(
        'Mermado',
        formatearCantidadCombustible(totales.mermado, unidad),
        helper: 'Histórico: ${formatearCantidadCombustible(totales.mermadoTotal, unidad)}',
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

  Widget _tarjetaProducto(
    CombustibleProducto producto, {
    required ComprasTamano tamano,
  }) {
    final unidad = unidadCombustibleDe(producto.um);
    final compacto = tamano == ComprasTamano.compacto;
    final mostrarValor = tamano == ComprasTamano.expandido;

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
        const SizedBox(height: 12),
        if (producto.isotanques.isEmpty)
          _estadoVacio()
        else if (compacto)
          _isotanquesCompactos(producto, unidad: unidad)
        else
          _tablaIsotanques(
            producto,
            unidad: unidad,
            mostrarValor: mostrarValor,
          ),
        if (textoDescuadre != null) ...[
          const SizedBox(height: 12),
          avisoCompras(
            textoDescuadre,
            icono: Icons.warning_amber_rounded,
          ),
        ],
        if (textoSinAsignar != null) ...[
          const SizedBox(height: 12),
          avisoCompras(textoSinAsignar, icono: Icons.alt_route),
        ],
        _acciones(producto),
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
  // Micro-tabla (PC / tablet)
  // =========================================================================

  Widget _tablaIsotanques(
    CombustibleProducto producto, {
    required String unidad,
    required bool mostrarValor,
  }) {
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: AppColors.border)),
          ),
          child: _filaColumnas(
            nombre: 'Isotanque',
            recibido: 'Recibido',
            vendido: 'Vendido',
            mermado: 'Mermado',
            existencia: 'Existencia',
            valor: mostrarValor ? 'Valor' : null,
            encabezado: true,
          ),
        ),
        for (final isotanque in producto.isotanques)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 2),
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: AppColors.border)),
            ),
            child: _filaColumnas(
              nombre: isotanque.isotanque,
              recibido: formatearCantidadCombustible(isotanque.recibido, unidad),
              vendido: formatearCantidadCombustible(isotanque.vendido, unidad),
              mermado: formatearCantidadCombustible(isotanque.mermado, unidad),
              existencia: formatearCantidadCombustible(
                isotanque.existenciaTeorica,
                unidad,
              ),
              valor: mostrarValor
                  ? formatearValorCombustible(isotanque.valor)
                  : null,
              liquidado: _estaLiquidado(
                producto.idProducto,
                isotanque.isotanque,
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 2),
          child: _filaColumnas(
            nombre: 'Total',
            recibido: formatearCantidadCombustible(producto.recibido, unidad),
            vendido: formatearCantidadCombustible(producto.vendido, unidad),
            mermado: formatearCantidadCombustible(producto.mermado, unidad),
            existencia: formatearCantidadCombustible(
              producto.existenciaTeorica,
              unidad,
            ),
            valor: mostrarValor
                ? formatearValorCombustible(producto.valor)
                : null,
            fuerte: true,
          ),
        ),
      ],
    );
  }

  Widget _filaColumnas({
    required String nombre,
    required String recibido,
    required String vendido,
    required String mermado,
    required String existencia,
    String? valor,
    bool encabezado = false,
    bool fuerte = false,
    bool liquidado = false,
  }) {
    final estilo = TextStyle(
      fontSize: encabezado ? 11 : 13,
      fontWeight: encabezado
          ? FontWeight.w600
          : (fuerte ? FontWeight.w700 : FontWeight.w400),
      color: encabezado ? AppColors.textSecondary : AppColors.textPrimary,
      fontFeatures: encabezado
          ? null
          : const [FontFeature.tabularFigures()],
    );

    Widget celda(String texto, {bool izquierda = false}) {
      return Expanded(
        flex: izquierda ? 3 : 2,
        child: Text(
          texto,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: izquierda ? TextAlign.left : TextAlign.right,
          style: estilo,
        ),
      );
    }

    return Row(
      children: [
        Expanded(
          flex: 3,
          child: Row(
            children: [
              Flexible(
                child: Text(
                  nombre,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: estilo,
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
        ),
        celda(recibido),
        celda(vendido),
        celda(mermado),
        celda(existencia),
        if (valor != null) celda(valor),
      ],
    );
  }

  // =========================================================================
  // Tarjetas por isotanque (móvil)
  // =========================================================================

  Widget _isotanquesCompactos(
    CombustibleProducto producto, {
    required String unidad,
  }) {
    return Column(
      children: [
        for (final isotanque in producto.isotanques) ...[
          Container(
            width: double.infinity,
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
                    Flexible(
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
                    if (_estaLiquidado(
                      producto.idProducto,
                      isotanque.isotanque,
                    )) ...[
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
                    formatearCantidadCombustible(
                      isotanque.existenciaTeorica,
                      unidad,
                    ),
                  ),
                  ('Valor', formatearValorCombustible(isotanque.valor)),
                ]),
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
        Container(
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
                'Total del producto',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 10),
              _cifrasEnDosColumnas([
                ('Recibido', formatearCantidadCombustible(producto.recibido, unidad)),
                ('Vendido', formatearCantidadCombustible(producto.vendido, unidad)),
                ('Mermado', formatearCantidadCombustible(producto.mermado, unidad)),
                (
                  'Existencia',
                  formatearCantidadCombustible(producto.existenciaTeorica, unidad),
                ),
                ('Valor', formatearValorCombustible(producto.valor)),
              ]),
            ],
          ),
        ),
      ],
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

  /// Barra de acciones de la tarjeta.
  ///
  /// Qué se puede hacer depende del rol y de si el producto ya tiene isotanques:
  /// un botón deshabilitado siempre lleva su motivo escrito al lado, nunca queda
  /// como botón muerto. «Liquidar» es de la fase 7.
  Widget _acciones(CombustibleProducto producto) {
    final sinIsotanques = producto.isotanques.isEmpty;
    final puedeRecibir = _permisosListos && _puedeRecibir;
    final puedeMermar = _permisosListos && _puedeMermar && !sinIsotanques;
    final puedeDetalle = !sinIsotanques;
    final decision = _decisionLiquidacion(producto);
    final mostrarInicial =
        puedeRecibir &&
        mostrarExistenciaInicialCombustible(
          stockReal: producto.stockReal,
          inicialesPorIsotanque: producto.isotanques.map((i) => i.inicialTotal),
        );

    final motivos = <String>[
      if (!_permisosListos) 'Comprobando tus permisos de escritura…',
      if (_permisosListos && !_puedeRecibir)
        'Recibir más y asignar existencia inicial necesitan rol de gerente o '
            'dueño.',
      if (_permisosListos && !_puedeMermar)
        'Mermar necesita rol de gerente o dueño.',
      if (_permisosListos && !_puedeLiquidar)
        'Liquidar necesita rol de gerente, dueño o superadministrador.',
      if (sinIsotanques)
        'Este combustible todavía no tiene operaciones en un isotanque.',
      // El motivo del preview solo se añade cuando el rol sí permite liquidar:
      // si no, ya está dicho arriba y repetirlo confunde.
      if (_permisosListos &&
          _puedeLiquidar &&
          !sinIsotanques &&
          !decision.habilitado &&
          decision.motivo != null)
        decision.motivo!,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        const Divider(height: 1, thickness: 1, color: AppColors.border),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton(
              onPressed: puedeDetalle ? () => _abrirDetalle(producto) : null,
              child: const Text('Detalle'),
            ),
            if (mostrarInicial)
              OutlinedButton(
                onPressed: () => _abrirExistenciaInicial(producto),
                child: const Text('Existencia inicial'),
              ),
            OutlinedButton(
              onPressed: puedeMermar ? () => _abrirMermar(producto) : null,
              child: const Text('Mermar'),
            ),
            OutlinedButton(
              onPressed: puedeRecibir ? () => _abrirRecibirMas(producto) : null,
              child: const Text('Recibir más'),
            ),
            FilledButton(
              onPressed: decision.habilitado
                  ? () => _abrirLiquidar(producto)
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
            child: Icon(Icons.lock_outline, size: 12, color: AppColors.textLight),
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

  Future<void> _abrirDetalle(CombustibleProducto producto) async {
    final isotanque = await _resolverIsotanque(producto, 'Detalle');
    if (isotanque == null || !mounted) return;
    await showCombustibleDetalleSheet(
      context: context,
      idTienda: widget.idTienda,
      producto: producto,
      isotanque: isotanque,
    );
  }

  Future<void> _abrirMermar(CombustibleProducto producto) async {
    final isotanque = await _resolverIsotanque(producto, 'Mermar');
    if (isotanque == null || !mounted) return;
    final resultado = await showCombustibleMermarDialog(
      context: context,
      idTienda: widget.idTienda,
      producto: producto,
      isotanque: isotanque.isotanque,
    );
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
    await _refrescarConResultado(
      resultado,
      unidad: unidadCombustibleDe(producto.um),
    );
  }

  /// «Recibir más». Si el producto tiene una compra con pendiente, primero
  /// ofrece recibirla por el camino normal (que cierra el vínculo): duplicar ese
  /// flujo con una entrada libre dejaría el pendiente sin cerrar.
  Future<void> _abrirRecibirMas(CombustibleProducto producto) async {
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
    );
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
            onPressed: () => Navigator.of(context).pop(_CaminoRecepcion.cancelar),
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

  /// Isotanque sobre el que actuar: el único, o el que elija el usuario.
  Future<CombustibleIsotanque?> _resolverIsotanque(
    CombustibleProducto producto,
    String accion,
  ) async {
    final isotanques = producto.isotanques;
    if (isotanques.isEmpty) return null;
    if (isotanques.length == 1) return isotanques.first;
    final elegido = await elegirIsotanqueCombustible(
      context: context,
      isotanques: isotanques,
      producto: producto.producto,
      unidad: unidadCombustibleDe(producto.um),
      titulo: '$accion · ¿qué isotanque?',
    );
    if (elegido == null) return null;
    for (final isotanque in isotanques) {
      if (isotanque.isotanque == elegido) return isotanque;
    }
    return null;
  }

  /// «Liquidar»: abre el diálogo con el periodo y el isotanque ya fijados.
  ///
  /// Si el producto tiene varios tanques, solo se ofrecen los que el preview da
  /// por liquidables. Al volver, se recarga el resumen **y** el preview: el chip
  /// «Liquidado» y el motivo del botón son datos del servidor.
  Future<void> _abrirLiquidar(CombustibleProducto producto) async {
    final decision = _decisionLiquidacion(producto);
    if (!decision.habilitado) return;

    final candidatos = <CombustibleIsotanque>[
      for (final isotanque in producto.isotanques)
        if (decision.isotanques.isEmpty ||
            decision.isotanques.contains(isotanque.isotanque))
          isotanque,
    ];
    if (candidatos.isEmpty) return;

    CombustibleIsotanque elegido = candidatos.first;
    if (candidatos.length > 1) {
      final nombre = await elegirIsotanqueCombustible(
        context: context,
        isotanques: candidatos,
        producto: producto.producto,
        unidad: unidadCombustibleDe(producto.um),
        titulo: 'Liquidar · ¿qué isotanque?',
      );
      if (nombre == null || !mounted) return;
      elegido = candidatos.firstWhere(
        (isotanque) => isotanque.isotanque == nombre,
        orElse: () => candidatos.first,
      );
    }

    final rango = _rangoActual();
    final resultado = await showCombustibleLiquidacionDialog(
      context: context,
      idTienda: widget.idTienda,
      producto: producto,
      isotanque: elegido.isotanque,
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