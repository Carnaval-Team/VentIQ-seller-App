import 'package:supabase_flutter/supabase_flutter.dart';

/// Servicio del dashboard financiero.
///
/// Desde la fase 4 del plan `docs/planes/vistas-mock/PLAN.md` habla con las
/// fachadas `fn_fin_*`, que a su vez reutilizan las analíticas existentes
/// (`fn_analisis_ventas_filtrado`, `fn_reporte_ventas_gananciasv5`, ...).
/// Ninguna cifra se fabrica: si una fuente falla se devuelve
/// `disponible: false` con el motivo.
class FinancialDashboardService {
  static final FinancialDashboardService _instance =
      FinancialDashboardService._internal();
  factory FinancialDashboardService() => _instance;
  FinancialDashboardService._internal();

  final SupabaseClient _supabase = Supabase.instance.client;

  // ==================== P&L CONSOLIDADO ====================

  /// Estado de resultados del periodo. Misma forma que `fn_fin_resumen`.
  Future<Map<String, dynamic>> getProfitAndLoss({
    required int storeId,
    required String startDate,
    required String endDate,
    bool includeComparison = true,
  }) async {
    try {
      final response = await _supabase.rpc(
        'fn_fin_resumen',
        params: {
          'p_id_tienda': storeId,
          'p_desde': startDate,
          'p_hasta': endDate,
        },
      );

      final resumen = _mapa(response);
      if (resumen.isEmpty) {
        return {
          'disponible': false,
          'motivo': 'La tienda no tiene movimientos en el periodo',
        };
      }

      final gastosOperativos = _num(resumen['gastos_operativos']);
      final gastosNoOperativos = _num(resumen['gastos_no_operativos']);
      final gastos = _num(resumen['gastos']);
      final ingresos = _num(resumen['ingresos']);
      final utilidadBruta = _num(resumen['utilidad_bruta']);
      final utilidadOperativa = _num(resumen['utilidad_operativa']);
      final utilidadNeta = _num(resumen['utilidad_neta']);

      return {
        'disponible': true,
        'store_id': storeId,
        'start_date': startDate,
        'end_date': endDate,
        'revenue': ingresos,
        'cost_of_goods_sold': _num(resumen['costo_ventas']),
        'expenses': gastos,
        'operational_expenses': gastosOperativos,
        'non_operating_expenses': gastosNoOperativos,
        'cost_of_sales_expenses': _num(resumen['gastos_costo_ventas']),
        'distribution_expenses': _num(resumen['gastos_distribucion']),
        'administrative_expenses': _num(resumen['gastos_administracion']),
        'other_operating_expenses': _num(resumen['gastos_otros_operativos']),
        'fixed_expenses': _num(resumen['gastos_fijos']),
        'variable_expenses': _num(resumen['gastos_variables']),
        'gross_profit': utilidadBruta,
        'operating_profit': utilidadOperativa,
        'net_profit': utilidadNeta,
        // R9: el margen bruto usa utilidad bruta / ingresos, no el margen neto.
        'gross_margin': _num(resumen['margen_bruto_pct']),
        'operating_margin': _num(resumen['margen_operativo_pct']),
        'net_margin': _num(resumen['margen_pct']),
        'expenses_by_nature': _lista(resumen['gastos_por_naturaleza']),
        'expenses_by_function': _lista(resumen['gastos_por_funcion']),
        'expenses_by_behavior': _lista(resumen['gastos_por_comportamiento']),
        'expenses_by_relation': _lista(resumen['gastos_por_relacion']),
        'inventory': _mapa(resumen['inventario']),
        'resumen': resumen,
      };
    } catch (e) {
      print('❌ Error obteniendo P&L: $e');
      return {'disponible': false, 'motivo': '$e'};
    }
  }

