import '../models/price_list_cache.dart';
import '../models/product.dart';
import 'price_utils.dart';
import 'promotion_rules.dart';

/// D15: aviso exacto que muestran el detalle, el carrito y el servicentro.
const String mensajeSinTasaCup =
    'La tienda no tiene tasa USD→CUP vigente';

/// Resultado del precio de una línea ya resuelto (pasos 4–8 del §2 del plan).
typedef PrecioLinea =
    ({
      /// Precio unitario que se cobra, en CUP, con la presentación aplicada.
      double precioUnitario,

      /// `'lista'` o `'general'`: de dónde salió la base.
      String origen,

      /// True cuando se aplicó la oferta de precio fijo porque ahorraba más que
      /// la promoción (D14).
      bool ganoOferta,

      /// Base antes de promoción/oferta (precio unitario × factor).
      double precioBase,

      /// Precio con la promoción aplicada (base si no hay promoción).
      double precioConPromocion,

      /// Oferta de precio fijo unitaria, si se comparó.
      double? precioOfertaFija,

      /// Cuánto ahorra el cliente respecto de [precioBase].
      double ahorro,
    });

/// Resuelve el precio de una línea aplicando promoción, oferta de precio fijo y
/// recargo sobre una base **explícita**.
///
/// Regla (D6/D14, §2 del plan):
///  1. `base × factor` es la base de la línea. La lista de precios del TPV ya
///     viene en [baseLista]; [baseGeneral] es solo la referencia para el
///     ahorro y nunca se cobra si hay lista.
///  2. La promoción se calcula sobre esa base, **ignorando**
///     `promotion['precio_base']` (viene calculada contra el precio general y
///     se comería la lista; caso T5).
///  3. Recargos (tipos 8 y 9, o la diferencia por medio de pago en [recargo])
///     se aplican sobre la misma base.
///  4. Si hay promoción y oferta de precio fijo, se cobra la que más ahorra y
///     se marca [ganoOferta].
///
/// El CUP nunca se recalcula aquí con una tasa local: todo entra y sale en CUP
/// ya resuelto por el servidor (D2/D21).
PrecioLinea resolverPrecioLinea({
  /// CUP de la base que se cobra: lista si el producto está en una lista
  /// activa, general si no.
  required double? baseLista,

  /// CUP general de referencia. No se cobra: sirve para el ahorro y para
  /// rellenar la base si [baseLista] viene null.
  double? baseGeneral,

  /// Factor de la presentación (caja ×12 → 12).
  double factor = 1,

  /// Promoción aplicable (ya filtrada por medio de pago y cantidad).
  Map<String, dynamic>? promocion,

  /// Oferta de precio fijo **por unidad base** (`precio_descuento` de
  /// `app_dat_precio_venta`, que expone `fn_ofertas_tpv`). Se multiplica por
  /// [factor].
  double? ofertaFija,

  /// Recargo porcentual por medio de pago (5 = +5 %). Se aplica sobre la base.
  double? recargo,

  /// Origen que ya conoce el llamador (`'lista'`/`'general'`). Si no viene se
  /// deduce comparando las dos bases.
  String? origenBase,
}) {
  final factorSeguro =
      (factor.isFinite && factor > 0) ? factor : 1.0;

  final baseCobro = (baseLista != null && baseLista > 0) ? baseLista : null;
  final baseReferencia =
      (baseGeneral != null && baseGeneral > 0) ? baseGeneral : null;
  final baseCruda = baseCobro ?? baseReferencia;

  final origen = origenBase ??
      ((baseCobro != null && baseReferencia != null && baseCobro != baseReferencia)
          ? 'lista'
          : 'general');

  if (baseCruda == null) {
    return (
      precioUnitario: 0,
      origen: origen,
      ganoOferta: false,
      precioBase: 0,
      precioConPromocion: 0,
      precioOfertaFija: null,
      ahorro: 0,
    );
  }

  final base = PriceUtils.aDosDecimales(baseCruda * factorSeguro);

  // Recargo explícito (diferencia por medio de pago): se aplica sobre la base.
  final recargoSeguro =
      (recargo != null && recargo.isFinite && recargo > 0) ? recargo : null;

  double conPromocion = base;
  if (recargoSeguro != null) {
    conPromocion =
        PriceUtils.calculatePromotionPrices(
          base,
          recargoSeguro,
          3,
          redondear: false,
        )['precio_venta']!;
  } else if (promocion != null) {
    final esRecargo = PromotionRules.isRecargoPromotionType(promocion);
    final precios = PromotionRules.calculatePromotionPrices(
      basePrice: base,
      promotion: promocion,
      redondear: false,
    );
    conPromocion = esRecargo ? precios['precio_venta']! : precios['precio_oferta']!;
  }
  conPromocion = PriceUtils.aDosDecimales(conPromocion);

  double precioFinal = conPromocion;
  double? ofertaUnitaria;
  var ganoOferta = false;

  // D14: solo se compara cuando hay promoción («el precio con promoción contra
  // la oferta de precio fijo»). Sin promoción se cobra la base.
  if (promocion != null && ofertaFija != null && ofertaFija > 0) {
    ofertaUnitaria = PriceUtils.aDosDecimales(ofertaFija * factorSeguro);
    if (ofertaUnitaria < precioFinal) {
      precioFinal = ofertaUnitaria;
      ganoOferta = true;
    }
  }

  return (
    precioUnitario: precioFinal,
    origen: origen,
    ganoOferta: ganoOferta,
    precioBase: base,
    precioConPromocion: conPromocion,
    precioOfertaFija: ofertaUnitaria,
    ahorro: PriceUtils.aDosDecimales(
      (base - precioFinal) > 0 ? (base - precioFinal) : 0,
    ),
  );
}

