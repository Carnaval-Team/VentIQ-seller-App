// Contrato del catálogo de la difusión (`fn_wapi_catalogo_tienda`), sin red.
//
// Cubre: parseo tolerante de la fila (importes/cantidades `null`, promo como
// objeto, desglose de stock), saneo de parámetros y armado de la página con
// `total_count`. No se construye ningún cliente Supabase: todo son funciones
// puras / `fromJson`.

import 'package:flutter_test/flutter_test.dart';

import 'package:ventiq_admin_app/models/wapi_catalogo_producto.dart';
import 'package:ventiq_admin_app/services/wapi_catalogo_service.dart';

Map<String, dynamic> _fila({
  int id = 1,
  Object? precioCup = 120.5,
  Object? precioUsd,
  Object? promoId = 9,
  String promoNombre = 'Rebaja de verano',
  String promoCodigo = 'VERANO',
  String promoTipo = 'porcentaje',
  Object? promoValor = 20,
  Object? promoMinCompra,
  bool promoCualquiera = false,
  Object? promoPrecioCup = 96.4,
  bool promoIncondicional = true,
  Object? cantidad = 5,
  Object? cantidadBase = 27,
  Object? stockTexto = '2 Cajas + 3 Unidades',
  Object? stockDesglose,
  bool stockConocido = true,
  bool tieneStock = true,
  int totalCount = 31,
  String imagen = 'https://cdn/x.png',
  String denominacion = 'Café molido',
}) =>
    <String, dynamic>{
      'id_producto': id,
      'sku': 'SKU-$id',
      'denominacion': denominacion,
      'descripcion': 'Descripción',
      'imagen': imagen,
      'id_categoria': 3,
      'categoria_nombre': 'Bebidas',
      'id_subcategoria': 8,
      'subcategoria_nombre': 'Cafés',
      'presentacion_base': 'Unidad',
      'precio_cup': precioCup,
      'precio_usd': precioUsd,
      'promo_id': promoId,
      'promo_nombre': promoNombre,
      'promo_codigo': promoCodigo,
      'promo_tipo': promoTipo,
      'promo_valor': promoValor,
      'promo_min_compra': promoMinCompra,
      'promo_requiere_medio_pago': promoCualquiera,
      'promo_precio_cup': promoPrecioCup,
      'promo_precio_usd': null,
      'promo_incondicional': promoIncondicional,
      'cantidad': cantidad,
      'cantidad_base': cantidadBase,
      'stock_texto': stockTexto,
      'stock_desglose': stockDesglose,
      'stock_conocido': stockConocido,
      'tiene_stock': tieneStock,
      'total_count': totalCount,
    };

