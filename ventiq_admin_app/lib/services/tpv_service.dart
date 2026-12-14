import 'package:supabase_flutter/supabase_flutter.dart';
import 'user_preferences_service.dart';

class TpvService {
  static final SupabaseClient _supabase = Supabase.instance.client;

  // ==================== GESTIÓN DE TPVs ====================

  /// Obtiene todos los TPVs de la tienda del usuario
  static Future<List<Map<String, dynamic>>> getTpvsByStore() async {
    try {
      final userPrefs = UserPreferencesService();
      final storeId = await userPrefs.getIdTienda(); // ✅
      if (storeId == null) {
        throw Exception('No se pudo obtener el ID de la tienda del usuario');
      }

      final response = await _supabase
          .from('app_dat_tpv')
          .select('''
      *,
      almacen:app_dat_almacen(
        id,
        denominacion
      ),
      vendedor:app_dat_vendedor(
        id,
        uuid,
        id_trabajador,
        trabajador:app_dat_trabajadores(
          nombres,
          apellidos,
          uuid,
          id_tienda,
          user_mail
        )
      )
    ''')
          .eq('id_tienda', storeId)
          .order('denominacion');

      print('📱 TPVs obtenidos: ${response.length}');
      return List<Map<String, dynamic>>.from(response);
    } catch (e) {
      print('❌ Error obteniendo TPVs: $e');
      return [];
    }
  }

  /// Obtiene TPVs por ID de tienda (para filtros con StoreSelectorService)
  static Future<List<Map<String, dynamic>>> getTpvsByStoreId(
    int storeId,
  ) async {
    try {
      final response = await _supabase
          .from('app_dat_tpv')
          .select('id, denominacion')
          .eq('id_tienda', storeId)
          .order('denominacion');

      return List<Map<String, dynamic>>.from(response);
    } catch (e) {
      print('❌ Error obteniendo TPVs por tienda: $e');
      return [];
    }
  }

  /// Crea un nuevo TPV
  static Future<bool> createTpv({
    required String denominacion,
    required int idAlmacen,
  }) async {
    try {
      final userPrefs = UserPreferencesService();
      final storeId = await userPrefs.getIdTienda(); // ✅
      if (storeId == null) {
        throw Exception('No se pudo obtener el ID de la tienda del usuario');
      }

      final tpvData = {
        'denominacion': denominacion,
        'id_tienda': storeId,
        'id_almacen': idAlmacen,
      };

      await _supabase.from('app_dat_tpv').insert(tpvData);
      print('✅ TPV creado exitosamente: $denominacion');
      return true;
    } catch (e) {
      print('❌ Error creando TPV: $e');
      return false;
    }
  }

  /// Actualiza un TPV existente.
  ///
  /// `app_dat_tpv` solo tiene `denominacion` como campo editable por esta vía:
  /// no existen `descripcion`, `id_vendedor`, `ubicacion`, `es_activo` ni
  /// `updated_at`. El vendedor se asigna en `app_dat_vendedor` y el servicentro
  /// tiene su propia pantalla.
  static Future<bool> updateTpv({
    required int id,
    required String denominacion,
  }) async {
    try {
      final userPrefs = UserPreferencesService();
      final storeId = await userPrefs.getIdTienda();
      if (storeId == null) {
        throw Exception('No se pudo obtener el ID de la tienda del usuario');
      }

      await _supabase
          .from('app_dat_tpv')
          .update({'denominacion': denominacion})
          .eq('id', id)
          .eq('id_tienda', storeId);

      print('✅ TPV actualizado exitosamente: ID $id');
      return true;
    } catch (e) {
      print('❌ Error actualizando TPV: $e');
      return false;
    }
  }

  /// Elimina un TPV.
  ///
  /// `app_dat_tpv` **no** tiene borrado lógico: no existen `es_activo` ni
  /// `deleted_at`, así que se borra la fila. El bloqueo pasa a ser «tiene una
  /// lista de precios asignada» (`app_dat_lista_precio_tpv`), que hay que
  /// desasignar antes desde Listas de precios.
  static Future<bool> deleteTpv(int id) async {
    try {
      final userPrefs = UserPreferencesService();
      final storeId = await userPrefs.getIdTienda();
      if (storeId == null) {
        throw Exception('No se pudo obtener el ID de la tienda del usuario');
      }

      final validacion = await validateTpvDeletion(id);
      if (validacion['can_delete'] != true) {
        print('⚠️ No se puede eliminar el TPV $id: ${validacion['reasons']}');
        return false;
      }

      await _supabase
          .from('app_dat_tpv')
          .delete()
          .eq('id', id)
          .eq('id_tienda', storeId);

      print('✅ TPV eliminado exitosamente: ID $id');
      return true;
    } catch (e) {
      print('❌ Error eliminando TPV: $e');
      return false;
    }
  }

