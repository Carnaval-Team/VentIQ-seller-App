import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../config/app_colors.dart';
import '../models/estudio_inversion.dart';
import '../services/currency_service.dart';
import '../services/estudio_inversion_service.dart';
import '../services/permissions_service.dart';
import '../services/product_service.dart';
import '../widgets/linea_recuperacion_inversion.dart';

/// Abre el estudio histórico de inversión del producto.
///
/// Solo el dueño. Devuelve true si durante el diálogo se guardó un precio de
/// venta. Quien lo abrió refresca su listado al cerrar.
Future<bool> showEstudioInversionProducto(
  BuildContext context, {
  required int idProducto,
  required String nombreProducto,
  String? isotanque,
}) async {
  final permitido = await PermissionsService().canViewGanancias();
  if (!permitido || !context.mounted) return false;

  var cambio = false;
  await showDialog<void>(
    context: context,
    builder: (context) => EstudioInversionProductoDialog(
      idProducto: idProducto,
      nombreProducto: nombreProducto,
      isotanque: isotanque,
      alCambiarPrecio: () => cambio = true,
    ),
  );
  return cambio;
}

class EstudioInversionProductoDialog extends StatefulWidget {
  final int idProducto;
  final String nombreProducto;
  final String? isotanque;
  final VoidCallback alCambiarPrecio;

  const EstudioInversionProductoDialog({
    super.key,
    required this.idProducto,
    required this.nombreProducto,
    this.isotanque,
    required this.alCambiarPrecio,
  });

  @override
  State<EstudioInversionProductoDialog> createState() => _EstudioInversionProductoDialogState();
}

class _EstudioInversionProductoDialogState extends State<EstudioInversionProductoDialog> {
  late Future<EstudioInversion> _futuro;
  String? _aviso;

  @override
  void initState() {
    super.initState();
    _futuro = _estudio();
  }

  Future<EstudioInversion> _estudio() {
    final isotanque = widget.isotanque?.trim();
    if (isotanque == null || isotanque.isEmpty) {
      return EstudioInversionService().cargar(widget.idProducto);
    }
    return EstudioInversionService().cargarIsotanque(widget.idProducto, isotanque);
  }

  void _recargarTrasPrecio() {
    widget.alCambiarPrecio();
    setState(() {
      _aviso = 'Precio de venta actualizado';
      _futuro = _estudio();
    });
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return Dialog(
      insetPadding: const EdgeInsets.all(12),
      child: SizedBox(
        width: size.width - 24,
        height: size.height - 24,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  const Icon(Icons.savings_outlined, color: AppColors.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.nombreProducto,
                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                        ),
                        Text(
                          widget.isotanque == null || widget.isotanque!.trim().isEmpty
                              ? 'Estudio de inversión · historia completa'
                              : 'Estudio de inversión · ${widget.isotanque}',
                          style: const TextStyle(color: AppColors.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: FutureBuilder<EstudioInversion>(
                future: _futuro,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (snapshot.hasError) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          'No se pudo cargar el estudio: ${snapshot.error}',
                          style: const TextStyle(color: AppColors.error),
                        ),
                      ),
                    );
                  }
                  return _Cuerpo(
                    key: ValueKey(snapshot.data),
                    estudio: snapshot.data!,
                    idProducto: widget.idProducto,
                    nombreProducto: widget.nombreProducto,
                    aviso: _aviso,
                    alPrecioGuardado: _recargarTrasPrecio,
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Cuerpo extends StatefulWidget {
  final EstudioInversion estudio;
  final int idProducto;
  final String nombreProducto;
  final String? aviso;
  final VoidCallback alPrecioGuardado;

  const _Cuerpo({
    super.key,
    required this.estudio,
    required this.idProducto,
    required this.nombreProducto,
    required this.aviso,
    required this.alPrecioGuardado,
  });

  @override
  State<_Cuerpo> createState() => _CuerpoState();
}

class _CuerpoState extends State<_Cuerpo> {
  double? _tasa;
  double? _precioUsd;
  double? _precioCup;
  double? _guardadoUsd;
  double? _guardadoCup;
  bool _precioListo = false;
  bool _tasaLista = false;
  bool _guardando = false;
  String? _mensaje;

  @override
  void initState() {
    super.initState();
    _guardadoUsd = widget.estudio.precioActualUsd;
    _guardadoCup = widget.estudio.precioActualCup;
    _cargarTasa();
  }

  Future<void> _establecerPrecio() async {
    final cup = _precioCup;
    final usd = _precioUsd;
    if (cup == null || cup <= 0 || usd == null || usd <= 0 || _guardando) return;
    final confirmar = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Establecer precio de venta'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Producto', style: TextStyle(color: AppColors.textSecondary)),
            const SizedBox(height: 2),
            Text(widget.nombreProducto, style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 14),
            const Text('Precio nuevo', style: TextStyle(color: AppColors.textSecondary)),
            const SizedBox(height: 4),
            Text(_moneda(cup, 'CUP'), style: _estiloMonto),
            Text(_moneda(usd, 'USD'), style: _estiloMonto),
            const SizedBox(height: 12),
            const Text(
              'Este precio sustituye al de venta vigente del producto.',
              style: TextStyle(color: AppColors.textSecondary, height: 1.3),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Establecer'),
          ),
        ],
      ),
    );
    if (confirmar != true || !mounted) return;
    setState(() {
      _guardando = true;
      _mensaje = null;
    });
    final guardo = await ProductService.updateBasePriceVenta(
      productId: widget.idProducto,
      newPrice: cup,
      newPriceUsd: usd,
    );
    if (!mounted) return;
    if (!guardo) {
      setState(() {
        _guardando = false;
        _mensaje = 'No se pudo establecer el precio. Hace falta permiso de dueño o gerente.';
      });
      return;
    }
    widget.alPrecioGuardado();
  }

