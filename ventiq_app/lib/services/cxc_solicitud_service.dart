import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/payment_method.dart';
import 'user_preferences_service.dart';

/// Configuración CxC del TPV y ciclo de la solicitud.
class CxcSolicitudService {
  static const _prefsKey = 'cxc_tpv_config';
  static String? pendingNombreOffline;
  static String? pendingHashOffline;

  static String hashLlave(String llave) =>
      sha256.convert(utf8.encode(llave.trim())).toString();

  static Future<void> syncConfig() async {
    final prefs = UserPreferencesService();
    final idTpv = await prefs.getIdTpv();
    if (idTpv == null) return;
    final response = await Supabase.instance.client.rpc(
      'fn_cxc_tpv_config_leer',
      params: {'p_id_tpv': idTpv},
    );
    if (response is Map) {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_prefsKey, jsonEncode(response));
    }
  }

  static Future<Map<String, dynamic>?> configCache() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString(_prefsKey);
    if (raw == null || raw.isEmpty) return null;
    final decoded = jsonDecode(raw);
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
    return null;
  }

  static Future<bool> tpvPuedeCrear() async {
    final cfg = await configCache();
    return cfg?['puede_crear_solicitud_cxc'] == true;
  }

  static Future<bool> tieneLlave() async {
    final cfg = await configCache();
    final hash = cfg?['llave_maestra_cxc']?.toString() ?? '';
    return hash.isNotEmpty;
  }

  static Future<bool> llaveCoincide(String llave) async {
    final cfg = await configCache();
    final hash = cfg?['llave_maestra_cxc']?.toString() ?? '';
    if (hash.isEmpty) return false;
    return hashLlave(llave) == hash;
  }

  static List<PaymentMethod> conMedioCxc(
    List<PaymentMethod> methods, {
    required bool puedeCrear,
  }) {
    final limpios = methods.where((m) => !m.esPagoPendiente).toList();
    if (puedeCrear) limpios.add(PaymentMethod.pagoPendiente());
    return limpios;
  }

  static bool ordenEsCxc(Iterable<PaymentMethod?> methods) =>
      methods.any((m) => m?.esPagoPendiente ?? false);

  static Future<int> asegurarCliente({
    required int idTienda,
    required String nombre,
    String? telefono,
  }) async {
    final response = await Supabase.instance.client.rpc(
      'fn_cxc_asegurar_cliente',
      params: {
        'p_id_tienda': idTienda,
        'p_nombre': nombre,
        'p_telefono': telefono,
      },
    );
    return (response as num).toInt();
  }

  static Future<Map<String, dynamic>> crearOnline({
    required int idOperacion,
    required int idClienteCxc,
    required int idTpv,
  }) async {
    final response = await Supabase.instance.client.rpc(
      'fn_cxc_solicitud_crear',
      params: {
        'p_id_operacion': idOperacion,
        'p_id_cliente_cxc': idClienteCxc,
        'p_id_tpv': idTpv,
      },
    );
    return Map<String, dynamic>.from(response as Map);
  }

  static Future<Map<String, dynamic>> registrarOffline({
    required int idOperacion,
    required int idClienteCxc,
    required int idTpv,
    required String autorizadoPorNombre,
    required String llaveHash,
  }) async {
    final response = await Supabase.instance.client.rpc(
      'fn_cxc_solicitud_offline',
      params: {
        'p_id_operacion': idOperacion,
        'p_id_cliente_cxc': idClienteCxc,
        'p_id_tpv': idTpv,
        'p_autorizado_por_nombre': autorizadoPorNombre,
        'p_llave_hash': llaveHash,
      },
    );
    return Map<String, dynamic>.from(response as Map);
  }

  static Future<Map<String, dynamic>?> porOperacion(int idOperacion) async {
    final response = await Supabase.instance.client.rpc(
      'fn_cxc_solicitud_por_operacion',
      params: {'p_id_operacion': idOperacion},
    );
    if (response is Map) return Map<String, dynamic>.from(response);
    return null;
  }
}
