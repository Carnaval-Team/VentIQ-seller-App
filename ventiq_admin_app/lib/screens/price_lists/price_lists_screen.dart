import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../models/price_list.dart';
import '../../services/export_service.dart';
import '../../services/price_list_excel_service.dart';
import '../../services/price_list_service.dart';
import '../../utils/navigation_guard.dart';
import '../../utils/price_list_calculos.dart';
import '../../widgets/price_lists/price_list_ui.dart';
import 'price_list_editor_screen.dart';
import '../../widgets/admin_navigation_chrome.dart';
import '../../widgets/admin_drawer.dart';

/// Listado de listas de precios de la tienda (plan §4.1.1).
///
/// Muestra nombre, si está activa, número de productos, TPV asignados y el
/// aviso D15 cuando la tienda no tiene tasa USD→CUP vigente.
class PriceListsScreen extends StatefulWidget {
  const PriceListsScreen({super.key, this.embedded = false});

  /// Cuando es `true` se usa como pestaña dentro de otra pantalla (Productos):
  /// no monta `Scaffold` ni `AppBar`, y sus acciones van en una barra compacta.
  final bool embedded;

  @override
  State<PriceListsScreen> createState() => _PriceListsScreenState();
}

class _PriceListsScreenState extends State<PriceListsScreen> {
  final ExportService _exportService = ExportService();