/// Sustituye el precio base de [producto] por el de la lista del TPV cuando
/// corresponde, dejando el general como referencia.
///
/// Reglas:
///  - Lista inactiva o inexistente, o producto que no está en ella → general
///    (D19), sin bloquear ni avisar.
///  - Variante con precio propio vigente ([ProductVariant.tienePrecioPropio])
///    → conserva el general (D3b). Variante sin precio propio → hereda la base
///    y por tanto la lista.
///  - Sin tasa USD→CUP no hay CUP de lista: el producto queda con
///    [Product.sinTasaCup] y no se vende en CUP (D15). El USD sí se conserva.
///  - Un producto que ya viene resuelto por el servidor
///    (`origenPrecio == 'lista'`) no se vuelve a resolver: solo se completa la
///    referencia general. Así la función es idempotente.
Product aplicarListaAProducto(Product producto, PriceListCache? cache) {
  final generalCup =
      producto.precioGeneralCup ?? _positivo(producto.precio);
  final generalUsd = producto.precioGeneralUsd ?? producto.precioUsd;

  if (producto.origenPrecio == 'lista') {
    // Ya resuelto por el servidor (F2): no se pisa el precio, solo se completa
    // la referencia general si el payload la trajo. No se rellena con el
    // efectivo: mostraría «General» igual al precio de la lista.
    return producto.copiar(
      precioGeneralCup: producto.precioGeneralCup,
      reemplazarPrecioGeneralCup: producto.precioGeneralCup != null,
      precioGeneralUsd: producto.precioGeneralUsd,
      reemplazarPrecioGeneralUsd: producto.precioGeneralUsd != null,
      precioCup: producto.precioCup ?? _positivo(producto.precio),
      reemplazarPrecioCup: (producto.precioCup ?? _positivo(producto.precio)) != null,
      // D3b: las variantes sin precio propio heredan la base, y por tanto la
      // lista; las que tienen precio propio vigente conservan el general.
      variantes: variantesHeredandoBase(producto, producto.variantes),
    );
  }

  final item = (cache != null && cache.tieneListaActiva)
      ? cache.itemDe(producto.id)
      : null;
  final usaLista = item != null && item.tienePrecio;

  final cupEfectivo = usaLista ? item.cup : _positivo(producto.precio);
  final usdEfectivo = usaLista
      ? (item.usd ?? producto.precioUsd)
      : producto.precioUsd;

  final variantes = producto.variantes
      .map(
        (variante) => _varianteConLista(
          variante,
          usaLista: usaLista,
          cup: item?.cup,
          usd: item?.usd,
          idLista: cache?.idLista,
          tasa: cache?.tasa,
          metodo: cache?.metodoRedondeo,
        ),
      )
      .toList();

  return producto.copiar(
    // Si la lista no tiene tasa, el CUP efectivo es 0 y sinTasaCup pasa a true.
    precio: cupEfectivo ?? 0,
    precioUsd: usdEfectivo,
    reemplazarUsd: true,
    origenPrecio: usaLista ? 'lista' : 'general',
    precioGeneralCup: generalCup,
    reemplazarPrecioGeneralCup: generalCup != null,
    precioGeneralUsd: generalUsd,
    reemplazarPrecioGeneralUsd: generalUsd != null,
    precioCup: cupEfectivo,
    reemplazarPrecioCup: true,
    idLista: usaLista ? cache?.idLista : null,
    reemplazarIdLista: true,
    tasaLista: usaLista ? cache?.tasa : null,
    reemplazarTasaLista: true,
    metodoRedondeoLista: usaLista ? cache?.metodoRedondeo : null,
    reemplazarMetodoLista: true,
    variantes: variantes,
  );
}

