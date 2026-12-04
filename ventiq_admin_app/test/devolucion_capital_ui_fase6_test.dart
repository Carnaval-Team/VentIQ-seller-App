import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// La fase 6 deja de mandar el concepto y expone extracción, participación
/// y el crédito en el alta. No abre la app.
void main() {
  final servicio = File(
    'lib/services/fondo_inversion_service.dart',
  ).readAsStringSync();
  final fondo = File(
    'lib/screens/fondo_inversion_screen.dart',
  ).readAsStringSync();
  final alta = File(
    'lib/screens/compras/compra_form_screen.dart',
  ).readAsStringSync();
  final producto = File(
    'lib/screens/product_detail_web_screen.dart',
  ).readAsStringSync();

  test('la cuenta se crea con inversor y la extracción lleva motivo', () {
    expect(servicio, contains("'id_inversor': idInversor"));
    expect(servicio, isNot(contains("'id_concepto': idConcepto")));
    expect(servicio, contains("'fn_fdi_extraer'"));
    expect(servicio, contains("'fn_fdi_participacion_producto'"));
    expect(fondo, contains('Cuentas por inversor'));
    expect(fondo, contains('_dialogoExtraccion'));
  });

  test('el alta ofrece el crédito y el producto muestra la participación', () {
    expect(alta, contains('_usarCredito'));
    expect(alta, contains('usarCreditoProveedor'));
    expect(producto, contains('FdiParticipacionProductoDialog'));
  });
}
