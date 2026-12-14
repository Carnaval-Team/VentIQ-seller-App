class Product {
  final int id;
  final String denominacion;
  final String? descripcion;
  final String? sku;
  final String? foto;

  /// Precio CUP con el que se cobra la línea: el de la lista del TPV si el
  /// producto está en ella, y si no el general. Es 0 cuando la lista no tiene
  /// tasa USD→CUP (D15): ese producto no se vende en CUP.
  final double precio;

  /// USD propio del catálogo. Null si el payload no lo trae; no se rellena con cero.
  final double? precioUsd;

  /// De dónde salió [precioUsd]: tpv, general o no_disponible.
  final String? origenPrecioUsd;

  // ── Listas de precios por TPV (F4.2) ───────────────────────────────────
  // `precio`/`precioUsd` son los efectivos (los que se cobran). Los generales
  // se conservan como referencia para el detalle (D5) y para calcular el
  // ahorro; nunca se cobran cuando hay lista.

  /// Precio general CUP de referencia. Null si el payload no lo trae.
  final double? precioGeneralCup;

  /// Precio general USD de referencia. Null si el payload no lo trae.
  final double? precioGeneralUsd;

  /// CUP efectivo resuelto. Null cuando la lista no tiene tasa: es la señal de
  /// [sinTasaCup].
  final double? precioCup;

  /// `'lista'` o `'general'`. Null en un producto que nunca pasó por la
  /// resolución (payloads viejos, pruebas): se comporta como general.
  final String? origenPrecio;

  /// Lista de precios aplicada, si [origenPrecio] es `'lista'`.
  final int? idLista;

  /// Tasa USD→CUP con la que el servidor calculó el CUP de la lista.
  final double? tasaLista;

  /// Método de redondeo aplicado al CUP de la lista (D20).
  final String? metodoRedondeoLista;

  /// D15: el producto está en una lista activa y no hay tasa USD→CUP vigente,
  /// así que no se puede vender en CUP. En USD sí.
  bool get sinTasaCup => origenPrecio == 'lista' && precioCup == null;

  /// CUP que se cobra (0 si no hay). Para pantalla y totales.
  double get precioCupEfectivo => precioCup ?? precio;

  /// El producto toma su precio de la lista del TPV.
  bool get precioDeLista => origenPrecio == 'lista';

  final num cantidad;
  final bool esRefrigerado;
  final bool esFragil;
  final bool esPeligroso;
  final bool esVendible;
  final bool esComprable;
  final bool esInventariable;
  final bool esPorLotes;
  final bool esElaborado;
  final bool esServicio;
  final bool esPaquete;
  final String categoria;
  final List<ProductVariant> variantes;
  final Map<String, dynamic>?
  inventoryMetadata; // Store inventory data for products without variants
  final num reservadoCarnaval;
  final num enOrdenesCarnaval;

  // ── Cocina (Fase 1 restaurante/cocina) ─────────────────────────────────
  // Se llenan solo para los productos que vienen de fn_productos_cocina_tpv.
  // Un producto de barra los deja en null y se comporta igual que antes.

  /// Cocina a la que se enruta este plato, si va a alguna.
  final int? idCocina;

  /// Nombre de la cocina, para mostrarlo al vendedor ("Cocina caliente").
  final String? cocina;

  /// Almacén de esa cocina: de ahí sale su materia prima o sus tandas.
  final int? idAlmacenCocina;

  /// Impresora de la estación, si tiene una configurada.
  final String? impresoraCocina;

  /// 'al_pedido' (se cocina al pedirlo) o 'por_tanda' (se sirve de lo hecho).
  final String? modoElaboracion;

  /// True cuando no aplica control de disponibilidad (servicios).
  final bool ilimitado;

  // ── Presentaciones / inventario (Fase 2 stock mixto) ────────────────────
  // Viene desde el payload de `fn_catalogo_stock_mixto_v3` (columnas
  // `stock_texto`, `stock_equivalente_base`, `stock_mixto`).
  // `stockTexto` es el desglose legible ("13 Cajas + 3 Unidades") y
  // `stockEquivalenteBase` el total en unidades base — el verdadero saldo de
  // venta. `stockMixto` expone la lista de filas con su presentación.

  /// Desglose legible del stock ("13 Cajas + 3 Unidades"). Null si el backend
  /// no lo envía (catálogos legacy / offline).
  final String? stockTexto;

  /// Stock total en unidades base (suma ponderada por presentación). Null si el
  /// backend no lo envía.
  final num? stockEquivalenteBase;

  /// Lista de filas de inventario con su presentación: [{id_presentacion,
  /// presentacion, cantidad_final, ...}]. Null si el backend no lo envía.
  final List<Map<String, dynamic>>? stockMixto;

  /// Cuántas presentaciones tiene cargadas el producto
  /// (`app_dat_producto_presentacion`). Lo necesita el alta rápida del Home:
  /// con más de una presentación hay que pasar por el detalle para elegir.
  ///
  /// `0` significa "sin presentaciones cargadas" (se vende por la unidad base)
  /// o "no se sabe" en un `Product` construido a mano. En ambos casos el
  /// llamador puede tratar el producto como de presentación única.
  final int presentacionesCount;

  /// Este plato se prepara en una cocina, no se toma de la barra.
  bool get vaACocina => idCocina != null;

  /// Etiqueta de stock para las tarjetas del listado.
  ///
  /// FASE 2 stock mixto: si el backend envía `stockTexto` (del desglose) se
  /// muestra el equivalente base (`stockEquivalenteBase`) y, cuando hay mas de
  /// una presentacion, el desglose en gris. Si no viene (catálogo legacy /
  /// offline), cae al comportamiento anterior: `cantidadReal` cruda.
  String stockLabel() {
    final equiv = stockEquivalenteBase;
    final texto = stockTexto;

    if (equiv != null && equiv > 0) {
      final n =
          equiv is int
              ? equiv
              : (equiv == equiv.roundToDouble() ? equiv.toInt() : equiv);
      final base =
          'Stock: ${n is int ? n.toString() : equiv.toStringAsFixed(2)}';
      if (texto != null && texto.isNotEmpty) return '$base\n$texto';
      return base;
    }
    if (cantidadReal > 0) return 'Stock: $cantidadReal';
    return 'Agotado';
  }

  /// Stock real descontando reservas de Carnaval
  num get cantidadReal =>
      (cantidad - reservadoCarnaval).clamp(0, double.infinity);

  num get stockDisponibleVenta =>
      ((stockEquivalenteBase ?? cantidad) - reservadoCarnaval).clamp(
        0,
        double.infinity,
      );

  bool get disponibleParaVenta =>
      esVendible && (ilimitado || esServicio || stockDisponibleVenta > 0);

  /// Se produce por lotes: la disponibilidad son porciones ya hechas.
  bool get esPorTanda => modoElaboracion == 'por_tanda';

  /// Se cocina en el momento: la disponibilidad la limita la materia prima.
  bool get esAlPedido => vaACocina && modoElaboracion != 'por_tanda';

  /// Texto corto para el chip de la tarjeta, en el lenguaje del vendedor.
  ///
  /// Un mesero entiende "3 porciones" o "Hasta 5", no "stock_disponible: 3".
  String get etiquetaDisponibilidad {
    if (ilimitado) return 'Disponible';
    final n = cantidadReal;
    if (n <= 0) return 'Agotado';
    if (!vaACocina) return _formatearCantidad(n);
    if (esPorTanda) {
      return n == 1 ? '1 porción' : '${_formatearCantidad(n)} porciones';
    }
    return 'Hasta ${_formatearCantidad(n)}';
  }

  static String _formatearCantidad(num n) {
    if (n is int || n == n.roundToDouble()) return n.toInt().toString();
    return n.toStringAsFixed(2);
  }

  Product({
    required this.id,
    required this.denominacion,
    this.descripcion,
    this.sku,
    this.foto,
    required this.precio,
    this.precioUsd,
    this.origenPrecioUsd,
    this.precioGeneralCup,
    this.precioGeneralUsd,
    this.precioCup,
    this.origenPrecio,
    this.idLista,
    this.tasaLista,
    this.metodoRedondeoLista,
    required this.cantidad,
    required this.esRefrigerado,
    required this.esFragil,
    required this.esPeligroso,
    required this.esVendible,
    required this.esComprable,
    required this.esInventariable,
    required this.esPorLotes,
    required this.esElaborado,
    required this.esServicio,
    this.esPaquete = false,
    required this.categoria,
    this.variantes = const [],
    this.inventoryMetadata,
    this.reservadoCarnaval = 0,
    this.enOrdenesCarnaval = 0,
    this.idCocina,
    this.cocina,
    this.idAlmacenCocina,
    this.impresoraCocina,
    this.modoElaboracion,
    this.ilimitado = false,
    // Stock mixto (fn_catalogo_stock_mixto_v3): null si el backend no los envía
    // (catálogos legacy / offline), para que el resto del código siga igual.
    this.stockTexto,
    this.stockEquivalenteBase,
    this.stockMixto,
    this.presentacionesCount = 0,
  });

  Product copiar({
    double? precio,
    double? precioUsd,
    String? origenPrecioUsd,
    bool reemplazarUsd = false,
    double? precioGeneralCup,
    bool reemplazarPrecioGeneralCup = false,
    double? precioGeneralUsd,
    bool reemplazarPrecioGeneralUsd = false,
    double? precioCup,
    bool reemplazarPrecioCup = false,
    String? origenPrecio,
    int? idLista,
    bool reemplazarIdLista = false,
    double? tasaLista,
    bool reemplazarTasaLista = false,
    String? metodoRedondeoLista,
    bool reemplazarMetodoLista = false,
    List<ProductVariant>? variantes,
    bool? esElaborado,
    bool? esServicio,
  }) {
    return Product(
      id: id,
      denominacion: denominacion,
      descripcion: descripcion,
      sku: sku,
      foto: foto,
      precio: precio ?? this.precio,
      precioUsd: reemplazarUsd ? precioUsd : (precioUsd ?? this.precioUsd),
      origenPrecioUsd:
          reemplazarUsd ? origenPrecioUsd : (origenPrecioUsd ?? this.origenPrecioUsd),
      precioGeneralCup:
          reemplazarPrecioGeneralCup
              ? precioGeneralCup
              : (precioGeneralCup ?? this.precioGeneralCup),
      precioGeneralUsd:
          reemplazarPrecioGeneralUsd
              ? precioGeneralUsd
              : (precioGeneralUsd ?? this.precioGeneralUsd),
      precioCup:
          reemplazarPrecioCup ? precioCup : (precioCup ?? this.precioCup),
      origenPrecio: origenPrecio ?? this.origenPrecio,
      idLista: reemplazarIdLista ? idLista : (idLista ?? this.idLista),
      tasaLista:
          reemplazarTasaLista ? tasaLista : (tasaLista ?? this.tasaLista),
      metodoRedondeoLista:
          reemplazarMetodoLista
              ? metodoRedondeoLista
              : (metodoRedondeoLista ?? this.metodoRedondeoLista),
      cantidad: cantidad,
      esRefrigerado: esRefrigerado,
      esFragil: esFragil,
      esPeligroso: esPeligroso,
      esVendible: esVendible,
      esComprable: esComprable,
      esInventariable: esInventariable,
      esPorLotes: esPorLotes,
      esElaborado: esElaborado ?? this.esElaborado,
      esServicio: esServicio ?? this.esServicio,
      esPaquete: esPaquete,
      categoria: categoria,
      variantes: variantes ?? this.variantes,
      inventoryMetadata: inventoryMetadata,
      reservadoCarnaval: reservadoCarnaval,
      enOrdenesCarnaval: enOrdenesCarnaval,
      idCocina: idCocina,
      cocina: cocina,
      idAlmacenCocina: idAlmacenCocina,
      impresoraCocina: impresoraCocina,
      modoElaboracion: modoElaboracion,
      ilimitado: ilimitado,
      stockTexto: stockTexto,
      stockEquivalenteBase: stockEquivalenteBase,
      stockMixto: stockMixto,
      presentacionesCount: presentacionesCount,
    );
  }

  static double? _precioOpcional(Object? raw) =>
      _precioPositivoOpcional(raw);

  static int? _enteroOpcional(Object? raw) => _enteroDesdeJson(raw);

  factory Product.fromJson(Map<String, dynamic> json) {
    // Campos nuevos de F2 (`precio_lista_cup/usd`, `origen_precio`,
    // `id_lista`): un payload viejo no los trae y todo queda null/false.
    final origen = json['origen_precio']?.toString();
    final generalCup = _precioOpcional(
      json['precio_general_cup'] ?? json['precio_venta_cup'] ?? json['precio'],
    );
    final generalUsd = _precioOpcional(
      json['precio_general_usd'] ?? json['precio_venta_usd'],
    );
    // D5: si el servidor resolvió la lista, el precio EFECTIVO es el de la
    // lista; `precio` del payload sigue siendo el general. Antes, un producto
    // reconstruido desde JSON (tarjeta del catálogo, rieles del Home, caché
    // offline) mostraba el general aunque la ficha ya cobrara la lista.
    final cupLista = _precioOpcional(
      json['precio_lista_cup'] ?? json['precio_cup'],
    );
    final usaLista = origen == 'lista' && cupLista != null;
    return Product(
      id: json['id'],
      denominacion: json['denominacion'],
      descripcion: json['descripcion'],
      sku: json['sku'],
      foto: json['foto'],
      precio: usaLista ? cupLista : (json['precio']?.toDouble() ?? 0.0),
      precioUsd: usaLista
          ? (_precioOpcional(json['precio_lista_usd']) ??
                _precioOpcional(json['precio_venta_usd']))
          : _precioOpcional(json['precio_venta_usd']),
      origenPrecioUsd: json['origen_precio_usd']?.toString(),
      precioGeneralCup: generalCup,
      precioGeneralUsd: generalUsd,
      precioCup: usaLista
          ? cupLista
          : _precioOpcional(json['precio_cup'] ?? json['precio_lista_cup']),
      origenPrecio: origen,
      idLista: _enteroOpcional(json['id_lista']),
      tasaLista: _precioOpcional(json['tasa_lista']),
      metodoRedondeoLista: json['metodo_redondeo']?.toString(),
      cantidad: json['cantidad'] ?? 0,
      esRefrigerado: json['es_refrigerado'] ?? false,
      esFragil: json['es_fragil'] ?? false,
      esPeligroso: json['es_peligroso'] ?? false,
      esVendible: json['es_vendible'] ?? false,
      esComprable: json['es_comprable'] ?? false,
      esInventariable: json['es_inventariable'] ?? false,
      esPorLotes: json['es_por_lotes'] ?? false,
      esElaborado: json['es_elaborado'] ?? false,
      esServicio: json['es_servicio'] ?? false,
      esPaquete: json['es_paquete'] ?? false,
      categoria: json['categoria'] ?? '',
      variantes:
          (json['variantes'] as List<dynamic>?)
              ?.map((v) => ProductVariant.fromJson(v))
              .toList() ??
          [],
      reservadoCarnaval: json['reservado_carnaval'] ?? 0,
      enOrdenesCarnaval: json['en_ordenes_carnaval'] ?? 0,
      idCocina: json['id_cocina'] as int?,
      cocina: json['cocina'] as String?,
      idAlmacenCocina: json['id_almacen_cocina'] as int?,
      impresoraCocina: json['impresora'] as String?,
      modoElaboracion: json['modo_elaboracion'] as String?,
      ilimitado: json['ilimitado'] ?? false,
      // Stock mixto (nombres de la RPC fn_catalogo_stock_mixto_v3).
      stockTexto: json['stock_texto'] as String?,
      stockEquivalenteBase: json['stock_equivalente_base'] as num?,
      stockMixto:
          (json['stock_mixto'] as List<dynamic>?)
              ?.map((e) => Map<String, dynamic>.from(e as Map))
              .toList(),
      presentacionesCount:
          json['presentaciones_count'] ??
          (json['presentaciones'] as List<dynamic>?)?.length ??
          0,
    );
  }

  /// Convertir Product a JSON para persistencia
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'denominacion': denominacion,
      'descripcion': descripcion,
      'sku': sku,
      'foto': foto,
      'precio': precio,
      'precio_venta_usd': precioUsd,
      'origen_precio_usd': origenPrecioUsd,
      // Referencia general y origen de la lista (F4.2). Se persisten para que
      // el carrito/la orden offline conserven de dónde salió el precio.
      'precio_general_cup': precioGeneralCup,
      'precio_general_usd': precioGeneralUsd,
      'precio_cup': precioCup,
      'origen_precio': origenPrecio,
      'id_lista': idLista,
      'tasa_lista': tasaLista,
      'metodo_redondeo': metodoRedondeoLista,
      'cantidad': cantidad,
      'es_refrigerado': esRefrigerado,
      'es_fragil': esFragil,
      'es_peligroso': esPeligroso,
      'es_vendible': esVendible,
      'es_comprable': esComprable,
      'es_inventariable': esInventariable,
      'es_por_lotes': esPorLotes,
      'es_elaborado': esElaborado,
      'es_servicio': esServicio,
      'es_paquete': esPaquete,
      'categoria': categoria,
      'variantes': variantes.map((v) => v.toJson()).toList(),
      'inventoryMetadata': inventoryMetadata,
      'reservado_carnaval': reservadoCarnaval,
      'en_ordenes_carnaval': enOrdenesCarnaval,
      // Cocina: se persisten para que el modo offline conserve el enrutamiento.
      'id_cocina': idCocina,
      'cocina': cocina,
      'id_almacen_cocina': idAlmacenCocina,
      'impresora': impresoraCocina,
      'modo_elaboracion': modoElaboracion,
      'ilimitado': ilimitado,
      // Stock mixto (persistencia offline): pueden venir null del backend
      // legacy; si persistimos null el lector los trata como "no enviados".
      'stock_texto': stockTexto,
      'stock_equivalente_base': stockEquivalenteBase,
      'stock_mixto': stockMixto,
      'presentaciones_count': presentacionesCount,
    };
  }
}

