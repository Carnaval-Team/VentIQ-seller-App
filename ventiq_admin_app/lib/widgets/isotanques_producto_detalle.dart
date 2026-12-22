import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/app_colors.dart';
import '../models/combustible.dart';
import 'combustible/combustible_detalle_sheet.dart';
import '../models/estudio_inversion.dart';
import '../screens/estudio_inversion_producto_dialog.dart';
import '../services/combustible_service.dart';
import '../services/estudio_inversion_service.dart';
import '../services/fondo_inversion_service.dart';
import '../services/permissions_service.dart';
import '../services/user_preferences_service.dart';
import '../utils/combustible_acciones.dart';
import '../utils/formato_combustible.dart';
import '../screens/inventory_extraction_screen.dart';
import 'fdi_participacion_producto_dialog.dart';
import 'linea_recuperacion_inversion.dart';

/// Isotanques de un combustible en el detalle del producto.
///
/// Las cifras salen de `fn_combustible_resumen` sin filtro de fechas: lo
/// recepcionado, lo vendido (FIFO del servidor), las mermas y lo disponible.
/// Un producto que no es combustible no pinta nada.
class IsotanquesProductoDetalle extends StatefulWidget {
  final int idProducto;

  /// Si ya se sabe que no es combustible, no se consulta. Null lo averigua.
  final bool? esCombustible;

  /// Tras registrar una merma: el stock del diálogo o de la ficha se vuelve a leer.
  final Future<void> Function()? alRegistrarMerma;

  const IsotanquesProductoDetalle({
    super.key,
    required this.idProducto,
    this.esCombustible,
    this.alRegistrarMerma,
  });

  @override
  State<IsotanquesProductoDetalle> createState() =>
      _IsotanquesProductoDetalleState();
}

String _claveIsotanque(String? valor) {
  return (valor ?? '')
      .trim()
      .toUpperCase()
      .replaceAll(RegExp(r'\s+'), ' ');
}

