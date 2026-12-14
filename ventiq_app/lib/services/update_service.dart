import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class UpdateService {
  static final _supabase = Supabase.instance.client;

  /// Obtener información de la versión actual desde changelog.json
  static Future<Map<String, dynamic>> getCurrentVersionInfo() async {
    try {
      final String response = await rootBundle.loadString('assets/changelog.json');
      final Map<String, dynamic> data = json.decode(response);

      return {
        'app_name': data['app_name'] ?? 'ventiq_app',
        'current_version': data['current_version'] ?? '1.0.0',
        'build': data['build'] ?? 1,
      };
    } catch (e) {
      print('❌ Error leyendo changelog.json: $e');
      // Valores por defecto en caso de error
      return {
        'app_name': 'ventiq_app',
        'current_version': '1.0.0',
        'build': 1,
      };
    }
  }

  /// Consulta `fn_check_update` y **propaga el error** si no se pudo preguntar.
  ///
  /// El guardián de actualización obligatoria (`MandatoryUpdateGate`) necesita
  /// distinguir «sin red / sin veredicto» de «el servidor dice que estás al
  /// día». Silenciar el fallo (como hacía la variante anterior,
  /// `checkForUpdates`) hacía ambos casos indistinguibles y dejaba pasar a un
  /// dispositivo que debía actualizar (U6). Aquí no se inventa ningún
  /// veredicto: si la RPC falla, se lanza.
  static Future<Map<String, dynamic>> consultarVersionRemota() async {
    // Obtener información de la versión actual
    final currentInfo = await getCurrentVersionInfo();
    final String appName = currentInfo['app_name'] as String;
    final String currentVersion = currentInfo['current_version'] as String;
    final int currentBuild = currentInfo['build'] as int;

    // Llamar a la función RPC para verificar actualizaciones
    final response = await _supabase.rpc('fn_check_update', params: {
      'p_app_name': appName,
      'p_version_actual': currentVersion,
      'p_build_actual': currentBuild,
    });

    if (response == null) {
      throw Exception('fn_check_update devolvió una respuesta vacía');
    }

    final Map<String, dynamic> updateInfo = response is Map
        ? Map<String, dynamic>.from(response)
        : (throw Exception('fn_check_update devolvió un tipo inesperado'));

    // Agregar información de la versión actual
    updateInfo['current_version'] = currentVersion;
    updateInfo['current_build'] = currentBuild;
    updateInfo['app_name'] = appName;

    return updateInfo;
  }

  /// URL de descarga de la aplicación.
  ///
  /// Es el respaldo cuando la fila publicada no trae `url_descarga` en
  /// `fn_check_update`.
  static const String downloadUrl =
      'https://vsieeihstajlrdvpuooh.supabase.co/storage/v1/object/public/apk/inventtia%20caja.apk';
}
