// Guardián único de la actualización obligatoria del TPV.
//
// Plan: tasks/plan_listas_precios_tpv.md §4.5 (D16) · casos §7.4.
//
// Un solo camino comprueba `fn_check_update` y decide si se puede entrar al
// home. Sustituye los tres diálogos duplicados que había en el splash,
// Categorías y Ajustes.
//
// Reglas:
//  · La comprobación corre **antes** de navegar al home: splash, login,
//    auto-login, auto-login offline y vuelta a online (`SmartOfflineManager`).
//  · Obligatoria → pantalla completa sin «Más tarde», que no se cierra con
//    atrás y solo ofrece «Descargar» (`MandatoryUpdateScreen`).
//  · Opcional → se entra; el aviso respeta el intervalo de 3 h.
//  · El veredicto obligatorio se cachea: el dispositivo que supo que debía
//    actualizar sigue bloqueado aunque se quede sin red (G3). Sin red y sin
//    veredicto en caché se entra (G4). «Sin red» y «sin veredicto» son cosas
//    distintas y el modelo las separa.
//  · Este guardián **no** toca la cola de sincronización. `AutoSyncService`
//    es independiente de la navegación, así que las ventas pendientes de antes
//    del bloqueo se siguen subiendo; solo se bloquea la entrada al home.
//
// ── Publicación de la versión obligatoria (SQL; la app NO escribe en la BD) ──
// La versión que debe instalar todo el mundo se publica en
// `public.app_versiones` con `actualizacion_obligatoria = true` y
// `version_minima` igual a esa misma versión, para que `fn_check_update`
// devuelva `hay_actualizacion = true` y `obligatoria = true`:
//
//   insert into public.app_versiones (
//     app_name, version_actual, version_minima, build_number,
//     actualizacion_obligatoria, fecha_lanzamiento, activa
//   ) values (
//     'ventiq_app', '2.9.6', '2.9.6', 859,
//     true, now(), true
//   );
//
// `version_actual`, `version_minima` y `build_number` son solo de ejemplo:
// deben coincidir con el `version:` de `ventiq_app/pubspec.yaml` de la versión
// publicada. `fn_check_update` compara builds (`hay_actualizacion` solo es
// cierto si el `build_number` publicado supera el del dispositivo) y calcula
// `obligatoria = actualizacion_obligatoria OR fn_version_menor(actual,
// version_minima)`. El script con el `TODO` de versión está en
// `sql_updates/listas_precio_tpv/10_publicar_version_obligatoria.sql`.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' show ClientException;
import 'package:shared_preferences/shared_preferences.dart';

import '../screens/mandatory_update_screen.dart';
import '../utils/global_navigator.dart';
import 'update_service.dart';
import 'user_preferences_service.dart';

/// Ruta de la pantalla bloqueante. La registra `main.dart`.
const String mandatoryUpdateRouteName = '/mandatory-update';

/// Veredicto posible de `fn_check_update`.
enum EstadoActualizacion {
  /// No hay veredicto: no hubo respuesta y la caché no dice que haya que
  /// actualizar. La app deja entrar (G4).
  sinVeredicto,

  /// El servidor dice que la versión instalada es la última.
  actualizado,

  /// Hay versión nueva pero se puede seguir trabajando (aviso cada 3 h).
  opcional,

  /// Hay versión nueva y no se puede trabajar hasta instalarla.
  obligatoria,
}

/// Resultado tipado de una evaluación del guardián.
class VeredictoActualizacion {
  const VeredictoActualizacion({
    required this.estado,
    this.desdeCache = false,
    this.sinRed = false,
    this.versionDisponible,
    this.versionActual,
    this.urlDescarga,
    this.detalleError,
  });

  final EstadoActualizacion estado;

  /// El veredicto no viene del servidor en esta pasada, sino de la caché.
  final bool desdeCache;

  /// La consulta no llegó al servidor por falta de red (no confundir con
  /// [sinVeredicto], que puede ocurrir con red y una RPC caída).
  final bool sinRed;

  final String? versionDisponible;
  final String? versionActual;
  final String? urlDescarga;

  /// Motivo del fallo de consulta, para logs y para el detalle de la pantalla.
  final String? detalleError;

  /// ¿Hay que impedir la entrada al home?
  bool get bloquea => estado == EstadoActualizacion.obligatoria;

