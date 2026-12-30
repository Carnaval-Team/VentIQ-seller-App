import 'package:flutter/material.dart';

import '../config/app_colors.dart';
import '../services/cxc_service.dart';
import '../widgets/admin_drawer.dart';
import '../widgets/admin_navigation_chrome.dart';

class CxcOrdenDetalleScreen extends StatefulWidget {
  final int idOperacion;
  final String? clienteNombre;

  const CxcOrdenDetalleScreen({
    super.key,
    required this.idOperacion,
    this.clienteNombre,
  });

  @override
  State<CxcOrdenDetalleScreen> createState() => _CxcOrdenDetalleScreenState();
}

class _CxcOrdenDetalleScreenState extends State<CxcOrdenDetalleScreen> {
  bool _isLoading = true;
  String? _error;
  Map<String, dynamic>? _detalle;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final detalle = await CxcService.detalleOrden(widget.idOperacion);
      if (!mounted) return;
      setState(() {
        _detalle = detalle;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudo cargar el detalle de la orden: $e';
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        title: Text(
          'Orden #${widget.idOperacion}',
          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
        ),
        backgroundColor: AppColors.primary,
        iconTheme: const IconThemeData(color: Colors.white),
        actions: [
          const EndDrawerButton(),
          IconButton(
            icon: const Icon(Icons.refresh, color: Colors.white),
            onPressed: _load,
          ),
        ],
      ),
      endDrawer: const AdminDrawer(),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? _buildError()
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      _buildCabecera(),
                      const SizedBox(height: 12),
                      _buildCliente(),
                      const SizedBox(height: 12),
                      _buildSolicitud(),
                      const SizedBox(height: 12),
                      _buildLineas(),
                      const SizedBox(height: 12),
                      _buildTotales(),
                      const SizedBox(height: 12),
                      _buildPagos(),
                    ],
                  ),
                ),
    );
  }

  Widget _buildError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error ?? '', textAlign: TextAlign.center),
            const SizedBox(height: 12),
            ElevatedButton(onPressed: _load, child: const Text('Reintentar')),
          ],
        ),
      ),
    );
  }

  Widget _buildCabecera() {
    final operacion = _mapa(_detalle?['operacion']);
    final venta = _mapa(_detalle?['venta']);
    final tpv = _mapa(_detalle?['tpv']);
    final vendedor = _mapa(_detalle?['vendedor']);
    final estado = _mapa(_detalle?['estado']);
    final nombreVendedor = [
      vendedor?['nombres'],
      vendedor?['apellidos'],
    ].where((p) => (p ?? '').toString().trim().isNotEmpty).join(' ');

    return _bloque(
      titulo: 'Venta',
      children: [
        _fila('Fecha', _fecha(operacion?['created_at'])),
        _fila('Estado', _nombreEstado(estado?['estado'])),
        _fila('TPV', tpv?['denominacion']?.toString() ?? '—'),
        _fila('Vendedor', nombreVendedor.isEmpty ? '—' : nombreVendedor),
        _fila(
          'Versión',
          venta?['version_monetaria']?.toString() ?? 'legacy',
        ),
        _fila(
          'Cobro',
          venta?['es_pagada'] == true ? 'Pagada' : 'Cuenta por cobrar',
        ),
        if ((venta?['codigo_promocion'] ?? '').toString().trim().isNotEmpty)
          _fila('Promoción', venta!['codigo_promocion'].toString()),
        if ((operacion?['observaciones'] ?? '').toString().trim().isNotEmpty)
          _fila('Observaciones', operacion!['observaciones'].toString()),
      ],
    );
  }

  Widget _buildCliente() {
    final cliente = _mapa(_detalle?['cliente_cxc']);
    final venta = _mapa(_detalle?['venta']);
    return _bloque(
      titulo: 'Cliente CxC',
      children: [
        _fila(
          'Nombre',
          cliente?['nombre_completo']?.toString() ??
              widget.clienteNombre ??
              '—',
        ),
        _fila('Código', cliente?['codigo_cliente']?.toString() ?? '—'),
        _fila('Teléfono', _textoOGuion(cliente?['telefono'])),
        _fila('Documento', _textoOGuion(cliente?['documento_identidad'])),
        if (cliente?['bloqueado_cxc'] == true) _fila('Estado', 'Bloqueado'),
        if (venta?['id_cliente_cxc'] == null)
          _fila('Aviso', 'Esta venta no tiene cliente CxC asociado'),
      ],
    );
  }

  Widget _buildSolicitud() {
    final solicitud = _mapa(_detalle?['solicitud']);
    if (solicitud == null) {
      return _bloque(
        titulo: 'Solicitud',
        children: const [
          Text('Esta orden no tiene solicitud de aprobación.'),
        ],
      );
    }
    return _bloque(
      titulo: 'Solicitud',
      children: [
        _fila('Estado', solicitud['estado']?.toString() ?? '—'),
        _fila('Vía', solicitud['via']?.toString() ?? '—'),
        _fila('Monto', _monto(solicitud['monto'], moneda: 'CUP')),
        _fila('Pedida', _fecha(solicitud['created_at'])),
        if ((solicitud['autorizado_por_nombre'] ?? '').toString().trim().isNotEmpty)
          _fila('Autorizó', solicitud['autorizado_por_nombre'].toString()),
        if (solicitud['autorizado_en'] != null)
          _fila('Autorizada', _fecha(solicitud['autorizado_en'])),
        if ((solicitud['motivo_denegacion'] ?? '').toString().trim().isNotEmpty)
          _fila('Motivo', solicitud['motivo_denegacion'].toString()),
      ],
    );
  }

  Widget _buildLineas() {
    final lineas = _lista(_detalle?['lineas']);
    return _bloque(
      titulo: 'Productos',
      children: [
        if (lineas.isEmpty)
          const Text('Esta orden no tiene productos registrados.')
        else
          for (final linea in lineas) _lineaProducto(linea),
      ],
    );
  }

  Widget _lineaProducto(Map<String, dynamic> linea) {
    final nombre = linea['producto_nombre']?.toString() ?? 'Producto';
    final cantidad = _num(linea['cantidad']);
    final moneda = (linea['moneda_venta'] ?? '').toString().trim();
    final nativo = _num(linea['importe_neto_nativo']) ??
        _num(linea['precio_unitario_nativo']);
    final cup = _num(linea['importe_neto_cup_equivalente']) ??
        _num(linea['importe']);
    final precioNativo = _num(linea['precio_unitario_neto_nativo']) ??
        _num(linea['precio_unitario_nativo']) ??
        _num(linea['precio_unitario']);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            nombre,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 2),
          Text(
            [
              if (cantidad != null) 'Cantidad: ${_cantidad(cantidad)}',
              if (precioNativo != null)
                'Precio: ${_monto(precioNativo, moneda: moneda.isEmpty ? null : moneda)}',
              if ((linea['medio_pago'] ?? '').toString().trim().isNotEmpty)
                linea['medio_pago'].toString(),
            ].join(' · '),
            style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
          ),
          const SizedBox(height: 2),
          Text(
            [
              if (nativo != null && moneda.isNotEmpty)
                _monto(nativo, moneda: moneda),
              if (cup != null) _monto(cup, moneda: 'CUP'),
            ].join(' · '),
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  Widget _buildTotales() {
    final venta = _mapa(_detalle?['venta']);
    final lineas = _lista(_detalle?['lineas']);
    final porMoneda = <String, double>{};
    double cup = 0;
    var hayCup = false;
    for (final linea in lineas) {
      final moneda = (linea['moneda_venta'] ?? '').toString().trim();
      final nativo = _num(linea['importe_neto_nativo']);
      if (moneda.isNotEmpty && nativo != null) {
        porMoneda[moneda] = (porMoneda[moneda] ?? 0) + nativo;
      }
      final lineaCup = _num(linea['importe_neto_cup_equivalente']) ??
          _num(linea['importe']);
      if (lineaCup != null) {
        cup += lineaCup;
        hayCup = true;
      }
    }
    final importeVenta = _num(venta?['importe_total']);
    return _bloque(
      titulo: 'Totales',
      children: [
        if (porMoneda.isEmpty && !hayCup && importeVenta == null)
          const Text('No hay importes registrados en esta orden.')
        else ...[
          for (final entry in porMoneda.entries)
            _fila(entry.key, _monto(entry.value, moneda: entry.key)),
          if (hayCup) _fila('Equivalente CUP', _monto(cup, moneda: 'CUP')),
          if (!hayCup && importeVenta != null)
            _fila('Total', _monto(importeVenta, moneda: 'CUP')),
        ],
      ],
    );
  }

  Widget _buildPagos() {
    final pagos = _lista(_detalle?['pagos']);
    final venta = _mapa(_detalle?['venta']);
    return _bloque(
      titulo: 'Pagos',
      children: [
        if (pagos.isEmpty)
          Text(
            venta?['es_pagada'] == true
                ? 'No hay pagos registrados.'
                : 'Sin cobro: el importe queda en cuentas por cobrar.',
          )
        else
          for (final pago in pagos)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _fila(
                pago['medio_pago']?.toString() ?? 'Pago',
                [
                  _monto(pago['monto'], moneda: pago['moneda']?.toString()),
                  if (_num(pago['monto_cup_equivalente']) != null)
                    _monto(pago['monto_cup_equivalente'], moneda: 'CUP'),
                  if ((pago['referencia_pago'] ?? '').toString().trim().isNotEmpty)
                    'Ref. ${pago['referencia_pago']}',
                ].join(' · '),
              ),
            ),
      ],
    );
  }

  Widget _bloque({required String titulo, required List<Widget> children}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            titulo,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    );
  }

  Widget _fila(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(
              label,
              style: const TextStyle(color: AppColors.textSecondary),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Map<String, dynamic>? _mapa(Object? value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    return null;
  }

  List<Map<String, dynamic>> _lista(Object? value) {
    if (value is! List) return const [];
    return [
      for (final item in value)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  double? _num(Object? value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '');
  }

  String _textoOGuion(Object? value) {
    final texto = value?.toString().trim() ?? '';
    return texto.isEmpty ? '—' : texto;
  }

  String _monto(Object? value, {String? moneda}) {
    final n = _num(value);
    if (n == null) return '—';
    final codigo = (moneda ?? '').trim();
    return codigo.isEmpty
        ? n.toStringAsFixed(2)
        : '${n.toStringAsFixed(2)} $codigo';
  }

  String _cantidad(double value) {
    return value == value.roundToDouble()
        ? value.toStringAsFixed(0)
        : value.toStringAsFixed(2);
  }

  String _fecha(Object? value) {
    final fecha = DateTime.tryParse(value?.toString() ?? '');
    if (fecha == null) return '—';
    final local = fecha.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(local.day)}/${two(local.month)}/${local.year} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  String _nombreEstado(Object? value) {
    switch ((value as num?)?.toInt()) {
      case 1:
        return 'Pendiente';
      case 2:
        return 'Completada';
      case 3:
        return 'Cancelada';
      case 4:
        return 'En proceso';
      default:
        return '—';
    }
  }
}
