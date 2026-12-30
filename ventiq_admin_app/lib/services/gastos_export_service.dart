import 'dart:io';
import 'package:excel/excel.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../config/app_colors.dart';
import '../utils/gastos_utils.dart';

import 'web_download_stub.dart'
    if (dart.library.html) 'web_download_web.dart'
    as web_download;

/// Exportación a Excel y PDF del listado de Gastos. No consulta la base: recibe
/// los ítems y totales que ya devolvió `fn_gasto_listar`.
class GastosExportService {
  static const _mimeXlsx =
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
  static const _mimePdf = 'application/pdf';

  static Future<void> exportarExcel(
    BuildContext context, {
    required List<Map<String, dynamic>> gastos,
    required Map<String, dynamic> totales,
    required String tienda,
    required String periodo,
  }) async {
    final ahora = DateTime.now();
    final marca = DateFormat('yyyyMMdd_HHmmss').format(ahora);
    final bytes = _generarExcel(gastos, totales, tienda, periodo, ahora);
    await _entregar(
      context,
      bytes: bytes,
      fileName: 'Gastos_$marca.xlsx',
      mimeType: _mimeXlsx,
      subject: 'Reporte de gastos',
      texto: 'Gastos de $tienda · $periodo',
      mensaje: 'Excel de gastos generado',
    );
  }

  static Future<void> exportarPdf(
    BuildContext context, {
    required List<Map<String, dynamic>> gastos,
    required Map<String, dynamic> totales,
    required String tienda,
    required String periodo,
  }) async {
    final ahora = DateTime.now();
    final marca = DateFormat('yyyyMMdd_HHmmss').format(ahora);
    final bytes = await _generarPdf(gastos, totales, tienda, periodo, ahora);
    if (!context.mounted) return;
    await _entregar(
      context,
      bytes: bytes,
      fileName: 'Gastos_$marca.pdf',
      mimeType: _mimePdf,
      subject: 'Reporte de gastos',
      texto: 'Gastos de $tienda · $periodo',
      mensaje: 'PDF de gastos generado',
    );
  }