/// Número positivo y finito de un JSON, o null. Nunca rellena con 0: un precio
/// ausente y un precio cero significan cosas distintas.
double? _precioPositivoOpcional(Object? raw) {
  if (raw == null) return null;
  final value = raw is num ? raw.toDouble() : double.tryParse(raw.toString());
  if (value == null || value <= 0 || value.isNaN || !value.isFinite) {
    return null;
  }
  return value;
}

int? _enteroDesdeJson(Object? raw) {
  if (raw == null) return null;
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  return int.tryParse(raw.toString());
}

class ProductVariant {
  final int id;
  final String nombre;

  /// CUP efectivo de la variante. Si la variante no tiene precio propio
  /// vigente, hereda la base (y por tanto la lista del TPV).
  final double precio;
  final double? precioUsd;
  final num cantidad;
  final String? descripcion;
  final Map<String, dynamic>?
  inventoryMetadata; // Store inventory data for this specific variant
  final num reservadoCarnaval;
  final num enOrdenesCarnaval;

  // ── Listas de precios por TPV (F4.2) ───────────────────────────────────

  /// Precio general CUP de referencia de esta variante.
  final double? precioGeneralCup;

  /// Precio general USD de referencia.
  final double? precioGeneralUsd;

  /// CUP efectivo resuelto; null si la lista no tiene tasa (D15).
  final double? precioCup;

