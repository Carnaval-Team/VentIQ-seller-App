// F4.3 del plan de listas de precios por TPV (§4.3, decisiones D11 y D21).
//
// Cubre los tres escenarios del plan:
//  - T10: offline con caché fresca → se vende y se cobra el CUP de la lista
//    (el que calculó el servidor, sin recalcular con la tasa local).
//  - T11: offline sin caché o con la versión caducada → bloqueado con el aviso
//    «Sincroniza la lista de precios».
//  - T12: lista inactiva (D19) o TPV sin lista → sin bloqueo, precio general.
//
// Además fija el contrato del sync: `SyncModule.priceList` existe, va en las
// bajadas obligatorias y se guarda con `PriceListCacheService`.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_app/models/price_list_cache.dart';
import 'package:ventiq_app/models/product.dart';
import 'package:ventiq_app/services/auto_sync_service.dart';
import 'package:ventiq_app/services/device_offline_prep_service.dart';
import 'package:ventiq_app/services/price_list_sale_guard.dart';
import 'package:ventiq_app/utils/precio_efectivo.dart';

/// Producto P1 del §7 del plan: general 5 USD / 2000 CUP.
Product productoP1() => Product.fromJson(<String, dynamic>{
  'id': 11151,
  'denominacion': 'P1',
  'precio': 2000,
  'precio_venta_usd': 5,
});

/// Caché de la lista L del TPV 2: P1 a 4 USD / 1600 CUP.
PriceListCache cacheListaActiva({
  String version = 'v-lista-1',
  int idTpv = 2,
  int idLista = 7,
  bool esActiva = true,
}) => PriceListCache(
  idLista: idLista,
  idTpv: idTpv,
  idTienda: 42,
  nombre: 'TPV mostrador',
  esActiva: esActiva,
  tasa: 400,
  metodoRedondeo: 'NO_REDONDEAR',
  version: version,
  fecha: DateTime(2026, 12, 10),
  items: const <PriceListItem>[
    PriceListItem(idProducto: 11151, usd: 4, cup: 1600),
  ],
);

/// Guard con dependencias inyectadas: ni SQLite ni Supabase en las pruebas.
PriceListSaleGuard guard(
  PriceListCache? cache, {
  int? idTpv = 2,
  bool sinConexion = true,
  void Function()? alLeerCache,
}) {
  return PriceListSaleGuard(
    leerIdTpv: () async => idTpv,
    leerCache: () async {
      alLeerCache?.call();
      return cache;
    },
    sinConexion: () async => sinConexion,
  );
}

