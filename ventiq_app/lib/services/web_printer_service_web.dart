import 'dart:convert';
import 'dart:html' as html;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/order.dart';
import '../services/currency_service.dart';
import '../services/servicentro_service.dart';
import '../services/store_config_service.dart';
import '../services/user_preferences_service.dart';
import '../utils/price_utils.dart';
import '../utils/receipt_options.dart';
import '../utils/ticket_data.dart';
import '../utils/ticket_plan.dart';

class _StorePrintInfo {
  final String name;
  final String? logoDataUrl;

  const _StorePrintInfo({required this.name, this.logoDataUrl});
}

/// Implementación web del servicio de impresión
class WebPrinterServiceImpl {
  final UserPreferencesService _userPreferencesService =
      UserPreferencesService();
  _StorePrintInfo? _storePrintInfoCache;
  Future<_StorePrintInfo>? _storePrintInfoFuture;

  Future<_StorePrintInfo> _getStorePrintInfo() async {
    if (_storePrintInfoCache != null) {
      return _storePrintInfoCache!;
    }

    _storePrintInfoFuture ??= _loadStorePrintInfo();
    _storePrintInfoCache = await _storePrintInfoFuture!;
    return _storePrintInfoCache!;
  }

  Future<double?> _getUsdRateForPrint() async {
    final showUsd = await _userPreferencesService.isPrintUsdEnabled();
    if (!showUsd) {
      return null;
    }

    final usdRate = await CurrencyService.getUsdRate();
    if (usdRate <= 0) {
      return null;
    }
    return usdRate;
  }

  Future<bool> _shouldShowPaymentMethodOnTicket() async {
    try {
      final storeId = await _userPreferencesService.getIdTienda();
      if (storeId == null) return true;
      return StoreConfigService.getMostrarMetodoPagoTicket(storeId);
    } catch (_) {
      return true;
    }
  }

  Future<String?> _getLoggedInUserName() async {
    try {
      final profile = await _userPreferencesService.getWorkerProfile();
      final nombres = (profile['nombres'] as String?)?.trim() ?? '';
      final apellidos = (profile['apellidos'] as String?)?.trim() ?? '';
      final fullName = '$nombres $apellidos'.trim();
      if (fullName.isNotEmpty) return fullName;
      return await _userPreferencesService.getUserEmail();
    } catch (_) {
      return null;
    }
  }

  Future<_StorePrintInfo> _loadStorePrintInfo() async {
    // Usar cache persistente primero para evitar consultas a Supabase
    // en cada impresión.
    final cached = await _userPreferencesService.getStorePrintInfo();
    if (cached != null) {
      final logoBytes = cached['logoBytes'] as Uint8List?;
      final logoUrl = cached['logoUrl'] as String?;
      return _StorePrintInfo(
        name: cached['name'] as String,
        logoDataUrl: _bytesToDataUrl(logoBytes, logoUrl),
      );
    }

    try {
      final storeId = await _userPreferencesService.getIdTienda();
      Map<String, dynamic>? storeData;

      if (storeId != null) {
        storeData =
            await Supabase.instance.client
                .from('app_dat_tienda')
                .select('denominacion, imagen_url')
                .eq('id', storeId)
                .maybeSingle();
      }

      if (storeData != null) {
        final storeName = storeData['denominacion'] as String? ?? 'Inventtia';
        final storeLogoUrl = storeData['imagen_url'] as String?;
        final logoBytes = await _downloadImageBytes(storeLogoUrl);
        final logoDataUrl = _bytesToDataUrl(logoBytes, storeLogoUrl);

        await _userPreferencesService.saveStorePrintInfo(
          storeName,
          storeLogoUrl,
          logoBytes,
        );

        return _StorePrintInfo(name: storeName, logoDataUrl: logoDataUrl);
      }
    } catch (e) {
      print('⚠️ No se pudo cargar datos de tienda para impresión web: $e');
    }

    return const _StorePrintInfo(name: 'Inventtia');
  }

  String? _bytesToDataUrl(Uint8List? bytes, String? logoUrl) {
    if (bytes == null || bytes.isEmpty) {
      return null;
    }

    final mimeType = _resolveLogoMimeType(logoUrl);
    return 'data:$mimeType;base64,${base64Encode(bytes)}';
  }

  String _resolveLogoMimeType(String? logoUrl) {
    final uri = logoUrl != null ? Uri.tryParse(logoUrl) : null;
    final path = uri?.path.toLowerCase() ?? '';

    if (path.endsWith('.jpg') || path.endsWith('.jpeg')) {
      return 'image/jpeg';
    }
    if (path.endsWith('.webp')) {
      return 'image/webp';
    }
    if (path.endsWith('.gif')) {
      return 'image/gif';
    }
    return 'image/png';
  }

