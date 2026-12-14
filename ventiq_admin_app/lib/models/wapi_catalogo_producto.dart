// Modelo del catálogo de la difusión (fila de `fn_wapi_catalogo_tienda`).
//
// Contrato fijado en `docs/planes/notificacion-clientes/PLAN_CATALOGO_ALMACEN.md`
// (fase 1): una fila por producto con precio vigente, promo resuelta (como
// máximo una) y cantidad del alcance elegido (toda la tienda / almacén /
// ubicación).
//
// El parseo es deliberadamente tolerante: la RPC puede devolver `null` en
// cualquier importe o cantidad (producto sin precio vigente, stock
// desconocido). Un `null` NO se convierte en cero: la tarjeta muestra «—» y el
// selector oculta el producto sin precio. Inventar un valor aquí volvería a
// mezclar «error» con «sin datos».

/// Formatea un importe para mostrarlo: dos decimales, como el resto de la app.
String wapiFormatoImporte(double valor) => valor.toStringAsFixed(2);

/// Formatea una cantidad sin ceros de cola (`2`, `2.5`, `0.125`). Las
/// cantidades del alcance son saldos de inventario, no importes.
String wapiFormatoCantidad(double valor) {
  if (valor.isNaN || valor.isInfinite) return '—';
  final redondeado = (valor * 1000).round() / 1000;
  if (redondeado == redondeado.roundToDouble()) {
    return redondeado.toStringAsFixed(0);
  }
  var texto = redondeado.toStringAsFixed(3);
  while (texto.contains('.') && texto.endsWith('0')) {
    texto = texto.substring(0, texto.length - 1);
  }
  if (texto.endsWith('.')) texto = texto.substring(0, texto.length - 1);
  return texto;
}

double? _double(Object? v) {
  if (v is num) {
    final d = v.toDouble();
    return d.isFinite ? d : null;
  }
  if (v is String) return double.tryParse(v.trim());
  return null;
}

int? _int(Object? v) {
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim());
  return null;
}

String _texto(Object? v) => v?.toString().trim() ?? '';

bool _bool(Object? v) => v == true;

/// Promoción resuelta por la RPC para un producto.
///
/// `tipo` llega ya mapeado a texto (`porcentaje`, `monto`, `recargo_monto`,
/// `recargo_porcentaje`). Un descuento **condicionado** (compra mínima o medio
/// de pago requerido) no cambia el precio mostrado: la RPC solo rellena
/// `precioCup`/`precioUsd` para promos incondicionales, y aquí se vuelve a
/// comprobar `incondicional` antes de aplicarlo.
class WapiCatalogoPromo {
  final int id;
  final String nombre;
  final String codigo;
  final String tipo;
  final double? valor;
  final double? minCompra;
  final bool requiereMedioPago;
  final double? precioCup;
  final double? precioUsd;

  /// `true` cuando el mensaje puede aplicar el precio promocional: descuento
  /// sin compra mínima ni medio de pago requerido.
  final bool incondicional;

  const WapiCatalogoPromo({
    required this.id,
    this.nombre = '',
    this.codigo = '',
    this.tipo = '',
    this.valor,
    this.minCompra,
    this.requiereMedioPago = false,
    this.precioCup,
    this.precioUsd,
    this.incondicional = false,
  });

  factory WapiCatalogoPromo.fromJson(Map<String, dynamic> j) => WapiCatalogoPromo(
        id: _int(j['promo_id']) ?? 0,
        nombre: _texto(j['promo_nombre']),
        codigo: _texto(j['promo_codigo']),
        tipo: _texto(j['promo_tipo']).toLowerCase(),
        valor: _double(j['promo_valor']),
        minCompra: _double(j['promo_min_compra']),
        requiereMedioPago: _bool(j['promo_requiere_medio_pago']),
        precioCup: _double(j['promo_precio_cup']),
        precioUsd: _double(j['promo_precio_usd']),
        incondicional: _bool(j['promo_incondicional']),
      );

  /// Devuelve `null` cuando la fila no trae promoción (`promo_id` nulo).
  static WapiCatalogoPromo? desdeFila(Map<String, dynamic> fila) {
    final id = _int(fila['promo_id']);
    if (id == null) return null;
    return WapiCatalogoPromo.fromJson(fila);
  }

  bool get esDescuento => tipo == 'porcentaje' || tipo == 'monto';

  /// El precio de la promo solo se aplica si es un descuento incondicional y
  /// la RPC trajo el importe resultante.
  bool get aplicaPrecio => esDescuento && incondicional && precioCup != null;

  /// Texto corto para el chip de la tarjeta.
  String get etiqueta {
    if (nombre.isNotEmpty) return nombre;
    if (codigo.isNotEmpty) return codigo;
    final v = valor;
    if (v != null) {
      if (tipo == 'porcentaje') return '-${wapiFormatoCantidad(v)}%';
      if (tipo == 'monto') return '-\$${wapiFormatoImporte(v)}';
    }
    return 'Promo';
  }
}

/// Fila del desglose de stock por presentación (`stock_desglose` en la RPC).
class WapiCatalogoStock {
  final int? idPresentacion;
  final String nombre;
  final double? cantidad;
  final double? factorRel;
  final bool esBase;
  final int? nivel;
  final double? equivalenteBase;

  const WapiCatalogoStock({
    this.idPresentacion,
    this.nombre = '',
    this.cantidad,
    this.factorRel,
    this.esBase = false,
    this.nivel,
    this.equivalenteBase,
  });

