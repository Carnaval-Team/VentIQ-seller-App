import 'dart:math' as math;

/// Modelos del programa de puntos global (`pts.*`).
///
/// El servidor es la fuente de verdad: estos modelos solo traducen el JSON que
/// devuelven las RPC de `pts` para que las pantallas no trabajen con mapas
/// sueltos. Cualquier regla de negocio (qué puntos, qué caducidad) se decide en
/// la base, no aquí.

/// Configuración global del programa (`pts.pts_config`, fila única).
class PuntosConfig {
  const PuntosConfig({
    required this.activo,
    required this.valorPuntoUsd,
    required this.vigenciaDias,
    required this.maxPuntosPorVenta,
    required this.reclamoVigenciaHoras,
    required this.canjeTokenSegundos,
  });

  final bool activo;
  final double valorPuntoUsd;
  final int vigenciaDias;
  final int maxPuntosPorVenta;
  final int reclamoVigenciaHoras;
  final int canjeTokenSegundos;

  /// "1 punto = 0,20 USD". Se usa para que nadie confunda puntos con dinero.
  String get etiquetaValor => '1 punto = ${valorPuntoUsd.toStringAsFixed(2)} USD';

  /// Lo que vale una cantidad de puntos a la tasa vigente. Es informativo: los
  /// lotes ya emitidos conservan su propio valor congelado.
  double valorDe(int puntos) => puntos * valorPuntoUsd;

