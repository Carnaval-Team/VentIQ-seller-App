import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contrato de las escrituras de dinero (fase 4).
///
/// No ejecuta Supabase: comprueba en el texto del código las tres propiedades
/// que impiden una venta duplicada, porque un test de integración de verdad
/// exige política de moneda, líneas y la cola local.
///
/// 1. La solicitud y su clave de idempotencia se **guardan antes** del primer
///    envío.
/// 2. Las dos escrituras (alta y cobro) van con plazo y clasificación.
/// 3. Un plazo vencido devuelve la orden **retenida**, nunca "falló".
void main() {
  late String codigo;

  setUpAll(() {
    final File archivo = File('lib/services/venta_v1_cliente.dart');
    expect(archivo.existsSync(), isTrue);
    codigo = archivo.readAsStringSync();
  });

  test('la clave se persiste antes de enviar nada', () {
    final int guarda = codigo.indexOf('guardarIntentoVentaV1');
    final int envio = codigo.indexOf('fn_m01_registrar_orden_pendiente_v1');

    expect(guarda, greaterThan(-1), reason: 'debe persistir el intento');
    expect(envio, greaterThan(-1), reason: 'debe enviar el alta');
    expect(
      guarda,
      lessThan(envio),
      reason:
          'si se envía antes de guardar y la red se corta, el reintento '
          'genera otra clave y con ella otra venta',
    );
  });

  test('el alta y el cobro van con plazo', () {
    expect(
      'conPlazo('.allMatches(codigo).length,
      2,
      reason: 'una para el alta y otra para el cobro',
    );
    for (final String rpc in <String>[
      'fn_m01_registrar_orden_pendiente_v1',
      'fn_m01_registrar_pagos_v1',
    ]) {
      expect(codigo, contains(rpc));
    }
  });

  test('el plazo sale de la clase de red, no de una constante suelta', () {
    expect(codigo, contains('NetPolicy.instance.deadlineEscritura'));
  });

  test('un plazo vencido deja la orden retenida, no perdida', () {
    final int noConfirmada = codigo.indexOf('_noConfirmada');
    expect(noConfirmada, greaterThan(-1));
    expect(codigo, contains("'retenida': true"));
    expect(
      codigo,
      contains('Pudo quedar registrada'),
      reason: 'el mensaje tiene que avisar de que no se cobre dos veces',
    );
    expect(
      codigo,
      contains('reenvía la MISMA venta'),
      reason: 'reenviar con la misma clave es lo que hace idempotente el reintento',
    );
  });

  test('no hay reintento automático de la escritura', () {
    // Un `for`/`while` de reintentos alrededor del rpc sería el camino clásico
    // al cobro doble. El archivo no debe tenerlo.
    expect(codigo, isNot(contains('for (int intento')));
    expect(codigo, isNot(contains('while (intentos')));
    expect(codigo, isNot(contains('retry')));
  });
}
