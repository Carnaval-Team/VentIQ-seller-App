/// Modelos de «Listas de precios por TPV» (fase F3 del admin).
///
/// Fuente de verdad: `tasks/plan_listas_precios_tpv.md` §4.1 y
/// `sql_updates/listas_precio_tpv/00_contrato.md` §1, §3 y §4.
///
/// La lista guarda **solo USD** (D2): el CUP llega ya calculado y redondeado
/// por el servidor y aquí nunca se recalcula como valor de verdad.
library;

/// Convierte un `num`/texto de PostgREST a `double` sin inventar ceros.
double? _aDouble(Object? valor) {
  if (valor == null) return null;
  if (valor is num) return valor.toDouble();
  final texto = valor.toString().trim();
  if (texto.isEmpty) return null;
  return double.tryParse(texto);
}

/// Convierte un `num`/texto de PostgREST a `int`, o `null` si no se puede.
int? _aInt(Object? valor) {
  if (valor == null) return null;
  if (valor is int) return valor;
  if (valor is num) return valor.toInt();
  final texto = valor.toString().trim();
  if (texto.isEmpty) return null;
  return int.tryParse(texto);
}

/// Lee un `jsonb` de la RPC como mapa, aceptando que llegue nulo.
Map<String, dynamic>? _aMapa(Object? valor) {
  if (valor is Map) return Map<String, dynamic>.from(valor);
  return null;
}

/// TPV con la lista que tiene asignada (o ninguna).
///
/// D1: un TPV tiene **una sola** lista. [idLista] nulo significa «sin lista» y
/// entonces el TPV vende con el precio general.
class TpvPriceAssignment {
  final int idTpv;
  final String denominacion;
  final int? idLista;
  final String? listaNombre;
  final bool listaActiva;

  /// Tasa USD→CUP de la tienda cuando la reporta `fn_lista_precio_tpv`.
  /// `null` = la tienda no tiene tasa vigente (D15).
  final double? tasa;

  const TpvPriceAssignment({
    required this.idTpv,
    required this.denominacion,
    this.idLista,
    this.listaNombre,
    this.listaActiva = false,
    this.tasa,
  });

  factory TpvPriceAssignment.fromJson(Map<String, dynamic> json) {
    return TpvPriceAssignment(
      idTpv: _aInt(json['id_tpv']) ?? _aInt(json['id']) ?? 0,
      denominacion:
          (json['denominacion'] ?? json['nombre'] ?? 'TPV sin nombre').toString(),
      idLista: _aInt(json['id_lista']),
      listaNombre: json['nombre_lista']?.toString(),
      listaActiva: json['es_activa'] == true,
      tasa: _aDouble(json['tasa']),
    );
  }

  TpvPriceAssignment copyWith({
    int? idTpv,
    String? denominacion,
    int? idLista,
    String? listaNombre,
    bool? listaActiva,
    double? tasa,
    bool limpiarLista = false,
  }) {
    return TpvPriceAssignment(
      idTpv: idTpv ?? this.idTpv,
      denominacion: denominacion ?? this.denominacion,
      idLista: limpiarLista ? null : (idLista ?? this.idLista),
      listaNombre: limpiarLista ? null : (listaNombre ?? this.listaNombre),
      listaActiva: limpiarLista ? false : (listaActiva ?? this.listaActiva),
      tasa: tasa ?? this.tasa,
    );
  }
}

/// Cabecera de una lista de precios con su resumen.
class PriceList {
  final int id;
  final int idTienda;
  final String nombre;
  final String? descripcion;
  final bool esActiva;
  final int numProductos;
  final List<TpvPriceAssignment> tpvs;

  /// D15: la tienda no tiene tasa USD→CUP vigente. El editor y el listado
  /// muestran el aviso y el CUP de referencia queda vacío.
  final bool avisoSinTasa;

  final DateTime? createdAt;
  final DateTime? updatedAt;

  const PriceList({
    required this.id,
    required this.idTienda,
    required this.nombre,
    this.descripcion,
    required this.esActiva,
    required this.numProductos,
    this.tpvs = const [],
    this.avisoSinTasa = false,
    this.createdAt,
    this.updatedAt,
  });