  final String? origenPrecio;
  final int? idLista;
  final double? tasaLista;
  final String? metodoRedondeoLista;

  /// La variante tiene fila propia en `app_v_precio_venta_vigente` (D3b):
  /// conserva el precio general aunque el producto esté en una lista.
  final bool tienePrecioPropio;

  /// D15: esta variante no se puede vender en CUP.
  bool get sinTasaCup => origenPrecio == 'lista' && precioCup == null;

  /// CUP que se cobra (0 si no hay).
  double get precioCupEfectivo => precioCup ?? precio;

  /// Stock real descontando reservas de Carnaval
  num get cantidadReal =>
      (cantidad - reservadoCarnaval).clamp(0, double.infinity);

  ProductVariant({
    required this.id,
    required this.nombre,
    required this.precio,
    this.precioUsd,
    required this.cantidad,
    this.descripcion,
    this.inventoryMetadata,
    this.reservadoCarnaval = 0,
    this.enOrdenesCarnaval = 0,
    this.precioGeneralCup,
    this.precioGeneralUsd,
    this.precioCup,
    this.origenPrecio,
    this.idLista,
    this.tasaLista,
    this.metodoRedondeoLista,
    this.tienePrecioPropio = false,
  });

  ProductVariant copiar({
    double? precio,
    double? precioUsd,
    bool reemplazarUsd = false,
    Map<String, dynamic>? inventoryMetadata,
    double? precioGeneralCup,
    bool reemplazarPrecioGeneralCup = false,
    double? precioGeneralUsd,
    bool reemplazarPrecioGeneralUsd = false,
    double? precioCup,
    bool reemplazarPrecioCup = false,
    String? origenPrecio,
    int? idLista,
    double? tasaLista,
    String? metodoRedondeoLista,
    bool? tienePrecioPropio,
  }) {
    return ProductVariant(
      id: id,
      nombre: nombre,
      precio: precio ?? this.precio,
      precioUsd: reemplazarUsd ? precioUsd : (precioUsd ?? this.precioUsd),
      cantidad: cantidad,
      descripcion: descripcion,
      inventoryMetadata: inventoryMetadata ?? this.inventoryMetadata,
      reservadoCarnaval: reservadoCarnaval,
      enOrdenesCarnaval: enOrdenesCarnaval,
      precioGeneralCup:
          reemplazarPrecioGeneralCup
              ? precioGeneralCup
              : (precioGeneralCup ?? this.precioGeneralCup),
      precioGeneralUsd:
          reemplazarPrecioGeneralUsd
              ? precioGeneralUsd
              : (precioGeneralUsd ?? this.precioGeneralUsd),
      precioCup:
          reemplazarPrecioCup ? precioCup : (precioCup ?? this.precioCup),
      origenPrecio: origenPrecio ?? this.origenPrecio,
      idLista: idLista ?? this.idLista,
      tasaLista: tasaLista ?? this.tasaLista,
      metodoRedondeoLista: metodoRedondeoLista ?? this.metodoRedondeoLista,
      tienePrecioPropio: tienePrecioPropio ?? this.tienePrecioPropio,
    );
  }