  /// Obtiene TPV por ID
  static Future<Map<String, dynamic>?> getTpvById(int id) async {
    try {
      final userPrefs = UserPreferencesService();
      final storeId = await userPrefs.getIdTienda(); // ✅
      if (storeId == null) {
        throw Exception('No se pudo obtener el ID de la tienda del usuario');
      }

      final response =
          await _supabase
              .from('app_dat_tpv')
              .select('''
      *,
      vendedor:app_dat_vendedor(
        id,
        trabajador:app_dat_trabajadores(
          nombres,
          apellidos,
          user_mail
        )
      )
    ''')
              .eq('id', id)
              .eq('id_tienda', storeId)
              .single();

      return response;
    } catch (e) {
      print('❌ Error obteniendo TPV por ID: $e');
      return null;
    }
  }

  /// Obtiene estadísticas de un TPV específico.
  ///
  /// En lugar de los precios del módulo viejo de precios por TPV (retirado),
  /// informa de la lista de precios asignada y de cuántos productos tiene.
  static Future<Map<String, dynamic>> getTpvStatistics(int tpvId) async {
    try {
      final userPrefs = UserPreferencesService();
      final storeId = await userPrefs.getIdTienda();
      if (storeId == null) {
        throw Exception('No se pudo obtener el ID de la tienda del usuario');
      }

      final asignacion =
          await _supabase
              .from('app_dat_lista_precio_tpv')
              .select('id_lista')
              .eq('id_tpv', tpvId)
              .maybeSingle();

      final idLista = asignacion?['id_lista'];
      var productos = 0;
      String? nombreLista;
      if (idLista is num) {
        final lista =
            await _supabase
                .from('app_dat_lista_precio')
                .select('nombre')
                .eq('id', idLista.toInt())
                .maybeSingle();
        nombreLista = lista?['nombre']?.toString();
        final items = await _supabase
            .from('app_dat_lista_precio_producto')
            .select('id_producto')
            .eq('id_lista', idLista.toInt())
            .count(CountOption.exact);
        productos = items.count ?? 0;
      }

      // Obtener última venta
      final lastSale =
          await _supabase
              .from('app_dat_operacion_venta')
              .select('created_at')
              .eq('id_tpv', tpvId)
              .order('created_at', ascending: false)
              .limit(1)
              .maybeSingle();

      return {
        'tpv_id': tpvId,
        'tiene_lista': idLista != null,
        'lista_nombre': nombreLista,
        'productos_lista': productos,
        'last_sale': lastSale?['created_at'],
        'last_updated': DateTime.now().toIso8601String(),
      };
    } catch (e) {
      print('❌ Error obteniendo estadísticas del TPV: $e');
      // Un error no puede parecer «sin lista»: se devuelve el motivo.
      return {'tpv_id': tpvId, 'error': e.toString()};
    }
  }

  /// Valida si se puede eliminar un TPV.
  ///
  /// El bloqueo es tener una **lista de precios asignada** (el módulo de
  /// precios por TPV viejo ya no existe) o ventas recientes.
  static Future<Map<String, dynamic>> validateTpvDeletion(int tpvId) async {
    try {
      final userPrefs = UserPreferencesService();
      final storeId = await userPrefs.getIdTienda();
      if (storeId == null) {
        throw Exception('No se pudo obtener el ID de la tienda del usuario');
      }

      final asignacion =
          await _supabase
              .from('app_dat_lista_precio_tpv')
              .select('id_lista')
              .eq('id_tpv', tpvId)
              .maybeSingle();
      final tieneLista = asignacion != null;

      // Verificar ventas recientes (últimos 30 días)
      final thirtyDaysAgo = DateTime.now().subtract(const Duration(days: 30));
      final recentSales =
          await _supabase
              .from('app_dat_operacion_venta')
              .select('id')
              .eq('id_tpv', tpvId)
              .gte('created_at', thirtyDaysAgo.toIso8601String())
              .count(CountOption.exact);
      final ventasRecientes = recentSales.count ?? 0;

      final canDelete = !tieneLista && ventasRecientes == 0;

      return {
        'can_delete': canDelete,
        'tiene_lista': tieneLista,
        'recent_sales': ventasRecientes,
        'reasons':
            canDelete
                ? <String>[]
                : <String>[
                  if (tieneLista)
                    'Tiene una lista de precios asignada: desasígnala en '
                        'Listas de precios antes de eliminarlo',
                  if (ventasRecientes > 0)
                    'Tiene ventas recientes (últimos 30 días)',
                ],
      };
    } catch (e) {
      print('❌ Error validando eliminación de TPV: $e');
      return {'can_delete': false, 'error': e.toString()};
    }
  }

