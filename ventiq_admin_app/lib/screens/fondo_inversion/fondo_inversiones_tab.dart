import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../models/fdi_inversiones.dart';
import '../../services/fondo_inversion_service.dart';
import 'resumen_widgets.dart';

/// Detalle de Inversiones: compras pendientes de recibir e inventario a
/// costo real, por inversor. Las monedas no se suman entre sí.
class FondoInversionesTab extends StatefulWidget {
  const FondoInversionesTab({super.key, required this.idTienda});

  final int? idTienda;

  @override
  State<FondoInversionesTab> createState() => _FondoInversionesTabState();
}

class _FondoInversionesTabState extends State<FondoInversionesTab>
    with SingleTickerProviderStateMixin {
  final _fondo = FondoInversionService();
  late final TabController _tabs;
  FdiInversionesResumen? _datos;
  String? _error;
  bool _cargando = true;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this);
    _cargar();
  }

  @override
  void didUpdateWidget(covariant FondoInversionesTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.idTienda != widget.idTienda) _cargar();
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _cargar() async {
    final id = widget.idTienda;
    if (id == null) {
      setState(() {
        _cargando = false;
        _error = 'Sin tienda asignada';
      });
      return;
    }
    setState(() {
      _cargando = true;
      _error = null;
    });
    try {
      final datos = await _fondo.inversionesResumen(id);
      if (!mounted) return;
      setState(() {
        _datos = datos;
        _cargando = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _cargando = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_cargando && _datos == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _datos == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              TextButton(onPressed: _cargar, child: const Text('Reintentar')),
            ],
          ),
        ),
      );
    }
    final datos = _datos ?? const FdiInversionesResumen();
    return RefreshIndicator(
      onRefresh: _cargar,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: _totales(datos),
          ),
          TabBar(
            controller: _tabs,
            labelColor: AppColors.primary,
            unselectedLabelColor: AppColors.textSecondary,
            tabs: const [
              Tab(text: 'Compras'),
              Tab(text: 'Inventario'),
            ],
          ),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                _listaCompras(datos),
                _listaInventario(datos),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _totales(FdiInversionesResumen datos) {
    if (datos.totales.isEmpty) {
      return const Text(
        'No hay capital invertido en compras por recibir ni en inventario.',
        style: TextStyle(color: AppColors.textSecondary),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final t in datos.totales)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              '${cifraMoneda(t.total)} ${t.moneda}'
              '  ·  Compras ${cifraMoneda(t.compras)}'
              '  ·  Inventario ${cifraMoneda(t.inventario)}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
      ],
    );
  }

  Widget _listaCompras(FdiInversionesResumen datos) {
    if (datos.compras.isEmpty) {
      return const Center(child: Text('No hay compras pendientes de recibir.'));
    }
    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      itemCount: datos.compras.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final f = datos.compras[i];
        return ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('${f.producto} · compra #${f.numeroCompra}'),
          subtitle: Text(
            '${f.inversor}'
            '${f.proveedor.isEmpty ? '' : ' · ${f.proveedor}'}'
            ' · ${f.cantidadPendiente} por recibir',
          ),
          trailing: Text(
            '${cifraMoneda(f.monto)} ${f.moneda}',
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        );
      },
    );
  }

  Widget _listaInventario(FdiInversionesResumen datos) {
    if (datos.inventario.isEmpty) {
      return const Center(
        child: Text('No hay inventario valorado a costo de recepción.'),
      );
    }
    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      itemCount: datos.inventario.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final f = datos.inventario[i];
        return ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(f.producto),
          subtitle: Text(
            '${f.inversor} · compra #${f.numeroCompra}'
            ' · ${f.cantidad} u. · costo ${cifraMoneda(f.costoReal)}',
          ),
          trailing: Text(
            '${cifraMoneda(f.monto)} ${f.moneda}',
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        );
      },
    );
  }
}
