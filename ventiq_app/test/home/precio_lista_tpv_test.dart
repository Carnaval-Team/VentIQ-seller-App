// F4.2 · Listas de precios por TPV (casos T2–T7, T13 y T16 del plan).
//
// El CUP siempre llega calculado del servidor (D2/D21): aquí solo se replican
// los pasos 4–8 del §2 del plan (base × factor, promoción sobre la base de
// lista, oferta de precio fijo y «se cobra la que más ahorra»).
import 'package:flutter_test/flutter_test.dart';

import 'package:ventiq_app/models/price_list_cache.dart';
import 'package:ventiq_app/models/product.dart';
import 'package:ventiq_app/money/detalle_moneda.dart';
import 'package:ventiq_app/utils/precio_efectivo.dart';
import 'package:ventiq_app/utils/promotion_rules.dart';

/// Promoción porcentual del 10 % con un `precio_base` viejo calculado contra el
/// precio general (5). Es exactamente el caso T5.
Map<String, dynamic> promocionDiezPorCiento({double precioBaseViejo = 5}) => {
  'id_tipo_promocion': 1,
  'valor_descuento': 10,
  'precio_base': precioBaseViejo,
  'tipo_promocion_nombre': 'Descuento porcentual',
};

Map<String, dynamic> recargoPorcentual(double valor) => {
  'id_tipo_promocion': 9,
  'valor_descuento': valor,
  'tipo_promocion_nombre': 'Recargo porcentual',
};

/// Carga de `fn_lista_precio_tpv` del §7 del plan: tienda con tasa 400,
/// `NO_REDONDEAR`, P1 a 4 USD / 1600 CUP en la lista.
PriceListCache cacheP1({bool esActiva = true, bool conTasa = true}) {
  return PriceListCache.fromRpc(<String, dynamic>{
    'success': true,
    'version': 'v1',
    'id_tpv': 2,
    'id_tienda': 42,
    'id_lista': 7,
    'nombre': 'TPV mostrador',
    'es_activa': esActiva,
    'tasa': conTasa ? 400 : null,
    'metodo_redondeo': 'NO_REDONDEAR',
    'items': [
      {'id_producto': 11151, 'usd': 4.0, 'cup': conTasa ? 1600.0 : null},
      {'id_producto': 11152, 'usd': 1.0, 'cup': conTasa ? 400.0 : null},
    ],
  });
}

/// Producto general P1: 5 USD / 2000 CUP.
Product productoGeneralP1() => Product(
  id: 11151,
  denominacion: 'Producto 1',
  precio: 2000,
  precioUsd: 5,
  precioGeneralCup: 2000,
  precioGeneralUsd: 5,
  cantidad: 10,
  esRefrigerado: false,
  esFragil: false,
  esPeligroso: false,
  esVendible: true,
  esComprable: true,
  esInventariable: true,
  esPorLotes: false,
  esElaborado: false,
  esServicio: false,
  categoria: 'Bebidas',
);