  Future<void> _cargarTasa() async {
    try {
      final tasa = await CurrencyService.getEffectiveUsdToCupRate();
      if (!mounted) return;
      setState(() {
        _tasa = tasa > 0 ? tasa : null;
        _tasaLista = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _tasaLista = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final estudio = widget.estudio;
    if (estudio.tramos.isEmpty && !estudio.datosIncompletos) {
      return const Center(child: Text('No hay recepciones completadas de este producto.'));
    }
    final tramos = estudio.delMasRecienteAlMasAntiguo;
    TramoInversion? abierto;
    for (final tramo in tramos) {
      if (tramo.enCurso) {
        abierto = tramo;
        break;
      }
    }
    final proyeccion = abierto ?? (tramos.isEmpty ? null : tramos.first);
    final precio = _precioListo ? _precioUsd : estudio.precioActualUsd;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (widget.aviso != null)
          _Aviso(widget.aviso!, fondo: AppColors.success),
        if (estudio.datosIncompletos)
          const _Aviso(
            'Hay recepciones sin factor de presentación. No entran en la meta y el corte por agotado puede quedar incompleto.',
          ),
        for (final tramo in tramos)
          _Resumen(
            tramo: tramo,
            existencias: estudio.existenciasDe(tramo),
            precioUsd: precio,
          ),
        if (proyeccion != null)
          _VentaInventario(
            tramo: proyeccion,
            existenciasBase: estudio.existenciasDe(proyeccion),
            precioUsd: precio,
            tasa: _tasa,
            cargandoTasa: !_tasaLista,
            precioInicialUsd: estudio.precioActualUsd,
            precioInicialCup: estudio.precioActualCup,
            precioGuardadoUsd: _guardadoUsd,
            precioGuardadoCup: _guardadoCup,
            precioEstudioCup: _precioListo ? _precioCup : estudio.precioActualCup,
            mostrarTramo: tramos.length > 1,
            guardando: _guardando,
            mensaje: _mensaje,
            onChanged: (usd, cup) => setState(() {
              _precioUsd = usd;
              _precioCup = cup;
              _precioListo = true;
              _mensaje = null;
            }),
            onEstablecer: _establecerPrecio,
          ),
      ],
    );
  }
}

class _Resumen extends StatelessWidget {
  final TramoInversion tramo;
  final double existencias;
  final double? precioUsd;