  /// ¿Falta veredicto? (sin red y sin caché que obligue, o RPC caída).
  bool get sinVeredicto => estado == EstadoActualizacion.sinVeredicto;

  /// ¿Hay versión nueva pero se puede trabajar?
  bool get esOpcional => estado == EstadoActualizacion.opcional;

  /// Argumentos de la ruta `/mandatory-update` (la pantalla no conoce el
  /// modelo del servicio).
  Map<String, dynamic> aArgumentosRuta() => <String, dynamic>{
    'version_actual': versionActual,
    'version_disponible': versionDisponible,
    'url_descarga': urlDescarga,
    'sin_red': sinRed,
    'desde_cache': desdeCache,
    'detalle': detalleError,
  };

  @override
  String toString() =>
      'VeredictoActualizacion(estado: ${estado.name}, '
      'desdeCache: $desdeCache, sinRed: $sinRed, '
      'actual: $versionActual, disponible: $versionDisponible)';
}

/// Consulta remota inyectable (en tests se sustituye por un doble).
typedef ConsultaVersionRemota = Future<Map<String, dynamic>> Function();

/// Guardián único de la actualización obligatoria.
///
/// Se usa siempre la instancia compartida [instance]; en pruebas se construye
/// una propia con `consultaRemota` y `reloj` inyectados.
class MandatoryUpdateGate {
  MandatoryUpdateGate({
    ConsultaVersionRemota? consultaRemota,
    DateTime Function()? reloj,
    UserPreferencesService? preferencias,
  }) : _consultaRemota = consultaRemota ?? UpdateService.consultarVersionRemota,
       _reloj = reloj ?? DateTime.now,
       _prefs = preferencias ?? UserPreferencesService();

  /// Instancia compartida por toda la app.
  static final MandatoryUpdateGate instance = MandatoryUpdateGate();

  /// Clave de la caché del veredicto (SharedPreferences, JSON).
  static const String cacheKey = 'mandatory_update_verdict_v1';

  /// Techo de la consulta: sin esto, un splash con red moribunda se queda
  /// esperando. Un timeout cuenta como fallo de red.
  static const Duration timeoutConsulta = Duration(seconds: 5);

  final ConsultaVersionRemota _consultaRemota;
  final DateTime Function() _reloj;
  final UserPreferencesService _prefs;

  /// Evita apilar dos pantallas de bloqueo seguidas.
  static bool _pantallaBloqueoVisible = false;

  // ===========================================================================
  // Evaluación
  // ===========================================================================

  /// Evalúa el veredicto: primero la red, la caché como respaldo.
  ///
  /// [hayRed] permite saltarse la consulta cuando quien llama ya sabe que no
  /// hay conexión (auto-login offline, full offline). Con `hayRed: false` el
  /// arranque offline no espera ningún timeout; con `null` se intenta la
  /// consulta.
  ///
  /// Un fallo de consulta **no bloquea por sí mismo**: manda la caché. Si la
  /// caché no exige actualizar, el veredicto es [EstadoActualizacion.sinVeredicto]
  /// y se entra (G4). [VeredictoActualizacion.sinRed] solo describe si el fallo
  /// fue de transporte; el estado no cambia por ello.
  Future<VeredictoActualizacion> evaluar({bool? hayRed}) async {
    final cache = await _leerCache();

    if (hayRed == false) {
      return _desdeCache(cache, sinRed: true, motivo: 'sin conexión');
    }

    try {
      final info = await _consultaRemota().timeout(timeoutConsulta);
      return await _aplicarRespuestaRemota(info);
    } catch (e) {
      final sinRed = _pareceFalloDeRed(e);
      print(
        '⚠️ Guardián de actualización: consulta fallida '
        '(${sinRed ? 'sin red' : 'error, no sin red'}) — $e',
      );
      return _desdeCache(cache, sinRed: sinRed, motivo: e.toString());
    }
  }

