import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/order.dart';
import 'price_utils.dart';

/// Suma las cantidades vendidas del turno sin truncar fracciones.
///
/// Misma semántica que `fn_resumen_diario_cierre_v2.productos_vendidos` y el
/// cierre offline: `Σ item.cantidad` (en la presentación de cada línea).
num sumCantidadProductosVendidos(Iterable<OrderItem> items) =>
    items.fold<num>(0, (sum, item) => sum + item.cantidad);

/// Clave estable producto + variante + presentación.
String claveProductoVentaIds({
  required int idProducto,
  int? idVariante,
  int? idPresentacion,
}) =>
    '$idProducto|${idVariante ?? 0}|${idPresentacion ?? 0}';

String claveProductoVenta(OrderItem item) => claveProductoVentaIds(
      idProducto: item.producto.id,
      idVariante: item.variante?.id,
      idPresentacion: item.idPresentacion,
    );

/// Etiqueta visible: «Producto», o «Producto · Bulto» si hay presentación.
String etiquetaProductoVenta({
  required String nombre,
  String? presentacion,
}) {
  final p = presentacion?.trim();
  if (p == null || p.isEmpty) return nombre;
  return '$nombre · $p';
}

String etiquetaProductoVentaItem(OrderItem item) => etiquetaProductoVenta(
      nombre: item.nombre,
      presentacion: item.presentacionNombre,
    );

/// Importe de una línea: precio unitario de venta × cantidad.
///
/// No usa `OrderItem.subtotal` (aplica lógica de promoción/medio de pago de
/// display). El ledger guarda `precio_unitario` e `importe`; aquí reproducimos
/// `precio × cantidad` con el unitario que ya trae la línea.
double montoVentaLinea(OrderItem item) {
  final sel = item.seleccion;
  if (sel != null) {
    final unitario = double.tryParse(sel.precioUnitarioNativo) ?? 0;
    final cantidad = double.tryParse(sel.cantidad) ?? item.cantidad;
    return unitario * cantidad;
  }
  return item.precioUnitario * item.cantidad;
}

/// Fila del resumen detallado (misma maqueta que el IPV/admin, acotada al turno).
class ProductoVentaAgrupado {
  final String nombre;
  final double cantidadVendida;
  final double montoTotal;
  final double? precioUnitario;
  final double? cantidadInicial;
  final double? entradas;
  final double? extracciones;
  final double? cantidadFinal;
  final bool esElaborado;
  final int idProducto;
  final int? idPresentacion;
  final String? presentacionNombre;

  const ProductoVentaAgrupado({
    required this.nombre,
    required this.cantidadVendida,
    required this.montoTotal,
    required this.precioUnitario,
    required this.cantidadInicial,
    required this.entradas,
    required this.extracciones,
    required this.cantidadFinal,
    required this.esElaborado,
    required this.idProducto,
    this.idPresentacion,
    this.presentacionNombre,
  });

  /// Alias usado por tests y consumidores legacy.
  double get cantidad => cantidadVendida;

  /// Disponible = inicial + entradas (misma regla que Exportar IPV).
  double? get disponible {
    if (esElaborado) return null;
    if (cantidadInicial == null && entradas == null) return null;
    return (cantidadInicial ?? 0) + (entradas ?? 0);
  }

  String get cantidadVendidaTexto =>
      PriceUtils.formatQuantity(cantidadVendida);

  String _fmtOGuion(double? v, {required bool guionSiElaborado}) {
    if (guionSiElaborado && esElaborado) return '-';
    if (v == null) return '-';
    return PriceUtils.formatQuantity(v);
  }

  String get cantidadInicialTexto =>
      _fmtOGuion(cantidadInicial, guionSiElaborado: true);
  String get entradasTexto => _fmtOGuion(entradas, guionSiElaborado: true);
  String get disponibleTexto => _fmtOGuion(disponible, guionSiElaborado: true);
  String get extraccionesTexto =>
      _fmtOGuion(extracciones, guionSiElaborado: true);
  String get cantidadFinalTexto =>
      _fmtOGuion(cantidadFinal, guionSiElaborado: true);
}

/// Movimientos de inventario del período (como el reporte admin).
class _MovimientoInv {
  double inicial;
  double entradas;
  double extracciones;
  double final_;
  bool esElaborado;
  String? nombre;
  String? presentacion;

  _MovimientoInv({
    this.inicial = 0,
    this.entradas = 0,
    this.extracciones = 0,
    this.final_ = 0,
    this.esElaborado = false,
    this.nombre,
    this.presentacion,
  });
}