  PriceListOverview? _overview;
  bool _cargando = true;
  String? _error;
  bool _sinAcceso = false;
  bool _puedeEditar = false;
  bool _exportando = false;

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  Future<void> _cargar() async {
    setState(() {
      _cargando = true;
      _error = null;
    });
    try {
      // El dueño siempre pasa; el supervisor no ve esta pantalla (D8).
      final puedeVer = await NavigationGuard.canPerformAction('price_list.view');
      if (!puedeVer) {
        if (!mounted) return;
        setState(() {
          _sinAcceso = true;
          _cargando = false;
        });
        return;
      }
      final puedeEditar = await NavigationGuard.canPerformAction(
        'price_list.edit',
      );
      final idTienda = await PriceListService.idTiendaActual();
      final overview = await PriceListService.listar(idTienda: idTienda);
      if (!mounted) return;
      setState(() {
        _overview = overview;
        _puedeEditar = puedeEditar;
        _cargando = false;
      });
    } on PriceListException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.mensaje;
        _cargando = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudieron leer las listas de precios: $error';
        _cargando = false;
      });
    }
  }

  void _snack(String mensaje, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(mensaje),
        backgroundColor: error ? AppColors.error : AppColors.success,
      ),
    );
  }

  Future<bool> _confirmar(
    String titulo,
    String mensaje, {
    String accion = 'Confirmar',
  }) async {
    final resultado = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(titulo),
        content: Text(mensaje),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
            ),
            child: Text(accion),
          ),
        ],
      ),
    );
    return resultado ?? false;
  }

  Future<void> _nuevaLista() async {
    final datos = await showDialog<_DatosLista>(
      context: context,
      builder: (dialogContext) => const _DialogoLista(),
    );
    if (datos == null) return;
    try {
      await PriceListService.guardarLista(
        nombre: datos.nombre,
        descripcion: datos.descripcion,
        esActiva: datos.esActiva,
      );
      _snack('Lista «${datos.nombre}» creada');
      await _cargar();
    } on PriceListException catch (error) {
      _snack(error.mensaje, error: true);
    }
  }

  Future<void> _editarCabecera(PriceList lista) async {
    final datos = await showDialog<_DatosLista>(
      context: context,
      builder: (dialogContext) => _DialogoLista(lista: lista),
    );
    if (datos == null) return;
    try {
      await PriceListService.guardarLista(
        idLista: lista.id,
        nombre: datos.nombre,
        descripcion: datos.descripcion,
        esActiva: datos.esActiva,
      );
      _snack('Lista actualizada');
      await _cargar();
    } on PriceListException catch (error) {
      _snack(error.mensaje, error: true);
    }
  }

  Future<void> _cambiarActiva(PriceList lista) async {
    final destino = !lista.esActiva;
    if (!destino) {
      final ok = await _confirmar(
        'Desactivar lista',
        'Con la lista desactivada, sus TPV venderán con el precio general '
            '(D19). No se borra nada.',
        accion: 'Desactivar',
      );
      if (!ok) return;
    }
    try {
      await PriceListService.guardarLista(
        idLista: lista.id,
        nombre: lista.nombre,
        descripcion: lista.descripcion,
        esActiva: destino,
      );
      _snack(destino ? 'Lista activada' : 'Lista desactivada');
      await _cargar();
    } on PriceListException catch (error) {
      _snack(error.mensaje, error: true);
    }
  }

  Future<void> _eliminar(PriceList lista) async {
    final ok = await _confirmar(
      'Eliminar lista',
      'Se borra «${lista.nombre}» y se desasignan sus TPV. '
          'La lista deja de existir para el TPV; no se puede deshacer.',
      accion: 'Eliminar',
    );
    if (!ok) return;
    try {
      await PriceListService.eliminarLista(lista.id);
      _snack('Lista eliminada');
      await _cargar();
    } on PriceListException catch (error) {
      _snack(error.mensaje, error: true);
    }
  }

  Future<void> _abrirEditor(PriceList lista) async {
    final cambio = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (context) => PriceListEditorScreen(idLista: lista.id),
      ),
    );
    if (cambio == true) await _cargar();
  }

  Future<void> _exportarLista(PriceList lista) async {
    if (_exportando) return;
    setState(() => _exportando = true);
    try {
      final items = await PriceListService.itemsCompletos(lista.id);
      if (items.isEmpty) {
        _snack('La lista no tiene productos: exporta la plantilla del catálogo');
        return;
      }
      final resumen = _overview;
      final filas = PriceListExcelService.filasExportacion(
        items: items,
        tasa: resumen?.tasa,
        metodo: resumen?.metodoRedondeo ?? 'NO_REDONDEAR',
      );
      if (!mounted) return;
      await _exportService.exportPriceList(
        context: context,
        listaNombre: lista.nombre,
        filas: filas,
      );
    } on PriceListException catch (error) {
      _snack(error.mensaje, error: true);
    } catch (error) {
      _snack('No se pudo exportar la lista: $error', error: true);
    } finally {
      if (mounted) setState(() => _exportando = false);
    }
  }

  Future<void> _exportarPlantilla() async {
    if (_exportando) return;
    setState(() => _exportando = true);
    try {
      final filas = await PriceListService.catalogoComoPlantilla();
      if (filas.isEmpty) {
        _snack('La tienda no tiene productos vendibles para la plantilla');
        return;
      }
      if (!mounted) return;
      await _exportService.exportPriceList(
        context: context,
        listaNombre: 'Catálogo',
        filas: filas,
        comoPlantilla: true,
      );
    } on PriceListException catch (error) {
      _snack(error.mensaje, error: true);
    } catch (error) {
      _snack('No se pudo exportar la plantilla: $error', error: true);
    } finally {
      if (mounted) setState(() => _exportando = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.embedded) {
      return Column(
        children: [
          _barraIncrustada(),
          Expanded(child: _cuerpo()),
        ],
      );
    }
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        title: const Text('Listas de precios'),
        actions: [
          const EndDrawerButton(),
          IconButton(
            tooltip: 'Actualizar',
            onPressed: _cargando ? null : _cargar,
            icon: const Icon(Icons.refresh),
          ),
          PopupMenuButton<String>(
            tooltip: 'Más acciones',
            onSelected: (accion) {
              if (accion == 'plantilla') _exportarPlantilla();
            },
            itemBuilder: (context) => [
              PopupMenuItem(
                value: 'plantilla',
                enabled: !_exportando,
                child: const Row(
                  children: [
                    Icon(Icons.table_view_outlined, size: 18),
                    SizedBox(width: 8),
                    Text('Exportar catálogo como plantilla'),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      floatingActionButton: _puedeEditar && !_sinAcceso
          ? FloatingActionButton.extended(
              onPressed: _nuevaLista,
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
              icon: const Icon(Icons.add),
              label: const Text('Nueva lista'),
            )
          : null,
      endDrawer: const AdminDrawer(),
      body: _cuerpo(),
    );
  }

  /// Barra compacta que sustituye al `AppBar` cuando la pantalla va como
  /// pestaña: título + «Nueva lista» + actualizar + exportar plantilla.
  Widget _barraIncrustada() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
      child: Row(
        children: [
          const Expanded(
            child: Text(
              'Listas de precios',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
          ),
          if (_puedeEditar && !_sinAcceso)
            TextButton.icon(
              onPressed: _nuevaLista,
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Nueva lista'),
            ),
          IconButton(
            tooltip: 'Actualizar',
            onPressed: _cargando ? null : _cargar,
            icon: const Icon(Icons.refresh),
          ),
          PopupMenuButton<String>(
            tooltip: 'Más acciones',
            onSelected: (accion) {
              if (accion == 'plantilla') _exportarPlantilla();
            },
            itemBuilder: (context) => [
              PopupMenuItem(
                value: 'plantilla',
                enabled: !_exportando,
                child: const Row(
                  children: [
                    Icon(Icons.table_view_outlined, size: 18),
                    SizedBox(width: 8),
                    Text('Exportar catálogo como plantilla'),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _cuerpo() {
    if (_cargando) return const Center(child: CircularProgressIndicator());
    if (_sinAcceso) {
      return const PriceListEmptyState(
        icon: Icons.lock_outline,
        titulo: 'Sin acceso a listas de precios',
        subtitulo: 'Solo el gerente y el dueño gestionan listas de precios.',
      );
    }
    if (_error != null) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: PriceListErrorBanner(mensaje: _error!, onReintentar: _cargar),
      );
    }
    final overview = _overview;
    if (overview == null) {
      return const PriceListEmptyState(
        icon: Icons.info_outline,
        titulo: 'Sin datos de listas de precios',
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final esWeb = constraints.maxWidth >= 1100;
        final listas = overview.listas;
        final cabecera = _cabecera(overview, esWeb: esWeb);

        if (listas.isEmpty) {
          return SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                cabecera,
                const SizedBox(height: 12),
                PriceListEmptyState(
                  icon: Icons.price_change_outlined,
                  titulo: 'Todavía no hay listas de precios',
                  subtitulo:
                      'Una lista guarda el USD de cada producto y se asigna a '
                      'uno o varios TPV. Sin lista, el TPV usa el precio general.',
                  accion: _puedeEditar
                      ? FilledButton.icon(
                          onPressed: _nuevaLista,
                          icon: const Icon(Icons.add),
                          label: const Text('Crear la primera lista'),
                        )
                      : null,
                ),
              ],
            ),
          );
        }

        if (esWeb) {
          final ancho = (constraints.maxWidth - 32 - 16) / 2;
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                cabecera,
                const SizedBox(height: 16),
                Wrap(
                  spacing: 16,
                  runSpacing: 16,
                  children: [
                    for (final lista in listas)
                      SizedBox(width: ancho, child: _tarjeta(lista)),
                  ],
                ),
              ],
            ),
          );
        }

        return ListView(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
          children: [
            cabecera,
            const SizedBox(height: 12),
            for (final lista in listas) ...[
              _tarjeta(lista),
              const SizedBox(height: 12),
            ],
          ],
        );
      },
    );
  }

  Widget _cabecera(PriceListOverview overview, {required bool esWeb}) {
    final activas = overview.listas.where((lista) => lista.esActiva).length;
    final conTpv = overview.listas.where((lista) => lista.tpvs.isNotEmpty).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Listas de precios por TPV',
          style: TextStyle(
            fontSize: esWeb ? 22 : 18,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '${overview.listas.length} listas · $activas activas · '
          '$conTpv asignadas a TPV',
          style: const TextStyle(
            fontSize: 12.5,
            color: AppColors.textSecondary,
          ),
        ),
        if (overview.sinTasa) ...[
          const SizedBox(height: 10),
          const PriceListSinTasaAviso(),
        ],
      ],
    );
  }

  Widget _tarjeta(PriceList lista) {
    final activa = lista.esActiva;
    return PriceListSurface(
      accent: activa ? AppColors.success : AppColors.textLight,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  lista.nombre,
                  style: const TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              PriceListChip(
                label: activa ? 'Activa' : 'Inactiva',
                icon: activa ? Icons.check_circle : Icons.pause_circle,
                color: activa ? AppColors.success : AppColors.textLight,
              ),
            ],
          ),
          if ((lista.descripcion ?? '').trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              lista.descripcion!,
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              PriceListChip(
                label: '${lista.numProductos} productos',
                icon: Icons.inventory_2_outlined,
                color: AppColors.info,
              ),
              PriceListChip(
                label: lista.tpvs.isEmpty
                    ? 'Sin TPV'
                    : '${lista.tpvs.length} TPV',
                icon: Icons.point_of_sale,
                color: lista.tpvs.isEmpty
                    ? AppColors.textSecondary
                    : AppColors.primary,
              ),
            ],
          ),
          if (lista.tpvs.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              lista.tpvsResumen,
              style: const TextStyle(
                fontSize: 11.5,
                color: AppColors.textSecondary,
              ),
            ),
          ],
          if (lista.avisoSinTasa) ...[
            const SizedBox(height: 10),
            const PriceListSinTasaAviso(compacto: true),
          ],
          const SizedBox(height: 10),
          const Divider(height: 1),
          const SizedBox(height: 6),
          Wrap(
            spacing: 2,
            runSpacing: 2,
            children: [
              PriceListMiniButton(
                icon: Icons.open_in_new,
                label: 'Abrir',
                onPressed: () => _abrirEditor(lista),
              ),
              if (_puedeEditar)
                PriceListMiniButton(
                  icon: Icons.edit_outlined,
                  label: 'Editar datos',
                  onPressed: () => _editarCabecera(lista),
                ),
              if (_puedeEditar)
                PriceListMiniButton(
                  icon: activa ? Icons.pause_circle_outline : Icons.play_circle,
                  label: activa ? 'Desactivar' : 'Activar',
                  color: AppColors.warning,
                  onPressed: () => _cambiarActiva(lista),
                ),
              PriceListMiniButton(
                icon: Icons.table_view_outlined,
                label: 'Exportar',
                color: AppColors.info,
                onPressed: _exportando ? null : () => _exportarLista(lista),
              ),
              if (_puedeEditar)
                PriceListMiniButton(
                  icon: Icons.delete_outline,
                  label: 'Eliminar',
                  color: AppColors.error,
                  onPressed: () => _eliminar(lista),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Datos del diálogo de alta/edición de cabecera.
class _DatosLista {
  final String nombre;
  final String? descripcion;
  final bool esActiva;

  const _DatosLista({
    required this.nombre,
    required this.descripcion,
    required this.esActiva,
  });
}

class _DialogoLista extends StatefulWidget {
  final PriceList? lista;

  const _DialogoLista({this.lista});

  @override
  State<_DialogoLista> createState() => _DialogoListaState();
}

class _DialogoListaState extends State<_DialogoLista> {
  late final TextEditingController _nombre;
  late final TextEditingController _descripcion;
  late bool _esActiva;
  String? _error;

  @override
  void initState() {
    super.initState();
    _nombre = TextEditingController(text: widget.lista?.nombre ?? '');
    _descripcion = TextEditingController(
      text: widget.lista?.descripcion ?? '',
    );
    _esActiva = widget.lista?.esActiva ?? true;
  }

  @override
  void dispose() {
    _nombre.dispose();
    _descripcion.dispose();
    super.dispose();
  }

  void _guardar() {
    final nombre = _nombre.text.trim();
    if (nombre.isEmpty) {
      setState(() => _error = 'El nombre es obligatorio.');
      return;
    }
    if (nombre.length > 120) {
      setState(() => _error = 'El nombre no puede pasar de 120 caracteres.');
      return;
    }
    final descripcion = _descripcion.text.trim();
    Navigator.pop(
      context,
      _DatosLista(
        nombre: nombre,
        descripcion: descripcion.isEmpty ? null : descripcion,
        esActiva: _esActiva,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        widget.lista == null ? 'Nueva lista de precios' : 'Editar lista',
      ),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _nombre,
              autofocus: true,
              maxLength: 120,
              decoration: const InputDecoration(
                labelText: 'Nombre',
                hintText: 'Ej. TPV mostrador',
              ),
            ),
            TextField(
              controller: _descripcion,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'Descripción (opcional)',
              ),
            ),
            const SizedBox(height: 4),
            SwitchListTile(
              value: _esActiva,
              onChanged: (valor) => setState(() => _esActiva = valor),
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'Activa',
                style: TextStyle(fontSize: 13.5),
              ),
              subtitle: const Text(
                'Inactiva se comporta como si no existiera (D19).',
                style: TextStyle(fontSize: 11.5),
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  _error!,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.error,
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _guardar,
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.primary,
            foregroundColor: Colors.white,
          ),
          child: Text(widget.lista == null ? 'Crear' : 'Guardar'),
        ),
      ],
    );
  }
}