  /// Busca TPVs por término
  static Future<List<Map<String, dynamic>>> searchTpvs(
    String searchTerm,
  ) async {
    try {
      final userPrefs = UserPreferencesService();
      final storeId = await userPrefs.getIdTienda(); // ✅
      if (storeId == null) {
        throw Exception('No se pudo obtener el ID de la tienda del usuario');
      }

      final response = await _supabase
          .from('app_dat_tpv')
          .select('''
      *,
      vendedor:app_dat_vendedor(
        id,
        trabajador:app_dat_trabajadores(
          nombres,
          apellidos,
          user_mail
        )
      )
    ''')
          .eq('id_tienda', storeId)
          .or('denominacion.ilike.%$searchTerm%,ubicacion.ilike.%$searchTerm%')
          .order('denominacion');

      return List<Map<String, dynamic>>.from(response);
    } catch (e) {
      print('❌ Error buscando TPVs: $e');
      return [];
    }
  }

  /// Obtiene TPVs con sus estadísticas
  static Future<List<Map<String, dynamic>>> getTpvsWithStats() async {
    try {
      final tpvs = await getTpvsByStore();
      final tpvsWithStats = <Map<String, dynamic>>[];

      for (final tpv in tpvs) {
        final stats = await getTpvStatistics(tpv['id']);
        tpvsWithStats.add({...tpv, 'statistics': stats});
      }

      return tpvsWithStats;
    } catch (e) {
      print('❌ Error obteniendo TPVs con estadísticas: $e');
      return [];
    }
  }

  /// Obtiene los almacenes disponibles de la tienda
  static Future<List<Map<String, dynamic>>> getAlmacenesByStore() async {
    try {
      final userPrefs = UserPreferencesService();
      final storeId = await userPrefs.getIdTienda();
      if (storeId == null) {
        throw Exception('No se pudo obtener el ID de la tienda del usuario');
      }

      final response = await _supabase
          .from('app_dat_almacen')
          .select('id, denominacion')
          .eq('id_tienda', storeId)
          .order('denominacion');

      return List<Map<String, dynamic>>.from(response);
    } catch (e) {
      print('❌ Error obteniendo almacenes: $e');
      return [];
    }
  }

  // Agregar al TpvService
  static Future<List<Map<String, dynamic>>> getTpvsDisponibles() async {
    try {
      final userPrefs = UserPreferencesService();
      final storeId = await userPrefs.getIdTienda();
      if (storeId == null) {
        throw Exception('No se pudo obtener el ID de la tienda del usuario');
      }

      // `app_dat_tpv` no tiene `es_activo`, `deleted_at` ni `descripcion`: se
      // listan todos los TPV de la tienda.
      final allTpvs = await _supabase
          .from('app_dat_tpv')
          .select('id, denominacion')
          .eq('id_tienda', storeId);

      // Obtener TPVs que ya tienen vendedor asignado
      final tpvsConVendedor = await _supabase
          .from('app_dat_vendedor')
          .select('id_tpv')
          .not('id_tpv', 'is', null);

      final tpvsOcupados =
          tpvsConVendedor
              .map((v) => v['id_tpv'])
              .where((id) => id != null)
              .toSet();

      // Filtrar TPVs disponibles (sin vendedor asignado)
      final tpvsDisponibles =
          allTpvs.where((tpv) => !tpvsOcupados.contains(tpv['id'])).toList();

      return tpvsDisponibles;
    } catch (e) {
      print('❌ Error obteniendo TPVs disponibles: $e');
      return [];
    }
  }
}
