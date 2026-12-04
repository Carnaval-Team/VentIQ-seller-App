import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('el traslado producto-v1 escribe el cobro con sus lineas', () {
    final src = File(
      '../sql_updates/fn_m01_mover_pago_venta_v1.sql',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    expect(
      src.contains(
        "pg_catalog.set_config('app.m01_venta_v1_interna', 'yes', true)",
      ),
      isTrue,
    );
    expect(src.contains('app_dat_pago_aplicacion'), isTrue);
    expect(src.contains('id_medio_pago_seleccionado'), isTrue);
    expect(src.contains('monto_nativo - v_tomar'), isTrue);
    expect(
      src.contains('lineas completas'),
      isFalse,
    );
    expect(
      src.indexOf("v_version = 'producto-v1'"),
      lessThan(src.indexOf('DELETE FROM public.app_dat_pago_venta WHERE id = v_src.id')),
    );
  });
}
