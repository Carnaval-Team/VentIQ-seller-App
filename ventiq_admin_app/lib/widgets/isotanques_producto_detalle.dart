import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/app_colors.dart';
import '../models/combustible.dart';
import '../services/combustible_service.dart';
import '../services/user_preferences_service.dart';
import '../utils/formato_combustible.dart';

/// Isotanques de un combustible en el detalle del producto.
///
/// Las cifras salen de `fn_combustible_resumen` sin filtro de fechas: lo
/// recepcionado, lo vendido (FIFO del servidor), las mermas y lo disponible.
/// Un producto que no es combustible no pinta nada.
class IsotanquesProductoDetalle extends StatefulWidget {
  final int idProducto;

  /// Si ya se sabe que no es combustible, no se consulta. Null lo averigua.
  final bool? esCombustible;

  const IsotanquesProductoDetalle({
    super.key,
    required this.idProducto,
    this.esCombustible,
  });

  @override
  State<IsotanquesProductoDetalle> createState() =>
      _IsotanquesProductoDetalleState();
}

class _IsotanquesProductoDetalleState extends State<IsotanquesProductoDetalle> {
  bool? _esCombustible;
  CombustibleProducto? _producto;
  bool _cargando = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  Future<void> _cargar() async {
    if (widget.esCombustible == false) {
      setState(() {
        _esCombustible = false;
        _cargando = false;
      });
      return;
    }
    try {
      final idTienda = await UserPreferencesService().getIdTienda();
      if (idTienda == null) {
        throw StateError('No hay tienda seleccionada');
      }
      var es = widget.esCombustible;
      if (es == null) {
        final fila = await Supabase.instance.client
            .from('app_dat_producto')
            .select('es_combustible')
            .eq('id', widget.idProducto)
            .maybeSingle();
        es = fila?['es_combustible'] == true;
      }
      if (es != true) {
        if (!mounted) return;
        setState(() {
          _esCombustible = false;
          _cargando = false;
        });
        return;
      }
      if (!mounted) return;
      setState(() => _esCombustible = true);
      final resumen = await CombustibleService.resumen(idTienda: idTienda);
      CombustibleProducto? producto;
      for (final candidato in resumen.productos) {
        if (candidato.idProducto == widget.idProducto) {
          producto = candidato;
          break;
        }
      }
      if (!mounted) return;
      setState(() {
        _producto = producto;
        _cargando = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _cargando = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_esCombustible == false) return const SizedBox.shrink();
    if (_esCombustible != true && _cargando) return const SizedBox.shrink();
    final producto = _producto;
    final unidad = unidadCombustibleDe(producto?.um);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: AppColors.border),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Isotanques',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              const Text(
                'Lo recepcionado, lo vendido, las mermas y lo que queda disponible.',
                style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
              ),
              const SizedBox(height: 10),
              if (_cargando)
                const LinearProgressIndicator()
              else if (_error != null)
                Text(
                  'No se pudieron cargar los isotanques: $_error',
                  style: const TextStyle(color: AppColors.error, fontSize: 12),
                )
              else if (producto == null || producto.isotanques.isEmpty)
                const Text(
                  'Este combustible todavía no tiene isotanques.',
                  style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
                )
              else ...[
                if (textoDescuadreCombustible(
                      descuadre: producto.descuadre,
                      stockReal: producto.stockReal,
                      existenciaTeorica: producto.existenciaTeorica,
                      unidad: unidad,
                    )
                    case final aviso?)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      aviso,
                      style: const TextStyle(color: AppColors.warning, fontSize: 12, height: 1.3),
                    ),
                  ),
                if (textoSinAsignarCombustible(
                      periodo: producto.sinAsignar,
                      total: producto.sinAsignarTotal,
                      unidad: unidad,
                    )
                    case final aviso?)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      aviso,
                      style: const TextStyle(color: AppColors.warning, fontSize: 12, height: 1.3),
                    ),
                  ),
                _rejilla(producto.isotanques, unidad),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _rejilla(List<CombustibleIsotanque> isotanques, String unidad) {
    final ordenados = [...isotanques]..sort((a, b) {
      final porDisponible = b.existenciaTeorica.compareTo(a.existenciaTeorica);
      if (porDisponible != 0) return porDisponible;
      return a.isotanque.compareTo(b.isotanque);
    });
    return LayoutBuilder(
      builder: (context, constraints) {
        final columnas = constraints.maxWidth >= 720 ? 2 : 1;
        if (columnas == 1) {
          return Column(
            children: [
              for (var i = 0; i < ordenados.length; i++) ...[
                if (i > 0) const SizedBox(height: 8),
                _Tanque(isotanque: ordenados[i], unidad: unidad),
              ],
            ],
          );
        }
        final filas = <Widget>[];
        for (var i = 0; i < ordenados.length; i += 2) {
          final derecha = i + 1 < ordenados.length ? ordenados[i + 1] : null;
          filas.add(
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: _Tanque(isotanque: ordenados[i], unidad: unidad)),
                const SizedBox(width: 8),
                Expanded(
                  child: derecha == null
                      ? const SizedBox.shrink()
                      : _Tanque(isotanque: derecha, unidad: unidad),
                ),
              ],
            ),
          );
        }
        return Column(
          children: [
            for (var i = 0; i < filas.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              filas[i],
            ],
          ],
        );
      },
    );
  }
}

class _Tanque extends StatelessWidget {
  final CombustibleIsotanque isotanque;
  final String unidad;

  const _Tanque({required this.isotanque, required this.unidad});

  @override
  Widget build(BuildContext context) {
    final disponible = isotanque.existenciaTeorica;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.local_gas_station_outlined,
                  size: 16,
                  color: AppColors.textSecondary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    isotanque.isotanque,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
            if (isotanque.inicialTotal > 0.005) ...[
              const SizedBox(height: 4),
              Text(
                'Existencia inicial ${formatearCantidadCombustible(isotanque.inicialTotal, unidad)}',
                style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
              ),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                _cifra(
                  'Recepcionado',
                  formatearCantidadCombustible(isotanque.recibidoTotal, unidad),
                ),
                _cifra(
                  'Vendido',
                  formatearCantidadCombustible(isotanque.vendidoTotal, unidad),
                ),
                _cifra(
                  'Mermas',
                  formatearCantidadCombustible(isotanque.mermadoTotal, unidad),
                ),
                _cifra(
                  'Disponible',
                  formatearCantidadCombustible(disponible, unidad),
                  color: disponible > 0.005
                      ? AppColors.primary
                      : (disponible < -0.005 ? AppColors.warning : AppColors.textPrimary),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _cifra(String etiqueta, String valor, {Color color = AppColors.textPrimary}) {
    return SizedBox(
      width: 140,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            etiqueta,
            style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
          ),
          const SizedBox(height: 2),
          Text(
            valor,
            style: TextStyle(
              color: color,
              fontSize: 16,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
