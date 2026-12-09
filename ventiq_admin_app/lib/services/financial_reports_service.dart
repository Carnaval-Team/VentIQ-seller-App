import 'package:supabase_flutter/supabase_flutter.dart';

/// Reportes financieros del admin.
///
/// Desde la fase 4 del plan `docs/planes/vistas-mock/PLAN.md` usa las fachadas
/// `fn_fin_*`, que reutilizan las analíticas existentes. Se eliminaron los
/// bloques de datos falsos comentados y las ramas "no disponible" que devolvían
/// estructuras vacías sin decir por qué.
class FinancialReportsService {
  static final FinancialReportsService _instance =
      FinancialReportsService._internal();
  factory FinancialReportsService() => _instance;
  FinancialReportsService._internal();

  final SupabaseClient _supabase = Supabase.instance.client;

  // ==================== RENTABILIDAD ====================

  /// Informe de rentabilidad del periodo (resumen + productos).
  Future<Map<String, dynamic>> generateProfitabilityReport({
    required int storeId,
    required String startDate,
    required String endDate,
  }) async {
    try {
      final response = await _supabase.rpc('fn_fin_reporte_rentabilidad', params: {
        'p_id_tienda': storeId,
        'p_desde': startDate,
        'p_hasta': endDate,
      });
      final mapa = _mapa(response);
      if (mapa.isEmpty) {
        return {
          'disponible': false,
          'motivo': 'Sin movimientos de venta o gasto en el periodo',
        };
      }
      return {'disponible': true, ...mapa};
    } catch (e) {
      print('❌ Error generando informe de rentabilidad: $e');
      return {'disponible': false, 'motivo': '$e'};
    }
  }

  /// Rentabilidad por categoría del periodo.
  Future<List<Map<String, dynamic>>> getCategoryProfitabilityAnalysis({
    required int storeId,
    required String period,
  }) async {
    try {
      final fechas = _rangoDePeriodo(period);
      final response = await _supabase.rpc('fn_fin_rentabilidad_productos', params: {
        'p_id_tienda': storeId,
        'p_desde': fechas['start'],
        'p_hasta': fechas['end'],
        'p_limit': 500,
      });
      final productos = _lista(_mapa(response)['productos']);

      final porCategoria = <String, Map<String, dynamic>>{};
      for (final p in productos) {
        final categoria = (p['categoria'] ?? 'Sin categoría').toString();
        final actual = porCategoria.putIfAbsent(
          categoria,
          () => {
            'categoria': categoria,
            'ganancia': 0.0,
            'ingresos': 0.0,
            'productos': 0,
          },
        );
        actual['ganancia'] = _num(actual['ganancia']) + _num(p['ganancia_cup']);
        actual['ingresos'] =
            _num(actual['ingresos']) + _num(p['precio_venta_cup']);
        actual['productos'] = (actual['productos'] as int) + 1;
      }

      final lista = porCategoria.values.toList()
        ..sort((a, b) => _num(b['ganancia']).compareTo(_num(a['ganancia'])));
      return lista;
    } catch (e) {
      print('❌ Error obteniendo rentabilidad por categoría: $e');
      return [];
    }
  }

  /// Productos con margen bajo (utilidad negativa en la vista de utilidad).
  Future<List<Map<String, dynamic>>> getLowProfitabilityProducts({
    required int storeId,
    double threshold = 10.0,
    int limit = 20,
  }) async {
    try {
      final response = await _supabase.rpc('fn_fin_rentabilidad_productos', params: {
        'p_id_tienda': storeId,
        'p_desde': null,
        'p_hasta': null,
        'p_limit': limit,
      });
      final productos = _lista(_mapa(response)['utilidad_negativa']);
      final conMargen = _lista(_mapa(response)['productos'])
          .where((p) => _num(p['porcentaje_ganancia_cup']) < threshold);
      return [...productos, ...conMargen];
    } catch (e) {
      print('❌ Error obteniendo productos de baja rentabilidad: $e');
      return [];
    }
  }

  // ==================== FLUJO DE EFECTIVO ====================

  /// Flujo de caja en tres bloques: `disponible` y `compromisos` son dato;
  /// `tendencia` es estimación y viaja marcada con `es_estimacion: true`.
  Future<Map<String, dynamic>> generateCashFlowProjections({
    required int storeId,
    int monthsAhead = 6,
    bool includeSeasonality = true,
  }) async {
    try {
      final response = await _supabase.rpc('fn_fin_flujo_caja', params: {
        'p_id_tienda': storeId,
        'p_dias': monthsAhead * 30,
        'p_meses_atras': 3,
      });
      final mapa = _mapa(response);
      if (mapa.isEmpty) {
        return {
          'disponible': false,
          'motivo': 'La tienda no tiene caja ni compromisos registrados',
          'compromisos': <Map<String, dynamic>>[],
        };
      }
      return {'disponible': true, ...mapa};
    } catch (e) {
      print('❌ Error generando flujo de caja: $e');
      return {'disponible': false, 'motivo': '$e', 'compromisos': <Map<String, dynamic>>[]};
    }
  }

  // ==================== COMPARATIVAS ====================