double _num(dynamic v) =>
    (v as num?)?.toDouble() ?? double.tryParse(v?.toString() ?? '') ?? 0;

/// Formatea un instante para `obtener_reporte_inventario_export`.
///
/// Ese RPC hace `p_fecha::TIMESTAMP` (sin zona). Si mandamos ISO en UTC
/// (`...Z`), Postgres conserva la hora UTC como si fuera local y el período
/// del turno se desplaza (~5 h en Cuba): el Inicial absorbe ventas tempranas
/// y deja de cuadrar con Vend./Final.
///
/// El cluster usa `America/Havana` (UTC−5). Mandamos esa hora de pared.
String formatTimestampForInventarioExport(DateTime dt) {
  final wall = dt.toUtc().subtract(const Duration(hours: 5));
  String two(int n) => n.toString().padLeft(2, '0');
  final ms = wall.millisecond.toString().padLeft(3, '0');
  return '${wall.year}-${two(wall.month)}-${two(wall.day)} '
      '${two(wall.hour)}:${two(wall.minute)}:${two(wall.second)}.$ms';
}

/// Combina ventas del turno con movimientos del almacén en el período.
///
/// - **Ventas / montos**: vienen de [ventasTurno] (RPC del turno).
/// - **Inicial / entradas / extracciones / final**: de [movimientos], misma
///   semántica que `obtener_reporte_inventario_export`.
/// - **Disponible**: inicial + entradas.
List<ProductoVentaAgrupado> combinarVentasYMovimientos({
  required List<Map<String, dynamic>> ventasTurno,
  required List<Map<String, dynamic>> movimientos,
}) {
  final movs = <String, _MovimientoInv>{};
  for (final row in movimientos) {
    final idProducto = (row['id_producto'] as num?)?.toInt();
    if (idProducto == null) continue;
    final key = claveProductoVentaIds(
      idProducto: idProducto,
      idVariante: (row['id_variante'] as num?)?.toInt() ??
          (row['id_opcion_variante'] as num?)?.toInt(),
      idPresentacion: (row['id_presentacion'] as num?)?.toInt(),
    );
    final acc = movs.putIfAbsent(key, () => _MovimientoInv());
    // Varias ubicaciones del mismo almacén: se suman.
    acc.inicial += _num(row['cantidad_inicial']);
    acc.entradas += _num(row['entradas_periodo']);
    acc.extracciones += _num(row['extracciones_periodo']);
    acc.final_ += _num(row['cantidad_final']);
    acc.esElaborado = row['es_elaborado'] == true || acc.esElaborado;
    acc.nombre ??= row['nombre_producto']?.toString();
    acc.presentacion ??= row['presentacion']?.toString();
  }

  final filas = <ProductoVentaAgrupado>[];
  for (final venta in ventasTurno) {
    final idProducto = (venta['id_producto'] as num?)?.toInt();
    if (idProducto == null) continue;
    final idVariante = (venta['id_variante'] as num?)?.toInt();
    final idPresentacion = (venta['id_presentacion'] as num?)?.toInt();
    final key = claveProductoVentaIds(
      idProducto: idProducto,
      idVariante: idVariante,
      idPresentacion: idPresentacion,
    );
    final mov = movs[key];
    final nombreProducto =
        venta['producto_nombre']?.toString() ?? mov?.nombre ?? 'Producto';
    final presentacion = venta['presentacion_denominacion']?.toString() ??
        mov?.presentacion;
    final esElaborado = mov?.esElaborado == true;
    final vendida = _num(venta['cantidad_total']);
    final monto = _num(venta['total_general']);
    // Precio coherente con el Total (Σ importe), no el AVG de líneas con
    // precios distintos que dejaba $2.040 × 326 ≠ $665.125.
    final unitario =
        vendida > 0
            ? monto / vendida
            : _num(venta['precio_unitario_promedio']);

    filas.add(
      ProductoVentaAgrupado(
        nombre: etiquetaProductoVenta(
          nombre: nombreProducto,
          presentacion: presentacion,
        ),
        cantidadVendida: vendida,
        montoTotal: monto,
        precioUnitario: unitario,
        cantidadInicial: esElaborado ? null : mov?.inicial,
        entradas: esElaborado ? null : mov?.entradas,
        extracciones: esElaborado ? null : mov?.extracciones,
        cantidadFinal: esElaborado ? null : mov?.final_,
        esElaborado: esElaborado,
        idProducto: idProducto,
        idPresentacion: idPresentacion,
        presentacionNombre: presentacion,
      ),
    );
  }

  filas.sort(
    (a, b) => a.nombre.toLowerCase().compareTo(b.nombre.toLowerCase()),
  );
  return filas;
}

