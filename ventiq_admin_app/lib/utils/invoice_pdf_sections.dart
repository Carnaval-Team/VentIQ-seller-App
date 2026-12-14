import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

/// Bloques de la factura comunes al Admin y al TPV (misma maqueta en los dos:
/// `ventiq_app/lib/utils/customer_invoice_pdf.dart`, clase `InvoicePdfSections`).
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