  const _Resumen({
    required this.tramo,
    required this.existencias,
    required this.precioUsd,
  });

  @override
  Widget build(BuildContext context) {
    final fecha = DateFormat('dd/MM/yyyy');
    final cierre = tramo.fin == null ? 'en curso' : 'agotado el ${fecha.format(tramo.fin!)}';
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            const Align(
              alignment: Alignment.centerLeft,
              child: Text('Resumen', style: TextStyle(fontWeight: FontWeight.w600)),
            ),
            const SizedBox(height: 4),
            Text(
              '${fecha.format(tramo.inicio)} → $cierre',
              style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
            ),
            const SizedBox(height: 12),
            BarraFlujoCantidad(
              flujo: flujoCantidadDe(
                tramo,
                existencias: existencias,
                precioUsd: precioUsd,
              ),
            ),
            const SizedBox(height: 16),
            BarraRecuperacion(
              marca: marcaDeTramo(
                tramo,
                existenciasBase: existencias,
                precioUsd: precioUsd,
              ),
            ),
            const SizedBox(height: 12),
            _RejillaMontos(
              children: [
                _Monto(
                  titulo: 'Meta',
                  valor: _usd(tramo.meta),
                  detalle: 'Lo que costó esta entrada de producto.',
                ),
                _Monto(
                  titulo: 'Recaudado',
                  valor: _usd(tramo.recaudado),
                  detalle: 'Lo que ya se vendió de esta misma entrada.',
                  color: tramo.recaudado + 0.005 >= tramo.meta && tramo.meta > 0
                      ? AppColors.primary
                      : AppColors.warning,
                ),
              ],
            ),
            if (tramo.incompleto)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'Recaudado incompleto: hay ventas sin tasa de ese día',
                  style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _VentaInventario extends StatelessWidget {
  final TramoInversion tramo;
  final double existenciasBase;
  final double? precioUsd;
  final double? tasa;
  final bool cargandoTasa;
  final double? precioInicialUsd;
  final double? precioInicialCup;
  final double? precioGuardadoUsd;
  final double? precioGuardadoCup;
  final double? precioEstudioCup;
  final bool mostrarTramo;
  final bool guardando;
  final String? mensaje;
  final void Function(double? usd, double? cup) onChanged;
  final VoidCallback onEstablecer;

  const _VentaInventario({
    required this.tramo,
    required this.existenciasBase,
    required this.precioUsd,
    required this.tasa,
    required this.cargandoTasa,
    required this.precioInicialUsd,
    required this.precioInicialCup,
    required this.precioGuardadoUsd,
    required this.precioGuardadoCup,
    required this.precioEstudioCup,
    required this.mostrarTramo,
    required this.guardando,
    required this.mensaje,
    required this.onChanged,
    required this.onEstablecer,
  });

  @override
  Widget build(BuildContext context) {
    final fecha = DateFormat('dd/MM/yyyy');
    final prediccion = predecirInversion(
      meta: tramo.meta,
      recaudado: tramo.recaudado,
      incompleto: tramo.incompleto,
      existenciasBase: existenciasBase,
      precioActualUsd: precioUsd,
    );
    final guardado = predecirInversion(
      meta: tramo.meta,
      recaudado: tramo.recaudado,
      incompleto: tramo.incompleto,
      existenciasBase: existenciasBase,
      precioActualUsd: precioGuardadoUsd,
    );
    final puedeEstablecer = !guardando &&
        precioUsd != null &&
        precioUsd! > 0 &&
        precioEstudioCup != null &&
        precioEstudioCup! > 0;
    final mostrarGuardado = _distinto(precioUsd, precioGuardadoUsd) &&
        !guardado.incompleta &&
        !guardado.sinPrecio;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            const Align(
              alignment: Alignment.centerLeft,
              child: Text('Si se vende lo que queda', style: TextStyle(fontWeight: FontWeight.w600)),
            ),
            if (mostrarTramo)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'Inversión desde ${fecha.format(tramo.inicio)}',
                  style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
                ),
              ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '${_cantidad(existenciasBase)} u. todavía en inventario',
                style: const TextStyle(color: AppColors.textSecondary),
              ),
            ),
            const SizedBox(height: 12),
            _PrecioTeorico(
              tasa: tasa,
              cargando: cargandoTasa,
              precioUsd: precioInicialUsd,
              precioCup: precioInicialCup,
              onChanged: onChanged,
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: puedeEstablecer ? onEstablecer : null,
                icon: guardando
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.sell_outlined),
                label: Text(guardando ? 'Guardando…' : 'Establecer precio'),
              ),
            ),
            if (mensaje != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  mensaje!,
                  style: TextStyle(
                    color: mensaje == 'Precio de venta actualizado'
                        ? AppColors.success
                        : AppColors.error,
                  ),
                ),
              ),
            const SizedBox(height: 16),
            if (prediccion.incompleta)
              const Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'El cálculo espera un recaudado completo.',
                  style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
                ),
              )
            else if (prediccion.sinPrecio)
              const Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Escribe un precio mayor que cero para valorar el inventario.',
                  style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
                ),
              )
            else ...[
              const Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Estos números usan el precio del estudio, el de las casillas.',
                  style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
                ),
              ),
              const SizedBox(height: 8),
              _RejillaMontos(
                children: [
                  _Monto(
                    titulo: 'Inventario a este precio',
                    valor: _usd(prediccion.valorExistenciasUsd!),
                    detalle: 'Las unidades que quedan, multiplicadas por el precio del estudio.',
                  ),
                  _Monto(
                    titulo: 'Recaudado ya + inventario',
                    valor: _usd(prediccion.proyectadoUsd!),
                    detalle: 'Lo ya vendido de esta entrada, más lo que queda a ese mismo precio.',
                  ),
                  _Monto(
                    titulo: 'Ganancia a este precio',
                    valor: _usd(prediccion.gananciaUsd!),
                    detalle: 'El total de arriba menos la meta. Si sale negativo, todavía no cubre la inversión.',
                    color: _colorResultado(prediccion.gananciaUsd!),
                  ),
                  _Monto(
                    titulo: 'Porciento sobre la inversión',
                    valor: _porciento(prediccion.porcentajeGanancia!),
                    detalle: 'Esa ganancia dividida entre la meta de esta entrada.',
                    color: _colorResultado(prediccion.gananciaUsd!),
                  ),
                ],
              ),
            ],
            if (mostrarGuardado) ...[
              const SizedBox(height: 12),
              _ComparacionPrecio(
                precioUsd: precioGuardadoUsd,
                precioCup: precioGuardadoCup,
                prediccion: guardado,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PrecioTeorico extends StatefulWidget {
  final double? tasa;
  final bool cargando;
  final double? precioUsd;
  final double? precioCup;
  final void Function(double? usd, double? cup) onChanged;

  const _PrecioTeorico({
    required this.tasa,
    required this.cargando,
    required this.precioUsd,
    required this.precioCup,
    required this.onChanged,
  });

  @override
  State<_PrecioTeorico> createState() => _PrecioTeoricoState();
}

class _PrecioTeoricoState extends State<_PrecioTeorico> {
  final _cup = TextEditingController();
  final _usd = TextEditingController();
  String? _origen;
  bool _precargado = false;

  @override
  void initState() {
    super.initState();
    _precargar();
  }

  @override
  void didUpdateWidget(covariant _PrecioTeorico oldWidget) {
    super.didUpdateWidget(oldWidget);
    _precargar();
  }

  @override
  void dispose() {
    _cup.dispose();
    _usd.dispose();
    super.dispose();
  }

  void _precargar() {
    if (_precargado) return;
    final tasa = widget.tasa;
    final hayUsd = widget.precioUsd != null && widget.precioUsd! > 0;
    final hayCup = widget.precioCup != null && widget.precioCup! > 0;
    if (!hayUsd && !hayCup) {
      if (!widget.cargando) _precargado = true;
      return;
    }
    double? usd = hayUsd ? widget.precioUsd : null;
    double? cup = hayCup ? widget.precioCup : null;
    if (usd == null && cup != null) {
      if (tasa == null) return;
      usd = usdDesdeCup(cup: cup, tasaUsdACup: tasa);
    }
    if (cup == null && usd != null) {
      if (tasa == null) return;
      cup = cupDesdeUsd(usd: usd, tasaUsdACup: tasa);
    }
    _precargado = true;
    _origen = 'precarga';
    if (cup != null) _cup.text = _texto(cup);
    if (usd != null) _usd.text = _texto(usd);
    _origen = null;
    final notificar = usd;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.onChanged(
        notificar != null && notificar > 0 ? notificar : null,
        cup != null && cup > 0 ? cup : null,
      );
    });
  }

  void _cambiarCup(String texto) {
    if (_origen == 'usd' || _origen == 'precarga') return;
    _origen = 'cup';
    final cup = parsearPrecioTeorico(texto);
    final tasa = widget.tasa;
    double? usd;
    if (tasa != null) {
      usd = cup == null ? null : usdDesdeCup(cup: cup, tasaUsdACup: tasa);
      _usd.text = usd == null ? '' : _texto(usd);
    } else {
      usd = parsearPrecioTeorico(_usd.text);
    }
    _origen = null;
    widget.onChanged(
      usd != null && usd > 0 ? usd : null,
      cup != null && cup > 0 ? cup : null,
    );
  }

  void _cambiarUsd(String texto) {
    if (_origen == 'cup' || _origen == 'precarga') return;
    _origen = 'usd';
    final usd = parsearPrecioTeorico(texto);
    final tasa = widget.tasa;
    if (tasa != null) {
      final cup = usd == null ? null : cupDesdeUsd(usd: usd, tasaUsdACup: tasa);
      _cup.text = cup == null ? '' : _texto(cup);
    }
    _origen = null;
    final cup = parsearPrecioTeorico(_cup.text);
    widget.onChanged(
      usd != null && usd > 0 ? usd : null,
      cup != null && cup > 0 ? cup : null,
    );
  }

  String _texto(double valor) {
    var texto = valor.toStringAsFixed(4);
    texto = texto.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
    return texto;
  }

  @override
  Widget build(BuildContext context) {
    final tasa = widget.tasa;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          tasa == null
              ? (widget.cargando
                  ? 'Cargando la tasa vigente de la tienda…'
                  : 'No hay tasa vigente. Escribe CUP y USD para poder guardar el precio.')
              : 'Precio del estudio. 1 USD = ${_texto(tasa)} CUP. Guardarlo no ocurre hasta pulsar Establecer precio.',
          style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(child: _casilla('CUP', _cup, _cambiarCup, !widget.cargando)),
            const SizedBox(width: 12),
            Expanded(child: _casilla('USD', _usd, _cambiarUsd, !widget.cargando)),
          ],
        ),
      ],
    );
  }

  Widget _casilla(
    String moneda,
    TextEditingController controlador,
    ValueChanged<String> alCambiar,
    bool habilitada,
  ) {
    return TextField(
      controller: controlador,
      enabled: habilitada,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      onChanged: alCambiar,
      decoration: InputDecoration(
        labelText: moneda,
        isDense: true,
        border: const OutlineInputBorder(),
      ),
    );
  }
}

