import 'package:supabase_flutter/supabase_flutter.dart';
import 'user_preferences_service.dart';
import '../models/report_envelope.dart';
import '../models/reporte_ordenes.dart';
import '../models/sales.dart';

class VendorOrder {
  final int idOperacion;
  final String tipoOperacion;
  final int idTienda;
  final String tiendaNombre;
  final int idTpv;
  final String tpvNombre;
  final String usuarioNombre;
  final int estado;
  final String estadoNombre;
  final DateTime fechaOperacion;
  final double totalOperacion;
  final int cantidadItems;
  final String? observaciones;
  final Map<String, dynamic> detalles;

  VendorOrder({
    required this.idOperacion,
    required this.tipoOperacion,
    required this.idTienda,
    required this.tiendaNombre,
    required this.idTpv,
    required this.tpvNombre,
    required this.usuarioNombre,
    required this.estado,
    required this.estadoNombre,
    required this.fechaOperacion,
    required this.totalOperacion,
    required this.cantidadItems,
    this.observaciones,
    required this.detalles,
  });

  factory VendorOrder.fromJson(Map<String, dynamic> json) {
    return VendorOrder(
      idOperacion: json['id_operacion'] ?? 0,
      tipoOperacion: json['tipo_operacion'] ?? '',
      idTienda: json['id_tienda'] ?? 0,
      tiendaNombre: json['tienda_nombre'] ?? '',
      idTpv: json['id_tpv'] ?? 0,
      tpvNombre: json['tpv_nombre'] ?? '',
      usuarioNombre: json['usuario_nombre'] ?? '',
      estado: json['estado'] ?? 0,
      estadoNombre: json['estado_nombre'] ?? '',
      fechaOperacion: DateTime.parse(json['fecha_operacion']),
      totalOperacion: (json['total_operacion'] ?? 0).toDouble(),
      cantidadItems: json['cantidad_items'] ?? 0,
      observaciones: json['observaciones'],
      detalles: json['detalles'] ?? {},
    );
  }
}

/// Una fila del reporte `fn_reporte_ventas_producto_por_moneda`:
/// producto × moneda × precio cobrado × lista/general × costo (sin mezclar
/// divisas ni promediar precios distintos).
class ProductSalesReportPorMoneda {
  final int idTienda;
  final int idProducto;
  final String nombreProducto;
  final int idProveedor;
  final String nombreProveedor;
  final String moneda;
  final double precioVentaNativo;
  final double precioCostoUsd;
  final double precioCostoNativo;
  final double? tasaPromedio;
  final double totalVendido;
  final double equivUnidadesBase;
  final String cantidadFormateada;
  final double ingresosNativos;
  final double? costoNativo;
  final double? gananciaNativa;
  final double? gananciaUnitaria;
  final bool utilidadDisponible;
  final bool esElaborado;
  final bool esServicio;

  /// La fila agrupa líneas vendidas con precio de lista (`snapshot_precio`).
  final bool esPrecioLista;

  /// True cuando la fila viene del fallback CUP (RPC por moneda ausente).
  final bool desdeFallbackCup;

  /// True cuando los importes usan precios de lista actuales (análisis).
  final bool usaPreciosActuales;

  const ProductSalesReportPorMoneda({
    required this.idTienda,
    required this.idProducto,
    required this.nombreProducto,
    this.idProveedor = 0,
    this.nombreProveedor = 'Sin Proveedor',
    required this.moneda,
    required this.precioVentaNativo,
    required this.precioCostoUsd,
    required this.precioCostoNativo,
    this.tasaPromedio,
    required this.totalVendido,
    required this.equivUnidadesBase,
    this.cantidadFormateada = '',
    required this.ingresosNativos,
    this.costoNativo,
    this.gananciaNativa,
    this.gananciaUnitaria,
    required this.utilidadDisponible,
    this.esElaborado = false,
    this.esServicio = false,
    this.esPrecioLista = false,
    this.desdeFallbackCup = false,
    this.usaPreciosActuales = false,
  });

  factory ProductSalesReportPorMoneda.fromJson(
    Map<String, dynamic> json, {
    bool usaPreciosActuales = false,
    bool desdeFallbackCup = false,
  }) {
    final totalVendido = (json['total_vendido'] as num?)?.toDouble() ?? 0.0;
    final utilidad =
        json['utilidad_disponible'] == true || json['utilidad_disponible'] == 1;
    return ProductSalesReportPorMoneda(
      idTienda: (json['id_tienda'] as num?)?.toInt() ?? 0,
      idProducto: (json['id_producto'] as num?)?.toInt() ?? 0,
      nombreProducto: json['nombre_producto']?.toString() ?? '',
      idProveedor: (json['id_proveedor'] as num?)?.toInt() ?? 0,
      nombreProveedor: json['nombre_proveedor']?.toString() ?? 'Sin Proveedor',
      moneda: (json['moneda']?.toString() ?? 'CUP').toUpperCase(),
      precioVentaNativo:
          (json['precio_venta_nativo'] as num?)?.toDouble() ?? 0.0,
      precioCostoUsd: (json['precio_costo_usd'] as num?)?.toDouble() ?? 0.0,
      precioCostoNativo:
          (json['precio_costo_nativo'] as num?)?.toDouble() ?? 0.0,
      tasaPromedio: (json['tasa_promedio'] as num?)?.toDouble(),
      totalVendido: totalVendido,
      equivUnidadesBase:
          (json['equiv_unidades_base'] as num?)?.toDouble() ?? totalVendido,
      cantidadFormateada: json['cantidad_formateada']?.toString() ?? '',
      ingresosNativos: (json['ingresos_nativos'] as num?)?.toDouble() ?? 0.0,
      costoNativo: (json['costo_nativo'] as num?)?.toDouble(),
      gananciaNativa: (json['ganancia_nativa'] as num?)?.toDouble(),
      gananciaUnitaria: (json['ganancia_unitaria'] as num?)?.toDouble(),
      utilidadDisponible: utilidad,
      esElaborado: json['es_elaborado'] == true,
      esServicio: json['es_servicio'] == true,
      esPrecioLista:
          json['es_precio_lista'] == true || json['es_precio_lista'] == 1,
      desdeFallbackCup: desdeFallbackCup,
      usaPreciosActuales: usaPreciosActuales,
    );
  }

  /// Adapta una fila CUP consolidada del reporte legacy.
  factory ProductSalesReportPorMoneda.fromCupReport(ProductSalesReport report) {
    final sinTasa = report.precioCosto > 0 && report.valorUsd <= 0;
    final disponible = !sinTasa;
    return ProductSalesReportPorMoneda(
      idTienda: report.idTienda,
      idProducto: report.idProducto,
      nombreProducto: report.nombreProducto,
      idProveedor: report.idProveedor,
      nombreProveedor: report.nombreProveedor,
      moneda: 'CUP',
      precioVentaNativo: report.precioVentaCup,
      precioCostoUsd: report.precioCosto,
      precioCostoNativo: report.precioCostoCup,
      tasaPromedio: report.valorUsd > 0 ? report.valorUsd : null,
      totalVendido: report.totalVendido,
      equivUnidadesBase: report.equivUnidadesBase,
      cantidadFormateada: report.cantidadFormateada,
      ingresosNativos: report.ingresosReportados,
      costoNativo: disponible ? report.costoReportado : null,
      gananciaNativa: disponible ? report.gananciaReportada : null,
      gananciaUnitaria: disponible ? report.gananciaUnitaria : null,
      utilidadDisponible: disponible,
      esElaborado: report.esElaborado,
      esServicio: report.esServicio,
      desdeFallbackCup: true,
      usaPreciosActuales: report.usaPreciosActuales,
    );
  }

  /// Vista CUP legacy para consumidores que aún no leen por moneda
  /// (proveedores, analista). Solo tiene sentido con `moneda == 'CUP'`.
  ProductSalesReport toCupReport() {
    return ProductSalesReport(
      idTienda: idTienda,
      idProducto: idProducto,
      nombreProducto: nombreProducto,
      idProveedor: idProveedor,
      nombreProveedor: nombreProveedor,
      precioVentaCup: moneda == 'CUP' ? precioVentaNativo : 0,
      precioCosto: precioCostoUsd,
      valorUsd: tasaPromedio ?? 0,
      precioCostoCup: moneda == 'CUP' ? precioCostoNativo : 0,
      totalVendido: totalVendido,
      ingresosTotales: moneda == 'CUP' ? ingresosNativos : 0,
      costoTotalVendido: moneda == 'CUP' ? (costoNativo ?? 0) : 0,
      gananciaUnitaria: moneda == 'CUP' ? (gananciaUnitaria ?? 0) : 0,
      gananciaTotal: moneda == 'CUP' ? (gananciaNativa ?? 0) : 0,
      esElaborado: esElaborado,
      esServicio: esServicio,
      equivUnidadesBase: equivUnidadesBase,
      cantidadFormateada: cantidadFormateada,
      usaPreciosActuales: usaPreciosActuales,
    );
  }
}

/// Totales de un período agrupados por moneda (nunca se suman entre sí).
class TotalesPorMonedaProducto {
  final String moneda;
  final double ingresos;
  final double? costo;
  final double? ganancia;
  final double cantidadBase;
  final bool utilidadCompleta;

  const TotalesPorMonedaProducto({
    required this.moneda,
    required this.ingresos,
    this.costo,
    this.ganancia,
    required this.cantidadBase,
    required this.utilidadCompleta,
  });
}

