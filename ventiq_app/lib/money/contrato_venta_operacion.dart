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
      return ContratoPreparado.lista(sincronizarMedios(order));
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
        items.add(_sincronizarMedio(item));
        continue;
      }
      final pendiente = item.paymentMethod?.esPagoPendiente ?? false;
      final medio = pendiente
          ? (respaldo?.id ?? 1)
          : (item.paymentMethod?.id ?? respaldo?.id);
      final precio = item.precioUnitario.toStringAsFixed(2);
      if (medio == null || precio == '0.00') return null;
      final seleccion = DetalleMoneda.seleccion(
        idProducto: item.producto.id,
        cantidad: item.cantidad,
        moneda: 'CUP',
        precio: precio,
        tasa: '1.00',
        idMedioPago: medio,
      );
      items.add(
        item.copyWith(
          seleccion: pendiente
              ? seleccion.copyWith(tipoCobro: 'pendiente', limpiarMedio: true)
              : seleccion,
        ),
      );
    }
    return order.copyWith(
      items: items,
      versionMonetaria: 'producto-v1',
      clientUuid: order.clientUuid ?? UuidGenerator.v4(),
    );
  }

  /// En una orden que ya es producto-v1 el medio de cobro vive en la
  /// selección. Si el cajero cambia el método de la línea, hay que
  /// copiarlo: si no, el 998 queda solo en `paymentMethod` y la venta
  /// sale cobrada con el medio anterior.
  static Order sincronizarMedios(Order order) {
    if (order.versionMonetaria != 'producto-v1') return order;
    var cambio = false;
    final items = <OrderItem>[];
    for (final item in order.items) {
      final synced = _sincronizarMedio(item);
      if (!identical(synced, item)) cambio = true;
      items.add(synced);
    }
    return cambio ? order.copyWith(items: items) : order;
  }

  static OrderItem _sincronizarMedio(OrderItem item) {
    final seleccion = item.seleccion;
    final medio = item.paymentMethod;
    if (seleccion == null || medio == null) return item;
    if (medio.esPagoPendiente) {
      return item.copyWith(
        seleccion: seleccion.copyWith(
          tipoCobro: 'pendiente',
          limpiarMedio: true,
        ),
      );
    }
    if (seleccion.tipoCobro == 'pendiente' ||
        seleccion.idMedioPago != medio.id) {
      return item.copyWith(
        seleccion: seleccion.copyWith(
          tipoCobro: 'medio_pago',
          idMedioPago: medio.id,
        ),
      );
    }
    return item;
  }
}
