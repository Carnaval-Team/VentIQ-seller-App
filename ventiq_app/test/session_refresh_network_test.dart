import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:ventiq_app/config/net_policy.dart';
import 'package:ventiq_app/services/session_refresh_service.dart';

/// En 2G el token se refresca antes y se reintenta menos: un refresh puede
/// tardar 10-20 s y llegar al vencimiento con el token en la mano es peor que
/// refrescar de más.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SessionRefreshService servicio;

  setUp(() {
    servicio = SessionRefreshService.forTesting(
      client: SupabaseClient('https://x.supabase.co', 'clave-de-prueba'),
    );
    NetPolicy.instance.actualizarDesdeEnlace(<ConnectivityResult>[
      ConnectivityResult.wifi,
    ]);
    NetPolicy.instance.reiniciar();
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

  void clasificarComoWifi() {
    for (int i = 0; i < 3; i++) {
      NetPolicy.instance.registrarMedicion(
        ttfb: const Duration(milliseconds: 40),
        total: const Duration(milliseconds: 120),
        bytesIn: 60000,
      );
    }
    expect(NetPolicy.instance.claseActual, ClaseRed.wifi);
  }

  test('en wifi el margen es el de siempre (2 min)', () {
    clasificarComoWifi();
    expect(servicio.margenRefreshEnUso, const Duration(minutes: 2));
    expect(servicio.esperaTrasFalloEnUso, const Duration(minutes: 2));
  });

  test('en 2G se refresca antes y se reintenta más espaciado', () {
    clasificarComo2g();
    expect(servicio.margenRefreshEnUso, const Duration(minutes: 10));
    expect(servicio.esperaTrasFalloEnUso, const Duration(minutes: 5));
  });
}