void main() {
  group('T10 · offline con caché fresca cobra el precio de la lista', () {
    test('la venta no se bloquea', () async {
      final decision = await guard(
        cacheListaActiva(),
        sinConexion: true,
      ).decidir();

      expect(decision.bloqueado, isFalse, reason: '${decision.detalle}');
      expect(decision.permiteVenta, isTrue);
      expect(decision.motivo, MotivoBloqueoListaPrecios.ninguno);
    });

    test('el producto toma el CUP de la caché y la línea cobra ese CUP', () {
      final cache = cacheListaActiva();
      final producto = aplicarListaAProducto(productoP1(), cache);

      expect(producto.origenPrecio, 'lista');
      expect(producto.idLista, 7);
      expect(producto.precio, 1600);
      expect(producto.precioUsd, 4);
      expect(producto.precioGeneralCup, 2000, reason: 'general de referencia');
      expect(producto.precioGeneralUsd, 5);
      expect(producto.sinTasaCup, isFalse);

      final linea = resolverPrecioLinea(
        baseLista: producto.precioCup,
        baseGeneral: producto.precioGeneralCup,
        origenBase: producto.origenPrecio,
      );
      expect(linea.precioUnitario, 1600);
      expect(linea.origen, 'lista');
      // El ahorro de línea se mide contra la base que se cobra (la de la
      // lista): no hay descuento adicional. La diferencia contra el general
      // (400 CUP) es referencia, no un ahorro cobrado.
      expect(linea.ahorro, 0);
    });

    test('D21: el CUP no se recalcula con una tasa local distinta', () {
      // La caché dice tasa 400 (1600 CUP = 4 USD × 400). Aunque el dispositivo
      // tuviera otra tasa local (500), el sync manda y se cobra 1600.
      final cache = cacheListaActiva();
      final producto = aplicarListaAProducto(productoP1(), cache);

      expect(cache.tasa, 400);
      expect(producto.precio, 1600);
      expect(producto.precio, isNot(4 * 500));
    });

    test('sigue permitido con la versión que la propia caché conoce', () async {
      final cache = cacheListaActiva();
      final decision = await guard(cache).decidir(
        idListaEsperada: 7,
        versionEsperada: cache.version,
      );

      expect(decision.bloqueado, isFalse, reason: '${decision.detalle}');
    });
  });

  group('T11 · offline sin caché o caducada bloquea con el aviso', () {
    test('sin caché y sin conexión → bloqueado', () async {
      final decision = await guard(
        null,
        sinConexion: true,
      ).decidir();

      expect(decision.bloqueado, isTrue);
      expect(decision.motivo, MotivoBloqueoListaPrecios.sinCache);
      expect(decision.mensaje, mensajeSincronizaListaPrecios);
      expect(decision.detalle, contains('Sin conexión'));
    });

    test('sin caché con conexión también bloquea: hay lista que bajar', () async {
      final decision = await guard(null, sinConexion: false).decidir();

      expect(decision.bloqueado, isTrue);
      expect(decision.motivo, MotivoBloqueoListaPrecios.sinCache);
    });

    test('version distinta de la última conocida → bloqueado', () async {
      final decision = await guard(
        cacheListaActiva(version: 'v-lista-1'),
      ).decidir(versionEsperada: 'v-lista-2');

      expect(decision.bloqueado, isTrue);
      expect(decision.motivo, MotivoBloqueoListaPrecios.versionCaducada);
      expect(decision.mensaje, mensajeSincronizaListaPrecios);
    });

    test('caché de otra lista → bloqueado', () async {
      final decision = await guard(
        cacheListaActiva(idLista: 7),
      ).decidir(idListaEsperada: 9);

      expect(decision.bloqueado, isTrue);
      expect(decision.motivo, MotivoBloqueoListaPrecios.otraLista);
    });

    test('caché de otro TPV → bloqueado (precios de la lista equivocada)', () async {
      final decision = await guard(
        cacheListaActiva(idTpv: 3),
        idTpv: 2,
      ).decidir();

      expect(decision.bloqueado, isTrue);
      expect(decision.motivo, MotivoBloqueoListaPrecios.cacheDeOtroTpv);
    });

    test('exigir() lanza con el texto exacto del aviso', () async {
      final saleGuard = guard(null);

      await expectLater(
        saleGuard.exigir(),
        throwsA(
          isA<PriceListSaleBlockedException>().having(
            (e) => e.toString(),
            'toString',
            mensajeSincronizaListaPrecios,
          ),
        ),
      );
    });

    test('la comprobación no consulta la red ni la caché sin TPV', () async {
      var lecturaCache = 0;
      final sinTpv = PriceListSaleGuard(
        leerIdTpv: () async => null,
        leerCache: () async {
          lecturaCache++;
          return null;
        },
        sinConexion: () async => true,
      );

      final decision = await sinTpv.decidir();

      expect(lecturaCache, 0, reason: 'sin TPV no hay lista que validar');
      expect(decision.bloqueado, isFalse);
    });
  });

  group('T12 · lista inactiva (D19) y TPV sin lista no bloquean', () {
    test('lista inactiva → sin bloqueo', () async {
      final cache = cacheListaActiva(esActiva: false);
      final decision = await guard(cache).decidir();

      expect(decision.bloqueado, isFalse, reason: '${decision.detalle}');
      expect(decision.motivo, MotivoBloqueoListaPrecios.ninguno);
    });

    test('lista inactiva → precio general, no el de la lista', () {
      final cache = cacheListaActiva(esActiva: false);
      final producto = aplicarListaAProducto(productoP1(), cache);

      expect(producto.origenPrecio, 'general');
      expect(producto.precio, 2000);
      expect(producto.idLista, isNull);

      final linea = resolverPrecioLinea(
        baseLista: producto.precioCup,
        baseGeneral: producto.precioGeneralCup,
      );
      expect(linea.precioUnitario, 2000);
      expect(linea.ahorro, 0);
    });

    test('TPV sin lista → sin bloqueo y precio general', () async {
      final sinLista = PriceListCache(
        idLista: null,
        idTpv: 2,
        esActiva: false,
        version: null,
        items: const <PriceListItem>[],
      );

      final decision = await guard(sinLista).decidir();
      expect(decision.bloqueado, isFalse, reason: '${decision.detalle}');

      final producto = aplicarListaAProducto(productoP1(), sinLista);
      expect(producto.origenPrecio, 'general');
      expect(producto.precio, 2000);
    });
  });

  group('sync de la lista (F4.3)', () {
    test('priceList es una bajada obligatoria y está en el enum', () {
      expect(SyncModule.values, contains(SyncModule.priceList));
      expect(SyncModuleCatalog.all, SyncModule.values.toSet());
      expect(SyncModuleCatalog.downloads, contains(SyncModule.priceList));
      expect(SyncModule.priceList.isDownload, isTrue);
      expect(
        SyncModuleCatalog.offlineReadinessRequired,
        contains(SyncModule.priceList),
        reason: 'sin su caché el TPV bloquea la venta (D11)',
      );
      expect(SyncModule.priceList.label, contains('Lista de precios'));
    });

    test('la preparación offline del dispositivo la baja siempre', () {
      expect(
        DeviceOfflinePrepService.prepModules,
        contains(SyncModule.priceList),
      );
    });

    test('la pasada automática y la de reconexión la incluyen', () {
      final servicio =
          File('lib/services/auto_sync_service.dart').readAsStringSync();

      for (final firma in [
        'Future<Set<SyncModule>> _modulesForAutoSyncPass()',
        'Future<Set<SyncModule>> _modulesForReconnectPass()',
      ]) {
        final inicio = servicio.indexOf(firma);
        expect(inicio, isNonNegative, reason: firma);
        final cuerpo = servicio.substring(inicio, inicio + 1200);
        expect(cuerpo, contains('SyncModule.priceList'), reason: firma);
      }
    });

    test('el pipeline la baja antes que los productos', () {
      final servicio =
          File('lib/services/auto_sync_service.dart').readAsStringSync();
      final inicio = servicio.indexOf('const pipelineOrder = [');
      expect(inicio, isNonNegative);
      final pipeline = servicio.substring(
        inicio,
        servicio.indexOf('];', inicio),
      );

      final lista = pipeline.indexOf('SyncModule.priceList');
      expect(lista, isNonNegative);
      expect(
        lista,
        lessThan(pipeline.indexOf('SyncModule.products')),
        reason: 'el merge de productos aplica el precio de lista desde la caché',
      );
    });

    test('guarda la respuesta de fn_lista_precio_tpv en la caché', () {
      final servicio =
          File('lib/services/auto_sync_service.dart').readAsStringSync();
      final inicio = servicio.indexOf('Future<Map<String, dynamic>> _syncPriceList(');
      expect(inicio, isNonNegative);

      final fin = servicio.indexOf('\n  Future<', inicio + 10);
      final cuerpo = servicio.substring(inicio, fin < 0 ? null : fin);

      expect(cuerpo, contains('fn_lista_precio_tpv'));
      expect(cuerpo, contains("params: {'p_id_tpv': idTpv}"));
      expect(cuerpo, contains('PriceListCacheService().guardar(payload)'));
    });

    test('el bloqueo de venta vive en el alta del carrito, no en un widget', () {
      final order = File('lib/services/order_service.dart').readAsStringSync();
      final inicio = order.indexOf('Future<void> addItemToCurrentOrder(');
      expect(inicio, isNonNegative);

      final siguiente = order.indexOf('\n  Future<', inicio + 10);
      final cuerpo = order.substring(inicio, siguiente < 0 ? null : siguiente);
      expect(cuerpo, contains('PriceListSaleGuard('));
      expect(
        cuerpo,
        contains('sincronizar: AutoSyncService().refrescarListaPrecios'),
      );
      expect(cuerpo, contains('.exigir()'));
    });
  });

  // D11 en la práctica: con red no se bloquea a la primera. Si la caché falta o
  // es de otro TPV, el guard pide **una** sincronización y vuelve a decidir.
  group('el guard se auto-sincroniza si hay red', () {
    test('online sin caché: sincroniza una vez y permite vender', () async {
      var sincronizaciones = 0;
      PriceListCache? cache;
      final guard = PriceListSaleGuard(
        leerIdTpv: () async => 2,
        leerCache: () async => cache,
        sinConexion: () async => false,
        sincronizar: () async {
          sincronizaciones++;
          cache = cacheListaActiva();
          return true;
        },
      );

      final decision = await guard.decidir();

      expect(sincronizaciones, 1);
      expect(decision.permiteVenta, isTrue);
      expect(decision.detalle, contains('sincronizada'));
    });

    test('online y la sincronización no arregla la caché: sigue bloqueado',
        () async {
      var sincronizaciones = 0;
      final guard = PriceListSaleGuard(
        leerIdTpv: () async => 2,
        leerCache: () async => null,
        sinConexion: () async => false,
        sincronizar: () async {
          sincronizaciones++;
          return false;
        },
      );

      await expectLater(
        guard.exigir(),
        throwsA(isA<PriceListSaleBlockedException>()),
      );
      expect(sincronizaciones, 1);
    });

    test('offline sin caché no intenta sincronizar', () async {
      var sincronizaciones = 0;
      final guard = PriceListSaleGuard(
        leerIdTpv: () async => 2,
        leerCache: () async => null,
        sinConexion: () async => true,
        sincronizar: () async {
          sincronizaciones++;
          return true;
        },
      );

      final decision = await guard.decidir();

      expect(decision.bloqueado, isTrue);
      expect(sincronizaciones, 0, reason: 'sin red no se puede sincronizar');
    });

    test('sin sincronizador inyectado se comporta como antes', () async {
      final guard = PriceListSaleGuard(
        leerIdTpv: () async => 2,
        leerCache: () async => null,
        sinConexion: () async => false,
      );

      final decision = await guard.decidir();

      expect(decision.bloqueado, isTrue);
    });
  });

  // Caso real medido en newa (2026-12-12): el catálogo se cacheó antes de que el
  // TPV sincronizara la lista, la ficha ya mostraba 6 160 y la venta cobró 6 789
  // (el general). El alta del carrito ahora corrige ese caso exacto.
  group('el alta del carrito no cobra el general si hay lista', () {
    test('precio general en la pantalla + lista en la caché → cobra la lista', () {
      expect(
        precioDeListaSobreGeneral(
          precioRecibido: 6789,
          baseGeneral: 6789,
          cupLista: 6160,
        ),
        6160,
      );
    });

    test('no toca promociones ni precios personalizados', () {
      expect(
        precioDeListaSobreGeneral(
          precioRecibido: 5000,
          baseGeneral: 6789,
          cupLista: 6160,
        ),
        isNull,
        reason: 'la pantalla aplicó un descuento; se respeta',
      );
      expect(
        precioDeListaSobreGeneral(
          precioRecibido: 7000,
          baseGeneral: 6789,
          cupLista: 6160,
        ),
        isNull,
        reason: 'precio personalizado por encima del general',
      );
    });

    test('si ya trae el de la lista, o el producto no está, no hace nada', () {
      expect(
        precioDeListaSobreGeneral(
          precioRecibido: 6160,
          baseGeneral: 6789,
          cupLista: 6160,
        ),
        isNull,
      );
      expect(
        precioDeListaSobreGeneral(
          precioRecibido: 6789,
          baseGeneral: 6789,
          cupLista: null,
        ),
        isNull,
      );
    });
  });
}