void main() {
  group('T2/T5 · promoción sobre la base de lista', () {
    test('10 % sobre 4 USD cobra 3,60 (dos decimales, sin redondear a 4)', () {
      final linea = resolverPrecioLinea(
        baseLista: 4,
        baseGeneral: 5,
        promocion: promocionDiezPorCiento(),
        origenBase: 'lista',
      );
      expect(linea.precioUnitario, 3.60);
      expect(linea.origen, 'lista');
      expect(linea.ganoOferta, isFalse);
      expect(linea.ahorro, 0.40);
    });

    test('el precio_base viejo de la promoción no se come la lista (T5)', () {
      // La RPC guarda precio_base = 5 (general); la base de la línea es 4.
      final base = PromotionRules.resolveBasePrice(
        unitPrice: 4,
        basePrice: 4,
        promotion: promocionDiezPorCiento(precioBaseViejo: 5),
      );
      expect(base, 4);

      final linea = resolverPrecioLinea(
        baseLista: 4,
        baseGeneral: 5,
        promocion: promocionDiezPorCiento(precioBaseViejo: 5),
      );
      expect(linea.precioUnitario, 3.60);
      expect(linea.precioConPromocion, 3.60);
    });

    test('sin lista la base general es la que se cobra', () {
      final linea = resolverPrecioLinea(
        baseLista: null,
        baseGeneral: 5,
        promocion: promocionDiezPorCiento(),
      );
      expect(linea.precioUnitario, 4.50);
      expect(linea.origen, 'general');
    });
  });

  group('T3 · oferta de precio fijo', () {
    test('3,50 gana a la promoción de 3,60 y se marca cuál ganó', () {
      final linea = resolverPrecioLinea(
        baseLista: 4,
        baseGeneral: 5,
        promocion: promocionDiezPorCiento(),
        ofertaFija: 3.50,
        origenBase: 'lista',
      );
      expect(linea.precioUnitario, 3.50);
      expect(linea.ganoOferta, isTrue);
      expect(linea.precioOfertaFija, 3.50);
      expect(linea.ahorro, 0.50);
    });

    test('una oferta peor que la promoción no se aplica', () {
      final linea = resolverPrecioLinea(
        baseLista: 4,
        baseGeneral: 5,
        promocion: promocionDiezPorCiento(),
        ofertaFija: 3.90,
      );
      expect(linea.precioUnitario, 3.60);
      expect(linea.ganoOferta, isFalse);
    });
  });

  group('T4 · recargos sobre la base de lista', () {
    test('recargo del 5 % sobre 4 = 4,20', () {
      final linea = resolverPrecioLinea(baseLista: 4, baseGeneral: 5, recargo: 5);
      expect(linea.precioUnitario, 4.20);
      expect(linea.ahorro, 0);
    });

    test('promoción de recargo porcentual (tipo 9) también parte de la lista',
        () {
      final linea = resolverPrecioLinea(
        baseLista: 4,
        baseGeneral: 5,
        promocion: recargoPorcentual(5),
      );
      expect(linea.precioUnitario, 4.20);
      expect(linea.origen, 'lista');
    });
  });

  group('T7 · presentaciones', () {
    test('caja ×12: 1 USD de lista -> 12 USD (4800 CUP con tasa 400)', () {
      final producto = aplicarListaAProducto(
        productoGeneralP1().copiar(precio: 400, precioUsd: 1),
        cacheP1(),
      );
      expect(producto.precioCup, 1600);
      // 1 USD de lista × 12 = 12 USD; 12 × 400 = 4800 CUP.
      final linea = resolverPrecioLinea(
        baseLista: 400,
        baseGeneral: 500,
        factor: 12,
        origenBase: 'lista',
      );
      expect(linea.precioUnitario, 4800);
      expect(linea.precioBase, 4800);
    });
  });

  group('T6 · precio personalizado (D23)', () {
    test('parte de la lista y «Restablecer» vuelve a ella', () {
      final producto = aplicarListaAProducto(productoGeneralP1(), cacheP1());
      final base = producto.precio; // 1600 CUP (lista)
      expect(base, 1600);

      final rebajado = ajustarPrecioPersonalizado(
        base: base,
        tipo: ajusteDisminuirPorcentaje,
        valor: 10,
      );
      // -10 % de 1600 = 1440.
      expect(rebajado, 1440);

      final restablecido = ajustarPrecioPersonalizado(
        base: base,
        tipo: ajusteRestablecer,
      );
      expect(restablecido, base);
      // El «original» que se registra es el de lista, no el general.
      expect(restablecido, isNot(2000));
    });
  });

  group('T13 · sin tasa USD→CUP (D15)', () {
    test('el CUP queda bloqueado y el USD se puede vender', () {
      final producto = aplicarListaAProducto(
        productoGeneralP1(),
        cacheP1(conTasa: false),
      );
      expect(producto.origenPrecio, 'lista');
      expect(producto.sinTasaCup, isTrue);
      expect(producto.precioCup, isNull);
      expect(producto.precio, 0);
      expect(producto.precioUsd, 4);

      // CUP: sin precio configurado -> no se vende.
      expect(
        DetalleMoneda.precioConfigurado(
          moneda: 'CUP',
          precioCup: producto.precio,
          precioUsd: producto.precioUsd,
          origenUsd: producto.origenPrecioUsd,
          factor: 1,
          esVariante: false,
        ),
        isNull,
      );
      // USD: sí.
      expect(
        DetalleMoneda.precioConfigurado(
          moneda: 'USD',
          precioCup: producto.precio,
          precioUsd: producto.precioUsd,
          origenUsd: producto.origenPrecioUsd,
          factor: 1,
          esVariante: false,
        ),
        '4.00',
      );
    });

    test('el mensaje es el del plan', () {
      expect(mensajeSinTasaCup, 'La tienda no tiene tasa USD→CUP vigente');
    });
  });

  group('T16 · paridad con los pasos 4–8 del §2', () {
    test('P1 en tpv1: lista 4 USD / 1600 CUP frente a general 5 / 2000', () {
      final producto = aplicarListaAProducto(productoGeneralP1(), cacheP1());
      expect(producto.origenPrecio, 'lista');
      expect(producto.idLista, 7);
      expect(producto.tasaLista, 400);
      expect(producto.metodoRedondeoLista, 'NO_REDONDEAR');
      expect(producto.precio, 1600);
      expect(producto.precioUsd, 4);
      // El general queda como referencia, no se cobra.
      expect(producto.precioGeneralCup, 2000);
      expect(producto.precioGeneralUsd, 5);
    });

    test('promoción vs oferta fija, ambos en CUP del servidor', () {
      // Base lista 4 USD -> 1600 CUP; 10 % -> 1440; oferta fija 3,5 USD ->
      // 1400 CUP. Gana la oferta.
      final linea = resolverPrecioLinea(
        baseLista: 1600,
        baseGeneral: 2000,
        promocion: promocionDiezPorCiento(),
        ofertaFija: 1400,
        origenBase: 'lista',
      );
      expect(linea.precioUnitario, 1400);
      expect(linea.ganoOferta, isTrue);
      expect(linea.ahorro, 200);
    });

    test('sin promoción ni oferta se cobra la base de la lista', () {
      final linea = resolverPrecioLinea(baseLista: 1600, baseGeneral: 2000);
      expect(linea.precioUnitario, 1600);
      expect(linea.origen, 'lista');
    });
  });

  group('lista inactiva o producto fuera de la lista (D19)', () {
    test('lista inactiva = precio general, sin bloqueo', () {
      final producto = aplicarListaAProducto(
        productoGeneralP1(),
        cacheP1(esActiva: false),
      );
      expect(producto.origenPrecio, 'general');
      expect(producto.precio, 2000);
      expect(producto.sinTasaCup, isFalse);
    });

    test('producto que no está en la lista usa el general', () {
      // La lista existe pero P1 no está en ella (solo el 11152).
      final fuera = aplicarListaAProducto(
        productoGeneralP1(),
        PriceListCache.fromRpc({
          'id_lista': 7,
          'es_activa': true,
          'tasa': 400,
          'items': [
            {'id_producto': 11152, 'usd': 1.0, 'cup': 400.0},
          ],
        }),
      );
      expect(fuera.origenPrecio, 'general');
      expect(fuera.precio, 2000);
      expect(fuera.idLista, isNull);
    });
  });

  group('variantes (D3b)', () {
    test('la variante con precio propio conserva el general; la otra hereda',
        () {
      final producto = productoGeneralP1().copiar(
        variantes: [
          ProductVariant(
            id: 1,
            nombre: 'S',
            precio: 2400,
            precioUsd: 6,
            cantidad: 3,
            precioGeneralCup: 2400,
            precioGeneralUsd: 6,
            tienePrecioPropio: true,
          ),
          ProductVariant(
            id: 2,
            nombre: 'M',
            precio: 2000,
            precioUsd: 5,
            cantidad: 3,
            precioGeneralCup: 2000,
            precioGeneralUsd: 5,
          ),
        ],
      );
      final resuelto = aplicarListaAProducto(producto, cacheP1());
      final s = resuelto.variantes.firstWhere((v) => v.nombre == 'S');
      final m = resuelto.variantes.firstWhere((v) => v.nombre == 'M');
      expect(s.precio, 2400);
      expect(s.origenPrecio, 'general');
      expect(m.precio, 1600);
      expect(m.origenPrecio, 'lista');
      expect(m.precioGeneralCup, 2000);
    });
  });

  group('serialización tolerante', () {
    test('un JSON viejo no trae los campos y no rompe', () {
      final producto = Product.fromJson(<String, dynamic>{
        'id': 1,
        'denominacion': 'Viejo',
        'precio': 10,
      });
      expect(producto.origenPrecio, isNull);
      expect(producto.precioCup, isNull);
      expect(producto.precioGeneralCup, isNull);
      expect(producto.idLista, isNull);
      expect(producto.sinTasaCup, isFalse);
    });

    test('roundtrip del producto con lista', () {
      final producto = aplicarListaAProducto(productoGeneralP1(), cacheP1());
      final copia = Product.fromJson(producto.toJson());
      expect(copia.precio, 1600);
      expect(copia.precioCup, 1600);
      expect(copia.precioGeneralCup, 2000);
      expect(copia.origenPrecio, 'lista');
      expect(copia.idLista, 7);
      expect(copia.tasaLista, 400);
    });

    test('roundtrip de la carga de la lista', () {
      final cache = cacheP1();
      expect(cache.tieneListaActiva, isTrue);
      expect(cache.itemDe(11151)?.cup, 1600);
      final copia = PriceListCache.fromJson(cache.toJson());
      expect(copia.idLista, 7);
      expect(copia.version, 'v1');
      expect(copia.items, hasLength(2));
      expect(copia.itemDe(11152)?.usd, 1);
    });
  });
}