/// Agrega filas producto×moneda sin mezclar divisas.
List<TotalesPorMonedaProducto> agregarTotalesPorMoneda(
  Iterable<ProductSalesReportPorMoneda> filas,
) {
  final map = <String, _AcumMoneda>{};
  for (final f in filas) {
    final a = map.putIfAbsent(f.moneda, _AcumMoneda.new);
    a.ingresos += f.ingresosNativos;
    a.cantidad += f.equivUnidadesBase;
    if (f.costoNativo != null) {
      a.costo = (a.costo ?? 0) + f.costoNativo!;
    }
    if (f.gananciaNativa != null) {
      a.ganancia = (a.ganancia ?? 0) + f.gananciaNativa!;
    }
    if (!f.utilidadDisponible ||
        f.costoNativo == null ||
        f.gananciaNativa == null) {
      a.utilidadCompleta = false;
    }
  }
  final orden = ['CUP', 'USD'];
  final keys = [
    ...orden.where(map.containsKey),
    ...map.keys.where((k) => !orden.contains(k)).toList()..sort(),
  ];
  return [
    for (final m in keys)
      TotalesPorMonedaProducto(
        moneda: m,
        ingresos: map[m]!.ingresos,
        costo: map[m]!.costo,
        ganancia: map[m]!.ganancia,
        cantidadBase: map[m]!.cantidad,
        utilidadCompleta: map[m]!.utilidadCompleta,
      ),
  ];
}

class _AcumMoneda {
  double ingresos = 0;
  double? costo;
  double? ganancia;
  double cantidad = 0;
  bool utilidadCompleta = true;
}

/// Agrega filas producto×moneda a proveedor×moneda sin mezclar divisas.
List<SupplierSalesReport> agregarProveedoresPorMoneda(
  Iterable<ProductSalesReportPorMoneda> filas,
) {
  final map = <String, _AcumProveedorMoneda>{};
  for (final f in filas) {
    final key = '${f.idProveedor}|${f.moneda}';
    final a = map.putIfAbsent(
      key,
      () => _AcumProveedorMoneda(
        idProveedor: f.idProveedor,
        nombreProveedor: f.nombreProveedor,
        moneda: f.moneda,
      ),
    );
    a.ingresos += f.ingresosNativos;
    a.cantidad += f.equivUnidadesBase;
    if (f.utilidadDisponible &&
        f.costoNativo != null &&
        f.gananciaNativa != null) {
      a.costo = (a.costo ?? 0) + f.costoNativo!;
      a.ganancia = (a.ganancia ?? 0) + f.gananciaNativa!;
    } else {
      a.utilidadCompleta = false;
    }
  }

  final reports = map.values.map((a) {
    final costo = a.utilidadCompleta ? (a.costo ?? 0.0) : 0.0;
    final ganancia = a.utilidadCompleta ? (a.ganancia ?? 0.0) : 0.0;
    final margen = a.utilidadCompleta && a.ingresos > 0
        ? (ganancia / a.ingresos) * 100
        : 0.0;
    return SupplierSalesReport(
      idProveedor: a.idProveedor,
      nombreProveedor: a.nombreProveedor,
      moneda: a.moneda,
      totalVentas: a.ingresos,
      totalCosto: costo,
      totalGanancia: ganancia,
      cantidadProductos: a.cantidad,
      margenPorcentaje: margen,
      utilidadDisponible: a.utilidadCompleta,
    );
  }).toList();

  reports.sort((a, b) {
    final byName = a.nombreProveedor.toLowerCase().compareTo(
      b.nombreProveedor.toLowerCase(),
    );
    if (byName != 0) return byName;
    return a.moneda.compareTo(b.moneda);
  });
  return reports;
}

class _AcumProveedorMoneda {
  final int idProveedor;
  final String nombreProveedor;
  final String moneda;
  double ingresos = 0;
  double? costo;
  double? ganancia;
  double cantidad = 0;
  bool utilidadCompleta = true;

  _AcumProveedorMoneda({
    required this.idProveedor,
    required this.nombreProveedor,
    required this.moneda,
  });
}

class ProductSalesReport {
  final int idTienda;
  final int idProducto;
  final String nombreProducto;
  final int idProveedor;
  final String nombreProveedor;
  final double precioVentaCup;
  final double precioCosto;
  final double valorUsd;
  final double precioCostoCup;
  final double totalVendido;
  final double ingresosTotales;
  final double costoTotalVendido;
  final double gananciaUnitaria;
  final double gananciaTotal;
  final bool esElaborado;
  final bool esServicio;

  // ─── FASE 3 · presentaciones (solo los devuelve la v5) ──────────────────
  //
  // La v4 sigue existiendo y no manda estos campos: los valores por defecto
  // dejan el modelo funcionando igual con las dos RPC.

  /// Desglose fisico por presentacion, tal como lo arma el SQL:
  /// `[{id_presentacion, presentacion_nombre, factor_rel, cantidad,
  ///    cantidad_formateada}, ...]`, ordenado de mayor a menor factor.
  final List<Map<String, dynamic>> desglosePresentaciones;

  /// Cantidad vendida convertida a unidades base (`SUM(cantidad * factor_rel)`).
  ///
  /// **Es esta la que hay que usar para el dinero**, no [totalVendido], que es
  /// la suma de cantidades fisicas y mezcla cajas con unidades. Cuando todo el
  /// producto se vendio en su presentacion base las dos coinciden, que es el
  /// caso de todas las tiendas hoy.
  final double equivUnidadesBase;

  /// Texto ya formateado por el SQL: "2 Cajas + 5 Unidades".
  ///
  /// Se prefiere sobre formatear en Dart para que el texto sea identico en la
  /// app, el kardex, los reportes y el PDF (mismo `fn_plural_presentacion`).
  final String cantidadFormateada;

  /// Cuantas presentaciones distintas se vendieron. 0 con la v4.
  final int nPresentaciones;

  /// Cuantos precios distintos se agregaron en esta fila.
  ///
  /// Con v5/por_turno_v2 (archivo 48) cada fila ya es un solo precio+costo
  /// (como v4), así que suele ser 1. Si fuera >1, [precioVentaCup] sería
  /// promedio ponderado.
  final int nPreciosDistintos;

  /// La fila se calculó con los precios VIGENTES del catálogo, no con los
  /// precios fijados en cada venta (`useCurrentPrices` de
  /// [SalesService.getProductSalesReport]).
  ///
  /// Son dos magnitudes distintas que el reporte no puede mezclar ni
  /// reetiquetar: `true` = proyección/análisis con catálogo actual (los
  /// importes cambian si el precio cambia hoy); `false` = histórico, que es
  /// la única rama comparable con la contabilidad de la venta.
  final bool usaPreciosActuales;

  /// La fila trae desglose por presentacion (v5) o no (v4).
  bool get tieneDesglose => desglosePresentaciones.isNotEmpty;

  /// El precio unitario es un promedio de varios precios del periodo.
  bool get precioEsPromedio => nPreciosDistintos > 1;

  /// Dinero de la fila: preferir totales SQL (ya suman costo/precio por
  /// presentación × cantidad). No recalcular con `precio × qty` a ciegas.
  double get ingresosReportados => ingresosTotales;
  double get costoReportado => costoTotalVendido;
  double get gananciaReportada => gananciaTotal;

  ProductSalesReport({
    required this.idTienda,
    required this.idProducto,
    required this.nombreProducto,
    this.idProveedor = 0,
    this.nombreProveedor = 'Sin Proveedor',
    required this.precioVentaCup,
    required this.precioCosto,
    required this.valorUsd,
    required this.precioCostoCup,
    required this.totalVendido,
    required this.ingresosTotales,
    required this.costoTotalVendido,
    required this.gananciaUnitaria,
    required this.gananciaTotal,
    this.esElaborado = false,
    this.esServicio = false,
    this.desglosePresentaciones = const [],
    double? equivUnidadesBase,
    String? cantidadFormateada,
    this.nPresentaciones = 0,
    this.nPreciosDistintos = 1,
    this.usaPreciosActuales = false,
  }) : equivUnidadesBase = equivUnidadesBase ?? totalVendido,
       cantidadFormateada = cantidadFormateada ?? '';

  factory ProductSalesReport.fromJson(
    Map<String, dynamic> json, {
    bool usaPreciosActuales = false,
  }) {
    // El jsonb llega como List<dynamic> de Map; con la v4 la clave no viene.
    final desglose = <Map<String, dynamic>>[];
    final rawDesglose = json['cantidades_por_presentacion'];
    if (rawDesglose is List) {
      for (final e in rawDesglose) {
        if (e is Map) desglose.add(Map<String, dynamic>.from(e));
      }
    }

    final totalVendido = (json['total_vendido'] ?? 0).toDouble();

    return ProductSalesReport(
      idTienda: json['id_tienda'] ?? 0,
      idProducto: json['id_producto'] ?? 0,
      nombreProducto: json['nombre_producto'] ?? '',
      idProveedor: (json['id_proveedor'] ?? 0) as int,
      nombreProveedor: json['nombre_proveedor'] ?? 'Sin Proveedor',
      precioVentaCup: (json['precio_venta_cup'] ?? 0).toDouble(),
      precioCosto: (json['precio_costo'] ?? 0).toDouble(),
      valorUsd: (json['valor_usd'] ?? 0).toDouble(),
      precioCostoCup: (json['precio_costo_cup'] ?? 0).toDouble(),
      totalVendido: totalVendido,
      ingresosTotales: (json['ingresos_totales'] ?? 0).toDouble(),
      costoTotalVendido: (json['costo_total_vendido'] ?? 0).toDouble(),
      gananciaUnitaria: (json['ganancia_unitaria'] ?? 0).toDouble(),
      gananciaTotal: (json['ganancia_total'] ?? 0).toDouble(),
      esElaborado: (json['es_elaborado'] ?? false) as bool,
      esServicio: (json['es_servicio'] ?? false) as bool,
      // FASE 3: con la v4 estas claves no existen y se cae a los defaults
      // (equiv = total_vendido, sin desglose, 1 precio).
      desglosePresentaciones: desglose,
      equivUnidadesBase:
          (json['equiv_unidades_base'] as num?)?.toDouble() ?? totalVendido,
      cantidadFormateada: json['cantidad_formateada'] as String?,
      nPresentaciones: (json['n_presentaciones'] as num?)?.toInt() ?? 0,
      nPreciosDistintos: (json['n_precios_distintos'] as num?)?.toInt() ?? 1,
      usaPreciosActuales: usaPreciosActuales,
    );
  }
}