  factory PuntosConfig.fromJson(Map<String, dynamic> json) {
    return PuntosConfig(
      activo: json['activo'] == true,
      valorPuntoUsd: (json['valor_punto_usd'] as num?)?.toDouble() ?? 0,
      vigenciaDias: (json['vigencia_dias'] as num?)?.toInt() ?? 0,
      maxPuntosPorVenta: (json['max_puntos_por_venta'] as num?)?.toInt() ?? 0,
      reclamoVigenciaHoras:
          (json['reclamo_vigencia_horas'] as num?)?.toInt() ?? 0,
      canjeTokenSegundos: (json['canje_token_segundos'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Regla de otorgamiento de una línea de venta (`pts.pts_regla`).
///
/// Un producto otorga puntos de una de dos formas, nunca las dos:
///  · [puntosPorUnidad] — proporcional: 0.2 = 1 punto cada 5 unidades vendidas.
///  · [puntosFijos]     — fijo por línea, sin importar la cantidad.
class PuntosRegla {
  const PuntosRegla({
    required this.id,
    required this.idTienda,
    required this.idProducto,
    this.idPresentacion,
    this.puntosPorUnidad,
    this.puntosFijos,
    this.minimoUnidades,
    required this.denominacion,
    this.sku,
    this.esCombustible = false,
  });

  final int id;
  final int idTienda;
  final int idProducto;
  final int? idPresentacion;
  final double? puntosPorUnidad;
  final int? puntosFijos;
  final double? minimoUnidades;
  final String denominacion;
  final String? sku;
  final bool esCombustible;

  /// Etiqueta en lenguaje del negocio: "1 punto cada 5 unidades" o
  /// "10 puntos fijos por línea". Se muestra tal cual al administrador para que
  /// no confunda `0.2` (puntos por unidad) con `0.2` puntos por venta.
  String get etiqueta {
    final minimo = minimoUnidades != null && minimoUnidades! > 0
        ? ' · mínimo ${_numero(minimoUnidades!)}'
        : '';

    if (puntosFijos != null) {
      final n = puntosFijos!;
      return '$n ${n == 1 ? 'punto fijo' : 'puntos fijos'} por línea$minimo';
    }

    final u = puntosPorUnidad;
    if (u == null || u <= 0) return 'Sin puntos';

    final cada = 1 / u;
    final esEntero = (cada - cada.roundToDouble()).abs() < 0.0001;

    if (esEntero) {
      final n = cada.round();
      return '1 punto cada $n ${n == 1 ? 'unidad' : 'unidades'}$minimo';
    }

    return '${_numero(u)} puntos por unidad$minimo';
  }

  bool get daPuntos => (puntosFijos ?? 0) > 0 || (puntosPorUnidad ?? 0) > 0;

  /// Convierte `puntos_por_unidad` (0.2) a la pareja que se edita en el
  /// diálogo: `(1, 5)` = "1 punto cada 5 unidades". Se redondea porque
  /// 1/0.2 no da 5 exacto en coma flotante.
  (int, int) get ratioPuntosYUnidades {
    final u = puntosPorUnidad;
    if (u == null || u <= 0) return (1, 1);
    return (1, math.max(1, (1 / u).round()));
  }

  factory PuntosRegla.fromJson(Map<String, dynamic> json) {
    return PuntosRegla(
      id: (json['id'] as num).toInt(),
      idTienda: (json['id_tienda'] as num?)?.toInt() ?? 0,
      idProducto: (json['id_producto'] as num?)?.toInt() ?? 0,
      idPresentacion: (json['id_presentacion'] as num?)?.toInt(),
      puntosPorUnidad: (json['puntos_por_unidad'] as num?)?.toDouble(),
      puntosFijos: (json['puntos_fijos'] as num?)?.toInt(),
      minimoUnidades: (json['minimo_unidades'] as num?)?.toDouble(),
      denominacion: (json['denominacion'] as String?) ?? 'Producto sin nombre',
      sku: json['sku'] as String?,
      esCombustible: json['es_combustible'] == true,
    );
  }

  static String _numero(double v) {
    if (v == v.roundToDouble()) return v.toInt().toString();
    return v.toStringAsFixed(2);
  }
}

/// Precio de canje de un producto (`pts.pts_precio`).
///
/// Todo-o-nada: el producto se paga entero con puntos. No existe pago mixto,
/// así que no hay porcentaje que calcular.
class PuntosPrecio {
  const PuntosPrecio({
    required this.id,
    required this.idTienda,
    required this.idProducto,
    this.idPresentacion,
    required this.puntosRequeridos,
    this.maxPorClienteDia,
    required this.denominacion,
    this.sku,
  });

  final int id;
  final int idTienda;
  final int idProducto;
  final int? idPresentacion;
  final int puntosRequeridos;
  final int? maxPorClienteDia;
  final String denominacion;
  final String? sku;

  factory PuntosPrecio.fromJson(Map<String, dynamic> json) {
    return PuntosPrecio(
      id: (json['id'] as num).toInt(),
      idTienda: (json['id_tienda'] as num?)?.toInt() ?? 0,
      idProducto: (json['id_producto'] as num?)?.toInt() ?? 0,
      idPresentacion: (json['id_presentacion'] as num?)?.toInt(),
      puntosRequeridos: (json['puntos_requeridos'] as num?)?.toInt() ?? 0,
      maxPorClienteDia: (json['max_por_cliente_dia'] as num?)?.toInt(),
      denominacion: (json['denominacion'] as String?) ?? 'Producto sin nombre',
      sku: json['sku'] as String?,
    );
  }
}

/// Pasivo del programa (`pts.fn_pasivo`): las cifras de un cierre contable.
class PuntosPasivo {
  const PuntosPasivo({
    required this.ok,
    this.motivo,
    this.emitidos = 0,
    this.canjeados = 0,
    this.vencidos = 0,
    this.ajustes = 0,
    this.saldoVivo = 0,
    this.valorUsdVivo = 0,
    this.valorPuntoUsd = 0,
    this.usuariosConSaldo = 0,
    this.porOrigen = const {},
    this.porTipo = const {},
  });

  final bool ok;
  final String? motivo;
  final int emitidos;
  final int canjeados;
  final int vencidos;
  final int ajustes;
  final int saldoVivo;
  final double valorUsdVivo;
  final double valorPuntoUsd;
  final int usuariosConSaldo;
  final Map<String, int> porOrigen;
  final Map<String, int> porTipo;

  factory PuntosPasivo.fromJson(Map<String, dynamic> json) {
    Map<String, int> mapa(Object? raw) {
      if (raw is! Map) return const {};
      return raw.map(
        (k, v) => MapEntry(k.toString(), (v as num?)?.toInt() ?? 0),
      );
    }

    return PuntosPasivo(
      ok: json['ok'] == true,
      motivo: json['motivo'] as String?,
      emitidos: (json['emitidos'] as num?)?.toInt() ?? 0,
      canjeados: (json['canjeados'] as num?)?.toInt() ?? 0,
      vencidos: (json['vencidos'] as num?)?.toInt() ?? 0,
      ajustes: (json['ajustes'] as num?)?.toInt() ?? 0,
      saldoVivo: (json['saldo_vivo'] as num?)?.toInt() ?? 0,
      valorUsdVivo: (json['valor_usd_vivo'] as num?)?.toDouble() ?? 0,
      valorPuntoUsd: (json['valor_punto_usd'] as num?)?.toDouble() ?? 0,
      usuariosConSaldo: (json['usuarios_con_saldo'] as num?)?.toInt() ?? 0,
      porOrigen: mapa(json['por_origen']),
      porTipo: mapa(json['por_tipo']),
    );
  }
}

/// Respuesta de las RPC que escriben. `ok=false` trae el motivo para pintarlo.
class ResultadoPuntos {
  const ResultadoPuntos({required this.ok, this.motivo, this.id});

  final bool ok;
  final String? motivo;
  final int? id;

  /// Mensaje legible de los motivos que devuelve el servidor.
  String get mensaje {
    switch (motivo) {
      case null:
        return ok ? 'Guardado' : 'No se pudo completar la operación';
      case 'sin_permiso':
        return 'No tienes permiso para administrar esta tienda';
      case 'solo_superadmin':
        return 'Solo el superadmin puede hacer esto';
      case 'solo_superadmin_para_el_global':
        return 'Solo el superadmin ve el pasivo global';
      case 'faltan_datos':
        return 'Faltan datos obligatorios';
      case 'producto_ajeno_a_la_tienda':
        return 'El producto no pertenece a esta tienda';
      case 'los_puntos_deben_ser_positivos':
        return 'Los puntos deben ser mayores que cero';
      case 'saldo_insuficiente':
        return 'El ajuste dejaría el saldo en negativo';
      case 'motivo_obligatorio':
        return 'Escribe el motivo del ajuste';
      case 'no_existe':
        return 'Ese registro ya no existe';
      default:
        return motivo!;
    }
  }

  factory ResultadoPuntos.fromJson(Map<String, dynamic> json) {
    return ResultadoPuntos(
      ok: json['ok'] == true,
      motivo: json['motivo'] as String?,
      id: (json['id'] as num?)?.toInt(),
    );
  }

  factory ResultadoPuntos.error(String motivo) =>
      ResultadoPuntos(ok: false, motivo: motivo);
}