class _IsotanquesProductoDetalleState extends State<IsotanquesProductoDetalle> {
  bool? _esCombustible;
  CombustibleProducto? _producto;
  int? _idTienda;
  bool _cargando = true;
  bool _cargandoEstudio = false;
  bool _permisosListos = false;
  bool _puedeMermar = false;
  /// Estudio y participación: solo dueño (`canViewGanancias`).
  bool _puedeVerInversion = false;
  Map<String, MarcaRecuperacion> _marcas = const {};
  Map<String, FlujoCantidad> _flujos = const {};
  /// Participación por tanque (`pct_linea`), clave = isotanque normalizado.
  Map<String, List<Map<String, dynamic>>> _inversoresPorTanque = const {};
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
      _idTienda = idTienda;
      final puedeVerInversion = await PermissionsService().canViewGanancias();
      if (!mounted) return;
      _puedeVerInversion = puedeVerInversion;
      if (!_permisosListos) {
        _cargarPermisoMerma();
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
      if (_puedeVerInversion &&
          producto != null &&
          producto.isotanques.isNotEmpty) {
        await Future.wait([
          _cargarEstudios(producto),
          _cargarParticipacion(idTienda),
        ]);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _cargando = false;
      });
    }
  }

  Future<void> _cargarPermisoMerma() async {
    try {
      final puede = await PermissionsService().canPerformAction(
        'inventory.shrink_fuel',
      );
      if (!mounted) return;
      setState(() {
        _puedeMermar = puede;
        _permisosListos = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _puedeMermar = false;
        _permisosListos = true;
      });
    }
  }

  Future<void> _abrirMerma() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => const InventoryExtractionScreen(
          motivoInicialDenominacion: 'Merma',
          bloquearMotivo: true,
        ),
      ),
    );
    if (!mounted) return;
    await _cargar();
    if (!mounted) return;
    await widget.alRegistrarMerma?.call();
  }

  Future<void> _cargarEstudios(CombustibleProducto producto) async {
    setState(() => _cargandoEstudio = true);
    try {
      final estudios = await EstudioInversionService().cargarIsotanques(
        widget.idProducto,
        [for (final isotanque in producto.isotanques) isotanque.isotanque],
      );
      if (!mounted) return;
      final marcas = <String, MarcaRecuperacion>{};
      final flujos = <String, FlujoCantidad>{};
      for (final entrada in estudios.entries) {
        final marca = marcaRecuperacionDe(entrada.value);
        if (marca != null) marcas[entrada.key] = marca;
        final flujo = flujoCantidadActualDe(entrada.value);
        if (flujo != null) flujos[entrada.key] = flujo;
      }
      setState(() {
        _marcas = marcas;
        _flujos = flujos;
        _cargandoEstudio = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _cargandoEstudio = false);
    }
  }

  Future<void> _cargarParticipacion(int idTienda) async {
    try {
      final datos = await FondoInversionService().participacionProducto(
        idTienda: idTienda,
        idProducto: widget.idProducto,
      );
      if (!mounted) return;
      final filasPorTanque = <String, List<Map<String, dynamic>>>{};
      for (final raw in (datos['filas'] as List?) ?? const []) {
        final fila = Map<String, dynamic>.from(raw as Map);
        final clave = _claveIsotanque(fila['isotanque']?.toString());
        if (clave.isEmpty) continue;
        filasPorTanque.putIfAbsent(clave, () => []).add(fila);
      }
      final porTanque = <String, List<Map<String, dynamic>>>{};
      for (final e in filasPorTanque.entries) {
        final inversores = agruparInversoresParticipacion(e.value);
        if (inversores.isNotEmpty) porTanque[e.key] = inversores;
      }
      setState(() => _inversoresPorTanque = porTanque);
    } catch (_) {
      if (!mounted) return;
      setState(() => _inversoresPorTanque = const {});
    }
  }

  Future<void> _abrirEstudio(CombustibleIsotanque isotanque) async {
    final cambio = await showEstudioInversionProducto(
      context,
      idProducto: widget.idProducto,
      nombreProducto: _producto?.producto ?? 'Combustible',
      isotanque: isotanque.isotanque,
    );
    final producto = _producto;
    if (!cambio || !mounted || producto == null) return;
    await _cargarEstudios(producto);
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
                'Lo recepcionado, lo vendido, las mermas y lo que queda disponible. '
                'La merma se anota en el producto y se atribuye al isotanque que se está consumiendo.',
                style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
              ),
              if (producto != null && producto.isotanques.isNotEmpty) ...[
                const SizedBox(height: 8),
                _botonMerma(producto),
              ],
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
    final ordenados = [...isotanques]..sort(compararIsotanquesPorLlegada);
    final activos = [
      for (final t in ordenados)
        if (t.existenciaTeorica > 0.0001) t,
    ];
    final completados = [
      for (final t in ordenados)
        if (t.existenciaTeorica <= 0.0001) t,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (activos.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 4),
            child: Text(
              'No hay isotanques con existencia activa.',
              style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
          )
        else
          _rejillaLista(activos, unidad),
        if (completados.isNotEmpty) ...[
          const SizedBox(height: 10),
          Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(top: 6),
              visualDensity: VisualDensity.compact,
              title: Text(
                'Historial de isotanques (${completados.length})',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textSecondary,
                ),
              ),
              subtitle: const Text(
                'Isotanques completados (sin existencia).',
                style: TextStyle(
                  fontSize: 11,
                  color: AppColors.textSecondary,
                ),
              ),
              children: [_rejillaLista(completados, unidad)],
            ),
          ),
        ],
      ],
    );
  }

  Widget _rejillaLista(List<CombustibleIsotanque> lista, String unidad) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columnas = constraints.maxWidth >= 720 ? 2 : 1;
        if (columnas == 1) {
          return Column(
            children: [
              for (var i = 0; i < lista.length; i++) ...[
                if (i > 0) const SizedBox(height: 8),
                _tanque(lista[i], unidad),
              ],
            ],
          );
        }
        final filas = <Widget>[];
        for (var i = 0; i < lista.length; i += 2) {
          final derecha = i + 1 < lista.length ? lista[i + 1] : null;
          filas.add(
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: _tanque(lista[i], unidad)),
                const SizedBox(width: 8),
                Expanded(
                  child: derecha == null
                      ? const SizedBox.shrink()
                      : _tanque(derecha, unidad),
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

  Widget _botonMerma(CombustibleProducto producto) {
    final existencia = producto.isotanques.fold<double>(
      0,
      (suma, isotanque) => suma + isotanque.existenciaTeorica,
    );
    final motivo = motivoBotonMermaIsotanque(
      permisosListos: _permisosListos,
      puedeMermar: _puedeMermar,
      existenciaTeorica: existencia,
      delProducto: true,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(
            onPressed: motivo == null ? _abrirMerma : null,
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('Registrar merma'),
          ),
        ),
        if (motivo != null) ...[
          const SizedBox(height: 4),
          Text(
            motivo,
            style: const TextStyle(
              fontSize: 11,
              height: 1.3,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ],
    );
  }

  Widget _tanque(CombustibleIsotanque isotanque, String unidad) {
    return _Tanque(
      isotanque: isotanque,
      unidad: unidad,
      marca: _puedeVerInversion ? _marcas[isotanque.isotanque] : null,
      flujo: _puedeVerInversion ? _flujos[isotanque.isotanque] : null,
      cargandoEstudio: _puedeVerInversion &&
          _cargandoEstudio &&
          _marcas[isotanque.isotanque] == null,
      inversores: _puedeVerInversion
          ? (_inversoresPorTanque[_claveIsotanque(isotanque.isotanque)] ??
              const [])
          : const [],
      alAbrir: () => _abrirEstudio(isotanque),
      alAbrirFlujo: (_idTienda != null && _producto != null)
          ? () => showCombustibleDetalleSheet(
              context: context,
              idTienda: _idTienda!,
              producto: _producto!,
              isotanque: isotanque,
            )
          : null,
    );
  }
}

class _Tanque extends StatelessWidget {
  final CombustibleIsotanque isotanque;
  final String unidad;
  final MarcaRecuperacion? marca;
  final FlujoCantidad? flujo;
  final bool cargandoEstudio;
  final List<Map<String, dynamic>> inversores;
  final VoidCallback alAbrir;
  final VoidCallback? alAbrirFlujo;

  const _Tanque({
    required this.isotanque,
    required this.unidad,
    required this.marca,
    required this.flujo,
    required this.cargandoEstudio,
    required this.inversores,
    required this.alAbrir,
    this.alAbrirFlujo,
  });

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
                  'Disponible',
                  formatearCantidadCombustible(disponible, unidad),
                  color: disponible > 0.005
                      ? AppColors.primary
                      : (disponible < -0.005 ? AppColors.warning : AppColors.textPrimary),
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
                  'Recepcionado',
                  formatearCantidadCombustible(isotanque.recibidoTotal, unidad),
                ),
              ],
            ),
            if (inversores.isNotEmpty) ...[
              const SizedBox(height: 8),
              Material(
                color: Colors.transparent,
                child: Theme(
                  data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: const EdgeInsets.only(bottom: 4),
                    visualDensity: VisualDensity.compact,
                    title: const Text(
                      'Participación de inversores',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    subtitle: const Text(
                      'Quién financió este tanque (no es el % de ganancia).',
                      style: TextStyle(
                        fontSize: 11,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    children: [
                      BarraParticipacionInversores(
                        filas: inversores,
                        clavePct: 'pct_linea',
                      ),
                    ],
                  ),
                ),
              ),
            ],
            if (alAbrirFlujo != null) ...[
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: alAbrirFlujo,
                  icon: const Icon(Icons.receipt_long_outlined, size: 16),
                  label: const Text('Flujo de operaciones'),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              ),
            ],
            if (marca != null) ...[
              const SizedBox(height: 12),
              const Divider(height: 1),
              const SizedBox(height: 8),
              Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: alAbrir,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            const Expanded(
                              child: Text(
                                'Estudio de inversión',
                                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                              ),
                            ),
                            Icon(
                              Icons.open_in_new,
                              size: 16,
                              color: marca!.superoLimite ? AppColors.primary : AppColors.warning,
                            ),
                          ],
                        ),
                        if (flujo != null && !flujo!.vacio) ...[
                          const SizedBox(height: 8),
                          BarraFlujoCantidad(flujo: flujo!),
                        ],
                        const SizedBox(height: 8),
                        BarraRecuperacion(marca: marca!),
                      ],
                    ),
                  ),
                ),
              ),
            ] else if (cargandoEstudio) ...[
              const SizedBox(height: 10),
              const LinearProgressIndicator(),
            ],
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