  /// Construye desde una fila de `fn_lista_precio_listar` (contrato §3.9) o de
  /// un `select` a `app_dat_lista_precio`.
  factory PriceList.fromJson(
    Map<String, dynamic> json, {
    required int idTienda,
    bool avisoSinTasa = false,
  }) {
    final tpvsJson = json['tpvs'];
    final tpvs = <TpvPriceAssignment>[];
    if (tpvsJson is List) {
      for (final item in tpvsJson) {
        final mapa = _aMapa(item);
        if (mapa == null) continue;
        tpvs.add(
          TpvPriceAssignment(
            idTpv: _aInt(mapa['id_tpv']) ?? 0,
            denominacion: (mapa['denominacion'] ?? 'TPV sin nombre').toString(),
          ),
        );
      }
    }
    return PriceList(
      id: _aInt(json['id_lista']) ?? _aInt(json['id']) ?? 0,
      idTienda: _aInt(json['id_tienda']) ?? idTienda,
      nombre: (json['nombre'] ?? '').toString(),
      descripcion: json['descripcion']?.toString(),
      esActiva: json['es_activa'] == true,
      numProductos: _aInt(json['productos']) ?? _aInt(json['num_productos']) ?? 0,
      tpvs: List.unmodifiable(tpvs),
      avisoSinTasa: avisoSinTasa,
      createdAt: DateTime.tryParse((json['created_at'] ?? '').toString()),
      updatedAt: DateTime.tryParse((json['updated_at'] ?? '').toString()),
    );
  }

  /// «TPV mostrador, Caja 2» o «Sin TPV asignado».
  String get tpvsResumen {
    if (tpvs.isEmpty) return 'Sin TPV asignado';
    return tpvs.map((tpv) => tpv.denominacion).join(', ');
  }
}

/// Resumen de la tienda devuelto por `fn_lista_precio_listar`: sus listas y la
/// tasa/método vigentes, que son la fuente del aviso D15 y del CUP de
/// referencia del editor.
class PriceListOverview {
  final int idTienda;
  final double? tasa;
  final String metodoRedondeo;
  final List<PriceList> listas;

  const PriceListOverview({
    required this.idTienda,
    required this.tasa,
    required this.metodoRedondeo,
    required this.listas,
  });

  /// D15: sin tasa USD→CUP la tienda no vende CUP con precio de lista.
  bool get sinTasa => tasa == null;

  factory PriceListOverview.fromJson(
    Map<String, dynamic> json, {
    required int idTienda,
  }) {
    final tasa = _aDouble(json['tasa']);
    final listasJson = json['listas'];
    final listas = <PriceList>[];
    if (listasJson is List) {
      for (final item in listasJson) {
        final mapa = _aMapa(item);
        if (mapa == null) continue;
        listas.add(
          PriceList.fromJson(mapa, idTienda: idTienda, avisoSinTasa: tasa == null),
        );
      }
    }
    return PriceListOverview(
      idTienda: _aInt(json['id_tienda']) ?? idTienda,
      tasa: tasa,
      metodoRedondeo: (json['metodo_redondeo'] ?? 'NO_REDONDEAR').toString(),
      listas: List.unmodifiable(listas),
    );
  }

  /// Invierte la relación lista→TPV para la ficha del TPV y el selector.
  List<TpvPriceAssignment> get tpvs {
    final porTpv = <int, TpvPriceAssignment>{};
    for (final lista in listas) {
      for (final tpv in lista.tpvs) {
        porTpv[tpv.idTpv] = tpv.copyWith(
          idLista: lista.id,
          listaNombre: lista.nombre,
          listaActiva: lista.esActiva,
          tasa: tasa,
        );
      }
    }
    return porTpv.values.toList()..sort((a, b) => a.idTpv.compareTo(b.idTpv));
  }
}

/// Fila del editor: un producto dentro de una lista.
class PriceListItem {
  final int idProducto;
  final String sku;
  final String nombre;

  /// USD de la lista (obligatorio, `> 0`).
  final double usd;

  /// CUP de referencia calculado por el servidor o por [PriceListCalculos].
  /// `null` cuando la tienda no tiene tasa vigente (D15).
  final double? cup;

