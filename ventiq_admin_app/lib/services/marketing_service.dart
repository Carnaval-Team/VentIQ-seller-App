import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/store_selector_service.dart';

class MarketingService {
  final SupabaseClient _supabase = Supabase.instance.client;
  final StoreSelectorService _storeSelectorService = StoreSelectorService();

  // =====================================================
  // DASHBOARD FUNCTIONS
  // =====================================================

  /// Obtiene resumen general de marketing
  /// Tienda obligatoria: sin tienda no se consulta. Antes se caía a la tienda 1,
  /// que podía leer o escribir datos de otro comercio sin avisar.
  Future<int> _requireStoreId(int? storeId) async {
    final selected = storeId ?? await _storeSelectorService.resolveSelectedStoreId();
    if (selected == null) {
      throw StateError('No hay tienda seleccionada');
    }
    return selected;
  }

  Future<Map<String, dynamic>> getDashboardSummary({int? storeId}) async {
    final selectedStoreId = await _requireStoreId(storeId);

    print('📊 Obteniendo resumen de marketing para tienda: $selectedStoreId');

    final response = await _supabase.rpc(
      'fn_marketing_dashboard_resumen',
      params: {'p_id_tienda': selectedStoreId},
    );

    // Sin datos = mapa vacío; el error se propaga para que la pantalla lo muestre.
    return response is Map<String, dynamic> ? response : <String, dynamic>{};
  }

  /// Obtiene métricas de rendimiento
  Future<Map<String, dynamic>> getPerformanceMetrics({
    int? storeId,
    DateTime? fechaDesde,
    DateTime? fechaHasta,
  }) async {
    final selectedStoreId = await _requireStoreId(storeId);

    print('📈 Obteniendo métricas de rendimiento para tienda: $selectedStoreId');

    final response = await _supabase.rpc(
      'fn_marketing_metricas_rendimiento',
      params: {
        'p_id_tienda': selectedStoreId,
        'p_fecha_desde': fechaDesde?.toIso8601String().split('T')[0],
        'p_fecha_hasta': fechaHasta?.toIso8601String().split('T')[0],
      },
    );

    return response is Map<String, dynamic> ? response : <String, dynamic>{};
  }

  // =====================================================
  // CAMPAIGNS FUNCTIONS
  // =====================================================

  /// Lista campañas con paginación
  Future<List<Map<String, dynamic>>> listCampaigns({
    int? storeId,
    int limit = 50,
    int offset = 0,
  }) async {
    try {
      final selectedStoreId = await _requireStoreId(storeId);

      print('📋 Listando campañas para tienda: $selectedStoreId');

      final response = await _supabase.rpc(
        'fn_listar_campanas',
        params: {
          'p_id_tienda': selectedStoreId,
          'p_limite': limit,
          'p_offset': offset,
        },
      );

      print('✅ Respuesta campañas: $response');
      return List<Map<String, dynamic>>.from(response ?? []);
    } catch (e) {
      print('❌ Error listando campañas: $e');
      return [];
    }
  }

  /// Crea una nueva campaña
  Future<int> createCampaign({
    required int storeId,
    required String nombre,
    required String descripcion,
    required int idTipoCampana,
    required DateTime fechaInicio,
    DateTime? fechaFin,
    double? presupuesto,
  }) async {
    try {
      print('📝 Creando campaña: $nombre');

      final response = await _supabase.rpc(
        'fn_insertar_campana',
        params: {
          'p_id_tienda': storeId,
          'p_nombre': nombre,
          'p_descripcion': descripcion,
          'p_id_tipo_campana': idTipoCampana,
          'p_fecha_inicio': fechaInicio.toIso8601String().split('T')[0],
          'p_fecha_fin': fechaFin?.toIso8601String().split('T')[0],
          'p_presupuesto': presupuesto,
        },
      );

      print('✅ Campaña creada con ID: $response');
      return response as int;
    } catch (e) {
      print('❌ Error creando campaña: $e');
      rethrow;
    }
  }

