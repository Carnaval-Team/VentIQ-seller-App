import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/order.dart';
import '../services/currency_service.dart';
import '../services/user_preferences_service.dart';
import '../utils/price_utils.dart';

class BillCountDialog extends StatefulWidget {
  final Order order;
  final UserPreferencesService userPreferencesService;
  final VoidCallback onConfirmPayment;
  final bool closeOnly;
  final String confirmLabel;
  final String cancelLabel;

  /// Monto en efectivo a verificar. Si hay pago mixto (efectivo + transferencia),
  /// debe ser solo la parte en efectivo — no el total de la orden.
  /// Si es null, se usa [order.total].
  final double? expectedAmount;
  final Map<String, double>? expectedNativeCash;

  /// Opcional y **aditivo**: recibe el importe nativo contado por divisa
  /// (`{'USD': 18.0}`) al confirmar, para quien necesite persistirlo sin volver
  /// a leer los controles. [onConfirmPayment] se sigue llamando igual, así que
  /// los llamadores actuales no cambian de comportamiento.
  final ValueChanged<Map<String, double>>? onConfirmWithTotals;

  const BillCountDialog({
    Key? key,
    required this.order,
    required this.userPreferencesService,
    required this.onConfirmPayment,
    this.closeOnly = false,
    this.confirmLabel = 'Confirmar Pago',
    this.cancelLabel = 'Cancelar',
    this.expectedAmount,
    this.expectedNativeCash,
    this.onConfirmWithTotals,
  }) : super(key: key);

  @override
  State<BillCountDialog> createState() => _BillCountDialogState();
}

class _BillCountDialogState extends State<BillCountDialog> {
  final Map<String, Map<int, int>> _countsByCurrency = {};
  final Map<String, double> _totalsByCurrency = {};

  Map<String, double>? get _expectedByCurrency {
    if (widget.expectedNativeCash != null) return widget.expectedNativeCash;
    if (widget.order.versionMonetaria != 'producto-v1' &&
        !widget.order.items.any((item) => item.seleccion != null)) {
      return null;
    }
    final totals = <String, double>{};
    for (final item in widget.order.items) {
      if (item.paymentMethod?.esEfectivo == false ||
          item.seleccion?.tipoCobro == 'pendiente') {
        continue;
      }
      final currency = item.seleccion?.monedaVenta ?? PriceUtils.baseCurrency;
      totals[currency] = (totals[currency] ?? 0) + item.subtotal;
    }
    return totals;
  }

  bool get _matchesExpected {
    final expected = _expectedByCurrency;
    if (expected == null) return _remainingAmount.abs() < 0.005;
    return {...expected.keys, ..._totalsByCurrency.keys}.every(
      (currency) =>
          ((expected[currency] ?? 0) * 100).round() ==
          ((_totalsByCurrency[currency] ?? 0) * 100).round(),
    );
  }

  String get _summaryCurrency =>
      _expectedByCurrency == null
          ? PriceUtils.baseCurrency
          : (_selectedCurrency ?? '');

  List<String> _availableCurrencies = [];
  String? _selectedCurrency;
  List<Map<String, dynamic>> _denominations = [];
  List<Map<String, dynamic>> _allDenominations = [];
  Set<int> _hiddenDenominations = {};
  Map<int, TextEditingController> _controllers = {};
  Map<int, int> _billCounts = {};
  double _totalAmount = 0.0;
  double _remainingAmount = 0.0;
  bool _isLoading = true;

  /// Tasa hacia la moneda base de cada divisa de la tienda (`{'CUP': 1,
  /// 'USD': 900}`). Única fuente de conversión: nada convierte «a mano».
  Map<String, double> _rates = const {};

  /// Importe NATIVO contado de la divisa seleccionada, sin convertir.
  double _nativeAmount = 0.0;

  /// Objetivo del conteo: efectivo de la orden (o total si no se pasó override).
  double get _targetAmount =>
      _expectedByCurrency != null
          ? (_expectedByCurrency![_selectedCurrency] ?? 0)
          : (widget.expectedAmount ?? widget.order.total);

  bool get _isCashPortionOnly =>
      _expectedByCurrency == null &&
      widget.expectedAmount != null &&
      (widget.expectedAmount! - widget.order.total).abs() > 0.009;

  @override
  void initState() {
    super.initState();
    _initialize();
    _remainingAmount = _targetAmount;
  }