  /// KPIs del dashboard. `period` acepta today/week/month/quarter/year.
  Future<Map<String, dynamic>> getKeyMetrics({
    required int storeId,
    required String period,
  }) async {
    try {
      final dates = _getPeriodDates(period);

      final response = await _supabase.rpc(
        'fn_fin_resumen',
        params: {
          'p_id_tienda': storeId,
          'p_desde': dates['start'],
          'p_hasta': dates['end'],
        },
      );

      final resumen = _mapa(response);
      if (resumen.isEmpty) {
        return {
          'period': period,
          'store_id': storeId,
          'disponible': false,
          'motivo': 'La tienda no tiene movimientos en el periodo',
        };
      }
      final revenue = _num(resumen['ingresos']);
      final expenses = _num(resumen['gastos']);
      final costo = _num(resumen['costo_ventas']);
      final utilidadNeta = _num(resumen['utilidad_neta']);
      final inventario = _mapa(resumen['inventario']);

      return {
        'period': period,
        'store_id': storeId,
        'disponible': true,
        'revenue': revenue,
        'expenses': expenses,
        'gross_profit': _num(resumen['utilidad_bruta']),
        'operating_profit': _num(resumen['utilidad_operativa']),
        'net_profit': utilidadNeta,
        'gross_margin': _num(resumen['margen_bruto_pct']),
        'operating_margin': _num(resumen['margen_operativo_pct']),
        'net_margin': _num(resumen['margen_pct']),
        'ticket_promedio': _num(resumen['ticket_promedio']),
        'total_ventas': _num(resumen['total_ventas']),
        'productos_vendidos': _num(resumen['productos_vendidos']),
        // ROI solo tiene sentido si hubo costo o gasto registrado.
        'roi': (costo + expenses) > 0
            ? utilidadNeta / (costo + expenses) * 100
            : 0.0,
        'cash_flow': utilidadNeta,
        'expense_ratio': revenue > 0 ? expenses / revenue * 100 : 0.0,
        // R2: se conserva el inventario real; no se fabrica rotación.
        'inventario': inventario,
        'updated_at': DateTime.now().toIso8601String(),
      };
    } catch (e) {
      print('❌ Error obteniendo KPIs: $e');
      return {'period': period, 'disponible': false, 'motivo': '$e'};
    }
  }

  // ==================== ANÁLISIS DE RENTABILIDAD ====================

  /// Rentabilidad por producto en el periodo.
  Future<List<Map<String, dynamic>>> getProductProfitability({
    required int storeId,
    required String period,
    int limit = 20,
    String sortBy = 'profit_margin',
  }) async {
    try {
      final dates = _getPeriodDates(period);
      final response = await _supabase.rpc(
        'fn_fin_rentabilidad_productos',
        params: {
          'p_id_tienda': storeId,
          'p_desde': dates['start'],
          'p_hasta': dates['end'],
          'p_limit': limit,
        },
      );

      final productos = _lista(_mapa(response)['productos']);
      final ordenados = [...productos];
      switch (sortBy) {
        case 'total_profit':
          ordenados.sort(
            (a, b) =>
                _num(b['ganancia_cup']).compareTo(_num(a['ganancia_cup'])),
          );
          break;
        case 'revenue':
          ordenados.sort(
            (a, b) => _num(
              b['precio_venta_cup'],
            ).compareTo(_num(a['precio_venta_cup'])),
          );
          break;
        default:
          ordenados.sort(
            (a, b) => _num(
              b['porcentaje_ganancia_cup'],
            ).compareTo(_num(a['porcentaje_ganancia_cup'])),
          );
      }
      return ordenados;
    } catch (e) {
      print('❌ Error obteniendo rentabilidad por producto: $e');
      return [];
    }
  }

  /// Rentabilidad agrupada por categoría (se agrupa sobre la lista real de
  /// productos; la RPC no devuelve categoría por separado).
  Future<List<Map<String, dynamic>>> getCategoryProfitability({
    required int storeId,
    required String period,
  }) async {
    final productos = await getProductProfitability(
      storeId: storeId,
      period: period,
      limit: 500,
    );
    final porCategoria = <String, Map<String, dynamic>>{};
    for (final p in productos) {
      final categoria = (p['categoria'] ?? 'Sin categoría').toString();
      final acumulado = porCategoria.putIfAbsent(
        categoria,
        () => {'categoria': categoria, 'ganancia': 0.0, 'productos': 0},
      );
      acumulado['ganancia'] =
          _num(acumulado['ganancia']) + _num(p['ganancia_cup']);
      acumulado['productos'] = (acumulado['productos'] as int) + 1;
    }
    final lista = porCategoria.values.toList()
      ..sort((a, b) => _num(b['ganancia']).compareTo(_num(a['ganancia'])));
    return lista;
  }

  // ==================== ALERTAS ====================