  Future<Uint8List?> _downloadImageBytes(String? url) async {
    if (url == null || url.isEmpty) return null;

    const objectPrefix =
        'https://vsieeihstajlrdvpuooh.supabase.co/storage/v1/object/public/images_back/';
    const renderPrefix =
        'https://vsieeihstajlrdvpuooh.supabase.co/storage/v1/render/image/public/images_back/';

    final renderUrl =
        url.contains(objectPrefix)
            ? '${url.replaceFirst(objectPrefix, renderPrefix)}?width=500&height=600'
            : url;

    try {
      final response = await http.get(Uri.parse(renderUrl));
      if (response.statusCode == 200) {
        return response.bodyBytes;
      }
      return null;
    } catch (e) {
      print('⚠️ No se pudo descargar imagen de tienda: $e');
      return null;
    }
  }

  /// Muestra diálogo de confirmación de impresión para web
  Future<bool> showPrintConfirmationDialog(
    BuildContext context,
    Order order,
  ) async {
    return await showDialog<bool>(
          context: context,
          builder: (BuildContext context) {
            return AlertDialog(
              title: Row(
                children: [
                  Icon(Icons.print, color: Colors.blue),
                  SizedBox(width: 8),
                  Text('Imprimir Factura'),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('¿Deseas imprimir la factura de la orden?'),
                  SizedBox(height: 12),
                  Container(
                    padding: EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.blue[50],
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.blue[200]!),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Orden: ${order.id}',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                        Text('Cliente: ${order.buyerName ?? 'Sin nombre'}'),
                        Text('Total: \$${order.total.toStringAsFixed(2)}'),
                        Text('Productos: ${order.distinctItemCount}'),
                      ],
                    ),
                  ),
                  SizedBox(height: 12),
                  Container(
                    padding: EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.amber[50],
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: Colors.amber[200]!),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.info_outline,
                          color: Colors.amber[700],
                          size: 16,
                        ),
                        SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Se abrirá el diálogo de impresión del navegador',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.amber[700],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(false),
                  child: Text('Cancelar'),
                ),
                ElevatedButton.icon(
                  onPressed: () => Navigator.of(context).pop(true),
                  icon: Icon(Icons.print),
                  label: Text('Imprimir'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.blue,
                    foregroundColor: Colors.white,
                  ),
                ),
              ],
            );
          },
        ) ??
        false;
  }

  /// Imprime la factura usando la API de impresión del navegador
  /// Imprime ticket del cliente, copia del vendedor y guía de picking para el almacenero
  Future<bool> printInvoice(Order order) async {
    try {
      print('🖨️ Iniciando impresión web completa para orden ${order.id}');

      // Tickets según la configuración de la tienda (`tickets_a_imprimir`).
      final plan = await TicketPlan.cargar(order);
      print(
        '🧾 Tickets a imprimir: ${plan.secuencia.map((t) => t.clave).join(', ')}',
      );
      if (plan.vacio) {
        print('ℹ️ La tienda no tiene tickets configurados para imprimir');
        return true;
      }

      for (var i = 0; i < plan.secuencia.length; i++) {
        final tipo = plan.secuencia[i];
        print('🖨️ Imprimiendo ${tipo.clave} (${i + 1}/${plan.secuencia.length})');

        final bool ok;
        switch (tipo) {
          case TicketTipo.factura:
            ok = await _printCustomerTicket(order);
          case TicketTipo.almacen:
            ok = await _printWarehousePickingSlip(order);
          case TicketTipo.caja:
            ok = await _printCustomerTicket(order, copyLabel: 'COPIA VENDEDOR');
        }

        if (!ok) {
          print('❌ ${tipo.clave} falló al imprimir');
          return false;
        }

        // Esperar entre impresiones para evitar problemas
        if (i < plan.secuencia.length - 1) {
          print('⏳ Esperando 2 segundos antes del siguiente ticket...');
          await Future.delayed(const Duration(seconds: 2));
        }
      }

      return true;
    } catch (e) {
      print('❌ Error imprimiendo factura web: $e');
      return false;
    }
  }

  /// Imprime múltiples recibos del cliente en una sola impresión
  Future<bool> printCustomerReceiptsBatch(List<Order> orders) async {
    if (orders.isEmpty) {
      print('⚠️ No hay órdenes para impresión por lote');
      return false;
    }

    try {
      print('🖨️ Iniciando impresión web por lote (${orders.length} órdenes)');

      final batchHtml = await _generateCustomerTicketsBatchHtml(orders);
      final blob = html.Blob([batchHtml], 'text/html');
      final url = html.Url.createObjectUrlFromBlob(blob);

      html.window.open(url, '_blank');

      Future.delayed(Duration(milliseconds: 100), () {
        try {
          html.Url.revokeObjectUrl(url);
        } catch (e) {
          print('❌ Error al limpiar URL del lote: $e');
        }
      });

      print('✅ Recibos de cliente por lote enviados a impresión web');
      return true;
    } catch (e) {
      print('❌ Error imprimiendo recibos por lote: $e');
      return false;
    }
  }

  /// Imprime el ticket del cliente (o copia del vendedor)
  Future<bool> _printCustomerTicket(Order order, {String? copyLabel}) async {
    try {
      // Generar el HTML del ticket del cliente
      final customerHtml = await _generateCustomerTicketHtml(
        order,
        copyLabel: copyLabel,
      );

      // Crear un blob con el HTML
      final blob = html.Blob([customerHtml], 'text/html');
      final url = html.Url.createObjectUrlFromBlob(blob);

      // Abrir en nueva ventana
      html.window.open(url, '_blank');

      // Limpiar el URL inmediatamente después de abrir
      Future.delayed(Duration(milliseconds: 100), () {
        try {
          html.Url.revokeObjectUrl(url);
        } catch (e) {
          print('❌ Error al limpiar URL del ticket: $e');
        }
      });

      final label =
          (copyLabel != null && copyLabel.isNotEmpty)
              ? copyLabel.toLowerCase()
              : 'cliente';
      print('✅ Ticket $label enviado a impresión web');
      return true;
    } catch (e) {
      final label =
          (copyLabel != null && copyLabel.isNotEmpty)
              ? copyLabel.toLowerCase()
              : 'cliente';
      print('❌ Error imprimiendo ticket $label: $e');
      return false;
    }
  }

  /// Imprime la guía de picking para el almacenero
  Future<bool> _printWarehousePickingSlip(Order order) async {
    try {
      // Generar el HTML de la guía de picking
      final warehouseHtml = await _generateWarehousePickingSlipHtml(order);

      // Crear un blob con el HTML
      final blob = html.Blob([warehouseHtml], 'text/html');
      final url = html.Url.createObjectUrlFromBlob(blob);

      // Abrir en nueva ventana
      html.window.open(url, '_blank');

      // Limpiar el URL inmediatamente después de abrir
      Future.delayed(Duration(milliseconds: 100), () {
        try {
          html.Url.revokeObjectUrl(url);
        } catch (e) {
          print('❌ Error al limpiar URL de picking: $e');
        }
      });

      print('✅ Guía de picking enviada a impresión web');
      return true;
    } catch (e) {
      print('❌ Error imprimiendo guía de picking: $e');
      return false;
    }
  }

  String _paymentSummaryHtml(Order order, {bool showPaymentMethod = true}) {
    final receiptOptions = ReceiptOptions(
      order,
      restaurantMode: StoreConfigService.modoRestauranteSync,
    );
    if (!showPaymentMethod || !receiptOptions.showPaymentMethod) return '';
    final payments = PriceUtils.normalizePayments(order.pagos);
    if (payments.isNotEmpty) {
      return payments.map((payment) {
        final method = PriceUtils.paymentMethodName(payment);
        return '<div class="info-line">PAGO: $method — ${PriceUtils.formatPaymentAmount(payment)}</div>';
      }).join();
    }
    final totals = <String, double>{};
    for (final item in order.items) {
      final method = item.paymentMethod;
      if (method == null) continue;
      totals[method.displayName] =
          (totals[method.displayName] ?? 0) + item.subtotal;
    }
    if (totals.isEmpty) return '';
    return totals.entries
        .map((entry) =>
            '<div class="info-line">PAGO: ${entry.key} — ${entry.value.toStringAsFixed(2)} CUP</div>')
        .join();
  }

  /// Genera el HTML del ticket del cliente para impresión
  Future<String> _generateCustomerTicketHtml(
    Order order, {
    String? copyLabel,
  }) async {
    final storeInfo = await _getStorePrintInfo();
    final usdRate = await _getUsdRateForPrint();
    final receiptOptions = ReceiptOptions(
      order,
      restaurantMode: StoreConfigService.modoRestauranteSync,
    );
    final paymentSummaryHtml = _paymentSummaryHtml(
      order,
      showPaymentMethod: await _shouldShowPaymentMethodOnTicket(),
    );
    final mesaHtml = receiptOptions.mesaLabel == null
        ? ''
        : '<div class="info-line">MESA: ${htmlEscape.convert(receiptOptions.mesaLabel!)}</div>';
    final storeName = storeInfo.name;
    final headerLogoHtml =
        storeInfo.logoDataUrl != null
            ? '<img class="store-logo" src="${storeInfo.logoDataUrl}" alt="Logo $storeName" />'
            : storeName;
    final footerLogoHtml =
        storeInfo.logoDataUrl != null
            ? '<img class="footer-logo" src="${storeInfo.logoDataUrl}" alt="Logo $storeName" />'
            : '';

    // Fecha y hora actual
    final now = DateTime.now();
    final dateStr =
        '${now.day.toString().padLeft(2, '0')}/${now.month.toString().padLeft(2, '0')}/${now.year}';
    final timeStr =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

    // Generar filas de productos (formato igual al Bluetooth)
    final ticketPayments = PriceUtils.normalizePayments(order.pagos);
    String ticketMoney(double cupAmount) => PriceUtils.formatTicketMoney(
      cupAmount,
      ticketPayments,
      fallbackRate: usdRate,
    );

    // producto-v1 ya trae el importe en su moneda. No se vuelve a dividir
    // por la tasa: eso convertía 240 USD en 0.28 USD.
    final servicentroTicket = order.versionMonetaria != 'producto-v1' &&
        ServicentroService.modoServicentroSync &&
        order.items.length == 1;
    final productRows = servicentroTicket
        ? () {
            final item = order.items.first;
            return '''
        <div class="sc-qty">${PriceUtils.formatQuantity(item.cantidad)}</div>
        <div class="sc-name">${htmlEscape.convert(item.nombre)}</div>
        <div class="sc-price">${ticketMoney(item.cantidad * item.precioUnitario)}</div>
          ''';
          }()
        : TicketData.productos(order, dineroLegacy: ticketMoney)
            .map(
              (linea) => '''
        <div class="product-line">${htmlEscape.convert(linea.cantidad)}x ${htmlEscape.convert(linea.nombre)}</div>
        <div class="product-price">${htmlEscape.convert(linea.subtotal)}</div>
          ''',
            )
            .join('');

    final copyLabelHtml =
        copyLabel != null && copyLabel.isNotEmpty
            ? '<div class="copy-label">$copyLabel</div>'
            : '';

    // Líneas de descuento si existe
    String discountHtml = '';
    if (order.versionMonetaria != 'producto-v1' && order.descuento != null) {
      final double montoReal = ((order.descuento!['monto_real'] ?? order.total) as num).toDouble();
      final double montoDescontado = ((order.descuento!['monto_descontado'] ?? 0) as num).toDouble();
      if (montoDescontado > 0) {
        discountHtml = '''
        <div class="total-line">SUBTOTAL: ${ticketMoney(montoReal)}</div>
        <div class="total-line" style="color:#e53e3e;">DESCUENTO: -${ticketMoney(montoDescontado)}</div>
        ''';
      }
    }

    final vendorName =
        await _getLoggedInUserName() ?? order.sellerName ?? '';
    final vendorHtml =
        vendorName.isNotEmpty
            ? '<div class="info-line">VENDEDOR: $vendorName</div>'
            : '';
    // La copia del vendedor (recibo de caja) es igual que la factura: solo
    // cambia la etiqueta de la copia.
    const notesHtml =
        '<div class="notes">Con la tecnología de<br/>Inventtia S.R.L.</div>';
    final thanksHtml = '''
    <div class="footer">
        <div>${receiptOptions.thanksMessage}</div>
        <div>$storeName</div>
    </div>
''';
    // «TOTAL MONEDA» a la izquierda y el monto a la derecha, por moneda.
    final totalsHtml = TicketData.totales(
      order,
      pagos: ticketPayments,
      usdRate: usdRate,
    ).map((t) => '<div class="final-total"><span>TOTAL ${t.moneda}</span><span>${t.monto}</span></div>').join();

    return '''
<!DOCTYPE html>
<html>
<head>
    <meta charset="UTF-8">
    <title>Factura - ${order.id}</title>
    <style>
        @media print {
            body { margin: 0; }
            .no-print { display: none; }
        }
        body {
            font-family: 'Courier New', monospace;
            font-size: 14px;
            line-height: 1.2;
            margin: 20px auto;
            color: #000;
            max-width: 400px;
            text-align: center;
        }
        .batch-header {
            text-align: center;
            margin-bottom: 20px;
        }
        .header {
            text-align: center;
            margin-bottom: 16px;
        }
        .store-name {
            font-size: 24px;
            font-weight: bold;
            margin-bottom: 5px;
        }
        .store-logo {
            max-width: 160px;
            max-height: 80px;
            object-fit: contain;
            display: block;
            margin: 0 auto 6px;
        }
        .footer-logo {
            max-width: 120px;
            max-height: 60px;
            object-fit: contain;
            display: block;
            margin: 0 auto 6px;
        }
        .system-name {
            font-size: 14px;
            margin-bottom: 5px;
        }
        .invoice-title {
            font-size: 16px;
            font-weight: bold;
            margin-bottom: 10px;
        }
        .batch-title {
            font-size: 16px;
            font-weight: bold;
            margin-bottom: 10px;
        }
        .copy-label {
            font-size: 13px;
            font-weight: bold;
            letter-spacing: 1px;
            margin-bottom: 8px;
        }
        .separator {
            text-align: center;
            margin: 10px 0;
            font-weight: bold;
        }
        .info-section {
            text-align: left;
            margin: 15px 0;
        }
        .info-line {
            margin: 3px 0;
            font-weight: bold;
        }
        .products-header {
            text-align: left;
            font-weight: bold;
            margin: 15px 0 5px 0;
        }
        .product-line {
            text-align: left;
            margin: 2px 0;
            font-weight: bold;
            font-size: calc(1em + 2pt);
        }
        .product-price {
            text-align: right;
            margin: 2px 0;
            font-weight: bold;
            font-size: calc(1em + 2pt);
        }
        .sc-qty {
            text-align: center;
            font-size: 1.85em;
            font-weight: bold;
            margin: 14px 0 10px 0;
            line-height: 1.2;
        }
        .sc-name {
            text-align: center;
            font-size: 1.35em;
            font-weight: bold;
            margin: 10px 0 14px 0;
            line-height: 1.25;
        }
        .sc-price {
            text-align: center;
            margin: 8px 0 12px 0;
        }
        .totals-section {
            margin: 15px 0;
        }
        .total-line {
            text-align: right;
            margin: 3px 0;
            font-weight: bold;
        }
        .final-total {
            font-size: 18px;
            font-weight: bold;
            display: flex;
            justify-content: space-between;
            margin: 5px 0;
        }
        .footer {
            text-align: center;
            margin-top: 20px;
        }
        .notes {
            text-align: left;
            margin: 15px 0;
        }
        @media print {
            body { margin: 0; font-size: 12px; }
        }
    </style>
</head>
<body>
    <div class="header">
        <div class="store-name">$headerLogoHtml</div>
        <div class="system-name">$storeName</div>
        <div class="invoice-title">FACTURA DE VENTA</div>
        $copyLabelHtml
        <div class="separator">================================</div>
    </div>

    <div class="info-section">
        <div class="info-line">ORDEN: ${order.id}</div>
        $mesaHtml
        $vendorHtml
        ${order.tpvName != null && order.tpvName!.isNotEmpty ? '<div class="info-line">TPV: ${order.tpvName}</div>' : ''}
        ${order.buyerName != null && order.buyerName!.isNotEmpty ? '<div class="info-line">CLIENTE: ${order.buyerName}</div>' : ''}
        ${order.buyerPhone != null && order.buyerPhone!.isNotEmpty ? '<div class="info-line">TELEFONO: ${order.buyerPhone}</div>' : ''}
        <div class="info-line">FECHA: $dateStr $timeStr</div>
        $paymentSummaryHtml
    </div>

    <div class="products-header">PRODUCTOS:</div>
    <div class="separator">--------------------------------</div>
    
    $productRows

    <div class="totals-section">
        <div class="separator">--------------------------------</div>
        $discountHtml
        $totalsHtml
    </div>

    $thanksHtml

    $notesHtml

    <script>
        // Auto-imprimir cuando se carga la página
        window.onload = function() {
            setTimeout(function() {
                window.print();
                
                // Cerrar la ventana después de imprimir
                setTimeout(function() {
                    window.close();
                }, 1000);
            }, 800);
        };
        
        // También manejar el evento afterprint para cerrar
        window.onafterprint = function() {
            setTimeout(function() {
                window.close();
            }, 500);
        };
    </script>
</body>
</html>
    ''';
  }

  Future<String> _generateCustomerTicketsBatchHtml(List<Order> orders) async {
    final storeInfo = await _getStorePrintInfo();
    final usdRate = await _getUsdRateForPrint();
    final loggedInUserName = await _getLoggedInUserName();
    final showPaymentMethod = await _shouldShowPaymentMethodOnTicket();
    final storeName = storeInfo.name;
    final headerLogoHtml =
        storeInfo.logoDataUrl != null
            ? '<img class="store-logo" src="${storeInfo.logoDataUrl}" alt="Logo $storeName" />'
            : storeName;

    final now = DateTime.now();
    final dateStr =
        '${now.day.toString().padLeft(2, '0')}/${now.month.toString().padLeft(2, '0')}/${now.year}';
    final timeStr =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

    final ticketsHtml = orders
        .map((order) {
          final receiptOptions = ReceiptOptions(
            order,
            restaurantMode: StoreConfigService.modoRestauranteSync,
          );
          final paymentSummaryHtml = _paymentSummaryHtml(
            order,
            showPaymentMethod: showPaymentMethod,
          );
          final mesaHtml = receiptOptions.mesaLabel == null
              ? ''
              : '<div class="info-line">MESA: ${htmlEscape.convert(receiptOptions.mesaLabel!)}</div>';
          final ticketPayments = PriceUtils.normalizePayments(order.pagos);
          String ticketMoney(double cupAmount) => PriceUtils.formatTicketMoney(
            cupAmount,
            ticketPayments,
            fallbackRate: usdRate,
          );
          final servicentroTicket = order.versionMonetaria != 'producto-v1' &&
              ServicentroService.modoServicentroSync &&
              order.items.length == 1;
          final productRows = servicentroTicket
              ? () {
                  final item = order.items.first;
                  return '''
        <div class="sc-qty">${PriceUtils.formatQuantity(item.cantidad)}</div>
        <div class="sc-name">${htmlEscape.convert(item.nombre)}</div>
        <div class="sc-price">\$${item.precioUnitario.toStringAsFixed(0)} = \$${(item.cantidad * item.precioUnitario).toStringAsFixed(0)}</div>
          ''';
                }()
              : TicketData.productos(order, dineroLegacy: ticketMoney)
                  .map(
                    (linea) => '''
        <div class="product-line">${htmlEscape.convert(linea.cantidad)}x ${htmlEscape.convert(linea.nombre)}</div>
        <div class="product-price">${htmlEscape.convert(linea.subtotal)}</div>
          ''',
                  )
                  .join('');

          const notesHtml =
              '<div class="notes">Con la tecnología de<br/>Inventtia S.R.L.</div>';
          final displayVendor = (loggedInUserName != null &&
                  loggedInUserName.isNotEmpty)
              ? loggedInUserName
              : (order.sellerName ?? '');
          final vendorHtml =
              displayVendor.isNotEmpty
                  ? '<div class="info-line">VENDEDOR: $displayVendor</div>'
                  : '';

          // Líneas de descuento si existe
          String batchDiscountHtml = '';
          if (order.versionMonetaria != 'producto-v1' && order.descuento != null) {
            final double montoReal = ((order.descuento!['monto_real'] ?? order.total) as num).toDouble();
            final double montoDescontado = ((order.descuento!['monto_descontado'] ?? 0) as num).toDouble();
            if (montoDescontado > 0) {
              batchDiscountHtml = '''
              <div class="total-line">SUBTOTAL: \$${montoReal.toStringAsFixed(0)}</div>
              <div class="total-line" style="color:#e53e3e;">DESCUENTO: -\$${montoDescontado.toStringAsFixed(0)}</div>
              ''';
            }
          }

          return '''
    <section class="ticket">
      <div class="header">
        <div class="invoice-title">FACTURA DE VENTA</div>
        <div class="separator">================================</div>
      </div>

      <div class="info-section">
        <div class="info-line">ORDEN: ${order.id}</div>
        $mesaHtml
        $vendorHtml
        ${order.tpvName != null && order.tpvName!.isNotEmpty ? '<div class="info-line">TPV: ${order.tpvName}</div>' : ''}
        ${order.buyerName != null && order.buyerName!.isNotEmpty ? '<div class="info-line">CLIENTE: ${order.buyerName}</div>' : ''}
        ${order.buyerPhone != null && order.buyerPhone!.isNotEmpty ? '<div class="info-line">TELEFONO: ${order.buyerPhone}</div>' : ''}
        <div class="info-line">FECHA: $dateStr $timeStr</div>
        $paymentSummaryHtml
      </div>

      <div class="products-header">PRODUCTOS:</div>
      <div class="separator">--------------------------------</div>

      $productRows

      <div class="totals-section">
        <div class="separator">--------------------------------</div>
        $batchDiscountHtml
        ${TicketData.totales(order, pagos: ticketPayments, usdRate: usdRate).map((t) => '<div class="final-total"><span>TOTAL ${t.moneda}</span><span>${t.monto}</span></div>').join()}
      </div>

      <div class="footer">
        <div>${receiptOptions.thanksMessage}</div>
        <div>$storeName</div>
      </div>

      $notesHtml
    </section>
      ''';
        })
        .join('<div class="ticket-divider"></div>');

    return '''
<!DOCTYPE html>
<html>
<head>
    <meta charset="UTF-8">
    <title>Facturas por lote</title>
    <style>
        @media print {
            body { margin: 0; }
            .no-print { display: none; }
        }
        body {
            font-family: 'Courier New', monospace;
            font-size: 14px;
            line-height: 1.2;
            margin: 20px auto;
            color: #000;
            max-width: 400px;
            text-align: center;
        }
        .ticket {
            margin-bottom: 18px;
        }
        .ticket-divider {
            border-top: 2px dashed #000;
            margin: 16px 0;
        }
        .header {
            text-align: center;
            margin-bottom: 20px;
        }
        .store-name {
            font-size: 24px;
            font-weight: bold;
            margin-bottom: 5px;
        }
        .store-logo {
            max-width: 160px;
            max-height: 80px;
            object-fit: contain;
            display: block;
            margin: 0 auto 6px;
        }
        .system-name {
            font-size: 14px;
            margin-bottom: 5px;
        }
        .invoice-title {
            font-size: 16px;
            font-weight: bold;
            margin-bottom: 10px;
        }
        .separator {
            text-align: center;
            margin: 10px 0;
            font-weight: bold;
        }
        .info-section {
            text-align: left;
            margin: 15px 0;
        }
        .info-line {
            margin: 3px 0;
            font-weight: bold;
        }
        .products-header {
            text-align: left;
            font-weight: bold;
            margin: 15px 0 5px 0;
        }
        .product-line {
            text-align: left;
            margin: 2px 0;
            font-weight: bold;
            font-size: calc(1em + 2pt);
        }
        .product-price {
            text-align: right;
            margin: 2px 0;
            font-weight: bold;
            font-size: calc(1em + 2pt);
        }
        .sc-qty {
            text-align: center;
            font-size: 1.85em;
            font-weight: bold;
            margin: 14px 0 10px 0;
            line-height: 1.2;
        }
        .sc-name {
            text-align: center;
            font-size: 1.35em;
            font-weight: bold;
            margin: 10px 0 14px 0;
            line-height: 1.25;
        }
        .sc-price {
            text-align: center;
            margin: 8px 0 12px 0;
        }
        .totals-section {
            margin: 15px 0;
        }
        .total-line {
            text-align: right;
            margin: 3px 0;
            font-weight: bold;
        }
        .final-total {
            font-size: 18px;
            font-weight: bold;
            display: flex;
            justify-content: space-between;
            margin: 5px 0;
        }
        .footer {
            text-align: center;
            margin-top: 20px;
        }
        .notes {
            text-align: left;
            margin: 15px 0;
        }
        @media print {
            body { margin: 0; font-size: 12px; }
        }
    </style>
</head>
<body>
    <div class="batch-header">
        <div class="store-name">$headerLogoHtml</div>
        <div class="system-name">$storeName</div>
        <div class="batch-title">FACTURAS POR LOTE</div>
        <div class="separator">================================</div>
    </div>

    $ticketsHtml

    <script>
        window.onload = function() {
            setTimeout(function() {
                window.print();
                setTimeout(function() {
                    window.close();
                }, 1000);
            }, 800);
        };

        window.onafterprint = function() {
            setTimeout(function() {
                window.close();
            }, 500);
        };
    </script>
</body>
</html>
    ''';
  }

  /// Genera el HTML de la guía de picking para el almacenero
  Future<String> _generateWarehousePickingSlipHtml(Order order) async {
    final storeInfo = await _getStorePrintInfo();
    final usdRate = await _getUsdRateForPrint();
    final storeName = storeInfo.name;
    final headerLogoHtml =
        storeInfo.logoDataUrl != null
            ? '<img class="store-logo" src="${storeInfo.logoDataUrl}" alt="Logo $storeName" />'
            : storeName;
    final footerLogoHtml =
        storeInfo.logoDataUrl != null
            ? '<img class="footer-logo" src="${storeInfo.logoDataUrl}" alt="Logo $storeName" />'
            : '';

    // Fecha y hora actual
    final now = DateTime.now();
    final dateStr =
        '${now.day.toString().padLeft(2, '0')}/${now.month.toString().padLeft(2, '0')}/${now.year}';
    final timeStr =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

    // Generar filas de productos con ubicaciones de almacén - nombre completo
    final productRows = order.items
        .where((item) => item.subtotal > 0)
        .map((item) {
          final ubicacion =
              item.ubicacionAlmacen.trim().isEmpty ? 'N/A' : item.ubicacionAlmacen;
          String productName = item.nombre;

          return '''
        <div class="product-item">
          <div class="product-line">${PriceUtils.formatQuantity(item.cantidad).padLeft(3, ' ')}x $productName</div>
          <div class="location-line">     Ubic: $ubicacion</div>
        </div>
        <div class="product-separator">- - - - - - - - - - - - - -</div>
          ''';
        })
        .join('');

    return '''
<!DOCTYPE html>
<html>
<head>
    <meta charset="UTF-8">
    <title>Guía de Picking - ${order.id}</title>
    <style>
        @media print {
            body { margin: 0; }
            .no-print { display: none; }
        }
        body {
            font-family: 'Courier New', monospace;
            font-size: 14px;
            line-height: 1.2;
            margin: 20px auto;
            color: #000;
            max-width: 400px;
            text-align: center;
        }
        .header {
            text-align: center;
            margin-bottom: 20px;
        }
        .store-name {
            font-size: 24px;
            font-weight: bold;
            margin-bottom: 5px;
        }
        .store-logo {
            max-width: 160px;
            max-height: 80px;
            object-fit: contain;
            display: block;
            margin: 0 auto 6px;
        }
        .footer-logo {
            max-width: 120px;
            max-height: 60px;
            object-fit: contain;
            display: block;
            margin: 0 auto 6px;
        }
        .system-name {
            font-size: 14px;
            margin-bottom: 5px;
        }
        .warehouse-title {
            font-size: 16px;
            font-weight: bold;
            margin-bottom: 5px;
        }
        .picking-title {
            font-size: 14px;
            margin-bottom: 10px;
        }
        .separator {
            text-align: center;
            margin: 10px 0;
            font-weight: bold;
        }
        .info-section {
            text-align: left;
            margin: 15px 0;
        }
        .info-line {
            margin: 3px 0;
            font-weight: bold;
        }
        .products-header {
            text-align: left;
            font-weight: bold;
            margin: 15px 0 5px 0;
        }
        .table-header {
            text-align: left;
            font-weight: bold;
            margin: 5px 0;
        }
        .product-item {
            text-align: left;
            margin: 8px 0;
        }
        .product-line {
            margin: 2px 0;
            font-weight: bold;
            word-wrap: break-word;
        }
        .location-line {
            margin: 2px 0;
        }
        .price-line {
            margin: 2px 0;
        }
        .product-separator {
            text-align: center;
            margin: 4px 0;
            color: #666;
        }
        .totals-section {
            margin: 15px 0;
        }
        .total-line {
            text-align: left;
            margin: 3px 0;
            font-weight: bold;
        }
        .footer {
            text-align: center;
            margin-top: 20px;
        }
        @media print {
            body { margin: 0; font-size: 12px; }
        }
    </style>
</head>
<body>
    <div class="header">
        <div class="store-name">$headerLogoHtml</div>
        <div class="system-name">$storeName</div>
        <div class="warehouse-title">COMPROBANTE DE ALMACEN</div>
        <div class="picking-title">GUIA DE PICKING</div>
        <div class="separator">================================</div>
    </div>

    <div class="info-section">
        <div class="info-line">ORDEN: ${order.id}</div>
        <div class="info-line">FECHA: $dateStr $timeStr</div>
        ${order.buyerName != null && order.buyerName!.isNotEmpty ? '<div class="info-line">CLIENTE: ${order.buyerName}</div>' : ''}
        <div class="info-line">ESTADO: ${order.status.displayName.toUpperCase()}</div>
    </div>

    <div class="products-header">PRODUCTOS A RECOGER:</div>
    <div class="separator">--------------------------------</div>
    <div class="table-header">CANT | PRODUCTO | UBICACION</div>
    <div class="separator">--------------------------------</div>
    
    $productRows

    <div class="totals-section">
        <div class="separator">--------------------------------</div>
        <div class="total-line">TOTAL PRODUCTOS: ${order.distinctItemCount}</div>
    </div>

    <div class="footer">
        $footerLogoHtml
        <div>$storeName</div>
        <div>Sistema de Almacen</div>
    </div>

    <script>
        // Auto-imprimir cuando se carga la página
        window.onload = function() {
            setTimeout(function() {
                window.print();
                
                // Cerrar la ventana después de imprimir
                setTimeout(function() {
                    window.close();
                }, 1000);
            }, 800);
        };
        
        // También manejar el evento afterprint para cerrar
        window.onafterprint = function() {
            setTimeout(function() {
                window.close();
            }, 500);
        };
    </script>
</body>
</html>
    ''';
  }

  /// Verifica si la impresión web está disponible
  bool isWebPrintingAvailable() {
    try {
      return html.window.navigator.userAgent.isNotEmpty;
    } catch (e) {
      return false;
    }
  }

  /// Obtiene información sobre las capacidades de impresión web
  Map<String, dynamic> getWebPrintingInfo() {
    return {
      'available': isWebPrintingAvailable(),
      'platform': 'Web',
      'method': 'Browser Print API',
      'supports_network_printers': true,
      'supports_usb_printers': true,
      'description':
          'Impresión a través del navegador web. Soporta impresoras de red y USB conectadas al sistema.',
    };
  }
}