  /// Actualiza una campaña existente
  Future<bool> updateCampaign({
    required int id,
    required String nombre,
    required String descripcion,
    required int idTipoCampana,
    required DateTime fechaInicio,
    DateTime? fechaFin,
    double? presupuesto,
    int? estado,
  }) async {
    try {
      print('📝 Actualizando campaña: $id');

      final response = await _supabase.rpc(
        'fn_actualizar_campana',
        params: {
          'p_id': id,
          'p_nombre': nombre,
          'p_descripcion': descripcion,
          'p_id_tipo_campana': idTipoCampana,
          'p_fecha_inicio': fechaInicio.toIso8601String().split('T')[0],
          'p_fecha_fin': fechaFin?.toIso8601String().split('T')[0],
          'p_presupuesto': presupuesto,
          'p_estado': estado,
        },
      );

      print('✅ Campaña actualizada: $response');
      return response as bool;
    } catch (e) {
      print('❌ Error actualizando campaña: $e');
      rethrow;
    }
  }

  /// Elimina una campaña
  Future<bool> deleteCampaign(int id) async {
    try {
      print('🗑️ Eliminando campaña: $id');

      final response = await _supabase.rpc(
        'fn_eliminar_campana',
        params: {'p_id': id},
      );

      print('✅ Campaña eliminada: $response');
      return response as bool;
    } catch (e) {
      print('❌ Error eliminando campaña: $e');
      rethrow;
    }
  }

  // =====================================================
  // COMMUNICATIONS FUNCTIONS
  // =====================================================

  /// Lista comunicaciones
  Future<List<Map<String, dynamic>>> listCommunications({int? storeId}) async {
    try {
      final selectedStoreId = await _requireStoreId(storeId);

      print('📧 Listando comunicaciones para tienda: $selectedStoreId');

      final response = await _supabase.rpc(
        'fn_listar_comunicaciones',
        params: {'p_id_tienda': selectedStoreId},
      );

      print('✅ Respuesta comunicaciones: $response');
      return List<Map<String, dynamic>>.from(response ?? []);
    } catch (e) {
      print('❌ Error listando comunicaciones: $e');
      return [];
    }
  }

  /// Crea una nueva comunicación
  Future<int> createCommunication({
    required int storeId,
    required String asunto,
    required String contenido,
    int idTipoCampana = 1,
    int? idCampana,
    int? idSegmento,
    DateTime? fechaProgramada,
  }) async {
    try {
      print('📧 Creando comunicación: $asunto');

      final response = await _supabase.rpc(
        'fn_insertar_comunicacion',
        params: {
          'p_id_tienda': storeId,
          'p_asunto': asunto,
          'p_contenido': contenido,
          'p_id_tipo_campana': idTipoCampana,
          'p_id_campana': idCampana,
          'p_id_segmento': idSegmento,
          'p_fecha_programada': fechaProgramada?.toIso8601String(),
        },
      );

      print('✅ Comunicación creada con ID: $response');
      return response as int;
    } catch (e) {
      print('❌ Error creando comunicación: $e');
      rethrow;
    }
  }

  /// Actualiza una comunicación
  Future<bool> updateCommunication({
    required int id,
    required String asunto,
    required String contenido,
    DateTime? fechaProgramada,
    int? estado,
  }) async {
    try {
      print('📧 Actualizando comunicación: $id');

      final response = await _supabase.rpc(
        'fn_actualizar_comunicacion',
        params: {
          'p_id': id,
          'p_asunto': asunto,
          'p_contenido': contenido,
          'p_fecha_programada': fechaProgramada?.toIso8601String(),
          'p_estado': estado,
        },
      );

      print('✅ Comunicación actualizada: $response');
      return response as bool;
    } catch (e) {
      print('❌ Error actualizando comunicación: $e');
      rethrow;
    }
  }

  // =====================================================
  // SEGMENTS FUNCTIONS
  // =====================================================

  /// Lista segmentos de clientes
  Future<List<Map<String, dynamic>>> listSegments({int? storeId}) async {
    try {
      final selectedStoreId = await _requireStoreId(storeId);

      print('👥 Listando segmentos para tienda: $selectedStoreId');

      final response = await _supabase.rpc(
        'fn_listar_segmentos',
        params: {'p_id_tienda': selectedStoreId},
      );

      print('✅ Respuesta segmentos: $response');
      return List<Map<String, dynamic>>.from(response ?? []);
    } catch (e) {
      print('❌ Error listando segmentos: $e');
      return [];
    }
  }

