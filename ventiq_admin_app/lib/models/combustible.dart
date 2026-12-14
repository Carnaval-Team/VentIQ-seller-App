/// Modelos del sub-libro de combustibles por isotanque.
///
/// Las claves JSON son las de `fn_combustible_resumen` y
/// `fn_combustible_detalle` (snake_case); las propiedades Dart van en camelCase.
/// El servidor es la única fuente de verdad: aquí no se recalcula nada.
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

/// Cifras de la banda superior.
///
/// `recibido`/`vendido`/`mermado` son del periodo pedido; los `*Total` son el
/// histórico acumulado. `valor`, `descuadre` y `sinAsignar` son del stock
/// (no del periodo), igual que los devuelve la RPC.
class CombustibleTotales {
  final double recibido;
  final double vendido;
  final double mermado;
  final double valor;
  final double descuadre;
  final double sinAsignar;
  final double recibidoTotal;
  final double vendidoTotal;
  final double mermadoTotal;
  final double sinAsignarTotal;

  const CombustibleTotales({
    this.recibido = 0,
    this.vendido = 0,
    this.mermado = 0,
    this.valor = 0,
    this.descuadre = 0,
    this.sinAsignar = 0,
    this.recibidoTotal = 0,
    this.vendidoTotal = 0,
    this.mermadoTotal = 0,
    this.sinAsignarTotal = 0,
  });

  factory CombustibleTotales.fromJson(Map<String, dynamic>? json) {
    final j = json ?? const <String, dynamic>{};
    return CombustibleTotales(
      recibido: _num(j['recibido']),
      vendido: _num(j['vendido']),
      mermado: _num(j['mermado']),
      valor: _num(j['valor']),
      descuadre: _num(j['descuadre']),
      sinAsignar: _num(j['sin_asignar']),
      recibidoTotal: _num(j['recibido_total']),
      vendidoTotal: _num(j['vendido_total']),
      mermadoTotal: _num(j['mermado_total']),
      sinAsignarTotal: _num(j['sin_asignar_total']),
    );
  }
}

/// Saldo de un isotanque dentro de un producto combustible.
class CombustibleIsotanque {
  final String isotanque;
  final double inicial;
  final double recibido;
  final double mermado;
  final double vendido;
  final double inicialTotal;
  final double recibidoTotal;
  final double mermadoTotal;
  final double vendidoTotal;
  final double existenciaTeorica;
  final double valor;

  /// Primera recepción del tanque. Null si solo tiene existencia inicial:
  /// en el FIFO ese tanque se vende después de los que sí tienen recepción.
  final DateTime? primeraRecepcion;

  /// Movimiento más antiguo del tanque. Desempata dos llegadas el mismo instante.
  final int primerId;

  const CombustibleIsotanque({
    required this.isotanque,
    this.inicial = 0,
    this.recibido = 0,
    this.mermado = 0,
    this.vendido = 0,
    this.inicialTotal = 0,
    this.recibidoTotal = 0,
    this.mermadoTotal = 0,
    this.vendidoTotal = 0,
    this.existenciaTeorica = 0,
    this.valor = 0,
    this.primeraRecepcion,
    this.primerId = 0,
  });

  factory CombustibleIsotanque.fromJson(Map<String, dynamic> json) {
    return CombustibleIsotanque(
      isotanque: _texto(json['isotanque']),
      inicial: _num(json['inicial']),
      recibido: _num(json['recibido']),
      mermado: _num(json['mermado']),
      vendido: _num(json['vendido']),
      inicialTotal: _num(json['inicial_total']),
      recibidoTotal: _num(json['recibido_total']),
      mermadoTotal: _num(json['mermado_total']),
      vendidoTotal: _num(json['vendido_total']),
      existenciaTeorica: _num(json['existencia_teorica']),
      valor: _num(json['valor']),
      primeraRecepcion: _fecha(json['primera_recepcion']),
      primerId: _entero(json['primer_id']),
    );
  }
}

/// Orden de venta: el isotanque de la recepción más antigua primero.
///
/// Es el mismo criterio que `fn_combustible_asignacion_fifo`: primera recepción
/// y, si empatan, el movimiento más antiguo. Sin recepción van al final.
int compararIsotanquesPorLlegada(CombustibleIsotanque a, CombustibleIsotanque b) {
  final fa = a.primeraRecepcion;
  final fb = b.primeraRecepcion;
  if (fa == null && fb != null) return 1;
  if (fa != null && fb == null) return -1;
  if (fa != null && fb != null) {
    final porFecha = fa.compareTo(fb);
    if (porFecha != 0) return porFecha;
  }
  final porId = a.primerId.compareTo(b.primerId);
  if (porId != 0) return porId;
  return a.isotanque.compareTo(b.isotanque);
}

/// Un producto combustible con sus isotanques.
class CombustibleProducto {
  final int idProducto;
  final String producto;
  final String sku;
  final String um;
  final double precioPromedio;
  final double stockReal;
  final double existenciaTeorica;
  final double descuadre;
  final double valor;
  final double recibido;
  final double vendido;
  final double mermado;
  final double recibidoTotal;
  final double vendidoTotal;
  final double mermadoTotal;
  final double sinAsignar;
  final double sinAsignarTotal;
  final List<CombustibleIsotanque> isotanques;

