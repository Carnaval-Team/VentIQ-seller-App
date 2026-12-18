import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_app/config/net_policy.dart';
import 'package:ventiq_app/services/data_saver_service.dart';

/// La puerta única de las fotos: ahorro activo, red lenta o sin red ⇒ no se
/// descarga nada. Es la regla que evita que una lista de 30 productos baje 30
/// fotos en 2G.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    NetPolicy.instance.actualizarDesdeEnlace(<ConnectivityResult>[
      ConnectivityResult.wifi,
    ]);
    NetPolicy.instance.reiniciar();
    DataSaverService.reiniciarParaPruebas(ahorro: false);
  });

  void clasificarComo2g() {
    for (int i = 0; i < 3; i++) {
      NetPolicy.instance.registrarMedicion(
        ttfb: const Duration(milliseconds: 1500),
        total: const Duration(seconds: 3),
        bytesIn: 3000,
      );
    }
    expect(NetPolicy.instance.claseActual, ClaseRed.movil2g);
  }

  test('sin ahorro y con red buena, las fotos están permitidas', () {
    expect(DataSaverService.permiteImagenesSync, isTrue);
  });

  test('con el ahorro activo no se descarga ninguna foto', () {
    DataSaverService.reiniciarParaPruebas(ahorro: true);
    expect(DataSaverService.permiteImagenesSync, isFalse);
  });

  test('en 2G no se descargan fotos aunque el ahorro esté apagado', () {
    clasificarComo2g();
    expect(DataSaverService.ahorroActivoSync, isFalse);
    expect(DataSaverService.permiteImagenesSync, isFalse);
  });

  test('sin red tampoco', () {
    NetPolicy.instance.actualizarDesdeEnlace(<ConnectivityResult>[
      ConnectivityResult.none,
    ]);
    expect(DataSaverService.permiteImagenesSync, isFalse);
  });

  test('la clave del aviso es estable (no se re-muestra al actualizar)', () {
    expect(DataSaverService.claveAviso, 'red_2g_aviso_ahorro_visto');
  });
}
