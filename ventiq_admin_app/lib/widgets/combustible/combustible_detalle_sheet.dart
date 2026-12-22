/// Detalle de un isotanque: cifras y tabla de operaciones (fase 6).
///
/// Se abre como `Dialog` en PC y como hoja completa en móvil, con las mismas
/// piezas. Las cifras de cabecera salen del resumen que ya está en pantalla y
/// las filas de `fn_combustible_detalle`: aquí no se calcula ningún saldo.
library;

import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../models/combustible.dart';
import '../../screens/compras/compras_widgets.dart';
import '../../services/combustible_service.dart';
import '../../services/export_service.dart';
import '../../utils/combustible_acciones.dart';
import '../../utils/formato_combustible.dart';

/// Abre el detalle. No devuelve nada: es de solo lectura.
Future<void> showCombustibleDetalleSheet({
  required BuildContext context,
  required int idTienda,
  required CombustibleProducto producto,
  required CombustibleIsotanque isotanque,
}) {
  final contenido = CombustibleDetalleContenido(
    idTienda: idTienda,
    producto: producto,
    isotanque: isotanque,
  );
  final ancho = MediaQuery.sizeOf(context).width;
  if (ancho >= comprasAnchoCompacto) {
    return showDialog<void>(
      context: context,
      builder: (_) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760, maxHeight: 640),
          child: contenido,
        ),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => FractionallySizedBox(
      heightFactor: 0.92,
      child: contenido,
    ),
  );
}

class CombustibleDetalleContenido extends StatefulWidget {
  const CombustibleDetalleContenido({
    super.key,
    required this.idTienda,
    required this.producto,
    required this.isotanque,
  });

  final int idTienda;
  final CombustibleProducto producto;
  final CombustibleIsotanque isotanque;

  @override
  State<CombustibleDetalleContenido> createState() =>
      _CombustibleDetalleContenidoState();
}

