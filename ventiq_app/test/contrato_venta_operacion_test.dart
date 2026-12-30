import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_app/models/order.dart';
import 'package:ventiq_app/models/payment_method.dart';
import 'package:ventiq_app/models/product.dart';
import 'package:ventiq_app/money/contrato_venta_operacion.dart';
import 'package:ventiq_app/money/detalle_moneda.dart';
import 'package:ventiq_app/money/product_currency_order.dart';

Product _producto(int id) =>
    Product.fromJson({'id': id, 'denominacion': 'P$id', 'precio': 25});

Order _orden({
  PaymentMethod? medio,
  double precio = 25,
  String? version,
}) {
  return Order(
    id: 'o1',
    fechaCreacion: DateTime(2026, 12, 8),
    items: [
      OrderItem(
        id: 'i1',
        producto: _producto(7),
        cantidad: 2,
        precioUnitario: precio,
        ubicacionAlmacen: 'caja',
        paymentMethod: medio,
      ),
    ],
    total: precio * 2,
    status: OrderStatus.borrador,
    versionMonetaria: version,
  );
}

PaymentMethod _efectivo() => PaymentMethod(
  id: 3,
  denominacion: 'Efectivo',
  esDigital: false,
  esEfectivo: true,
  esActivo: true,
);

void main() {
  test('con la política apagada la confirmación directa sigue sin contrato', () {
    final order = _orden(medio: _efectivo());
    final preparado = ContratoVentaOperacion.preparar(
      order: order,
      modoActivo: false,
      bloqueaOrdenNueva: false,
      origen: 'preorden',
      medios: [_efectivo()],
    );
    expect(preparado.error, isNull);
    expect(preparado.order!.versionMonetaria, isNull);
    expect(preparado.order!.items.single.seleccion, isNull);
  });

  test('la confirmación directa arma el contrato CUP con el medio de la línea', () {
    final efectivo = _efectivo();
    final preparado = ContratoVentaOperacion.preparar(
      order: _orden(medio: efectivo),
      modoActivo: true,
      bloqueaOrdenNueva: false,
      origen: 'preorden',
      medios: [efectivo],
    );
    expect(preparado.error, isNull);
    final order = preparado.order!;
    expect(order.versionMonetaria, 'producto-v1');
    expect(order.clientUuid, isNotEmpty);
    final linea = order.items.single.seleccion!;
    expect(linea.monedaVenta, 'CUP');
    expect(linea.precioUnitarioNativo, '25.00');
    expect(linea.idMedioPago, 3);
    expect(linea.snapshotTasa?['valor_publicado'], '1.00');
  });

  test('una política encendida pero incompleta no usa el registro anterior', () {
    final preparado = ContratoVentaOperacion.preparar(
      order: _orden(medio: _efectivo()),
      modoActivo: false,
      bloqueaOrdenNueva: true,
      origen: 'preorden',
      medios: [_efectivo()],
    );
    expect(preparado.order, isNull);
    expect(preparado.error, ContratoVentaOperacion.politicaIncompleta);
  });

  test('sin precio no se inventa el contrato', () {
    final preparado = ContratoVentaOperacion.preparar(
      order: _orden(medio: _efectivo(), precio: 0),
      modoActivo: true,
      bloqueaOrdenNueva: false,
      origen: 'mostrador',
      medios: [_efectivo()],
    );
    expect(preparado.order, isNull);
    expect(preparado.error, ContratoVentaOperacion.noSePudoArmar);
  });

  test('una orden que ya trae contrato no se reescribe', () {
    final order = _orden(medio: _efectivo(), version: 'producto-v1');
    final preparado = ContratoVentaOperacion.preparar(
      order: order,
      modoActivo: true,
      bloqueaOrdenNueva: false,
      origen: 'preorden',
      medios: [_efectivo()],
    );
    expect(preparado.order, same(order));
  });

  test('producto-v1 copia el 998 a la seleccion como pendiente', () {
    final efectivo = _efectivo();
    final order = Order(
      id: 'o1',
      fechaCreacion: DateTime(2026, 12, 8),
      items: [
        OrderItem(
          id: 'i1',
          producto: _producto(7),
          cantidad: 2,
          precioUnitario: 25,
          ubicacionAlmacen: 'caja',
          paymentMethod: PaymentMethod.pagoPendiente(),
          seleccion: DetalleMoneda.seleccion(
            idProducto: 7,
            cantidad: 2,
            moneda: 'USD',
            precio: '2.50',
            tasa: '850.00',
            idMedioPago: efectivo.id,
          ),
        ),
      ],
      total: 50,
      status: OrderStatus.borrador,
      versionMonetaria: ProductCurrencySeleccion.version,
    );
    final preparado = ContratoVentaOperacion.preparar(
      order: order,
      modoActivo: true,
      bloqueaOrdenNueva: false,
      origen: 'preorden',
      medios: [efectivo],
    );
    expect(preparado.error, isNull);
    final linea = preparado.order!.items.single.seleccion!;
    expect(linea.tipoCobro, 'pendiente');
    expect(linea.idMedioPago, isNull);
    expect(linea.monedaVenta, 'USD');
    expect(linea.precioUnitarioNativo, '2.50');
  });
}
