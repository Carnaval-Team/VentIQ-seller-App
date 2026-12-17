/// Modelos de la liquidación por isotanque (fase 7).
///
/// Reflejan el `jsonb` **real** de `fn_fdi_liquidacion_combustible_preview` y de
/// `fn_fdi_crear_liquidacion_combustible` (aplicadas en `newa`). Son clases
/// puras: ni red ni Supabase, para poder probar el parseo con la respuesta del
/// servidor sin montar la app.
///
/// El servidor es la única fuente de verdad de las cifras: aquí no se recalcula
/// venta, costo ni ganancia.
library;

double _num(Object? valor) {
  if (valor is num) return valor.toDouble();
  if (valor is String) return double.tryParse(valor) ?? 0;
  return 0;
}

int _entero(Object? valor) {
  if (valor is num) return valor.toInt();
  if (valor is String) return int.tryParse(valor) ?? 0;
  return 0;
}

int? _enteroNulo(Object? valor) {
  if (valor == null) return null;
  final numero = _entero(valor);
  return numero == 0 ? null : numero;
}

String _texto(Object? valor) => valor?.toString().trim() ?? '';

DateTime? _fecha(Object? valor) {
  final texto = _texto(valor);
  if (texto.isEmpty) return null;
  return DateTime.tryParse(texto);
}

List<Map<String, dynamic>> _listaDeMapas(Object? valor) {
  if (valor is! List) return const [];
  return valor
      .whereType<Map>()
      .map((e) => Map<String, dynamic>.from(e))
      .toList(growable: false);
}

/// Una venta asignada al isotanque dentro del preview.
class CombustibleLiquidacionOrden {
  final int idOperacionVenta;
  final DateTime? fecha;
  final double cantidadAsignada;
  final double ventaCup;
  final double costoCup;
  final double gananciaCup;

  /// La orden también lleva otros productos: el pago no se puede atribuir
  /// entero a este tanque.
  final bool esMixta;

  const CombustibleLiquidacionOrden({
    required this.idOperacionVenta,
    this.fecha,
    this.cantidadAsignada = 0,
    this.ventaCup = 0,
    this.costoCup = 0,
    this.gananciaCup = 0,
    this.esMixta = false,
  });

  factory CombustibleLiquidacionOrden.fromJson(Map<String, dynamic> json) {
    return CombustibleLiquidacionOrden(
      idOperacionVenta: _entero(json['id_operacion_venta']),
      fecha: _fecha(json['fecha']),
      cantidadAsignada: _num(json['cantidad_asignada']),
      ventaCup: _num(json['venta_cup']),
      costoCup: _num(json['costo_cup']),
      gananciaCup: _num(json['ganancia_cup']),
      esMixta: json['es_mixta'] == true,
    );
  }
}

/// Venta del isotanque que ya entró en una liquidación (global o por tanque).
class CombustibleOrdenLiquidada {
  final int idOperacionVenta;
  final int? idLiquidacion;

  const CombustibleOrdenLiquidada({
    required this.idOperacionVenta,
    this.idLiquidacion,
  });

  factory CombustibleOrdenLiquidada.fromJson(Map<String, dynamic> json) {
    return CombustibleOrdenLiquidada(
      idOperacionVenta: _entero(json['id_operacion_venta']),
      idLiquidacion: _enteroNulo(json['id_liquidacion']),
    );
  }
}

/// Respuesta de `fn_fdi_liquidacion_combustible_preview`.
///
/// `puedeLiquidar` y `motivoNoLiquidable` ya vienen decididos por el servidor:
/// la UI no repite la regla, solo la traduce.
class CombustibleLiquidacionPreview {
  final int? idTienda;
  final int? idProducto;
  final String producto;
  final String sku;
  final String um;
  final String isotanque;
  final DateTime? desde;
  final DateTime? hasta;
  final String modo;
  final int cantidadOrdenes;
  final List<CombustibleLiquidacionOrden> ordenes;
  final double ventaTotal;
  final double costoTotal;
  final double ganancia;
  final List<CombustibleOrdenLiquidada> ordenesYaLiquidadas;
  final List<int> ventasMixtas;

  /// Litros vendidos sin isotanque en el periodo (no entran en esta
  /// liquidación y no se pueden repartir).
  final double sinAsignar;
  final bool puedeLiquidar;

  /// `YA_LIQUIDADAS`, `NO_HAY_ORDENES`, `VENTA_MIXTA` o `null`.
  final String? motivoNoLiquidable;

  /// Capital que esta liquidación devolvería, calculado en el servidor.
  /// Incluye compra (`venta`) y costos de recepción; ver [capitalCompra] /
  /// [capitalRecepcion]. Vacío si no hay litros o el tanque no se liquida.
  final List<CapitalADevolver> capital;