/// Fallback offline / sin RPC: agrupa líneas del carrito.
///
/// Sin movimientos de inventario reales no inventa extracciones; disponible se
/// calcula solo si hay inicial/entradas en la línea.
List<ProductoVentaAgrupado> agruparProductosVentaTotal(
  Iterable<OrderItem> items,
) {
  final agrupados = <String, ProductoVentaAgrupado>{};

  for (final item in items) {
    final key = claveProductoVenta(item);
    final esElaborado = item.producto.esElaborado;
    final existente = agrupados[key];
    final monto = montoVentaLinea(item);

    if (existente != null) {
      final cantidad = existente.cantidadVendida + item.cantidad;
      agrupados[key] = ProductoVentaAgrupado(
        nombre: existente.nombre,
        cantidadVendida: cantidad,
        montoTotal: existente.montoTotal + monto,
        precioUnitario:
            cantidad > 0
                ? (existente.montoTotal + monto) / cantidad
                : existente.precioUnitario,
        cantidadInicial: existente.cantidadInicial,
        entradas: existente.entradas,
        extracciones: existente.extracciones ?? 0,
        cantidadFinal: existente.cantidadFinal,
        esElaborado: esElaborado,
        idProducto: existente.idProducto,
        idPresentacion: existente.idPresentacion,
        presentacionNombre: existente.presentacionNombre,
      );
      continue;
    }

    agrupados[key] = ProductoVentaAgrupado(
      nombre: etiquetaProductoVentaItem(item),
      cantidadVendida: item.cantidad,
      montoTotal: monto,
      precioUnitario: item.precioUnitario,
      cantidadInicial: esElaborado ? null : item.cantidadInicial,
      entradas: esElaborado ? null : (item.entradasProducto ?? 0),
      extracciones: esElaborado ? null : 0,
      cantidadFinal: esElaborado ? null : item.cantidadFinal,
      esElaborado: esElaborado,
      idProducto: item.producto.id,
      idPresentacion: item.idPresentacion,
      presentacionNombre: item.presentacionNombre,
    );
  }

  final lista = agrupados.values.toList()
    ..sort(
      (a, b) => a.nombre.toLowerCase().compareTo(b.nombre.toLowerCase()),
    );
  return lista;
}

/// Carga el resumen online: ventas del turno + movimientos del almacén.
///
/// Si falla alguna RPC, cae a [agruparProductosVentaTotal] con [fallbackItems].
Future<List<ProductoVentaAgrupado>> cargarResumenProductosTurno({
  required int idTurno,
  required int idTienda,
  required DateTime fechaDesde,
  int? idAlmacen,
  DateTime? fechaHasta,
  List<OrderItem> fallbackItems = const [],
  SupabaseClient? client,
}) async {
  final supabase = client ?? Supabase.instance.client;
  final hasta = fechaHasta ?? DateTime.now();
  final desdeTxt = formatTimestampForInventarioExport(fechaDesde);
  final hastaTxt = formatTimestampForInventarioExport(hasta);

  try {
    final ventasResp = await supabase.rpc(
      'fn_productos_vendidos_por_turno_v2',
      params: {'p_id_turno': idTurno},
    );
    final ventas =
        (ventasResp as List?)
            ?.whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList() ??
        const <Map<String, dynamic>>[];

    List<Map<String, dynamic>> movimientos = const [];
    try {
      final movResp = await supabase.rpc(
        'obtener_reporte_inventario_export',
        params: {
          'p_id_tienda': idTienda,
          'p_fecha_desde': desdeTxt,
          'p_fecha_hasta': hastaTxt,
          'p_id_almacen': idAlmacen,
          'p_include_zero': false,
          'p_solo_completadas_en_periodo': false,
        },
      );
      movimientos =
          (movResp as List?)
              ?.whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList() ??
          const <Map<String, dynamic>>[];
    } catch (e) {
      print('⚠️ Movimientos inventario turno (no bloqueante): $e');
    }

    if (ventas.isEmpty) {
      return agruparProductosVentaTotal(fallbackItems);
    }
    return combinarVentasYMovimientos(
      ventasTurno: ventas,
      movimientos: movimientos,
    );
  } catch (e) {
    print('⚠️ Resumen productos turno falló, usando órdenes locales: $e');
    return agruparProductosVentaTotal(fallbackItems);
  }
}
