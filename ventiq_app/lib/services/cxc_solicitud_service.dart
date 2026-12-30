import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/payment_method.dart';
import 'user_preferences_service.dart';

/// Configuración CxC del TPV y ciclo de la solicitud.
class CxcClienteElegido {
  final int id;
  final String nombre;
  final String? telefono;
  const CxcClienteElegido({
    required this.id,
    required this.nombre,
    this.telefono,
  });
}

class CxcSolicitudService {
  static const _prefsKey = 'cxc_tpv_config';
  static const _clientesKey = 'cxc_clientes_tienda';
  static String? pendingNombreOffline;
  static String? pendingHashOffline;
  static CxcClienteElegido? pendingCliente;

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
    await syncClientes();
  }

  static Future<void> syncClientes() async {
    final idTienda = await UserPreferencesService().getIdTienda();
    if (idTienda == null) return;
    final clientes = await _descargarClientes(idTienda);
    await _guardarClientes(clientes);
  }

  static Future<List<Map<String, dynamic>>> clientesCache() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString(_clientesKey);
    if (raw == null || raw.isEmpty) return const [];
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    return [
      for (final item in decoded)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  static Future<List<Map<String, dynamic>>> clientesParaSelector() async {
    final prefs = UserPreferencesService();
    if (await prefs.shouldUseLocalData() ||
        await prefs.shouldStayFullyOffline() ||
        await prefs.isOfflineModeEnabled()) {
      return clientesCache();
    }
    try {
      await syncClientes();
    } catch (_) {}
    return clientesCache();
  }

  static Map<String, dynamic>? clienteEnCache(
    List<Map<String, dynamic>> clientes,
    int id,
  ) {
    for (final cliente in clientes) {
      if (_asInt(cliente['id']) == id) return cliente;
    }
    return null;
  }

  static Future<List<Map<String, dynamic>>> _descargarClientes(
    int idTienda,
  ) async {
    try {
      final response = await Supabase.instance.client.rpc(
        'fn_cxc_listar_clientes_tpv',
        params: {'p_id_tienda': idTienda},
      );
      if (response is! List) {
        throw Exception('No se pudo leer el padrón de clientes CxC.');
      }
      return [
        for (final item in response)
          if (item is Map) Map<String, dynamic>.from(item),
      ];
    } catch (e) {
      if (!_rpcNoDisponible(e)) rethrow;
    }
    final response = await Supabase.instance.client
        .from('app_dat_cliente_cxc')
        .select('id, codigo_cliente, nombre_completo, telefono, bloqueado_cxc')
        .eq('id_tienda', idTienda)
        .order('nombre_completo');
    return [
      for (final item in response as List)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  static bool _rpcNoDisponible(Object error) {
    final texto = error.toString();
    return texto.contains('PGRST202') || texto.contains('42883');
  }

  static Future<void> upsertClienteCache(Map<String, dynamic> cliente) async {
    final clientes = await clientesCache();
    final id = _asInt(cliente['id']);
    if (id == null) return;
    final actualizados = [
      for (final item in clientes)
        if (_asInt(item['id']) != id) item,
      cliente,
    ];
    await _guardarClientes(actualizados);
  }

  static Future<void> _guardarClientes(
    List<Map<String, dynamic>> clientes,
  ) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_clientesKey, jsonEncode(clientes));
  }

  static int? _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '');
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

  static bool ordenTieneCxc({
    String? versionMonetaria,
    Iterable<PaymentMethod?> methods = const [],
    List<dynamic>? pagos,
    String? paymentMethod,
  }) {
    if (ordenEsCxc(methods)) return true;
    if (pagos != null &&
        pagos.whereType<Map>().any(
          (p) => p['id_medio_pago'] == PaymentMethod.pagoPendienteId,
        )) {
      return true;
    }
    return (paymentMethod ?? '').toLowerCase().contains('cuenta por cobrar');
  }

  static Future<Map<String, dynamic>> crearTrasVentaOnline({
    required int idOperacion,
    int? idClienteCxc,
  }) async {
    final prefs = UserPreferencesService();
    final idTienda = await prefs.getIdTienda();
    final idTpv = await prefs.getIdTpv();
    if (idTienda == null || idTpv == null) {
      throw Exception(
        'No se encontró la tienda o el TPV para crear la solicitud de CxC.',
      );
    }
    var idCliente = idClienteCxc ?? pendingCliente?.id;
    if (idCliente == null) {
      throw Exception(
        'Elige un cliente de cuentas por cobrar o créalo como cliente CxC.',
      );
    }
    try {
      await syncClientes();
    } catch (_) {}
    final cache = await clientesCache();
    final local = clienteEnCache(cache, idCliente);
    if (local == null) {
      throw Exception(
        'Ese cliente no está en el padrón de cuentas por cobrar.',
      );
    }
    if (local['bloqueado_cxc'] == true) {
      throw Exception('Este cliente CxC está bloqueado.');
    }
    return crearOnline(
      idOperacion: idOperacion,
      idClienteCxc: idCliente,
      idTpv: idTpv,
    );
  }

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
    if (response == null) return null;
    if (response is Map) return Map<String, dynamic>.from(response);
    if (response is String && response.trim().isNotEmpty) {
      final decoded = jsonDecode(response);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    }
    return null;
  }

  static String textoEstado(String? estado) {
    switch (estado) {
      case 'aprobada':
        return 'Aprobada';
      case 'denegada':
        return 'Denegada';
      default:
        return 'Esperando confirmación de administración';
    }
  }

  static String mensajeDetalle({
    required bool esCxc,
    Map<String, dynamic>? solicitud,
  }) {
    final estado = solicitud?['estado']?.toString();
    if (estado == 'aprobada') {
      return 'Cuenta por cobrar aprobada.';
    }
    if (estado == 'denegada') {
      return 'Cuenta por cobrar denegada.';
    }
    if (esCxc && solicitud == null) {
      return 'Esta venta es una cuenta por cobrar y todavía no tiene solicitud de aprobación.';
    }
    if (esCxc || estado == 'pendiente') {
      return 'Esta venta es una cuenta por cobrar y está esperando confirmación de administración.';
    }
    return '';
  }
}
