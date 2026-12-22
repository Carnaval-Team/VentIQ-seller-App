// Vista previa del costo aterrizado en la recepción.
//
// El caso medido en newa: compra 129, gasolina 23.500 × 2,00 (47.000) con un
// ajuste capitalizable de 2.540; la recepción 423 añadió 3.000 de flete. El
// costo final fue 2,2357 y el total aterrizado 52.540. La pantalla no puede
// seguir enseñando 2,00 / 47.000 como si fueran el costo final.
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/models/compra.dart';
import 'package:ventiq_admin_app/utils/recepcion_costo_previsto.dart';

CompraDetalle detalle({
  List<CompraLinea> lineas = const [
    CompraLinea(id: 150, idProducto: 167, cantidad: 23500, costoUnitario: 2),
  ],
  List<CompraAjuste> ajustes = const [
    CompraAjuste(
      id: 59,
      idTipoCosto: 3,
      valor: 2540,
      montoCapitalizado: 2540,
      afectaInventario: true,
    ),
  ],
}) => CompraDetalle(
  compra: const Compra(
    id: 129,
    idTienda: 44,
    numeroCompra: 1,
    idProveedor: 1,
    monedaTotal: 'USD',
    totalMercancia: 47000,
    totalAjustes: 2540,
    costoAterrizado: 49540,
  ),
  lineas: lineas,
  ajustes: ajustes,
);

void main() {
  group('RecepcionCostoPrevisto · ajustes de la compra', () {
    test('solo capitaliza lo que afecta inventario y tiene monto', () {
      final d = detalle(
        ajustes: const [
          CompraAjuste(valor: 2540, montoCapitalizado: 2540),
          CompraAjuste(
            valor: 1000,
            montoCapitalizado: 1000,
            afectaInventario: false,
          ),
          CompraAjuste(valor: 500, montoCapitalizado: 0),
        ],
      );
      expect(RecepcionCostoPrevisto.ajustesCapitalizables(d), 2540);
    });

    test('sin detalle o sin cantidad no inventa ajuste', () {
      expect(RecepcionCostoPrevisto.ajustesCapitalizables(null), 0);
      expect(RecepcionCostoPrevisto.cantidadComprada(null), 0);
      expect(RecepcionCostoPrevisto.ajustePorUnidad(null), 0);
      expect(
        RecepcionCostoPrevisto.ajustePorUnidad(
          detalle(
            lineas: const [
              CompraLinea(idProducto: 1, cantidad: 0, costoUnitario: 2),
            ],
          ),
        ),
        0,
      );
    });

    test('2.540 sobre 23.500 unidades = 0,108085 por unidad', () {
      expect(
        RecepcionCostoPrevisto.ajustePorUnidad(detalle()),
        closeTo(2540 / 23500, 1e-9),
      );
    });

    test('el ajuste seleccionado crece con la cantidad que se recibe', () {
      final d = detalle();
      expect(
        RecepcionCostoPrevisto.ajusteSeleccionado(
          detalle: d,
          cantidadSeleccionada: 23500,
        ),
        closeTo(2540, 1e-9),
      );
      expect(
        RecepcionCostoPrevisto.ajusteSeleccionado(
          detalle: d,
          cantidadSeleccionada: 10000,
        ),
        closeTo(2540 * 10000 / 23500, 1e-9),
      );
      expect(
        RecepcionCostoPrevisto.ajusteSeleccionado(
          detalle: d,
          cantidadSeleccionada: 0,
        ),
        0,
      );
    });
  });

  group('RecepcionCostoPrevisto · costo unitario', () {
    test('gasolina: 2,00 de factura + 2.540/23.500 = 2,1081', () {
      final costo = RecepcionCostoPrevisto.costoUnitario(
        precioUnitario: 2,
        cantidad: 23500,
        totalFacturaSeleccionada: 47000,
        cargoImportadora: 0,
        adicionalesRecepcionUsd: 0,
        propiosLineaUsd: 0,
        monedaFactura: 'USD',
        tasaCup: 400,
        ajusteCompraUnidad: RecepcionCostoPrevisto.ajustePorUnidad(detalle()),
      );
      expect(costo, closeTo(2.108085106, 1e-6));
    });

    test('con el flete de 3.000 de la recepción llega a 2,2357', () {
      final costo = RecepcionCostoPrevisto.costoUnitario(
        precioUnitario: 2,
        cantidad: 23500,
        totalFacturaSeleccionada: 47000,
        cargoImportadora: 0,
        adicionalesRecepcionUsd: 3000,
        propiosLineaUsd: 0,
        monedaFactura: 'USD',
        tasaCup: 400,
        ajusteCompraUnidad: RecepcionCostoPrevisto.ajustePorUnidad(detalle()),
      );
      expect(costo, closeTo(52540 / 23500, 1e-9));
      expect(costo * 23500, closeTo(52540, 1e-6));
    });

    test('el cargo de importadora se reparte por valor, no por cantidad', () {
      // 100 u a 2,00 (200) + 100 u a 5,00 (500) + cargo 70: 20 % del valor.
      final barata = RecepcionCostoPrevisto.costoUnitario(
        precioUnitario: 2,
        cantidad: 100,
        totalFacturaSeleccionada: 700,
        cargoImportadora: 70,
        adicionalesRecepcionUsd: 0,
        propiosLineaUsd: 0,
        monedaFactura: 'USD',
        tasaCup: 0,
        ajusteCompraUnidad: 0,
      );
      final cara = RecepcionCostoPrevisto.costoUnitario(
        precioUnitario: 5,
        cantidad: 100,
        totalFacturaSeleccionada: 700,
        cargoImportadora: 70,
        adicionalesRecepcionUsd: 0,
        propiosLineaUsd: 0,
        monedaFactura: 'USD',
        tasaCup: 0,
        ajusteCompraUnidad: 0,
      );
      expect(barata, closeTo(2.20, 1e-9));
      expect(cara, closeTo(5.50, 1e-9));
    });

    test('factura CUP: los adicionales en USD se convierten con la tasa', () {
      final costo = RecepcionCostoPrevisto.costoUnitario(
        precioUnitario: 100,
        cantidad: 10,
        totalFacturaSeleccionada: 1000,
        cargoImportadora: 0,
        adicionalesRecepcionUsd: 10,
        propiosLineaUsd: 0,
        monedaFactura: 'CUP',
        tasaCup: 24,
        ajusteCompraUnidad: 5,
      );
      expect(costo, closeTo(100 + 5 + 24, 1e-9));
    });

    test('precio propio de la línea se suma por cantidad', () {
      final costo = RecepcionCostoPrevisto.costoUnitario(
        precioUnitario: 2,
        cantidad: 10,
        totalFacturaSeleccionada: 20,
        cargoImportadora: 0,
        adicionalesRecepcionUsd: 0,
        propiosLineaUsd: 5,
        monedaFactura: 'USD',
        tasaCup: 400,
        ajusteCompraUnidad: 0,
      );
      expect(costo, closeTo(2.5, 1e-9));
    });
  });
}