  /// Crea un nuevo segmento
  Future<int> createSegment({
    required int storeId,
    required String nombre,
    required String descripcion,
    Map<String, dynamic> criterios = const {},
  }) async {
    try {
      print('👥 Creando segmento: $nombre');

      final response = await _supabase.rpc(
        'fn_insertar_segmento',
        params: {
          'p_id_tienda': storeId,
          'p_nombre': nombre,
          'p_descripcion': descripcion,
          'p_criterios': criterios,
        },
      );

      print('✅ Segmento creado con ID: $response');
      return response as int;
    } catch (e) {
      print('❌ Error creando segmento: $e');
      rethrow;
    }
  }

  /// Actualiza un segmento
  Future<bool> updateSegment({
    required int id,
    required String nombre,
    required String descripcion,
    Map<String, dynamic>? criterios,
  }) async {
    try {
      print('👥 Actualizando segmento: $id');

      final response = await _supabase.rpc(
        'fn_actualizar_segmento',
        params: {
          'p_id': id,
          'p_nombre': nombre,
          'p_descripcion': descripcion,
          'p_criterios': criterios,
        },
      );

      print('✅ Segmento actualizado: $response');
      return response as bool;
    } catch (e) {
      print('❌ Error actualizando segmento: $e');
      rethrow;
    }
  }

  /// Elimina un segmento
  Future<bool> deleteSegment(int id) async {
    try {
      print('🗑️ Eliminando segmento: $id');

      final response = await _supabase.rpc(
        'fn_eliminar_segmento',
        params: {'p_id': id},
      );

      print('✅ Segmento eliminado: $response');
      return response as bool;
    } catch (e) {
      print('❌ Error eliminando segmento: $e');
      rethrow;
    }
  }

  /// Obtiene clientes de un segmento
  Future<List<Map<String, dynamic>>> getSegmentClients({
    required int segmentId,
    int limit = 100,
  }) async {
    try {
      print('👥 Obteniendo clientes del segmento: $segmentId');

      final response = await _supabase.rpc(
        'fn_clientes_por_segmento',
        params: {
          'p_id_segmento': segmentId,
          'p_limite': limit,
        },
      );

      print('✅ Respuesta clientes segmento: $response');
      return List<Map<String, dynamic>>.from(response ?? []);
    } catch (e) {
      print('❌ Error obteniendo clientes del segmento: $e');
      return [];
    }
  }

  // =====================================================
  // LOYALTY FUNCTIONS (LEGADO)
  // =====================================================
  //
  // ⚠ Esto es el programa de fidelización VIEJO, sobre
  // `public.app_mkt_eventos_fidelizacion`. No es la billetera de puntos: esa
  // vive en el schema `pts` y se administra con `PuntosAdminService`.
  //
  // Se conserva por compatibilidad, pero DOS fuentes de puntos que no se hablan
  // es peor que una: un `registerLoyaltyEvent` aquí no mueve el saldo global ni
  // aparece en `fn_pts_pasivo`. No usar en código nuevo.

  /// Obtiene resumen de fidelización.
  @Deprecated('Legado. La billetera de puntos es PuntosAdminService (schema pts).')
  Future<Map<String, dynamic>> getLoyaltySummary({int? storeId}) async {
    try {
      final selectedStoreId = await _requireStoreId(storeId);

      print('⭐ Obteniendo resumen de fidelización para tienda: $selectedStoreId');

      final response = await _supabase.rpc(
        'fn_fidelizacion_resumen',
        params: {'p_id_tienda': selectedStoreId},
      );

      print('✅ Respuesta fidelización: $response');
      // Antes caía a datos inventados: era imposible distinguir "no hay datos"
      // de "no se pudo consultar".
      return response ?? {};
    } catch (e) {
      print('❌ Error obteniendo resumen fidelización: $e');
      return {};
    }
  }

  /// Lista eventos de fidelización (legado).
  @Deprecated('Legado. La billetera de puntos es PuntosAdminService (schema pts).')
  Future<List<Map<String, dynamic>>> listLoyaltyEvents({
    int? storeId,
    int limit = 50,
  }) async {
    try {
      final selectedStoreId = await _requireStoreId(storeId);

      print('⭐ Listando eventos de fidelización para tienda: $selectedStoreId');

      final response = await _supabase.rpc(
        'fn_listar_eventos_fidelizacion',
        params: {
          'p_id_tienda': selectedStoreId,
          'p_limite': limit,
        },
      );

      print('✅ Respuesta eventos fidelización: $response');
      return List<Map<String, dynamic>>.from(response ?? []);
    } catch (e) {
      print('❌ Error listando eventos fidelización: $e');
      return [];
    }
  }

