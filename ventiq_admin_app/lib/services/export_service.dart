import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:excel/excel.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:intl/intl.dart';
import '../models/inventory.dart';
import '../models/warehouse.dart';
import '../config/app_colors.dart';
import '../utils/invoice_pdf_sections.dart';

// Importación condicional para web
import 'web_download_stub.dart'
    if (dart.library.html) 'web_download_web.dart'
    as web_download;

class ExportService {
  static const String _appName = 'Inventtia Gestión';

  // Cache para las fuentes
  static pw.Font? _regularFont;
  static pw.Font? _boldFont;

  /// Obtiene la fuente regular con soporte Unicode
  static Future<pw.Font> _getRegularFont() async {
    if (_regularFont == null) {
      _regularFont = await PdfGoogleFonts.robotoRegular();
    }
    return _regularFont!;
  }

  /// Obtiene la fuente bold con soporte Unicode
  static Future<pw.Font> _getBoldFont() async {
    if (_boldFont == null) {
      _boldFont = await PdfGoogleFonts.robotoBold();
    }
    return _boldFont!;
  }

  /// Columna «Disponible» del IPV: lo que hubo para vender en el período,
  /// cantidad inicial más entradas.
  static double disponibleInventario(num? inicial, num? entradas) =>
      (inicial ?? 0).toDouble() + (entradas ?? 0).toDouble();

  static double _num(dynamic value) =>
      (value as num?)?.toDouble() ??
      double.tryParse(value?.toString() ?? '') ??
      0;

  /// Fila TOTAL del IPV con precios: valor de inventario a costo y a venta
  /// (`precio × cantidad_final`) en USD y CUP.
  static ({
    double costoUsd,
    double costoCup,
    double ventaUsd,
    double ventaCup,
  })
  totalesIpvPrecios(Iterable<Map<String, dynamic>> filas) {
    var costoUsd = 0.0;
    var costoCup = 0.0;
    var ventaUsd = 0.0;
    var ventaCup = 0.0;
    for (final f in filas) {
      final qty = _num(f['cantidad_final']);
      costoUsd += _num(f['precio_costo_usd']) * qty;
      costoCup += _num(f['precio_costo_cup']) * qty;
      ventaUsd += _num(f['precio_venta_usd_calc']) * qty;
      ventaCup += _num(f['precio_venta_cup_actual']) * qty;
    }
    return (
      costoUsd: costoUsd,
      costoCup: costoCup,
      ventaUsd: ventaUsd,
      ventaCup: ventaCup,
    );
  }

  /// Índices de las columnas de precio en la fila TOTAL del IPV.
  /// Excel usa «P.Venta …»; PDF acorta a «P.Vta …».
  static ({int? costoUsd, int? costoCup, int? ventaUsd, int? ventaCup})
  indicesColumnasPrecioIpv(List<String> headers) {
    int? i(String a, [String? b]) {
      final x = headers.indexOf(a);
      if (x >= 0) return x;
      if (b == null) return null;
      final y = headers.indexOf(b);
      return y >= 0 ? y : null;
    }

    return (
      costoUsd: i('Costo USD'),
      costoCup: i('Costo CUP'),
      ventaUsd: i('P.Venta USD', 'P.Vta USD'),
      ventaCup: i('P.Venta CUP', 'P.Vta CUP'),
    );
  }