  factory ProductVariant.fromJson(Map<String, dynamic> json) {
    final origenVariante = json['origen_precio']?.toString();
    final cupLista = _precioPositivoOpcional(
      json['precio_lista_cup'] ?? json['precio_cup'],
    );
    final usaLista = origenVariante == 'lista' && cupLista != null;
    final usdGeneral = _precioPositivoOpcional(
      json['precio_general_usd'] ??
          json['precio_venta_usd'] ??
          json['precio_usd'],
    );
    final usdLista = _precioPositivoOpcional(json['precio_lista_usd']);
    return ProductVariant(
      id: json['id'],
      nombre: json['nombre'],
      // Misma regla que el producto: con la lista resuelta, el efectivo es el
      // de la lista (D5/D3b).
      precio: usaLista ? cupLista : (json['precio']?.toDouble() ?? 0.0),
      precioUsd: usaLista
          ? (usdLista ?? usdGeneral)
          : (json['precio_usd'] == null
                ? null
                : (json['precio_usd'] as num).toDouble()),
      cantidad: json['cantidad'] ?? 0,
      descripcion: json['descripcion'],
      // `toJson` SÍ lo persiste, pero aquí no se leía: toda variante
      // reconstruida desde JSON (carrito persistido, cache offline, órdenes
      // abiertas) perdía su almacén/ubicación. El detalle lo leía como null y
      // se inventaba una ubicación («Almacén B-…»). Serialización asimétrica.
      inventoryMetadata:
          json['inventoryMetadata'] is Map
              ? Map<String, dynamic>.from(
                json['inventoryMetadata'] as Map,
              )
              : null,
      reservadoCarnaval: json['reservado_carnaval'] ?? 0,
      enOrdenesCarnaval: json['en_ordenes_carnaval'] ?? 0,
      precioGeneralCup: _precioPositivoOpcional(
        json['precio_general_cup'] ?? json['precio_venta_cup'],
      ),
      precioGeneralUsd: usdGeneral,
      precioCup: usaLista
          ? cupLista
          : _precioPositivoOpcional(
              json['precio_cup'] ?? json['precio_lista_cup'],
            ),
      origenPrecio: json['origen_precio']?.toString(),
      idLista: _enteroDesdeJson(json['id_lista']),
      tasaLista: _precioPositivoOpcional(json['tasa_lista']),
      metodoRedondeoLista: json['metodo_redondeo']?.toString(),
      tienePrecioPropio: json['tiene_precio_propio'] == true,
    );
  }