  /// Registra un evento de fidelización (legado).
  ///
  /// NO acredita puntos en la billetera global. Si escribes aquí, crees un
  /// sistema paralelo de puntos que el cliente no verá.
  @Deprecated('Legado. Acreditar puntos se hace por pts (fn_pts_registrar_reclamo).')
  Future<int> registerLoyaltyEvent({
    required int clientId,
    required int storeId,
    required String tipoEvento,
    int puntosOtorgados = 0,
    String? descripcion,
    int? idOperacion,
  }) async {
    try {
      print('⭐ Registrando evento de fidelización: $tipoEvento');

      final response = await _supabase.rpc(
        'fn_registrar_evento_fidelizacion',
        params: {
          'p_id_cliente': clientId,
          'p_id_tienda': storeId,
          'p_tipo_evento': tipoEvento,
          'p_puntos_otorgados': puntosOtorgados,
          'p_descripcion': descripcion,
          'p_id_operacion': idOperacion,
        },
      );

      print('✅ Evento fidelización registrado con ID: $response');
      return response as int;
    } catch (e) {
      print('❌ Error registrando evento fidelización: $e');
      rethrow;
    }
  }

  // =====================================================
  // ANALYTICS FUNCTIONS
  // =====================================================

  /// Obtiene análisis de promociones
  Future<Map<String, dynamic>> getPromotionAnalysis({
    int? storeId,
    DateTime? fechaDesde,
    DateTime? fechaHasta,
  }) async {
    try {
      final selectedStoreId = await _requireStoreId(storeId);

      print('📊 Obteniendo análisis de promociones para tienda: $selectedStoreId');

      final response = await _supabase.rpc(
        'fn_analisis_promociones',
        params: {
          'p_id_tienda': selectedStoreId,
          'p_fecha_desde': fechaDesde?.toIso8601String().split('T')[0],
          'p_fecha_hasta': fechaHasta?.toIso8601String().split('T')[0],
        },
      );

      print('✅ Respuesta análisis promociones: $response');
      return response is Map<String, dynamic> ? response : <String, dynamic>{};
    } catch (e) {
      print('❌ Error obteniendo análisis promociones: $e');
      rethrow;
    }
  }

  /// Obtiene análisis de clientes
  Future<Map<String, dynamic>> getClientAnalysis({int? storeId}) async {
    try {
      final selectedStoreId = await _requireStoreId(storeId);

      print('👥 Obteniendo análisis de clientes para tienda: $selectedStoreId');

      final response = await _supabase.rpc(
        'fn_analisis_clientes',
        params: {'p_id_tienda': selectedStoreId},
      );

      print('✅ Respuesta análisis clientes: $response');
      return response is Map<String, dynamic> ? response : <String, dynamic>{};
    } catch (e) {
      print('❌ Error obteniendo análisis clientes: $e');
      rethrow;
    }
  }

  // =====================================================
  // UTILITY FUNCTIONS
  // =====================================================

  /// Obtiene tipos de campaña
  Future<List<Map<String, dynamic>>> getCampaignTypes() async {
    try {
      print('📋 Obteniendo tipos de campaña');

      final response = await _supabase.rpc('fn_listar_tipos_campana');

      print('✅ Respuesta tipos campaña: $response');
      return List<Map<String, dynamic>>.from(response ?? []);
    } catch (e) {
      print('❌ Error obteniendo tipos campaña: $e');
      return [];
    }
  }

  /// Obtiene criterios de segmentación
  Future<List<Map<String, dynamic>>> getSegmentationCriteria() async {
    try {
      print('📋 Obteniendo criterios de segmentación');

      final response = await _supabase.rpc('fn_listar_criterios_segmentacion');

      print('✅ Respuesta criterios segmentación: $response');
      return List<Map<String, dynamic>>.from(response ?? []);
    } catch (e) {
      print('❌ Error obteniendo criterios segmentación: $e');
      return [];
    }
  }
}
