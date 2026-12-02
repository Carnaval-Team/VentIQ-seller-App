class Product {
  final int id;
  final String denominacion;
  final String? descripcion;
  final String? sku;
  final String? foto;
  final double precio;

  /// USD propio del catálogo. Null si el payload no lo trae; no se rellena con cero.
  final double? precioUsd;

  /// De dónde salió [precioUsd]: tpv, general o no_disponible.
  final String? origenPrecioUsd;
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
  // Viene del payload de `fn_catalogo_stock_mixto_v3` (columnas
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

  static double? _precioOpcional(Object? raw) {
    if (raw == null) return null;
    final value = raw is num ? raw.toDouble() : double.tryParse(raw.toString());
    if (value == null || value <= 0 || value.isNaN || value.isInfinite) {
      return null;
    }
    return value;
  }

  factory Product.fromJson(Map<String, dynamic> json) {
    return Product(
      id: json['id'],
      denominacion: json['denominacion'],
      descripcion: json['descripcion'],
      sku: json['sku'],
      foto: json['foto'],
      precio: json['precio']?.toDouble() ?? 0.0,
      precioUsd: _precioOpcional(json['precio_venta_usd']),
      origenPrecioUsd: json['origen_precio_usd']?.toString(),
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

class ProductVariant {
  final int id;
  final String nombre;
  final double precio;
  final double? precioUsd;
  final num cantidad;
  final String? descripcion;
  final Map<String, dynamic>?
  inventoryMetadata; // Store inventory data for this specific variant
  final num reservadoCarnaval;
  final num enOrdenesCarnaval;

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
  });

  factory ProductVariant.fromJson(Map<String, dynamic> json) {
    return ProductVariant(
      id: json['id'],
      nombre: json['nombre'],
      precio: json['precio']?.toDouble() ?? 0.0,
      precioUsd: json['precio_usd'] == null
          ? null
          : (json['precio_usd'] as num).toDouble(),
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
