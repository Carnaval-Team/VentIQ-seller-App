// Fuga de precios entre usuarios medida el 2026-12-17: al entrar con otro
// vendedor se seguían viendo los precios de la lista del TPV anterior, porque
// la caché de la lista es una sola sección de offline data y sobrevivía al
// cambio de sesión.
//
// Regla: la caché pertenece al TPV que la sincronizó; con otro TPV no se aplica.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ventiq_app/models/price_list_cache.dart';
import 'package:ventiq_app/services/price_list_cache_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  PriceListCache cacheDe(int idTpv) => PriceListCache(
    idTpv: idTpv,
    idLista: 11,
    esActiva: true,
    version: 'v1',
    items: const <PriceListItem>[
      PriceListItem(idProducto: 167, usd: 2.5, cup: 2125),
    ],
  );

  test('la caché de otro TPV no se aplica al usuario actual', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{'id_tpv': 32});
    final servicio = PriceListCacheService();
    await servicio.guardarCache(cacheDe(24));

    expect(await servicio.leer(), isNull);
    expect(await servicio.precioDe(167), isNull);
  });

  test('la caché del TPV de la sesión sí se aplica', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{'id_tpv': 24});
    final servicio = PriceListCacheService();
    await servicio.guardarCache(cacheDe(24));

    expect(await servicio.leer(), isNotNull);
    expect((await servicio.precioDe(167))?.cup, 2125);
  });

  test('sin TPV en la sesión no se descarta la caché', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final servicio = PriceListCacheService();
    await servicio.guardarCache(cacheDe(24));

    expect(await servicio.leer(), isNotNull);
  });
}
