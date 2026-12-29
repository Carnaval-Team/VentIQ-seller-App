import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../services/gastos_service.dart';
import '../../utils/gastos_utils.dart';

class GastosFiltrosResultado {
  final String? naturaleza;
  final String? funcion;
  final String? relacion;
  final String? comportamiento;
  final Set<int> subcategorias;

  const GastosFiltrosResultado({
    this.naturaleza,
    this.funcion,
    this.relacion,
    this.comportamiento,
    this.subcategorias = const {},
  });
}

class GastosFiltrosDialog extends StatefulWidget {
  final String? naturaleza;
  final String? funcion;
  final String? relacion;
  final String? comportamiento;
  final Set<int> subcategorias;
  final List<Map<String, dynamic>> subcategoriasDisponibles;

  const GastosFiltrosDialog({
    super.key,
    this.naturaleza,
    this.funcion,
    this.relacion,
    this.comportamiento,
    this.subcategorias = const {},
    required this.subcategoriasDisponibles,
  });

  @override
  State<GastosFiltrosDialog> createState() => _GastosFiltrosDialogState();
}

class _GastosFiltrosDialogState extends State<GastosFiltrosDialog> {
  String? _naturaleza;
  String? _funcion;
  String? _relacion;
  String? _comportamiento;
  late Set<int> _subcategorias;

  @override
  void initState() {
    super.initState();
    _naturaleza = widget.naturaleza;
    _funcion = widget.funcion;
    _relacion = widget.relacion;
    _comportamiento = widget.comportamiento;
    _subcategorias = {...widget.subcategorias};
  }

  @override
  Widget build(BuildContext context) {
    final subs = [...widget.subcategoriasDisponibles];
    subs.sort((a, b) => _etiqueta(a).compareTo(_etiqueta(b)));
    return AlertDialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.border),
      ),
      titleTextStyle: const TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w700,
        color: AppColors.textPrimary,
      ),
      title: const Text('Filtros de gastos'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _dimension(
                'Naturaleza',
                _naturaleza,
                kEtiquetasNaturaleza,
                (v) => setState(() => _naturaleza = v),
              ),
              const SizedBox(height: 12),
              _dimension(
                'Función',
                _funcion,
                kEtiquetasFuncion,
                (v) => setState(() => _funcion = v),
              ),
              const SizedBox(height: 12),
              _dimension(
                'Relación con la operación',
                _relacion,
                kEtiquetasRelacion,
                (v) => setState(() => _relacion = v),
              ),
              const SizedBox(height: 12),
              _dimension(
                'Comportamiento',
                _comportamiento,
                kEtiquetasComportamiento,
                (v) => setState(() => _comportamiento = v),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Subcategorías',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  TextButton(
                    onPressed: _subcategorias.isEmpty
                        ? null
                        : () => setState(_subcategorias.clear),
                    child: const Text('Ninguna'),
                  ),
                ],
              ),
              Container(
                height: 220,
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.grey.shade300),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: ListView.builder(
                  itemCount: subs.length,
                  itemBuilder: (context, i) {
                    final s = subs[i];
                    final id = (s['id'] as num).toInt();
                    return CheckboxListTile(
                      value: _subcategorias.contains(id),
                      onChanged: (v) => setState(() {
                        if (v == true) {
                          _subcategorias.add(id);
                        } else {
                          _subcategorias.remove(id);
                        }
                      }),
                      title: Text(
                        _etiqueta(s),
                        style: const TextStyle(fontSize: 13),
                      ),
                      dense: true,
                      controlAffinity: ListTileControlAffinity.leading,
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        TextButton(
          onPressed: () => setState(() {
            _naturaleza = null;
            _funcion = null;
            _relacion = null;
            _comportamiento = null;
            _subcategorias.clear();
          }),
          child: const Text('Limpiar'),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(
            context,
            GastosFiltrosResultado(
              naturaleza: _naturaleza,
              funcion: _funcion,
              relacion: _relacion,
              comportamiento: _comportamiento,
              subcategorias: {..._subcategorias},
            ),
          ),
          child: const Text('Aplicar'),
        ),
      ],
    );
  }

  Widget _dimension(
    String etiqueta,
    String? valor,
    Map<String, String> opciones,
    ValueChanged<String?> onChanged,
  ) {
    return DropdownButtonFormField<String>(
      value: valor ?? '',
      isExpanded: true,
      decoration: InputDecoration(
        labelText: etiqueta,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
      items: [
        const DropdownMenuItem(value: '', child: Text('Todos')),
        ...opciones.entries.map(
          (e) => DropdownMenuItem(value: e.key, child: Text(e.value)),
        ),
      ],
      onChanged: (v) => onChanged((v ?? '').isEmpty ? null : v),
    );
  }

  String _etiqueta(Map<String, dynamic> s) {
    final cat = s['app_nom_categoria_gasto'];
    final catNombre = cat is Map ? (cat['denominacion'] ?? '').toString() : '';
    final sub = (s['denominacion'] ?? '').toString();
    return catNombre.isEmpty ? sub : '$catNombre · $sub';
  }
}

String mensajeErrorFiltros(Object e) => errorGastos(e).mensaje;