  /// Comparación del periodo actual con el anterior.
  Future<Map<String, dynamic>> generateHistoricalComparison({
    required int storeId,
    required String currentPeriodStart,
    required String currentPeriodEnd,
    String comparisonType = 'previous_period',
  }) async {
    try {
      final response = await _supabase.rpc('fn_fin_tendencias', params: {
        'p_id_tienda': storeId,
        'p_meses': 6,
      });
      final mapa = _mapa(response);
      if (mapa.isEmpty) {
        return {'disponible': false, 'motivo': 'Sin historial en la tienda'};
      }
      return {'disponible': true, ...mapa};
    } catch (e) {
      print('❌ Error generando comparativa histórica: $e');
      return {'disponible': false, 'motivo': '$e'};
    }
  }

  /// Serie de tendencia de la tienda (ventas, gastos, utilidad por mes).
  Future<Map<String, dynamic>> getTrendAnalysis({
    required int storeId,
    required String kpi,
    int monthsBack = 12,
  }) async {
    try {
      final response = await _supabase.rpc('fn_fin_tendencias', params: {
        'p_id_tienda': storeId,
        'p_meses': monthsBack,
      });
      return _mapa(response);
    } catch (e) {
      print('❌ Error obteniendo tendencias: $e');
      return {};
    }
  }

  // ==================== PRESUPUESTO ====================

  /// Crea una línea de presupuesto para un centro o tipo de costo.
  ///
  /// La tabla `app_cont_presupuesto` tiene una fila por (periodo, centro,
  /// tipo), no un JSON de categorías como asumía la versión anterior.
  Future<void> createBudget({
    required int storeId,
    required String period,
    required double monto,
    int? idCentroCosto,
    int? idTipoCosto,
    String moneda = 'CUP',
  }) async {
    final periodo = '${period.trim()}-01'.substring(0, 10);
    await _supabase.from('app_cont_presupuesto').upsert(
      {
        'id_tienda': storeId,
        'periodo': periodo,
        'id_centro_costo': idCentroCosto,
        'id_tipo_costo': idTipoCosto,
        'monto': monto,
        'moneda': moneda,
        'uuid_usuario': _supabase.auth.currentUser?.id,
      },
      onConflict: 'id_tienda,periodo,id_centro_costo,id_tipo_costo',
    );
  }

  /// Presupuesto del periodo frente al gasto real.
  Future<Map<String, dynamic>> getBudgetVarianceAnalysis({
    required int storeId,
    required String period,
  }) async {
    try {
      final response = await _supabase.rpc('fn_fin_presupuesto_vs_real', params: {
        'p_id_tienda': storeId,
        'p_periodo': '${period.trim()}-01',
      });
      final mapa = _mapa(response);
      if (mapa.isEmpty) {
        return {
          'disponible': false,
          'motivo': 'La tienda no tiene presupuesto definido para el periodo',
          'filas': <Map<String, dynamic>>[],
        };
      }
      return {'disponible': true, ...mapa};
    } catch (e) {
      print('❌ Error obteniendo variación presupuestaria: $e');
      return {'disponible': false, 'motivo': '$e', 'filas': <Map<String, dynamic>>[]};
    }
  }

  // ==================== APROBACIONES ====================

  /// Solicita aprobación para un gasto excepcional.
  Future<void> requestExpenseApproval({
    required int storeId,
    required double amount,
    required String categoryId,
    required String description,
    required String justification,
    String? attachments,
  }) async {
    await _supabase.from('app_cont_aprobacion_gastos').insert({
      'id_tienda': storeId,
      'monto': amount,
      'descripcion': description,
      'motivo': justification,
      'estado': 1,
      'solicitado_por': _supabase.auth.currentUser?.id,
    });
  }

  /// Aprobaciones pendientes (estado 1).
  Future<List<Map<String, dynamic>>> getPendingApprovals({
    required int storeId,
  }) async {
    try {
      final response = await _supabase.rpc('fn_fin_listar_aprobaciones', params: {
        'p_id_tienda': storeId,
        'p_estado': 1,
      });
      return _lista(response);
    } catch (e) {
      print('❌ Error obteniendo aprobaciones pendientes: $e');
      return [];
    }
  }

  /// Resuelve una aprobación. `p_estado`: 2 aprobado, 3 rechazado.
  Future<bool> resolveApproval({
    required int approvalId,
    required int estado,
    String? motivo,
  }) async {
    final response = await _supabase.rpc('fn_fin_resolver_aprobacion', params: {
      'p_id_aprobacion': approvalId,
      'p_estado': estado,
      'p_motivo': motivo,
    });
    return response == true;
  }

  // ==================== UTILIDADES ====================

  Map<String, String> _rangoDePeriodo(String period) {
    final ahora = DateTime.now();
    late DateTime inicio;
    switch (period) {
      case 'today':
        inicio = DateTime(ahora.year, ahora.month, ahora.day);
        break;
      case 'week':
        inicio = ahora.subtract(Duration(days: ahora.weekday - 1));
        break;
      case 'quarter':
        inicio = DateTime(ahora.year, ((ahora.month - 1) ~/ 3) * 3 + 1, 1);
        break;
      case 'year':
        inicio = DateTime(ahora.year, 1, 1);
        break;
      case 'month':
      default:
        inicio = DateTime(ahora.year, ahora.month, 1);
    }
    return {
      'start': inicio.toIso8601String().split('T')[0],
      'end': ahora.toIso8601String().split('T')[0],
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