class _Aviso extends StatelessWidget {
  final String texto;
  final Color fondo;

  const _Aviso(this.texto, {this.fondo = AppColors.warning});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: fondo.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(texto),
    );
  }
}

/// Una columna en pantallas estrechas, dos desde 640 px y hasta cuatro
/// desde 1100 px. Si hay menos tarjetas que columnas, se reparte el ancho.
class _RejillaMontos extends StatelessWidget {
  final List<Widget> children;

  const _RejillaMontos({required this.children});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final ancho = constraints.maxWidth;
        final cupo = ancho >= 1100 ? 4 : (ancho >= 640 ? 2 : 1);
        final columnas = children.length < cupo ? children.length : cupo;
        if (columnas <= 1) {
          return Column(
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0) const SizedBox(height: 8),
                children[i],
              ],
            ],
          );
        }
        final filas = <Widget>[];
        for (var i = 0; i < children.length; i += columnas) {
          final fila = children.skip(i).take(columnas).toList();
          filas.add(
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var j = 0; j < columnas; j++) ...[
                  if (j > 0) const SizedBox(width: 8),
                  Expanded(child: j < fila.length ? fila[j] : const SizedBox.shrink()),
                ],
              ],
            ),
          );
        }
        return Column(
          children: [
            for (var i = 0; i < filas.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              filas[i],
            ],
          ],
        );
      },
    );
  }
}

