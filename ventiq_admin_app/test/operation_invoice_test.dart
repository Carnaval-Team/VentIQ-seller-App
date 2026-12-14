import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:ventiq_admin_app/services/export_service.dart';
import 'package:ventiq_admin_app/utils/operation_invoice_data.dart';

void main() {
  group('cliente de la factura', () {
    test('usa la ficha de cliente_info', () {
      final op = {
        'detalles': {
          'detalles_especificos': {
            'nombre_cliente': 'Otro',
            'cliente_info': {
              'nombre_completo': 'Ana Pérez',
              'codigo_cliente': 'C-01',
              'telefono': '5551234',
              'email': 'N/A',
              'documento_identidad': '90010112345',
            },
          },
        },
      };
      expect(operationInvoiceCustomerLines(op), [
        ('Nombre', 'Ana Pérez'),
        ('Código', 'C-01'),
        ('Doc. Ident.', '90010112345'),
        ('Teléfono', '5551234'),
      ]);
    });

    test('sin ficha: nombre registrado o de las observaciones', () {
      expect(
        operationInvoiceCustomerLines({
          'observaciones': 'Cliente: Juan Díaz. Total: \$100.00.',
        }),
        [('Nombre', 'Juan Díaz')],
      );
      expect(operationInvoiceCustomerLines({'observaciones': 'x'}), isEmpty);
    });
  });

  group('descuento de la venta desde sus pagos', () {
    test('sin importe_sin_descuento mayor no hay descuento', () {
      expect(
        operationInvoiceDiscount([
          {'monto': 100, 'importe_sin_descuento': 100, 'moneda': 'CUP'},
        ], 100),
        isNull,
      );
      expect(operationInvoiceDiscount([], 100), isNull);
    });

    test('CUP: original menos cobrado y porcentaje redondo', () {
      final d = operationInvoiceDiscount([
        {'monto': 180, 'importe_sin_descuento': 200, 'moneda': 'CUP'},
      ], 200)!;
      expect(d.amount, 20);
      expect(d.label, 'Descuento 10%');
      expect(d.subtotal, 200);
      expect(d.total, 180);
    });

    test('pagos en USD se pasan a CUP con su equivalente', () {
      final d = operationInvoiceDiscount([
        {
          'monto': 9,
          'importe_sin_descuento': 10,
          'moneda': 'USD',
          'monto_cup_equivalente': 3600,
        },
        {'monto': 300, 'importe_sin_descuento': 400, 'moneda': null},
      ], 4400)!;
      expect(d.amount, closeTo(500, 0.001));
      expect(d.total, closeTo(3900, 0.001));
      expect(d.label, 'Descuento aplicado');
    });

    test('un pago sin forma de pasarlo a CUP no inventa descuento', () {
      expect(
        operationInvoiceDiscount([
          {'monto': 9, 'importe_sin_descuento': 10, 'moneda': 'USD'},
        ], 100),
        isNull,
      );
    });
  });

  test('genera la factura con cliente, descuento y pies de firma', () async {
    Future<List<int>> gen({bool firmas = false}) => ExportService()
        .generateOperationInvoicePdf(
          operationId: '7',
          operationDate: DateTime(2026, 12, 1, 10),
          storeName: 'Tienda',
          storeAddress: '',
          storeLocation: '',
          storePhone: '',
          columns: const ['denominacion', 'cantidad', 'subtotal_cup'],
          rows: const [
            {'denominacion': 'Pan', 'cantidad': '2', 'subtotal_cup': r'$200.00'},
          ],
          totals: const {'subtotal_cup': 200},
          usdRate: null,
          customerLines: const [('Nombre', 'Ana Perez')],
          discount: (
            subtotal: 200,
            label: 'Descuento 10%',
            amount: 20,
            total: 180,
          ),
          includeSignatures: firmas,
          regularFont: pw.Font.helvetica(),
          boldFont: pw.Font.helveticaBold(),
        );
    final sin = await gen();
    final con = await gen(firmas: true);
    expect(ascii.decode(con.take(5).toList()), '%PDF-');
    expect(con.length, greaterThan(sin.length));
  });

  test('el diálogo del Admin ofrece los pies de firma y pasa cliente/descuento', () {
    final src = File(
      'lib/screens/inventory_operations_screen.dart',
    ).readAsStringSync();
    expect(src, contains("'Incluir pies de firma'"));
    expect(src, contains('includeSignatures: includeSignatures'));
    expect(src, contains('operationInvoiceCustomerLines(operation)'));
    expect(src, contains('operationInvoiceDiscount('));
    final sections = File(
      'lib/utils/invoice_pdf_sections.dart',
    ).readAsStringSync();
    for (final text in [
      'Elaborado por',
      'Recibido por',
      'Nombre y Apellidos:',
      'Cargo:',
      'CI:',
      'Fecha:',
      'Firma',
    ]) {
      expect(sections, contains("'$text'"));
    }
  });
}