  Future<void> _initialize() async {
    _hiddenDenominations =
        await widget.userPreferencesService.getHiddenDenominations();
    await _loadCurrencies();
    if (_expectedByCurrency != null) return;
    await _loadRates();
    final inicial = _selectedCurrency;
    if (inicial != null) await _resolverTasaFaltante(inicial);
  }

  /// Completa la tasa de [divisa] si el mapa de la tienda no la trae.
  ///
  /// `getRatesForStore()` lista la tienda con una consulta, así que sin conexión
  /// vuelve vacío. `getRate()` es el camino documentado que resuelve USD con la
  /// última tasa cacheada (decisión D2), de modo que el conteo offline sigue
  /// funcionando sin duplicar aquí reglas de conversión.
  Future<void> _resolverTasaFaltante(String divisa) async {
    if (divisa == PriceUtils.baseCurrency || (_rates[divisa] ?? 0) > 0) return;
    final tasa = await CurrencyService.getRate(divisa, PriceUtils.baseCurrency);
    if (!mounted || tasa <= 0) return;
    setState(() => _rates = {..._rates, divisa: tasa});
  }

  /// Tasa de [divisa] hacia la moneda base. La base es 1 por definición; el
  /// resto solo si el servidor pudo resolverla (`0` = desconocida).
  double _rateToBase(String? divisa) {
    if (divisa == null || divisa.isEmpty) return 0;
    if (divisa == PriceUtils.baseCurrency) return 1;
    return _rates[divisa] ?? 0;
  }

  /// Importe nativo contado, por divisa, para el llamador aditivo.
  Map<String, double> get _nativeTotals {
    final divisa = _selectedCurrency;
    if (_expectedByCurrency != null) return Map.of(_totalsByCurrency);
    if (divisa == null) return const {};
    return {divisa: _nativeAmount};
  }