  static Future<void> _entregar(
    BuildContext context, {
    required Uint8List bytes,
    required String fileName,
    required String mimeType,
    required String subject,
    required String texto,
    required String mensaje,
  }) async {
    if (kIsWeb) {
      web_download.downloadFileWeb(bytes, fileName, mimeType);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('$mensaje: archivo descargado'),
            backgroundColor: AppColors.success,
          ),
        );
      }
      return;
    }
    final accion = context.mounted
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
    if (accion == null) return;
    if (accion == 'save') {
      try {
        final ext = fileName.contains('.')
            ? fileName.split('.').last.toLowerCase()
            : null;
        final ruta = await FilePicker.platform.saveFile(
          dialogTitle: 'Guardar archivo',
          fileName: fileName,
          type: FileType.custom,
          allowedExtensions: ext == null ? null : [ext],
          bytes: bytes,
        );
        if (ruta != null && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Archivo guardado: $ruta'),
              backgroundColor: AppColors.success,
              duration: const Duration(seconds: 5),
            ),
          );
        }
        return;
      } catch (e) {
        debugPrint('saveFile no disponible, usando compartir: $e');
      }
    }
    final tempDir = await getTemporaryDirectory();
    final file = File('${tempDir.path}/$fileName');
    await file.writeAsBytes(bytes);
    await Share.shareXFiles(
      [XFile(file.path, mimeType: mimeType)],
      subject: subject,
      text: texto,
    );
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(mensaje),
          backgroundColor: AppColors.success,
        ),
      );
    }
  }

  static String _fecha(String? raw) {
    final d = DateTime.tryParse((raw ?? '').toString());
    if (d == null) return (raw ?? '').toString();
    return DateFormat('dd/MM/yyyy').format(d);
  }

  static String _texto(dynamic v) => (v ?? '').toString().trim();

  static Uint8List _generarExcel(
    List<Map<String, dynamic>> gastos,
    Map<String, dynamic> totales,
    String tienda,
    String periodo,
    DateTime ahora,
  ) {
    final excel = Excel.createExcel();
    final hojas = excel.sheets.keys.toList();
    for (final h in hojas) {
      if (h != 'Gastos') excel.delete(h);
    }
    final sheet = excel['Gastos'];
    final headers = [
      'Fecha',
      'Descripción',
      'Categoría',
      'Subcategoría',
      'Naturaleza',
      'Función',
      'Relación con la operación',
      'Comportamiento',
      'Origen del dinero',
      'Cuenta',
      'Beneficiario',
      'Comprobante',
      'Moneda',
      'Monto',
      'Tasa CUP',
      'Monto CUP',
      'Estado',
      'Motivo de anulación',
    ];
    sheet.appendRow(headers.map((h) => TextCellValue(h)).toList());
    for (final g in gastos) {
      sheet.appendRow([
        TextCellValue(_fecha(g['fecha']?.toString())),
        TextCellValue(_texto(g['descripcion'])),
        TextCellValue(_texto(g['categoria'])),
        TextCellValue(_texto(g['subcategoria'])),
        TextCellValue(etiquetaNaturaleza(g['naturaleza']?.toString())),
        TextCellValue(etiquetaFuncion(g['funcion']?.toString())),
        TextCellValue(
          etiquetaRelacion(g['relacion_operacion']?.toString()),
        ),
        TextCellValue(
          etiquetaComportamiento(g['comportamiento']?.toString()),
        ),
        TextCellValue(etiquetaOrigen(g['origen_dinero']?.toString())),
        TextCellValue(_texto(g['cuenta'])),
        TextCellValue(_texto(g['beneficiario'])),
        TextCellValue(_texto(g['comprobante'])),
        TextCellValue(_texto(g['moneda'])),
        TextCellValue(formatoNumero(g['monto'] as num?)),
        TextCellValue(formatoNumero(g['tasa_cup'] as num?)),
        TextCellValue(formatoNumero(g['monto_cup'] as num?)),
        TextCellValue(etiquetaEstado(g['estado']?.toString())),
        TextCellValue(_texto(g['motivo_anulacion'])),
      ]);
    }
    if (gastos.isEmpty) {
      sheet.appendRow([TextCellValue('Sin gastos en el periodo')]);
    }

    final t = excel['Totales'];
    t.appendRow([TextCellValue('Reporte de Gastos')]);
    t.appendRow([
      TextCellValue('Tienda'),
      TextCellValue(tienda),
    ]);
    t.appendRow([
      TextCellValue('Periodo'),
      TextCellValue(periodo),
    ]);
    t.appendRow([
      TextCellValue('Generado'),
      TextCellValue(DateFormat('dd/MM/yyyy HH:mm').format(ahora)),
    ]);
    t.appendRow([]);
    t.appendRow([
      TextCellValue('Total de gastos'),
      TextCellValue(
        (totales['total'] ?? gastos.length).toString(),
      ),
    ]);
    t.appendRow([
      TextCellValue('Total en CUP'),
      TextCellValue(formatoNumero(totalCupDeRespuesta(totales))),
    ]);
    t.appendRow([]);
    t.appendRow([
      TextCellValue('Moneda'),
      TextCellValue('Cantidad'),
      TextCellValue('Monto nativo'),
      TextCellValue('Equivalente CUP'),
    ]);
    for (final m in porMonedaDeRespuesta(totales)) {
      t.appendRow([
        TextCellValue(_texto(m['moneda'])),
        TextCellValue((m['cantidad'] ?? 0).toString()),
        TextCellValue(formatoNumero(m['monto'] as num?)),
        TextCellValue(formatoNumero(m['monto_cup'] as num?)),
      ]);
    }
    final bytes = excel.encode();
    if (bytes == null) {
      throw Exception('No se pudo generar el archivo Excel');
    }
    return Uint8List.fromList(bytes);
  }

  static Future<Uint8List> _generarPdf(
    List<Map<String, dynamic>> gastos,
    Map<String, dynamic> totales,
    String tienda,
    String periodo,
    DateTime ahora,
  ) async {
    final pdf = pw.Document();
    final regular = await PdfGoogleFonts.robotoRegular();
    final bold = await PdfGoogleFonts.robotoBold();
    final cabecera = <String>[
      'Fecha',
      'Descripción',
      'Subcategoría',
      'Naturaleza',
      'Función',
      'Origen',
      'Moneda',
      'Monto',
      'Monto CUP',
      'Estado',
    ];
    final filas = <pw.TableRow>[
      pw.TableRow(
        decoration: const pw.BoxDecoration(color: PdfColors.grey200),
        children: cabecera
            .map(
              (h) => pw.Padding(
                padding: const pw.EdgeInsets.all(3),
                child: pw.Text(
                  h,
                  style: pw.TextStyle(
                    font: bold,
                    fontSize: 7.5,
                  ),
                ),
              ),
            )
            .toList(),
      ),
    ];
    for (final g in gastos) {
      final celdas = [
        _fecha(g['fecha']?.toString()),
        _texto(g['descripcion']),
        _texto(g['subcategoria']),
        etiquetaNaturaleza(g['naturaleza']?.toString()),
        etiquetaFuncion(g['funcion']?.toString()),
        etiquetaOrigen(g['origen_dinero']?.toString()),
        _texto(g['moneda']),
        formatoNumero(g['monto'] as num?),
        formatoNumero(g['monto_cup'] as num?),
        etiquetaEstado(g['estado']?.toString()),
      ];
      filas.add(
        pw.TableRow(
          children: celdas
              .map(
                (c) => pw.Padding(
                  padding: const pw.EdgeInsets.all(3),
                  child: pw.Text(
                    c,
                    style: pw.TextStyle(font: regular, fontSize: 7),
                  ),
                ),
              )
              .toList(),
        ),
      );
    }

    final monedas = porMonedaDeRespuesta(totales);
    final totalCup = formatoNumero(totalCupDeRespuesta(totales));

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.all(24),
        header: (ctx) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(
              'Reporte de Gastos',
              style: pw.TextStyle(font: bold, fontSize: 16),
            ),
            pw.SizedBox(height: 2),
            pw.Text(
              'Tienda: $tienda',
              style: pw.TextStyle(font: bold, fontSize: 9),
            ),
            pw.Text(
              'Periodo: $periodo',
              style: pw.TextStyle(font: regular, fontSize: 9),
            ),
            pw.Text(
              'Generado: ${DateFormat('dd/MM/yyyy HH:mm').format(ahora)}',
              style: pw.TextStyle(font: regular, fontSize: 8),
            ),
            pw.SizedBox(height: 8),
          ],
        ),
        build: (ctx) => [
          if (gastos.isEmpty)
            pw.Text(
              'Sin gastos en el periodo',
              style: pw.TextStyle(font: regular, fontSize: 10),
            )
          else
            pw.Table(
              border: pw.TableBorder.all(
                color: PdfColors.grey400,
                width: 0.4,
              ),
              columnWidths: {
                0: const pw.FlexColumnWidth(0.9),
                1: const pw.FlexColumnWidth(2.8),
                2: const pw.FlexColumnWidth(1.6),
                3: const pw.FlexColumnWidth(1.4),
                4: const pw.FlexColumnWidth(1.4),
                5: const pw.FlexColumnWidth(1.3),
                6: const pw.FlexColumnWidth(0.7),
                7: const pw.FlexColumnWidth(1.0),
                8: const pw.FlexColumnWidth(1.0),
                9: const pw.FlexColumnWidth(0.9),
              },
              children: filas,
            ),
          pw.SizedBox(height: 10),
          pw.Container(
            padding: const pw.EdgeInsets.all(8),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: PdfColors.grey400, width: 0.5),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(
                  'Total de gastos: ${totales['total'] ?? gastos.length}',
                  style: pw.TextStyle(font: bold, fontSize: 9),
                ),
                pw.Text(
                  'Total en CUP: $totalCup',
                  style: pw.TextStyle(font: bold, fontSize: 9),
                ),
                for (final m in monedas)
                  pw.Text(
                    '${formatoMonto(m['monto'] as num?, m['moneda']?.toString())}'
                    ' · ${m['cantidad'] ?? 0} · CUP ${formatoNumero(m['monto_cup'] as num?)}',
                    style: pw.TextStyle(font: regular, fontSize: 8),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    return pdf.save();
  }
}