  /// Sin respuesta del servidor: solo la caché decide (G3/G4).
  VeredictoActualizacion _desdeCache(
    Map<String, dynamic>? cache, {
    required bool sinRed,
    required String motivo,
  }) {
    if (cache != null && cache['obligatoria'] == true) {
      return VeredictoActualizacion(
        estado: EstadoActualizacion.obligatoria,
        desdeCache: true,
        sinRed: sinRed,
        versionDisponible: _texto(cache['version_disponible']),
        versionActual: _texto(cache['version_actual']),
        urlDescarga: _texto(cache['url_descarga']),
        detalleError: motivo,
      );
    }
    return VeredictoActualizacion(
      estado: EstadoActualizacion.sinVeredicto,
      desdeCache: false,
      sinRed: sinRed,
      detalleError: motivo,
    );
  }

  /// Aplica una respuesta válida de `fn_check_update`.
  Future<VeredictoActualizacion> _aplicarRespuestaRemota(
    Map<String, dynamic> info,
  ) async {
    // `hay_actualizacion` lo calcula el servidor comparando builds. Sin él no
    // hay nada que instalar, aunque `obligatoria` venga en true por
    // `version_minima` (el dispositivo ya está en la versión publicada).
    final hay = info['hay_actualizacion'] == true;
    final obligatoria = hay && info['obligatoria'] == true;
    final versionDisponible = _texto(info['version_disponible']);
    final versionActual =
        _texto(info['current_version']) ?? _texto(info['version_actual']);
    final urlDescarga = _texto(info['url_descarga']);

    if (obligatoria) {
      await _guardarCache(
        obligatoria: true,
        versionDisponible: versionDisponible,
        versionActual: versionActual,
        urlDescarga: urlDescarga,
      );
      print(
        '⛔ Actualización obligatoria publicada: '
        '$versionActual → $versionDisponible',
      );
      return VeredictoActualizacion(
        estado: EstadoActualizacion.obligatoria,
        versionDisponible: versionDisponible,
        versionActual: versionActual,
        urlDescarga: urlDescarga,
      );
    }

    // El servidor ya no exige nada: se olvida cualquier bloqueo cacheado.
    await _borrarCache();

    if (hay) {
      return VeredictoActualizacion(
        estado: EstadoActualizacion.opcional,
        versionDisponible: versionDisponible,
        versionActual: versionActual,
        urlDescarga: urlDescarga,
      );
    }

    return VeredictoActualizacion(
      estado: EstadoActualizacion.actualizado,
      versionActual: versionActual,
      versionDisponible: versionDisponible,
    );
  }

  // ===========================================================================
  // Aviso opcional (intervalo de 3 h)
  // ===========================================================================

  /// ¿Toca mostrar el aviso de una actualización **opcional**?
  ///
  /// Al devolver `true` deja el aviso marcado, así que el intervalo de 3 h se
  /// respeta entre llamadas (G2). Nunca se consume para las obligatorias:
  /// esas no se avisan, se bloquean.
  Future<bool> reclamarAvisoOpcional() async {
    if (!await _prefs.shouldShowUpdateDialog(ahora: _reloj())) {
      return false;
    }
    await _prefs.markUpdateDialogShown(ahora: _reloj());
    return true;
  }