class ProductAnalysis {
  final int idTienda;
  final int idProducto;
  final String nombreProducto;
  final double precioVentaCup;
  final double precioCosto;
  final double valorUsd;
  final double precioCostoCup;
  final double precioCostoUsd;
  final double gananciaUsd;
  final double gananciaCup;
  final double ganancia;
  final double porcGananciaCup;
  final double porGananciaUsd;

  ProductAnalysis({
    required this.idTienda,
    required this.idProducto,
    required this.nombreProducto,
    required this.precioVentaCup,
    required this.precioCosto,
    required this.valorUsd,
    required this.precioCostoCup,
    required this.precioCostoUsd,
    required this.gananciaUsd,
    required this.gananciaCup,
    required this.porcGananciaCup,
    required this.porGananciaUsd,
    required this.ganancia,
  });

  factory ProductAnalysis.fromJson(Map<String, dynamic> json) {
    return ProductAnalysis(
      idTienda: json['id_tienda'] ?? 0,
      idProducto: json['id_producto'] ?? 0,
      nombreProducto: json['nombre_producto'] ?? '',
      precioVentaCup: (json['precio_venta_cup'] ?? 0).toDouble(),
      precioCosto: (json['precio_costo'] ?? 0).toDouble(),
      valorUsd: (json['valor_usd'] ?? 1).toDouble(),
      precioCostoCup: (json['precio_costo_cup'] ?? 0).toDouble(),
      ganancia: (json['ganancia'] ?? 0).toDouble(),
      precioCostoUsd: (json['precio_costo_usd'] ?? 0).toDouble(),
      gananciaUsd: (json['ganancia_usd'] ?? 0).toDouble(),
      gananciaCup: (json['ganancia_cup'] ?? 0).toDouble(),
      porcGananciaCup: (json['porcentaje_ganancia_cup'] ?? 0).toDouble(),
      porGananciaUsd: (json['porcentaje_ganancia_usd'] ?? 0).toDouble(),
    );
  }

  // Calcular porcentaje de ganancia
  double get porcentajeGanancia {
    if (precioCostoCup == 0) return 0.0;
    return (ganancia / precioCostoCup) * 100;
  }

  // Precio venta en USD
  double get precioVentaUsd {
    if (valorUsd == 0) return 0.0;
    return precioVentaCup / valorUsd;
  }
}

class SupplierSalesReport {
  final int idProveedor;
  final String nombreProveedor;

  /// Moneda de venta de esta fila (CUP / USD). No se mezcla con otras.
  final String moneda;
  final double totalVentas;
  final double totalCosto;
  final double totalGanancia;
  final double cantidadProductos;
  final double margenPorcentaje;
  final bool utilidadDisponible;

  SupplierSalesReport({
    required this.idProveedor,
    required this.nombreProveedor,
    this.moneda = 'CUP',
    required this.totalVentas,
    required this.totalCosto,
    required this.totalGanancia,
    required this.cantidadProductos,
    required this.margenPorcentaje,
    this.utilidadDisponible = true,
  });

  factory SupplierSalesReport.fromJson(Map<String, dynamic> json) {
    return SupplierSalesReport(
      idProveedor: json['id_proveedor'] ?? 0,
      nombreProveedor: json['nombre_proveedor'] ?? 'Sin Proveedor',
      moneda: (json['moneda']?.toString() ?? 'CUP').toUpperCase(),
      totalVentas: (json['total_ventas'] ?? 0).toDouble(),
      totalCosto: (json['total_costo'] ?? 0).toDouble(),
      totalGanancia: (json['total_ganancia'] ?? 0).toDouble(),
      cantidadProductos: (json['cantidad_productos'] ?? 0).toDouble(),
      margenPorcentaje: (json['margen_porcentaje'] ?? 0).toDouble(),
      utilidadDisponible:
          json['utilidad_disponible'] == null ||
          json['utilidad_disponible'] == true ||
          json['utilidad_disponible'] == 1,
    );
  }
}

class ProductSalesWithSupplier {
  final int idTienda;
  final int idProducto;
  final String nombreProducto;
  final int idProveedor;
  final String nombreProveedor;
  final double precioVentaCup;
  final double precioCosto;
  final double valorUsd;
  final double precioCostoCup;
  final double totalVendido;
  final double ingresosTotales;
  final double costoTotalVendido;
  final double gananciaUnitaria;
  final double gananciaTotal;

  ProductSalesWithSupplier({
    required this.idTienda,
    required this.idProducto,
    required this.nombreProducto,
    required this.idProveedor,
    required this.nombreProveedor,
    required this.precioVentaCup,
    required this.precioCosto,
    required this.valorUsd,
    required this.precioCostoCup,
    required this.totalVendido,
    required this.ingresosTotales,
    required this.costoTotalVendido,
    required this.gananciaUnitaria,
    required this.gananciaTotal,
  });

  factory ProductSalesWithSupplier.fromJson(Map<String, dynamic> json) {
    int asInt(dynamic v) {
      if (v is int) return v;
      if (v is num) return v.toInt();
      return int.tryParse('$v') ?? 0;
    }

    return ProductSalesWithSupplier(
      idTienda: asInt(json['id_tienda']),
      idProducto: asInt(json['id_producto']),
      nombreProducto: json['nombre_producto'] ?? '',
      idProveedor: asInt(json['id_proveedor']),
      nombreProveedor: json['nombre_proveedor'] ?? 'Sin Proveedor',
      precioVentaCup: (json['precio_venta_cup'] ?? 0).toDouble(),
      precioCosto: (json['precio_costo'] ?? 0).toDouble(),
      valorUsd: (json['valor_usd'] ?? 1).toDouble(),
      precioCostoCup: (json['precio_costo_cup'] ?? 0).toDouble(),
      totalVendido: (json['total_vendido'] ?? 0).toDouble(),
      ingresosTotales: (json['ingresos_totales'] ?? 0).toDouble(),
      costoTotalVendido: (json['costo_total_vendido'] ?? 0).toDouble(),
      gananciaUnitaria: (json['ganancia_unitaria'] ?? 0).toDouble(),
      gananciaTotal: (json['ganancia_total'] ?? 0).toDouble(),
    );
  }
}

class SupplierProductOrderDetail {
  final int idProducto;
  final int idOperacion;
  final DateTime fechaCreacion;
  final DateTime fechaCompletado;
  final double cantidad;
  final String nombreCliente;

  SupplierProductOrderDetail({
    required this.idProducto,
    required this.idOperacion,
    required this.fechaCreacion,
    required this.fechaCompletado,
    required this.cantidad,
    required this.nombreCliente,
  });

  factory SupplierProductOrderDetail.fromJson(Map<String, dynamic> json) {
    DateTime parseDate(dynamic value) {
      if (value == null) return DateTime.fromMillisecondsSinceEpoch(0);
      if (value is DateTime) return value;
      return DateTime.tryParse(value.toString()) ??
          DateTime.fromMillisecondsSinceEpoch(0);
    }

    final cliente = (json['nombre_cliente'] ?? '').toString().trim();

    return SupplierProductOrderDetail(
      idProducto: json['id_producto'] is int
          ? json['id_producto'] as int
          : int.tryParse('${json['id_producto']}') ?? 0,
      idOperacion: json['id_operacion'] is int
          ? json['id_operacion'] as int
          : int.tryParse('${json['id_operacion']}') ?? 0,
      fechaCreacion: parseDate(json['fecha_creacion']),
      fechaCompletado: parseDate(json['fecha_completado']),
      cantidad: (json['cantidad'] as num?)?.toDouble() ?? 0.0,
      nombreCliente: cliente.isNotEmpty ? cliente : 'Sin cliente',
    );
  }
}

class SalesService {
  static final SupabaseClient _supabase = Supabase.instance.client;

  static Future<bool> hasUsdToCupRate({required DateTime fechaHasta}) async {
    final idTienda = await UserPreferencesService().getIdTienda();
    if (idTienda == null) return false;

    final nextDay = DateTime(
      fechaHasta.year,
      fechaHasta.month,
      fechaHasta.day + 1,
    ).toIso8601String().split('T')[0];
    final storeRates = await _supabase
        .from('tasa_cambio_extraoficial')
        .select('id')
        .eq('id_tienda', idTienda)
        .eq('id_moneda_origen', 2)
        .eq('id_moneda_destino', 1)
        .eq('activo', true)
        .gt('valor_cambio', 0)
        .lt('created_at', nextDay)
        .limit(1);
    if (storeRates.isNotEmpty) return true;

    final globalRates = await _supabase
        .from('tasas_conversion')
        .select('tasa')
        .eq('moneda_origen', 'USD')
        .eq('moneda_destino', 'CUP')
        .gt('tasa', 0)
        .limit(1);
    return globalRates.isNotEmpty;
  }