  /// Convertir ProductVariant a JSON para persistencia
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'nombre': nombre,
      'precio': precio,
      'precio_usd': precioUsd,
      'cantidad': cantidad,
      'descripcion': descripcion,
      'inventoryMetadata': inventoryMetadata,
      'reservado_carnaval': reservadoCarnaval,
      'en_ordenes_carnaval': enOrdenesCarnaval,
      'precio_general_cup': precioGeneralCup,
      'precio_general_usd': precioGeneralUsd,
      'precio_cup': precioCup,
      'origen_precio': origenPrecio,
      'id_lista': idLista,
      'tasa_lista': tasaLista,
      'metodo_redondeo': metodoRedondeoLista,
      'tiene_precio_propio': tienePrecioPropio,
    };
  }
}

class Presentation {
  final int id;
  final String denominacion;
  final String? descripcion;
  final String skuCodigo;
  final bool esFraccionable;

  Presentation({
    required this.id,
    required this.denominacion,
    this.descripcion,
    required this.skuCodigo,
    this.esFraccionable = false,
  });

  factory Presentation.fromJson(Map<String, dynamic> json) {
    return Presentation(
      id: json['id'],
      denominacion: json['denominacion'],
      descripcion: json['descripcion'],
      skuCodigo: json['sku_codigo'],
      esFraccionable: json['es_fraccionable'] ?? false,
    );
  }
}

class ProductPresentation {
  final int id;
  final int idProducto;
  final int idPresentacion;
  final double cantidad;
  final bool esBase;
  final Presentation presentacion;

  ProductPresentation({
    required this.id,
    required this.idProducto,
    required this.idPresentacion,
    required this.cantidad,
    required this.esBase,
    required this.presentacion,
  });

  factory ProductPresentation.fromJson(Map<String, dynamic> json) {
    final presentacionRaw = json['presentacion'];
    final presentacion =
        presentacionRaw is Map
            ? Presentation.fromJson(Map<String, dynamic>.from(presentacionRaw))
            : Presentation(
              id:
                  json['id_presentacion'] is num
                      ? (json['id_presentacion'] as num).toInt()
                      : 0,
              denominacion: 'Unidad',
              descripcion: null,
              skuCodigo: '',
            );

    return ProductPresentation(
      id: json['id'],
      idProducto: json['id_producto'],
      idPresentacion: json['id_presentacion'],
      cantidad: (json['cantidad'] as num?)?.toDouble() ?? 1.0,
      esBase: json['es_base'] ?? false,
      presentacion: presentacion,
    );
  }
}