  factory WapiCatalogoStock.fromJson(Map<String, dynamic> j) =>
      WapiCatalogoStock(
        idPresentacion: _int(j['id_presentacion']),
        nombre: _texto(j['nombre']),
        cantidad: _double(j['cantidad']),
        factorRel: _double(j['factor_rel']),
        esBase: _bool(j['es_base']),
        nivel: _int(j['nivel']),
        equivalenteBase: _double(j['equivalente_base']),
      );
}

/// Producto vendible del alcance elegido, tal como lo devuelve la RPC.
class WapiCatalogoProducto {
  final int idProducto;
  final String sku;
  final String denominacion;
  final String descripcion;
  final String imagen;
  final int? idCategoria;
  final String categoriaNombre;
  final int? idSubcategoria;
  final String subcategoriaNombre;

  /// Presentación base del producto (la que define su unidad de inventario).
  final String? presentacionBase;

  /// Precio vigente en CUP. `null` (o 0) = no hay fila vigente.
  final double? precioCup;

  /// Precio vigente en USD. Puede venir `null` aunque haya CUP.
  final double? precioUsd;

  /// Promoción resuelta, o `null` si no hay ninguna activa.
  final WapiCatalogoPromo? promo;

  /// Saldo del alcance sumado por presentación (unidades mixtas).
  final double? cantidad;

  /// Mismo saldo expresado en unidad base.
  final double? cantidadBase;

  /// Texto mixto ya formateado por el backend ("2 Cajas + 3 Unidades"), o
  /// `null` si el stock es desconocido.
  final String? stockTexto;

  /// Desglose por presentación; opcional (la RPC lo manda como jsonb).
  final List<WapiCatalogoStock> stockDesglose;

  /// `false` = no hay filas de inventario en el alcance: no es «agotado», es
  /// «no se sabe». La UI no pinta semáforo en ese caso (D8).
  final bool stockConocido;

  /// `true` si `cantidadBase > 0`.
  final bool tieneStock;

  /// Total de productos que casan con la consulta (para paginar).
  final int totalCount;

  const WapiCatalogoProducto({
    required this.idProducto,
    this.sku = '',
    this.denominacion = '',
    this.descripcion = '',
    this.imagen = '',
    this.idCategoria,
    this.categoriaNombre = '',
    this.idSubcategoria,
    this.subcategoriaNombre = '',
    this.presentacionBase,
    this.precioCup,
    this.precioUsd,
    this.promo,
    this.cantidad,
    this.cantidadBase,
    this.stockTexto,
    this.stockDesglose = const <WapiCatalogoStock>[],
    this.stockConocido = false,
    this.tieneStock = false,
    this.totalCount = 0,
  });

  factory WapiCatalogoProducto.fromJson(Map<String, dynamic> j) {
    final desglose = <WapiCatalogoStock>[];
    final raw = j['stock_desglose'];
    if (raw is List) {
      for (final f in raw) {
        if (f is Map) {
          desglose.add(
            WapiCatalogoStock.fromJson(Map<String, dynamic>.from(f)),
          );
        }
      }
    }
    return WapiCatalogoProducto(
      idProducto: _int(j['id_producto']) ?? 0,
      sku: _texto(j['sku']),
      denominacion: _texto(j['denominacion']),
      descripcion: _texto(j['descripcion']),
      imagen: _texto(j['imagen']),
      idCategoria: _int(j['id_categoria']),
      categoriaNombre: _texto(j['categoria_nombre']),
      idSubcategoria: _int(j['id_subcategoria']),
      subcategoriaNombre: _texto(j['subcategoria_nombre']),
      presentacionBase: _texto(j['presentacion_base']).isEmpty
          ? null
          : _texto(j['presentacion_base']),
      precioCup: _double(j['precio_cup']),
      precioUsd: _double(j['precio_usd']),
      promo: WapiCatalogoPromo.desdeFila(j),
      cantidad: _double(j['cantidad']),
      cantidadBase: _double(j['cantidad_base']),
      stockTexto: _texto(j['stock_texto']).isEmpty
          ? null
          : _texto(j['stock_texto']),
      stockDesglose: List.unmodifiable(desglose),
      stockConocido: _bool(j['stock_conocido']),
      tieneStock: _bool(j['tiene_stock']),
      totalCount: _int(j['total_count']) ?? 0,
    );
  }

  /// Precio regular, o `null` si no hay precio vigente. Un 0 de la RPC no es
  /// un precio: significa «sin fila vigente».
  double? get precioRegularCup {
    final p = precioCup;
    return (p == null || p <= 0) ? null : p;
  }

  /// Precio promocional aplicable al mensaje (solo descuento incondicional).
  double? get precioPromocionCup =>
      (promo?.aplicaPrecio ?? false) ? promo!.precioCup : null;

  /// Precio que debe verse como principal en la tarjeta.
  double? get precioMostrarCup => precioPromocionCup ?? precioRegularCup;

  /// Se puede difundir: tiene imagen pública, nombre y precio vigente.
  bool get publicable =>
      imagen.isNotEmpty && denominacion.isNotEmpty && precioCup != null &&
      precioCup! > 0;

  /// ¿Hay stock real en el alcance? Un stock desconocido no cuenta como
  /// disponible (ni como agotado: la UI lo muestra aparte).
  bool get disponible => stockConocido && tieneStock;
}
