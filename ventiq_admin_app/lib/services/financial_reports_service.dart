import 'package:supabase_flutter/supabase_flutter.dart';

import 'gastos_service.dart';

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
      final response = await _supabase.rpc(
        'fn_fin_reporte_rentabilidad',
        params: {
          'p_id_tienda': storeId,
          'p_desde': startDate,
          'p_hasta': endDate,
        },
      );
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
      final response = await _supabase.rpc(
        'fn_fin_rentabilidad_productos',
        params: {
          'p_id_tienda': storeId,
          'p_desde': fechas['start'],
          'p_hasta': fechas['end'],
          'p_limit': 500,
        },
      );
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
      final response = await _supabase.rpc(
        'fn_fin_rentabilidad_productos',
        params: {
          'p_id_tienda': storeId,
          'p_desde': null,
          'p_hasta': null,
          'p_limit': limit,
        },
      );
      final productos = _lista(_mapa(response)['utilidad_negativa']);
      final conMargen = _lista(
        _mapa(response)['productos'],
      ).where((p) => _num(p['porcentaje_ganancia_cup']) < threshold);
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
      final response = await _supabase.rpc(
        'fn_fin_flujo_caja',
        params: {
          'p_id_tienda': storeId,
          'p_dias': monthsAhead * 30,
          'p_meses_atras': 3,
        },
      );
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
      return {
        'disponible': false,
        'motivo': '$e',
        'compromisos': <Map<String, dynamic>>[],
      };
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
      final response = await _supabase.rpc(
        'fn_fin_tendencias',
        params: {'p_id_tienda': storeId, 'p_meses': 6},
      );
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
      final response = await _supabase.rpc(
        'fn_fin_tendencias',
        params: {'p_id_tienda': storeId, 'p_meses': monthsBack},
      );
      return _mapa(response);
    } catch (e) {
      print('❌ Error obteniendo tendencias: $e');
      return {};
    }
  }

  // ==================== PRESUPUESTO ====================

  /// Crea o edita el presupuesto de una categoría (subcategoría de gasto) en
  /// un mes. `amount == null` elimina la línea. La escritura ocurre en la RPC
  /// `fn_fin_presupuesto_guardar`, que valida el rol y normaliza el periodo.
  Future<Map<String, dynamic>> saveBudgetLine({
    required int storeId,
    required DateTime period,
    required int idSubcategoria,
    required num? amount,
  }) {
    return _ejecutar(() async {
      final response = await _supabase.rpc(
        'fn_fin_presupuesto_guardar',
        params: {
          'p_id_tienda': storeId,
          'p_periodo': _fecha(DateTime(period.year, period.month, 1)),
          'p_id_subcategoria': idSubcategoria,
          'p_monto': amount,
        },
      );
      if (response is! Map) {
        throw const GastosException('Respuesta inválida del servidor');
      }
      return Map<String, dynamic>.from(response);
    });
  }

  /// Copia al mes indicado las líneas de presupuesto del mes anterior que aún
  /// no existan. La operación es atómica y la valida el servidor.
  Future<Map<String, dynamic>> copyBudgetFromPreviousMonth({
    required int storeId,
    required DateTime period,
  }) {
    return _ejecutar(() async {
      final response = await _supabase.rpc(
        'fn_fin_presupuesto_copiar',
        params: {
          'p_id_tienda': storeId,
          'p_periodo': _fecha(DateTime(period.year, period.month, 1)),
        },
      );
      if (response is! Map) {
        throw const GastosException('Respuesta inválida del servidor');
      }
      return Map<String, dynamic>.from(response);
    });
  }

  Future<T> _ejecutar<T>(Future<T> Function() accion) async {
    try {
      return await accion();
    } catch (e) {
      throw errorGastos(e);
    }
  }

  /// Presupuesto del periodo frente al gasto real.
  Future<Map<String, dynamic>> getBudgetVarianceAnalysis({
    required int storeId,
    required String period,
  }) async {
    try {
      final response = await _supabase.rpc(
        'fn_fin_presupuesto_vs_real',
        params: {'p_id_tienda': storeId, 'p_periodo': '${period.trim()}-01'},
      );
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
      return {
        'disponible': false,
        'motivo': '$e',
        'filas': <Map<String, dynamic>>[],
      };
    }
  }

  // ==================== APROBACIONES ====================

  /// Aprobaciones pendientes (estado 1).
  Future<List<Map<String, dynamic>>> getPendingApprovals({
    required int storeId,
  }) async {
    try {
      final response = await _supabase.rpc(
        'fn_fin_listar_aprobaciones',
        params: {'p_id_tienda': storeId, 'p_estado': 1},
      );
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
    final response = await _supabase.rpc(
      'fn_fin_resolver_aprobacion',
      params: {
        'p_id_aprobacion': approvalId,
        'p_estado': estado,
        'p_motivo': motivo,
      },
    );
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

  String _fecha(DateTime fecha) {
    final y = fecha.year.toString().padLeft(4, '0');
    final m = fecha.month.toString().padLeft(2, '0');
    final d = fecha.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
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