  Future<void> exportCommercialOfferPdf({
    required BuildContext context,
    required String storeName,
    String? storeAddress,
    String? storeLocation,
    required String currencyCode,
    required String offerTitle,
    required DateTime issuedAt,
    String? clientName,
    String? observations,
    required List<Map<String, dynamic>> products,
  }) async {
    try {
      final dateStr = DateFormat('yyyyMMdd_HHmmss').format(issuedAt);
      final fileName = 'Oferta_${_cleanFileName(storeName)}_${dateStr}.pdf';

      final fileBytes = await _generateCommercialOfferPdf(
        storeName: storeName,
        storeAddress: storeAddress,
        storeLocation: storeLocation,
        currencyCode: currencyCode,
        offerTitle: offerTitle,
        issuedAt: issuedAt,
        clientName: clientName,
        observations: observations,
        products: products,
      );

      const mimeType = 'application/pdf';

      if (kIsWeb) {
        try {
          _downloadFileWeb(fileBytes, fileName, mimeType);
        } catch (webError) {
          print('Error específico de descarga web: $webError');
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Problema de compatibilidad del navegador. Intenta con Edge o actualiza tu navegador.',
                ),
                backgroundColor: Colors.orange,
                duration: const Duration(seconds: 5),
                action: SnackBarAction(
                  label: 'Reintentar',
                  onPressed: () =>
                      _downloadFileWeb(fileBytes, fileName, mimeType),
                ),
              ),
            );
          }
          return;
        }
      } else {
        await _saveOrShareFile(
          context,
          bytes: fileBytes,
          fileName: fileName,
          mimeType: mimeType,
          subject: 'Oferta Comercial - $storeName',
          text: 'Se adjunta la oferta comercial solicitada.',
        );
      }

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('PDF generado exitosamente'),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      print('Error al exportar oferta a PDF: $e');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al generar el PDF: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  /// Exporta una operación de inventario completada a PDF
  Future<void> exportInventoryOperationPdf({
    required BuildContext context,
    required Map<String, dynamic> operation,
    required List<Map<String, dynamic>> items,
    String almacenNombre = 'N/A',
    String? clienteNombre,
  }) async {
    try {
      final operationId = operation['id']?.toString() ?? 'N/A';
      final fileName =
          'Operacion_${operationId}_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now())}.pdf';

      final fileBytes = await _generateInventoryOperationPdf(
        operation: operation,
        items: items,
        almacenNombre: almacenNombre,
        clienteNombre: clienteNombre,
      );

      const mimeType = 'application/pdf';

      if (kIsWeb) {
        try {
          _downloadFileWeb(fileBytes, fileName, mimeType);
        } catch (webError) {
          print('Error específico de descarga web: $webError');
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Problema de compatibilidad del navegador. Intenta con Edge o actualiza tu navegador.',
                ),
                backgroundColor: Colors.orange,
                duration: Duration(seconds: 5),
              ),
            );
          }
          return;
        }
      } else {
        await _saveOrShareFile(
          context,
          bytes: fileBytes,
          fileName: fileName,
          mimeType: mimeType,
          subject: 'Operación de Inventario - $operationId',
          text:
              'Comprobante de operación de inventario generado el ${DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now())}',
        );
      }

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('PDF generado exitosamente'),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      print('Error al exportar operación a PDF: $e');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al generar el PDF: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  /// Exporta la lista de productos de un almacén y zona específica
  Future<void> exportInventoryProducts({
    required BuildContext context,
    required String warehouseName,
    required String zoneName,
    required List<InventoryProduct> products,
    required ExportFormat format,
  }) async {
    try {
      final fileName = _generateFileName(warehouseName, zoneName, format);

      late Uint8List fileBytes;
      late String mimeType;

      switch (format) {
        case ExportFormat.pdf:
          fileBytes = await _generatePDF(warehouseName, zoneName, products);
          mimeType = 'application/pdf';
          break;
        case ExportFormat.excel:
          fileBytes = await _generateExcel(warehouseName, zoneName, products);
          mimeType =
              'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
          break;
      }

      // Manejar descarga según la plataforma
      if (kIsWeb) {
        // Descarga directa en web con manejo de errores mejorado
        try {
          _downloadFileWeb(fileBytes, fileName, mimeType);
        } catch (webError) {
          print('Error específico de descarga web: $webError');
          // Mostrar mensaje específico para problemas de navegador
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Problema de compatibilidad del navegador. Intenta con Edge o actualiza tu navegador.',
                ),
                backgroundColor: Colors.orange,
                duration: const Duration(seconds: 5),
                action: SnackBarAction(
                  label: 'Reintentar',
                  onPressed: () =>
                      _downloadFileWeb(fileBytes, fileName, mimeType),
                ),
              ),
            );
          }
          return; // Salir temprano si hay error web
        }
      } else {
        await _saveOrShareFile(
          context,
          bytes: fileBytes,
          fileName: fileName,
          mimeType: mimeType,
          subject: 'Inventario - $warehouseName - $zoneName',
          text:
              'Reporte de inventario generado el ${DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now())}',
        );
      }

      // Mostrar mensaje de éxito
      if (context.mounted) {
        final message = kIsWeb
            ? 'Archivo ${format.displayName} descargado exitosamente'
            : 'Archivo ${format.displayName} generado y compartido exitosamente';

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(message),
            backgroundColor: Colors.green,
            duration: const Duration(seconds: 3),
          ),
        );
      }
    } catch (e) {
      print('Error al exportar: $e');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al generar el archivo: $e'),
            backgroundColor: Colors.red,
            duration: const Duration(seconds: 5),
          ),
        );
      }
    }
  }

  /// Genera el nombre del archivo basado en los parámetros
  String _generateFileName(
    String warehouseName,
    String zoneName,
    ExportFormat format,
  ) {
    final now = DateTime.now();
    final dateStr = DateFormat('yyyyMMdd_HHmmss').format(now);
    final cleanWarehouse = _cleanFileName(warehouseName);
    final cleanZone = _cleanFileName(zoneName);

    return 'Inventario_${cleanWarehouse}_${cleanZone}_$dateStr.${format.extension}';
  }

  /// Limpia el nombre del archivo de caracteres especiales
  String _cleanFileName(String name) {
    return name
        .replaceAll(RegExp(r'[^\w\s-]'), '')
        .replaceAll(RegExp(r'\s+'), '_')
        .trim();
  }

  /// Genera un archivo PDF con el inventario
  Future<Uint8List> _generatePDF(
    String warehouseName,
    String zoneName,
    List<InventoryProduct> products,
  ) async {
    final pdf = pw.Document();
    final now = DateTime.now();
    final dateFormatter = DateFormat('dd/MM/yyyy');
    final timeFormatter = DateFormat('HH:mm');

    // Cargar fuentes Unicode
    final regularFont = await _getRegularFont();
    final boldFont = await _getBoldFont();

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(32),
        build: (pw.Context context) {
          return [
            // Encabezado
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                // Título principal
                pw.Text(
                  'REPORTE DE INVENTARIO',
                  style: pw.TextStyle(fontSize: 24, font: boldFont),
                ),
                pw.SizedBox(height: 8),

                // Subtítulo con almacén
                pw.Text(
                  'Almacén: $warehouseName',
                  style: pw.TextStyle(fontSize: 18, font: boldFont),
                ),
                pw.SizedBox(height: 4),

                // Subtítulo con zona/área
                pw.Text(
                  'Área: $zoneName',
                  style: pw.TextStyle(fontSize: 16, font: regularFont),
                ),
                pw.SizedBox(height: 16),

                // Información adicional
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text(
                      'Total de productos: ${products.length}',
                      style: pw.TextStyle(fontSize: 12, font: regularFont),
                    ),
                    pw.Text(
                      'Generado por: $_appName',
                      style: pw.TextStyle(fontSize: 12, font: regularFont),
                    ),
                  ],
                ),
                pw.SizedBox(height: 24),
              ],
            ),

            // Tabla de productos
            pw.Table(
              border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
              columnWidths: {
                0: const pw.FlexColumnWidth(2.5), // Nombre
                1: const pw.FlexColumnWidth(1.5), // SKU
                2: const pw.FlexColumnWidth(1.5), // Cant. Inicial
                3: const pw.FlexColumnWidth(1.5), // Entradas
                4: const pw.FlexColumnWidth(1.5), // Extracciones
                5: const pw.FlexColumnWidth(1.5), // Ventas
                6: const pw.FlexColumnWidth(1.5), // Cant. Final
              },
              children: [
                // Encabezado de la tabla
                pw.TableRow(
                  decoration: const pw.BoxDecoration(color: PdfColors.grey200),
                  children: [
                    _buildTableHeader('Nombre del Producto', font: boldFont),
                    _buildTableHeader('SKU', font: boldFont),
                    _buildTableHeader('Cantidad Inicial', font: boldFont),
                    _buildTableHeader('Entradas', font: boldFont),
                    _buildTableHeader('Extracciones', font: boldFont),
                    _buildTableHeader('Ventas', font: boldFont),
                    _buildTableHeader('Cantidad Final', font: boldFont),
                  ],
                ),

                // Filas de productos
                ...products.map((product) {
                  // Calcular movimientos basados en los datos disponibles
                  final entradas =
                      0.0; // Por ahora 0, se puede calcular si hay datos de movimientos
                  final extracciones =
                      0.0; // Por ahora 0, se puede calcular si hay datos de movimientos
                  final ventas = product.cantidadInicial > product.cantidadFinal
                      ? product.cantidadInicial - product.cantidadFinal
                      : 0.0; // Diferencia como aproximación de ventas

                  return pw.TableRow(
                    children: [
                      _buildTableCell(
                        product.nombreProducto,
                        font: regularFont,
                      ),
                      _buildTableCell(product.skuProducto, font: regularFont),
                      _buildTableCell(
                        product.cantidadInicial.toStringAsFixed(0),
                        font: regularFont,
                      ),
                      _buildTableCell(
                        entradas.toStringAsFixed(0),
                        font: regularFont,
                      ),
                      _buildTableCell(
                        extracciones.toStringAsFixed(0),
                        font: regularFont,
                      ),
                      _buildTableCell(
                        ventas.toStringAsFixed(0),
                        font: regularFont,
                      ),
                      _buildTableCell(
                        product.cantidadFinal.toStringAsFixed(0),
                        font: regularFont,
                      ),
                    ],
                  );
                }),
              ],
            ),

            pw.SizedBox(height: 24),

            // Resumen
            pw.Container(
              padding: const pw.EdgeInsets.all(12),
              decoration: pw.BoxDecoration(
                border: pw.Border.all(color: PdfColors.grey400),
                borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                    'RESUMEN',
                    style: pw.TextStyle(fontSize: 14, font: boldFont),
                  ),
                  pw.SizedBox(height: 8),
                  pw.Text(
                    '• Total de productos: ${products.length}',
                    style: pw.TextStyle(font: regularFont),
                  ),
                  pw.Text(
                    '• Productos con stock: ${products.where((p) => p.cantidadFinal > 0).length}',
                    style: pw.TextStyle(font: regularFont),
                  ),
                  pw.Text(
                    '• Productos sin stock: ${products.where((p) => p.cantidadFinal <= 0).length}',
                    style: pw.TextStyle(font: regularFont),
                  ),
                  pw.Text(
                    // FASE 3 presentaciones: no se puede decir "unidades".
                    // Las filas vienen por presentación, así que este total
                    // suma Cajas con Unidades. Se declara el alcance real.
                    '• Stock total: ${products.fold<double>(0, (sum, p) => sum + p.cantidadFinal).toStringAsFixed(0)} en ${products.length} línea(s) de presentación',
                    style: pw.TextStyle(font: regularFont),
                  ),
                ],
              ),
            ),
          ];
        },
        footer: (pw.Context context) {
          return pw.Container(
            alignment: pw.Alignment.centerRight,
            margin: const pw.EdgeInsets.only(top: 16),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.end,
              children: [
                pw.Text(
                  'Fecha: ${dateFormatter.format(now)} - ${timeFormatter.format(now)}',
                  style: pw.TextStyle(
                    fontSize: 10,
                    color: PdfColors.grey600,
                    font: regularFont,
                  ),
                ),
                pw.Text(
                  'Página ${context.pageNumber} de ${context.pagesCount}',
                  style: pw.TextStyle(
                    fontSize: 10,
                    color: PdfColors.grey600,
                    font: regularFont,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );

    return pdf.save();
  }

  Future<Uint8List> _generateCommercialOfferPdf({
    required String storeName,
    String? storeAddress,
    String? storeLocation,
    required String currencyCode,
    required String offerTitle,
    required DateTime issuedAt,
    String? clientName,
    String? observations,
    required List<Map<String, dynamic>> products,
  }) async {
    final pdf = pw.Document();
    final dateFormatter = DateFormat('dd/MM/yyyy');
    final timeFormatter = DateFormat('HH:mm');

    final regularFont = await _getRegularFont();
    final boldFont = await _getBoldFont();

    double total = 0.0;
    for (final p in products) {
      final qty = (p['cantidad'] as num?)?.toDouble() ?? 0.0;
      final unitPrice = (p['precio_unitario'] as num?)?.toDouble() ?? 0.0;
      total += qty * unitPrice;
    }

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(32),
        build: (pw.Context context) {
          final headerLines = <pw.Widget>[];
          headerLines.add(
            pw.Text(
              storeName,
              style: pw.TextStyle(fontSize: 18, font: boldFont),
            ),
          );

          if (storeAddress != null && storeAddress.trim().isNotEmpty) {
            headerLines.add(
              pw.Text(
                storeAddress,
                style: pw.TextStyle(fontSize: 10, font: regularFont),
              ),
            );
          }

          if (storeLocation != null && storeLocation.trim().isNotEmpty) {
            headerLines.add(
              pw.Text(
                storeLocation,
                style: pw.TextStyle(fontSize: 10, font: regularFont),
              ),
            );
          }

          headerLines.add(pw.SizedBox(height: 12));
          headerLines.add(
            pw.Text(
              offerTitle,
              style: pw.TextStyle(fontSize: 22, font: boldFont),
            ),
          );
          headerLines.add(pw.SizedBox(height: 6));
          headerLines.add(
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  'Fecha: ${dateFormatter.format(issuedAt)}',
                  style: pw.TextStyle(fontSize: 10, font: regularFont),
                ),
                pw.Text(
                  'Hora: ${timeFormatter.format(issuedAt)}',
                  style: pw.TextStyle(fontSize: 10, font: regularFont),
                ),
              ],
            ),
          );
          headerLines.add(pw.SizedBox(height: 16));

          final infoLines = <pw.Widget>[];
          if (clientName != null && clientName.trim().isNotEmpty) {
            infoLines.add(
              pw.Text(
                'Cliente: ${clientName.trim()}',
                style: pw.TextStyle(fontSize: 11, font: regularFont),
              ),
            );
          }
          infoLines.add(
            pw.Text(
              'Moneda: $currencyCode',
              style: pw.TextStyle(fontSize: 11, font: regularFont),
            ),
          );

          if (observations != null && observations.trim().isNotEmpty) {
            infoLines.add(pw.SizedBox(height: 6));
            infoLines.add(
              pw.Text(
                'Observaciones: ${observations.trim()}',
                style: pw.TextStyle(fontSize: 10, font: regularFont),
              ),
            );
          }

          final tableRows = <pw.TableRow>[];
          tableRows.add(
            pw.TableRow(
              decoration: const pw.BoxDecoration(color: PdfColors.grey200),
              children: [
                _buildTableHeader('Producto', font: boldFont),
                _buildTableHeader('SKU', font: boldFont),
                _buildTableHeader('Cant.', font: boldFont),
                _buildTableHeader('Precio', font: boldFont),
                _buildTableHeader('Importe', font: boldFont),
              ],
            ),
          );

          for (final p in products) {
            final name = (p['denominacion'] ?? '').toString();
            final sku = (p['sku_producto'] ?? '').toString();
            final description =
                (p['descripcion']?.toString().isNotEmpty == true)
                ? p['descripcion'].toString()
                : (p['descripcion_corta']?.toString().isNotEmpty == true)
                ? p['descripcion_corta'].toString()
                : '';
            final qty = (p['cantidad'] as num?)?.toDouble() ?? 0.0;
            final unitPrice = (p['precio_unitario'] as num?)?.toDouble() ?? 0.0;
            final lineTotal = qty * unitPrice;

            final productCell = pw.Container(
              padding: const pw.EdgeInsets.all(6),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                    name.isEmpty ? 'Producto' : name,
                    style: pw.TextStyle(fontSize: 9, font: regularFont),
                  ),
                  if (description.isNotEmpty)
                    pw.Padding(
                      padding: const pw.EdgeInsets.only(top: 2),
                      child: pw.Text(
                        description,
                        style: pw.TextStyle(
                          fontSize: 8,
                          font: regularFont,
                          color: PdfColors.grey700,
                        ),
                      ),
                    ),
                ],
              ),
            );

            tableRows.add(
              pw.TableRow(
                children: [
                  productCell,
                  _buildTableCell(sku, font: regularFont),
                  _buildTableCell(
                    qty == qty.roundToDouble()
                        ? qty.toStringAsFixed(0)
                        : qty.toStringAsFixed(2),
                    font: regularFont,
                  ),
                  _buildTableCell(
                    '$currencyCode ${unitPrice.toStringAsFixed(2)}',
                    font: regularFont,
                  ),
                  _buildTableCell(
                    '$currencyCode ${lineTotal.toStringAsFixed(2)}',
                    font: regularFont,
                  ),
                ],
              ),
            );
          }

          return [
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                ...headerLines,
                if (infoLines.isNotEmpty) ...[
                  pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: infoLines,
                  ),
                  pw.SizedBox(height: 16),
                ],
                pw.Table(
                  border: pw.TableBorder.all(
                    color: PdfColors.grey400,
                    width: 0.5,
                  ),
                  columnWidths: {
                    0: const pw.FlexColumnWidth(3.2),
                    1: const pw.FlexColumnWidth(1.5),
                    2: const pw.FlexColumnWidth(1.0),
                    3: const pw.FlexColumnWidth(1.4),
                    4: const pw.FlexColumnWidth(1.4),
                  },
                  children: tableRows,
                ),
                pw.SizedBox(height: 16),
                pw.Container(
                  alignment: pw.Alignment.centerRight,
                  child: pw.Container(
                    padding: const pw.EdgeInsets.all(10),
                    decoration: pw.BoxDecoration(
                      border: pw.Border.all(color: PdfColors.grey400),
                      borderRadius: const pw.BorderRadius.all(
                        pw.Radius.circular(4),
                      ),
                    ),
                    child: pw.Row(
                      mainAxisSize: pw.MainAxisSize.min,
                      children: [
                        pw.Text(
                          'TOTAL: ',
                          style: pw.TextStyle(fontSize: 12, font: boldFont),
                        ),
                        pw.Text(
                          '$currencyCode ${total.toStringAsFixed(2)}',
                          style: pw.TextStyle(fontSize: 12, font: boldFont),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ];
        },
        footer: (pw.Context context) {
          return pw.Container(
            alignment: pw.Alignment.centerRight,
            margin: const pw.EdgeInsets.only(top: 16),
            child: pw.Text(
              'Página ${context.pageNumber} de ${context.pagesCount}',
              style: pw.TextStyle(
                fontSize: 10,
                color: PdfColors.grey600,
                font: regularFont,
              ),
            ),
          );
        },
      ),
    );

    return pdf.save();
  }

  /// Genera un archivo Excel con el inventario
  Future<Uint8List> _generateExcel(
    String warehouseName,
    String zoneName,
    List<InventoryProduct> products,
  ) async {
    final excel = Excel.createExcel();
    excel.delete('Sheet1');
    final sheet = excel['Inventario'];

    // Configurar el ancho de las columnas (incluyendo SKU)
    sheet.setColumnWidth(0, 25); // Nombre
    sheet.setColumnWidth(1, 15); // SKU
    sheet.setColumnWidth(2, 15); // Cantidad Inicial
    sheet.setColumnWidth(3, 12); // Entradas
    sheet.setColumnWidth(4, 12); // Extracciones
    sheet.setColumnWidth(5, 12); // Ventas
    sheet.setColumnWidth(6, 15); // Cantidad Final

    int currentRow = 0;

    // Título principal
    final titleCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    titleCell.value = TextCellValue('REPORTE DE INVENTARIO');
    titleCell.cellStyle = CellStyle(
      bold: true,
      fontSize: 16,
      horizontalAlign: HorizontalAlign.Left,
    );
    currentRow += 2;

    // Información del almacén y zona
    final warehouseCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    warehouseCell.value = TextCellValue('Almacén: $warehouseName');
    warehouseCell.cellStyle = CellStyle(bold: true, fontSize: 14);
    currentRow++;

    final zoneCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    zoneCell.value = TextCellValue('Área: $zoneName');
    zoneCell.cellStyle = CellStyle(bold: true, fontSize: 12);
    currentRow += 2;

    // Información adicional
    final infoCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    infoCell.value = TextCellValue('Total de productos: ${products.length}');
    currentRow++;

    final dateCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    dateCell.value = TextCellValue(
      'Fecha: ${DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now())}',
    );
    currentRow += 2;

    // Encabezados de la tabla (incluyendo SKU)
    final headers = [
      'Nombre del Producto',
      'SKU',
      'Cantidad Inicial',
      'Entradas',
      'Extracciones',
      'Ventas',
      'Cantidad Final',
    ];

    for (int i = 0; i < headers.length; i++) {
      final cell = sheet.cell(
        CellIndex.indexByColumnRow(columnIndex: i, rowIndex: currentRow),
      );
      cell.value = TextCellValue(headers[i]);
      cell.cellStyle = CellStyle(
        bold: true,
        backgroundColorHex: ExcelColor.grey50,
        horizontalAlign: HorizontalAlign.Center,
      );
    }
    currentRow++;

    // Datos de los productos (nuevas 6 columnas solicitadas)
    for (final product in products) {
      // Calcular movimientos basados en los datos disponibles
      final entradas =
          0.0; // Por ahora 0, se puede calcular si hay datos de movimientos
      final extracciones =
          0.0; // Por ahora 0, se puede calcular si hay datos de movimientos
      final ventas = product.cantidadInicial > product.cantidadFinal
          ? product.cantidadInicial - product.cantidadFinal
          : 0.0; // Diferencia como aproximación de ventas

      final rowData = [
        product.nombreProducto,
        product.skuProducto,
        product.cantidadInicial.toStringAsFixed(0),
        entradas.toStringAsFixed(0),
        extracciones.toStringAsFixed(0),
        ventas.toStringAsFixed(0),
        product.cantidadFinal.toStringAsFixed(0),
      ];

      for (int i = 0; i < rowData.length; i++) {
        final cell = sheet.cell(
          CellIndex.indexByColumnRow(columnIndex: i, rowIndex: currentRow),
        );
        cell.value = TextCellValue(rowData[i]);

        // Aplicar color basado en el stock
        if (i == 6) {
          // Columna de cantidad final (índice 6)
          final cantidad = product.cantidadFinal;
          if (cantidad <= 0) {
            cell.cellStyle = CellStyle(backgroundColorHex: ExcelColor.red);
          } else if (cantidad <= 10) {
            cell.cellStyle = CellStyle(backgroundColorHex: ExcelColor.orange);
          } else {
            cell.cellStyle = CellStyle(backgroundColorHex: ExcelColor.green);
          }
        }
      }
      currentRow++;
    }

    // Resumen al final
    currentRow += 2;
    final summaryCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    summaryCell.value = TextCellValue('RESUMEN');
    summaryCell.cellStyle = CellStyle(bold: true, fontSize: 14);
    currentRow++;

    final summaryData = [
      'Total de productos: ${products.length}',
      'Productos con stock: ${products.where((p) => p.cantidadFinal > 0).length}',
      'Productos sin stock: ${products.where((p) => p.cantidadFinal <= 0).length}',
      // FASE 3 presentaciones: ver nota en el PDF. Cada fila es una
      // presentación distinta; sumarlas no da "unidades" de nada.
      'Stock total: ${products.fold<double>(0, (sum, p) => sum + p.cantidadFinal).toStringAsFixed(0)} en ${products.length} línea(s) de presentación',
    ];

    for (final summary in summaryData) {
      final cell = sheet.cell(
        CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
      );
      cell.value = TextCellValue(summary);
      currentRow++;
    }

    // excel.encode() devuelve List<int>, convertimos a Uint8List
    return Uint8List.fromList(excel.encode()!);
  }

  /// Construye una celda de encabezado para la tabla PDF
  pw.Widget _buildTableHeader(String text, {PdfColor? color, pw.Font? font}) {
    return pw.Container(
      padding: const pw.EdgeInsets.all(8),
      child: pw.Text(
        text,
        style: pw.TextStyle(fontSize: 10, font: font, color: color),
        textAlign: pw.TextAlign.center,
      ),
    );
  }

  /// Construye una celda de datos para la tabla PDF
  pw.Widget _buildTableCell(
    String text, {
    pw.Font? font,
    pw.TextAlign align = pw.TextAlign.center,
  }) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(vertical: 6, horizontal: 6),
      alignment: align == pw.TextAlign.left
          ? pw.Alignment.centerLeft
          : align == pw.TextAlign.right
          ? pw.Alignment.centerRight
          : pw.Alignment.center,
      child: pw.Text(
        text,
        style: pw.TextStyle(fontSize: 9, font: font),
        textAlign: align,
        softWrap: true,
      ),
    );
  }

  /// Genera un archivo Excel para inventario simple
  Future<String?> generateInventoryExcel({
    required List<Map<String, dynamic>> inventoryData,
    required String warehouseName,
    DateTime? filterDate,
  }) async {
    try {
      final excel = Excel.createExcel();
      excel.delete('Sheet1');
      final sheet = excel['Inventario'];

      // Configurar el ancho de las columnas
      sheet.setColumnWidth(0, 25); // Nombre
      sheet.setColumnWidth(1, 15); // Stock Disponible
      sheet.setColumnWidth(2, 15); // Cantidad Inicial
      sheet.setColumnWidth(3, 15); // Cantidad Final
      sheet.setColumnWidth(4, 15); // Precio Venta
      sheet.setColumnWidth(5, 15); // Costo Promedio

      int currentRow = 0;

      // Título principal
      final titleCell = sheet.cell(
        CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
      );
      titleCell.value = TextCellValue('REPORTE DE INVENTARIO');
      titleCell.cellStyle = CellStyle(
        bold: true,
        fontSize: 16,
        horizontalAlign: HorizontalAlign.Left,
      );
      currentRow += 2;

      // Información del almacén
      final warehouseCell = sheet.cell(
        CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
      );
      warehouseCell.value = TextCellValue('Almacén: $warehouseName');
      warehouseCell.cellStyle = CellStyle(bold: true, fontSize: 14);
      currentRow++;

      // Fecha del filtro o histórico
      final dateCell = sheet.cell(
        CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
      );
      final dateStr = filterDate != null
          ? 'Fecha: ${DateFormat('dd/MM/yyyy').format(filterDate)}'
          : 'Período: Histórico';
      dateCell.value = TextCellValue(dateStr);
      dateCell.cellStyle = CellStyle(bold: true, fontSize: 12);
      currentRow += 2;

      // Agrupar por almacén y ubicación usando método común
      final groupedData = _groupInventoryData(inventoryData);

      // Generar contenido por almacén y ubicación
      for (final almacenEntry in groupedData.entries) {
        final almacenName = almacenEntry.key;

        // Título del almacén
        final almacenTitleCell = sheet.cell(
          CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
        );
        almacenTitleCell.value = TextCellValue('ALMACÉN: $almacenName');
        almacenTitleCell.cellStyle = CellStyle(
          bold: true,
          fontSize: 14,
          backgroundColorHex: ExcelColor.blue,
        );
        currentRow += 2;

        for (final ubicacionEntry in almacenEntry.value.entries) {
          final ubicacionName = ubicacionEntry.key;
          final productos = ubicacionEntry.value;

          // Subtítulo de ubicación
          final ubicacionTitleCell = sheet.cell(
            CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
          );
          ubicacionTitleCell.value = TextCellValue('Ubicación: $ubicacionName');
          ubicacionTitleCell.cellStyle = CellStyle(
            bold: true,
            fontSize: 12,
            backgroundColorHex: ExcelColor.lightBlue,
          );
          currentRow += 1;

          // Encabezados de la tabla
          final includeLote = productos.any(
            (p) => p['lote'] != null || p['fecha_vencimiento'] != null,
          );
          final headers = [
            'Nombre',
            'Cantidad Final',
            'Cantidad Inicial',
            'Vendido',
            'Precio Venta',
            'Costo Promedio',
            if (includeLote) 'Lote',
            if (includeLote) 'Fecha Vencimiento',
          ];

          for (int i = 0; i < headers.length; i++) {
            final cell = sheet.cell(
              CellIndex.indexByColumnRow(columnIndex: i, rowIndex: currentRow),
            );
            cell.value = TextCellValue(headers[i]);
            cell.cellStyle = CellStyle(
              bold: true,
              backgroundColorHex: ExcelColor.grey50,
              horizontalAlign: HorizontalAlign.Center,
            );
          }
          currentRow++;

          // Datos de los productos
          for (final producto in productos) {
            final rowData = [
              producto['nombre_producto']?.toString() ?? 'Sin nombre',
              (producto['stock_disponible'] ?? 0).toString(),
              (producto['cantidad_inicial'] ?? 0).toString(),
              ((producto['cantidad_inicial'] ?? 0) -
                      (producto['stock_disponible'] ?? 0))
                  .toString(),
              '\$${(producto['precio_venta'] ?? 0).toStringAsFixed(2)}',
              '\$${(producto['costo_promedio'] ?? 0).toStringAsFixed(2)}',
              if (includeLote) producto['lote']?.toString() ?? '',
              if (includeLote)
                  producto['fecha_vencimiento']?.toString() ?? '',
            ];

            for (int i = 0; i < rowData.length; i++) {
              final cell = sheet.cell(
                CellIndex.indexByColumnRow(
                  columnIndex: i,
                  rowIndex: currentRow,
                ),
              );
              cell.value = TextCellValue(rowData[i]);

              // No color coding for stock levels
            }
            currentRow++;
          }

          currentRow += 1; // Espacio entre ubicaciones
        }

        currentRow += 1; // Espacio entre almacenes
      }

      // Guardar archivo
      final directory = await getApplicationDocumentsDirectory();
      final fileName =
          'inventario_${_cleanFileName(warehouseName)}_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now())}.xlsx';
      final file = File('${directory.path}/$fileName');

      final bytes = excel.encode();
      if (bytes != null) {
        await file.writeAsBytes(bytes);
        return file.path;
      }

      return null;
    } catch (e) {
      print('Error generando Excel: $e');
      rethrow;
    }
  }

  /// Genera un archivo PDF para inventario simple
  Future<String?> generateInventoryPdf({
    required List<Map<String, dynamic>> inventoryData,
    required String warehouseName,
    DateTime? filterDate,
  }) async {
    try {
      final pdf = pw.Document();
      final now = DateTime.now();
      final dateFormatter = DateFormat('dd/MM/yyyy');
      final timeFormatter = DateFormat('HH:mm');

      // Cargar fuentes Unicode
      final regularFont = await _getRegularFont();
      final boldFont = await _getBoldFont();

      // Agrupar por almacén y ubicación usando método común
      final groupedData = _groupInventoryData(inventoryData);

      pdf.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(32),
          build: (pw.Context context) {
            final widgets = <pw.Widget>[];

            // Encabezado
            widgets.add(
              pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                    'REPORTE DE INVENTARIO',
                    style: pw.TextStyle(fontSize: 24, font: boldFont),
                  ),
                  pw.SizedBox(height: 8),
                  pw.Text(
                    'Almacén: $warehouseName',
                    style: pw.TextStyle(fontSize: 18, font: boldFont),
                  ),
                  pw.SizedBox(height: 4),
                  pw.Text(
                    filterDate != null
                        ? 'Fecha: ${dateFormatter.format(filterDate)}'
                        : 'Período: Histórico',
                    style: pw.TextStyle(fontSize: 16, font: regularFont),
                  ),
                  pw.SizedBox(height: 16),
                  pw.Text(
                    'Total de productos: ${inventoryData.length}',
                    style: pw.TextStyle(fontSize: 12, font: regularFont),
                  ),
                  pw.SizedBox(height: 24),
                ],
              ),
            );

            // Contenido por almacén y ubicación
            for (final almacenEntry in groupedData.entries) {
              final almacenName = almacenEntry.key;

              widgets.add(
                pw.Container(
                  width: double.infinity,
                  padding: const pw.EdgeInsets.all(8),
                  decoration: pw.BoxDecoration(
                    color: PdfColors.blue100,
                    border: pw.Border.all(color: PdfColors.blue),
                  ),
                  child: pw.Text(
                    'ALMACÉN: $almacenName',
                    style: pw.TextStyle(fontSize: 14, font: boldFont),
                  ),
                ),
              );

              widgets.add(pw.SizedBox(height: 8));

              for (final ubicacionEntry in almacenEntry.value.entries) {
                final ubicacionName = ubicacionEntry.key;
                final productos = ubicacionEntry.value;

                widgets.add(
                  pw.Container(
                    width: double.infinity,
                    padding: const pw.EdgeInsets.all(6),
                    decoration: pw.BoxDecoration(
                      color: PdfColors.grey200,
                      border: pw.Border.all(color: PdfColors.grey400),
                    ),
                    child: pw.Text(
                      'Ubicación: $ubicacionName',
                      style: pw.TextStyle(fontSize: 12, font: boldFont),
                    ),
                  ),
                );

                widgets.add(pw.SizedBox(height: 4));

                // Tabla de productos
                widgets.add(
                  pw.Table(
                    border: pw.TableBorder.all(
                      color: PdfColors.grey400,
                      width: 0.5,
                    ),
                    columnWidths: {
                      0: const pw.FlexColumnWidth(3), // Nombre
                      1: const pw.FlexColumnWidth(1.5), // Stock Disponible
                      2: const pw.FlexColumnWidth(1.5), // Cant. Inicial
                      3: const pw.FlexColumnWidth(1.5), // Cant. Final
                      4: const pw.FlexColumnWidth(1.5), // Precio Venta
                      5: const pw.FlexColumnWidth(1.5), // Costo Promedio
                    },
                    children: [
                      // Encabezado de la tabla
                      pw.TableRow(
                        decoration: const pw.BoxDecoration(
                          color: PdfColors.grey200,
                        ),
                        children: [
                          _buildTableHeader('Nombre', font: boldFont),
                          _buildTableHeader('Cantidad final', font: boldFont),
                          _buildTableHeader('Cant. Inicial', font: boldFont),
                          _buildTableHeader('Vendido', font: boldFont),
                          _buildTableHeader('Precio Venta', font: boldFont),
                          _buildTableHeader('Costo Promedio', font: boldFont),
                        ],
                      ),

                      // Filas de productos
                      ...productos.map(
                        (producto) => pw.TableRow(
                          children: [
                            _buildTableCell(
                              producto['nombre_producto']?.toString() ??
                                  'Sin nombre',
                              font: regularFont,
                            ),
                            _buildTableCell(
                              (producto['stock_disponible'] ?? 0).toString(),
                              font: regularFont,
                            ),
                            _buildTableCell(
                              (producto['cantidad_inicial'] ?? 0).toString(),
                              font: regularFont,
                            ),
                            _buildTableCell(
                              ((producto['cantidad_inicial'] ?? 0) -
                                      (producto['stock_disponible'] ?? 0))
                                  .toString(),
                              font: regularFont,
                            ),
                            _buildTableCell(
                              '\$${(producto['precio_venta'] ?? 0).toStringAsFixed(2)}',
                              font: regularFont,
                            ),
                            _buildTableCell(
                              '\$${(producto['costo_promedio'] ?? 0).toStringAsFixed(2)}',
                              font: regularFont,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );

                widgets.add(pw.SizedBox(height: 16));
              }
            }

            return widgets;
          },
          footer: (pw.Context context) {
            return pw.Container(
              alignment: pw.Alignment.centerRight,
              margin: const pw.EdgeInsets.only(top: 16),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.end,
                children: [
                  pw.Text(
                    'Fecha: ${dateFormatter.format(now)} - ${timeFormatter.format(now)}',
                    style: pw.TextStyle(
                      fontSize: 10,
                      color: PdfColors.grey600,
                      font: regularFont,
                    ),
                  ),
                  pw.Text(
                    'Página ${context.pageNumber} de ${context.pagesCount}',
                    style: pw.TextStyle(
                      fontSize: 10,
                      color: PdfColors.grey600,
                      font: regularFont,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      );

      // Guardar archivo
      final directory = await getApplicationDocumentsDirectory();
      final fileName =
          'inventario_${_cleanFileName(warehouseName)}_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now())}.pdf';
      final file = File('${directory.path}/$fileName');

      final bytes = await pdf.save();
      await file.writeAsBytes(bytes);

      return file.path;
    } catch (e) {
      print('Error generando PDF: $e');
      rethrow;
    }
  }

  /// Exporta inventario simple y lo comparte directamente
  Future<void> exportInventorySimple({
    required BuildContext context,
    required List<Map<String, dynamic>> inventoryData,
    required String warehouseName,
    DateTime? filterDateFrom,
    DateTime? filterDateTo,
    required String format,
    bool includeSku = false,
    bool includeNombreCorto = false,
    bool includeMarca = false,
    bool includeDescripcionCorta = false,
    bool includeDescripcion = false,
    bool includePrecios = false,
    bool includePrecioVenta = false,
    bool includeReservado = false,
    bool includePresentacion = false,
    bool includeValorInventarioCosto = false,
    bool includeDisponible = false,
    String reportTitle = 'REPORTE DE INVENTARIO',
    String filePrefix = 'inventario',
  }) async {
    try {
      final now = DateTime.now();
      final dateStr = DateFormat('yyyyMMdd_HHmmss').format(now);
      final cleanWarehouse = _cleanFileName(warehouseName);

      late Uint8List fileBytes;
      late String mimeType;
      late String fileName;

      if (format == 'excel') {
        // Generar Excel con páginas separadas por almacén y ubicación
        fileBytes = await _generateSimpleExcel(
          warehouseName,
          inventoryData,
          filterDateFrom: filterDateFrom,
          filterDateTo: filterDateTo,
          includeSku: includeSku,
          includeNombreCorto: includeNombreCorto,
          includeMarca: includeMarca,
          includeDescripcionCorta: includeDescripcionCorta,
          includeDescripcion: includeDescripcion,
          includePrecios: includePrecios,
          includePrecioVenta: includePrecioVenta,
          includeReservado: includeReservado,
          includePresentacion: includePresentacion,
          includeValorInventarioCosto: includeValorInventarioCosto,
          includeDisponible: includeDisponible,
        );
        mimeType =
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
        fileName = '${filePrefix}_${cleanWarehouse}_$dateStr.xlsx';
      } else {
        // Generar PDF
        final pdf = pw.Document();
        final dateFormatter = DateFormat('dd/MM/yyyy');
        final timeFormatter = DateFormat('HH:mm');

        // Cargar fuentes Unicode
        final regularFont = await _getRegularFont();
        final boldFont = await _getBoldFont();

        // Agrupar por almacén y ubicación usando método común
        final groupedDataPdf = _groupInventoryData(inventoryData);

        // Crear PDF completo siempre (sin verificación de cantidad)
        pdf.addPage(
          pw.MultiPage(
            pageFormat: PdfPageFormat.a4,
            margin: const pw.EdgeInsets.all(32),
            build: (pw.Context context) {
              final widgets = <pw.Widget>[];

              // Encabezado
              widgets.add(
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      reportTitle,
                      style: pw.TextStyle(fontSize: 24, font: boldFont),
                    ),
                    pw.SizedBox(height: 8),
                    pw.Text(
                      'Almacén: $warehouseName',
                      style: pw.TextStyle(fontSize: 18, font: boldFont),
                    ),
                    pw.SizedBox(height: 4),
                    pw.Text(
                      _buildPeriodText(
                        filterDateFrom,
                        filterDateTo,
                        dateFormatter,
                        now,
                      ),
                      style: pw.TextStyle(fontSize: 16, font: regularFont),
                    ),
                    pw.SizedBox(height: 4),
                    pw.Text(
                      'Fecha de consulta: ${dateFormatter.format(now)} - ${timeFormatter.format(now)}',
                      style: pw.TextStyle(fontSize: 12, font: regularFont),
                    ),
                    pw.SizedBox(height: 16),
                    pw.Text(
                      'Total de productos: ${inventoryData.length}',
                      style: pw.TextStyle(fontSize: 12, font: regularFont),
                    ),
                    pw.SizedBox(height: 24),
                  ],
                ),
              );

              // Contenido limitado por almacén y ubicación
              for (final almacenEntry in groupedDataPdf.entries) {
                final almacenName = almacenEntry.key;

                widgets.add(
                  pw.Container(
                    width: double.infinity,
                    padding: const pw.EdgeInsets.all(8),
                    decoration: pw.BoxDecoration(
                      color: PdfColors.blue100,
                      border: pw.Border.all(color: PdfColors.blue300),
                    ),
                    child: pw.Text(
                      'ALMACÉN: $almacenName',
                      style: pw.TextStyle(fontSize: 14, font: boldFont),
                    ),
                  ),
                );

                widgets.add(pw.SizedBox(height: 8));

                for (final ubicacionEntry in almacenEntry.value.entries) {
                  final ubicacionName = ubicacionEntry.key;
                  final productos = ubicacionEntry.value;

                  widgets.add(
                    pw.Container(
                      width: double.infinity,
                      padding: const pw.EdgeInsets.all(6),
                      decoration: pw.BoxDecoration(
                        color: PdfColors.grey200,
                        border: pw.Border.all(color: PdfColors.grey400),
                      ),
                      child: pw.Text(
                        'Ubicación: $ubicacionName',
                        style: pw.TextStyle(fontSize: 12, font: boldFont),
                      ),
                    ),
                  );

                  widgets.add(pw.SizedBox(height: 4));

                  // Tabla de productos con columnas dinámicas
                  widgets.add(
                    _buildDynamicTable(
                      productos,
                      regularFont,
                      boldFont,
                      includeSku: includeSku,
                      includeNombreCorto: includeNombreCorto,
                      includeMarca: includeMarca,
                      includeDescripcionCorta: includeDescripcionCorta,
                      includeDescripcion: includeDescripcion,
                      includePrecios: includePrecios,
                      includePrecioVenta: includePrecioVenta,
                      includeReservado: includeReservado,
                      includePresentacion: includePresentacion,
                      includeValorInventarioCosto: includeValorInventarioCosto,
                      includeDisponible: includeDisponible,
                    ),
                  );

                  widgets.add(pw.SizedBox(height: 16));
                }
              }

              return widgets;
            },
            footer: (pw.Context context) {
              return pw.Container(
                alignment: pw.Alignment.centerRight,
                margin: const pw.EdgeInsets.only(top: 16),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text(
                      'Fecha de consulta: ${dateFormatter.format(now)} - ${timeFormatter.format(now)}',
                      style: pw.TextStyle(
                        fontSize: 10,
                        color: PdfColors.grey600,
                        font: regularFont,
                      ),
                    ),
                    pw.Text(
                      'Página ${context.pageNumber} de ${context.pagesCount}',
                      style: pw.TextStyle(
                        fontSize: 10,
                        color: PdfColors.grey600,
                        font: regularFont,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        );

        fileBytes = await pdf.save();
        mimeType = 'application/pdf';
        fileName = '${filePrefix}_${cleanWarehouse}_$dateStr.pdf';
      }

      // Manejar descarga según la plataforma
      if (kIsWeb) {
        // Descarga directa en web con manejo de errores mejorado
        try {
          _downloadFileWeb(fileBytes, fileName, mimeType);
        } catch (webError) {
          print('Error específico de descarga web: $webError');
          // Mostrar mensaje específico para problemas de navegador
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Problema de compatibilidad del navegador. Intenta con Edge o actualiza tu navegador.',
                ),
                backgroundColor: Colors.orange,
                duration: const Duration(seconds: 5),
                action: SnackBarAction(
                  label: 'Reintentar',
                  onPressed: () =>
                      _downloadFileWeb(fileBytes, fileName, mimeType),
                ),
              ),
            );
          }
          return; // Salir temprano si hay error web
        }
      } else {
        await _saveOrShareFile(
          context,
          bytes: fileBytes,
          fileName: fileName,
          mimeType: mimeType,
          subject: 'Inventario - $warehouseName',
          text:
              'Reporte de inventario generado el ${DateFormat('dd/MM/yyyy HH:mm').format(now)}',
        );
      }

      // Mostrar mensaje de éxito
      if (context.mounted) {
        final message = kIsWeb
            ? 'Archivo ${format.toUpperCase()} descargado exitosamente'
            : 'Archivo ${format.toUpperCase()} generado y compartido exitosamente';

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(message),
            backgroundColor: AppColors.success,
            duration: const Duration(seconds: 3),
          ),
        );
      }
    } catch (e) {
      print('Error al exportar inventario simple: $e');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al generar el archivo: $e'),
            backgroundColor: AppColors.error,
            duration: const Duration(seconds: 5),
          ),
        );
      }
      rethrow;
    }
  }

  /// Exporta una lista de precios (o el catálogo como plantilla) a Excel.
  ///
  /// Columnas del contrato §6: `id_producto, sku, nombre, precio_usd,
  /// precio_cup_referencia`. Al importar solo se leen las dos primeras columnas
  /// útiles (`id_producto` y `precio_usd`); el resto es informativo.
  /// Exporta el flujo de operaciones de un isotanque (recepciones, ventas,
  /// mermas y existencia inicial) en un archivo Excel (.xlsx).
  Future<void> exportIsotanqueFlujoExcel({
    required BuildContext context,
    required String isotanque,
    required String producto,
    required String sku,
    required String unidad,
    required double existenciaTeorica,
    required double recibidoTotal,
    required double vendidoTotal,
    required double mermadoTotal,
    required double inicialTotal,
    required List<Map<String, dynamic>> movimientos,
  }) async {
    final ahora = DateTime.now();
    final marca = DateFormat('yyyyMMdd_HHmmss').format(ahora);
    final nombre = _cleanFileName('${isotanque}_$producto');
    final fileName = 'Flujo_isotanque_${nombre}_$marca.xlsx';
    const mimeType =
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';

    try {
      final excel = Excel.createExcel();
      const hojaNombre = 'Flujo Operaciones';
      final defaultSheet = excel.getDefaultSheet();
      if (defaultSheet != null && defaultSheet != hojaNombre) {
        excel.rename(defaultSheet, hojaNombre);
      }
      final sheet = excel[hojaNombre];

      sheet.appendRow([
        TextCellValue('Flujo de Operaciones — Isotanque $isotanque'),
      ]);
      sheet.appendRow([
        TextCellValue('Producto'),
        TextCellValue(producto),
        TextCellValue('SKU'),
        TextCellValue(sku.isEmpty ? '—' : sku),
      ]);
      sheet.appendRow([
        TextCellValue('Generado'),
        TextCellValue(DateFormat('dd/MM/yyyy HH:mm').format(ahora)),
        TextCellValue('Unidad'),
        TextCellValue(unidad),
      ]);
      sheet.appendRow([TextCellValue('')]);
      sheet.appendRow([
        TextCellValue('Existencia teórica'),
        DoubleCellValue(existenciaTeorica),
        TextCellValue('Recibido'),
        DoubleCellValue(recibidoTotal),
        TextCellValue('Vendido'),
        DoubleCellValue(vendidoTotal),
        TextCellValue('Mermado'),
        DoubleCellValue(mermadoTotal),
        TextCellValue('Inicial'),
        DoubleCellValue(inicialTotal),
      ]);
      sheet.appendRow([TextCellValue('')]);
      sheet.appendRow([
        TextCellValue('Fecha'),
        TextCellValue('Tipo'),
        TextCellValue('Cantidad ($unidad)'),
        TextCellValue('Operación #'),
        TextCellValue('Estado'),
        TextCellValue('Autor'),
        TextCellValue('Nota'),
      ]);

      for (final m in movimientos) {
        sheet.appendRow([
          TextCellValue(m['fecha']?.toString() ?? '—'),
          TextCellValue(m['tipo']?.toString() ?? ''),
          DoubleCellValue((m['cantidad'] as num?)?.toDouble() ?? 0),
          TextCellValue(m['operacion']?.toString() ?? '—'),
          TextCellValue(m['estado']?.toString() ?? 'Activa'),
          TextCellValue(m['autor']?.toString() ?? ''),
          TextCellValue(m['nota']?.toString() ?? ''),
        ]);
      }

      final encoded = excel.encode();
      if (encoded == null) {
        throw Exception('No se pudo generar el archivo Excel');
      }
      final bytes = Uint8List.fromList(encoded);

      if (kIsWeb) {
        _downloadFileWeb(bytes, fileName, mimeType);
      } else {
        await _saveOrShareFile(
          context,
          bytes: bytes,
          fileName: fileName,
          mimeType: mimeType,
          subject: 'Flujo de operaciones — Isotanque $isotanque',
          text:
              'Generado el ${DateFormat('dd/MM/yyyy HH:mm').format(ahora)}',
        );
      }

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Reporte exportado (${movimientos.length} operaciones)',
            ),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al exportar reporte: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  // ── Rotación de productos ──────────────────────────────────────────────

  static List<String> _rotacionHeaders(int dias) => [
    'Producto',
    'SKU',
    'Categoría',
    'Stock',
    'Vendidas (${dias}d)',
    'Operaciones',
    'Rotación (${dias}d)',
    'Rotación/año',
    'Cobertura (días)',
    'Última venta',
    'Clasificación',
  ];

  static String _rotNum(dynamic v, String pattern) =>
      NumberFormat(pattern).format(_num(v));

  static String _rotNullableNum(dynamic v, String pattern) =>
      v == null ? '—' : NumberFormat(pattern).format(_num(v));

  static String _rotFecha(dynamic v) {
    final DateTime? f = switch (v) {
      DateTime dt => dt,
      String s => DateTime.tryParse(s),
      _ => null,
    };
    return f == null ? '—' : DateFormat('dd/MM/yyyy').format(f);
  }

  /// Exporta la rotación por producto (Excel o PDF) ya calculada por la
  /// pantalla: [filas] son mapas de `ProductRotation.toExportRow()`.
  Future<void> exportRotationReport({
    required BuildContext context,
    required String storeName,
    required int dias,
    required List<Map<String, dynamic>> filas,
    required String format,
    String resumenLinea = '',
  }) async {
    final ahora = DateTime.now();
    final marca = DateFormat('yyyyMMdd_HHmmss').format(ahora);
    final isPdf = format == 'pdf';
    final fileName =
        'Rotacion_productos_${dias}d_$marca.${isPdf ? 'pdf' : 'xlsx'}';
    final mimeType = isPdf
        ? 'application/pdf'
        : 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';

    try {
      final bytes = isPdf
          ? await generateRotationPdf(
              storeName: storeName,
              dias: dias,
              generatedAt: ahora,
              filas: filas,
              resumenLinea: resumenLinea,
            )
          : generateRotationExcel(
              storeName: storeName,
              dias: dias,
              generatedAt: ahora,
              filas: filas,
              resumenLinea: resumenLinea,
            );

      if (kIsWeb) {
        _downloadFileWeb(bytes, fileName, mimeType);
      } else {
        await _saveOrShareFile(
          context,
          bytes: bytes,
          fileName: fileName,
          mimeType: mimeType,
          subject: 'Rotación de productos — últimos $dias días',
          text:
              'Generado el ${DateFormat('dd/MM/yyyy HH:mm').format(ahora)}',
        );
      }

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Reporte de rotación exportado (${filas.length} productos)',
            ),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al exportar la rotación: $e'),
            backgroundColor: AppColors.error,
            duration: const Duration(seconds: 5),
          ),
        );
      }
    }
  }

  @visibleForTesting
  Uint8List generateRotationExcel({
    required String storeName,
    required int dias,
    required DateTime generatedAt,
    required List<Map<String, dynamic>> filas,
    String resumenLinea = '',
  }) {
    final excel = Excel.createExcel();
    const hoja = 'Rotación';
    final defaultSheet = excel.getDefaultSheet();
    if (defaultSheet != null && defaultSheet != hoja) {
      excel.rename(defaultSheet, hoja);
    }
    final sheet = excel[hoja];

    sheet.appendRow([
      TextCellValue('Rotación de productos — últimos $dias días'),
    ]);
    sheet.appendRow([
      TextCellValue('Tienda'),
      TextCellValue(storeName),
      TextCellValue('Generado'),
      TextCellValue(DateFormat('dd/MM/yyyy HH:mm').format(generatedAt)),
    ]);
    if (resumenLinea.isNotEmpty) {
      sheet.appendRow([TextCellValue(resumenLinea)]);
    }
    sheet.appendRow([TextCellValue('')]);

    final headerStyle = CellStyle(
      backgroundColorHex: ExcelColor.blue,
      fontColorHex: ExcelColor.white,
      bold: true,
    );
    final headers = _rotacionHeaders(dias);
    final headerRow = sheet.maxRows;
    sheet.appendRow([
      for (final h in headers) TextCellValue(h),
    ]);
    for (var c = 0; c < headers.length; c++) {
      sheet
          .cell(
            CellIndex.indexByColumnRow(columnIndex: c, rowIndex: headerRow),
          )
          .cellStyle = headerStyle;
    }

    for (final f in filas) {
      sheet.appendRow([
        TextCellValue(f['denominacion']?.toString() ?? ''),
        TextCellValue(f['sku']?.toString() ?? ''),
        TextCellValue(f['categoria']?.toString() ?? ''),
        DoubleCellValue(_num(f['stock_actual'])),
        DoubleCellValue(_num(f['unidades_vendidas'])),
        IntCellValue((_num(f['operaciones'])).toInt()),
        f['rotacion_periodo'] == null
            ? TextCellValue('—')
            : DoubleCellValue(_num(f['rotacion_periodo'])),
        f['rotacion_anual'] == null
            ? TextCellValue('—')
            : DoubleCellValue(_num(f['rotacion_anual'])),
        f['dias_cobertura'] == null
            ? TextCellValue('—')
            : DoubleCellValue(_num(f['dias_cobertura'])),
        TextCellValue(_rotFecha(f['ultima_venta'])),
        TextCellValue(f['clasificacion']?.toString() ?? ''),
      ]);
    }

    final encoded = excel.encode();
    if (encoded == null) {
      throw Exception('No se pudo generar el archivo Excel');
    }
    return Uint8List.fromList(encoded);
  }

  @visibleForTesting
  Future<Uint8List> generateRotationPdf({
    required String storeName,
    required int dias,
    required DateTime generatedAt,
    required List<Map<String, dynamic>> filas,
    String resumenLinea = '',
    pw.Font? regularFont,
    pw.Font? boldFont,
  }) async {
    regularFont ??= await _getRegularFont();
    boldFont ??= await _getBoldFont();
    final pdf = pw.Document();

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.all(28),
        theme: pw.ThemeData.withFont(base: regularFont, bold: boldFont),
        header: (_) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(
              'Rotación de productos — últimos $dias días',
              style: pw.TextStyle(
                font: boldFont,
                fontSize: 18,
                color: PdfColors.indigo700,
              ),
            ),
            pw.SizedBox(height: 4),
            pw.Text(
              '$storeName · ${DateFormat('dd/MM/yyyy HH:mm').format(generatedAt)}'
              '${resumenLinea.isEmpty ? '' : ' · $resumenLinea'}',
              style: pw.TextStyle(
                font: regularFont,
                fontSize: 9,
                color: PdfColors.grey700,
              ),
            ),
            pw.SizedBox(height: 12),
          ],
        ),
        footer: (context) => pw.Text(
          'Página ${context.pageNumber} de ${context.pagesCount}',
          style: pw.TextStyle(font: regularFont, fontSize: 8),
          textAlign: pw.TextAlign.center,
        ),
        build: (_) => [
          pw.TableHelper.fromTextArray(
            headers: _rotacionHeaders(dias),
            data: [
              for (final f in filas)
                [
                  f['denominacion']?.toString() ?? '',
                  f['sku']?.toString() ?? '',
                  f['categoria']?.toString() ?? '',
                  _rotNum(f['stock_actual'], '#,##0.##'),
                  _rotNum(f['unidades_vendidas'], '#,##0.##'),
                  _rotNum(f['operaciones'], '#,##0'),
                  _rotNullableNum(f['rotacion_periodo'], '#,##0.00'),
                  _rotNullableNum(f['rotacion_anual'], '#,##0.00'),
                  _rotNullableNum(f['dias_cobertura'], '#,##0'),
                  _rotFecha(f['ultima_venta']),
                  f['clasificacion']?.toString() ?? '',
                ],
            ],
            headerStyle: pw.TextStyle(
              font: boldFont,
              fontSize: 9,
              color: PdfColors.white,
            ),
            cellStyle: pw.TextStyle(font: regularFont, fontSize: 9),
            headerDecoration: const pw.BoxDecoration(
              color: PdfColors.indigo700,
            ),
            cellAlignments: const {
              3: pw.Alignment.centerRight,
              4: pw.Alignment.centerRight,
              5: pw.Alignment.centerRight,
              6: pw.Alignment.centerRight,
              7: pw.Alignment.centerRight,
            },
            border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
          ),
        ],
      ),
    );

    return pdf.save();
  }

  Future<void> exportPriceList({
    required BuildContext context,
    required String listaNombre,
    required List<Map<String, dynamic>> filas,
    bool comoPlantilla = false,
  }) async {
    final ahora = DateTime.now();
    final marca = DateFormat('yyyyMMdd_HHmmss').format(ahora);
    final nombre = _cleanFileName(listaNombre);
    final fileName = comoPlantilla
        ? 'Plantilla_catalogo_precios_$marca.xlsx'
        : 'Lista_precios_${nombre}_$marca.xlsx';
    const mimeType =
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';

    try {
      final bytes = _generatePriceListExcel(filas: filas);

      if (kIsWeb) {
        _downloadFileWeb(bytes, fileName, mimeType);
      } else {
        await _saveOrShareFile(
          context,
          bytes: bytes,
          fileName: fileName,
          mimeType: mimeType,
          subject: comoPlantilla
              ? 'Plantilla de listas de precios'
              : 'Lista de precios $listaNombre',
          text:
              'Generado el ${DateFormat('dd/MM/yyyy HH:mm').format(ahora)}',
        );
      }

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              comoPlantilla
                  ? 'Plantilla del catálogo generada (${filas.length} productos)'
                  : 'Lista exportada (${filas.length} productos)',
            ),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al exportar la lista de precios: $e'),
            backgroundColor: AppColors.error,
            duration: const Duration(seconds: 5),
          ),
        );
      }
      rethrow;
    }
  }

  /// Descarga el resultado de una importación con las filas rechazadas y su
  /// motivo, para corregirlas y reimportar sin perder el resto.
  Future<void> exportPriceListImportErrors({
    required BuildContext context,
    required String listaNombre,
    required List<Map<String, dynamic>> errores,
  }) async {
    final ahora = DateTime.now();
    final marca = DateFormat('yyyyMMdd_HHmmss').format(ahora);
    final fileName = 'Errores_importacion_${_cleanFileName(listaNombre)}_$marca.xlsx';
    const mimeType =
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
    try {
      final bytes = _generatePriceListImportErrorsExcel(errores);
      if (kIsWeb) {
        _downloadFileWeb(bytes, fileName, mimeType);
      } else {
        await _saveOrShareFile(
          context,
          bytes: bytes,
          fileName: fileName,
          mimeType: mimeType,
          subject: 'Errores de importación de la lista $listaNombre',
          text:
              'Generado el ${DateFormat('dd/MM/yyyy HH:mm').format(ahora)}',
        );
      }
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Errores exportados (${errores.length} filas)'),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al exportar los errores: $e'),
            backgroundColor: AppColors.error,
            duration: const Duration(seconds: 5),
          ),
        );
      }
      rethrow;
    }
  }

  /// Genera la hoja con la cabecera exacta que espera el importador.
  Uint8List _generatePriceListExcel({
    required List<Map<String, dynamic>> filas,
  }) {
    final book = Excel.createExcel();
    const hoja = 'Lista de precios';
    final defaultSheet = book.getDefaultSheet();
    if (defaultSheet != null) book.rename(defaultSheet, hoja);
    final sheet = book[hoja];
    sheet.setColumnWidth(0, 14);
    sheet.setColumnWidth(1, 20);
    sheet.setColumnWidth(2, 44);
    sheet.setColumnWidth(3, 14);
    sheet.setColumnWidth(4, 24);

    sheet.appendRow([
      TextCellValue('id_producto'),
      TextCellValue('sku'),
      TextCellValue('nombre'),
      TextCellValue('precio_usd'),
      TextCellValue('precio_cup_referencia'),
    ]);

    for (final fila in filas) {
      final id = fila['id_producto'];
      final usd = fila['precio_usd'];
      final cup = fila['precio_cup_referencia'];
      sheet.appendRow([
        IntCellValue(id is num ? id.toInt() : int.tryParse('$id') ?? 0),
        TextCellValue((fila['sku'] ?? '').toString()),
        TextCellValue((fila['nombre'] ?? '').toString()),
        if (usd is num) DoubleCellValue(usd.toDouble()) else TextCellValue(''),
        if (cup is num) DoubleCellValue(cup.toDouble()) else TextCellValue(''),
      ]);
    }

    final encoded = book.encode();
    if (encoded == null) {
      throw Exception('No se pudo generar el archivo Excel');
    }
    return Uint8List.fromList(encoded);
  }

  Uint8List _generatePriceListImportErrorsExcel(
    List<Map<String, dynamic>> errores,
  ) {
    final book = Excel.createExcel();
    const hoja = 'Errores';
    final defaultSheet = book.getDefaultSheet();
    if (defaultSheet != null) book.rename(defaultSheet, hoja);
    final sheet = book[hoja];
    sheet.setColumnWidth(0, 10);
    sheet.setColumnWidth(1, 16);
    sheet.setColumnWidth(2, 60);
    sheet.appendRow([
      TextCellValue('fila'),
      TextCellValue('id_producto'),
      TextCellValue('motivo'),
    ]);
    for (final error in errores) {
      final fila = error['fila'];
      sheet.appendRow([
        IntCellValue(fila is num ? fila.toInt() : int.tryParse('$fila') ?? 0),
        TextCellValue((error['id_producto'] ?? '').toString()),
        TextCellValue((error['motivo'] ?? '').toString()),
      ]);
    }
    final encoded = book.encode();
    if (encoded == null) {
      throw Exception('No se pudo generar el archivo Excel');
    }
    return Uint8List.fromList(encoded);
  }

  /// Descarga un archivo en web usando AnchorElement
  void _downloadFileWeb(Uint8List bytes, String fileName, String mimeType) {
    if (kIsWeb) {
      web_download.downloadFileWeb(bytes, fileName, mimeType);
    }
  }

  /// En nativo pregunta si guardar el archivo en el dispositivo o compartirlo.
  /// Guardar usa el selector del sistema (SAF) vía FilePicker; si el
  /// dispositivo no lo soporta cae a compartir. Devuelve false si el usuario
  /// canceló.
  Future<bool> _saveOrShareFile(
    BuildContext context, {
    required Uint8List bytes,
    required String fileName,
    required String mimeType,
    required String subject,
    String? text,
  }) async {
    final action = context.mounted
        ? await showDialog<String>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('Archivo generado'),
              content: const Text('¿Qué deseas hacer con el archivo?'),
              actions: [
                TextButton.icon(
                  onPressed: () => Navigator.pop(ctx, 'save'),
                  icon: const Icon(Icons.save_alt),
                  label: const Text('Guardar en dispositivo'),
                ),
                TextButton.icon(
                  onPressed: () => Navigator.pop(ctx, 'share'),
                  icon: const Icon(Icons.share),
                  label: const Text('Compartir'),
                ),
              ],
            ),
          )
        : 'share';
    if (action == null) return false;

    if (action == 'save') {
      final ext = fileName.contains('.')
          ? fileName.split('.').last.toLowerCase()
          : null;
      try {
        final savedPath = await FilePicker.platform.saveFile(
          dialogTitle: 'Guardar archivo',
          fileName: fileName,
          type: FileType.custom,
          allowedExtensions: ext != null ? [ext] : null,
          bytes: bytes,
        );
        if (savedPath != null && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Archivo guardado: $savedPath'),
              backgroundColor: AppColors.success,
              duration: const Duration(seconds: 5),
            ),
          );
        }
        return true;
      } catch (e) {
        // saveFile no soportado en este dispositivo → fallback a compartir
        print('saveFile no disponible, usando compartir: $e');
      }
    }

    final tempDir = await getTemporaryDirectory();
    final file = File('${tempDir.path}/$fileName');
    await file.writeAsBytes(bytes);
    await Share.shareXFiles(
      [XFile(file.path, mimeType: mimeType)],
      subject: subject,
      text: text,
    );
    return true;
  }

  /// Abre un archivo usando el visor predeterminado del sistema
  Future<void> openFile(String filePath) async {
    try {
      await Share.shareXFiles([XFile(filePath)]);
    } catch (e) {
      print('Error abriendo archivo: $e');
      rethrow;
    }
  }

  /// Helper method to build period text for date range display
  String _buildPeriodText(
    DateTime? filterDateFrom,
    DateTime? filterDateTo,
    DateFormat dateFormatter,
    DateTime now,
  ) {
    if (filterDateFrom != null && filterDateTo != null) {
      return 'Período consultado: ${dateFormatter.format(filterDateFrom)} - ${dateFormatter.format(filterDateTo)}';
    } else if (filterDateFrom != null) {
      return 'Período consultado: desde ${dateFormatter.format(filterDateFrom)}';
    } else if (filterDateTo != null) {
      return 'Período consultado: hasta ${dateFormatter.format(filterDateTo)}';
    } else {
      return 'Período consultado: Histórico';
    }
  }

  /// Método común para agrupar datos de inventario por almacén y ubicación.
  /// Deduplica por id_producto dentro de cada ubicación conservando la primera
  /// ocurrencia (el RPC puede devolver varias filas para el mismo producto
  /// cuando existen múltiples registros de inventario en la misma ubicación).
  Map<String, Map<String, List<Map<String, dynamic>>>> _groupInventoryData(
    List<Map<String, dynamic>> inventoryData,
  ) {
    // almacen -> ubicacion -> id_producto -> item (acumulado)
    final grouped = <String, Map<String, Map<String, Map<String, dynamic>>>>{};

    for (final item in inventoryData) {
      final almacen = item['almacen']?.toString() ?? 'Sin almacén';
      final ubicacion = item['ubicacion']?.toString() ?? 'Sin ubicación';
      final idUbicacion = item['id_ubicacion'];

      if (ubicacion == 'Sin ubicación' ||
          ubicacion == 'SIN UBICACIÓN' ||
          idUbicacion == null)
        continue;

      // Clave de deduplicación: producto + presentación + variante
      final idProducto = item['id_producto']?.toString() ?? '';
      final idPres = (item['id_presentacion'] ?? item['inv_id_presentacion'])
              ?.toString() ??
          '0';
      final idVar = (item['id_variante'] ?? item['inv_id_variante'])
              ?.toString() ??
          '0';
      final idOpc = item['id_opcion_variante']?.toString() ?? '0';
      final dedupKey = '${idProducto}_${idPres}_${idVar}_$idOpc';

      grouped.putIfAbsent(almacen, () => {});
      grouped[almacen]!.putIfAbsent(ubicacion, () => {});

      // Si ya existe, ignorar el duplicado (conservar la primera ocurrencia)
      if (!grouped[almacen]![ubicacion]!.containsKey(dedupKey)) {
        grouped[almacen]![ubicacion]![dedupKey] = Map<String, dynamic>.from(
          item,
        );
      }
    }

    // Convertir estructura interna a la forma de salida esperada
    final result = <String, Map<String, List<Map<String, dynamic>>>>{};
    for (final almacenEntry in grouped.entries) {
      result[almacenEntry.key] = {};
      for (final ubicacionEntry in almacenEntry.value.entries) {
        result[almacenEntry.key]![ubicacionEntry.key] = ubicacionEntry
            .value
            .values
            .toList();
      }
    }
    return result;
  }

  /// Convierte datos Map a InventoryProduct para usar la misma estructura que PDF
  List<InventoryProduct> _convertMapDataToInventoryProducts(
    List<Map<String, dynamic>> inventoryData,
  ) {
    return inventoryData.map((item) {
      return InventoryProduct(
        id: int.tryParse(item['id']?.toString() ?? '0') ?? 0,
        idProducto: int.tryParse(item['id_producto']?.toString() ?? '0') ?? 0,
        skuProducto: item['sku_producto']?.toString() ?? '',
        nombreProducto: item['nombre_producto']?.toString() ?? 'Sin nombre',
        denominacionCorta: item['denominacion_corta']?.toString(),
        nombreComercial: item['nombre_comercial']?.toString(),
        descripcion: item['descripcion']?.toString(),
        descripcionCorta: item['descripcion_corta']?.toString(),
        idCategoria: int.tryParse(item['id_categoria']?.toString() ?? '0') ?? 0,
        categoria: item['categoria']?.toString() ?? '',
        idSubcategoria:
            int.tryParse(item['id_subcategoria']?.toString() ?? '0') ?? 0,
        subcategoria: item['subcategoria']?.toString() ?? '',
        idTienda: int.tryParse(item['id_tienda']?.toString() ?? '0') ?? 0,
        tienda: item['tienda']?.toString() ?? '',
        idAlmacen: int.tryParse(item['id_almacen']?.toString() ?? '0') ?? 0,
        almacen: item['almacen']?.toString() ?? '',
        idUbicacion: int.tryParse(item['id_ubicacion']?.toString() ?? '0') ?? 0,
        ubicacion: item['ubicacion']?.toString() ?? '',
        idVariante: int.tryParse(item['id_variante']?.toString() ?? ''),
        variante: item['variante']?.toString() ?? '',
        idOpcionVariante: int.tryParse(
          item['id_opcion_variante']?.toString() ?? '',
        ),
        opcionVariante: item['opcion_variante']?.toString() ?? '',
        idPresentacion: int.tryParse(item['id_presentacion']?.toString() ?? ''),
        presentacion: item['presentacion']?.toString() ?? 'N/A',
        cantidadInicial:
            double.tryParse(item['cantidad_inicial']?.toString() ?? '0') ?? 0,
        cantidadFinal:
            double.tryParse(item['cantidad_final']?.toString() ?? '0') ?? 0,
        entradasPeriodo:
            double.tryParse(item['entradas_periodo']?.toString() ?? '0') ?? 0,
        extraccionesPeriodo:
            double.tryParse(item['extracciones_periodo']?.toString() ?? '0') ??
            0,
        ventasPeriodo:
            double.tryParse(item['ventas_periodo']?.toString() ?? '0') ?? 0,
        stockDisponible:
            double.tryParse(
                  item['stock_disponible']?.toString() ??
                      item['cantidad_final']?.toString() ??
                      '0',
                ) ??
                0,
        stockReservado:
            double.tryParse(
                  item['stock_reservado']?.toString() ??
                      item['cantidad_reservada']?.toString() ??
                      '0',
                ) ??
                0,
        stockDisponibleAjustado:
            double.tryParse(
                  item['stock_disponible_ajustado']?.toString() ??
                      item['cantidad_final']?.toString() ??
                      '0',
                ) ??
                0,
        esVendible:
            item['es_vendible'] == true ||
            item['es_vendible']?.toString().toLowerCase() == 'true',
        esInventariable:
            item['es_inventariable'] == true ||
            item['es_inventariable']?.toString().toLowerCase() == 'true',
        esElaborado:
            item['es_elaborado'] == true ||
            item['es_elaborado']?.toString().toLowerCase() == 'true',
        precioVenta: double.tryParse(item['precio_venta']?.toString() ?? '0'),
        costoPromedio: double.tryParse(
          item['costo_promedio']?.toString() ?? '0',
        ),
        margenActual: double.tryParse(item['margen_actual']?.toString() ?? '0'),
        clasificacionAbc:
            int.tryParse(item['clasificacion_abc']?.toString() ?? '0') ?? 0,
        abcDescripcion: item['abc_descripcion']?.toString() ?? '',
        fechaUltimaActualizacion:
            DateTime.tryParse(
              item['fecha_ultima_actualizacion']?.toString() ?? '',
            ) ??
            DateTime.now(),
        totalCount: int.tryParse(item['total_count']?.toString() ?? '0') ?? 0,
      );
    }).toList();
  }

  /// Genera Excel con páginas separadas por almacén y ubicación
  Future<Uint8List> _generateSimpleExcel(
    String warehouseName,
    List<Map<String, dynamic>> inventoryData, {
    DateTime? filterDateFrom,
    DateTime? filterDateTo,
    bool includeSku = false,
    bool includeNombreCorto = false,
    bool includeMarca = false,
    bool includeDescripcionCorta = false,
    bool includeDescripcion = false,
    bool includePrecios = false,
    bool includePrecioVenta = false,
    bool includeReservado = false,
    bool includePresentacion = false,
    bool includeValorInventarioCosto = false,
    bool includeDisponible = false,
  }) async {
    final excel = Excel.createExcel();

    // Eliminar la hoja por defecto
    excel.delete('Sheet1');

    // Agrupar datos por almacén y ubicación usando método común
    final groupedData = _groupInventoryData(inventoryData);

    final periodText = _buildPeriodText(
      filterDateFrom,
      filterDateTo,
      DateFormat('dd/MM/yyyy'),
      DateTime.now(),
    );
    final consultaText =
        'Fecha de consulta: ${DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now())}';

    // Crear una página de resumen general
    _createSummarySheet(
      excel,
      warehouseName,
      inventoryData,
      periodText: periodText,
      consultaText: consultaText,
    );

    // Crear una página para cada almacén-ubicación
    for (final almacenEntry in groupedData.entries) {
      final almacenName = almacenEntry.key;
      final ubicaciones = almacenEntry.value;

      for (final ubicacionEntry in ubicaciones.entries) {
        final ubicacionName = ubicacionEntry.key;
        final productos = ubicacionEntry.value;

        // Convertir a InventoryProduct para usar la misma lógica
        final inventoryProducts = _convertMapDataToInventoryProducts(productos);

        // Crear nombre de hoja (limitado a 31 caracteres por Excel)
        final sheetName = _createSheetName(almacenName, ubicacionName);

        // Crear la hoja
        final sheet = excel[sheetName];
        _populateSheet(
          sheet,
          almacenName,
          ubicacionName,
          inventoryProducts,
          rawData: productos,
          periodText: periodText,
          consultaText: consultaText,
          includeSku: includeSku,
          includeNombreCorto: includeNombreCorto,
          includeMarca: includeMarca,
          includeDescripcionCorta: includeDescripcionCorta,
          includeDescripcion: includeDescripcion,
          includePrecios: includePrecios,
          includePrecioVenta: includePrecioVenta,
          includeReservado: includeReservado,
          includePresentacion: includePresentacion,
          includeValorInventarioCosto: includeValorInventarioCosto,
          includeDisponible: includeDisponible,
        );
      }
    }

    return Uint8List.fromList(excel.encode()!);
  }

  /// Crea una hoja de resumen general
  void _createSummarySheet(
    Excel excel,
    String warehouseName,
    List<Map<String, dynamic>> inventoryData, {
    String? periodText,
    String? consultaText,
  }) {
    final sheet = excel['RESUMEN GENERAL'];

    // Configurar anchos de columna
    sheet.setColumnWidth(0, 25);
    sheet.setColumnWidth(1, 25);
    sheet.setColumnWidth(2, 15);
    sheet.setColumnWidth(3, 15);

    int currentRow = 0;

    // Título principal
    final titleCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    titleCell.value = TextCellValue('RESUMEN GENERAL DE INVENTARIO');
    titleCell.cellStyle = CellStyle(bold: true, fontSize: 16);
    currentRow += 2;

    // Información general
    final warehouseCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    warehouseCell.value = TextCellValue('Almacén: $warehouseName');
    warehouseCell.cellStyle = CellStyle(bold: true, fontSize: 14);
    currentRow++;

    if (periodText != null) {
      final periodCell = sheet.cell(
        CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
      );
      periodCell.value = TextCellValue(periodText);
      currentRow++;
    }

    final dateCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    dateCell.value = TextCellValue(
      consultaText ??
          'Fecha de consulta: ${DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now())}',
    );
    currentRow += 2;

    // Agrupar datos para el resumen
    final groupedData = _groupInventoryData(inventoryData);

    // Encabezados de resumen
    final headers = ['Almacén', 'Ubicación', 'Total Productos', 'Con Stock'];
    for (int i = 0; i < headers.length; i++) {
      final cell = sheet.cell(
        CellIndex.indexByColumnRow(columnIndex: i, rowIndex: currentRow),
      );
      cell.value = TextCellValue(headers[i]);
      cell.cellStyle = CellStyle(
        bold: true,
        backgroundColorHex: ExcelColor.grey50,
      );
    }
    currentRow++;

    // Datos del resumen
    for (final almacenEntry in groupedData.entries) {
      final almacenName = almacenEntry.key;
      final ubicaciones = almacenEntry.value;

      for (final ubicacionEntry in ubicaciones.entries) {
        final ubicacionName = ubicacionEntry.key;
        final productos = ubicacionEntry.value;
        final inventoryProducts = _convertMapDataToInventoryProducts(productos);

        final rowData = [
          almacenName,
          ubicacionName,
          inventoryProducts.length.toString(),
          inventoryProducts.where((p) => p.cantidadFinal > 0).length.toString(),
        ];

        for (int i = 0; i < rowData.length; i++) {
          final cell = sheet.cell(
            CellIndex.indexByColumnRow(columnIndex: i, rowIndex: currentRow),
          );
          cell.value = TextCellValue(rowData[i]);
        }
        currentRow++;
      }
    }

    // Totales generales
    currentRow += 2;
    final totalProducts = inventoryData.length;
    final convertedProducts = _convertMapDataToInventoryProducts(inventoryData);
    final productsWithStock = convertedProducts
        .where((p) => p.cantidadFinal > 0)
        .length;

    final totalCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    totalCell.value = TextCellValue('TOTALES GENERALES');
    totalCell.cellStyle = CellStyle(bold: true, fontSize: 14);
    currentRow++;

    final totalProductsCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    totalProductsCell.value = TextCellValue(
      '• Total de productos: $totalProducts',
    );
    currentRow++;

    final stockProductsCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    stockProductsCell.value = TextCellValue(
      '• Productos con stock: $productsWithStock',
    );
    currentRow++;

    final noStockProductsCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    noStockProductsCell.value = TextCellValue(
      '• Productos sin stock: ${totalProducts - productsWithStock}',
    );
  }

  /// Crea un nombre de hoja válido para Excel
  String _createSheetName(String almacen, String ubicacion) {
    // Excel limita los nombres de hoja a 31 caracteres
    final combined = '${almacen}_$ubicacion';
    if (combined.length <= 31) {
      return combined;
    }

    // Truncar manteniendo información importante
    final maxAlmacenLength = 15;
    final maxUbicacionLength = 15;

    final truncatedAlmacen = almacen.length > maxAlmacenLength
        ? almacen.substring(0, maxAlmacenLength)
        : almacen;
    final truncatedUbicacion = ubicacion.length > maxUbicacionLength
        ? ubicacion.substring(0, maxUbicacionLength)
        : ubicacion;

    return '${truncatedAlmacen}_$truncatedUbicacion';
  }

  double _inventoryValorTotalCostoUsd(
    Map<String, dynamic> producto, {
    double? cantidadFinal,
  }) {
    final qty =
        cantidadFinal ??
        (double.tryParse(producto['cantidad_final']?.toString() ?? '0') ?? 0);
    final costoUsd =
        (producto['precio_costo_usd'] as num?)?.toDouble() ??
        double.tryParse(producto['precio_costo_usd']?.toString() ?? '') ??
        0;
    return (producto['valor_total_costo_usd'] as num?)?.toDouble() ??
        double.tryParse(producto['valor_total_costo_usd']?.toString() ?? '') ??
        (costoUsd * qty);
  }

  double _inventoryValorTotalCostoCup(
    Map<String, dynamic> producto, {
    double? cantidadFinal,
  }) {
    final qty =
        cantidadFinal ??
        (double.tryParse(producto['cantidad_final']?.toString() ?? '0') ?? 0);
    final costoCup =
        (producto['precio_costo_cup'] as num?)?.toDouble() ??
        double.tryParse(producto['precio_costo_cup']?.toString() ?? '') ??
        0;
    return (producto['valor_total_costo_cup'] as num?)?.toDouble() ??
        double.tryParse(producto['valor_total_costo_cup']?.toString() ?? '') ??
        (costoCup * qty);
  }

  /// Puebla una hoja con datos de inventario
  void _populateSheet(
    Sheet sheet,
    String almacenName,
    String ubicacionName,
    List<InventoryProduct> products, {
    List<Map<String, dynamic>>? rawData,
    String? periodText,
    String? consultaText,
    bool includeSku = false,
    bool includeNombreCorto = false,
    bool includeMarca = false,
    bool includeDescripcionCorta = false,
    bool includeDescripcion = false,
    bool includePrecios = false,
    bool includePrecioVenta = false,
    bool includeReservado = false,
    bool includeValorInventarioCosto = false,
    bool includePresentacion = false,
    bool includeDisponible = false,
  }) {
    // Crear lista de encabezados dinámicamente
    final headers = <String>['Nombre'];

    if (includePresentacion) headers.add('Presentación');
    if (includeSku) headers.add('SKU');
    if (includeNombreCorto) headers.add('Nombre Corto');
    if (includeMarca) headers.add('Marca');
    if (includeDescripcionCorta) headers.add('Descripción Corta');
    if (includeDescripcion) headers.add('Descripción');

    final qtyColCount = includeValorInventarioCosto
        ? 1
        : (includeDisponible ? 7 : 6);
    if (includeValorInventarioCosto) {
      headers.add('Cant. Final');
    } else {
      headers.addAll([
        'Cant. Inicial',
        'Entradas',
        if (includeDisponible) 'Disponible',
        'Extracciones',
        'Ventas',
        'Pendiente',
        'Cant. Final',
      ]);
    }
    if (includePrecios) {
      headers.addAll([
        'Costo USD',
        'Costo CUP',
        'P.Venta USD',
        'P.Venta CUP',
        'Ganancia USD',
        'Ganancia CUP',
        '%Ganancia',
      ]);
    }
    if (includePrecioVenta && !includePrecios) {
      headers.addAll(['P.Venta USD', 'P.Venta CUP']);
    }
    if (includeValorInventarioCosto) {
      headers.addAll([
        'Precio Costo (USD)',
        'Valor Total Costo (USD)',
        'Precio Costo (CUP)',
        'Valor Total Costo (CUP)',
      ]);
    }

    // Configurar anchos de columna dinámicamente
    sheet.setColumnWidth(0, 30); // Nombre del Producto
    int currentCol = 1;

    if (includePresentacion) {
      sheet.setColumnWidth(currentCol, 20); // Presentación
      currentCol++;
    }

    if (includeSku) {
      sheet.setColumnWidth(currentCol, 15); // SKU
      currentCol++;
    }
    if (includeNombreCorto) {
      sheet.setColumnWidth(currentCol, 25); // Nombre Corto
      currentCol++;
    }
    if (includeMarca) {
      sheet.setColumnWidth(currentCol, 20); // Marca
      currentCol++;
    }
    if (includeDescripcionCorta) {
      sheet.setColumnWidth(currentCol, 30); // Descripción Corta
      currentCol++;
    }
    if (includeDescripcion) {
      sheet.setColumnWidth(currentCol, 40); // Descripción
      currentCol++;
    }

    // Columnas numéricas de cantidades
    for (int i = 0; i < qtyColCount; i++) {
      sheet.setColumnWidth(currentCol + i, 12);
    }
    if (includePrecios || includePrecioVenta) {
      for (int i = 0; i < (includePrecios ? 7 : 2); i++) {
        sheet.setColumnWidth(currentCol + qtyColCount + i, 13);
      }
    }
    if (includeValorInventarioCosto) {
      final base = currentCol + qtyColCount + (includePrecios ? 7 : (includePrecioVenta ? 2 : 0));
      for (int i = 0; i < 4; i++) {
        sheet.setColumnWidth(base + i, i.isEven ? 16 : 18);
      }
    }

    int currentRow = 0;

    // Título de la sección
    final titleCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    titleCell.value = TextCellValue('INVENTARIO DETALLADO');
    titleCell.cellStyle = CellStyle(bold: true, fontSize: 16);
    currentRow += 2;

    // Información del almacén y ubicación
    final almacenCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    almacenCell.value = TextCellValue('Almacén: $almacenName');
    almacenCell.cellStyle = CellStyle(bold: true, fontSize: 14);
    currentRow++;

    final ubicacionCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    ubicacionCell.value = TextCellValue('Ubicación: $ubicacionName');
    ubicacionCell.cellStyle = CellStyle(bold: true, fontSize: 14);
    currentRow++;

    if (periodText != null) {
      final periodCell = sheet.cell(
        CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
      );
      periodCell.value = TextCellValue(periodText);
      currentRow++;
    }

    final dateCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    dateCell.value = TextCellValue(
      consultaText ??
          'Fecha de consulta: ${DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now())}',
    );
    currentRow += 2;

    // Encabezados de la tabla
    for (int i = 0; i < headers.length; i++) {
      final cell = sheet.cell(
        CellIndex.indexByColumnRow(columnIndex: i, rowIndex: currentRow),
      );
      cell.value = TextCellValue(headers[i]);
      cell.cellStyle = CellStyle(
        bold: true,
        backgroundColorHex: ExcelColor.grey50,
        horizontalAlign: HorizontalAlign.Center,
      );
    }
    currentRow++;

    // Datos de los productos
    double sumValorTotalUsd = 0;
    double sumValorTotalCup = 0;
    final filasIpvPrecios = <Map<String, dynamic>>[];
    for (final product in products) {
      final rowData = <String>[product.nombreProducto];

      if (includePresentacion) {
        rowData.add(product.presentacion);
      }

      // Agregar columnas adicionales si están habilitadas
      if (includeSku) {
        rowData.add(product.skuProducto);
      }
      if (includeNombreCorto) {
        rowData.add(product.denominacionCorta ?? '');
      }
      if (includeMarca) {
        rowData.add(product.nombreComercial ?? '');
      }
      if (includeDescripcionCorta) {
        rowData.add(product.descripcionCorta ?? '');
      }
      if (includeDescripcion) {
        rowData.add(product.descripcion ?? '');
      }

      // Agregar columnas numéricas
      if (includeValorInventarioCosto) {
        rowData.add(product.cantidadFinal.toStringAsFixed(1));
      } else {
        String reservadoStr = '0.0';
        if (rawData != null) {
          final raw = rawData.firstWhere(
            (r) =>
                r['id_producto'] == product.idProducto &&
                (r['id_presentacion'] ?? 0) ==
                    (product.idPresentacion ?? 0) &&
                (r['id_ubicacion'] ?? 0) == product.idUbicacion,
            orElse: () => {},
          );
          reservadoStr =
              (double.tryParse(raw['cantidad_reservada']?.toString() ?? '0') ??
                      0)
                  .toStringAsFixed(1);
        }

        rowData.addAll([
          product.cantidadInicial.toStringAsFixed(1),
          (product.entradasPeriodo ?? 0).toStringAsFixed(1),
          if (includeDisponible)
            disponibleInventario(
              product.cantidadInicial,
              product.entradasPeriodo,
            ).toStringAsFixed(1),
          (product.extraccionesPeriodo ?? 0).toStringAsFixed(1),
          (product.ventasPeriodo ?? 0).toStringAsFixed(1),
          reservadoStr,
          product.cantidadFinal.toStringAsFixed(1),
        ]);
      }

      Map<String, dynamic> raw = const {};
      if (rawData != null) {
        raw = rawData.firstWhere(
          (r) =>
              r['id_producto'] == product.idProducto &&
              (r['id_presentacion'] ?? 0) == (product.idPresentacion ?? 0) &&
              (r['id_ubicacion'] ?? 0) == product.idUbicacion,
          orElse: () => {},
        );
      }

      if (includePrecioVenta && !includePrecios) {
        rowData.addAll([
          for (final key in ['precio_venta_usd_calc', 'precio_venta_cup_actual'])
            (raw[key] as num?)?.toStringAsFixed(2) ?? '—',
        ]);
      }
      if (includePrecios) {
        final _fmt2 = (dynamic v) =>
            (v as num?)?.toDouble().toStringAsFixed(2) ?? '0.00';
        final _fmt1 = (dynamic v) =>
            (v as num?)?.toDouble().toStringAsFixed(1) ?? '0.0';
        rowData.addAll([
          _fmt2(raw['precio_costo_usd']),
          _fmt2(raw['precio_costo_cup']),
          _fmt2(raw['precio_venta_usd_calc']),
          _fmt2(raw['precio_venta_cup_actual']),
          _fmt2(raw['ganancia_usd']),
          _fmt2(raw['ganancia_cup']),
          '${_fmt1(raw['ganancia_pct'])}%',
        ]);
        if (includeDisponible) {
          filasIpvPrecios.add({
            ...raw,
            'cantidad_final': product.cantidadFinal,
          });
        }
      }

      if (includeValorInventarioCosto && rawData != null) {
        final costoUsd =
            (raw['precio_costo_usd'] as num?)?.toDouble() ??
            double.tryParse(raw['precio_costo_usd']?.toString() ?? '') ??
            0;
        final costoCup =
            (raw['precio_costo_cup'] as num?)?.toDouble() ??
            double.tryParse(raw['precio_costo_cup']?.toString() ?? '') ??
            0;
        final valorTotalUsd =
            (raw['valor_total_costo_usd'] as num?)?.toDouble() ??
            double.tryParse(raw['valor_total_costo_usd']?.toString() ?? '') ??
            (costoUsd * product.cantidadFinal);
        final valorTotalCup =
            (raw['valor_total_costo_cup'] as num?)?.toDouble() ??
            double.tryParse(raw['valor_total_costo_cup']?.toString() ?? '') ??
            (costoCup * product.cantidadFinal);
        sumValorTotalUsd += valorTotalUsd;
        sumValorTotalCup += valorTotalCup;
        rowData.addAll([
          costoUsd.toStringAsFixed(2),
          valorTotalUsd.toStringAsFixed(2),
          costoCup.toStringAsFixed(2),
          valorTotalCup.toStringAsFixed(2),
        ]);
      }

      for (int i = 0; i < rowData.length; i++) {
        final cell = sheet.cell(
          CellIndex.indexByColumnRow(columnIndex: i, rowIndex: currentRow),
        );
        cell.value = TextCellValue(rowData[i]);
      }
      currentRow++;
    }

    if (includeValorInventarioCosto) {
      final totalsRow = List<String>.filled(headers.length, '');
      totalsRow[0] = 'TOTAL';
      totalsRow[headers.length - 3] = sumValorTotalUsd.toStringAsFixed(2);
      totalsRow[headers.length - 1] = sumValorTotalCup.toStringAsFixed(2);

      for (int i = 0; i < totalsRow.length; i++) {
        final cell = sheet.cell(
          CellIndex.indexByColumnRow(columnIndex: i, rowIndex: currentRow),
        );
        cell.value = TextCellValue(totalsRow[i]);
        if (totalsRow[i].isNotEmpty) {
          cell.cellStyle = CellStyle(
            bold: true,
            backgroundColorHex: ExcelColor.grey50,
          );
        }
      }
      currentRow++;
    } else if (includeDisponible && includePrecios) {
      final t = totalesIpvPrecios(filasIpvPrecios);
      final idx = indicesColumnasPrecioIpv(headers);
      final totalsRow = List<String>.filled(headers.length, '');
      totalsRow[0] = 'TOTAL';
      void put(int? i, double v) {
        if (i != null) totalsRow[i] = v.toStringAsFixed(2);
      }

      put(idx.costoUsd, t.costoUsd);
      put(idx.costoCup, t.costoCup);
      put(idx.ventaUsd, t.ventaUsd);
      put(idx.ventaCup, t.ventaCup);

      for (int i = 0; i < totalsRow.length; i++) {
        final cell = sheet.cell(
          CellIndex.indexByColumnRow(columnIndex: i, rowIndex: currentRow),
        );
        cell.value = TextCellValue(totalsRow[i]);
        if (totalsRow[i].isNotEmpty) {
          cell.cellStyle = CellStyle(
            bold: true,
            backgroundColorHex: ExcelColor.grey50,
          );
        }
      }
      currentRow++;
    }

    // Resumen de la ubicación
    currentRow += 2;
    final summaryCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    summaryCell.value = TextCellValue('RESUMEN DE UBICACIÓN');
    summaryCell.cellStyle = CellStyle(bold: true, fontSize: 14);
    currentRow++;

    final totalCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    totalCell.value = TextCellValue('• Total de productos: ${products.length}');
    currentRow++;

    final stockCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    stockCell.value = TextCellValue(
      '• Productos con stock: ${products.where((p) => p.cantidadFinal > 0).length}',
    );
    currentRow++;

    final noStockCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    noStockCell.value = TextCellValue(
      '• Productos sin stock: ${products.where((p) => p.cantidadFinal <= 0).length}',
    );
    currentRow++;

    final totalStockCell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: currentRow),
    );
    totalStockCell.value = TextCellValue(
      '• Stock total: ${products.fold<double>(0, (sum, p) => sum + p.cantidadFinal).toStringAsFixed(0)} en ${products.length} línea(s) de presentación',
    );
  }

  /// Construye una tabla PDF con columnas dinámicas
  pw.Widget _buildDynamicTable(
    List<Map<String, dynamic>> productos,
    pw.Font regularFont,
    pw.Font boldFont, {
    bool includeSku = false,
    bool includeNombreCorto = false,
    bool includeMarca = false,
    bool includeDescripcionCorta = false,
    bool includeDescripcion = false,
    bool includePrecios = false,
    bool includePrecioVenta = false,
    bool includeReservado = false,
    bool includePresentacion = false,
    bool includeValorInventarioCosto = false,
    bool includeDisponible = false,
  }) {
    // Crear lista de encabezados dinámicamente
    final headers = <String>['Nombre'];
    final columnWidths = <int, pw.TableColumnWidth>{
      0: const pw.FlexColumnWidth(2.5),
    };

    int columnIndex = 1;

    if (includePresentacion) {
      headers.add('Presentación');
      columnWidths[columnIndex] = const pw.FlexColumnWidth(1.2);
      columnIndex++;
    }

    if (includeSku) {
      headers.add('SKU');
      columnWidths[columnIndex] = const pw.FlexColumnWidth(1.5);
      columnIndex++;
    }
    if (includeNombreCorto) {
      headers.add('Nombre Corto');
      columnWidths[columnIndex] = const pw.FlexColumnWidth(2);
      columnIndex++;
    }
    if (includeMarca) {
      headers.add('Marca');
      columnWidths[columnIndex] = const pw.FlexColumnWidth(1.5);
      columnIndex++;
    }
    if (includeDescripcionCorta) {
      headers.add('Descripción Corta');
      columnWidths[columnIndex] = const pw.FlexColumnWidth(2);
      columnIndex++;
    }
    if (includeDescripcion) {
      headers.add('Descripción');
      columnWidths[columnIndex] = const pw.FlexColumnWidth(3);
      columnIndex++;
    }

    // Agregar columnas numéricas
    final qtyColCount = includeValorInventarioCosto
        ? 1
        : (includeDisponible ? 7 : 6);
    if (includeValorInventarioCosto) {
      headers.add('Cant. Fin');
    } else {
      headers.addAll([
        'Cant. Ini',
        'Entradas',
        if (includeDisponible) 'Disponible',
        'Extracc.',
        'Ventas',
        'Pendiente',
        'Cant. Fin',
      ]);
    }
    for (int i = 0; i < qtyColCount; i++) {
      columnWidths[columnIndex + i] = const pw.FlexColumnWidth(1);
    }
    if (includePrecios) {
      headers.addAll([
        'Costo USD',
        'Costo CUP',
        'P.Vta USD',
        'P.Vta CUP',
        'Gan. USD',
        'Gan. CUP',
        '%Gan.',
      ]);
      for (int i = 0; i < 7; i++) {
        columnWidths[columnIndex + qtyColCount + i] = const pw.FlexColumnWidth(
          1.1,
        );
      }
    }
    if (includePrecioVenta && !includePrecios) {
      headers.addAll(['P.Venta USD', 'P.Venta CUP']);
    }
    if (includeValorInventarioCosto) {
      headers.addAll([
        'P.Costo USD',
        'Val.Total USD',
        'P.Costo CUP',
        'Val.Total CUP',
      ]);
      final base = columnIndex + qtyColCount + (includePrecios ? 7 : (includePrecioVenta ? 2 : 0));
      for (int i = 0; i < 4; i++) {
        columnWidths[base + i] = const pw.FlexColumnWidth(1.2);
      }
    }

    double sumValorTotalUsd = 0;
    double sumValorTotalCup = 0;
    if (includeValorInventarioCosto) {
      for (final producto in productos) {
        sumValorTotalUsd += _inventoryValorTotalCostoUsd(producto);
        sumValorTotalCup += _inventoryValorTotalCostoCup(producto);
      }
    }
    final totalesIpv = includeDisponible && includePrecios
        ? totalesIpvPrecios(productos)
        : null;

    final productRows = productos.map((producto) {
      final rowData = <String>[
        producto['nombre_producto']?.toString() ?? 'Sin nombre',
      ];

      if (includePresentacion) {
        rowData.add(producto['presentacion']?.toString() ?? '');
      }

      // Agregar columnas adicionales si están habilitadas
      if (includeSku) {
        rowData.add(producto['sku_producto']?.toString() ?? '');
      }
      if (includeNombreCorto) {
        rowData.add(producto['denominacion_corta']?.toString() ?? '');
      }
      if (includeMarca) {
        rowData.add(producto['nombre_comercial']?.toString() ?? '');
      }
      if (includeDescripcionCorta) {
        rowData.add(producto['descripcion_corta']?.toString() ?? '');
      }
      if (includeDescripcion) {
        rowData.add(producto['descripcion']?.toString() ?? '');
      }

      // Agregar columnas numéricas
      if (includeValorInventarioCosto) {
        rowData.add(
          (double.tryParse(producto['cantidad_final']?.toString() ?? '0') ?? 0)
              .toStringAsFixed(1),
        );
      } else {
        rowData.addAll([
          (double.tryParse(producto['cantidad_inicial']?.toString() ?? '0') ??
                  0)
              .toStringAsFixed(1),
          (double.tryParse(producto['entradas_periodo']?.toString() ?? '0') ??
                  0)
              .toStringAsFixed(1),
          if (includeDisponible)
            disponibleInventario(
              double.tryParse(producto['cantidad_inicial']?.toString() ?? ''),
              double.tryParse(producto['entradas_periodo']?.toString() ?? ''),
            ).toStringAsFixed(1),
          (double.tryParse(
                    producto['extracciones_periodo']?.toString() ?? '0',
                  ) ??
                  0)
              .toStringAsFixed(1),
          (double.tryParse(producto['ventas_periodo']?.toString() ?? '0') ?? 0)
              .toStringAsFixed(1),
          (double.tryParse(producto['cantidad_reservada']?.toString() ?? '0') ??
                  0)
              .toStringAsFixed(1),
          (double.tryParse(producto['cantidad_final']?.toString() ?? '0') ?? 0)
              .toStringAsFixed(1),
        ]);
      }

      if (includePrecioVenta && !includePrecios) {
        rowData.addAll([
          for (final key in ['precio_venta_usd_calc', 'precio_venta_cup_actual'])
            (producto[key] as num?)?.toStringAsFixed(2) ?? '—',
        ]);
      }
      if (includePrecios) {
        final _f2 = (String k) =>
            (double.tryParse(producto[k]?.toString() ?? '0') ?? 0)
                .toStringAsFixed(2);
        rowData.addAll([
          _f2('precio_costo_usd'),
          _f2('precio_costo_cup'),
          _f2('precio_venta_usd_calc'),
          _f2('precio_venta_cup_actual'),
          _f2('ganancia_usd'),
          _f2('ganancia_cup'),
          '${(double.tryParse(producto['ganancia_pct']?.toString() ?? '0') ?? 0).toStringAsFixed(1)}%',
        ]);
      }

      if (includeValorInventarioCosto) {
        final cantidadFinal =
            double.tryParse(producto['cantidad_final']?.toString() ?? '0') ?? 0;
        final costoUsd =
            double.tryParse(producto['precio_costo_usd']?.toString() ?? '0') ??
            0;
        final costoCup =
            double.tryParse(producto['precio_costo_cup']?.toString() ?? '0') ??
            0;
        final valorTotalUsd =
            double.tryParse(
              producto['valor_total_costo_usd']?.toString() ?? '',
            ) ??
            (costoUsd * cantidadFinal);
        final valorTotalCup =
            double.tryParse(
              producto['valor_total_costo_cup']?.toString() ?? '',
            ) ??
            (costoCup * cantidadFinal);
        rowData.addAll([
          costoUsd.toStringAsFixed(2),
          valorTotalUsd.toStringAsFixed(2),
          costoCup.toStringAsFixed(2),
          valorTotalCup.toStringAsFixed(2),
        ]);
      }

      return pw.TableRow(
        children: rowData
            .map((data) => _buildTableCell(data, font: regularFont))
            .toList(),
      );
    }).toList();

    final tableChildren = <pw.TableRow>[
      pw.TableRow(
        decoration: const pw.BoxDecoration(color: PdfColors.grey200),
        children: headers
            .map((header) => _buildTableHeader(header, font: boldFont))
            .toList(),
      ),
      ...productRows,
    ];

    if (includeValorInventarioCosto) {
      final totalsRow = List<String>.filled(headers.length, '');
      totalsRow[0] = 'TOTAL';
      totalsRow[headers.length - 3] = sumValorTotalUsd.toStringAsFixed(2);
      totalsRow[headers.length - 1] = sumValorTotalCup.toStringAsFixed(2);

      tableChildren.add(
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: PdfColors.grey100),
          children: totalsRow
              .map(
                (data) => _buildTableCell(
                  data,
                  font: data.isNotEmpty ? boldFont : regularFont,
                ),
              )
              .toList(),
        ),
      );
    } else if (totalesIpv != null) {
      final idx = indicesColumnasPrecioIpv(headers);
      final totalsRow = List<String>.filled(headers.length, '');
      totalsRow[0] = 'TOTAL';
      void put(int? i, double v) {
        if (i != null) totalsRow[i] = v.toStringAsFixed(2);
      }

      put(idx.costoUsd, totalesIpv.costoUsd);
      put(idx.costoCup, totalesIpv.costoCup);
      put(idx.ventaUsd, totalesIpv.ventaUsd);
      put(idx.ventaCup, totalesIpv.ventaCup);

      tableChildren.add(
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: PdfColors.grey100),
          children: totalsRow
              .map(
                (data) => _buildTableCell(
                  data,
                  font: data.isNotEmpty ? boldFont : regularFont,
                ),
              )
              .toList(),
        ),
      );
    }

    return pw.Table(
      border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
      columnWidths: columnWidths,
      children: tableChildren,
    );
  }

  /// Genera un archivo PDF con el contenido de una operación de inventario
  Future<Uint8List> _generateInventoryOperationPdf({
    required Map<String, dynamic> operation,
    required List<Map<String, dynamic>> items,
    String almacenNombre = 'N/A',
    String? clienteNombre,
  }) async {
    final pdf = pw.Document();
    final regularFont = await _getRegularFont();
    final boldFont = await _getBoldFont();
    final now = DateTime.now();
    final dateFormatter = DateFormat('dd/MM/yyyy HH:mm');

    // Construir filas de la tabla (sin encabezado)
    final tableRows = items.map((item) {
      final cantidad = item['cantidad_contada'] ?? item['cantidad'] ?? 0;
      final productName =
          (item['producto_nombre'] ?? item['nombre_producto'] ?? 'Producto')
              .toString();
      return pw.TableRow(
        verticalAlignment: pw.TableCellVerticalAlignment.top,
        children: [
          _buildTableCell(
            productName,
            font: regularFont,
            align: pw.TextAlign.left,
          ),
          _buildTableCell(cantidad.toString(), font: regularFont),
        ],
      );
    }).toList();

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(32),
        header: (pw.Context context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Center(
              child: pw.Text(
                'INVENTTIA',
                style: pw.TextStyle(fontSize: 24, font: boldFont),
              ),
            ),
            pw.Center(
              child: pw.Text(
                'OPERACIÓN DE INVENTARIO',
                style: pw.TextStyle(fontSize: 18, font: boldFont),
              ),
            ),
            pw.SizedBox(height: 12),
            pw.Divider(),
            pw.SizedBox(height: 8),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    _buildPdfInfoRow(
                      'ID Operación:',
                      '#${operation['id']}',
                      boldFont,
                      regularFont,
                    ),
                    _buildPdfInfoRow(
                      'Tipo:',
                      '${operation['tipo_operacion_nombre'] ?? 'N/A'}',
                      boldFont,
                      regularFont,
                    ),
                    _buildPdfInfoRow(
                      'Estado:',
                      '${operation['estado_nombre'] ?? 'N/A'}',
                      boldFont,
                      regularFont,
                    ),
                    if (clienteNombre != null &&
                        clienteNombre.trim().isNotEmpty)
                      _buildPdfInfoRow(
                        'Cliente:',
                        clienteNombre.trim(),
                        boldFont,
                        regularFont,
                      ),
                    if (almacenNombre != 'N/A')
                      _buildPdfInfoRow(
                        'Almacén:',
                        almacenNombre,
                        boldFont,
                        regularFont,
                      ),
                  ],
                ),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    _buildPdfInfoRow(
                      'Fecha:',
                      dateFormatter.format(
                        DateTime.parse(operation['created_at']),
                      ),
                      boldFont,
                      regularFont,
                    ),
                    if (operation['usuario_nombre'] != null)
                      _buildPdfInfoRow(
                        'Usuario:',
                        '${operation['usuario_nombre']}',
                        boldFont,
                        regularFont,
                      ),
                    if (operation['usuario_email'] != null)
                      _buildPdfInfoRow(
                        'Email:',
                        '${operation['usuario_email']}',
                        boldFont,
                        regularFont,
                      ),
                  ],
                ),
              ],
            ),
            if (operation['observaciones']?.isNotEmpty == true) ...[
              pw.SizedBox(height: 8),
              pw.Text(
                'Observaciones:',
                style: pw.TextStyle(font: boldFont, fontSize: 10),
              ),
              pw.Text(
                '${operation['observaciones']}',
                style: pw.TextStyle(font: regularFont, fontSize: 10),
              ),
            ],
            pw.SizedBox(height: 12),
            pw.Text(
              'DETALLE DE PRODUCTOS',
              style: pw.TextStyle(fontSize: 14, font: boldFont),
            ),
            pw.SizedBox(height: 6),
            // Encabezado de la tabla (se repite en cada página)
            pw.Table(
              border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
              columnWidths: {
                0: const pw.FlexColumnWidth(4),
                1: const pw.FlexColumnWidth(1),
              },
              children: [
                pw.TableRow(
                  decoration: const pw.BoxDecoration(color: PdfColors.grey200),
                  children: [
                    _buildTableHeader('Producto', font: boldFont),
                    _buildTableHeader('Cant.', font: boldFont),
                  ],
                ),
              ],
            ),
          ],
        ),
        footer: (pw.Context context) => pw.Column(
          children: [
            pw.Divider(),
            pw.SizedBox(height: 4),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  'Comprobante generado por Inventtia - ${dateFormatter.format(now)}',
                  style: pw.TextStyle(
                    fontSize: 8,
                    color: PdfColors.grey600,
                    font: regularFont,
                  ),
                ),
                pw.Text(
                  'Página ${context.pageNumber} de ${context.pagesCount}',
                  style: pw.TextStyle(
                    fontSize: 8,
                    color: PdfColors.grey600,
                    font: regularFont,
                  ),
                ),
              ],
            ),
          ],
        ),
        build: (pw.Context context) => [
          // Tabla de productos (paginada automáticamente)
          pw.Table(
            border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
            defaultVerticalAlignment: pw.TableCellVerticalAlignment.top,
            columnWidths: {
              0: const pw.FlexColumnWidth(4),
              1: const pw.FlexColumnWidth(1),
            },
            children: tableRows,
          ),
          pw.SizedBox(height: 16),
          // Totales al final
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.end,
            children: [
              pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.end,
                children: [
                  pw.Row(
                    children: [
                      pw.Text(
                        'Total Items: ',
                        style: pw.TextStyle(font: boldFont, fontSize: 10),
                      ),
                      pw.Text(
                        '${items.length}',
                        style: pw.TextStyle(font: regularFont, fontSize: 10),
                      ),
                    ],
                  ),
                  pw.SizedBox(height: 4),
                  pw.Row(
                    children: [
                      pw.Text(
                        'Total: ',
                        style: pw.TextStyle(fontSize: 14, font: boldFont),
                      ),
                      pw.Text(
                        '\$${(operation['total']?.toDouble() ?? 0.0).toStringAsFixed(2)}',
                        style: pw.TextStyle(fontSize: 14, font: boldFont),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );

    return pdf.save();
  }

  // ══════════════════════════════════════════════════════════════════════════
  // EXPORTAR ENVÍO DE CONSIGNACIÓN A PDF
  // ══════════════════════════════════════════════════════════════════════════

  /// Exporta el detalle completo de un envío de consignación en PDF.
  Future<void> exportConsignacionEnvioPdf({
    required BuildContext context,
    required Map<String, dynamic> detalles,
    required List<Map<String, dynamic>> productos,
  }) async {
    try {
      final numero = detalles['numero_envio']?.toString() ?? 'envio';
      final fileName =
          'Consignacion_${_cleanFileName(numero)}_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now())}.pdf';

      final fileBytes = await _generateConsignacionEnvioPdf(
        detalles: detalles,
        productos: productos,
      );

      const mimeType = 'application/pdf';

      if (kIsWeb) {
        try {
          _downloadFileWeb(fileBytes, fileName, mimeType);
        } catch (webError) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Problema de compatibilidad del navegador. Prueba con Edge o Chrome.',
                ),
                backgroundColor: Colors.orange,
                duration: Duration(seconds: 5),
              ),
            );
          }
          return;
        }
      } else {
        await _saveOrShareFile(
          context,
          bytes: fileBytes,
          fileName: fileName,
          mimeType: mimeType,
          subject: 'Envío de Consignación #$numero',
          text:
              'Detalle del envío de consignación generado el ${DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now())}',
        );
      }

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('PDF generado exitosamente'),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      print('Error al exportar envío de consignación a PDF: $e');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al generar el PDF: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  Future<Uint8List> _generateConsignacionEnvioPdf({
    required Map<String, dynamic> detalles,
    required List<Map<String, dynamic>> productos,
  }) async {
    final pdf = pw.Document();
    final regularFont = await _getRegularFont();
    final boldFont = await _getBoldFont();
    final now = DateTime.now();
    final dateFormatter = DateFormat('dd/MM/yyyy HH:mm');
    final numFormatter = NumberFormat('#,##0.00');

    String _fmt(dynamic v, {int decimals = 2}) {
      final n = (v is num)
          ? v.toDouble()
          : double.tryParse(v?.toString() ?? '') ?? 0.0;
      return numFormatter.format(n);
    }

    String _fmtFecha(dynamic raw) {
      if (raw == null) return 'N/A';
      try {
        return DateFormat('dd/MM/yyyy').format(DateTime.parse(raw.toString()));
      } catch (_) {
        return raw.toString();
      }
    }

    // ── Totales ─────────────────────────────────────────────────────────────
    double totalCantidad = 0;
    double totalCostoCup = 0;
    double totalVentaCup = 0;
    for (final p in productos) {
      final qty = (p['cantidad_propuesta'] as num?)?.toDouble() ?? 0;
      final costoCup = (p['precio_costo_cup'] as num?)?.toDouble() ?? 0;
      final venta = (p['precio_venta_cup'] as num?)?.toDouble() ?? 0;
      totalCantidad += qty;
      totalCostoCup += costoCup * qty;
      totalVentaCup += venta * qty;
    }

    // ── Filas de la tabla de productos ───────────────────────────────────────
    final tableRows = productos.map((p) {
      // Nombre del producto base
      final nombreBase =
          p['producto_denominacion'] as String? ??
          p['denominacion'] as String? ??
          'N/A';

      // Presentación (nueva en v3)
      final presentacion = p['denominacion_presentacion'] as String?;
      final unidades = (p['presentacion_unidades'] as num?)?.toInt() ?? 1;
      final esBase = p['es_presentacion_base'] as bool? ?? true;

      // Construir nombre completo: "Producto (Presentación x Unid.)"
      String nombre = nombreBase;
      if (presentacion != null && !esBase) {
        nombre = '$nombreBase ($presentacion x$unidades)';
      } else if (presentacion != null && esBase && unidades > 1) {
        nombre = '$nombreBase ($presentacion x$unidades)';
      }

      final sku = p['producto_sku'] as String? ?? p['sku'] as String? ?? '';
      final qty = (p['cantidad_propuesta'] as num?)?.toDouble() ?? 0;
      final costoCup = (p['precio_costo_cup'] as num?)?.toDouble() ?? 0;
      final venta = (p['precio_venta_cup'] as num?)?.toDouble();

      return pw.TableRow(
        children: [
          _buildTableCell(nombre, font: regularFont),
          _buildTableCell(sku, font: regularFont, align: pw.TextAlign.center),
          _buildTableCell(
            '\$${_fmt(costoCup)} CUP',
            font: regularFont,
            align: pw.TextAlign.right,
          ),
          _buildTableCell(
            venta != null && venta > 0 ? '\$${_fmt(venta)} CUP' : '-',
            font: regularFont,
            align: pw.TextAlign.right,
          ),
          _buildTableCell(
            qty.toStringAsFixed(0),
            font: regularFont,
            align: pw.TextAlign.center,
          ),
        ],
      );
    }).toList();

    // ── Sección de tienda (origen / destino) ─────────────────────────────────
    pw.Widget _buildStoreSection(
      String title,
      String store,
      String warehouse,
      pw.Font bold,
      pw.Font regular,
    ) {
      return pw.Container(
        padding: const pw.EdgeInsets.all(8),
        decoration: pw.BoxDecoration(
          border: pw.Border.all(color: PdfColors.grey400),
          borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
        ),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(title, style: pw.TextStyle(font: bold, fontSize: 10)),
            pw.SizedBox(height: 4),
            _buildPdfInfoRow('Tienda:', store, bold, regular),
            _buildPdfInfoRow('Almacén:', warehouse, bold, regular),
          ],
        ),
      );
    }

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(32),
        header: (pw.Context ctx) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            // ── Cabecera ───────────────────────────────────────────────────
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      'INVENTTIA',
                      style: pw.TextStyle(font: boldFont, fontSize: 20),
                    ),
                    pw.Text(
                      'ENVÍO DE CONSIGNACIÓN',
                      style: pw.TextStyle(
                        font: boldFont,
                        fontSize: 14,
                        color: PdfColors.blueGrey700,
                      ),
                    ),
                  ],
                ),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text(
                      '#${detalles['numero_envio'] ?? 'N/A'}',
                      style: pw.TextStyle(font: boldFont, fontSize: 16),
                    ),
                    pw.Text(
                      'Estado: ${detalles['estado_envio_texto'] ?? 'N/A'}',
                      style: pw.TextStyle(font: regularFont, fontSize: 10),
                    ),
                  ],
                ),
              ],
            ),
            pw.Divider(thickness: 1),
            pw.SizedBox(height: 6),

            // ── Tiendas origen / destino ──────────────────────────────────
            pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                  child: _buildStoreSection(
                    'TIENDA ORIGEN',
                    detalles['tienda_consignadora']?.toString() ?? 'N/A',
                    detalles['almacen_origen']?.toString() ?? 'N/A',
                    boldFont,
                    regularFont,
                  ),
                ),
                pw.SizedBox(width: 12),
                pw.Expanded(
                  child: _buildStoreSection(
                    'TIENDA DESTINO',
                    detalles['tienda_consignataria']?.toString() ?? 'N/A',
                    detalles['almacen_destino']?.toString() ?? 'N/A',
                    boldFont,
                    regularFont,
                  ),
                ),
              ],
            ),
            pw.SizedBox(height: 8),

            // ── Fechas y totales de resumen ───────────────────────────────
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    _buildPdfInfoRow(
                      'Fecha propuesta:',
                      _fmtFecha(detalles['fecha_propuesta']),
                      boldFont,
                      regularFont,
                    ),
                    if (detalles['fecha_aceptacion'] != null)
                      _buildPdfInfoRow(
                        'Fecha aceptación:',
                        _fmtFecha(detalles['fecha_aceptacion']),
                        boldFont,
                        regularFont,
                      ),
                  ],
                ),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    _buildPdfInfoRow(
                      'Total unidades:',
                      '${(detalles['cantidad_total_unidades'] as num?)?.toStringAsFixed(0) ?? '0'} u.',
                      boldFont,
                      regularFont,
                    ),
                    _buildPdfInfoRow(
                      'Valor total costo:',
                      '\$${_fmt(detalles['valor_total_costo'])} USD',
                      boldFont,
                      regularFont,
                    ),
                    if (((detalles['valor_total_venta'] as num?) ?? 0) > 0)
                      _buildPdfInfoRow(
                        'Valor total venta:',
                        '\$${_fmt(detalles['valor_total_venta'])} CUP',
                        boldFont,
                        regularFont,
                      ),
                  ],
                ),
              ],
            ),
            pw.SizedBox(height: 10),
            pw.Text(
              'LISTADO DE PRODUCTOS',
              style: pw.TextStyle(font: boldFont, fontSize: 12),
            ),
            pw.SizedBox(height: 4),
            // Encabezado de tabla (se repite en cada página)
            pw.Table(
              border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
              columnWidths: {
                0: const pw.FlexColumnWidth(4),
                1: const pw.FlexColumnWidth(2),
                2: const pw.FlexColumnWidth(2.5),
                3: const pw.FlexColumnWidth(2.5),
                4: const pw.FlexColumnWidth(1.2),
              },
              children: [
                pw.TableRow(
                  decoration: const pw.BoxDecoration(
                    color: PdfColors.blueGrey100,
                  ),
                  children: [
                    _buildTableHeader('Producto', font: boldFont),
                    _buildTableHeader('SKU', font: boldFont),
                    _buildTableHeader('P.Costo (CUP)', font: boldFont),
                    _buildTableHeader('P.Venta (CUP)', font: boldFont),
                    _buildTableHeader('Cant.', font: boldFont),
                  ],
                ),
              ],
            ),
          ],
        ),
        footer: (pw.Context ctx) => pw.Column(
          children: [
            pw.Divider(),
            pw.SizedBox(height: 4),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  'Generado por Inventtia — ${dateFormatter.format(now)}',
                  style: pw.TextStyle(
                    font: regularFont,
                    fontSize: 7,
                    color: PdfColors.grey600,
                  ),
                ),
                pw.Text(
                  'Pág. ${ctx.pageNumber} / ${ctx.pagesCount}',
                  style: pw.TextStyle(
                    font: regularFont,
                    fontSize: 7,
                    color: PdfColors.grey600,
                  ),
                ),
              ],
            ),
          ],
        ),
        build: (pw.Context ctx) => [
          // Filas de productos
          pw.Table(
            border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
            columnWidths: {
              0: const pw.FlexColumnWidth(4),
              1: const pw.FlexColumnWidth(2),
              2: const pw.FlexColumnWidth(2.5),
              3: const pw.FlexColumnWidth(2.5),
              4: const pw.FlexColumnWidth(1.2),
            },
            children: tableRows,
          ),
          pw.SizedBox(height: 16),
          // Fila de totales
          pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Container(
              padding: const pw.EdgeInsets.all(8),
              decoration: pw.BoxDecoration(
                color: PdfColors.blueGrey50,
                border: pw.Border.all(color: PdfColors.blueGrey300),
                borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.end,
                children: [
                  pw.Row(
                    children: [
                      pw.Text(
                        'Total productos: ',
                        style: pw.TextStyle(font: boldFont, fontSize: 10),
                      ),
                      pw.Text(
                        '${productos.length}',
                        style: pw.TextStyle(font: regularFont, fontSize: 10),
                      ),
                    ],
                  ),
                  pw.Row(
                    children: [
                      pw.Text(
                        'Total unidades: ',
                        style: pw.TextStyle(font: boldFont, fontSize: 10),
                      ),
                      pw.Text(
                        totalCantidad.toStringAsFixed(0),
                        style: pw.TextStyle(font: regularFont, fontSize: 10),
                      ),
                    ],
                  ),
                  pw.Row(
                    children: [
                      pw.Text(
                        'Valor total costo: ',
                        style: pw.TextStyle(font: boldFont, fontSize: 11),
                      ),
                      pw.Text(
                        '\$${_fmt(totalCostoCup)} CUP',
                        style: pw.TextStyle(font: boldFont, fontSize: 11),
                      ),
                    ],
                  ),
                  if (totalVentaCup > 0)
                    pw.Row(
                      children: [
                        pw.Text(
                          'Valor total venta: ',
                          style: pw.TextStyle(font: boldFont, fontSize: 11),
                        ),
                        pw.Text(
                          '\$${_fmt(totalVentaCup)} CUP',
                          style: pw.TextStyle(font: boldFont, fontSize: 11),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );

    return pdf.save();
  }

  Future<void> exportCarnavalOrders({
    required BuildContext context,
    required List<Map<String, dynamic>> orders,
    required ExportFormat format,
  }) async {
    final now = DateTime.now();
    final stamp = DateFormat('yyyyMMdd_HHmmss').format(now);
    final fileName = 'Ordenes_Carnaval_$stamp.${format.extension}';
    final bytes = format == ExportFormat.pdf
        ? await _generateCarnavalOrdersPdf(orders, now)
        : _generateCarnavalOrdersExcel(orders, now);
    final mimeType = format == ExportFormat.pdf
        ? 'application/pdf'
        : 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';

    if (kIsWeb) {
      _downloadFileWeb(bytes, fileName, mimeType);
    } else {
      await _saveOrShareFile(
        context,
        bytes: bytes,
        fileName: fileName,
        mimeType: mimeType,
        subject: 'Órdenes Carnaval',
        text:
            'Órdenes Carnaval exportadas el ${DateFormat('dd/MM/yyyy HH:mm').format(now)}',
      );
    }

    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${format.displayName} generado exitosamente'),
          backgroundColor: AppColors.success,
        ),
      );
    }
  }

  Map<String, double> _carnavalTotalsByPaymentMethod(
    List<Map<String, dynamic>> orders,
  ) {
    final totals = <String, double>{};
    for (final order in orders) {
      final rawMethod = order['tipo_pago']?.toString().trim();
      final method = rawMethod == null || rawMethod.isEmpty ? '-' : rawMethod;
      final amount = (order['monto_valor'] as num?)?.toDouble() ?? 0;
      totals[method] = (totals[method] ?? 0) + amount;
    }
    return Map.fromEntries(
      totals.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
    );
  }

  Future<Uint8List> _generateCarnavalOrdersPdf(
    List<Map<String, dynamic>> orders,
    DateTime generatedAt,
  ) async {
    final regularFont = await _getRegularFont();
    final boldFont = await _getBoldFont();
    final pdf = pw.Document();
    final paymentTotals = _carnavalTotalsByPaymentMethod(orders);
    final headers = [
      'No. Orden',
      'Tipo de pago',
      'Tipo de entrega',
      'Responsable',
      'Estado',
      'Monto',
    ];

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.all(28),
        theme: pw.ThemeData.withFont(base: regularFont, bold: boldFont),
        header: (_) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(
              'Órdenes Carnaval',
              style: pw.TextStyle(font: boldFont, fontSize: 18),
            ),
            pw.Text(
              '${orders.length} órdenes mostradas · ${DateFormat('dd/MM/yyyy HH:mm').format(generatedAt)}',
              style: pw.TextStyle(
                font: regularFont,
                fontSize: 9,
                color: PdfColors.grey700,
              ),
            ),
            pw.SizedBox(height: 12),
          ],
        ),
        footer: (context) => pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text(
            'Página ${context.pageNumber} de ${context.pagesCount}',
            style: pw.TextStyle(font: regularFont, fontSize: 8),
          ),
        ),
        build: (_) => [
          pw.TableHelper.fromTextArray(
            headers: headers,
            data: orders
                .map(
                  (order) => [
                    order['numero_orden']?.toString() ?? '-',
                    order['tipo_pago']?.toString() ?? '-',
                    order['tipo_entrega']?.toString() ?? '-',
                    order['responsable']?.toString() ?? '-',
                    order['estado']?.toString() ?? '-',
                    order['monto']?.toString() ?? '-',
                  ],
                )
                .toList(),
            headerStyle: pw.TextStyle(
              font: boldFont,
              fontSize: 9,
              color: PdfColors.white,
            ),
            cellStyle: pw.TextStyle(font: regularFont, fontSize: 9),
            headerDecoration: const pw.BoxDecoration(
              color: PdfColors.indigo700,
            ),
            cellAlignment: pw.Alignment.centerLeft,
            cellAlignments: {
              0: pw.Alignment.center,
              1: pw.Alignment.center,
              5: pw.Alignment.centerRight,
            },
            border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
          ),
          pw.SizedBox(height: 20),
          pw.Text(
            'Totales por medio de pago',
            style: pw.TextStyle(font: boldFont, fontSize: 12),
          ),
          pw.SizedBox(height: 8),
          pw.TableHelper.fromTextArray(
            headers: const ['Medio de pago', 'Total'],
            data: [
              ...paymentTotals.entries.map(
                (entry) => [
                  entry.key,
                  '\$${entry.value.toStringAsFixed(2)} CUP',
                ],
              ),
              [
                'Total general',
                '\$${paymentTotals.values.fold<double>(0, (sum, value) => sum + value).toStringAsFixed(2)} CUP',
              ],
            ],
            headerStyle: pw.TextStyle(
              font: boldFont,
              fontSize: 9,
              color: PdfColors.white,
            ),
            cellStyle: pw.TextStyle(font: regularFont, fontSize: 9),
            headerDecoration: const pw.BoxDecoration(
              color: PdfColors.indigo700,
            ),
            cellAlignments: {1: pw.Alignment.centerRight},
            border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
          ),
        ],
      ),
    );
    return pdf.save();
  }

  Uint8List _generateCarnavalOrdersExcel(
    List<Map<String, dynamic>> orders,
    DateTime generatedAt,
  ) {
    final paymentTotals = _carnavalTotalsByPaymentMethod(orders);
    final book = Excel.createExcel();
    final defaultSheet = book.getDefaultSheet();
    if (defaultSheet != null) book.rename(defaultSheet, 'Órdenes Carnaval');
    final sheet = book['Órdenes Carnaval'];
    sheet.setColumnWidth(0, 14);
    sheet.setColumnWidth(1, 24);
    sheet.setColumnWidth(2, 22);
    sheet.setColumnWidth(3, 24);
    sheet.setColumnWidth(4, 18);
    sheet.setColumnWidth(5, 18);

    sheet.appendRow([
      TextCellValue('Órdenes Carnaval'),
      TextCellValue(
        'Generado: ${DateFormat('dd/MM/yyyy HH:mm').format(generatedAt)}',
      ),
    ]);
    sheet.appendRow([TextCellValue('Órdenes mostradas: ${orders.length}')]);
    sheet.appendRow([]);
    sheet.appendRow([
      TextCellValue('No. Orden'),
      TextCellValue('Tipo de pago'),
      TextCellValue('Tipo de entrega'),
      TextCellValue('Responsable'),
      TextCellValue('Estado'),
      TextCellValue('Monto'),
    ]);

    for (final order in orders) {
      sheet.appendRow([
        TextCellValue(order['numero_orden']?.toString() ?? '-'),
        TextCellValue(order['tipo_pago']?.toString() ?? '-'),
        TextCellValue(order['tipo_entrega']?.toString() ?? '-'),
        TextCellValue(order['responsable']?.toString() ?? '-'),
        TextCellValue(order['estado']?.toString() ?? '-'),
        TextCellValue(order['monto']?.toString() ?? '-'),
      ]);
    }

    sheet.appendRow([]);
    sheet.appendRow([TextCellValue('Totales por medio de pago')]);
    sheet.appendRow([TextCellValue('Medio de pago'), TextCellValue('Total')]);
    for (final entry in paymentTotals.entries) {
      sheet.appendRow([
        TextCellValue(entry.key),
        TextCellValue('\$${entry.value.toStringAsFixed(2)} CUP'),
      ]);
    }
    sheet.appendRow([
      TextCellValue('Total general'),
      TextCellValue(
        '\$${paymentTotals.values.fold<double>(0, (sum, value) => sum + value).toStringAsFixed(2)} CUP',
      ),
    ]);

    final encoded = book.encode();
    if (encoded == null) throw Exception('No se pudo generar el archivo Excel');
    return Uint8List.fromList(encoded);
  }

  Future<void> exportCarnavalPickupProducts({
    required BuildContext context,
    required List<Map<String, dynamic>> rows,
    required int orderCount,
    required ExportFormat format,
    String? providerName,
    bool groupByProvider = false,
  }) async {
    final now = DateTime.now();
    final stamp = DateFormat('yyyyMMdd_HHmmss').format(now);
    final providerSuffix = providerName == null
        ? ''
        : '_${_cleanFileName(providerName)}';
    final fileName =
        'Productos_Recoger_Carnaval${providerSuffix}_$stamp.${format.extension}';
    final bytes = format == ExportFormat.pdf
        ? await _generateCarnavalPickupProductsPdf(
            rows,
            orderCount,
            now,
            providerName,
            groupByProvider,
          )
        : _generateCarnavalPickupProductsExcel(rows, orderCount, now);
    final mimeType = format == ExportFormat.pdf
        ? 'application/pdf'
        : 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';

    if (kIsWeb) {
      _downloadFileWeb(bytes, fileName, mimeType);
    } else {
      await _saveOrShareFile(
        context,
        bytes: bytes,
        fileName: fileName,
        mimeType: mimeType,
        subject: 'Productos por recoger - Carnaval',
        text:
            'Productos por recoger exportados el ${DateFormat('dd/MM/yyyy HH:mm').format(now)}',
      );
    }

    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${format.displayName} generado exitosamente'),
          backgroundColor: AppColors.success,
        ),
      );
    }
  }

  Future<Uint8List> _generateCarnavalPickupProductsPdf(
    List<Map<String, dynamic>> rows,
    int orderCount,
    DateTime generatedAt,
    String? providerName,
    bool groupByProvider,
  ) async {
    final regularFont = await _getRegularFont();
    final boldFont = await _getBoldFont();
    final pdf = pw.Document();
    final rowsByProvider = <String, List<Map<String, dynamic>>>{};
    for (final row in rows) {
      final provider = row['proveedor']?.toString() ?? 'Sin tienda';
      rowsByProvider.putIfAbsent(provider, () => []).add(row);
    }

    pw.Widget buildTable(
      List<Map<String, dynamic>> tableRows, {
      required bool showProvider,
    }) {
      return pw.TableHelper.fromTextArray(
        headers: showProvider
            ? const ['Proveedor', 'Orden', 'Producto', 'Cantidad']
            : const ['Orden', 'Producto', 'Cantidad'],
        data: tableRows.map((row) {
          final values = [
            row['orden']?.toString() ?? '-',
            row['producto']?.toString() ?? '-',
            _formatCarnavalPickupQuantity(row['cantidad']),
          ];
          return showProvider
              ? [row['proveedor']?.toString() ?? '-', ...values]
              : values;
        }).toList(),
        headerStyle: pw.TextStyle(
          font: boldFont,
          fontSize: 9,
          color: PdfColors.white,
        ),
        cellStyle: pw.TextStyle(font: regularFont, fontSize: 9),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.indigo700),
        cellAlignments: showProvider
            ? {1: pw.Alignment.center, 3: pw.Alignment.centerRight}
            : {0: pw.Alignment.center, 2: pw.Alignment.centerRight},
        border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
      );
    }

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        theme: pw.ThemeData.withFont(base: regularFont, bold: boldFont),
        header: (_) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(
              providerName == null
                  ? 'Productos por recoger - Carnaval'
                  : 'Productos por recoger - $providerName',
              style: pw.TextStyle(font: boldFont, fontSize: 18),
            ),
            pw.Text(
              '$orderCount órdenes · ${DateFormat('dd/MM/yyyy HH:mm').format(generatedAt)}',
              style: pw.TextStyle(
                font: regularFont,
                fontSize: 9,
                color: PdfColors.grey700,
              ),
            ),
            pw.SizedBox(height: 12),
          ],
        ),
        footer: (context) => pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text(
            'Página ${context.pageNumber} de ${context.pagesCount}',
            style: pw.TextStyle(font: regularFont, fontSize: 8),
          ),
        ),
        build: (_) => groupByProvider
            ? [
                for (final entry in rowsByProvider.entries) ...[
                  pw.Text(
                    entry.key,
                    style: pw.TextStyle(font: boldFont, fontSize: 13),
                  ),
                  pw.SizedBox(height: 6),
                  buildTable(entry.value, showProvider: false),
                  pw.SizedBox(height: 18),
                ],
              ]
            : [buildTable(rows, showProvider: true)],
      ),
    );
    return pdf.save();
  }

  Uint8List _generateCarnavalPickupProductsExcel(
    List<Map<String, dynamic>> rows,
    int orderCount,
    DateTime generatedAt,
  ) {
    final book = Excel.createExcel();
    final defaultSheet = book.getDefaultSheet();
    if (defaultSheet != null) book.rename(defaultSheet, 'Productos a recoger');
    final sheet = book['Productos a recoger'];
    sheet.setColumnWidth(0, 28);
    sheet.setColumnWidth(1, 14);
    sheet.setColumnWidth(2, 32);
    sheet.setColumnWidth(3, 14);
    sheet.appendRow([
      TextCellValue('Productos por recoger - Carnaval'),
      TextCellValue(
        'Generado: ${DateFormat('dd/MM/yyyy HH:mm').format(generatedAt)}',
      ),
    ]);
    sheet.appendRow([TextCellValue('Órdenes incluidas: $orderCount')]);
    sheet.appendRow([]);
    sheet.appendRow([
      TextCellValue('Proveedor'),
      TextCellValue('Orden'),
      TextCellValue('Producto'),
      TextCellValue('Cantidad'),
    ]);
    for (final row in rows) {
      sheet.appendRow([
        TextCellValue(row['proveedor']?.toString() ?? '-'),
        IntCellValue((row['orden'] as num?)?.toInt() ?? 0),
        TextCellValue(row['producto']?.toString() ?? '-'),
        DoubleCellValue((row['cantidad'] as num?)?.toDouble() ?? 0),
      ]);
    }

    final encoded = book.encode();
    if (encoded == null) throw Exception('No se pudo generar el archivo Excel');
    return Uint8List.fromList(encoded);
  }

  String _formatCarnavalPickupQuantity(dynamic value) {
    final quantity = (value as num?)?.toDouble() ?? 0;
    return quantity == quantity.truncateToDouble()
        ? quantity.toInt().toString()
        : quantity.toStringAsFixed(2);
  }

  /// Helper para construir una fila de información en PDF
  pw.Widget _buildPdfInfoRow(
    String label,
    String value,
    pw.Font bold,
    pw.Font regular,
  ) {
    return pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 4),
      child: pw.Row(
        mainAxisSize: pw.MainAxisSize.min,
        children: [
          pw.Text(label, style: pw.TextStyle(font: bold, fontSize: 10)),
          pw.SizedBox(width: 4),
          pw.Text(value, style: pw.TextStyle(font: regular, fontSize: 10)),
        ],
      ),
    );
  }

  // ══════════════════════════════════════════════════════════════════════════
  // FACTURA DE OPERACIÓN DE INVENTARIO (formato factura cliente, columnas
  // configurables)
  // ══════════════════════════════════════════════════════════════════════════

  /// Columnas seleccionables para la factura de operación.
  static const List<String> invoiceColumns = [
    'sku',
    'denominacion',
    'descripcion',
    'cantidad',
    'precio_cup',
    'precio_usd',
    'subtotal_cup',
    'subtotal_usd',
  ];

  /// Exporta una factura PDF para una operación de inventario.
  ///
  /// - [columns]: subconjunto ordenado de [invoiceColumns] a incluir.
  /// - [rows]: por cada fila, mapa {columna: texto} ya formateado.
  /// - [totals]: mapa {'subtotal_cup','subtotal_usd'} con totales (opcional;
  ///   solo se muestran si la columna correspondiente está seleccionada).
  Future<void> exportOperationInvoicePdf({
    required BuildContext context,
    required String operationId,
    required DateTime operationDate,
    required String storeName,
    String storeAddress = '',
    String storeLocation = '',
    String storePhone = '',
    Uint8List? logoBytes,
    required List<String> columns,
    required List<Map<String, String>> rows,
    Map<String, double> totals = const {},
    double? usdRate,
    List<(String, String)> customerLines = const [],
    ({double subtotal, String label, double amount, double total})? discount,
    bool includeSignatures = false,
  }) async {
    try {
      final dateStr = DateFormat('yyyyMMdd_HHmmss').format(operationDate);
      final fileName = 'Factura_Op_${operationId}_$dateStr.pdf';
      final fileBytes = await generateOperationInvoicePdf(
        operationId: operationId,
        operationDate: operationDate,
        storeName: storeName,
        storeAddress: storeAddress,
        storeLocation: storeLocation,
        storePhone: storePhone,
        logoBytes: logoBytes,
        columns: columns,
        rows: rows,
        totals: totals,
        usdRate: usdRate,
        customerLines: customerLines,
        discount: discount,
        includeSignatures: includeSignatures,
      );

      const mimeType = 'application/pdf';
      if (kIsWeb) {
        try {
          _downloadFileWeb(fileBytes, fileName, mimeType);
        } catch (webError) {
          print('Error específico de descarga web: $webError');
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Problema de compatibilidad del navegador. Intenta con Edge o actualiza tu navegador.',
                ),
                backgroundColor: Colors.orange,
                duration: Duration(seconds: 5),
              ),
            );
          }
          return;
        }
      } else {
        await _saveOrShareFile(
          context,
          bytes: fileBytes,
          fileName: fileName,
          mimeType: mimeType,
          subject: 'Factura operación #$operationId',
          text: 'Factura generada el ${DateFormat('dd/MM/yyyy HH:mm').format(operationDate)}',
        );
      }

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Factura PDF generada exitosamente'),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      print('Error al exportar factura de operación a PDF: $e');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al generar la factura: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  /// Genera los bytes de la factura de operación. [regularFont]/[boldFont]
  /// por defecto son Roboto de Google Fonts (las pruebas pasan las suyas).
  @visibleForTesting
  Future<Uint8List> generateOperationInvoicePdf({
    required String operationId,
    required DateTime operationDate,
    required String storeName,
    required String storeAddress,
    required String storeLocation,
    required String storePhone,
    Uint8List? logoBytes,
    required List<String> columns,
    required List<Map<String, String>> rows,
    required Map<String, double> totals,
    required double? usdRate,
    List<(String, String)> customerLines = const [],
    ({double subtotal, String label, double amount, double total})? discount,
    bool includeSignatures = false,
    pw.Font? regularFont,
    pw.Font? boldFont,
  }) async {
    final pdf = pw.Document();
    regularFont ??= await _getRegularFont();
    boldFont ??= await _getBoldFont();
    final dateFormatter = DateFormat('dd/MM/yyyy HH:mm');
    final numFormatter = NumberFormat('#,##0.00');

    String _fmt(dynamic v) {
      final n = (v is num)
          ? v.toDouble()
          : double.tryParse(v?.toString() ?? '') ?? 0.0;
      return numFormatter.format(n);
    }

    // Anchos relativos de las columnas
    const Map<String, double> colFlex = {
      'sku': 1.6,
      'denominacion': 3.2,
      'descripcion': 3.0,
      'cantidad': 1.1,
      'precio_cup': 1.4,
      'precio_usd': 1.4,
      'subtotal_cup': 1.5,
      'subtotal_usd': 1.5,
    };
    const Map<String, String> colLabel = {
      'sku': 'SKU',
      'denominacion': 'Denominación',
      'descripcion': 'Descripción',
      'cantidad': 'Cant.',
      'precio_cup': 'P. Unit. CUP',
      'precio_usd': 'P. Unit. USD',
      'subtotal_cup': 'Subtotal CUP',
      'subtotal_usd': 'Subtotal USD',
    };

    final columnWidths = <int, pw.TableColumnWidth>{
      for (int i = 0; i < columns.length; i++)
        i: pw.FlexColumnWidth(colFlex[columns[i]] ?? 1.5),
    };

    pw.Widget _cell(String text, {bool bold = false, bool header = false}) {
      return pw.Container(
        padding: const pw.EdgeInsets.symmetric(vertical: 4, horizontal: 2),
        decoration: header
            ? const pw.BoxDecoration(
                border: pw.Border(bottom: pw.BorderSide(width: 0.8)),
              )
            : null,
        child: pw.Text(
          text,
          style: pw.TextStyle(
            font: bold || header ? boldFont : regularFont,
            fontSize: header ? 9.5 : 9,
          ),
        ),
      );
    }

    final hasAmountCol =
        columns.contains('subtotal_cup') || columns.contains('subtotal_usd');

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        theme: pw.ThemeData.withFont(base: regularFont, bold: boldFont),
        header: (pw.Context ctx) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                if (logoBytes != null)
                  pw.Container(
                    width: 72,
                    height: 72,
                    margin: const pw.EdgeInsets.only(right: 16),
                    decoration: pw.BoxDecoration(
                      borderRadius: pw.BorderRadius.circular(12),
                      border: pw.Border.all(color: PdfColors.grey300, width: 1),
                    ),
                    child: pw.ClipRRect(
                      horizontalRadius: 12,
                      verticalRadius: 12,
                      child: pw.Image(
                        pw.MemoryImage(logoBytes),
                        fit: pw.BoxFit.cover,
                      ),
                    ),
                  ),
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        storeName,
                        style: pw.TextStyle(
                          font: boldFont,
                          fontSize: 20,
                          color: PdfColors.black,
                        ),
                      ),
                      if (storeAddress.isNotEmpty || storeLocation.isNotEmpty)
                        pw.Text(
                          [
                            if (storeAddress.isNotEmpty) storeAddress,
                            if (storeLocation.isNotEmpty) storeLocation,
                          ].join(' · '),
                          style: pw.TextStyle(
                            font: regularFont,
                            fontSize: 10,
                            color: PdfColors.grey600,
                          ),
                        ),
                      if (storePhone.isNotEmpty)
                        pw.Text(
                          'Tel: $storePhone',
                          style: pw.TextStyle(
                            font: regularFont,
                            fontSize: 10,
                            color: PdfColors.grey600,
                          ),
                        ),
                    ],
                  ),
                ),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text(
                      'Factura',
                      style: pw.TextStyle(
                        font: boldFont,
                        fontSize: 16,
                        color: PdfColor.fromHex('#0F172A'),
                      ),
                    ),
                    pw.SizedBox(height: 4),
                    pw.Text(
                      'Operación: #$operationId',
                      style: pw.TextStyle(
                        font: regularFont,
                        fontSize: 11,
                        color: PdfColors.grey700,
                      ),
                    ),
                    pw.Text(
                      dateFormatter.format(operationDate),
                      style: pw.TextStyle(
                        font: regularFont,
                        fontSize: 11,
                        color: PdfColors.grey700,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            pw.SizedBox(height: 16),
          ],
        ),
        footer: (pw.Context ctx) => pw.Column(
          children: [
            pw.Divider(),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  'Documento generado por Inventtia',
                  style: pw.TextStyle(
                    font: regularFont,
                    fontSize: 8,
                    color: PdfColors.grey600,
                  ),
                ),
                pw.Text(
                  'Página ${ctx.pageNumber} de ${ctx.pagesCount}',
                  style: pw.TextStyle(
                    font: regularFont,
                    fontSize: 8,
                    color: PdfColors.grey600,
                  ),
                ),
              ],
            ),
          ],
        ),
        build: (pw.Context ctx) => [
          if (customerLines.isNotEmpty) ...[
            InvoicePdfSections.customer(customerLines),
            pw.SizedBox(height: 14),
          ],
          pw.Text(
            'Productos',
            style: pw.TextStyle(
              font: boldFont,
              fontSize: 13,
              color: PdfColor.fromHex('#0F172A'),
            ),
          ),
          pw.SizedBox(height: 6),
          pw.Table(
            border: pw.TableBorder(
              horizontalInside:
                  const pw.BorderSide(color: PdfColors.grey300, width: 0.4),
              bottom: const pw.BorderSide(color: PdfColors.grey300, width: 0.6),
            ),
            columnWidths: columnWidths,
            children: [
              pw.TableRow(
                children: [
                  for (final c in columns)
                    _cell(colLabel[c] ?? c, header: true),
                ],
              ),
              for (final r in rows)
                pw.TableRow(
                  children: [for (final c in columns) _cell(r[c] ?? '')],
                ),
              if (hasAmountCol)
                pw.TableRow(
                  decoration: const pw.BoxDecoration(
                    border: pw.Border(
                      top: pw.BorderSide(color: PdfColors.grey400, width: 0.8),
                    ),
                  ),
                  children: [
                    for (final c in columns)
                      _cell(
                        c == 'subtotal_cup' && totals.containsKey('subtotal_cup')
                            ? _fmt(totals['subtotal_cup'])
                            : c == 'subtotal_usd' &&
                                    totals.containsKey('subtotal_usd')
                                ? _fmt(totals['subtotal_usd'])
                                : c == columns.first
                                    ? 'Totales'
                                    : '',
                        bold: true,
                      ),
                  ],
                ),
            ],
          ),
          pw.SizedBox(height: 10),
          if (discount != null)
            InvoicePdfSections.discountSummary(
              subtotal: discount.subtotal,
              label: discount.label,
              amount: discount.amount,
              total: discount.total,
              format: _fmt,
            ),
          if (includeSignatures) ...[
            pw.SizedBox(height: 36),
            InvoicePdfSections.signatures(),
          ],
        ],
      ),
    );
    return pdf.save();
  }
}

/// Enumeración para los formatos de exportación
enum ExportFormat {
  pdf('PDF', 'pdf'),
  excel('Excel', 'xlsx');

  const ExportFormat(this.displayName, this.extension);

  final String displayName;
  final String extension;
}
