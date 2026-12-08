import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// ============================================================================
///  Recuerdo de "este usuario ya vio el tutorial de Notificación a Clientes".
///
///  El motor de tutoriales de la app (`lib/widgets/tutorial_guiado.dart`) no
///  persiste nada: sólo mantiene el aviso en memoria de la visita. Eso está bien
///  para un formulario que se usa a diario, pero aquí el tutorial explica cómo se
///  vincula un bot de WhatsApp y cómo se difunde: si vuelve a saltar en cada
///  apertura, estorba, y si no se puede repetir, el que lo saltó se queda sin
///  saberlo nunca.
///
///  La clave se guarda POR USUARIO Y POR TIENDA. Dos motivos:
///    · por tienda, porque una cuenta multi-tienda tiene un bot distinto en cada
///      una y el tutorial tiene que volver a salir la primera vez en la nueva;
///    · por usuario, porque el dueño no debería "gastar" el tutorial del gerente.
///
///  Se guarda en SharedPreferences (local, síncrono de leer) igual que hace
///  `WidgetConfigStore` con su tutorial: no merece una tabla ni una escritura
///  remota, y así funciona sin conexión.
/// ============================================================================
class WapiTutorialStore {
  /// Versión en la clave: si algún día cambian los pasos, subir a `v2` hace que
  /// el tutorial vuelva a salir una vez en todas las tiendas.
  static const String _prefijo = 'vq_wapi_tutorial_v1';

  final SharedPreferences _prefs;
  final String _usuario;
  final int idTienda;

  WapiTutorialStore._(this._prefs, this._usuario, this.idTienda);

  /// Clave real en SharedPreferences. Expuesta para los tests y para poder
  /// borrarla a mano desde soporte.
  String get clave => '${_prefijo}_${_usuario}_$idTienda';

  /// Crea el store para una tienda. [usuario] sólo se pasa en tests; en la app
  /// se resuelve del usuario autenticado y, si no hay, se usa `anonimo` para no
  /// perder el tutorial en un arranque raro.
  static Future<WapiTutorialStore> paraTienda(
    int idTienda, {
    String? usuario,
    SharedPreferences? prefs,
  }) async {
    final p = prefs ?? await SharedPreferences.getInstance();
    return WapiTutorialStore._(p, usuario ?? _usuarioActual(), idTienda);
  }

  static String _usuarioActual() {
    try {
      final id = Supabase.instance.client.auth.currentUser?.id;
      if (id != null && id.isNotEmpty) return id;
    } catch (_) {
      // Sin Supabase inicializado (tests, arranque temprano): no es un error.
    }
    return 'anonimo';
  }

  /// ¿Ya vio el recorrido completo o lo saltó?
  bool get yaVisto => _prefs.getBool(clave) ?? false;

  Future<void> marcarVisto() => _prefs.setBool(clave, true);

  /// Para el botón "Ver tutorial de nuevo". No borra nada más.
  Future<void> reiniciar() => _prefs.remove(clave);
}