  const PriceListItem({
    required this.idProducto,
    required this.sku,
    required this.nombre,
    required this.usd,
    this.cup,
  });

  factory PriceListItem.fromJson(Map<String, dynamic> json) {
    final producto = _aMapa(json['app_dat_producto']) ?? _aMapa(json['producto']);
    return PriceListItem(
      idProducto: _aInt(json['id_producto']) ?? 0,
      sku: (json['sku'] ?? producto?['sku'] ?? '').toString(),
      nombre:
          (json['nombre'] ?? producto?['denominacion'] ?? 'Producto sin nombre')
              .toString(),
      usd: _aDouble(json['precio_venta_usd']) ?? _aDouble(json['usd']) ?? 0,
      cup: _aDouble(json['cup']),
    );
  }

  PriceListItem copyWith({double? usd, double? cup, bool limpiarCup = false}) {
    return PriceListItem(
      idProducto: idProducto,
      sku: sku,
      nombre: nombre,
      usd: usd ?? this.usd,
      cup: limpiarCup ? null : (cup ?? this.cup),
    );
  }
}

/// Cambio que se envía en un lote a `fn_lista_precio_items_guardar`.
///
/// [usd] nulo **quita** el producto de la lista (contrato §3).
class PriceListItemPatch {
  final int idProducto;
  final double? usd;

  const PriceListItemPatch({required this.idProducto, this.usd});

  Map<String, dynamic> toJson() => {'id_producto': idProducto, 'usd': usd};
}

/// Evento del historial (D18).
class PriceListEvent {
  final int id;
  final String accion;
  final int? idProducto;
  final int? idTpv;
  final Map<String, dynamic>? valorAnterior;
  final Map<String, dynamic>? valorNuevo;
  final String? uuidUsuario;
  final String origen;

  /// Agrupa los eventos de una acción masiva o de una importación.
  final String? idLote;
  final DateTime? createdAt;

  const PriceListEvent({
    required this.id,
    required this.accion,
    this.idProducto,
    this.idTpv,
    this.valorAnterior,
    this.valorNuevo,
    this.uuidUsuario,
    required this.origen,
    this.idLote,
    this.createdAt,
  });

  factory PriceListEvent.fromJson(Map<String, dynamic> json) {
    return PriceListEvent(
      id: _aInt(json['id']) ?? 0,
      accion: (json['accion'] ?? '').toString(),
      idProducto: _aInt(json['id_producto']),
      idTpv: _aInt(json['id_tpv']),
      valorAnterior: _aMapa(json['valor_anterior']),
      valorNuevo: _aMapa(json['valor_nuevo']),
      uuidUsuario: json['uuid_usuario']?.toString(),
      origen: (json['origen'] ?? 'sistema').toString(),
      idLote: json['id_lote']?.toString(),
      createdAt: DateTime.tryParse((json['created_at'] ?? '').toString()),
    );
  }

  double? get usdAnterior => _aDouble(valorAnterior?['usd']);
  double? get usdNuevo => _aDouble(valorNuevo?['usd']);
  double? get porcentaje => _aDouble(valorNuevo?['porcentaje']);

  /// Etiqueta legible de la acción, sin inventar datos que el evento no trae.
  String get accionLegible => switch (accion) {
    'crear_lista' => 'Lista creada',
    'editar_lista' => 'Lista editada',
    'activar' => 'Lista activada',
    'desactivar' => 'Lista desactivada',
    'eliminar_lista' => 'Lista eliminada',
    'agregar_producto' => 'Producto agregado',
    'cambiar_precio' => 'Precio cambiado',
    'quitar_producto' => 'Producto quitado',
    'ajuste_masivo' => 'Ajuste porcentual',
    'importar' => 'Importación',
    'asignar_tpv' => 'TPV asignado',
    'desasignar_tpv' => 'TPV desasignado',
    _ => accion,
  };
}

/// Eventos de una misma acción masiva, agrupados por `id_lote`.
class PriceListEventLote {
  final String? idLote;
  final List<PriceListEvent> eventos;

  const PriceListEventLote({required this.idLote, required this.eventos});

  /// Solo agrupa lotes reales; un evento suelto conserva su propio grupo.
  bool get esLote => idLote != null && eventos.length > 1;

