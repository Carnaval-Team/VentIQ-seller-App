/// Carga de `fn_lista_precio_tpv` tal como la recibe el TPV.
///
/// Este modelo NO calcula nada: el CUP de cada ítem viene ya calculado y
/// redondeado por el servidor (D2 del plan de listas por TPV). El TPV solo
/// guarda lo último que recibió y lo aplica a los precios base.
///
/// Contrato (`sql_updates/listas_precio_tpv/00_contrato.md` §4):
/// ```json
/// {
///   "success": true, "version": "md5...", "id_tpv": 2, "id_tienda": 42,
///   "id_lista": 7, "nombre": "TPV mostrador", "es_activa": true,
///   "tasa": 400, "metodo_redondeo": "NO_REDONDEAR",
///   "items": [{"id_producto": 11151, "usd": 4.00, "cup": 1600.00}]
/// }
/// ```
library;

/// Un producto dentro de la lista, con el CUP que calculó el servidor.
class PriceListItem {
  const PriceListItem({required this.idProducto, this.usd, this.cup});

  final int idProducto;

  /// Precio de lista en USD. Null si el payload no lo trae (nunca se inventa).
  final double? usd;

  /// CUP de lista calculado y redondeado por el servidor. Null cuando la
  /// tienda no tiene tasa USD→CUP vigente (D15): ese producto no se vende en
  /// CUP.
  final double? cup;

  bool get tienePrecio => usd != null || cup != null;

  factory PriceListItem.fromJson(Map<String, dynamic> json) {
    return PriceListItem(
      idProducto: _enteroDesdeJson(json['id_producto']) ?? 0,
      usd: _positivo(json['usd']),
      cup: _positivo(json['cup']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id_producto': idProducto,
    'usd': usd,
    'cup': cup,
  };
}

/// Snapshot de la lista asignada al TPV.
class PriceListCache {
  PriceListCache({
    this.idLista,
    this.idTpv,
    this.idTienda,
    this.nombre,
    this.esActiva = false,
    this.tasa,
    this.metodoRedondeo,
    this.version,
    this.fecha,
    this.items = const <PriceListItem>[],
  });

  /// Clave de la sección de offline data donde se persiste.
  static const String claveOffline = 'price_list';

  final int? idLista;
  final int? idTpv;
  final int? idTienda;
  final String? nombre;

  /// D19: una lista inactiva es como si no existiera; no se bloquea la venta.
  final bool esActiva;

  /// Tasa USD→CUP con la que el servidor calculó [PriceListItem.cup].
  final double? tasa;

  /// `app_dat_configuracion_tienda.metodo_redondeo_precio_venta` aplicado.
  final String? metodoRedondeo;

  /// `fn_lista_precio_version`: cambia si cambia la lista, la asignación, la
  /// tasa o el método. Permite detectar una caché caducada.
  final String? version;

  /// Cuándo se guardó esta carga (para diagnóstico; el contrato no la envía).
  final DateTime? fecha;

  final List<PriceListItem> items;

  /// Índice por producto, construido una vez (el catálogo consulta cientos de
  /// productos por carga; no se recorre la lista entera por cada uno).
  late final Map<int, PriceListItem> _indice = <int, PriceListItem>{
    for (final item in items) item.idProducto: item,
  };

  /// Lista activa y con al menos un producto: es la que puede sustituir el
  /// precio general.
  bool get tieneListaActiva => esActiva && idLista != null;

  bool get tieneTasa => tasa != null && tasa! > 0;

  PriceListItem? itemDe(int idProducto) => _indice[idProducto];

  PriceListCache conFecha(DateTime fecha) => PriceListCache(
    idLista: idLista,
    idTpv: idTpv,
    idTienda: idTienda,
    nombre: nombre,
    esActiva: esActiva,
    tasa: tasa,
    metodoRedondeo: metodoRedondeo,
    version: version,
    fecha: fecha,
    items: items,
  );

  /// Lee la respuesta de `fn_lista_precio_tpv`. Tolerante: un payload raro
  /// deja los campos en null/false en vez de romper el sync.
  factory PriceListCache.fromRpc(
    Map<String, dynamic> payload, {
    DateTime? fecha,
  }) {
    final lista = <PriceListItem>[];
    final vistos = <int>{};
    final rawItems = payload['items'];
    if (rawItems is List) {
      for (final raw in rawItems) {
        if (raw is! Map) continue;
        final item = PriceListItem.fromJson(Map<String, dynamic>.from(raw));
        if (item.idProducto <= 0 || !item.tienePrecio) continue;
        if (!vistos.add(item.idProducto)) continue;
        lista.add(item);
      }
    }
    return PriceListCache(
      idLista: _enteroDesdeJson(payload['id_lista']),
      idTpv: _enteroDesdeJson(payload['id_tpv']),
      idTienda: _enteroDesdeJson(payload['id_tienda']),
      nombre: payload['nombre']?.toString(),
      esActiva: payload['es_activa'] == true,
      tasa: _positivo(payload['tasa']),
      metodoRedondeo: payload['metodo_redondeo']?.toString(),
      version: payload['version']?.toString(),
      fecha: fecha,
      items: List<PriceListItem>.unmodifiable(lista),
    );
  }

  /// Reconstruye la carga persistida en offline data (`toJson`).
  factory PriceListCache.fromJson(Map<String, dynamic> json) {
    final lista = <PriceListItem>[];
    final rawItems = json['items'];
    if (rawItems is List) {
      for (final raw in rawItems) {
        if (raw is! Map) continue;
        final item = PriceListItem.fromJson(Map<String, dynamic>.from(raw));
        if (item.idProducto > 0) lista.add(item);
      }
    }
    final fechaRaw = json['fecha'];
    return PriceListCache(
      idLista: _enteroDesdeJson(json['id_lista']),
      idTpv: _enteroDesdeJson(json['id_tpv']),
      idTienda: _enteroDesdeJson(json['id_tienda']),
      nombre: json['nombre']?.toString(),
      esActiva: json['es_activa'] == true,
      tasa: _positivo(json['tasa']),
      metodoRedondeo: json['metodo_redondeo']?.toString(),
      version: json['version']?.toString(),
      fecha: fechaRaw is String ? DateTime.tryParse(fechaRaw) : null,
      items: List<PriceListItem>.unmodifiable(lista),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id_lista': idLista,
    'id_tpv': idTpv,
    'id_tienda': idTienda,
    'nombre': nombre,
    'es_activa': esActiva,
    'tasa': tasa,
    'metodo_redondeo': metodoRedondeo,
    'version': version,
    'fecha': fecha?.toIso8601String(),
    'items': items.map((item) => item.toJson()).toList(),
  };
}

/// Números positivos y finitos, o null. Nunca rellena con 0.
double? _positivo(Object? raw) {
  final valor = raw is num ? raw.toDouble() : double.tryParse('$raw');
  if (valor == null || valor <= 0 || valor.isNaN || !valor.isFinite) {
    return null;
  }
  return valor;
}

/// Parseo tolerante de int desde dynamic: null si no es numérico.
int? _enteroDesdeJson(Object? raw) {
  if (raw == null) return null;
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  return int.tryParse(raw.toString());
}
