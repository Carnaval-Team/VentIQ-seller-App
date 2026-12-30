import 'package:supabase_flutter/supabase_flutter.dart';

import 'user_preferences_service.dart';

/// Categorías (subcategorías) de gasto disponibles para el TPV.
///
/// Se descargan en la sincronización y se guardan en `offline_data` bajo
/// `expense_subcategories`. El egreso puede registrarse sin ellas (queda sin
/// clasificar para la bandeja del Admin); si están, el vendedor elige una y el
/// servidor crea el gasto con las cuatro dimensiones del catálogo.
class ExpenseSubcategoryService {
  static const String cacheKey = 'expense_subcategories';

  final SupabaseClient _supabase = Supabase.instance.client;
  final UserPreferencesService _prefs = UserPreferencesService();

  Future<List<Map<String, dynamic>>> leerCache() async {
    final data = await _prefs.getOfflineData();
    final raw = data?[cacheKey];
    if (raw is! List) return const [];
    final lista = <Map<String, dynamic>>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final normalizado = normalizar(Map<String, dynamic>.from(item));
      if (normalizado['id'] != null) lista.add(normalizado);
    }
    lista.sort((a, b) => _etiqueta(a).compareTo(_etiqueta(b)));
    return lista;
  }

  /// Descarga solo las subcategorías que mueven dinero (`sale_dinero = true`):
  /// un egreso del TPV es una salida real de caja. Incluye las globales y las
  /// propias de la tienda. La RLS de la tienda permite al vendedor del TPV
  /// leer las de su tienda sin abrir las de otras.
  Future<List<Map<String, dynamic>>> descargar(int idTienda) async {
    final response = await _supabase
        .from('app_nom_subcategoria_gasto')
        .select(
          'id, id_categoria_gasto, denominacion, naturaleza, funcion, '
          'relacion_operacion, comportamiento, sale_dinero, aviso, id_tienda, '
          'app_nom_categoria_gasto!inner(id, denominacion)',
        )
        .or('id_tienda.is.null,id_tienda.eq.$idTienda')
        .eq('sale_dinero', true)
        .order('denominacion');

    final lista = <Map<String, dynamic>>[];
    for (final raw in response) {
      final normalizado = normalizar(Map<String, dynamic>.from(raw));
      if (normalizado['id'] != null) lista.add(normalizado);
    }
    lista.sort((a, b) => _etiqueta(a).compareTo(_etiqueta(b)));
    return lista;
  }

  Future<void> guardarCache(List<Map<String, dynamic>> lista) async {
    await _prefs.mergeOfflineData({cacheKey: lista});
  }

  static String etiqueta(Map<String, dynamic> subcategoria) =>
      _etiqueta(subcategoria);

  static String _etiqueta(Map<String, dynamic> s) {
    final cat = (s['categoria'] ?? '').toString().trim();
    final sub = (s['denominacion'] ?? '').toString().trim();
    return cat.isEmpty ? sub : '$cat · $sub';
  }

  /// Normaliza tanto la fila de PostgREST (relación anidada) como una fila ya
  /// guardada en caché (categoría plana). Es pública para las pruebas.
  static Map<String, dynamic> normalizar(Map<String, dynamic> row) {
    final cat = row['app_nom_categoria_gasto'] ?? row['categoria'];
    final categoria = cat is Map
        ? (cat['denominacion'] ?? '').toString()
        : (cat ?? '').toString();
    return {
      'id': row['id'] is num
          ? (row['id'] as num).toInt()
          : int.tryParse('${row['id'] ?? ''}'),
      'id_categoria_gasto': row['id_categoria_gasto'] is num
          ? (row['id_categoria_gasto'] as num).toInt()
          : int.tryParse('${row['id_categoria_gasto'] ?? ''}'),
      'denominacion': (row['denominacion'] ?? '').toString(),
      'categoria': categoria,
      'naturaleza': row['naturaleza']?.toString(),
      'funcion': row['funcion']?.toString(),
      'relacion_operacion': row['relacion_operacion']?.toString(),
      'comportamiento': row['comportamiento']?.toString(),
      'sale_dinero': row['sale_dinero'] == true,
      'aviso': row['aviso']?.toString(),
    };
  }
}
