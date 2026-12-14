import 'package:flutter/material.dart';

import '../config/app_colors.dart';
import '../services/fondo_inversion_service.dart';
import '../services/user_preferences_service.dart';

/// Lo que queda de un producto, atribuido a cada inversor.
class FdiParticipacionProductoDialog extends StatefulWidget {
  const FdiParticipacionProductoDialog({
    super.key,
    required this.idTienda,
    required this.idProducto,
    required this.nombreProducto,
  });

  final int idTienda;
  final int idProducto;
  final String nombreProducto;

  @override
  State<FdiParticipacionProductoDialog> createState() =>
      _FdiParticipacionProductoDialogState();
}

class _FdiParticipacionProductoDialogState
    extends State<FdiParticipacionProductoDialog> {
  final _service = FondoInversionService();
  bool _cargando = true;
  String? _error;
  Map<String, dynamic> _datos = const {};

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  Future<void> _cargar() async {
    try {
      final datos = await _service.participacionProducto(
        idTienda: widget.idTienda,
        idProducto: widget.idProducto,
      );
      if (!mounted) return;
      setState(() {
        _datos = datos;
        _cargando = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _cargando = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final inversores = (_datos['por_inversor'] as List?) ?? const [];
    final filas = (_datos['filas'] as List?) ?? const [];
    final restante = (_datos['stock_restante'] as num?)?.toDouble() ?? 0;
    final sinDueno = (_datos['stock_sin_inversor'] as num?)?.toDouble() ?? 0;
    final combustible = _datos['es_combustible'] == true;
    return AlertDialog(
      title: Text('Participación · ${widget.nombreProducto}'),
      content: SizedBox(
        width: 520,
        child: _cargando
            ? const SizedBox(
                height: 80,
                child: Center(child: CircularProgressIndicator()),
              )
            : _error != null
            ? Text(_error!, style: const TextStyle(color: AppColors.error))
            : SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Quedan ${restante.toStringAsFixed(restante == restante.roundToDouble() ? 0 : 2)} '
                      '${combustible ? 'en los tanques' : 'en las líneas de compra'}.',
                      style: const TextStyle(color: AppColors.textPrimary),
                    ),
                    if (sinDueno > 0) ...[
                      const SizedBox(height: 6),
                      Text(
                        '${sinDueno.toStringAsFixed(2)} no tiene inversor: es existencia anterior a las compras.',
                        style: const TextStyle(color: AppColors.textSecondary),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Text(
                      combustible
                          ? 'Participación del producto'
                          : 'Participación por inversores',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    if (combustible) ...[
                      const SizedBox(height: 2),
                      const Text(
                        'Sobre todo el stock restante con inversor (todos los tanques). '
                        'No es el % de ganancia.',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    if (inversores.isEmpty)
                      const Text('Ningún inversor tiene unidades de este producto.')
                    else
                      for (final raw in inversores)
                        _inversor(Map<String, dynamic>.from(raw as Map)),
                    if (filas.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      Text(
                        combustible
                            ? 'Por isotanque'
                            : 'Por línea de compra',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        combustible
                            ? 'Quién financió cada tanque (lo pagado en sus compras y costos de recepción).'
                            : 'Quién financió cada línea de compra.',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.textSecondary,
                        ),
                      ),
                      for (final raw in filas)
                        _fila(Map<String, dynamic>.from(raw as Map), combustible),
                    ],
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cerrar'),
        ),
      ],
    );
  }

  Widget _inversor(Map<String, dynamic> fila) {
    final eqs = (fila['equivalentes'] as List?) ?? const [];
    final montos = [
      for (final e in eqs)
        '${(e as Map)['monto']} ${e['moneda']}',
    ].join(' · ');
    final unidades = (fila['unidades'] as num?)?.toDouble() ?? 0;
    final pct = (fila['pct_stock'] as num?)?.toDouble() ?? 0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${fila['nombre'] ?? ''} · ${unidades.toStringAsFixed(2)} · ${pct.toStringAsFixed(2)} %',
            style: const TextStyle(
              fontWeight: FontWeight.w600,
              color: AppColors.textPrimary,
            ),
          ),
          if (montos.isNotEmpty)
            Text(montos, style: const TextStyle(color: AppColors.textSecondary)),
        ],
      ),
    );
  }

  Widget _fila(Map<String, dynamic> fila, bool combustible) {
    final titulo = combustible
        ? (fila['isotanque']?.toString() ?? 'Sin tanque')
        : 'Línea ${fila['id_compra_linea']}';
    final restante = (fila['cantidad_restante'] as num?)?.toDouble() ?? 0;
    final duenos = (fila['inversores'] as List?) ?? const [];
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$titulo · quedan ${restante.toStringAsFixed(2)}'),
          for (final raw in duenos)
            Text(
              '  ${(raw as Map)['nombre'] ?? ''} · ${raw['unidades']} · ${raw['pct_linea']} %',
              style: const TextStyle(color: AppColors.textSecondary),
            ),
        ],
      ),
    );
  }
}

