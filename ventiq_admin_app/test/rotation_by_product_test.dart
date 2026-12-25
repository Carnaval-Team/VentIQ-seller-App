import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:ventiq_admin_app/models/analytics/product_rotation.dart';
import 'package:ventiq_admin_app/services/export_service.dart';

void main() {
  const gasol = ProductRotation(
    idProducto: 167,
    denominacion: 'Gasolina',
    sku: 'BEB-AG-10373',
    categoria: 'Bebidas',
    um: 'un',
    stockActual: 22490,
    unidadesVendidas: 1010,
    operaciones: 1,
    rotacionAnual: 0.1821,
    diasCobertura: 2004.1,
    clasificacion: 'Lenta',
  );
  const galleta = ProductRotation(
    idProducto: 188,
    denominacion: 'Galleta borello',
    sku: 'CON-GA-79473',
    categoria: 'Confituras',
    um: 'un',
    stockActual: 0,
    unidadesVendidas: 0,
    operaciones: 0,
    clasificacion: 'Sin stock',
  );

  group('RotationReport.fromJson', () {
    test('parsea resumen y productos, con rotación nula donde no aplica', () {
      final report = RotationReport.fromJson({
        'dias': 90,
        'desde': '2026-09-25',
        'resumen': {
          'total_productos': 2,
          'con_stock': 1,
          'sin_stock': 1,
          'sin_movimiento': 0,
          'alta': 0,
          'buena': 0,
          'regular': 0,
          'lenta': 1,
          'agotados': 0,
          'unidades_vendidas': 1010,
          'stock_total': 22490,
          'rotacion_promedio': 0.1821,
        },
        'productos': [
          {
            'id_producto': 188,
            'denominacion': 'Galleta borello',
            'sku': 'CON-GA-79473',
            'categoria': 'Confituras',
            'um': 'un',
            'stock_actual': 0,
            'unidades_vendidas': 0,
            'operaciones': 0,
            'ultima_venta': null,
            'rotacion_anual': null,
            'dias_cobertura': null,
            'clasificacion': 'Sin stock',
          },
          {
            'id_producto': 167,
            'denominacion': 'Gasolina',
            'sku': 'BEB-AG-10373',
            'categoria': 'Bebidas',
            'um': 'un',
            'stock_actual': 22490,
            'unidades_vendidas': 1010,
            'operaciones': 1,
            'ultima_venta': '2026-12-23T15:27:18.449125-05:00',
            'rotacion_anual': 0.1821,
            'dias_cobertura': 2004.1,
            'clasificacion': 'Lenta',
          },
        ],
      });

      expect(report.dias, 90);
      expect(report.totalProductos, 2);
      expect(report.sinStock, 1);
      expect(report.rotacionPromedio, 0.1821);
      expect(report.productos, hasLength(2));
      expect(report.productos.first.clasificacion, 'Sin stock');
      expect(report.productos.first.rotacionAnual, isNull);
      expect(report.productos.last.rotacionAnual, 0.1821);
      expect(report.productos.last.diasCobertura, 2004.1);
      expect(report.productos.last.ultimaVenta, isNotNull);
    });

    test('sin bloques trae ceros y lista vacía (no inventa productos)', () {
      final report = RotationReport.fromJson(const {});
      expect(report.productos, isEmpty);
      expect(report.totalProductos, 0);
      expect(report.rotacionPromedio, isNull);
    });
  });

  group('exportación de rotación', () {
    final filas = [gasol.toExportRow(), galleta.toExportRow()];

    test('genera Excel (.xlsx) con las filas', () {
      final bytes = ExportService().generateRotationExcel(
        storeName: 'Yoe Store',
        dias: 90,
        generatedAt: DateTime(2026, 12, 25, 11),
        filas: filas,
      );
      // Un .xlsx es un ZIP: empieza por PK.
      expect(bytes[0], 0x50);
      expect(bytes[1], 0x4B);
      expect(bytes.length, greaterThan(1000));
    });

    test('genera PDF con las filas', () async {
      final bytes = await ExportService().generateRotationPdf(
        storeName: 'Yoe Store',
        dias: 90,
        generatedAt: DateTime(2026, 12, 25, 11),
        filas: filas,
        regularFont: pw.Font.helvetica(),
        boldFont: pw.Font.helveticaBold(),
      );
      expect(ascii.decode(bytes.take(5).toList()), '%PDF-');
      expect(bytes.length, greaterThan(1000));
    });
  });

  group('contratos SQL y de cliente', () {
    test('la RPC de rotación cuenta solo ventas completadas y pagadas', () {
      final sql = File(
        '../sql_updates/fn_analytics_rotation_by_product.sql',
      ).readAsStringSync();
      expect(sql, contains('check_user_has_access_to_tienda'));
      expect(sql, contains('es_pagada = true'));
      expect(sql, contains('e.estado = 2'));
      expect(sql, contains('365.0 / v_dias'));
      // Ya no se estima desde el stock como fn_analytics_product_movements.
      expect(sql, isNot(contains('* 0.3')));
    });

    test('el reporte de ventas usa la tasa canónica de la tienda', () {
      final sql = File(
        '../sql_updates/fix_fn_reporte_ventas_con_proveedor2_tasa.sql',
      ).readAsStringSync();
      expect(sql, contains('fn_get_usd_cup_rate(p_id_tienda)'));
      expect(sql, isNot(contains('FROM tasas_conversion \n')));
    });

    test('la pantalla de rotación usa la RPC nueva y exporta', () {
      final src = File(
        'lib/screens/analytics/rotation_detail_screen.dart',
      ).readAsStringSync();
      expect(src, contains('getRotationByProduct'));
      expect(src, contains('exportRotationReport'));
      expect(src, contains("ButtonSegment(value: 30"));
      expect(src, contains("ButtonSegment(value: 90"));
      expect(src, contains("ButtonSegment(value: 180"));
    });

    test('Compras del mes cae a la tasa de la tienda si la recepción trae 1', () {
      final src = File(
        'lib/services/dashboard_service.dart',
      ).readAsStringSync();
      expect(src, contains('_usdCupRateTienda'));
      expect(src, contains("'fn_get_usd_cup_rate'"));
      expect(src, contains('tasaCambio <= 1'));
    });

    test('el Resumen muestra la tarjeta de rotación siempre', () {
      final src = File(
        'lib/screens/inventory_dashboard.dart',
      ).readAsStringSync();
      expect(src, contains('_buildRotationCard()'));
      expect(src, contains('getRotationByProduct(dias: 30)'));
      expect(src, contains("'Ver rotación'"));
      expect(src, contains('Sin detalle en esta lista'));
    });
  });
}
