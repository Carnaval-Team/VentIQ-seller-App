import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import '../models/order.dart';
import '../money/ticket_v1.dart';
import 'price_utils.dart';

/// Factura de cliente con el mismo formato que la factura de operación del
/// Admin (`ExportService.exportOperationInvoicePdf`): encabezado de tienda,
/// tabla con columnas elegidas y fila de totales.
///
/// Todo sale de la orden persistida y del caché de la tienda: no consulta
/// Supabase, así que funciona offline.
class CustomerInvoicePdf {
  static const List<(String, String)> columnOptions = [
    ('sku', 'SKU'),
    ('denominacion', 'Denominación'),
    ('descripcion', 'Descripción'),
    ('cantidad', 'Cantidad'),
    ('precio_cup', 'Precio Unitario CUP'),
    ('precio_usd', 'Precio Unitario USD'),
    ('subtotal_cup', 'Subtotal CUP'),
    ('subtotal_usd', 'Subtotal USD'),
  ];

  static const Set<String> defaultColumns = {
    'denominacion',
    'cantidad',
    'precio_cup',
    'subtotal_cup',
  };

  /// Tasa USD→CUP para las columnas USD: la del snapshot con que se vendió la
  /// orden si tiene líneas en USD; si no, [fallback] (tasa cacheada en la
  /// fecha de la orden).
  static double? usdRateFor(Order order, double? fallback) {
    final snapshot = TicketV1.tasasSnapshot(order.items)['USD'];
    if (snapshot != null && snapshot > 0) return snapshot;
    return fallback != null && fallback > 0 ? fallback : null;
  }

  /// Filas y totales de la tabla. El equivalente CUP usa el snapshot de cada
  /// línea; las líneas vendidas en USD muestran su importe nativo en USD.
  static ({List<Map<String, String>> rows, Map<String, double> totals})
  buildRows(Order order, List<String> columns, double? usdRate) {
    String money(double v) => '\$${v.toStringAsFixed(2)}';
    final hasRate = usdRate != null && usdRate > 0;
    double totalCup = 0;
    double totalUsd = 0;
    final rows = <Map<String, String>>[];
    for (final item in order.items.where((i) => i.cantidad > 0)) {
      final subCup = TicketV1.equivalenteCupItem(item);
      final precioCup = subCup / item.cantidad;
      final nativoUsd = item.seleccion?.monedaVenta == 'USD';
      final double? subUsd =
          nativoUsd ? item.subtotal : (hasRate ? subCup / usdRate : null);
      final double? precioUsd =
          nativoUsd ? item.displayPrice : (hasRate ? precioCup / usdRate : null);
      totalCup += subCup;
      if (subUsd != null) totalUsd += subUsd;
      rows.add({
        'sku': item.producto.sku ?? '',
        'denominacion': item.nombre,
        'descripcion': item.producto.descripcion ?? '',
        'cantidad': item.cantidadFormateada,
        'precio_cup': money(precioCup),
        'precio_usd': precioUsd != null ? money(precioUsd) : '-',
        'subtotal_cup': money(subCup),
        'subtotal_usd': subUsd != null ? money(subUsd) : '-',
      });
    }
    return (
      rows: rows,
      totals: {
        if (columns.contains('subtotal_cup')) 'subtotal_cup': totalCup,
        if (columns.contains('subtotal_usd') && (hasRate || totalUsd > 0))
          'subtotal_usd': totalUsd,
      },
    );
  }

  /// Datos del cliente para el bloque «Cliente» (como la factura anterior:
  /// sin nombre es «Cliente Final»).
  static List<(String, String)> customerLines(Order order) {
    final nombre = order.buyerName?.trim();
    final telefono = order.buyerPhone?.trim();
    return [
      ('Nombre', nombre != null && nombre.isNotEmpty ? nombre : 'Cliente Final'),
      if (telefono != null && telefono.isNotEmpty) ('Teléfono', telefono),
    ];
  }

