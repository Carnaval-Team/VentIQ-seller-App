import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/services/export_service.dart';
import 'package:ventiq_admin_app/services/permissions_service.dart';

void main() {
  group('exportación de inventario con precios', () {
    test('costos y ganancias: Dueño y Auditor', () {
      for (final rol in UserRole.values) {
        expect(
          PermissionsService.puedeExportarInventarioConCostosPara(rol),
          rol == UserRole.dueno || rol == UserRole.auditor,
          reason: '$rol',
        );
      }
    });

    test('precio de venta: Dueño, Gerente y Auditor', () {
      for (final rol in UserRole.values) {
        expect(
          PermissionsService.puedeExportarInventarioConPrecioVentaPara(rol),
          {UserRole.dueno, UserRole.gerente, UserRole.auditor}.contains(rol),
          reason: '$rol',
        );
      }
    });

    test('IPV: Dueño y Gerente; precios solo el Dueño', () {
      for (final rol in UserRole.values) {
        expect(
          PermissionsService.puedeExportarIpvPara(rol),
          rol == UserRole.dueno || rol == UserRole.gerente,
          reason: '$rol',
        );
        expect(
          PermissionsService.puedeVerPreciosIpvPara(rol),
          rol == UserRole.dueno,
          reason: '$rol',
        );
      }
    });

    test('Disponible = inicial + entradas', () {
      expect(ExportService.disponibleInventario(10, 5), 15);
      expect(ExportService.disponibleInventario(2.5, null), 2.5);
      expect(ExportService.disponibleInventario(null, null), 0);
    });

    test('IPV TOTAL: valor inventario a costo y a venta', () {
      final t = ExportService.totalesIpvPrecios([
        {
          'cantidad_final': 2,
          'precio_costo_usd': 10,
          'precio_costo_cup': 100,
          'precio_venta_usd_calc': 15,
          'precio_venta_cup_actual': 150,
        },
        {
          'cantidad_final': 3,
          'precio_costo_usd': 4,
          'precio_costo_cup': 40,
          'precio_venta_usd_calc': 5,
          'precio_venta_cup_actual': 50,
        },
      ]);
      expect(t.costoUsd, 32); // 2*10 + 3*4
      expect(t.costoCup, 320);
      expect(t.ventaUsd, 45); // 2*15 + 3*5
      expect(t.ventaCup, 450);

      final excel = ExportService.indicesColumnasPrecioIpv([
        'Nombre',
        'Costo USD',
        'Costo CUP',
        'P.Venta USD',
        'P.Venta CUP',
      ]);
      expect(excel.costoUsd, 1);
      expect(excel.ventaCup, 4);

      final pdf = ExportService.indicesColumnasPrecioIpv([
        'Nombre',
        'Costo USD',
        'Costo CUP',
        'P.Vta USD',
        'P.Vta CUP',
      ]);
      expect(pdf.ventaUsd, 3);
      expect(pdf.ventaCup, 4);
    });

    test('IPV cableado: menú, Disponible y precios marcados por defecto', () {
      final screen = File(
        'lib/screens/inventory_stock_screen.dart',
      ).readAsStringSync();
      expect(screen, contains("Text('Exportar IPV')"));
      expect(screen, contains('if (_puedeExportarIpv)'));
      expect(screen, contains('showInventoryExportDialog(context, ipv: true)'));

      final dialog = File(
        'lib/widgets/inventory_export_dialog.dart',
      ).readAsStringSync();
      expect(dialog, contains('includeDisponible: widget.ipv'));
      expect(dialog, contains('PermissionsService.puedeVerPreciosIpvPara(role)'));
      expect(dialog, contains('_includePrecios = ipv ? allowed'));

      final service = File('lib/services/export_service.dart').readAsStringSync();
      expect(
        RegExp(r"if \(includeDisponible\) 'Disponible'").allMatches(service),
        hasLength(2),
        reason: 'Excel y PDF',
      );
      expect(service, contains('totalesIpvPrecios'));
      expect(service, contains('includeDisponible && includePrecios'));
    });

    test('el diálogo usa la regla de exportación, no canViewGanancias', () {
      final src = File(
        'lib/widgets/inventory_export_dialog.dart',
      ).readAsStringSync();
      expect(src, contains('puedeExportarInventarioConCostosPara(role)'));
      expect(src, contains('puedeExportarInventarioConPrecioVentaPara(role)'));
      expect(src, isNot(contains('canViewGanancias()')));
    });
  });

  test('Tiempo real: KPIs y tabla ocultan ganancia sin permiso', () {
    final src = File('lib/screens/sales_screen.dart').readAsStringSync();
    expect(src, contains('PermissionsService().canViewGanancias()'));
    expect(src, contains("'Ganancia'"));
    expect(src, contains('if (_canViewGanancias)'));
    // PDF de órdenes: columnas de costo/ganancia omitidas (no celdas vacías).
    expect(src, contains("if (verGanancia) _pdfHeaderCell('Ganancia')"));
    expect(
      src,
      isNot(contains("_pdfHeaderCell(_canViewGanancias ? 'Ganancia' : '')")),
    );
  });

  test('canViewGanancias queda solo para dueño', () {
    final src = File('lib/services/permissions_service.dart').readAsStringSync();
    expect(src, contains('Future<bool> canViewGanancias()'));
    expect(src, contains('return role == UserRole.dueno;'));
  });

  test('precios_productos muestra el estudio de % a todos los roles', () {
    final src =
        File('lib/screens/precios_productos_screen.dart').readAsStringSync();
    expect(src, contains('_canViewGanancias = true'));
    expect(src, isNot(contains('canViewGanancias()')));
    expect(src, contains('porcGanancia!.toStringAsFixed(1)'));
  });
}
