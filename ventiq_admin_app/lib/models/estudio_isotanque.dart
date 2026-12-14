import 'estudio_inversion.dart';

/// Costo de una recepción completada del producto, en unidades base.
class AporteRecepcion {
  final int idOperacion;
  final DateTime fecha;
  final double unidadesBase;
  final double totalUsd;

  const AporteRecepcion({
    required this.idOperacion,
    required this.fecha,
    required this.unidadesBase,
    required this.totalUsd,
  });
}

/// Cobro de una venta completada del producto.
class AporteVenta {
  final int idOperacion;
  final DateTime fecha;
  final double unidadesBase;
  final String moneda;
  final double importeNativo;
  final double? tasaUsd;

  const AporteVenta({
    required this.idOperacion,
    required this.fecha,
    required this.unidadesBase,
    required this.moneda,
    required this.importeNativo,
    this.tasaUsd,
  });
}

/// Fila del sub-libro o de la asignación FIFO de un isotanque.
///
/// [tipo] es `recepcion`, `inicial`, `merma` o `venta`. La cantidad de una
/// venta ya viene repartida por el servidor: aquí no se vuelve a calcular.
class MovimientoTanque {
  final DateTime fecha;
  final String tipo;
  final double cantidad;
  final int? idOperacion;
  final bool cancelada;

  const MovimientoTanque({
    required this.fecha,
    required this.tipo,
    required this.cantidad,
    this.idOperacion,
    this.cancelada = false,
  });
}

/// Estudio de un isotanque: solo el costo, el cobro y la merma de ese tanque.
///
/// Una recepción o una venta compartida aporta la fracción de unidades que
/// el tanque recibió o vendió. La existencia inicial entra sin costo. La
/// merma baja el stock y no recauda.
EstudioInversion estudioDeIsotanque({
  required List<AporteRecepcion> recepciones,
  required List<AporteVenta> ventas,
  required List<MovimientoTanque> movimientos,
  double? precioUsd,
  double? precioCup,
}) {
  final costos = _agruparRecepciones(recepciones);
  final cobros = _agruparVentas(ventas);
  final usadoRecepcion = <int, double>{};
  final usadoVenta = <int, double>{};
  final entradas = <RecepcionInversion>[];
  final salidas = <VentaInversion>[];
  final ajustes = <AjusteStock>[];

  for (final movimiento in movimientos) {
    final tipo = movimiento.tipo.trim().toLowerCase();
    final cantidad = movimiento.cantidad;
    if (cantidad <= 0) continue;
    switch (tipo) {
      case 'recepcion':
        if (movimiento.cancelada) break;
        final id = movimiento.idOperacion;
        final grupo = id == null ? null : costos[id];
        final tomar = _tomar(id, cantidad, grupo?.unidades ?? cantidad, usadoRecepcion);
        if (tomar <= 0) break;
        final total = grupo == null || grupo.unidades <= 0
            ? 0.0
            : grupo.total * (tomar / grupo.unidades);
        entradas.add(
          RecepcionInversion(
            fecha: movimiento.fecha,
            unidadesBase: tomar,
            costoUnitarioUsd: tomar > 0 ? total / tomar : 0,
            totalUsd: total,
          ),
        );
      case 'inicial':
        entradas.add(
          RecepcionInversion(
            fecha: movimiento.fecha,
            unidadesBase: cantidad,
            costoUnitarioUsd: 0,
            totalUsd: 0,
          ),
        );
      case 'merma':
        if (movimiento.cancelada) break;
        ajustes.add(AjusteStock(fecha: movimiento.fecha, deltaUnidadesBase: -cantidad));
      case 'venta':
        final id = movimiento.idOperacion;
        final grupo = id == null ? null : cobros[id];
        if (grupo == null || grupo.unidades <= 0) break;
        final tomar = _tomar(id, cantidad, grupo.unidades, usadoVenta);
        if (tomar <= 0) break;
        final ratio = tomar / grupo.unidades;
        for (final linea in grupo.lineas) {
          salidas.add(
            VentaInversion(
              fecha: movimiento.fecha,
              unidadesBase: linea.unidadesBase * ratio,
              moneda: linea.moneda,
              importeNativo: linea.importeNativo * ratio,
              tasaUsd: linea.tasaUsd,
            ),
          );
        }
    }
  }

  return estudiarInversion(
    recepciones: entradas,
    ventas: salidas,
    ajustes: ajustes,
  ).conPrecioActual(usd: precioUsd, cup: precioCup);
}

class _GrupoRecepcion {
  double unidades = 0;
  double total = 0;
}

class _GrupoVenta {
  double unidades = 0;
  final List<AporteVenta> lineas = [];
}

Map<int, _GrupoRecepcion> _agruparRecepciones(List<AporteRecepcion> recepciones) {
  final grupos = <int, _GrupoRecepcion>{};
  for (final recepcion in recepciones) {
    if (recepcion.unidadesBase <= 0) continue;
    final grupo = grupos.putIfAbsent(recepcion.idOperacion, _GrupoRecepcion.new);
    grupo.unidades += recepcion.unidadesBase;
    grupo.total += recepcion.totalUsd;
  }
  return grupos;
}

Map<int, _GrupoVenta> _agruparVentas(List<AporteVenta> ventas) {
  final grupos = <int, _GrupoVenta>{};
  for (final venta in ventas) {
    if (venta.unidadesBase <= 0) continue;
    final grupo = grupos.putIfAbsent(venta.idOperacion, _GrupoVenta.new);
    grupo.unidades += venta.unidadesBase;
    grupo.lineas.add(venta);
  }
  return grupos;
}

double _tomar(int? id, double pedido, double disponible, Map<int, double> usado) {
  if (pedido <= 0 || disponible <= 0) return 0;
  if (id == null) return pedido < disponible ? pedido : disponible;
  final ya = usado[id] ?? 0;
  final queda = disponible - ya;
  if (queda <= 0) return 0;
  final tomar = pedido < queda ? pedido : queda;
  usado[id] = ya + tomar;
  return tomar;
}