  /// Descuento manual de la orden (`Order.descuento`), en CUP. El subtotal es
  /// la suma de las líneas por su snapshot; el total a pagar le resta lo
  /// descontado. `null` si la orden no tiene descuento.
  static ({double subtotal, String label, double amount, double total})?
  discountFor(Order order) {
    final descuento = order.descuento;
    if (descuento == null) return null;
    final amount = (descuento['monto_descontado'] as num?)?.toDouble() ?? 0;
    if (amount <= 0) return null;
    final subtotal = order.items
        .where((i) => i.cantidad > 0)
        .fold(0.0, (sum, i) => sum + TicketV1.equivalenteCupItem(i));
    final tipo = (descuento['tipo_descuento'] as num?)?.toInt() ?? 1;
    final valor = (descuento['valor_descuento'] as num?)?.toDouble() ?? 0;
    final pct =
        valor == valor.roundToDouble()
            ? valor.toStringAsFixed(0)
            : valor.toStringAsFixed(2);
    return (
      subtotal: subtotal,
      label: tipo == 1 ? 'Descuento $pct%' : 'Descuento fijo',
      amount: amount,
      total: (subtotal - amount).clamp(0, double.maxFinite).toDouble(),
    );
  }

  static Future<Uint8List> build({
    required Order order,
    required String storeName,
    String storeAddress = '',
    String storeLocation = '',
    String storePhone = '',
    Uint8List? logoBytes,
    required List<String> columns,
    double? usdRate,
    bool includeSignatures = false,
  }) async {
    final data = buildRows(order, columns, usdRate);
    final discount = discountFor(order);
    final pdf = pw.Document();
    final bold = pw.TextStyle(fontWeight: pw.FontWeight.bold);

    String fmt(double v) =>
        PriceUtils.formatAmount(v, decimals: 2, separator: ',');

    const colFlex = {
      'sku': 1.6,
      'denominacion': 3.2,
      'descripcion': 3.0,
      'cantidad': 1.1,
      'precio_cup': 1.4,
      'precio_usd': 1.4,
      'subtotal_cup': 1.5,
      'subtotal_usd': 1.5,
    };
    const colLabel = {
      'sku': 'SKU',
      'denominacion': 'Denominación',
      'descripcion': 'Descripción',
      'cantidad': 'Cant.',
      'precio_cup': 'P. Unit. CUP',
      'precio_usd': 'P. Unit. USD',
      'subtotal_cup': 'Subtotal CUP',
      'subtotal_usd': 'Subtotal USD',
    };

    pw.Widget cell(String text, {bool isBold = false, bool header = false}) {
      return pw.Container(
        padding: const pw.EdgeInsets.symmetric(vertical: 4, horizontal: 2),
        decoration:
            header
                ? const pw.BoxDecoration(
                  border: pw.Border(bottom: pw.BorderSide(width: 0.8)),
                )
                : null,
        child: pw.Text(
          text,
          style: pw.TextStyle(
            fontWeight:
                isBold || header ? pw.FontWeight.bold : pw.FontWeight.normal,
            fontSize: header ? 9.5 : 9,
          ),
        ),
      );
    }

    final totals = data.totals;
    final hasAmountCol =
        columns.contains('subtotal_cup') || columns.contains('subtotal_usd');
    final fecha = order.fechaCreacion.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final fechaTxt =
        '${two(fecha.day)}/${two(fecha.month)}/${fecha.year} '
        '${two(fecha.hour)}:${two(fecha.minute)}';
    const grey600 = pw.TextStyle(fontSize: 10, color: PdfColors.grey600);
    const grey700 = pw.TextStyle(fontSize: 11, color: PdfColors.grey700);

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        header:
            (ctx) => pw.Column(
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
                          border: pw.Border.all(
                            color: PdfColors.grey300,
                            width: 1,
                          ),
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
                          pw.Text(storeName, style: bold.copyWith(fontSize: 20)),
                          if (storeAddress.isNotEmpty ||
                              storeLocation.isNotEmpty)
                            pw.Text(
                              [
                                if (storeAddress.isNotEmpty) storeAddress,
                                if (storeLocation.isNotEmpty) storeLocation,
                              ].join(' · '),
                              style: grey600,
                            ),
                          if (storePhone.isNotEmpty)
                            pw.Text('Tel: $storePhone', style: grey600),
                        ],
                      ),
                    ),
                    pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.end,
                      children: [
                        pw.Text(
                          'Factura',
                          style: bold.copyWith(
                            fontSize: 16,
                            color: PdfColor.fromHex('#0F172A'),
                          ),
                        ),
                        pw.SizedBox(height: 4),
                        pw.Text('Orden: #${order.id}', style: grey700),
                        pw.Text(fechaTxt, style: grey700),
                      ],
                    ),
                  ],
                ),
                pw.SizedBox(height: 16),
              ],
            ),
        footer:
            (ctx) => pw.Column(
              children: [
                pw.Divider(),
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text(
                      'Documento generado por Inventtia',
                      style: const pw.TextStyle(
                        fontSize: 8,
                        color: PdfColors.grey600,
                      ),
                    ),
                    pw.Text(
                      'Página ${ctx.pageNumber} de ${ctx.pagesCount}',
                      style: const pw.TextStyle(
                        fontSize: 8,
                        color: PdfColors.grey600,
                      ),
                    ),
                  ],
                ),
              ],
            ),
        build:
            (ctx) => [
              InvoicePdfSections.customer(customerLines(order)),
              pw.SizedBox(height: 14),
              pw.Text(
                'Productos',
                style: bold.copyWith(
                  fontSize: 13,
                  color: PdfColor.fromHex('#0F172A'),
                ),
              ),
              pw.SizedBox(height: 6),
              pw.Table(
                border: const pw.TableBorder(
                  horizontalInside: pw.BorderSide(
                    color: PdfColors.grey300,
                    width: 0.4,
                  ),
                  bottom: pw.BorderSide(color: PdfColors.grey300, width: 0.6),
                ),
                columnWidths: {
                  for (int i = 0; i < columns.length; i++)
                    i: pw.FlexColumnWidth(colFlex[columns[i]] ?? 1.5),
                },
                children: [
                  pw.TableRow(
                    children: [
                      for (final c in columns)
                        cell(colLabel[c] ?? c, header: true),
                    ],
                  ),
                  for (final r in data.rows)
                    pw.TableRow(
                      children: [for (final c in columns) cell(r[c] ?? '')],
                    ),
                  if (hasAmountCol)
                    pw.TableRow(
                      decoration: const pw.BoxDecoration(
                        border: pw.Border(
                          top: pw.BorderSide(
                            color: PdfColors.grey400,
                            width: 0.8,
                          ),
                        ),
                      ),
                      children: [
                        for (final c in columns)
                          cell(
                            totals.containsKey(c)
                                ? fmt(totals[c]!)
                                : c == columns.first
                                ? 'Totales'
                                : '',
                            isBold: true,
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
                  format: fmt,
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

  /// Igual que `_saveOrShareFile` del Admin: pregunta si guardar en el
  /// dispositivo (selector del sistema) o compartir. Si guardar no está
  /// soportado, cae a compartir. Devuelve false si el usuario canceló.
  static Future<bool> saveOrShare(
    BuildContext context, {
    required Uint8List bytes,
    required String fileName,
    required String subject,
    String? text,
  }) async {
    final action =
        context.mounted
            ? await showDialog<String>(
              context: context,
              builder:
                  (ctx) => AlertDialog(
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
      try {
        final savedPath = await FilePicker.platform.saveFile(
          dialogTitle: 'Guardar archivo',
          fileName: fileName,
          type: FileType.custom,
          allowedExtensions: const ['pdf'],
          bytes: bytes,
        );
        if (savedPath != null && !(Platform.isAndroid || Platform.isIOS)) {
          await File(savedPath).writeAsBytes(bytes);
        }
        if (savedPath != null && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Archivo guardado: $savedPath'),
              backgroundColor: Colors.green,
              duration: const Duration(seconds: 5),
            ),
          );
        }
        return savedPath != null;
      } catch (e) {
        print('saveFile no disponible, usando compartir: $e');
      }
    }

    final tempDir = await getTemporaryDirectory();
    final file = File('${tempDir.path}/$fileName');
    await file.writeAsBytes(bytes);
    await Share.shareXFiles(
      [XFile(file.path, mimeType: 'application/pdf')],
      subject: subject,
      text: text,
    );
    return true;
  }
}

/// Bloques de la factura comunes al TPV y al Admin (misma maqueta en los dos:
/// `ventiq_admin_app/lib/utils/invoice_pdf_sections.dart`).
class InvoicePdfSections {
  static const _ink = PdfColor.fromInt(0xFF0F172A);
  static const _muted = PdfColor.fromInt(0xFF334155);

  /// Recuadro «Cliente» con pares etiqueta/valor.
  static pw.Widget customer(List<(String, String)> lines) {
    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.all(10),
      decoration: pw.BoxDecoration(
        color: const PdfColor.fromInt(0xFFF8FAFC),
        borderRadius: pw.BorderRadius.circular(8),
        border: pw.Border.all(color: PdfColors.grey300, width: 1),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            'Cliente',
            style: pw.TextStyle(
              fontSize: 11,
              fontWeight: pw.FontWeight.bold,
              color: _muted,
            ),
          ),
          pw.SizedBox(height: 4),
          for (final (label, value) in lines)
            pw.Text(
              '$label: $value',
              style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey800),
            ),
        ],
      ),
    );
  }

  /// Resumen bajo la tabla cuando se cobró con descuento.
  static pw.Widget discountSummary({
    required double subtotal,
    required String label,
    required double amount,
    required double total,
    required String Function(double) format,
  }) {
    pw.Widget row(String l, String v, {bool strong = false, PdfColor? color}) {
      final style = pw.TextStyle(
        fontSize: strong ? 11 : 10,
        fontWeight: strong ? pw.FontWeight.bold : pw.FontWeight.normal,
        color: color ?? (strong ? _ink : _muted),
      );
      return pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 2),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [pw.Text(l, style: style), pw.Text(v, style: style)],
        ),
      );
    }

    return pw.Align(
      alignment: pw.Alignment.centerRight,
      child: pw.Container(
        width: 240,
        padding: const pw.EdgeInsets.all(10),
        decoration: pw.BoxDecoration(
          color: const PdfColor.fromInt(0xFFF1F5F9),
          borderRadius: pw.BorderRadius.circular(8),
          border: pw.Border.all(color: PdfColors.grey300, width: 1),
        ),
        child: pw.Column(
          children: [
            row('Subtotal CUP', format(subtotal)),
            row(label, '- ${format(amount)}', color: PdfColors.red700),
            pw.Divider(color: PdfColors.grey400, height: 10, thickness: 0.6),
            row('Total a pagar CUP', format(total), strong: true),
          ],
        ),
      ),
    );
  }

  /// Dos pies de firma lado a lado. Es un único bloque no divisible: si no
  /// cabe al final de la página pasa entero a la siguiente.
  static pw.Widget signatures() {
    pw.Widget field(String label) => pw.Padding(
      padding: const pw.EdgeInsets.only(top: 10),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.end,
        children: [
          pw.Text(label, style: const pw.TextStyle(fontSize: 9.5)),
          pw.SizedBox(width: 4),
          pw.Expanded(
            child: pw.Container(
              height: 10,
              decoration: const pw.BoxDecoration(
                border: pw.Border(
                  bottom: pw.BorderSide(color: PdfColors.grey600, width: 0.6),
                ),
              ),
            ),
          ),
        ],
      ),
    );

    pw.Widget block(String title) => pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(
          title,
          style: pw.TextStyle(
            fontSize: 11,
            fontWeight: pw.FontWeight.bold,
            color: _ink,
          ),
        ),
        pw.SizedBox(height: 40),
        pw.Container(
          decoration: const pw.BoxDecoration(
            border: pw.Border(
              top: pw.BorderSide(color: PdfColors.grey700, width: 0.8),
            ),
          ),
          padding: const pw.EdgeInsets.only(top: 2),
          width: double.infinity,
          child: pw.Text(
            'Firma',
            textAlign: pw.TextAlign.center,
            style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey700),
          ),
        ),
        field('Nombre y Apellidos:'),
        field('Cargo:'),
        field('CI:'),
        field('Fecha:'),
      ],
    );

    return pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Expanded(child: block('Elaborado por')),
        pw.SizedBox(width: 36),
        pw.Expanded(child: block('Recibido por')),
      ],
    );
  }
}
