import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_app/models/order.dart';
import 'package:ventiq_app/models/product.dart';
import 'package:ventiq_app/money/cobro_v1_medios.dart';
import 'package:ventiq_app/money/detalle_moneda.dart';
import 'package:ventiq_app/money/venta_v1_envio.dart';

OrderItem _linea(int id, double cantidad, String precio, {String moneda = 'CUP'}) {
  final producto = Product(
    id: id,
    denominacion: 'P$id',
    precio: double.parse(precio),
    cantidad: 0,
    esRefrigerado: false,
    esFragil: false,
    esPeligroso: false,
    esVendible: true,
    esComprable: false,
    esInventariable: true,
    esPorLotes: false,
    esElaborado: false,
    esServicio: false,
    categoria: 'test',
  );
  return OrderItem(
    id: 'i-$id',
    producto: producto,
    cantidad: cantidad,
    precioUnitario: double.parse(precio),
    ubicacionAlmacen: 'A1',
    seleccion: DetalleMoneda.seleccion(
      idProducto: id,
      cantidad: cantidad,
      moneda: moneda,
      precio: precio,
      tasa: moneda == 'CUP' ? '1.00' : '420.00',
      idMedioPago: 1,
    ),
  );
}

void main() {
  test('un solo medio editado reemplaza el efectivo por defecto', () {
    final r = CobroV1Medios.aplicar(
      [_linea(1, 2, '100.00'), _linea(2, 1, '50.00')],
      [
        {'id_medio_pago': 4, 'monto': 250.0, 'moneda': 'CUP'},
      ],
    );
    expect(r.error, isNull);
    expect(r.items!.map((i) => i.seleccion!.idMedioPago), [4, 4]);
    final grupos = CheckoutV1.agrupar(
      VentaV1Lineas.desdeMapas([for (final i in r.items!) i.seleccion!.toJson()]),
    );
    expect(grupos.single.medio, 4);
    expect(grupos.single.neto, '250.00');
  });

  test('varios medios se reparten por productos completos', () {
    final r = CobroV1Medios.aplicar(
      [_linea(1, 1, '300.00'), _linea(2, 1, '200.00'), _linea(3, 1, '100.00')],
      [
        {'id_medio_pago': 1, 'monto': 400.0, 'moneda': 'CUP'},
        {'id_medio_pago': 4, 'monto': 200.0, 'moneda': 'CUP'},
      ],
    );
    expect(r.error, isNull);
    final porMedio = <int, double>{};
    for (final i in r.items!) {
      porMedio[i.seleccion!.idMedioPago!] =
          (porMedio[i.seleccion!.idMedioPago!] ?? 0) + i.subtotal;
    }
    expect(porMedio, {1: 400.0, 4: 200.0});
  });

  test('un importe que parte un producto se rechaza sin tocar las líneas', () {
    final r = CobroV1Medios.aplicar(
      [_linea(1, 1, '300.00'), _linea(2, 1, '200.00')],
      [
        {'id_medio_pago': 1, 'monto': 250.0, 'moneda': 'CUP'},
        {'id_medio_pago': 4, 'monto': 250.0, 'moneda': 'CUP'},
      ],
    );
    expect(r.items, isNull);
    expect(r.error, contains('un solo medio'));
  });

  test('un pago en una moneda sin productos se rechaza', () {
    final r = CobroV1Medios.aplicar(
      [_linea(1, 1, '420.00')],
      [
        {'id_medio_pago': 1, 'monto': 1.0, 'moneda': 'USD'},
      ],
    );
    expect(r.items, isNull);
    expect(r.error, contains('USD'));
  });
}