/// Sección embebida con el % de participación de los inversores sobre el stock
/// restante del producto. Si ningún inversor tiene unidades, no pinta nada.
class ParticipacionInversoresDetalle extends StatefulWidget {
  const ParticipacionInversoresDetalle({
    super.key,
    required this.idProducto,
    this.idTienda,
    this.nombreProducto,
    this.compacta = false,
  });

  final int idProducto;
  final int? idTienda;
  final String? nombreProducto;
  final bool compacta;

  @override
  State<ParticipacionInversoresDetalle> createState() =>
      _ParticipacionInversoresDetalleState();
}

class _ParticipacionInversoresDetalleState
    extends State<ParticipacionInversoresDetalle> {
  final _service = FondoInversionService();
  bool _cargando = true;
  Map<String, dynamic> _datos = const {};

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  Future<void> _cargar() async {
    try {
      final idTienda =
          widget.idTienda ?? await UserPreferencesService().getIdTienda();
      if (idTienda == null) {
        if (mounted) setState(() => _cargando = false);
        return;
      }
      final datos = await _service.participacionProducto(
        idTienda: idTienda,
        idProducto: widget.idProducto,
      );
      if (!mounted) return;
      setState(() {
        _datos = datos;
        _cargando = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _cargando = false);
    }
  }

  static const _paleta = <Color>[
    AppColors.primary,
    Color(0xFF0E9F6E),
    Color(0xFFD97706),
    Color(0xFF7C3AED),
    Color(0xFFDB2777),
    Color(0xFF0284C7),
  ];

  Color _colorPara(int indice) => _paleta[indice % _paleta.length];

  Future<void> _abrirDialogoCompleto() async {
    final idTienda =
        widget.idTienda ?? await UserPreferencesService().getIdTienda();
    if (!mounted || idTienda == null) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => FdiParticipacionProductoDialog(
        idTienda: idTienda,
        idProducto: widget.idProducto,
        nombreProducto: widget.nombreProducto?.trim().isNotEmpty == true
            ? widget.nombreProducto!.trim()
            : 'Producto #${widget.idProducto}',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_cargando) return const SizedBox.shrink();
    final inversores = (_datos['por_inversor'] as List?) ?? const [];
    if (inversores.isEmpty) return const SizedBox.shrink();

    final restante = (_datos['stock_restante'] as num?)?.toDouble() ?? 0;
    final sinDueno = (_datos['stock_sin_inversor'] as num?)?.toDouble() ?? 0;
    final combustible = _datos['es_combustible'] == true;
    final filasProducto = [
      for (final raw in inversores) Map<String, dynamic>.from(raw as Map),
    ];
    final filasTanque = [
      for (final raw in (_datos['filas'] as List?) ?? const [])
        Map<String, dynamic>.from(raw as Map),
    ];

    if (widget.compacta) {
      return Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              combustible
                  ? 'Participación del producto'
                  : 'Participación de inversores',
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: AppColors.textSecondary,
              ),
            ),
            if (combustible) ...[
              const SizedBox(height: 2),
              const Text(
                'Sobre todo el stock (todos los tanques). No es el % de ganancia.',
                style: TextStyle(
                  fontSize: 10,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
            const SizedBox(height: 4),
            _barraParticipacion(filasProducto),
            const SizedBox(height: 6),
            Wrap(
              spacing: 10,
              runSpacing: 4,
              children: [
                for (var i = 0; i < filasProducto.length; i++)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: _colorPara(i),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '${filasProducto[i]['nombre'] ?? ''} '
                        '${((filasProducto[i]['pct_stock'] as num?)?.toDouble() ?? 0).toStringAsFixed(1)}%',
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
            if (combustible && filasTanque.isNotEmpty) ...[
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: _abrirDialogoCompleto,
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                  ),
                  child: const Text(
                    'Ver por isotanque',
                    style: TextStyle(fontSize: 11),
                  ),
                ),
              ),
            ],
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.pie_chart_outline,
                  color: AppColors.primary,
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    combustible
                        ? 'Participación del producto'
                        : 'Participación de inversores',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
                if (combustible)
                  TextButton(
                    onPressed: _abrirDialogoCompleto,
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    child: const Text('Detalle'),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              combustible
                  ? 'Sobre ${restante.toStringAsFixed(restante == restante.roundToDouble() ? 0 : 2)} unidades en todos los tanques. No es el % de ganancia.'
                  : 'Sobre ${restante.toStringAsFixed(restante == restante.roundToDouble() ? 0 : 2)} unidades con inversor.',
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
            if (sinDueno > 0) ...[
              const SizedBox(height: 2),
              Text(
                '${sinDueno.toStringAsFixed(sinDueno == sinDueno.roundToDouble() ? 0 : 2)} sin inversor (existencia previa).',
                style: const TextStyle(
                  fontSize: 11,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
            const SizedBox(height: 10),
            _barraParticipacion(filasProducto),
            const SizedBox(height: 12),
            for (var i = 0; i < filasProducto.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              _filaInversor(filasProducto[i], _colorPara(i)),
            ],
            if (combustible && filasTanque.isNotEmpty) ...[
              const SizedBox(height: 14),
              const Text(
                'Por isotanque',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              const Text(
                'Financiación de cada tanque (quién pagó esa compra).',
                style: TextStyle(
                  fontSize: 11,
                  color: AppColors.textSecondary,
                ),
              ),
              for (final fila in filasTanque) ...[
                const SizedBox(height: 8),
                _filaIsotanque(fila),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _filaIsotanque(Map<String, dynamic> fila) {
    final titulo = fila['isotanque']?.toString() ?? 'Sin tanque';
    final restante = (fila['cantidad_restante'] as num?)?.toDouble() ?? 0;
    final duenos = (fila['inversores'] as List?) ?? const [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$titulo · quedan ${restante.toStringAsFixed(restante == restante.roundToDouble() ? 0 : 2)}',
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: AppColors.textPrimary,
          ),
        ),
        for (final raw in duenos)
          Text(
            '  ${(raw as Map)['nombre'] ?? ''} · '
            '${((raw['unidades'] as num?)?.toDouble() ?? 0).toStringAsFixed(2)} · '
            '${((raw['pct_linea'] as num?)?.toDouble() ?? 0).toStringAsFixed(1)} %',
            style: const TextStyle(
              fontSize: 11,
              color: AppColors.textSecondary,
            ),
          ),
      ],
    );
  }

  Widget _barraParticipacion(List<Map<String, dynamic>> filas) {
    final segmentos = <({int flex, Color color})>[];
    for (var i = 0; i < filas.length; i++) {
      final pct = (filas[i]['pct_stock'] as num?)?.toDouble() ?? 0;
      final flex = (pct * 100).round();
      if (flex > 0) {
        segmentos.add((flex: flex, color: _colorPara(i)));
      }
    }
    if (segmentos.isEmpty) return const SizedBox.shrink();

    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: SizedBox(
        width: double.infinity,
        height: 14,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < segmentos.length; i++) ...[
              if (i > 0) const SizedBox(width: 2),
              Expanded(
                flex: segmentos[i].flex,
                child: Container(
                  height: 14,
                  color: segmentos[i].color,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _filaInversor(Map<String, dynamic> fila, Color color) {
    final nombre = fila['nombre']?.toString() ?? '';
    final unidades = (fila['unidades'] as num?)?.toDouble() ?? 0;
    final pct = (fila['pct_stock'] as num?)?.toDouble() ?? 0;
    final eqs = (fila['equivalentes'] as List?) ?? const [];
    final eqsCompra = (fila['equivalentes_compra'] as List?) ?? const [];
    final eqsRx = (fila['equivalentes_recepcion'] as List?) ?? const [];
    final montos = [
      for (final e in eqs) '${(e as Map)['monto']} ${e['moneda']}',
    ].join(' · ');
    final detalleCompra = [
      for (final e in eqsCompra) '${(e as Map)['monto']} ${e['moneda']}',
    ].join(' · ');
    final detalleRx = [
      for (final e in eqsRx) '${(e as Map)['monto']} ${e['moneda']}',
    ].join(' · ');
    final hayDesglose = detalleCompra.isNotEmpty || detalleRx.isNotEmpty;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                nombre,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              Text(
                montos.isEmpty
                    ? '${unidades.toStringAsFixed(2)} u'
                    : '${unidades.toStringAsFixed(2)} u · $montos',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
              ),
              if (hayDesglose && detalleRx.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  [
                    if (detalleCompra.isNotEmpty) 'Compra: $detalleCompra',
                    'Recepción: $detalleRx',
                  ].join(' · '),
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            '${pct.toStringAsFixed(2)} %',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ),
      ],
    );
  }
}