void main() {
  group('WapiCatalogoProducto.fromJson', () {
    test('parsea la fila completa, promo y desglose de stock', () {
      final p = WapiCatalogoProducto.fromJson(_fila(
        stockDesglose: [
          {
            'id_presentacion': 5,
            'nombre': 'Caja',
            'cantidad': 2,
            'factor_rel': 12,
            'es_base': false,
            'nivel': 1,
            'equivalente_base': 24,
          },
          {
            'id_presentacion': 6,
            'nombre': 'Unidad',
            'cantidad': 3,
            'factor_rel': 1,
            'es_base': true,
            'nivel': 0,
            'equivalente_base': 3,
          },
        ],
      ));

      expect(p.idProducto, 1);
      expect(p.sku, 'SKU-1');
      expect(p.denominacion, 'Café molido');
      expect(p.idCategoria, 3);
      expect(p.categoriaNombre, 'Bebidas');
      expect(p.idSubcategoria, 8);
      expect(p.subcategoriaNombre, 'Cafés');
      expect(p.presentacionBase, 'Unidad');
      expect(p.precioCup, 120.5);
      expect(p.precioUsd, isNull);
      expect(p.cantidad, 5);
      expect(p.cantidadBase, 27);
      expect(p.stockTexto, '2 Cajas + 3 Unidades');
      expect(p.stockConocido, isTrue);
      expect(p.tieneStock, isTrue);
      expect(p.totalCount, 31);

      final promo = p.promo;
      expect(promo, isNotNull);
      expect(promo!.id, 9);
      expect(promo.nombre, 'Rebaja de verano');
      expect(promo.codigo, 'VERANO');
      expect(promo.tipo, 'porcentaje');
      expect(promo.valor, 20);
      expect(promo.minCompra, isNull);
      expect(promo.requiereMedioPago, isFalse);
      expect(promo.precioCup, 96.4);
      expect(promo.incondicional, isTrue);
      expect(promo.esDescuento, isTrue);
      expect(promo.aplicaPrecio, isTrue);

      expect(p.stockDesglose, hasLength(2));
      expect(p.stockDesglose.first.nombre, 'Caja');
      expect(p.stockDesglose.first.factorRel, 12);
      expect(p.stockDesglose.first.equivalenteBase, 24);
      expect(p.stockDesglose.last.esBase, isTrue);
    });

    test('tolera filas vacías: no inventa importes ni stock', () {
      final p = WapiCatalogoProducto.fromJson(const <String, dynamic>{});

      expect(p.idProducto, 0);
      expect(p.denominacion, '');
      expect(p.precioCup, isNull);
      expect(p.precioUsd, isNull);
      expect(p.cantidad, isNull);
      expect(p.cantidadBase, isNull);
      expect(p.stockTexto, isNull);
      expect(p.stockDesglose, isEmpty);
      expect(p.stockConocido, isFalse);
      expect(p.tieneStock, isFalse);
      expect(p.totalCount, 0);
      expect(p.promo, isNull);
      expect(p.publicable, isFalse);
      expect(p.precioMostrarCup, isNull);
    });

    test('sin promo_id no hay objeto promo aunque haya columnas sueltas', () {
      final p = WapiCatalogoProducto.fromJson(
        _fila(promoId: null, promoIncondicional: false),
      );
      expect(p.promo, isNull);
      expect(p.precioPromocionCup, isNull);
      expect(p.precioMostrarCup, 120.5);
    });

    test('promo condicionada: etiqueta, pero NO cambia el precio', () {
      final p = WapiCatalogoProducto.fromJson(_fila(
        promoIncondicional: false,
        promoMinCompra: 3,
        promoCualquiera: true,
      ));

      expect(p.promo, isNotNull);
      expect(p.promo!.incondicional, isFalse);
      expect(p.promo!.aplicaPrecio, isFalse);
      expect(p.precioPromocionCup, isNull);
      expect(p.precioMostrarCup, 120.5);
    });

    test('una promo de recargo nunca se aplica como precio', () {
      final p = WapiCatalogoProducto.fromJson(_fila(
        promoTipo: 'recargo_porcentaje',
        promoIncondicional: true,
      ));

      expect(p.promo!.esDescuento, isFalse);
      expect(p.promo!.aplicaPrecio, isFalse);
      expect(p.precioMostrarCup, 120.5);
    });

    test('precio 0 significa «sin precio vigente»: no es publicable', () {
      final p = WapiCatalogoProducto.fromJson(_fila(precioCup: 0));
      expect(p.precioRegularCup, isNull);
      expect(p.publicable, isFalse);
    });

    test('sin imagen no es publicable aunque tenga precio', () {
      final p = WapiCatalogoProducto.fromJson(_fila(imagen: ''));
      expect(p.publicable, isFalse);
    });

    test('stock desconocido no cuenta como disponible', () {
      final p = WapiCatalogoProducto.fromJson(_fila(
        stockConocido: false,
        tieneStock: false,
        stockTexto: null,
        cantidadBase: null,
      ));
      expect(p.stockConocido, isFalse);
      expect(p.tieneStock, isFalse);
      expect(p.disponible, isFalse);
    });

    test('stock_conocido con cantidad 0 es agotado, no desconocido', () {
      final p = WapiCatalogoProducto.fromJson(_fila(
        stockConocido: true,
        tieneStock: false,
        cantidad: 0,
        cantidadBase: 0,
        stockTexto: 'Agotado',
      ));
      expect(p.stockConocido, isTrue);
      expect(p.disponible, isFalse);
      expect(p.stockTexto, 'Agotado');
    });
  });

  group('WapiCatalogoPromo', () {
    test('etiqueta usa el nombre y cae al código y al valor', () {
      expect(
        WapiCatalogoPromo.fromJson(
          const {'promo_id': 1, 'promo_nombre': 'Semana del café'},
        ).etiqueta,
        'Semana del café',
      );
      expect(
        WapiCatalogoPromo.fromJson(
          const {'promo_id': 1, 'promo_codigo': 'CAFE'},
        ).etiqueta,
        'CAFE',
      );
      expect(
        WapiCatalogoPromo.fromJson(
          const {'promo_id': 1, 'promo_tipo': 'porcentaje', 'promo_valor': 15},
        ).etiqueta,
        '-15%',
      );
      expect(
        WapiCatalogoPromo.fromJson(
          const {'promo_id': 1, 'promo_tipo': 'monto', 'promo_valor': 25},
        ).etiqueta,
        '-\$25.00',
      );
      expect(
        WapiCatalogoPromo.fromJson(const {'promo_id': 1}).etiqueta,
        'Promo',
      );
    });
  });

  group('construirParamsCatalogo', () {
    test('manda los diez parámetros del contrato', () {
      final params = construirParamsCatalogo(
        idTienda: 42,
        idAlmacen: 7,
        idUbicacion: 12,
        busqueda: '  café  ',
        idCategoria: 3,
        soloDisponibles: true,
        soloConImagen: true,
        limite: 20,
        offset: 40,
      );

      expect(params.keys.toSet(), {
        'p_id_tienda',
        'p_id_almacen',
        'p_id_ubicacion',
        'p_ids',
        'p_busqueda',
        'p_id_categoria',
        'p_solo_disponibles',
        'p_solo_con_imagen',
        'p_limite',
        'p_offset',
      });
      expect(params['p_id_tienda'], 42);
      expect(params['p_id_almacen'], 7);
      expect(params['p_id_ubicacion'], 12);
      expect(params['p_ids'], isNull);
      expect(params['p_busqueda'], 'café');
      expect(params['p_id_categoria'], 3);
      expect(params['p_solo_disponibles'], isTrue);
      expect(params['p_solo_con_imagen'], isTrue);
      expect(params['p_limite'], 20);
      expect(params['p_offset'], 40);
    });

    test('alcance null = toda la tienda y búsqueda vacía = null', () {
      final params = construirParamsCatalogo(
        idTienda: 42,
        busqueda: '   ',
        limite: 20,
      );
      expect(params['p_id_almacen'], isNull);
      expect(params['p_id_ubicacion'], isNull);
      expect(params['p_busqueda'], isNull);
      expect(params['p_solo_disponibles'], isFalse);
      expect(params['p_solo_con_imagen'], isFalse);
    });

    test('sanea límite a [1..200] y offset no negativo', () {
      expect(
        construirParamsCatalogo(idTienda: 1, limite: 0)['p_limite'],
        1,
      );
      expect(
        construirParamsCatalogo(idTienda: 1, limite: -5)['p_limite'],
        1,
      );
      expect(
        construirParamsCatalogo(idTienda: 1, limite: 999)['p_limite'],
        kWapiCatalogoLimiteMax,
      );
      expect(
        construirParamsCatalogo(idTienda: 1, offset: -3)['p_offset'],
        0,
      );
    });

    test('ids vacío se interpreta como modo listado, no como modo ids', () {
      expect(
        construirParamsCatalogo(idTienda: 1, ids: const [])['p_ids'],
        isNull,
      );
      expect(
        construirParamsCatalogo(idTienda: 1, ids: const [4, 5])['p_ids'],
        [4, 5],
      );
    });
  });

  group('parsearRespuesta / total_count', () {
    test('lista vacía = página vacía sin total inventado', () {
      final r = WapiCatalogoService.parsearRespuesta(const []);
      expect(r.items, isEmpty);
      expect(r.totalCount, 0);
      expect(r.vacio, isTrue);
    });

    test('toma total_count de la fila (no el tamaño de la página)', () {
      final r = WapiCatalogoService.parsearRespuesta([
        _fila(id: 1, totalCount: 27),
        _fila(id: 2, totalCount: 27),
      ]);
      expect(r.items, hasLength(2));
      expect(r.totalCount, 27);
    });

    test('sin total_count el total es el de las filas recibidas', () {
      final fila = _fila(id: 1)..remove('total_count');
      final r = WapiCatalogoService.parsearRespuesta([fila, _fila(id: 2)..remove('total_count')]);
      expect(r.totalCount, 2);
    });

    test('modo ids: total_count es el de filas devueltas', () {
      final r = WapiCatalogoService.parsearRespuesta([
        _fila(id: 10, totalCount: 1),
      ]);
      expect(r.totalCount, 1);
      expect(r.items.single.idProducto, 10);
    });

    test('una respuesta que no es lista no se inventa como página', () {
      final r = WapiCatalogoService.parsearRespuesta({'error': 'x'});
      expect(r.items, isEmpty);
      expect(r.totalCount, 0);
    });

    test('el total nunca queda por debajo de las filas recibidas', () {
      final r = WapiCatalogoService.parsearRespuesta([
        _fila(id: 1, totalCount: 0),
        _fila(id: 2, totalCount: 0),
      ]);
      expect(r.totalCount, 2);
    });
  });

  group('paginación de resolverIds', () {
    test('el límite de cada página respeta el máximo de la RPC', () {
      expect(wapiLimitePagina(0), 1);
      expect(wapiLimitePagina(50), 50);
      expect(wapiLimitePagina(kWapiCatalogoLimiteMax), kWapiCatalogoLimiteMax);
      expect(wapiLimitePagina(301), kWapiCatalogoLimiteMax);
    });

    test('los topes D9 no cambian el contrato de la RPC', () {
      // 300 es el bloqueo y 150 el aviso; `resolverIds` pide uno más que el
      // tope para poder distinguir "justo en el límite" de "se pasa".
      expect(kAvisoProductosDifusion, 150);
      expect(kMaxProductosDifusion, 300);
      expect(wapiLimitePagina(kMaxProductosDifusion + 1),
          kWapiCatalogoLimiteMax);
    });
  });

  group('formato', () {
    test('importes con dos decimales', () {
      expect(wapiFormatoImporte(10), '10.00');
      expect(wapiFormatoImporte(96.4), '96.40');
    });

    test('cantidades sin ceros de cola', () {
      expect(wapiFormatoCantidad(2), '2');
      expect(wapiFormatoCantidad(2.5), '2.5');
      expect(wapiFormatoCantidad(0.125), '0.125');
      expect(wapiFormatoCantidad(double.nan), '—');
    });
  });
}