  /// Alertas reales: desviación de presupuesto y productos con utilidad
  /// negativa. Antes devolvía siempre una lista vacía.
  Future<List<Map<String, dynamic>>> getFinancialAlerts({
    required int storeId,
  }) async {
    final alertas = <Map<String, dynamic>>[];

    try {
      final presupuesto = _mapa(
        await _supabase.rpc(
          'fn_fin_presupuesto_vs_real',
          params: {'p_id_tienda': storeId, 'p_periodo': null},
        ),
      );
      for (final fila in _lista(presupuesto['filas'])) {
        final real = _num(fila['real']);
        final planeado = _num(fila['presupuesto']);
        if (planeado > 0 && real > planeado) {
          final nombre =
              (fila['subcategoria'] ??
                      fila['centro'] ??
                      fila['tipo'] ??
                      'Centro de costo')
                  .toString();
          alertas.add({
            'tipo': 'presupuesto',
            'severidad': real > planeado * 1.2 ? 'alta' : 'media',
            'titulo': 'Presupuesto superado',
            'mensaje':
                '$nombre: gastado ${real.toStringAsFixed(2)} de '
                '${planeado.toStringAsFixed(2)}',
          });
        }
      }
    } catch (e) {
      print('⚠️ Sin presupuesto para alertas: $e');
    }

    try {
      final rentabilidad = _mapa(
        await _supabase.rpc(
          'fn_fin_rentabilidad_productos',
          params: {
            'p_id_tienda': storeId,
            'p_desde': null,
            'p_hasta': null,
            'p_limit': 5,
          },
        ),
      );
      for (final p in _lista(rentabilidad['utilidad_negativa'])) {
        alertas.add({
          'tipo': 'rentabilidad',
          'severidad': 'media',
          'titulo': 'Producto con utilidad negativa',
          'mensaje':
              '${p['producto_nombre'] ?? 'Producto'}: pérdida de '
              '${_num(p['perdida_total']).toStringAsFixed(2)}',
        });
      }
    } catch (e) {
      print('⚠️ Sin rentabilidad para alertas: $e');
    }

    return alertas;
  }

  // ==================== PROYECCIONES Y TENDENCIAS ====================

  /// Flujo de caja en tres bloques: disponible (dato), compromisos (dato) y
  /// tendencia (estimación marcada).
  Future<Map<String, dynamic>> getCashFlowProjections({
    required int storeId,
    int monthsAhead = 6,
  }) async {
    try {
      final response = await _supabase.rpc(
        'fn_fin_flujo_caja',
        params: {
          'p_id_tienda': storeId,
          'p_dias': monthsAhead * 30,
          'p_meses_atras': 3,
        },
      );
      return _mapa(response);
    } catch (e) {
      print('❌ Error obteniendo flujo de caja: $e');
      return {'disponible': false, 'motivo': '$e'};
    }
  }

  /// Serie de ventas/gastos/utilidad de los últimos meses y comparación con el
  /// periodo anterior.
  Future<Map<String, dynamic>> getHistoricalTrends({
    required int storeId,
    required String metric,
    int monthsBack = 12,
  }) async {
    try {
      final response = await _supabase.rpc(
        'fn_fin_tendencias',
        params: {'p_id_tienda': storeId, 'p_meses': monthsBack},
      );
      final mapa = _mapa(response);
      if (mapa.isEmpty) {
        return {
          'disponible': false,
          'motivo': 'Sin historial para la tienda en el periodo',
        };
      }
      return {'disponible': true, ...mapa};
    } catch (e) {
      print('❌ Error obteniendo tendencias: $e');
      return {'disponible': false, 'motivo': '$e'};
    }
  }

  /// Presupuesto del periodo frente al gasto real.
  Future<Map<String, dynamic>> getBudgetVariance({required int storeId}) async {
    try {
      final response = await _supabase.rpc(
        'fn_fin_presupuesto_vs_real',
        params: {'p_id_tienda': storeId, 'p_periodo': null},
      );
      return _mapa(response);
    } catch (e) {
      print('❌ Error obteniendo presupuesto: $e');
      return {'disponible': false, 'motivo': '$e'};
    }
  }

  // ==================== UTILIDADES ====================

  Map<String, String> _getPeriodDates(String period) {
    final now = DateTime.now();
    late DateTime startDate;

    switch (period) {
      case 'today':
        startDate = DateTime(now.year, now.month, now.day);
        break;
      case 'week':
        startDate = now.subtract(Duration(days: now.weekday - 1));
        break;
      case 'quarter':
        final quarterStart = ((now.month - 1) ~/ 3) * 3 + 1;
        startDate = DateTime(now.year, quarterStart, 1);
        break;
      case 'year':
        startDate = DateTime(now.year, 1, 1);
        break;
      case 'month':
      default:
        startDate = DateTime(now.year, now.month, 1);
    }

    return {
      'start': startDate.toIso8601String().split('T')[0],
      'end': now.toIso8601String().split('T')[0],
    };
  }

  Map<String, dynamic> _mapa(dynamic valor) {
    if (valor is Map<String, dynamic>) return valor;
    if (valor is Map) return Map<String, dynamic>.from(valor);
    return const {};
  }

  List<Map<String, dynamic>> _lista(dynamic valor) {
    if (valor is List) {
      return valor
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(growable: false);
    }
    return const [];
  }

  num _num(dynamic valor) {
    if (valor is num) return valor;
    return num.tryParse('${valor ?? ''}') ?? 0;
  }
}
