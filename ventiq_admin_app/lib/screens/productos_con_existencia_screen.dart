import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../config/app_colors.dart';
import '../services/estudio_inversion_service.dart';
import '../services/permissions_service.dart';
import '../widgets/linea_recuperacion_inversion.dart';
import 'estudio_inversion_producto_dialog.dart';
import '../widgets/admin_navigation_chrome.dart';
import '../widgets/admin_drawer.dart';

/// Productos con saldo positivo. Cada uno abre el mismo estudio de inversión.
/// Solo el dueño.
class ProductosConExistenciaScreen extends StatefulWidget {
  const ProductosConExistenciaScreen({super.key});

  @override
  State<ProductosConExistenciaScreen> createState() => _ProductosConExistenciaScreenState();
}

class _ProductosConExistenciaScreenState extends State<ProductosConExistenciaScreen> {
  List<ProductoConExistencia>? _productos;
  Object? _error;
  bool _cargando = true;
  bool _permitido = false;
  String _busqueda = '';

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  Future<void> _cargar() async {
    if (_productos != null) {
      setState(() {
        _cargando = true;
        _error = null;
      });
    }
    try {
      final permitido = await PermissionsService().canViewGanancias();
      if (!mounted) return;
      if (!permitido) {
        setState(() {
          _permitido = false;
          _productos = const [];
          _cargando = false;
        });
        return;
      }
      final lista = await EstudioInversionService().listarConExistencia();
      if (!mounted) return;
      setState(() {
        _permitido = true;
        _productos = lista;
        _cargando = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _cargando = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final productos = _productos;
    return Scaffold(
      appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        actions: const [EndDrawerButton()],
        title: const Text('Productos con existencia'),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
      ),
      endDrawer: const AdminDrawer(),
      body: !_cargando && !_permitido
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Solo el dueño puede ver el estudio de inversión.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.textSecondary),
                ),
              ),
            )
          : productos == null
          ? _cargando
              ? const Center(child: CircularProgressIndicator())
              : Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'No se pudo cargar el inventario: $_error',
                      style: const TextStyle(color: AppColors.error),
                    ),
                  ),
                )
          : _lista(productos),
    );
  }

  Widget _lista(List<ProductoConExistencia> productos) {
    final filtro = _busqueda.trim().toLowerCase();
    final visibles = filtro.isEmpty
        ? productos
        : productos.where((p) => p.nombre.toLowerCase().contains(filtro)).toList();
    return Column(
      children: [
        if (_cargando) const LinearProgressIndicator(),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Text(
              'No se pudo actualizar el listado: $_error',
              style: const TextStyle(color: AppColors.error),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: TextField(
            decoration: const InputDecoration(
              hintText: 'Buscar producto',
              prefixIcon: Icon(Icons.search),
              border: OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: (texto) => setState(() => _busqueda = texto),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              '${visibles.length} con existencia',
              style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
            ),
          ),
        ),
        Expanded(
          child: visibles.isEmpty
              ? const Center(child: Text('Ningún producto tiene existencia ahora.'))
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  itemCount: visibles.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    return _TarjetaProducto(
                      producto: visibles[index],
                      alVolver: _cargar,
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _TarjetaProducto extends StatelessWidget {
  final ProductoConExistencia producto;
  final VoidCallback alVolver;

  const _TarjetaProducto({required this.producto, required this.alVolver});

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () async {
          final cambio = await showEstudioInversionProducto(
            context,
            idProducto: producto.idProducto,
            nombreProducto: producto.nombre,
          );
          if (cambio) alVolver();
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      producto.nombre,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, height: 1.2),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${_cantidad(producto.existenciasBase)} u. en inventario',
                      style: const TextStyle(color: AppColors.textSecondary, fontSize: 13),
                    ),
                    const SizedBox(height: 10),
                    _linea('Costo', _precio(producto.costoUnitarioUsd)),
                    const SizedBox(height: 2),
                    _linea('Venta', _venta(producto)),
                    if (producto.marca != null) ...[
                      const SizedBox(height: 10),
                      BarraRecuperacion(marca: producto.marca!),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Widget _linea(String etiqueta, String valor) {
  return Row(
    children: [
      SizedBox(
        width: 52,
        child: Text(
          etiqueta,
          style: const TextStyle(color: AppColors.textSecondary, fontSize: 13),
        ),
      ),
      Expanded(
        child: Text(
          valor,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
      ),
    ],
  );
}

String _venta(ProductoConExistencia producto) {
  if (producto.precioUsd != null) return _moneda(producto.precioUsd!, 'USD');
  if (producto.precioCup != null) return _moneda(producto.precioCup!, 'CUP');
  return 'Sin precio';
}

String _precio(double? valor) {
  if (valor == null) return 'Sin costo';
  return _moneda(valor, 'USD');
}

String _cantidad(double valor) {
  if (valor == valor.roundToDouble()) return valor.toStringAsFixed(0);
  return valor.toStringAsFixed(2);
}

String _moneda(double valor, String codigo) {
  final texto = NumberFormat.currency(locale: 'es', symbol: '\$').format(valor);
  return '$texto $codigo';
}