  /// Legado: el preview ya no envía merma (se gestiona fuera de liquidación).
  /// Se parsea por compatibilidad con respuestas viejas; la UI lo ignora.
  final List<CapitalADevolver> capitalMerma;

  /// Legado: ver [capitalMerma].
  final double capitalMermaTotal;

  /// Igual a [ganancia] en clientes nuevos. Campo legado si el servidor
  /// antiguo mandaba `ganancia_neta` tras descontar merma.
  final double gananciaNeta;

  const CombustibleLiquidacionPreview({
    this.idTienda,
    this.idProducto,
    this.producto = '',
    this.sku = '',
    this.um = '',
    this.isotanque = '',
    this.desde,
    this.hasta,
    this.modo = 'creacion',
    this.cantidadOrdenes = 0,
    this.ordenes = const [],
    this.ventaTotal = 0,
    this.costoTotal = 0,
    this.ganancia = 0,
    this.ordenesYaLiquidadas = const [],
    this.ventasMixtas = const [],
    this.sinAsignar = 0,
    this.puedeLiquidar = false,
    this.motivoNoLiquidable,
    this.capital = const [],
    this.capitalMerma = const [],
    this.capitalMermaTotal = 0,
    this.gananciaNeta = 0,
  });

  factory CombustibleLiquidacionPreview.fromJson(Map<String, dynamic> json) {
    final motivo = _texto(json['motivo_no_liquidable']);
    final ganancia = _num(json['ganancia']);
    // Merma ya no entra en liquidación; se conserva el parseo por si llega
    // un preview viejo cacheado, pero gananciaNeta = ganancia (solo ventas).
    final capitalMerma = _listaDeMapas(
      json['capital_merma_a_devolver'],
    ).map(CapitalADevolver.fromJson).toList(growable: false);
    final capitalMermaTotal = json.containsKey('capital_merma')
        ? _num(json['capital_merma'])
        : capitalMerma.fold<double>(0, (s, f) => s + f.monto);
    return CombustibleLiquidacionPreview(
      idTienda: _enteroNulo(json['id_tienda']),
      idProducto: _enteroNulo(json['id_producto']),
      producto: _texto(json['producto']),
      sku: _texto(json['sku']),
      um: _texto(json['um']),
      isotanque: _texto(json['isotanque']),
      desde: _fecha(json['desde']),
      hasta: _fecha(json['hasta']),
      modo: _texto(json['modo']).isEmpty ? 'creacion' : _texto(json['modo']),
      cantidadOrdenes: _entero(json['cantidad_ordenes']),
      ordenes: _listaDeMapas(
        json['ordenes'],
      ).map(CombustibleLiquidacionOrden.fromJson).toList(growable: false),
      ventaTotal: _num(json['venta_total']),
      costoTotal: _num(json['costo_total']),
      ganancia: ganancia,
      ordenesYaLiquidadas: _listaDeMapas(json['ordenes_ya_liquidadas'])
          .map(CombustibleOrdenLiquidada.fromJson)
          .toList(growable: false),
      ventasMixtas: json['ventas_mixtas'] is List
          ? List<int>.unmodifiable(
              (json['ventas_mixtas'] as List).map(_entero),
            )
          : const [],
      sinAsignar: _num(json['sin_asignar']),
      puedeLiquidar: json['puede_liquidar'] == true,
      motivoNoLiquidable: motivo.isEmpty ? null : motivo,
      capital: _listaDeMapas(
        json['capital_a_devolver'],
      ).map(CapitalADevolver.fromJson).toList(growable: false),
      capitalMerma: capitalMerma,
      capitalMermaTotal: capitalMermaTotal,
      gananciaNeta: ganancia,
    );
  }

  bool get tieneVentasMixtas =>
      ventasMixtas.isNotEmpty || ordenes.any((o) => o.esMixta);

  bool get tieneYaLiquidadas => ordenesYaLiquidadas.isNotEmpty;

  bool get tieneSinAsignar => sinAsignar > 0;

  bool get tieneCapital => capital.isNotEmpty;

  bool get tieneCapitalMerma => capitalMerma.isNotEmpty || capitalMermaTotal > 0;

  /// Capital de la compra (tipo_origen venta / vía distinta de recepción).
  List<CapitalADevolver> get capitalCompra => [
        for (final f in capital)
          if (!f.esCostoRecepcion) f,
      ];

  /// Capital de costos adicionales de recepción.
  List<CapitalADevolver> get capitalRecepcion => [
        for (final f in capital)
          if (f.esCostoRecepcion) f,
      ];