  const CombustibleProducto({
    required this.idProducto,
    required this.producto,
    this.sku = '',
    this.um = 'L',
    this.precioPromedio = 0,
    this.stockReal = 0,
    this.existenciaTeorica = 0,
    this.descuadre = 0,
    this.valor = 0,
    this.recibido = 0,
    this.vendido = 0,
    this.mermado = 0,
    this.recibidoTotal = 0,
    this.vendidoTotal = 0,
    this.mermadoTotal = 0,
    this.sinAsignar = 0,
    this.sinAsignarTotal = 0,
    this.isotanques = const [],
  });

  factory CombustibleProducto.fromJson(Map<String, dynamic> json) {
    return CombustibleProducto(
      idProducto: _entero(json['id_producto']),
      producto: _texto(json['producto']),
      sku: _texto(json['sku']),
      um: _texto(json['um']),
      precioPromedio: _num(json['precio_promedio']),
      stockReal: _num(json['stock_real']),
      existenciaTeorica: _num(json['existencia_teorica']),
      descuadre: _num(json['descuadre']),
      valor: _num(json['valor']),
      recibido: _num(json['recibido']),
      vendido: _num(json['vendido']),
      mermado: _num(json['mermado']),
      recibidoTotal: _num(json['recibido_total']),
      vendidoTotal: _num(json['vendido_total']),
      mermadoTotal: _num(json['mermado_total']),
      sinAsignar: _num(json['sin_asignar']),
      sinAsignarTotal: _num(json['sin_asignar_total']),
      isotanques: _listaDeMapas(
        json['isotanques'],
      ).map(CombustibleIsotanque.fromJson).toList(growable: false),
    );
  }

  /// Hay historial de ventas que no cayó en ningún isotanque y no se puede
  /// repartir: la tarjeta debe avisarlo, nunca esconderlo.
  bool get tieneSinAsignar => sinAsignar > 0 || sinAsignarTotal > 0;

  /// La existencia real no coincide con la suma de los isotanques.
  bool get tieneDescuadre => descuadre != 0;
}

/// Respuesta completa de `fn_combustible_resumen`.
class CombustibleResumen {
  final int? idTienda;
  final DateTime? desde;
  final DateTime? hasta;
  final CombustibleTotales totales;
  final List<CombustibleProducto> productos;

  const CombustibleResumen({
    this.idTienda,
    this.desde,
    this.hasta,
    this.totales = const CombustibleTotales(),
    this.productos = const [],
  });

  factory CombustibleResumen.fromJson(Map<String, dynamic> json) {
    return CombustibleResumen(
      idTienda: json['id_tienda'] == null ? null : _entero(json['id_tienda']),
      desde: _fecha(json['desde']),
      hasta: _fecha(json['hasta']),
      totales: CombustibleTotales.fromJson(
        json['totales'] is Map
            ? Map<String, dynamic>.from(json['totales'] as Map)
            : null,
      ),
      productos: _listaDeMapas(
        json['productos'],
      ).map(CombustibleProducto.fromJson).toList(growable: false),
    );
  }

  bool get vacio => productos.isEmpty;
}

/// Una fila de `fn_combustible_detalle` (recepción, merma, inicial o venta).
class CombustibleMovimiento {
  final DateTime? fecha;
  final String tipo;
  final double cantidad;
  final int? idOperacion;
  final int? idCompraLinea;
  final String nota;
  final String autor;
  final bool cancelada;

  const CombustibleMovimiento({
    this.fecha,
    this.tipo = '',
    this.cantidad = 0,
    this.idOperacion,
    this.idCompraLinea,
    this.nota = '',
    this.autor = '',
    this.cancelada = false,
  });

  factory CombustibleMovimiento.fromJson(Map<String, dynamic> json) {
    return CombustibleMovimiento(
      fecha: _fecha(json['fecha']),
      tipo: _texto(json['tipo']),
      cantidad: _num(json['cantidad']),
      idOperacion: json['id_operacion'] == null
          ? null
          : _entero(json['id_operacion']),
      idCompraLinea: json['id_compra_linea'] == null
          ? null
          : _entero(json['id_compra_linea']),
      nota: _texto(json['nota']),
      autor: _texto(json['autor']),
      cancelada: json['cancelada'] == true,
    );
  }
}

/// Respuesta de `fn_combustible_detalle` para un isotanque concreto.
class CombustibleDetalle {
  final int? idTienda;
  final int? idProducto;
  final String producto;
  final String sku;
  final String um;
  final String isotanque;
  final DateTime? desde;
  final DateTime? hasta;
  final List<CombustibleMovimiento> movimientos;

  const CombustibleDetalle({
    this.idTienda,
    this.idProducto,
    this.producto = '',
    this.sku = '',
    this.um = '',
    this.isotanque = '',
    this.desde,
    this.hasta,
    this.movimientos = const [],
  });

  factory CombustibleDetalle.fromJson(Map<String, dynamic> json) {
    return CombustibleDetalle(
      idTienda: json['id_tienda'] == null ? null : _entero(json['id_tienda']),
      idProducto: json['id_producto'] == null
          ? null
          : _entero(json['id_producto']),
      producto: _texto(json['producto']),
      sku: _texto(json['sku']),
      um: _texto(json['um']),
      isotanque: _texto(json['isotanque']),
      desde: _fecha(json['desde']),
      hasta: _fecha(json['hasta']),
      movimientos: _listaDeMapas(
        json['movimientos'],
      ).map(CombustibleMovimiento.fromJson).toList(growable: false),
    );
  }
}