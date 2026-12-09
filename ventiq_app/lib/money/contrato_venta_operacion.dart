import '../models/order.dart';
import '../models/payment_method.dart';
import '../utils/uuid_generator.dart';
import 'detalle_moneda.dart';

/// Orden lista para registrar, o el motivo por el que no se envió.
class ContratoPreparado {
  final Order? order;
  final String? error;

  const ContratoPreparado.lista(Order this.order) : error = null;

  const ContratoPreparado.rechazo(String this.error) : order = null;
}

/// Una venta de mostrador o preorden que se armó sin moneda.
///
/// Con la política apagada la orden sigue igual. Con la política lista se
/// completa en CUP usando el precio y el medio que ya tiene cada línea.
/// Con la política incompleta, o en mesa, no se usa el registro anterior.
class ContratoVentaOperacion {
  static const politicaIncompleta =
      'La política de moneda está incompleta. No se usó el registro anterior.';
  static const sinContrato =
      'Esta venta no puede salir sin el contrato de moneda.';
  static const noSePudoArmar =
      'No se pudo armar el contrato de moneda de la orden. No se envió al registro anterior.';

  static bool exige({
    required String? version,
    required bool modoActivo,
    required bool bloqueaOrdenNueva,
  }) {
    return version != 'producto-v1' && (modoActivo || bloqueaOrdenNueva);
  }

  static ContratoPreparado preparar({
    required Order order,
    required bool modoActivo,
    required bool bloqueaOrdenNueva,
    required String origen,
    required List<PaymentMethod> medios,
  }) {
    if (!exige(
      version: order.versionMonetaria,
      modoActivo: modoActivo,
      bloqueaOrdenNueva: bloqueaOrdenNueva,
    )) {
      return ContratoPreparado.lista(order);
    }
    final origenConContrato = origen == 'mostrador' || origen == 'preorden';
    if (!modoActivo || !origenConContrato) {
      return ContratoPreparado.rechazo(
        bloqueaOrdenNueva ? politicaIncompleta : sinContrato,
      );
    }
    final conContrato = _enCup(order, medios);
    if (conContrato == null) {
      return ContratoPreparado.rechazo(noSePudoArmar);
    }
    return ContratoPreparado.lista(conContrato);
  }

  static Order? _enCup(Order order, List<PaymentMethod> medios) {
    final respaldo = DetalleMoneda.medioReal(medios);
    final items = <OrderItem>[];
    for (final item in order.items) {
      if (item.seleccion != null) {
        items.add(item);
        continue;
      }
      final medio = item.paymentMethod?.id ?? respaldo?.id;
      final precio = item.precioUnitario.toStringAsFixed(2);
      if (medio == null || precio == '0.00') return null;
      items.add(
        item.copyWith(
          seleccion: DetalleMoneda.seleccion(
            idProducto: item.producto.id,
            cantidad: item.cantidad,
            moneda: 'CUP',
            precio: precio,
            tasa: '1.00',
            idMedioPago: medio,
          ),
        ),
      );
    }
    return order.copyWith(
      items: items,
      versionMonetaria: 'producto-v1',
      clientUuid: order.clientUuid ?? UuidGenerator.v4(),
    );
  }
}