  bool get tieneCapitalCompra => capitalCompra.isNotEmpty;

  bool get tieneCapitalRecepcion => capitalRecepcion.isNotEmpty;

  double get capitalCompraTotal =>
      capitalCompra.fold<double>(0, (s, f) => s + f.monto);

  double get capitalRecepcionTotal =>
      capitalRecepcion.fold<double>(0, (s, f) => s + f.monto);
}

/// Una fila de `capital_a_devolver`: lo que le tocaría a una fuente en esta
/// liquidación. El servidor ya aplicó el prorrateo y lo que falta por devolver.
class CapitalADevolver {
  final int idInversor;
  final String nombre;
  final String moneda;
  final double monto;
  final double cantidad;
  final double pendiente;
  final int? idAporte;
  final int? idPago;
  final int? idCompraLinea;
  final int? idRecepcionCostoFuente;
  final String via;

  /// `venta` | `merma` | `costo_recepcion` (servidor); vacío en respuestas viejas.
  final String tipoOrigen;

  const CapitalADevolver({
    required this.idInversor,
    this.nombre = '',
    this.moneda = '',
    this.monto = 0,
    this.cantidad = 0,
    this.pendiente = 0,
    this.idAporte,
    this.idPago,
    this.idCompraLinea,
    this.idRecepcionCostoFuente,
    this.via = '',
    this.tipoOrigen = '',
  });

  bool get esCostoRecepcion =>
      tipoOrigen == 'costo_recepcion' ||
      via == 'recepcion' ||
      idRecepcionCostoFuente != null;

  factory CapitalADevolver.fromJson(Map<String, dynamic> json) {
    return CapitalADevolver(
      idInversor: _entero(json['id_inversor']),
      nombre: _texto(json['nombre']),
      moneda: _texto(json['moneda']),
      monto: _num(json['monto']),
      cantidad: _num(json['cantidad']),
      pendiente: _num(json['pendiente']),
      idAporte: _enteroNulo(json['id_aporte']),
      idPago: _enteroNulo(json['id_pago']),
      idCompraLinea: _enteroNulo(json['id_compra_linea']),
      idRecepcionCostoFuente: _enteroNulo(json['id_recepcion_costo_fuente']),
      via: _texto(json['via']),
      tipoOrigen: _texto(json['tipo_origen']),
    );
  }
}

/// Respuesta de `fn_fdi_crear_liquidacion_combustible`.
///
/// El replay idempotente llega como `duplicada: true` (`status: ok`) con el
/// `id_liquidacion` original: no se duplicó nada y hay que decirlo así.
class CombustibleLiquidacionResultado {
  final String status;
  final bool duplicada;
  final int? idLiquidacion;
  final String producto;
  final String isotanque;
  final int cantidadOrdenes;
  final double ventaTotal;
  final double costoTotal;
  final double ganancia;
  final double gananciaRetirada;
  final int ventasCongeladas;
  final String mensaje;

  const CombustibleLiquidacionResultado({
    this.status = '',
    this.duplicada = false,
    this.idLiquidacion,
    this.producto = '',
    this.isotanque = '',
    this.cantidadOrdenes = 0,
    this.ventaTotal = 0,
    this.costoTotal = 0,
    this.ganancia = 0,
    this.gananciaRetirada = 0,
    this.ventasCongeladas = 0,
    this.mensaje = '',
  });

  factory CombustibleLiquidacionResultado.fromJson(
    Map<String, dynamic> json,
  ) {
    return CombustibleLiquidacionResultado(
      status: _texto(json['status']),
      duplicada: json['duplicada'] == true,
      idLiquidacion: _enteroNulo(json['id_liquidacion']),
      producto: _texto(json['producto']),
      isotanque: _texto(json['isotanque']),
      cantidadOrdenes: _entero(json['cantidad_ordenes']),
      ventaTotal: _num(json['venta_total']),
      costoTotal: _num(json['costo_total']),
      ganancia: _num(json['ganancia_reporte']),
      gananciaRetirada: _num(json['ganancia_retirada']),
      ventasCongeladas: _entero(json['ventas_congeladas']),
      mensaje: _texto(json['mensaje']),
    );
  }

  /// Se registró (o se reconoció un replay) sin error.
  bool get ok => status == 'ok';

  /// El servidor pide una confirmación extra antes de seguir.
  ///
  /// La RPC por isotanque no implementa la diferencia de ganancia —siempre
  /// devuelve `diferencia = 0`—, así que esto solo se contempla por si el
  /// contrato del servidor cambia: se muestra el mensaje y no se finge éxito.
  bool get requiereConfirmacion => status == 'requires_confirmation';
}