  Future<void> _loadRates() async {
    try {
      final rates = await CurrencyService.getRatesForStore();
      if (!mounted) return;
      setState(() => _rates = rates);
    } catch (e) {
      print('❌ Error cargando tasas de cambio: $e');
      if (!mounted) return;
      setState(() => _rates = const {});
    }
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _loadCurrencies() async {
    try {
      final currencies =
          await widget.userPreferencesService.getMonedasDisponibles();
      if (!mounted) return;
      final expected = _expectedByCurrency;
      setState(() {
        _availableCurrencies =
            expected == null
                ? currencies
                : {...expected.keys, ...currencies}.toList();
        _isLoading = false;

        // Sin preferencia cableada por ninguna divisa: se arranca en la primera
        // de la tienda (ya viene ordenada desde preferencias).
        if (_availableCurrencies.isNotEmpty) {
          _selectedCurrency = _availableCurrencies.first;
          _loadDenominations(_selectedCurrency!);
        }
      });
    } catch (e) {
      print('❌ Error cargando monedas: $e');
      setState(() {
        _isLoading = false;
      });
    }
  }

  Future<void> _loadDenominations(String currency) async {
    try {
      final denominations = await widget.userPreferencesService
          .getDenominacionesPorMoneda(currency);
      if (!mounted || currency != _selectedCurrency) return;

      setState(() {
        _allDenominations = denominations;
        _denominations =
            _allDenominations
                .where((d) => !_hiddenDenominations.contains(d['id'] as int))
                .toList();
        _billCounts = Map.of(_countsByCurrency[currency] ?? {});

        for (final controller in _controllers.values) {
          controller.dispose();
        }
        _controllers.clear();

        for (final denom in _denominations) {
          final denominationId = denom['id'] as int;
          final count = _billCounts[denominationId] ?? 0;
          _controllers[denominationId] = TextEditingController(
            text: count == 0 ? '' : '$count',
          );
        }
        _calculateTotals();
        _isLoading = false;
      });
    } catch (e) {
      print('❌ Error cargando denominaciones: $e');
    }
  }

  Future<void> _applyHiddenFilter() async {
    setState(() {
      _denominations =
          _allDenominations
              .where((d) => !_hiddenDenominations.contains(d['id'] as int))
              .toList();
      for (final denom in _denominations) {
        final id = denom['id'] as int;
        _billCounts.putIfAbsent(id, () => 0);
        _controllers.putIfAbsent(id, () => TextEditingController(text: ''));
      }
      _calculateTotals();
    });
  }

  void _setCount(int denominationId, int count) {
    setState(() {
      _billCounts[denominationId] = count;
      final controller = _controllers[denominationId];
      if (controller != null) {
        final newText = count == 0 ? '' : count.toString();
        if (controller.text != newText) {
          controller.text = newText;
        }
      }
      _calculateTotals();
    });
  }

  void _updateCountFromInput(int denominationId, String value) {
    final count = int.tryParse(value) ?? 0;
    setState(() {
      _billCounts[denominationId] = count;
      _calculateTotals();
    });
  }

  void _calculateTotals() {
    // Se acumula primero el importe NATIVO y se consolida una sola vez: el
    // nativo es el dato que importa al arqueo y queda disponible tal cual.
    var nativo = 0.0;
    for (final denom in _denominations) {
      final denominationValue = (denom['denominacion'] as num).toDouble();
      nativo += denominationValue * (_billCounts[denom['id']] ?? 0);
    }

    _nativeAmount = nativo;
    _totalAmount =
        _expectedByCurrency == null
            ? nativo * _rateToBase(_selectedCurrency)
            : nativo;
    if (_selectedCurrency != null) {
      _countsByCurrency[_selectedCurrency!] = Map.of(_billCounts);
      _totalsByCurrency[_selectedCurrency!] = nativo;
    }
    _remainingAmount = ((_targetAmount - _totalAmount) * 100).round() / 100;

    print('💰 Cálculo de totales:');
    print('  - Moneda: $_selectedCurrency');
    print('  - Objetivo (efectivo): $_targetAmount');
    print('  - Contado nativo: $_nativeAmount');
    print(
      '  - Tasa a ${PriceUtils.baseCurrency}: '
      '${_rateToBase(_selectedCurrency)}',
    );
    print('  - Total contado: $_totalAmount');
    print('  - Falta/Sobra: $_remainingAmount');
  }

  void _showDenominationConfigDialog() {
    if (_allDenominations.isEmpty || _selectedCurrency == null) return;
    final all = List<Map<String, dynamic>>.from(_allDenominations);
    final tempHidden = Set<int>.from(_hiddenDenominations);

    showDialog(
      context: context,
      builder:
          (context) => AlertDialog(
            title: const Text('Mostrar / ocultar denominaciones'),
            content: StatefulBuilder(
              builder:
                  (context, setStateDialog) => SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children:
                          all.map((denom) {
                            final id = denom['id'] as int;
                            final value =
                                (denom['denominacion'] as num).toDouble();
                            final isVisible = !tempHidden.contains(id);
                            return CheckboxListTile(
                              dense: true,
                              title: Text('\$${value.toMoneyString(0)}'),
                              value: isVisible,
                              onChanged: (v) {
                                setStateDialog(() {
                                  if (v == true) {
                                    tempHidden.remove(id);
                                  } else {
                                    tempHidden.add(id);
                                  }
                                });
                              },
                            );
                          }).toList(),
                    ),
                  ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancelar'),
              ),
              TextButton(
                onPressed: () async {
                  _hiddenDenominations = tempHidden;
                  await widget.userPreferencesService.saveHiddenDenominations(
                    _hiddenDenominations,
                  );
                  await _applyHiddenFilter();
                  if (mounted) Navigator.pop(context);
                },
                child: const Text('Guardar'),
              ),
            ],
          ),
    );
  }

  /// Confirma el conteo. El mapa nativo se entrega **además** del callback de
  /// siempre, nunca en su lugar: los consumidores actuales no cambian.
  void _confirm() {
    if (!_matchesExpected) return;
    Navigator.pop(context);
    widget.onConfirmWithTotals?.call(_nativeTotals);
    widget.onConfirmPayment();
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return Container(
        height: 200,
        child: const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: Color(0xFF4A90E2)),
              SizedBox(height: 16),
              Text('Cargando denominaciones...'),
            ],
          ),
        ),
      );
    }

    if (_availableCurrencies.isEmpty) {
      return Container(
        height: 300,
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.error_outline, size: 64, color: Colors.red),
            const SizedBox(height: 16),
            const Text(
              'Error',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            const Text(
              'No hay denominaciones de moneda configuradas. '
              'Contacta al administrador.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cerrar'),
            ),
          ],
        ),
      );
    }

    final viewPadding = MediaQuery.of(context).viewPadding;
    final bottomPadding = MediaQuery.of(context).padding.bottom;
    // La divisa seleccionada solo se convierte si no es la base y su tasa es
    // conocida; así el aviso y el total hablan del mismo número.
    final tasaSeleccionada = _rateToBase(_selectedCurrency);
    final mostrarAvisoConversion =
        _expectedByCurrency == null &&
        _selectedCurrency != null &&
        _selectedCurrency != PriceUtils.baseCurrency &&
        tasaSeleccionada > 0;
    return Container(
      decoration: const BoxDecoration(color: Colors.white),
      child: Column(
        children: [
          // Header
          Container(
            padding: EdgeInsets.only(
              left: 16,
              right: 16,
              top: 8 + viewPadding.top,
              bottom: 8,
            ),
            decoration: BoxDecoration(
              color: Colors.white,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.05),
                  blurRadius: 4,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Expanded(
                      child: Text(
                        'Contar Billetes',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF1F2937),
                        ),
                      ),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          onPressed: _showDenominationConfigDialog,
                          icon: const Icon(Icons.settings),
                        ),
                        IconButton(
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                  ],
                ),
                if (_availableCurrencies.length > 1) ...[
                  const SizedBox(height: 4),
                  DropdownButtonFormField<String>(
                    value: _selectedCurrency,
                    decoration: InputDecoration(
                      labelText: 'Moneda',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                    ),
                    items:
                        _availableCurrencies.map((currency) {
                          return DropdownMenuItem(
                            value: currency,
                            child: Text(currency),
                          );
                        }).toList(),
                    onChanged: (value) {
                      if (value != null) {
                        setState(() {
                          _selectedCurrency = value;
                          _isLoading = true;
                        });
                        _loadDenominations(value);
                        if (_expectedByCurrency == null) {
                          _resolverTasaFaltante(value);
                        }
                      }
                    },
                  ),
                ],
                // Aviso de conversión para cualquier divisa distinta de la
                // base con tasa conocida: en la base no aplica.
                if (mostrarAvisoConversion) ...[
                  const SizedBox(height: 4),
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: Colors.amber[50],
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: Colors.amber[300]!),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.info_outline,
                          size: 16,
                          color: Colors.amber[700],
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '1 $_selectedCurrency = '
                            '${tasaSeleccionada.toMoneyString(2)} '
                            '${PriceUtils.baseCurrency}',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.amber[700],
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),

          // Denominaciones (SCROLLABLE)
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              itemCount: _denominations.length,
              itemBuilder: (context, index) {
                final denom = _denominations[index];
                final denominationValue =
                    (denom['denominacion'] as num).toDouble();
                final denominationId = denom['id'] as int;
                final count = _billCounts[denominationId] ?? 0;

                // Nativo del renglón y su consolidado, que es lo que se
                // compara contra el objetivo (siempre en moneda base).
                final nativo = denominationValue * count;
                final subtotal =
                    _expectedByCurrency == null
                        ? nativo * _rateToBase(_selectedCurrency)
                        : nativo;

                return Container(
                  margin: const EdgeInsets.only(bottom: 3),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.grey[50],
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: Colors.grey[300]!),
                  ),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 48,
                        child: Text(
                          '\$${denominationValue.toMoneyString(0)}',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            width: 28,
                            height: 28,
                            child: IconButton(
                              padding: EdgeInsets.zero,
                              onPressed:
                                  count > 0
                                      ? () =>
                                          _setCount(denominationId, count - 1)
                                      : null,
                              icon: const Icon(
                                Icons.remove_circle_outline,
                                size: 18,
                              ),
                              color: const Color(0xFF4A90E2),
                            ),
                          ),
                          SizedBox(
                            width: 46,
                            height: 28,
                            child: TextField(
                              textAlign: TextAlign.center,
                              keyboardType: TextInputType.number,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly,
                              ],
                              controller: _controllers[denominationId]!,
                              onChanged: (value) {
                                _updateCountFromInput(denominationId, value);
                              },
                              style: const TextStyle(fontSize: 13),
                              decoration: const InputDecoration(
                                border: OutlineInputBorder(),
                                contentPadding: EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 4,
                                ),
                                isDense: true,
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 28,
                            height: 28,
                            child: IconButton(
                              padding: EdgeInsets.zero,
                              onPressed:
                                  () => _setCount(denominationId, count + 1),
                              icon: const Icon(
                                Icons.add_circle_outline,
                                size: 18,
                              ),
                              color: const Color(0xFF4A90E2),
                            ),
                          ),
                        ],
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '\$${subtotal.toMoneyString(2)}',
                              textAlign: TextAlign.right,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            if (_selectedCurrency != null &&
                                _selectedCurrency != PriceUtils.baseCurrency &&
                                count > 0)
                              Text(
                                '(${nativo.toMoneyString(2)} '
                                '$_selectedCurrency)',
                                textAlign: TextAlign.right,
                                style: TextStyle(
                                  fontSize: 9,
                                  color: Colors.grey[600],
                                  fontStyle: FontStyle.italic,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),

          // Footer fijo
          Container(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 8 + bottomPadding),
            decoration: BoxDecoration(
              color: Colors.white,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.1),
                  blurRadius: 8,
                  offset: const Offset(0, -2),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Resumen de totales
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color:
                        _remainingAmount > 0
                            ? Colors.orange[50]
                            : _remainingAmount < 0
                            ? Colors.green[50]
                            : Colors.blue[50],
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color:
                          _remainingAmount > 0
                              ? Colors.orange[300]!
                              : _remainingAmount < 0
                              ? Colors.green[300]!
                              : Colors.blue[300]!,
                    ),
                  ),
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            _isCashPortionOnly
                                ? 'Efectivo a contar:'
                                : 'Total a pagar:',
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          Text(
                            '\$${_targetAmount.toMoneyString(2)} '
                            '$_summaryCurrency',
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF1F2937),
                            ),
                          ),
                        ],
                      ),
                      if (_isCashPortionOnly) ...[
                        const SizedBox(height: 2),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Total orden:',
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.grey[600],
                              ),
                            ),
                            Text(
                              '\$${widget.order.total.toMoneyString(2)} '
                              '${PriceUtils.baseCurrency}',
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.grey[600],
                              ),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 4),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'Total contado:',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          Text(
                            '\$${_totalAmount.toMoneyString(2)} '
                            '$_summaryCurrency',
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                      // El nativo es el dato que se persiste; el consolidado
                      // es solo para comparar contra el objetivo.
                      if (_expectedByCurrency == null &&
                          _selectedCurrency != null &&
                          _selectedCurrency != PriceUtils.baseCurrency &&
                          _nativeAmount > 0)
                        Align(
                          alignment: Alignment.centerRight,
                          child: Text(
                            '(${_nativeAmount.toMoneyString(2)} '
                            '$_selectedCurrency)',
                            style: TextStyle(
                              fontSize: 10,
                              color: Colors.grey[600],
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ),
                      const Divider(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            _remainingAmount > 0
                                ? 'Falta:'
                                : _remainingAmount < 0
                                ? 'Sobra:'
                                : 'Exacto:',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              color:
                                  _remainingAmount > 0
                                      ? Colors.orange[700]
                                      : _remainingAmount < 0
                                      ? Colors.green[700]
                                      : Colors.blue[700],
                            ),
                          ),
                          Text(
                            '\$${_remainingAmount.abs().toMoneyString(2)}',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color:
                                  _remainingAmount > 0
                                      ? Colors.orange[700]
                                      : _remainingAmount < 0
                                      ? Colors.green[700]
                                      : Colors.blue[700],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 8),

                if (_expectedByCurrency != null)
                  ..._expectedByCurrency!.entries.map((entry) {
                    final counted = _totalsByCurrency[entry.key] ?? 0;
                    final difference =
                        ((entry.value - counted) * 100).round() / 100;
                    return Text(
                      '${entry.key}: ${counted.toMoneyString(2)} / '
                      '${entry.value.toMoneyString(2)} · '
                      '${difference == 0
                          ? 'Exacto'
                          : difference > 0
                          ? 'Falta ${difference.toMoneyString(2)}'
                          : 'Sobra ${(-difference).toMoneyString(2)}'}',
                    );
                  }),
                // Botones
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(context),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                        child: Text(widget.cancelLabel),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: ElevatedButton(
                        onPressed:
                            widget.closeOnly
                                ? () => Navigator.pop(context)
                                : _matchesExpected
                                ? _confirm
                                : null,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF10B981),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                        child: Text(widget.confirmLabel),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