  DateTime? get fecha => eventos.isEmpty ? null : eventos.first.createdAt;

  String get accion => eventos.isEmpty ? '' : eventos.first.accion;
}

/// Página del historial devuelta por `fn_lista_precio_historial`.
class PriceListHistorial {
  final int total;
  final int pagina;
  final int limite;
  final List<PriceListEvent> eventos;

  const PriceListHistorial({
    required this.total,
    required this.pagina,
    required this.limite,
    required this.eventos,
  });

  factory PriceListHistorial.fromJson(Map<String, dynamic> json) {
    final eventosJson = json['eventos'];
    final eventos = <PriceListEvent>[];
    if (eventosJson is List) {
      for (final item in eventosJson) {
        final mapa = _aMapa(item);
        if (mapa == null) continue;
        eventos.add(PriceListEvent.fromJson(mapa));
      }
    }
    return PriceListHistorial(
      total: _aInt(json['total']) ?? eventos.length,
      pagina: _aInt(json['pagina']) ?? 1,
      limite: _aInt(json['limite']) ?? eventos.length,
      eventos: List.unmodifiable(eventos),
    );
  }

  int get totalPaginas {
    if (limite <= 0) return 1;
    final paginas = (total / limite).ceil();
    return paginas < 1 ? 1 : paginas;
  }
}

/// Lista donde está un producto, con su USD, su CUP y sus TPV (D29).
class PriceListProductEntry {
  final int idLista;
  final String nombre;
  final bool esActiva;
  final double usd;
  final double? cup;
  final double? tasa;
  final List<TpvPriceAssignment> tpvs;

  const PriceListProductEntry({
    required this.idLista,
    required this.nombre,
    required this.esActiva,
    required this.usd,
    this.cup,
    this.tasa,
    this.tpvs = const [],
  });

  factory PriceListProductEntry.fromJson(Map<String, dynamic> json) {
    final tpvsJson = json['tpvs'];
    final tpvs = <TpvPriceAssignment>[];
    if (tpvsJson is List) {
      for (final item in tpvsJson) {
        final mapa = _aMapa(item);
        if (mapa == null) continue;
        tpvs.add(
          TpvPriceAssignment(
            idTpv: _aInt(mapa['id_tpv']) ?? 0,
            denominacion: (mapa['denominacion'] ?? 'TPV sin nombre').toString(),
          ),
        );
      }
    }
    return PriceListProductEntry(
      idLista: _aInt(json['id_lista']) ?? 0,
      nombre: (json['nombre'] ?? '').toString(),
      esActiva: json['es_activa'] == true,
      usd: _aDouble(json['usd']) ?? 0,
      cup: _aDouble(json['cup']),
      tasa: _aDouble(json['tasa']),
      tpvs: List.unmodifiable(tpvs),
    );
  }

  String get tpvsResumen =>
      tpvs.isEmpty ? 'Sin TPV' : tpvs.map((tpv) => tpv.denominacion).join(', ');
}

/// Resultado de `fn_lista_precio_items_guardar`.
class PriceListItemsResultado {
  final int altas;
  final int cambios;
  final int bajas;
  final String? idLote;

  const PriceListItemsResultado({
    required this.altas,
    required this.cambios,
    required this.bajas,
    this.idLote,
  });
}

/// Resultado de `fn_lista_precio_agregar_categoria`.
class PriceListCategoriaResultado {
  final int agregados;
  final int yaPresentes;

  /// Productos de la categoría sin USD general vigente: no se agregan (S13).
  final List<int> sinPrecioUsd;
  final String? idLote;

  const PriceListCategoriaResultado({
    required this.agregados,
    required this.yaPresentes,
    this.sinPrecioUsd = const [],
    this.idLote,
  });
}

/// Resultado de `fn_lista_precio_ajuste_porcentaje`.
class PriceListAjusteResultado {
  final int afectados;
  final String? idLote;

  const PriceListAjusteResultado({required this.afectados, this.idLote});
}

/// Resultado de `fn_lista_precio_asignar_tpv`.
class PriceListAsignacionResultado {
  final int asignados;
  final int desasignados;

  const PriceListAsignacionResultado({
    required this.asignados,
    required this.desasignados,
  });
}