class _CombustibleDetalleContenidoState
    extends State<CombustibleDetalleContenido> {
  CombustibleDetalle? _detalle;
  bool _cargando = true;
  String? _error;
  String _filtro = 'todas';

  String get _unidad => unidadCombustibleDe(widget.producto.um);

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  Future<void> _cargar() async {
    setState(() {
      _cargando = true;
      _error = null;
    });
    try {
      // Histórico completo: el detalle tiene que explicar el saldo, no solo el
      // periodo que está mirando la tarjeta.
      final detalle = await CombustibleService.detalle(
        idTienda: widget.idTienda,
        idProducto: widget.producto.idProducto,
        isotanque: widget.isotanque.isotanque,
      );
      if (!mounted) return;
      setState(() {
        _detalle = detalle;
        _cargando = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _cargando = false;
        _error = mensajeErrorCombustible(e.toString());
      });
    }
  }

  List<CombustibleMovimiento> get _movimientos {
    final todos = _detalle?.movimientos ?? const <CombustibleMovimiento>[];
    if (_filtro == 'todas') return todos;
    return todos.where((m) => m.tipo == _filtro).toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final compacto = MediaQuery.sizeOf(context).width < comprasAnchoCompacto;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _cabecera(),
        const Divider(height: 1, thickness: 1, color: AppColors.border),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _cifras(),
                const SizedBox(height: 14),
                _filtros(),
                const SizedBox(height: 8),
                if (_cargando)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 32),
                    child: Center(
                      child: CircularProgressIndicator(color: AppColors.primary),
                    ),
                  )
                else if (_error != null)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      avisoCompras(_error!),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          onPressed: _cargar,
                          child: const Text('Reintentar'),
                        ),
                      ),
                    ],
                  )
                else
                  _tabla(compacto: compacto),
                const SizedBox(height: 14),
                _notaFifo(),
              ],
            ),
          ),
        ),
        const Divider(height: 1, thickness: 1, color: AppColors.border),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cerrar'),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _exportar() async {
    final movs = _movimientos;
    final iso = widget.isotanque;
    await ExportService().exportIsotanqueFlujoExcel(
      context: context,
      isotanque: iso.isotanque,
      producto: widget.producto.producto,
      sku: widget.producto.sku,
      unidad: _unidad,
      existenciaTeorica: iso.existenciaTeorica,
      recibidoTotal: iso.recibidoTotal,
      vendidoTotal: iso.vendidoTotal,
      mermadoTotal: iso.mermadoTotal,
      inicialTotal: iso.inicialTotal,
      movimientos: [
        for (final m in movs)
          {
            'fecha': m.fecha == null ? '—' : formatearFechaHora(m.fecha!),
            'tipo': etiquetaTipoMovimiento(m.tipo),
            'cantidad': m.cantidad,
            'operacion': m.idOperacion == null ? '—' : '#${m.idOperacion}',
            'estado': m.cancelada ? 'Cancelada' : 'Activa',
            'autor': m.autor,
            'nota': m.nota,
          },
      ],
    );
  }

  Widget _cabecera() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 8, 10),
      child: Row(
        children: [
          const Icon(
            Icons.local_gas_station,
            size: 20,
            color: AppColors.primary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Isotanque ${widget.isotanque.isotanque} · '
                  '${widget.producto.producto}',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                textoMetaCompras(
                  widget.producto.sku.isEmpty
                      ? 'Histórico completo de operaciones'
                      : 'SKU ${widget.producto.sku} · Histórico completo',
                ),
              ],
            ),
          ),
          if (!_cargando && _error == null)
            TextButton.icon(
              onPressed: _exportar,
              icon: const Icon(Icons.download_outlined, size: 18),
              label: const Text('Exportar'),
            ),
          IconButton(
            onPressed: () => Navigator.of(context).pop(),
            tooltip: 'Cerrar',
            icon: const Icon(Icons.close, size: 20),
            color: AppColors.textSecondary,
          ),
        ],
      ),
    );
  }

  Widget _cifras() {
    final iso = widget.isotanque;
    final cifras = <Widget>[
      cifraCompra(
        'Existencia teórica',
        formatearCantidadCombustible(iso.existenciaTeorica, _unidad),
        destacada: true,
      ),
      cifraCompra(
        'Recibido',
        formatearCantidadCombustible(iso.recibidoTotal, _unidad),
      ),
      cifraCompra(
        'Vendido',
        formatearCantidadCombustible(iso.vendidoTotal, _unidad),
      ),
      cifraCompra(
        'Mermado',
        formatearCantidadCombustible(iso.mermadoTotal, _unidad),
      ),
    ];
    if (iso.inicialTotal > 0) {
      cifras.add(
        cifraCompra(
          'Inicial',
          formatearCantidadCombustible(iso.inicialTotal, _unidad),
        ),
      );
    }
    return Wrap(
      spacing: 24,
      runSpacing: 12,
      children: [for (final cifra in cifras) cifra],
    );
  }

  Widget _filtros() {
    final opciones = <(String, String)>[
      ('todas', 'Todas'),
      ('recepcion', 'Recepciones'),
      ('venta', 'Ventas'),
      ('merma', 'Mermas'),
      if (widget.isotanque.inicialTotal > 0) ('inicial', 'Inicial'),
    ];
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        for (final opcion in opciones)
          ChoiceChip(
            label: Text(opcion.$2, style: const TextStyle(fontSize: 12)),
            selected: _filtro == opcion.$1,
            onSelected: (_) => setState(() => _filtro = opcion.$1),
          ),
      ],
    );
  }

  Widget _tabla({required bool compacto}) {
    final movimientos = _movimientos;
    if (movimientos.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Column(
          children: [
            const Icon(
              Icons.receipt_long_outlined,
              size: 26,
              color: AppColors.textLight,
            ),
            const SizedBox(height: 8),
            Text(
              _filtro == 'todas'
                  ? 'Sin operaciones en este isotanque.'
                  : 'Sin operaciones de este tipo.',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 13,
                color: AppColors.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      );
    }

    if (compacto) {
      return Column(
        children: [
          for (final movimiento in movimientos)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: AppColors.border)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        formatearFecha(movimiento.fecha),
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 8),
                      chipTipoMovimiento(movimiento.tipo),
                      if (movimiento.cancelada) ...[
                        const SizedBox(width: 6),
                        pastillaCompras(
                          'Cancelada',
                          color: AppColors.error,
                          icono: Icons.block,
                          denso: true,
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Text(
                        _cantidadConSigno(movimiento),
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: _colorCantidad(movimiento),
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _operacionYAutor(movimiento),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.right,
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      );
    }

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: AppColors.border)),
          ),
          child: Row(
            children: [
              _celda('Fecha', flex: 2, encabezado: true),
              _celda('Tipo', flex: 3, encabezado: true),
              _celda('Cantidad', flex: 3, encabezado: true, derecha: true),
              _celda('Operación', flex: 2, encabezado: true),
              _celda('Autor', flex: 4, encabezado: true),
            ],
          ),
        ),
        for (final movimiento in movimientos)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 9),
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: AppColors.border)),
            ),
            child: Row(
              children: [
                _celda(formatearFecha(movimiento.fecha), flex: 2),
                Expanded(
                  flex: 3,
                  child: Row(
                    children: [
                      Flexible(child: chipTipoMovimiento(movimiento.tipo)),
                      if (movimiento.cancelada) ...[
                        const SizedBox(width: 6),
                        pastillaCompras(
                          'Cancelada',
                          color: AppColors.error,
                          icono: Icons.block,
                          denso: true,
                        ),
                      ],
                    ],
                  ),
                ),
                Expanded(
                  flex: 3,
                  child: Text(
                    _cantidadConSigno(movimiento),
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: _colorCantidad(movimiento),
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                _celda(
                  movimiento.idOperacion == null
                      ? '—'
                      : '#${movimiento.idOperacion}',
                  flex: 2,
                ),
                _celda(
                  movimiento.autor.isEmpty ? '—' : movimiento.autor,
                  flex: 4,
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _celda(
    String texto, {
    required int flex,
    bool encabezado = false,
    bool derecha = false,
  }) {
    return Expanded(
      flex: flex,
      child: Text(
        texto,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: derecha ? TextAlign.right : TextAlign.left,
        style: TextStyle(
          fontSize: encabezado ? 11 : 13,
          fontWeight: encabezado ? FontWeight.w600 : FontWeight.w400,
          color: encabezado ? AppColors.textSecondary : AppColors.textPrimary,
        ),
      ),
    );
  }

  /// Nota fija al pie: es la única explicación del modelo y va siempre.
  Widget _notaFifo() {
    return const Text(
      'Las ventas se asignan por orden de llegada. Lo liquidado aquí no vuelve '
      'a contarse en la liquidación global.',
      style: TextStyle(
        fontSize: 11,
        height: 1.35,
        color: AppColors.textSecondary,
      ),
    );
  }

  String _cantidadConSigno(CombustibleMovimiento movimiento) {
    final cifra = formatearCantidadCombustible(movimiento.cantidad, _unidad);
    final suma = movimiento.tipo == 'recepcion' || movimiento.tipo == 'inicial';
    return suma ? '+$cifra' : '−$cifra';
  }

  Color _colorCantidad(CombustibleMovimiento movimiento) {
    if (movimiento.cancelada) return AppColors.textLight;
    final suma = movimiento.tipo == 'recepcion' || movimiento.tipo == 'inicial';
    return suma ? AppColors.success : AppColors.error;
  }

  String _operacionYAutor(CombustibleMovimiento movimiento) {
    final operacion = movimiento.idOperacion == null
        ? '—'
        : '#${movimiento.idOperacion}';
    final autor = movimiento.autor.isEmpty ? '—' : movimiento.autor;
    return '$operacion · $autor';
  }
}

/// Chip del tipo de movimiento: verde recepción, azul venta, ámbar merma.
Widget chipTipoMovimiento(String tipo) {
  return pastillaCompras(
    etiquetaTipoMovimiento(tipo),
    color: colorTipoMovimiento(tipo),
    icono: iconoTipoMovimiento(tipo),
    denso: true,
  );
}

String etiquetaTipoMovimiento(String tipo) {
  switch (tipo) {
    case 'recepcion':
      return 'Recepción';
    case 'venta':
      return 'Venta';
    case 'merma':
      return 'Merma';
    case 'inicial':
      return 'Inicial';
    default:
      return tipo.trim().isEmpty ? 'Movimiento' : tipo;
  }
}

/// De la misma paleta que los estados de compra: sin colores nuevos.
Color colorTipoMovimiento(String tipo) {
  switch (tipo) {
    case 'recepcion':
      return colorEstadoCompra('completada');
    case 'venta':
      return colorEstadoCompra('creada');
    case 'merma':
      return colorEstadoCompra('entrega_parcial');
    default:
      return AppColors.secondary;
  }
}

IconData iconoTipoMovimiento(String tipo) {
  switch (tipo) {
    case 'recepcion':
      return Icons.south_west;
    case 'venta':
      return Icons.point_of_sale;
    case 'merma':
      return Icons.remove_circle_outline;
    default:
      return Icons.flag_outlined;
  }
}