const _estiloMonto = TextStyle(
  fontSize: 17,
  fontWeight: FontWeight.w700,
  fontFeatures: [FontFeature.tabularFigures()],
);

class _Monto extends StatelessWidget {
  final String titulo;
  final String valor;
  final String detalle;
  final Color color;

  const _Monto({
    required this.titulo,
    required this.valor,
    required this.detalle,
    this.color = AppColors.textPrimary,
  });

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(titulo, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text(valor, style: _estiloMonto.copyWith(color: color)),
            const SizedBox(height: 4),
            Text(
              detalle,
              style: const TextStyle(color: AppColors.textSecondary, fontSize: 12, height: 1.3),
            ),
          ],
        ),
      ),
    );
  }
}

class _ComparacionPrecio extends StatelessWidget {
  final double? precioUsd;
  final double? precioCup;
  final PrediccionInversion prediccion;

  const _ComparacionPrecio({
    required this.precioUsd,
    required this.precioCup,
    required this.prediccion,
  });

  @override
  Widget build(BuildContext context) {
    final partes = <String>[
      if (precioCup != null && precioCup! > 0) _moneda(precioCup!, 'CUP'),
      if (precioUsd != null && precioUsd! > 0) _moneda(precioUsd!, 'USD'),
    ];
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Con el precio de venta guardado',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              partes.isEmpty
                  ? 'El producto no tiene un precio de venta guardado.'
                  : '${partes.join(' · ')}. Sirve para comparar con el precio del estudio.',
              style: const TextStyle(color: AppColors.textSecondary, fontSize: 12, height: 1.3),
            ),
            const SizedBox(height: 8),
            _RejillaMontos(
              children: [
                _Monto(
                  titulo: 'Inventario a este precio',
                  valor: _usd(prediccion.valorExistenciasUsd!),
                  detalle: 'Las unidades que quedan, al precio que el producto tiene hoy.',
                ),
                _Monto(
                  titulo: 'Recaudado ya + inventario',
                  valor: _usd(prediccion.proyectadoUsd!),
                  detalle: 'Lo ya vendido más lo que queda, al precio guardado.',
                ),
                _Monto(
                  titulo: 'Ganancia a este precio',
                  valor: _usd(prediccion.gananciaUsd!),
                  detalle: 'Ese total menos la meta, con el precio guardado.',
                  color: _colorResultado(prediccion.gananciaUsd!),
                ),
                _Monto(
                  titulo: 'Porciento sobre la inversión',
                  valor: _porciento(prediccion.porcentajeGanancia!),
                  detalle: 'Esa ganancia dividida entre la meta, con el precio guardado.',
                  color: _colorResultado(prediccion.gananciaUsd!),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

Color _colorResultado(double valor) {
  if (valor > 0.005) return AppColors.success;
  if (valor < -0.005) return AppColors.warning;
  return AppColors.textPrimary;
}

bool _distinto(double? a, double? b) {
  if (a == null && b == null) return false;
  if (a == null || b == null) return true;
  return (a - b).abs() > 0.0001;
}

String _usd(double valor) => _moneda(valor, 'USD');

String _moneda(double valor, String codigo) {
  final texto = NumberFormat.currency(locale: 'es', symbol: '\$').format(valor);
  return '$texto $codigo';
}

String _porciento(double ratio) => '${(ratio * 100).toStringAsFixed(1)} %';

String _cantidad(double valor) {
  if (valor == valor.roundToDouble()) return valor.toStringAsFixed(0);
  return valor.toStringAsFixed(2);
}