  /// Aviso opcional sobre la pantalla ya abierta (no bloquea).
  void _programarAvisoOpcional(VeredictoActualizacion veredicto) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Sin navigator global no hay dónde pintar el aviso: no se consume el
      // turno (si no, un arranque sin navigator se comería el aviso de 3 h).
      final overlay = globalNavigatorKey.currentState?.overlay?.context;
      if (overlay == null || !overlay.mounted) return;
      unawaited(() async {
        if (!await reclamarAvisoOpcional()) return;
        if (!overlay.mounted) return;
        await mostrarDialogoActualizacionOpcional(
          overlay,
          versionActual: veredicto.versionActual,
          versionDisponible: veredicto.versionDisponible,
          urlDescarga: veredicto.urlDescarga,
        );
      }());
    });
  }

  // ===========================================================================
  // Navegación
  // ===========================================================================

  /// Entra al home **solo si el guardián lo permite**.
  ///
  /// Es el único camino de entrada: lo usan el splash, el login, el auto-login,
  /// el auto-login offline, el selector de usuario offline y
  /// `NavigationHelper.goHome`. Devuelve `true` si navegó al home y `false` si
  /// quedó bloqueado en la pantalla de actualización.
  ///
  /// [resolverHome] es `NavigationHelper.homeRoute` en producción. Se pide
  /// explícito para que este servicio no dependa del helper de navegación y
  /// para poder cubrir en pruebas los homes de restaurante (`/mesas`) y
  /// servicentro (`/servicentro`).
  Future<bool> entrarAlHome(
    BuildContext context, {
    required Future<String> Function() resolverHome,
    bool removeStack = true,
    bool? hayRed,
  }) async {
    final veredicto = await evaluar(hayRed: hayRed);
    if (!context.mounted) return false;

    if (veredicto.bloquea) {
      print('⛔ Guardián de actualización: entrada al home bloqueada');
      await Navigator.of(context).pushNamedAndRemoveUntil(
        mandatoryUpdateRouteName,
        (_) => false,
        arguments: veredicto.aArgumentosRuta(),
      );
      return false;
    }

    final destino = await resolverHome();
    if (!context.mounted) return false;

    if (veredicto.esOpcional) {
      _programarAvisoOpcional(veredicto);
    }

    if (removeStack) {
      await Navigator.of(context).pushNamedAndRemoveUntil(
        destino,
        (_) => false,
      );
    } else {
      await Navigator.of(context).pushNamed(destino);
    }
    return true;
  }

  /// Bloquea la app cuando el veredicto obligatorio aparece con la app ya
  /// abierta (vuelta a online desde `SmartOfflineManager`).
  ///
  /// No toca la cola de sincronización: solo cubre la UI. Devuelve `true` si
  /// apartó al usuario a la pantalla bloqueante.
  Future<bool> bloquearSiObligatoria({NavigatorState? navigator}) async {
    if (_pantallaBloqueoVisible) return false;

    final veredicto = await evaluar();
    if (!veredicto.bloquea) return false;

    final nav = navigator ?? globalNavigatorKey.currentState;
    if (nav == null || _pantallaBloqueoVisible) return false;

    _pantallaBloqueoVisible = true;
    print('⛔ Guardián de actualización: bloqueo con la app abierta');
    unawaited(
      nav
          .pushNamedAndRemoveUntil(
            mandatoryUpdateRouteName,
            (_) => false,
            arguments: veredicto.aArgumentosRuta(),
          )
          .whenComplete(() {
            _pantallaBloqueoVisible = false;
          }),
    );
    return true;
  }

  /// Solo para pruebas: reinicia el bloqueo en memoria.
  static void reiniciarEstadoEnMemoria() {
    _pantallaBloqueoVisible = false;
  }

  // ===========================================================================
  // Caché del veredicto
  // ===========================================================================

  Future<Map<String, dynamic>?> _leerCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(cacheKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      return null;
    } catch (e) {
      print('⚠️ Guardián de actualización: caché ilegible — $e');
      return null;
    }
  }

  Future<void> _guardarCache({
    required bool obligatoria,
    String? versionDisponible,
    String? versionActual,
    String? urlDescarga,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        cacheKey,
        jsonEncode(<String, dynamic>{
          'obligatoria': obligatoria,
          'version_disponible': versionDisponible,
          'version_actual': versionActual,
          'url_descarga': urlDescarga,
          'verificado_en': _reloj().millisecondsSinceEpoch,
        }),
      );
    } catch (e) {
      print('⚠️ Guardián de actualización: no se pudo guardar la caché — $e');
    }
  }

  Future<void> _borrarCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(cacheKey);
    } catch (_) {
      // Sin caché se sigue: no es crítico.
    }
  }

  // ===========================================================================
  // Utilidades
  // ===========================================================================

  static String? _texto(Object? valor) {
    if (valor == null) return null;
    final texto = valor.toString().trim();
    return texto.isEmpty ? null : texto;
  }

  /// Heurística web-safe (no usa `dart:io`) para separar «sin red» de un error
  /// del servidor. `package:http` lanza [ClientException] en fallos de
  /// transporte, que en web es el equivalente a `SocketException`.
  static bool _pareceFalloDeRed(Object error) {
    if (error is ClientException) return true;
    if (error is TimeoutException) return true;

    final texto = '${error.runtimeType}:$error'.toLowerCase();
    const senales = <String>[
      'socketexception',
      'clientexception',
      'timeoutexception',
      'failed host lookup',
      'nodename nor servname',
      'connection refused',
      'connection reset',
      'connection closed',
      'network is unreachable',
      'no address associated',
      'networkerror',
      'xmlhttprequest error',
      'error de conexión',
      'sin conexión',
    ];
    return senales.any(texto.contains);
  }
}