ProductVariant _varianteConLista(
  ProductVariant variante, {
  required bool usaLista,
  required double? cup,
  required double? usd,
  required int? idLista,
  required double? tasa,
  required String? metodo,
}) {
  final generalCup =
      variante.precioGeneralCup ?? _positivo(variante.precio);
  final generalUsd = variante.precioGeneralUsd ?? variante.precioUsd;

  // D3b: la variante con precio propio vigente conserva el general.
  if (variante.tienePrecioPropio || !usaLista) {
    return variante.copiar(
      precioGeneralCup: generalCup,
      reemplazarPrecioGeneralCup: generalCup != null,
      precioGeneralUsd: generalUsd,
      reemplazarPrecioGeneralUsd: generalUsd != null,
      precioCup: _positivo(variante.precio),
      reemplazarPrecioCup: _positivo(variante.precio) != null,
      origenPrecio: 'general',
    );
  }

  // Sin precio propio: hereda la base efectiva, y por tanto la lista.
  final usdEfectivo = usd ?? variante.precioUsd;
  return variante.copiar(
    precio: cup ?? 0,
    precioUsd: usdEfectivo,
    reemplazarUsd: true,
    origenPrecio: 'lista',
    precioGeneralCup: generalCup,
    reemplazarPrecioGeneralCup: generalCup != null,
    precioGeneralUsd: generalUsd,
    reemplazarPrecioGeneralUsd: generalUsd != null,
    precioCup: cup,
    reemplazarPrecioCup: true,
    idLista: idLista,
    tasaLista: tasa,
    metodoRedondeoLista: metodo,
  );
}

double? _positivo(double? valor) {
  if (valor == null || valor <= 0 || valor.isNaN || !valor.isFinite) {
    return null;
  }
  return valor;
}

/// Tipos de ajuste del precio personalizado del vendedor (D23).
const String ajusteAumentarPorcentaje = 'aumentar_porcentaje';
const String ajusteDisminuirPorcentaje = 'disminuir_porcentaje';
const String ajusteAumentarMonto = 'aumentar_monto';
const String ajusteDisminuirMonto = 'disminuir_monto';
const String ajustePrecioDirecto = 'precio_directo';
const String ajusteRestablecer = 'restablecer';

/// Precio personalizado a partir de [base].
///
/// La base **tiene que ser la de la línea** (la de la lista del TPV si existe,
/// D23): «Restablecer» devuelve exactamente esa base, y el precio original que
/// se registra en «Alteraciones de precio» es el mismo.
double ajustarPrecioPersonalizado({
  required double base,
  required String tipo,
  double valor = 0,
}) {
  if (base <= 0 || !base.isFinite) return base;
  switch (tipo) {
    case ajusteAumentarPorcentaje:
      return PriceUtils.aDosDecimales(base * (1 + valor / 100));
    case ajusteDisminuirPorcentaje:
      return PriceUtils.aDosDecimales(base * (1 - valor / 100));
    case ajusteAumentarMonto:
      return PriceUtils.aDosDecimales(base + valor);
    case ajusteDisminuirMonto:
      return PriceUtils.aDosDecimales(base - valor);
    case ajustePrecioDirecto:
      return PriceUtils.aDosDecimales(valor);
    case ajusteRestablecer:
    default:
      return PriceUtils.aDosDecimales(base);
  }
}

/// Marca como «lista» las variantes que **no** tienen precio propio vigente y
/// les pone la base efectiva del producto; las que sí lo tienen conservan el
/// general (D3b).
///
/// Hace falta porque el detalle resuelve el precio base por un lado y las
/// variantes por otro: sin esto, la ficha de un producto de lista podía seguir
/// mostrando el general al pintar la fila de la variante.
List<ProductVariant> variantesHeredandoBase(
  Product producto,
  List<ProductVariant> variantes,
) {
  final cup = producto.precio;
  final usd = producto.precioUsd;
  final generalCup = producto.precioGeneralCup;
  final generalUsd = producto.precioGeneralUsd;
  return variantes.map((variante) {
    if (variante.tienePrecioPropio) return variante;
    return variante.copiar(
      precio: cup,
      precioUsd: usd,
      reemplazarUsd: true,
      origenPrecio: 'lista',
      precioGeneralCup: generalCup,
      reemplazarPrecioGeneralCup: generalCup != null,
      precioGeneralUsd: generalUsd,
      reemplazarPrecioGeneralUsd: generalUsd != null,
      precioCup: cup,
      reemplazarPrecioCup: true,
      idLista: producto.idLista,
      tasaLista: producto.tasaLista,
      metodoRedondeoLista: producto.metodoRedondeoLista,
    );
  }).toList();
}

/// Precio que debe cobrarse cuando la pantalla llegó con el **precio general**
/// pero el TPV tiene una lista para ese producto.
/// Caso real: el catálogo se cacheó antes de que el TPV sincronizara la lista
/// (o antes de que el administrador se la asignara) y la tarjeta sigue con el
/// general; al agregar al carrito se cobraba ese general aunque la ficha ya
/// mostrara el precio de lista. Con esto, **el que manda es el CUP que calculó
/// el servidor**.
///
/// Solo actúa en el caso exacto «la pantalla usó la base general»: si el
/// vendedor aplicó un precio personalizado, una promoción, o la variante tiene
/// precio propio, el precio recibido no coincide con la base general y se
/// respeta tal cual. Devuelve `null` cuando no hay que tocar nada.
double? precioDeListaSobreGeneral({
  required double precioRecibido,
  required double baseGeneral,
  required double? cupLista,
}) {
  if (cupLista == null || cupLista <= 0 || !cupLista.isFinite) return null;
  // Tolerancia mínima por los redondeos de la base general.
  if ((precioRecibido - baseGeneral).abs() > 0.005) return null;
  if ((cupLista - precioRecibido).abs() <= 0.005) return null;
  return cupLista;
}
