import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../services/gastos_service.dart';
import '../../services/store_selector_service.dart';
import '../../services/user_preferences_service.dart';
import '../../utils/gastos_utils.dart';
import 'finance_ui.dart';

/// Configuración financiera de la tienda: límite de gasto en CUP.
/// Solo el dueño (o superadmin) lo edita; el servidor lo vuelve a comprobar.
class LimiteGastoCard extends StatefulWidget {
  const LimiteGastoCard({super.key});

  @override
  State<LimiteGastoCard> createState() => _LimiteGastoCardState();
}

class _LimiteGastoCardState extends State<LimiteGastoCard> {
  final _service = GastosService();
  final _prefs = UserPreferencesService();
  final _store = StoreSelectorService();

  int? _idTienda;
  num? _limite;
  bool _puedeEditar = false;
  bool _cargando = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _store.addListener(_alCambiarTienda);
    _cargar();
  }

  @override
  void dispose() {
    _store.removeListener(_alCambiarTienda);
    super.dispose();
  }

  void _alCambiarTienda() {
    if (mounted) _cargar();
  }

  Future<void> _cargar() async {
    if (mounted) {
      setState(() {
        _cargando = true;
        _error = null;
      });
    }
    try {
      final id = await _prefs.getIdTienda();
      if (id == null) {
        throw const GastosException(
          'No hay una tienda seleccionada. Elija una tienda para ver su límite.',
        );
      }
      final r = await _service.leerLimite(id);
      if (!mounted) return;
      setState(() {
        _idTienda = id;
        _limite = r['limite_gasto_cup'] as num?;
        _puedeEditar = r['puede_editar'] == true;
        _cargando = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _cargando = false;
        _error = errorGastos(e).mensaje;
      });
    }
  }

  Future<void> _editar() async {
    final id = _idTienda;
    if (id == null) return;
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _EditarLimiteDialog(
        idTienda: id,
        limiteActual: _limite,
      ),
    );
    if (ok == true && mounted) await _cargar();
  }

  @override
  Widget build(BuildContext context) {
    return FinanceCard(
      accent: AppColors.primary,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const FinanceIconTile(
                icon: Icons.rule_folder_outlined,
                accent: AppColors.primary,
                size: 38,
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  'Límite de aprobación de gastos',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              if (_puedeEditar && !_cargando)
                OutlinedButton.icon(
                  onPressed: _editar,
                  icon: const Icon(Icons.edit, size: 18),
                  label: const Text('Editar límite'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.textPrimary,
                    backgroundColor: Colors.white,
                    side: const BorderSide(color: AppColors.border),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    textStyle: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          if (_cargando)
            const LinearProgressIndicator(minHeight: 2)
          else if (_error != null)
            Row(
              children: [
                const Icon(Icons.error_outline, color: AppColors.error),
                const SizedBox(width: 8),
                Expanded(child: Text(_error!)),
                OutlinedButton(
                  onPressed: _cargar,
                  child: const Text('Reintentar'),
                ),
              ],
            )
          else ...[
            Text(
              _limite == null
                  ? 'Sin límite configurado'
                  : 'Límite actual: CUP ${formatoNumero(_limite)}',
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: AppColors.primary,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 6),
            Text(
              _limite == null
                  ? 'Sin límite configurado no se piden aprobaciones para los gastos.'
                  : 'Un gasto cuyo equivalente en CUP supere este límite queda '
                      'pendiente de aprobación del dueño.',
              style: const TextStyle(
                fontSize: 13,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              'El límite se compara en CUP y también aplica al clasificar '
              'egresos del TPV y movimientos del Fondo de Inversión.',
              style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
            if (!_puedeEditar) ...[
              const SizedBox(height: 6),
              const Text(
                'Solo el dueño de la tienda puede cambiar este límite.',
                style: TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _EditarLimiteDialog extends StatefulWidget {
  final int idTienda;
  final num? limiteActual;

  const _EditarLimiteDialog({
    required this.idTienda,
    required this.limiteActual,
  });

  @override
  State<_EditarLimiteDialog> createState() => _EditarLimiteDialogState();
}

class _EditarLimiteDialogState extends State<_EditarLimiteDialog> {
  final _service = GastosService();
  late final TextEditingController _controller;
  bool _guardando = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(
      text: widget.limiteActual == null
          ? ''
          : widget.limiteActual!.toStringAsFixed(2),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _guardar() async {
    if (_guardando) return;
    num? limite;
    final texto = _controller.text.trim();
    if (texto.isNotEmpty) {
      final parsed = parsearImporte(texto);
      if (parsed.error != null) {
        setState(() => _error = parsed.error);
        return;
      }
      limite = parsed.valor;
    }
    setState(() {
      _guardando = true;
      _error = null;
    });
    try {
      await _service.guardarLimite(
        idTienda: widget.idTienda,
        limiteCup: limite,
      );
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _guardando = false;
        _error = errorGastos(e).mensaje;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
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
      title: const Text('Límite de aprobación'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Monto en CUP a partir del cual un gasto que lo supere requiere '
              'aprobación del dueño. Deje vacío para no usar límite.',
              style: TextStyle(fontSize: 13, color: Colors.grey.shade800),
            ),
            const SizedBox(height: 12),
            if (_error != null) ...[
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.error.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: AppColors.error.withOpacity(0.35),
                  ),
                ),
                child: Text(_error!),
              ),
              const SizedBox(height: 10),
            ],
            TextField(
              controller: _controller,
              autofocus: true,
              enabled: !_guardando,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: 'Límite en CUP (vacío = sin límite)',
                border: OutlineInputBorder(),
                prefixText: 'CUP ',
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _guardando ? null : () => Navigator.pop(context, false),
          child: const Text('Cancelar'),
        ),
        ElevatedButton(
          onPressed: _guardando ? null : _guardar,
          child: _guardando
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Guardar límite'),
        ),
      ],
    );
  }
}