  static Future<List<ProductSalesReport>> getProductSalesReport({
    DateTime? fechaDesde,
    DateTime? fechaHasta,

    /// 'creacion' | 'completado' | 'turnos_abiertos'
    String filtroFecha = 'creacion',
    bool useCurrentPrices = false,

    /// Tienda a consultar. Si es null se usa la tienda activa de las
    /// preferencias. Lo usan los Home Screen Widgets, donde cada instancia
    /// puede apuntar a una tienda distinta de la activa en la app.
    int? storeId,
  }) async {
    final sw = Stopwatch()..start();
    print('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
    print('📊 [getProductSalesReport] Iniciando...');
    try {
      final userPrefs = UserPreferencesService();
      final idTienda = storeId ?? await userPrefs.getIdTienda();
      if (idTienda == null) {
        print('❌ [getProductSalesReport] No se pudo obtener id_tienda');
        return [];
      }

      final String? desde = fechaDesde?.toIso8601String().split('T')[0];
      final String? hasta = fechaHasta?.toIso8601String().split('T')[0];
      final bool porTurnos = filtroFecha == 'turnos_abiertos';
      final filtro = (!porTurnos && filtroFecha == 'completado')
          ? 'completado'
          : 'creacion';
      // FASE 3 presentaciones:
      // - v5: 1 fila/producto + desglose + equiv; unitarios = totales/equiv
      //   (parche 48). Dinero fiable en ingresos_totales / costo_total_vendido.
      // - por_turno_v2: mismo contrato que v5, con la MISMA ventana temporal
      //   que fn_reporte_ventas_por_turno (tab TPVs), para que las sumas
      //   cuadren. Costo = precio_promedio de ESA presentacion × cantidad.
      // Ver presentaciones_inventario/48_reporte_ventas_equiv_y_turno_v2.sql.
      final rpcName = porTurnos
          ? 'fn_reporte_ventas_con_proveedor_por_turno_v2'
          : useCurrentPrices
          ? 'fn_reporte_ventas_con_proveedor_precios_actuales'
          : 'fn_reporte_ventas_con_proveedor5';
      print('   RPC : $rpcName');
      print('   Tienda : $idTienda');
      print('   Desde  : ${desde ?? "(sin filtro)"}');
      print('   Hasta  : ${hasta ?? "(sin filtro)"}');
      print('   Filtro : ${porTurnos ? 'turnos_abiertos' : filtro}');

      final Map<String, dynamic> params = {'p_id_tienda': idTienda};
      if (!porTurnos) params['p_filtro_fecha'] = filtro;
      if (desde != null) params['p_fecha_desde'] = desde;
      if (hasta != null) params['p_fecha_hasta'] = hasta;

      dynamic response;
      try {
        response = await _supabase.rpc(rpcName, params: params);
      } catch (e) {
        // Solo se degrada a la v1 de turnos cuando el backend declara no
        // tener la v2 (función inexistente). Un error de red o de permisos
        // no es ausencia de capacidad: propagarlo evita presentar una
        // respuesta de otro contrato como si fuera la pedida.
        if (porTurnos && _esFuncionInexistente(e)) {
          print(
            '⚠️ [getProductSalesReport] $rpcName no disponible ($e). '
            'Fallback a fn_reporte_ventas_con_proveedor_por_turno',
          );
          response = await _supabase.rpc(
            'fn_reporte_ventas_con_proveedor_por_turno',
            params: params,
          );
        } else {
          rethrow;
        }
      }

      sw.stop();
      print('   ⏱ Respuesta en ${sw.elapsedMilliseconds} ms');

      if (response == null) {
        print('⚠️ [getProductSalesReport] La RPC devolvió null');
        return [];
      }

      if (response is! List) {
        print(
          '❌ [getProductSalesReport] Tipo inesperado: ${response.runtimeType}',
        );
        print('   Datos: $response');
        // Un payload de otra forma es una violación del contrato: visible,
        // no una lista vacía disfrazada de «sin ventas».
        throw const ReporteContratoException(
          'fn_reporte_ventas',
          'la RPC no devolvió una lista de filas',
        );
      }

      print('   Filas recibidas: ${response.length}');

      final List<ProductSalesReport> reports = [];
      int parseErrors = 0;
      for (final item in response) {
        try {
          final r = ProductSalesReport.fromJson(
            Map<String, dynamic>.from(item as Map),
            usaPreciosActuales: useCurrentPrices,
          );
          reports.add(r);
          print(
            '   🔹 ${r.nombreProducto}'
            ' | precio_cup=${r.precioVentaCup}'
            ' | cant=${r.totalVendido}'
            ' | equiv=${r.equivUnidadesBase}'
            ' | ingresos_sql=${r.ingresosTotales}'
            ' | costo_sql=${r.costoTotalVendido}',
          );
        } catch (e) {
          parseErrors++;
          print('⚠️ [getProductSalesReport] Error parseando fila: $e');
          print('   Fila: $item');
        }
      }

      if (parseErrors > 0) {
        print(
          '⚠️ [getProductSalesReport] $parseErrors filas no pudieron parsearse',
        );
      }
      print('✅ [getProductSalesReport] ${reports.length} productos cargados');
      print('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
      return reports;
    } catch (e, stack) {
      sw.stop();
      print(
        '❌ [getProductSalesReport] Error después de ${sw.elapsedMilliseconds} ms',
      );
      print('   Excepción : $e');
      print('   Tipo      : ${e.runtimeType}');
      print('   Stack     :\n$stack');
      print('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
      // Los errores se propagan: un fallo de red o de permisos no puede
      // convertirse en «0 productos vendidos» sin que el consumidor lo sepa.
      rethrow;
    }
  }

  /// Reporte de ventas por producto × moneda de venta.
  ///
  /// Prefiere `fn_reporte_ventas_producto_por_moneda`. Si la función no existe
  /// en el backend, cae al reporte CUP consolidado y marca
  /// [ProductSalesReportPorMoneda.desdeFallbackCup] — no inventa un desglose
  /// USD. Con `useCurrentPrices` también usa el fallback CUP: la RPC por
  /// moneda es utilidad histórica realizada, no proyección de catálogo.
  static Future<List<ProductSalesReportPorMoneda>>
  getProductSalesReportPorMoneda({
    DateTime? fechaDesde,
    DateTime? fechaHasta,
    String filtroFecha = 'creacion',
    bool useCurrentPrices = false,
    int? storeId,
    int? idAlmacen,
  }) async {
    if (useCurrentPrices) {
      final cup = await getProductSalesReport(
        fechaDesde: fechaDesde,
        fechaHasta: fechaHasta,
        filtroFecha: filtroFecha,
        useCurrentPrices: true,
        storeId: storeId,
      );
      return cup.map(ProductSalesReportPorMoneda.fromCupReport).toList();
    }

    final userPrefs = UserPreferencesService();
    final idTienda = storeId ?? await userPrefs.getIdTienda();
    if (idTienda == null) return [];

    final String? desde = fechaDesde?.toIso8601String().split('T')[0];
    final String? hasta = fechaHasta?.toIso8601String().split('T')[0];
    final bool porTurnos = filtroFecha == 'turnos_abiertos';
    final filtro = (!porTurnos && filtroFecha == 'completado')
        ? 'completado'
        : 'creacion';

    final params = <String, dynamic>{
      'p_id_tienda': idTienda,
      'p_filtro_fecha': filtro,
      if (desde != null) 'p_fecha_desde': desde,
      if (hasta != null) 'p_fecha_hasta': hasta,
      if (idAlmacen != null) 'p_id_almacen': idAlmacen,
    };

    try {
      final response = await _supabase.rpc(
        'fn_reporte_ventas_producto_por_moneda',
        params: params,
      );
      if (response == null) return [];
      if (response is! List) {
        throw const ReporteContratoException(
          'fn_reporte_ventas_producto_por_moneda',
          'la RPC no devolvió una lista de filas',
        );
      }
      return [
        for (final item in response)
          if (item is Map)
            ProductSalesReportPorMoneda.fromJson(
              Map<String, dynamic>.from(item),
            ),
      ];
    } catch (e) {
      if (!_esFuncionInexistente(e)) rethrow;
      print(
        '⚠️ [getProductSalesReportPorMoneda] RPC no disponible ($e). '
        'Fallback al reporte CUP consolidado.',
      );
      final cup = await getProductSalesReport(
        fechaDesde: fechaDesde,
        fechaHasta: fechaHasta,
        filtroFecha: filtroFecha,
        useCurrentPrices: false,
        storeId: storeId,
      );
      return cup.map(ProductSalesReportPorMoneda.fromCupReport).toList();
    }
  }

  /// ¿El error indica que la RPC no existe en el backend desplegado?
  ///
  /// PostgREST devuelve PGRST202/404 cuando la función o su firma no está en
  /// el schema cache. Solo esa condición autoriza degradar a una RPC vieja;
  /// permisos denegados, timeouts o payloads corruptos no son ausencia de
  /// capacidad y deben verse como error.
  static bool _esFuncionInexistente(Object e) {
    final texto = e.toString();
    return texto.contains('PGRST202') ||
        texto.contains('404') ||
        texto.contains('does not exist') ||
        texto.contains('Could not find');
  }

  static Future<List<Map<String, dynamic>>> getProductChronologicalReport({
    required int productId,
    DateTime? fechaDesde,
    DateTime? fechaHasta,
    String filtroFecha = 'creacion',
  }) async {
    final idTienda = await UserPreferencesService().getIdTienda();
    if (idTienda == null) {
      throw Exception('No se pudo obtener la tienda actual');
    }

    final params = <String, dynamic>{
      'p_id_tienda': idTienda,
      'p_id_producto': productId,
      'p_filtro_fecha': filtroFecha == 'completado' ? 'completado' : 'creacion',
    };
    if (fechaDesde != null) {
      params['p_fecha_desde'] = fechaDesde.toIso8601String().split('T')[0];
    }
    if (fechaHasta != null) {
      params['p_fecha_hasta'] = fechaHasta.toIso8601String().split('T')[0];
    }

    final response = await _supabase.rpc(
      'fn_reporte_cronologico_producto',
      params: params,
    );
    if (response == null) return [];
    final events = List<Map<String, dynamic>>.from(response as List);

    // Enriquecer los eventos de venta con los métodos de pago de la operación.
    final saleOperationIds = events
        .where((e) => e['tipo_evento']?.toString() == 'venta')
        .map((e) => e['id_operacion'])
        .whereType<int>()
        .toSet()
        .toList();

    if (saleOperationIds.isNotEmpty) {
      try {
        final paymentsResponse = await _supabase
            .from('app_dat_operacion_venta')
            .select(
              'id_operacion, app_dat_pago_venta(monto, app_nom_medio_pago(denominacion, es_efectivo, es_digital))',
            )
            .inFilter('id_operacion', saleOperationIds);

        final paymentsByOperation = <int, List<Map<String, dynamic>>>{};
        for (final row in List<Map<String, dynamic>>.from(paymentsResponse)) {
          final opId = row['id_operacion'] as int?;
          if (opId == null) continue;
          final payments = row['app_dat_pago_venta'];
          if (payments is List) {
            final parsed = payments
                .map((p) => Map<String, dynamic>.from(p as Map))
                .toList();
            paymentsByOperation[opId] = parsed;
          }
        }

        for (final event in events) {
          if (event['tipo_evento']?.toString() != 'venta') continue;
          final opId = event['id_operacion'] as int?;
          if (opId == null) continue;
          final payments = paymentsByOperation[opId] ?? [];
          final labels = payments
              .map((p) {
                final medio = p['app_nom_medio_pago'];
                if (medio is Map) {
                  return medio['denominacion']?.toString() ?? 'Desconocido';
                }
                return 'Desconocido';
              })
              .where((l) => l.isNotEmpty)
              .toSet()
              .toList();
          event['metodo_pago'] = labels.isEmpty ? '-' : labels.join(', ');
          event['pagos_detalle'] = payments;
        }
      } catch (e) {
        print('⚠️ No se pudieron cargar métodos de pago: $e');
      }
    }

    return events;
  }

  // Get date ranges for filters
  static DateTime getStartOfDay() =>
      DateTime.now().copyWith(hour: 0, minute: 0, second: 0, microsecond: 0);
  static DateTime getStartOfWeek() {
    final now = DateTime.now();
    final weekday = now.weekday;
    return now
        .subtract(Duration(days: weekday - 1))
        .copyWith(hour: 0, minute: 0, second: 0, microsecond: 0);
  }

  static DateTime getStartOfMonth() =>
      DateTime(DateTime.now().year, DateTime.now().month, 1);
  static DateTime getStartOfYear() => DateTime(DateTime.now().year, 1, 1);

  static Map<String, DateTime> _getDateRangeForPeriod(String period) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    switch (period) {
      case 'Hoy':
        return {
          'start': today,
          'end': today
              .add(const Duration(days: 1))
              .subtract(const Duration(seconds: 1)),
        };
      case 'Esta Semana':
        final startOfWeek = today.subtract(Duration(days: now.weekday - 1));
        return {
          'start': startOfWeek,
          'end': startOfWeek
              .add(const Duration(days: 7))
              .subtract(const Duration(seconds: 1)),
        };
      case 'Este Mes':
        final startOfMonth = DateTime(now.year, now.month, 1);
        final endOfMonth = DateTime(
          now.year,
          now.month + 1,
          1,
        ).subtract(const Duration(seconds: 1));
        return {'start': startOfMonth, 'end': endOfMonth};
      case 'Este Año':
        final startOfYear = DateTime(now.year, 1, 1);
        final endOfYear = DateTime(
          now.year + 1,
          1,
          1,
        ).subtract(const Duration(seconds: 1));
        return {'start': startOfYear, 'end': endOfYear};
      default:
        return {
          'start': today,
          'end': today
              .add(const Duration(days: 1))
              .subtract(const Duration(seconds: 1)),
        };
    }
  }

  static Future<Map<String, dynamic>> getSalesMetrics(String period) async {
    try {
      final userPrefs = UserPreferencesService();
      final storeId = await userPrefs.getIdTienda();

      print('=== DEBUG getSalesMetrics ===');
      print('Period: $period');
      print('Store ID: $storeId');

      final dateRange = _getDateRangeForPeriod(period);
      final startDate = dateRange['start']!.toIso8601String().split('T')[0];
      final endDate = dateRange['end']!.toIso8601String().split('T')[0];

      print('Date range calculated:');
      print('- Start date: $startDate');
      print('- End date: $endDate');
      print('- Start DateTime: ${dateRange['start']}');
      print('- End DateTime: ${dateRange['end']}');

      final params = {
        'p_id_tienda': storeId,
        'p_fecha_desde': startDate,
        'p_fecha_hasta': endDate,
      };

      print('Parameters being sent to fn_reporte_ventas_ganancias:');
      print(
        '- p_id_tienda: ${params['p_id_tienda']} (type: ${params['p_id_tienda'].runtimeType})',
      );
      print(
        '- p_fecha_desde: ${params['p_fecha_desde']} (type: ${params['p_fecha_desde'].runtimeType})',
      );
      print(
        '- p_fecha_hasta: ${params['p_fecha_hasta']} (type: ${params['p_fecha_hasta'].runtimeType})',
      );

      print('Calling RPC function...');
      final response = await Supabase.instance.client.rpc(
        'fn_reporte_ventas_ganancias',
        params: params,
      );

      print('Raw response received:');
      print('- Response type: ${response.runtimeType}');
      print('- Response length: ${response?.length ?? 'null'}');
      print('- Response content: $response');

      if (response == null || response.isEmpty) {
        print('No data received - returning zeros');
        return {'totalSales': 0.0, 'transactionCount': 0};
      }

      double totalSales = 0.0;
      int transactionCount = 0;

      print('Processing ${response.length} items:');
      for (int i = 0; i < response.length; i++) {
        var item = response[i];
        print('Item $i: $item');
        print('- Item type: ${item.runtimeType}');
        print('- Keys: ${item.keys.toList()}');

        final ingresoTotal =
            (item['ingresos_totales'] as num?)?.toDouble() ?? 0.0;
        final totalVendido = (item['total_vendido'] as num?)?.toDouble() ?? 0.0;

        print(
          '- ingresos_totales: $ingresoTotal (raw: ${item['ingresos_totales']})',
        );
        print('- total_vendido: $totalVendido (raw: ${item['total_vendido']})');

        totalSales += ingresoTotal;
        if (totalVendido > 0) {
          transactionCount++;
        }
      }

      final result = {
        'totalSales': totalSales,
        'transactionCount': transactionCount,
      };

      print('Final calculated metrics:');
      print('- Total Sales: $totalSales');
      print('- Transaction Count: $transactionCount');
      print('=== END DEBUG getSalesMetrics ===');

      return result;
    } catch (e) {
      print('ERROR in getSalesMetrics: $e');
      print('Error type: ${e.runtimeType}');
      print('Stack trace: ${StackTrace.current}');
      return {'totalSales': 0.0, 'transactionCount': 0};
    }
  }

  static Future<List<ProductAnalysis>> getProductAnalysis({
    DateTime? fechaDesde,
    DateTime? fechaHasta,

    /// Tienda a consultar; null = tienda activa. Necesario para los Home
    /// Screen Widgets, que pueden apuntar a otra tienda.
    int? storeId,
  }) async {
    try {
      // Get store ID from preferences
      final userPrefs = UserPreferencesService();
      final idTienda = storeId ?? await userPrefs.getIdTienda();
      if (idTienda == null) {
        print('Error: No se pudo obtener el ID de tienda');
        return [];
      }

      print('Calling fn_vista_precios_productos with:');
      print('- id_tienda: $idTienda');
      print('- fecha_desde: $fechaDesde');
      print('- fecha_hasta: $fechaHasta');

      // Prepare parameters
      final Map<String, dynamic> params = {'p_id_tienda': idTienda};

      /*if (fechaDesde != null) {
        params['p_fecha_desde'] = fechaDesde.toIso8601String().split('T')[0];
      }
      if (fechaHasta != null) {
        params['p_fecha_hasta'] = fechaHasta.toIso8601String().split('T')[0];
      }*/

      print('Final params: $params');

      // Call the RPC function
      final response = await _supabase.rpc(
        'fn_vista_precios_productos3',
        params: params,
      );

      print('Response received: ${response?.length ?? 0} products');

      if (response == null) {
        print('No response from fn_vista_precios_productos');
        return [];
      }

      // Parse response into ProductAnalysis objects
      final List<ProductAnalysis> productAnalysis = [];
      for (var item in response) {
        try {
          final analysis = ProductAnalysis.fromJson(item);
          productAnalysis.add(analysis);
          print('Parsed product: ${analysis.nombreProducto}');
        } catch (e) {
          print('Error parsing product analysis item: $e');
          print('Item data: $item');
        }
      }

      print(
        'Successfully parsed ${productAnalysis.length} product analysis records',
      );
      return productAnalysis;
    } catch (e) {
      print('Error in getProductAnalysis: $e');
      return [];
    }
  }

  static Future<List<CashDelivery>> getCashDeliveries({
    required DateTime fechaInicio,
    required DateTime fechaFin,
    String? uuidUsuario,
    int? turnoId,
  }) async {
    try {
      print('Calling fn_listar_entregas_por_fechas_usuario with:');
      print('- p_fecha_inicio: $fechaInicio');
      print('- p_fecha_fin: $fechaFin');
      print('- p_uuid_usuario: $uuidUsuario');
      print('- p_id_turno: $turnoId');

      final Map<String, dynamic> params = {
        'p_fecha_inicio': instanteEntregaParaRpc(fechaInicio),
        'p_fecha_fin': instanteEntregaParaRpc(fechaFin),
      };

      if (uuidUsuario != null) {
        params['p_uuid_usuario'] = uuidUsuario;
      }
      if (turnoId != null) {
        params['p_id_turno'] = turnoId;
      }

      // Un backend anterior no tiene p_id_turno. En ese caso se repite la
      // llamada sin el parámetro y el corte por turno queda en el cliente.
      dynamic response;
      try {
        response = await _supabase.rpc(
          'fn_listar_entregas_por_fechas_usuario',
          params: params,
        );
      } catch (e) {
        if (turnoId == null || !_isRpcUnavailable(e)) rethrow;
        params.remove('p_id_turno');
        print(
          '⚠️ fn_listar_entregas_por_fechas_usuario sin p_id_turno ($e). '
          'Se filtra el turno en el cliente.',
        );
        response = await _supabase.rpc(
          'fn_listar_entregas_por_fechas_usuario',
          params: params,
        );
      }

      print('Response received: ${response?.length ?? 0} cash deliveries');

      if (response == null) {
        print('No data received from fn_listar_entregas_por_fechas_usuario');
        return [];
      }

      // Convert response to CashDelivery objects
      final List<CashDelivery> deliveries = [];
      for (final item in response) {
        try {
          final delivery = CashDelivery.fromJson(item);
          deliveries.add(delivery);
          print(
            'Added delivery: ID ${delivery.id} - Monto: \$${delivery.montoEntrega} - Motivo: ${delivery.motivoEntrega}',
          );
        } catch (e) {
          print('Error parsing cash delivery item: $e');
          print('Item data: $item');
        }
      }

      return filtrarEntregasPorTurno(deliveries, turnoId);
    } catch (e) {
      print('Error in getCashDeliveries: $e');
      return [];
    }
  }

  static Future<List<SalesVendorReport>> getSalesVendorReport({
    DateTime? fechaDesde,
    DateTime? fechaHasta,
    String? uuidUsuario,
    bool hastaCierreTurno = false,

    /// Tienda a consultar; null = tienda activa. Necesario para los Home
    /// Screen Widgets, que pueden apuntar a otra tienda.
    int? storeId,
  }) async {
    try {
      // Get store ID from preferences
      final userPrefs = UserPreferencesService();
      final idTienda = storeId ?? await userPrefs.getIdTienda();
      if (idTienda == null) {
        print('Error: No se pudo obtener el ID de tienda');
        return [];
      }

      print('Calling fn_reporte_ventas_por_vendedor with:');
      print('- p_id_tienda: $idTienda');
      print('- p_fecha_desde: $fechaDesde');
      print('- p_fecha_hasta: $fechaHasta');
      print('- p_uuid_usuario: $uuidUsuario');
      print('- p_hasta_cierre_turno: $hastaCierreTurno');

      // Prepare parameters
      final Map<String, dynamic> params = {
        'p_id_tienda': idTienda,
        'p_hasta_cierre_turno': hastaCierreTurno,
      };

      if (fechaDesde != null) {
        params['p_fecha_desde'] = fechaDesde.toIso8601String().split('T')[0];
      }
      if (fechaHasta != null) {
        params['p_fecha_hasta'] = fechaHasta.toIso8601String().split('T')[0];
      }
      // if (uuidUsuario != null) {
      //   params['p_uuid_usuario'] = uuidUsuario;
      // }

      // Call the RPC function
      final response = await _supabase.rpc(
        'fn_reporte_ventas_por_vendedor_sch',
        params: params,
      );

      print('Response received: ${response?.length ?? 0} vendors');

      if (response == null) {
        print('No data received from fn_reporte_ventas_por_vendedor');
        return [];
      }

      // Convert response to SalesVendorReport objects
      final List<SalesVendorReport> reports = [];
      for (final item in response) {
        try {
          final report = SalesVendorReport.fromJson(item);
          reports.add(report);
          print(
            'Added vendor: ${report.nombreCompleto} - Total ventas: ${report.totalVentas} - Total dinero: \$${report.totalDineroGeneral}',
          );
        } catch (e) {
          print('Error parsing sales vendor report item: $e');
          print('Item data: $item');
        }
      }

      print('Successfully parsed ${reports.length} sales vendor reports');
      return reports;
    } catch (e) {
      print('Error in getSalesVendorReport: $e');
      return [];
    }
  }

  /// Una fila por turno de `app_dat_caja_turno` (apertura en el rango).
  /// Usado por el tab TPVs del admin: no agrega varios turnos del mismo TPV.
  ///
  /// Consulta la v2 del reporte, que añade el desglose por divisa y el
  /// consolidado en moneda base; si esa función aún no está desplegada cae a la
  /// v1, que devuelve las mismas columnas sin las dos nuevas.
  static Future<List<SalesVendorReport>> getSalesVendorReportByTurno({
    DateTime? fechaDesde,
    DateTime? fechaHasta,
    String? uuidUsuario,
    int? storeId,
  }) async {
    try {
      final userPrefs = UserPreferencesService();
      final idTienda = storeId ?? await userPrefs.getIdTienda();
      if (idTienda == null) {
        print('Error: No se pudo obtener el ID de tienda');
        return [];
      }

      final params = <String, dynamic>{'p_id_tienda': idTienda};
      if (fechaDesde != null) {
        params['p_fecha_desde'] = fechaDesde.toIso8601String().split('T')[0];
      }
      if (fechaHasta != null) {
        params['p_fecha_hasta'] = fechaHasta.toIso8601String().split('T')[0];
      }
      if (uuidUsuario != null) {
        params['p_uuid_usuario'] = uuidUsuario;
      }

      // El backend y las apps se despliegan por separado: producción puede
      // tener la v2 mientras una instalación apunta a un Supabase que aún no
      // la tiene. Sólo la ausencia de la función justifica el fallback; los
      // errores reales se propagan al catch de abajo.
      const rpcV2 = 'fn_reporte_ventas_por_turno_v2';
      const rpcV1 = 'fn_reporte_ventas_por_turno';
      var rpcName = rpcV2;
      print('Calling $rpcV2 with: $params');
      dynamic response;
      try {
        response = await _supabase.rpc(rpcName, params: params);
      } catch (e) {
        if (!_isRpcUnavailable(e)) rethrow;
        rpcName = rpcV1;
        print('⚠️ $rpcV2 no disponible ($e). Fallback a $rpcV1');
        response = await _supabase.rpc(rpcName, params: params);
      }

      if (response == null) {
        print('No data received from $rpcName');
        return [];
      }

      final reports = <SalesVendorReport>[];
      for (final item in response) {
        try {
          reports.add(
            SalesVendorReport.fromJson(Map<String, dynamic>.from(item as Map)),
          );
        } catch (e) {
          print('Error parsing turno report item: $e');
          print('Item data: $item');
        }
      }
      print('Successfully parsed ${reports.length} turno sales reports');
      return reports;
    } catch (e) {
      print('Error in getSalesVendorReportByTurno: $e');
      return [];
    }
  }

  /// ¿El fallo es «esa RPC no existe» y no un error real de la consulta?
  ///
  /// PostgREST responde PGRST202 cuando la función no está en su schema cache y
  /// Postgres 42883 cuando el nombre no existe; ambos casos significan que el
  /// backend va por detrás de la app y justifican el fallback. Cualquier otro
  /// error (permisos, timeout) se propaga: repetir la consulta contra la versión
  /// anterior ocultaría el fallo y duplicaría la carga.
  static bool _isRpcUnavailable(Object error) {
    if (error is! PostgrestException) return false;
    return error.code == 'PGRST202' ||
        error.code == '404' ||
        error.code == '42883' ||
        error.message.contains('Could not find the function');
  }

  /// Contabilización por divisa. Prefiere `fn_reporte_ventas_por_moneda_v2`
  /// (cohorte de ventas completadas: el pago se atribuye a la venta, no a
  /// la fecha del cobro) y cae a la v1 solo cuando esa función no existe.
  /// Un error de red, de permisos o de contrato no se reinterpreta con la
  /// lista vieja.
  ///
  /// La v2 declara `magnitud = cobrado` y `base_temporal = cohorte_ventas`,
  /// y marca incompleto un cobro sin equivalente CUP. La v1 no trae ese
  /// envelope: las filas se leen igual y la pantalla no añade la aclaración.
  ///
  /// `importe_consolidado` es presentación con la tasa de consolidación
  /// actual. `importe_base` es el equivalente CUP histórico. No se suman
  /// los nativos entre divisas.
  ///
  /// `idTpv` es opcional: omitido agrega todos los TPVs de la tienda.
  ///
  /// El error se propaga: la pestaña «Por moneda» distingue «no hubo
  /// ventas» (lista vacía) de «la consulta falló».
  static Future<ConsultaVentasPorMoneda> getVentasPorMoneda({
    required int idTienda,
    required DateTime desde,
    required DateTime hasta,
    int? idTpv,
  }) async {
    final params = <String, dynamic>{
      'p_id_tienda': idTienda,
      'p_desde': desde.toIso8601String().split('T')[0],
      'p_hasta': hasta.toIso8601String().split('T')[0],
    };
    if (idTpv != null) {
      params['p_id_tpv'] = idTpv;
    }

    try {
      print('Calling fn_reporte_ventas_por_moneda_v2 with: $params');
      final response = await _supabase.rpc(
        'fn_reporte_ventas_por_moneda_v2',
        params: params,
      );
      if (response is! Map) {
        throw const ReporteContratoException(
          'fn_reporte_ventas_por_moneda_v2',
          'se esperaba el envelope del reporte',
        );
      }
      return ConsultaVentasPorMoneda.desdeV2(
        Map<String, dynamic>.from(response),
      );
    } catch (e) {
      if (e is ReporteContratoException || !rpcAusente(e)) rethrow;
      print(
        '⚠️ fn_reporte_ventas_por_moneda_v2 no disponible ($e). Fallback v1',
      );
    }

    print('Calling fn_reporte_ventas_por_moneda with: $params');
    final response = await _supabase.rpc(
      'fn_reporte_ventas_por_moneda',
      params: params,
    );
    if (response == null) {
      return const ConsultaVentasPorMoneda(filas: []);
    }
    if (response is! List) {
      throw const ReporteContratoException(
        'fn_reporte_ventas_por_moneda',
        'se esperaba la lista de divisas',
      );
    }
    return ConsultaVentasPorMoneda.desdeV1(response);
  }

  /// Auditoría de órdenes del período. Prefiere `reporte_ordenes_json_v2`
  /// y cae a `reporte_ordenes_json` solo si la v2 no está desplegada.
  ///
  /// La v2 conserva `ordenes_completas` / `ordenes_incompletas` y añade el
  /// neto nativo por línea. Un payload que no sea objeto es error de
  /// contrato, no una auditoría vacía.
  static Future<Map<String, dynamic>> getReporteOrdenesJson({
    required int idTienda,
    required DateTime desde,
    required DateTime hasta,
    int? idTpv,
  }) async {
    final params = <String, dynamic>{
      'p_id_tienda': idTienda,
      'p_fecha_desde': desde.toIso8601String(),
      'p_fecha_hasta': hasta.toIso8601String(),
      'p_id_tpv': idTpv,
    };

    dynamic response;
    try {
      print('Calling reporte_ordenes_json_v2 with: $params');
      response = await _supabase.rpc('reporte_ordenes_json_v2', params: params);
    } catch (e) {
      if (!rpcAusente(e)) rethrow;
      print('⚠️ reporte_ordenes_json_v2 no disponible ($e). Fallback v1');
      response = await _supabase.rpc('reporte_ordenes_json', params: params);
    }
    if (response is! Map) {
      throw const ReporteContratoException(
        'reporte_ordenes_json',
        'se esperaba el documento de órdenes',
      );
    }
    return ReporteOrdenes.adaptar(Map<String, dynamic>.from(response));
  }

  /// Solo la ausencia de la función autoriza leer la versión anterior.
  /// Permisos, red y contrato no entran aquí.
  static bool rpcAusente(Object error) => _esFuncionInexistente(error);

  /// Ids de operación de apertura y cierre del turno. `null` si no se pudieron
  /// leer: el llamador cae entonces a la ventana de fechas.
  static Future<RangoOperacionesTurno?> getRangoOperacionesTurno(
    int idTurno,
  ) async {
    try {
      final fila = await _supabase
          .from('app_dat_caja_turno')
          .select('id_operacion_apertura, id_operacion_cierre')
          .eq('id', idTurno)
          .maybeSingle();
      if (fila == null) return null;
      int? entero(dynamic v) =>
          v == null ? null : (v is num ? v.toInt() : int.tryParse('$v'));
      return RangoOperacionesTurno(
        apertura: entero(fila['id_operacion_apertura']),
        cierre: entero(fila['id_operacion_cierre']),
      );
    } catch (e) {
      print('Error leyendo rango de operaciones del turno $idTurno: $e');
      return null;
    }
  }

  static Future<List<VendorOrder>> getVendorOrders({
    required DateTime fechaDesde,
    required DateTime fechaHasta,
    required String uuidUsuario,
    int? idOperacionDesde,
    int? idOperacionHasta,
    int? idEstado,
    int? idTpv,
  }) async {
    try {
      // Get store ID from preferences
      final userPrefs = UserPreferencesService();
      final idTienda = await userPrefs.getIdTienda();
      if (idTienda == null) {
        print('Error: No se pudo obtener el ID de tienda');
        return [];
      }

      print('Calling listar_ordenes for vendor orders with:');
      print('- id_tienda_param: $idTienda');
      print('- fecha_desde_param: $fechaDesde');
      print('- fecha_hasta_param: $fechaHasta');
      print('- id_usuario_param: $uuidUsuario');

      final rpcParams = {
        'con_inventario_param': false,
        'fecha_desde_param': fechaDesde.toIso8601String().split('T')[0],
        'fecha_hasta_param': fechaHasta.toIso8601String().split('T')[0],
        'id_estado_param': idEstado,
        'id_tienda_param': idTienda,
        'id_tipo_operacion_param': null, // Todas las operaciones
        'id_tpv_param': idTpv,
        'id_usuario_param': uuidUsuario,
        'limite_param': null,
        'pagina_param': null,
        'solo_pendientes_param': false,
      };

      final response = await _supabase.rpc('listar_ordenes', params: rpcParams);

      print('Response received: ${response?.length ?? 0} orders');

      if (response == null) {
        print('No data received from listar_ordenes');
        return [];
      }

      // Convert response to VendorOrder objects and filter by tipo_operacion
      final List<VendorOrder> orders = [];
      for (final item in response) {
        try {
          final order = VendorOrder.fromJson(item);

          // Filter only orders that contain "Venta" in tipo_operacion
          final tipoOperacion = item['tipo_operacion']?.toString() ?? '';
          if (tipoOperacion.toLowerCase().contains('venta')) {
            orders.add(order);
            print(
              'Added order: #${order.idOperacion} - Total: \$${order.totalOperacion} - Items: ${order.cantidadItems} - Tipo: $tipoOperacion',
            );
          } else {
            print(
              'Filtered out order #${order.idOperacion} - Tipo: $tipoOperacion (not a Venta)',
            );
          }
        } catch (e) {
          print('Error parsing order: $e');
          print('Item data: $item');
        }
      }

      if (idOperacionDesde != null || idOperacionHasta != null) {
        final filtradas = orders.where((order) {
          final id = order.idOperacion;
          if (idOperacionDesde != null && id < idOperacionDesde) return false;
          if (idOperacionHasta != null && id > idOperacionHasta) return false;
          return true;
        }).toList();
        await _enrichVendorOrderItemsProductoV1(filtradas);
        return filtradas;
      }

      await _enrichVendorOrderItemsProductoV1(orders);
      return orders;
    } catch (e) {
      print('Error in getVendorOrders: $e');
      return [];
    }
  }

  /// Completa `detalles.items` con moneda/medio/importes nativos cuando
  /// `listar_ordenes` aún no los manda. Sin esto, líneas USD del mismo
  /// producto se ven iguales (o se filtraban por `precio_unitario` nulo).
  static Future<void> _enrichVendorOrderItemsProductoV1(
    List<VendorOrder> orders,
  ) async {
    if (orders.isEmpty) return;

    final needsEnrichment = orders.any((order) {
      final items = order.detalles['items'];
      if (items is! List || items.isEmpty) return false;
      return items.any((item) {
        if (item is! Map) return false;
        final moneda = item['moneda_venta']?.toString().trim() ?? '';
        return moneda.isEmpty;
      });
    });
    if (!needsEnrichment) return;

    final ids = orders.map((o) => o.idOperacion).toList();
    try {
      final rows = await _supabase
          .from('app_dat_extraccion_productos')
          .select(
            'id, id_operacion, moneda_venta, id_medio_pago_seleccionado, '
            'precio_unitario_nativo, importe_neto_nativo, tasa_cambio_cup, '
            'version_monetaria, id_linea_cliente',
          )
          .inFilter('id_operacion', ids);

      if (rows.isEmpty) return;

      final medioIds = <int>{};
      for (final row in rows) {
        final idMedio = row['id_medio_pago_seleccionado'];
        if (idMedio is num) medioIds.add(idMedio.toInt());
      }

      final mediosPorId = <int, String>{};
      if (medioIds.isNotEmpty) {
        final medios = await _supabase
            .from('app_nom_medio_pago')
            .select('id, denominacion')
            .inFilter('id', medioIds.toList());
        for (final m in medios) {
          final id = m['id'];
          if (id is num) {
            mediosPorId[id.toInt()] = m['denominacion']?.toString() ?? '';
          }
        }
      }

      final porOperacion = <int, Map<int, Map<String, dynamic>>>{};
      for (final row in rows) {
        final idOp = (row['id_operacion'] as num?)?.toInt();
        final idExt = (row['id'] as num?)?.toInt();
        if (idOp == null || idExt == null) continue;
        porOperacion.putIfAbsent(idOp, () => {})[idExt] =
            Map<String, dynamic>.from(row);
      }

      for (final order in orders) {
        final items = order.detalles['items'];
        if (items is! List) continue;
        final porExt = porOperacion[order.idOperacion];
        if (porExt == null || porExt.isEmpty) continue;

        for (final item in items) {
          if (item is! Map) continue;
          final idExt = (item['id_extraccion'] as num?)?.toInt();
          if (idExt == null) continue;
          final extra = porExt[idExt];
          if (extra == null) continue;

          item['moneda_venta'] ??= extra['moneda_venta'];
          item['id_medio_pago_seleccionado'] ??=
              extra['id_medio_pago_seleccionado'];
          item['precio_unitario_nativo'] ??= extra['precio_unitario_nativo'];
          item['importe_neto_nativo'] ??= extra['importe_neto_nativo'];
          item['tasa_cambio_cup'] ??= extra['tasa_cambio_cup'];
          item['version_monetaria'] ??= extra['version_monetaria'];
          item['id_linea_cliente'] ??= extra['id_linea_cliente'];

          final idMedio = (extra['id_medio_pago_seleccionado'] as num?)?.toInt();
          if (idMedio != null &&
              (item['medio_pago_seleccionado'] == null ||
                  '${item['medio_pago_seleccionado']}'.isEmpty)) {
            final nombre = mediosPorId[idMedio];
            if (nombre != null && nombre.isNotEmpty) {
              item['medio_pago_seleccionado'] = nombre;
            }
          }
        }
      }
    } catch (e) {
      print('No se pudieron enriquecer ítems producto-v1: $e');
    }
  }

  static Future<double> getTotalEgresosByVendor({
    required DateTime fechaInicio,
    required DateTime fechaFin,
    required String uuidUsuario,
    int? turnoId,
  }) async {
    try {
      final deliveries = await getCashDeliveries(
        fechaInicio: fechaInicio,
        fechaFin: fechaFin,
        uuidUsuario: uuidUsuario,
        turnoId: turnoId,
      );

      double totalEgresos = 0.0;
      for (final delivery in deliveries) {
        totalEgresos += delivery.montoEntrega;
      }

      print(
        'Total egresos for user $uuidUsuario: \$${totalEgresos.toStringAsFixed(2)}',
      );
      return totalEgresos;
    } catch (e) {
      print('Error calculating total egresos for vendor: $e');
      return 0.0;
    }
  }

  static Future<List<SupplierSalesReport>> getSupplierSalesReport({
    DateTime? fechaDesde,
    DateTime? fechaHasta,
  }) async {
    try {
      final userPrefs = UserPreferencesService();
      final idTienda = await userPrefs.getIdTienda();
      if (idTienda == null) return [];

      final Map<String, dynamic> params = {'p_id_tienda': idTienda};

      if (fechaDesde != null) {
        params['p_fecha_desde'] = fechaDesde.toIso8601String().split('T')[0];
      }
      if (fechaHasta != null) {
        params['p_fecha_hasta'] = fechaHasta.toIso8601String().split('T')[0];
      }

      final response = await _supabase.rpc(
        'fn_reporte_ventas_proveedor',
        params: params,
      );

      print('DEBUG - Supplier Report Response: $response');

      if (response == null) return [];

      return (response as List)
          .map((item) => SupplierSalesReport.fromJson(item))
          .toList();
    } catch (e) {
      print('Error in getSupplierSalesReport: $e');
      return [];
    }
  }

  static Future<List<ProductSalesWithSupplier>> getProductSalesWithSupplier({
    DateTime? fechaDesde,
    DateTime? fechaHasta,
    int? idAlmacen,
  }) async {
    try {
      final userPrefs = UserPreferencesService();
      final idTienda = await userPrefs.getIdTienda();
      if (idTienda == null) return [];

      final Map<String, dynamic> params = {'p_id_tienda': idTienda};

      if (fechaDesde != null) {
        params['p_fecha_desde'] = fechaDesde.toIso8601String().split('T')[0];
      }
      if (fechaHasta != null) {
        params['p_fecha_hasta'] = fechaHasta.toIso8601String().split('T')[0];
      }
      if (idAlmacen != null) {
        params['p_id_almacen'] = idAlmacen;
      }

      final response = await _supabase.rpc(
        'fn_reporte_ventas_con_proveedor2',
        params: params,
      );

      print('DEBUG - Detailed Supplier Report Response: $response');

      if (response == null) return [];

      return (response as List)
          .map((item) => ProductSalesWithSupplier.fromJson(item))
          .toList();
    } catch (e) {
      print('Error in getProductSalesWithSupplier: $e');
      return [];
    }
  }

  static Future<List<ProductSalesWithSupplier>> getSupplierProductReport({
    required int idProveedor,
    DateTime? fechaDesde,
    DateTime? fechaHasta,
    int? idAlmacen,
  }) async {
    try {
      // Obtener el reporte general de productos con proveedor
      final allProducts = await getProductSalesWithSupplier(
        fechaDesde: fechaDesde,
        fechaHasta: fechaHasta,
        idAlmacen: idAlmacen,
      );

      // Filtrar por proveedor
      final supplierProducts = allProducts
          .where((product) => product.idProveedor == idProveedor)
          .toList();

      print(
        'DEBUG - Supplier Product Report: ${supplierProducts.length} productos para proveedor $idProveedor',
      );

      return supplierProducts;
    } catch (e) {
      print('Error in getSupplierProductReport: $e');
      return [];
    }
  }

  /// Productos + órdenes del proveedor para detalle/exportación.
  static Future<Map<String, dynamic>> getSupplierDetailExportData({
    required int idProveedor,
    DateTime? fechaDesde,
    DateTime? fechaHasta,
    int? idAlmacen,
  }) async {
    final products = await getSupplierProductReport(
      idProveedor: idProveedor,
      fechaDesde: fechaDesde,
      fechaHasta: fechaHasta,
      idAlmacen: idAlmacen,
    );

    final orders = await getSupplierProductOrders(
      idProveedor: idProveedor,
      productoIds: products.map((p) => p.idProducto).toList(),
      fechaDesde: fechaDesde,
      fechaHasta: fechaHasta,
      idAlmacen: idAlmacen,
    );

    final ordersByProduct = <int, List<SupplierProductOrderDetail>>{};
    for (final order in orders) {
      ordersByProduct.putIfAbsent(order.idProducto, () => []).add(order);
    }

    return {
      'products': products,
      'ordersByProduct': ordersByProduct,
      'orders': orders,
    };
  }

  /// Órdenes (completadas/pagadas) en las que aparece cada producto del proveedor.
  /// Lanza excepción si falla la RPC (para que la UI pueda mostrar el error).
  static Future<List<SupplierProductOrderDetail>> getSupplierProductOrders({
    required int idProveedor,
    List<int> productoIds = const [],
    DateTime? fechaDesde,
    DateTime? fechaHasta,
    int? idAlmacen,
  }) async {
    final userPrefs = UserPreferencesService();
    final idTienda = await userPrefs.getIdTienda();
    if (idTienda == null) {
      throw Exception('No se pudo obtener la tienda actual');
    }

    final Map<String, dynamic> params = {
      'p_id_tienda': idTienda,
      'p_id_proveedor': idProveedor,
    };

    // Misma forma de fechas que fn_reporte_ventas_con_proveedor2
    if (fechaDesde != null) {
      params['p_fecha_desde'] = fechaDesde.toIso8601String();
    }
    if (fechaHasta != null) {
      params['p_fecha_hasta'] = fechaHasta.toIso8601String();
    }
    if (idAlmacen != null) {
      params['p_id_almacen'] = idAlmacen;
    }

    print(
      '📦 [getSupplierProductOrders] params=$params productosFiltro=${productoIds.length}',
    );

    final response = await _supabase.rpc(
      'fn_ordenes_producto_proveedor',
      params: params,
    );

    print(
      '📦 [getSupplierProductOrders] responseType=${response.runtimeType} '
      'length=${response is List ? response.length : 'n/a'} raw=$response',
    );

    if (response == null) return [];
    if (response is! List) {
      throw Exception(
        'Respuesta inesperada de fn_ordenes_producto_proveedor: ${response.runtimeType}',
      );
    }

    var details = <SupplierProductOrderDetail>[];
    for (final item in response) {
      try {
        details.add(
          SupplierProductOrderDetail.fromJson(
            Map<String, dynamic>.from(item as Map),
          ),
        );
      } catch (e) {
        print('⚠️ [getSupplierProductOrders] fila inválida: $item error=$e');
      }
    }

    if (productoIds.isNotEmpty) {
      final ids = productoIds.map((e) => e).toSet();
      details = details.where((d) => ids.contains(d.idProducto)).toList();
    }

    print('✅ [getSupplierProductOrders] ${details.length} filas finales');
    return details;
  }
}
