import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../config/app_colors.dart';
import '../models/wapi_agotado_config.dart';
import '../models/wapi_envio_log.dart';
import '../models/wapi_envio_tanda.dart';
import '../models/wapi_licencia.dart';
import '../models/wapi_programacion.dart';
import '../models/wapi_session.dart';
import '../services/user_preferences_service.dart';
import '../services/wapi_catalogo_service.dart';
import '../services/wapi_licencia_service.dart';
import '../services/wapi_notification_service.dart';
import '../services/wapi_tutorial_store.dart';
import '../utils/wapi_carga.dart';
import '../utils/wapi_errores.dart';
import '../widgets/admin_drawer.dart';
import '../widgets/tutorial_guiado.dart';
import '../widgets/wapi_add_bot_sheet.dart';
import '../widgets/wapi_centro_control.dart';
import '../widgets/wapi_destinatario_picker.dart';
import '../widgets/wapi_envio_tanda_card.dart';
import '../widgets/wapi_qr_dialog.dart';
import '../widgets/wapi_session_card.dart';
import '../widgets/wapi_tutorial_pasos.dart';
import '../widgets/wapi_ui.dart';
import 'wapi_agotado_config_screen.dart';
import 'wapi_product_selector_screen.dart';
import 'wapi_schedule_config_screen.dart';
import '../widgets/admin_navigation_chrome.dart';

class WapiNotificationsScreen extends StatefulWidget {
  const WapiNotificationsScreen({super.key});

  @override
  State<WapiNotificationsScreen> createState() =>
      _WapiNotificationsScreenState();
}

class _WapiNotificationsScreenState extends State<WapiNotificationsScreen> {
  final _service = WapiNotificationService.instance;
  final _licService = WapiLicenciaService.instance;
  final _catalogo = WapiCatalogoService();

  int? _idTienda;

  bool _loading = true;
  String? _error;

  // Estado de licencia
  WapiLicencia? _licencia;
  WapiLicenciaPlan? _planVigente;

  // Datos de la feature (solo se cargan si la licencia está activa)
  List<WapiSession> _sesiones = [];
  WapiProgramacion? _programacion;
  List<WapiEnvioTanda> _tandas = [];
  Map<String, String> _etiquetasChat = {};
  Map<int, String> _nombresProducto = {};

  /// Avisos de agotado (stock 0). `_agotadoNoDisponible` = las tablas del
  /// backend todavía no existen (migración pendiente): se muestra el aviso en
  /// vez de romper la pantalla.
  WapiAgotadoConfig? _agotadoConfig;
  bool _agotadoNoDisponible = false;
  bool _agotadoCargando = true;

  /// Refresco periódico mientras hay una tanda en curso, para que los
  /// contadores "enviados / faltan" avancen sin que el usuario haga pull.
  Timer? _autoRefresh;

  /// Evita lanzar dos autorrecuperaciones a la vez (una por cada refresco).
  bool _autoRecuperando = false;

  // ── Carga tolerante ────────────────────────────────────────────────────
  // Cada sección se lee por separado: si una falla, se conserva lo que ya
  // había y se pinta su propio aviso. Antes un fallo en el historial tumbaba
  // también las sesiones y la programación y la pantalla quedaba en blanco.
  final _fallos = WapiFallosCarga();

  /// Fallo al leer la licencia. NO es lo mismo que "no tiene licencia": si hay
  /// error hay que reintentar, no vender.
  WapiFalloCarga? _errorLicencia;

  // ── Tutorial guiado ────────────────────────────────────────────────────
  // El motor mide el widget real, así que necesita GlobalKey (no ValueKey).
  final _kBots = GlobalKey();
  final _kEnvio = GlobalKey();
  final _kProgramacion = GlobalKey();
  final _kAgotado = GlobalKey();
  final _kHistorial = GlobalKey();

  WapiTutorialStore? _tutorialStore;
  bool _tutorialAutoIntentado = false;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  @override
  void dispose() {
    _autoRefresh?.cancel();
    super.dispose();
  }

  /// Hay envío activo si alguna tanda sigue en curso.
  bool get _hayEnvioActivo {
    final ahora = DateTime.now();
    return _tandas
        .any((t) => t.estadoPara(ahora) == WapiTandaEstado.enCurso);
  }

  /// Total de mensajes que todavía no llegaron a destino en TODAS las tandas
  /// (pendientes + fallidos reanudables). Se usa para cuantificar el daño
  /// cuando el bot está caído y para el banner de atención.
  int get _mensajesSinEntregar {
    var total = 0;
    for (final t in _tandas) {
      total += t.logIdsSinEnviar.length;
    }
    return total;
  }

  /// La sesión que más urge atender: la primera que bloquea envíos y requiere
  /// acción del usuario. Preferimos `disconnected`/`failed` (fallo real) sobre
  /// `scanQr` (nunca se vinculó), porque el primero implica que el bot YA
  /// funcionaba y dejó de hacerlo.
  WapiSession? get _sesionQueUrge {
    final conProblema = _sesiones.where((s) => s.status.requiereAccion).toList();
    if (conProblema.isEmpty) return null;
    conProblema.sort((a, b) {
      int peso(WapiStatus s) {
        switch (s) {
          case WapiStatus.disconnected:
          case WapiStatus.failed:
            return 0;
          case WapiStatus.unknown:
            return 1;
          case WapiStatus.scanQr:
            return 2;
          default:
            return 3;
        }
      }

      return peso(a.status).compareTo(peso(b.status));
    });
    return conProblema.first;
  }

  /// Enciende el timer sólo cuando hay algo que observar y lo apaga al
  /// terminar — así no golpeamos Supabase cada 8s indefinidamente.
  void _sincronizarAutoRefresh() {
    if (_hayEnvioActivo) {
      _autoRefresh ??= Timer.periodic(
        const Duration(seconds: 8),
        (_) => _refrescarLogs(),
      );
    } else {
      _autoRefresh?.cancel();
      _autoRefresh = null;
    }
  }

  /// Recarga sólo el historial (no sesiones ni programación): es lo único que
  /// cambia durante un envío en curso.
  Future<void> _refrescarLogs() async {
    if (_idTienda == null) return;
    try {
      final logs = await _service.getRecentLogs(_idTienda!, limit: 400);
      if (!mounted) return;
      final tandas = WapiEnvioTanda.agrupar(logs);
      await _cargarNombresProducto(tandas);
      if (!mounted) return;
      setState(() => _tandas = tandas);
      _sincronizarAutoRefresh();
    } catch (_) {
      // Silencioso: es un refresco de fondo, no queremos romper la vista si
      // falla un tick puntual.
    }
  }

  /// Resuelve las denominaciones de los productos visibles (sólo los que aún
  /// no tenemos en caché).
  Future<void> _cargarNombresProducto(List<WapiEnvioTanda> tandas) async {
    final ids = <int>{};
    for (final t in tandas) {
      ids.addAll(t.productos);
    }
    final faltantes = ids.where((id) => !_nombresProducto.containsKey(id));
    if (faltantes.isEmpty) return;
    final nuevos = await _service.getDenominacionesProductos(faltantes);
    _nombresProducto = {..._nombresProducto, ...nuevos};
  }

  Future<void> _bootstrap() async {
    setState(() {
      _loading = true;
      _error = null;
      _errorLicencia = null;
    });
    try {
      final idTienda = await UserPreferencesService().getIdTienda();
      if (idTienda == null) {
        throw Exception('No hay tienda seleccionada');
      }
      _idTienda = idTienda;
      _tutorialStore = await WapiTutorialStore.paraTienda(idTienda);

      // Refrescar licencia ignorando caché para reflejar acreditaciones
      // recientes hechas en backend.
      _licService.invalidate(idTienda);

      // Lecturas que distinguen "no hay licencia" de "no se pudo leer". Un
      // timeout de red ya no se convierte en la pantalla de venta para alguien
      // que sí tiene la licencia pagada.
      final licCarga = await _licService.leerLicenciaActual(idTienda);
      final planCarga = await _licService.leerPlanVigente();
      if (!mounted) return;

      _licencia = licCarga.valor;
      _planVigente = planCarga.valor;
      _errorLicencia = licCarga.fallo ? licCarga.error : null;

      // Si no pudimos LEER la licencia no decidimos nada más: la UI ofrece
      // reintentar en vez de vender.
      if (_errorLicencia == null && _licencia?.isActive == true) {
        await _reloadData();
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Carga las cuatro secciones de la pantalla **por separado**.
  ///
  /// Antes era un `Future.wait`: un fallo en las etiquetas de destinatarios
  /// tumbaba también las sesiones y la programación, y la pantalla entera caía
  /// al estado de error con el texto crudo de la excepción. Ahora cada sección
  /// que falla deja su hueco, conserva lo último bueno que había y se puede
  /// reintentar sola.
  Future<void> _reloadData({bool avisarFallo = false}) async {
    final idTienda = _idTienda;
    if (idTienda == null) return;

    _fallos.empezar(4);

    // Traemos bastantes logs: una sola tanda puede tener cientos de filas
    // (productos × destinos), así que con 10 no se veía ni un envío completo.
    final sesionesC = await cargarSeccion<List<WapiSession>>(
      WapiSeccion.bots,
      () => _service.listSessions(idTienda),
    );
    final progC = await cargarSeccion<WapiProgramacion?>(
      WapiSeccion.programacion,
      () => _service.getProgramacion(idTienda),
    );
    final logsC = await cargarSeccion<List<WapiEnvioLog>>(
      WapiSeccion.historial,
      () => _service.getRecentLogs(idTienda, limit: 400),
    );
    final etiquetasC = await cargarSeccion<Map<String, String>>(
      WapiSeccion.destinos,
      () => _service.getEtiquetasDestinatarios(idTienda),
    );

    _fallos
      ..agregarCarga(sesionesC)
      ..agregarCarga(progC)
      ..agregarCarga(logsC)
      ..agregarCarga(etiquetasC);

    if (!mounted) return;

    // Lo que falló conserva el valor anterior: un dato de hace un minuto es
    // mejor que una pantalla vacía.
    final sesiones = sesionesC.valorOSiFalla(_sesiones) ?? _sesiones;
    final prog = progC.valorOSiFalla(_programacion);
    final etiquetas = etiquetasC.valorOSiFalla(_etiquetasChat) ?? _etiquetasChat;

    var tandas = _tandas;
    final logs = logsC.valor;
    if (logs != null) {
      tandas = WapiEnvioTanda.agrupar(logs);
      await _cargarNombresProducto(tandas);
      if (!mounted) return;
    }

    setState(() {
      _sesiones = sesiones;
      _programacion = prog;
      _tandas = tandas;
      _etiquetasChat = etiquetas;
    });

    _sincronizarAutoRefresh();
    _autoRecuperarSiHaceFalta();
    // Best-effort y aislado: si faltan las tablas de agotado sólo se avisa.
    _cargarAgotado();
    _avisarTutorialUnaVez();

    if (avisarFallo && _fallos.hayFallos && mounted) {
      final f = _fallos.principal!;
      _aviso('No se pudo actualizar todo. ${f.explicacion}', color: AppColors.warning);
    }
  }

  // ── Tutorial guiado ─────────────────────────────────────────────────────

  /// Abre el recorrido de coach marks sobre la pantalla real.
  ///
  /// Los pasos se construyen aquí, no en el widget, porque dependen del estado
  /// ya cargado (¿hay bot?, ¿hay programación?). Un paso cuya sección no está
  /// montada lo salta el motor.
  Future<void> _abrirTutorial() async {
    if (!mounted) return;
    final pasos = pasosTutorialWapi(
      kBots: _kBots,
      kEnvio: _kEnvio,
      kProgramacion: _kProgramacion,
      kAgotado: _kAgotado,
      kHistorial: _kHistorial,
      haySesiones: _sesiones.isNotEmpty,
      hayProgramacion: _programacion != null,
      hayAgotadoDisponible: !_agotadoNoDisponible,
    );
    final completado = await mostrarTutorialGuiado(context, pasos: pasos);
    if (!mounted) return;
    // Se marca visto también al saltarlo: si no, reaparece en cada apertura y
    // se convierte en un estorbo en vez de una ayuda.
    await _tutorialStore?.marcarVisto();
    if (!mounted) return;
    if (completado) {
      _aviso(
        'Eso es todo. Puedes repetir el tutorial con el icono de la gorra.',
        color: AppColors.success,
      );
    }
  }

  /// La primera vez que hay datos en pantalla, se enseña el recorrido solo.
  ///
  /// No se abre mientras carga ni cuando la licencia está en error: el tutorial
  /// mide widgets que todavía no existen y el paso se saltaría en silencio.
  void _avisarTutorialUnaVez() {
    if (_tutorialAutoIntentado || _loading) return;
    if (_errorLicencia != null || _licencia?.isActive != true) return;
    if (_sesiones.isEmpty && _tandas.isEmpty) return;
    _tutorialAutoIntentado = true;

    final store = _tutorialStore;
    if (store == null || store.yaVisto) return;

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await _abrirTutorial();
    });
  }

  /// Si hay un bot **ya vinculado** que quedó caído, lo levantamos nosotros.
  ///
  /// Es el caso típico: se reinició el servidor de WhatsApp y OpenWA dejó la
  /// sesión en `disconnected`. Como las credenciales siguen guardadas, `/start`
  /// la levanta **sin QR** — no tiene sentido esperar a que el cliente pulse
  /// nada (ni, mucho menos, pedirle que reescanee).
  ///
  /// Bots sin teléfono guardado se dejan en paz: ahí el QR es el único camino.
  /// Se respeta además el contador del watchdog para no insistir en bucle.
  void _autoRecuperarSiHaceFalta() {
    if (_autoRecuperando || _loading) return;
    if (_licencia?.isActive != true) return;

    WapiSession? caida;
    for (final s in _sesiones) {
      if (s.status == WapiStatus.disconnected || s.status == WapiStatus.failed) {
        if (s.estaVinculado && s.recoveryAttempts < 3) {
          caida = s;
          break;
        }
      }
    }
    if (caida == null) return;

    _autoRecuperando = true;
    final objetivo = caida;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        await _reconectar(objetivo, automatico: true);
      } finally {
        _autoRecuperando = false;
      }
    });
  }

  // ── Gating: cualquier acción WAPI requiere licencia activa ─────────────
  bool _ensureActive() {
    if (_licencia?.isActive == true) return true;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('Tu licencia WAPI no está activa.'),
      backgroundColor: Colors.red,
    ));
    return false;
  }

  // ── Solicitar licencia ─────────────────────────────────────────────────
  Future<void> _onSolicitarLicencia() async {
    if (_idTienda == null || _planVigente == null) return;
    final plan = _planVigente!;

    final esGratis = plan.esPruebaGratis;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(esGratis ? 'Activar prueba gratuita' : 'Adquirir licencia'),
        content: Text(
          esGratis
              ? 'Solicitarás la prueba gratuita por ${plan.duracionMesesDefault} '
                  'mes(es). Tu solicitud quedará en verificación hasta que el '
                  'equipo de soporte la acredite.'
              : 'Solicitarás una licencia por ${plan.duracionMesesDefault} '
                  'mes(es) a US\$${plan.precioVigente.toStringAsFixed(2)}. '
                  'Tu solicitud quedará en verificación hasta que confirmemos '
                  'el pago.',
        ),
        actions: [
          const EndDrawerButton(),
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white),
            child: Text(esGratis ? 'Solicitar prueba' : 'Solicitar'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    try {
      final email = await UserPreferencesService().getUserEmail();
      final uid = await UserPreferencesService().getUserId();
      final solicitante = email ?? uid ?? 'desconocido';

      await _licService.solicitarLicencia(
        idTienda: _idTienda!,
        idPlan: plan.id,
        solicitadoPor: solicitante,
      );
      if (!mounted) return;
      Navigator.of(context).pop(); // cerrar loading
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        backgroundColor: AppColors.success,
        content: Text(
            '✅ Solicitud enviada. Te notificaremos cuando se acredite.'),
        duration: Duration(seconds: 4),
      ));
      await _bootstrap();
    } catch (e) {
      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          backgroundColor: Colors.red,
          content: Text('Error al solicitar licencia: $e')));
    }
  }

  // ── Acciones del módulo (solo accesibles con licencia activa) ──────────
  Future<void> _onAddBot() async {
    if (!_ensureActive() || _idTienda == null) return;
    final s = await WapiAddBotSheet.show(context, idTienda: _idTienda!);
    if (s == null || !mounted) return;
    await WapiQrDialog.show(context, idSesion: s.id, nombreBot: s.nombre);
    await _reloadData();
  }

  Future<void> _onSessionAction(WapiSession s, String action) async {
    // Permitimos siempre "details" como solo-lectura; el resto exige licencia.
    if (action != 'details' && !_ensureActive()) return;
    try {
      switch (action) {
        case 'qr':
          await _service.sessionAction(s.id, 'qr');
          if (!mounted) return;
          await WapiQrDialog.show(context,
              idSesion: s.id, nombreBot: s.nombre);
          break;
        case 'restart':
        case 'recover':
          // Ambas levantan el bot con las credenciales guardadas: `recover` es
          // la buena (decide según el estado real y no tira el motor de más).
          await _reconectar(s);
          break;
        case 'health':
          await _showHealth(s);
          break;
        case 'logout':
          // Desvincular borra las credenciales: después habrá que escanear el
          // QR otra vez. Antes se hacía sin preguntar.
          final seguro = await _confirm(
            'Desconectar bot',
            'El bot "${s.nombre}" dejará de enviar y perderá la vinculación '
                'con WhatsApp. Para volver a usarlo tendrás que escanear el QR '
                'otra vez.\n\n¿Continuar?',
          );
          if (seguro != true) return;
          await _service.sessionAction(s.id, 'logout');
          _aviso('Bot desconectado. Vuelve a vincularlo con el QR.',
              color: AppColors.warning);
          break;
        case 'delete':
          // El aviso dice QUÉ se lleva por delante: la difusión programada cae
          // por la FK `ON DELETE CASCADE`, y los mensajes pendientes ya no se
          // pueden reanudar porque la tanda queda sin sesión.
          final ok = await _confirm(
            'Eliminar bot',
            '¿Eliminar el bot "${s.nombre}"?\n\n'
                'Se borrará también su difusión diaria programada. El historial '
                'de envíos se conserva, pero los mensajes pendientes ya no se '
                'podrán reanudar.\n\n'
                'Esta acción no se puede deshacer.',
          );
          if (ok != true) return;
          await _service.sessionAction(s.id, 'delete');
          _aviso('Bot eliminado');
          break;
        case 'details':
          await _showDetails(s);
          break;
      }
      await _reloadData();
    } catch (e) {
      if (mounted) _mostrarError(e, s);
    }
  }

  /// Snackbar de error TRADUCIDO: si el problema pide reconectar, ofrece el
  /// botón para hacerlo ahí mismo en vez de dejar al usuario solo con el texto.
  void _mostrarError(Object e, [WapiSession? s]) {
    final diag = diagnosticarExcepcion(e);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      backgroundColor: diag.color,
      duration: const Duration(seconds: 6),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(diag.titulo,
              style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          Text(diag.queHacer ?? diag.explicacion,
              style: const TextStyle(fontSize: 12.5)),
        ],
      ),
      action: (diag.requiereReconectar && s != null)
          ? SnackBarAction(
              label: 'Reconectar',
              textColor: Colors.white,
              onPressed: () => _reconectar(s),
            )
          : null,
    ));
  }

  void _aviso(String texto, {Color? color}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      backgroundColor: color,
      content: Text(texto),
    ));
  }

  Future<bool?> _confirm(String title, String body) => showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancelar')),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
              child: const Text('Confirmar',
                  style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      );

  /// Reconexión del bot, con la escalera completa del backend.
  ///
  /// Flujo pensado para que el usuario nunca se quede sin saber qué hacer:
  ///   1. `restart` (stop → start; o force-kill → start si estaba en FAILED).
  ///   2. Si el backend dice que hay que confirmar el aviso "What's new" en el
  ///      teléfono (`action_required`), se lo decimos explícitamente: un QR no
  ///      lo arregla.
  ///   3. **Espera a que el motor levante** (hasta ~90 s) en vez de asumir que
  ///      hace falta QR: el motor (Chromium + WhatsApp Web) tarda ~20 s en
  ///      llegar a `ready`. Antes se esperaban 3 s fijos y se abría el diálogo
  ///      del QR siempre, así que el cliente creía que tenía que reescanear.
  ///   4. **Sólo se pide QR si de verdad no hay teléfono vinculado.** Si el bot
  ///      ya estaba vinculado, `recover` reusa las credenciales guardadas en el
  ///      servidor (y con `AUTO_START_SESSIONS=true` OpenWA incluso lo levanta
  ///      solo al reiniciar el contenedor).
  ///   5. Si aun así no levanta, se ofrece «Forzar reinicio» (mata el motor y
  ///      reintenta), que es la segunda marcha que antes no existía en la app.
  ///
  /// [automatico] lo usa la autorrecuperación al abrir la pantalla: sin diálogos
  /// (sólo un aviso), y sólo para bots que ya estaban vinculados.
  Future<void> _reconectar(
    WapiSession s, {
    bool forzado = false,
    bool automatico = false,
  }) async {
    if (!automatico) {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircularProgressIndicator(),
                SizedBox(height: 16),
                Text(
                  'Reconectando el bot…\n'
                  'Puede tardar hasta un minuto. No hace falta escanear el QR.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13),
                ),
              ],
            ),
          ),
        ),
      );
    } else {
      _aviso(
        'El bot estaba caído. Reconectando con la sesión guardada (sin QR)…',
        color: AppColors.warning,
      );
    }

    try {
      if (forzado) {
        // `force-kill` sólo detiene: hay que volver a arrancar después.
        await _service.forzarReinicio(s.id);
      }
      final data = await _service.reconectar(s.id);
      final requiereConfirmar = data['requiere_confirmacion_manual'] == true;
      final esperaSugerida =
          (data['reintento_sugerido_en_segundos'] as num?)?.toInt();

      // El motor tarda: sondeamos hasta que llegue a CONNECTED antes de decidir.
      final ultima = await _service.esperarConexion(s.id);
      if (!mounted) return;
      if (!automatico) Navigator.of(context).pop(); // cerrar loading

      // Refrescar tarjetas/banner con lo que diga ahora el servidor.
      await _reloadData();
      if (!mounted) return;

      final estado =
          ultima?.status ?? WapiStatus.fromString(data['status'] as String?);
      final tel = ultima?.phoneNumber?.trim();
      final vinculado = (tel != null && tel.isNotEmpty) || s.estaVinculado;

      if (requiereConfirmar) {
        await _dialogoConfirmarEnTelefono(s);
        return;
      }
      if (estado == WapiStatus.connected) {
        _aviso(
          forzado
              ? '✅ El bot volvió a conectarse tras forzar el reinicio.'
              : '✅ El bot ya está conectado. No hizo falta escanear nada.',
          color: AppColors.success,
        );
        return;
      }
      if (esperaSugerida != null && esperaSugerida > 0) {
        _aviso(
          'WhatsApp pidió esperar ${esperaSugerida}s antes de reintentar.',
          color: AppColors.warning,
        );
      }
      // El QR sólo cuando de verdad no hay credenciales guardadas.
      if (estado == WapiStatus.scanQr && !vinculado) {
        await WapiQrDialog.show(context, idSesion: s.id, nombreBot: s.nombre);
        return;
      }
      // Sigue arrancando: no es un error, sólo hay que darle tiempo.
      if (estado == WapiStatus.connecting ||
          estado == WapiStatus.initializing ||
          estado == WapiStatus.unknown) {
        _aviso(
          'El bot sigue arrancando en el servidor. Espera un minuto y pulsa '
          '«Actualizar».',
          color: AppColors.warning,
        );
        return;
      }
      _avisoReconexionNoLevanto(s, forzado: forzado);
    } catch (e) {
      if (!mounted) return;
      if (!automatico) Navigator.of(context).pop(); // cerrar loading
      _diagReconexionFallida(e, s, forzado: forzado);
    }
  }

  /// El bot (ya vinculado) sigue caído tras reconectar: ofrecemos la segunda
  /// marcha sin mandar a nadie al QR.
  void _avisoReconexionNoLevanto(WapiSession s, {required bool forzado}) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      backgroundColor: AppColors.warning,
      duration: const Duration(seconds: 10),
      content: const Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('El bot no terminó de conectarse',
              style: TextStyle(fontWeight: FontWeight.w700)),
          SizedBox(height: 2),
          Text(
            'El teléfono sigue vinculado, así que no hay que escanear nada: '
            'pulsa «Forzar reinicio» para matar el motor del servidor y '
            'arrancarlo de nuevo.',
            style: TextStyle(fontSize: 12.5),
          ),
        ],
      ),
      action: forzado
          ? null
          : SnackBarAction(
              label: 'Forzar reinicio',
              textColor: Colors.white,
              onPressed: () => _reconectar(s, forzado: true),
            ),
    ));
  }

  /// `action_required`: OpenWA pide confirmar el aviso "What's new" del
  /// teléfono una vez. Sin eso, la sesión vuelve a caerse a los minutos —
  /// explicarlo evita que el usuario reintente en bucle con el QR.
  Future<void> _dialogoConfirmarEnTelefono(WapiSession s) {
    return showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.phone_android, color: AppColors.warning),
            SizedBox(width: 8),
            Expanded(child: Text('Falta un paso en tu teléfono')),
          ],
        ),
        content: const Text(
          'WhatsApp pide que confirmes un aviso en el teléfono antes de dejar '
          'el bot funcionando.\n\n'
          '1. Abre WhatsApp en el teléfono del bot.\n'
          '2. Si ves una ventana de "Novedades" o "What\'s new", tócala y '
          'ciérrala.\n'
          '3. Vuelve aquí y pulsa «Reconectar» otra vez.\n\n'
          'Sin ese paso, el bot se vuelve a desconectar a los pocos minutos.',
          style: TextStyle(height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Entendido'),
          ),
          ElevatedButton.icon(
            onPressed: () {
              Navigator.pop(ctx);
              _reconectar(s);
            },
            icon: const Icon(Icons.refresh),
            label: const Text('Reconectar'),
          ),
        ],
      ),
    );
  }

  /// Error reconectando: además del diagnóstico traducido, se ofrece el
  /// force-kill como segunda oportunidad si aún no se ha probado.
  void _diagReconexionFallida(Object e, WapiSession s, {required bool forzado}) {
    final diag = diagnosticarExcepcion(e);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      backgroundColor: diag.color,
      duration: const Duration(seconds: 8),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(diag.titulo,
              style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          Text(diag.queHacer ?? diag.explicacion,
              style: const TextStyle(fontSize: 12.5)),
        ],
      ),
      action: forzado
          ? null
          : SnackBarAction(
              label: 'Forzar reinicio',
              textColor: Colors.white,
              onPressed: () => _reconectar(s, forzado: true),
            ),
    ));
  }

  /// Estado del servidor OpenWA: sirve para distinguir "se cayó el bot" de
  /// "se cayó el servidor entero". Antes era invisible desde la app.
  Future<void> _showHealth(WapiSession s) async {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    try {
      final data = await _service.sessionHealth(s.id);
      if (!mounted) return;
      Navigator.of(context).pop();

      final version = data['version'] as String?;
      final apiHealth = data['api_health'];
      final apiReady = data['api_ready'];
      final responde = apiHealth is Map && apiHealth['error'] == null;
      final listo = apiReady is Map && apiReady['error'] == null;
      final desactualizado = version != null && _versionMenor(version, '0.25.0');

      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.monitor_heart_outlined, color: AppColors.primary),
              SizedBox(width: 8),
              Expanded(child: Text('Estado del servidor')),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _filaEstado('El servidor responde', responde),
              _filaEstado('Puede recibir envíos', listo),
              _filaEstado(
                'Versión: ${version ?? 'no disponible'}',
                version != null && !desactualizado,
              ),
              if (desactualizado)
                Container(
                  margin: const EdgeInsets.only(top: 8),
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: AppColors.warning.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                        color: AppColors.warning.withOpacity(0.3)),
                  ),
                  child: const Text(
                    'Hay una versión más nueva del servidor del bot con '
                    'arreglos de desconexión (0.25.0 o superior). Conviene '
                    'actualizarlo: reduce las caídas aleatorias.',
                    style: TextStyle(fontSize: 12, height: 1.35),
                  ),
                ),
              if (!responde)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                    'Si el servidor no responde, el problema no es del bot sino '
                    'del servicio donde vive (revisa que esté encendido).',
                    style: TextStyle(
                        fontSize: 12,
                        height: 1.35,
                        color: AppColors.textSecondary),
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cerrar'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (!mounted) return;
      Navigator.of(context).pop();
      _mostrarError(e, s);
    }
  }

  Widget _filaEstado(String texto, bool ok) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          children: [
            Icon(
              ok ? Icons.check_circle : Icons.error_outline,
              size: 17,
              color: ok ? AppColors.success : AppColors.error,
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(texto,
                  style: const TextStyle(
                      fontSize: 12.5, color: AppColors.textPrimary)),
            ),
          ],
        ),
      );

  /// ¿`a` es menor que `b`? Compara versiones tipo `0.25.0` sin dependencias.
  bool _versionMenor(String a, String b) {
    List<int> partes(String v) => v
        .split(RegExp(r'[.\-+]'))
        .map((p) => int.tryParse(p.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
        .toList();
    final pa = partes(a);
    final pb = partes(b);
    for (var i = 0; i < 3; i++) {
      final x = i < pa.length ? pa[i] : 0;
      final y = i < pb.length ? pb[i] : 0;
      if (x != y) return x < y;
    }
    return false;
  }

  Future<void> _showDetails(WapiSession s) {
    final diag = (s.lastErrorCode != null || s.lastErrorMessage != null)
        ? diagnosticarError(
            codigo: s.lastErrorCode,
            mensaje: s.lastErrorMessage,
          )
        : null;

    return showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(s.nombre),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // El estado en palabras, primero: es lo que el usuario vino a ver.
              Row(
                children: [
                  Icon(s.status.icon, size: 17, color: s.status.color),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      s.status.detalle,
                      style: const TextStyle(
                          fontSize: 12.5,
                          color: AppColors.textPrimary,
                          height: 1.35),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (diag != null) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: diag.color.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: diag.color.withOpacity(0.25)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Último problema: ${diag.titulo}',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: diag.color)),
                      const SizedBox(height: 3),
                      Text(diag.explicacion,
                          style: const TextStyle(
                              fontSize: 11.5, height: 1.35)),
                      if (diag.queHacer != null) ...[
                        const SizedBox(height: 3),
                        Text('👉 ${diag.queHacer}',
                            style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                height: 1.35)),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],
              _detailRow('Estado', '${s.status.label} (${s.status.apiValue})'),
              if (s.rawStatus != null)
                _detailRow('Estado en el servidor', s.rawStatus!),
              _detailRow('ID interno', '${s.id}'),
              _detailRow('Session ID', s.wapiSessionId),
              _detailRow('Número', s.phoneNumber ?? '—'),
              _detailRow('Actualizado', s.lastStatusAt.toLocal().toString()),
              _detailRow('Creado', s.createdAt.toLocal().toString()),
              _detailRow(
                'Reconexiones automáticas',
                s.watchdogEnabled
                    ? '${s.recoveryAttempts} intentada(s), vigilancia activa'
                    : '${s.recoveryAttempts} intentada(s), vigilancia OFF',
              ),
              if (s.lastErrorCode != null)
                _detailRow('Código del último fallo', s.lastErrorCode!),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cerrar')),
        ],
      ),
    );
  }

  Widget _detailRow(String k, String v) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 100,
              child: Text(k,
                  style:
                      const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
            ),
            Expanded(
              child: Text(v,
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.textPrimary)),
            ),
          ],
        ),
      );

  /// Confirmación con el conteo real antes de encolar la difusión.
  ///
  /// Devuelve `true` sólo si el usuario acepta. Antes se abría un spinner y el
  /// envío salía sin que nadie supiera si eran 3 mensajes o 400: el total se
  /// conocía después, cuando ya estaba en cola.
  Future<bool?> _confirmarEnvio({
    required int productos,
    required int destinos,
    required WapiSession sesion,
    required bool soloDisponibles,
    required String alcance,
  }) {
    final total = productos * destinos;
    // El backend espacia los mensajes 5–10 s para no disparar el anti-spam.
    final segundosMin = total * 5;
    final duracion = segundosMin >= 60
        ? '~${(segundosMin / 60).ceil()} min'
        : '~$segundosMin s';
    final alto = total > 100;
    final telefono =
        (sesion.phoneNumber == null || sesion.phoneNumber!.isEmpty)
            ? ''
            : ' (${sesion.phoneNumber})';

    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirmar difusión'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$productos producto(s) × $destinos destino(s)',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              'Alcance: $alcance',
              style: const TextStyle(
                  fontSize: 12, color: AppColors.textSecondary),
            ),
            const SizedBox(height: 6),
            Text(
              'Se van a enviar $total mensaje(s) desde '
              '${sesion.nombre}$telefono. Tiempo estimado: $duracion.',
            ),
            if (soloDisponibles) ...[
              const SizedBox(height: 8),
              const Text(
                'Sólo se envían productos con stock: los agotados se omiten.',
                style: TextStyle(fontSize: 12),
              ),
            ],
            if (alto) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.warning.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.warning_amber_rounded,
                        size: 18, color: AppColors.warning),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Son muchos mensajes seguidos. WhatsApp puede pedir una '
                        'pausa o limitar el envío; lo que falte se reanuda desde '
                        'el historial.',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 10),
            const Text(
              'Si hay que reanudar, los mensajes ya entregados no se reenvían.',
              style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Enviar $total'),
          ),
        ],
      ),
    );
  }

  Future<void> _onSendNow() async {
    if (!_ensureActive()) return;

    final connected =
        _sesiones.where((s) => s.status == WapiStatus.connected).toList();
    if (connected.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Necesitas al menos un bot conectado.')));
      return;
    }

    // Si hay más de un bot conectado, pedir cuál usar
    WapiSession? sesion = connected.first;
    if (connected.length > 1) {
      sesion = await showDialog<WapiSession>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('¿Desde qué bot enviar?'),
          children: connected
              .map((s) => SimpleDialogOption(
                    child: ListTile(
                      leading: Icon(Icons.smart_toy, color: s.status.color),
                      title: Text(s.nombre),
                      subtitle: Text(s.phoneNumber ?? ''),
                    ),
                    onPressed: () => Navigator.pop(ctx, s),
                  ))
              .toList(),
        ),
      );
      if (sesion == null) return;
    }

    // 1. Selector productos. Devuelve ids + la preferencia "solo disponibles"
    //    para que viaje al backend (antes se perdía al cerrar el selector).
    if (!mounted) return;
    final seleccion = await Navigator.of(context).push<WapiProductSelection>(
      MaterialPageRoute(
        builder: (_) => WapiProductSelectorScreen(
          idTienda: _idTienda!,
          mode: WapiProductSelectorMode.manual,
        ),
      ),
    );
    if (seleccion == null || seleccion.ids.isEmpty) return;
    final productIds = seleccion.ids;
    // 1.b Alcance de la selección (nombres best-effort: un fallo de lectura
    // no cambia el alcance, solo lo muestra con ids).
    final alcance = await _catalogo.describirAlcance(
      idTienda: _idTienda!,
      idAlmacen: seleccion.idAlmacen,
      idUbicacion: seleccion.idUbicacion,
    );
    if (!mounted) return;

    // 2. Destinatarios
    if (!mounted) return;
    final picker = await WapiDestinatarioPicker.show(
      context,
      idTienda: _idTienda!,
      sesion: sesion,
    );
    if (picker == null || picker.destinatarios.isEmpty) return;

    // 3. Confirmar con el conteo real antes de disparar.
    if (!mounted) return;
    final confirmado = await _confirmarEnvio(
      productos: productIds.length,
      destinos: picker.destinatarios.length,
      sesion: sesion,
      soloDisponibles: seleccion.soloDisponibles,
      alcance: alcance,
    );
    if (confirmado != true) return;

    // 4. Enviar
    if (!mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    try {
      final res = await _service.sendProductsNow(
        idSesion: sesion.id,
        productIds: productIds,
        destinations: picker.destinatarios,
        soloDisponibles: seleccion.soloDisponibles,
        idAlmacen: seleccion.idAlmacen,
        idUbicacion: seleccion.idUbicacion,
      );
      if (!mounted) return;
      Navigator.of(context).pop(); // cerrar loading

      // El backend ahora responde inmediatamente: el envío corre en background.
      // Aceptamos el formato nuevo (queued) y caemos al viejo si el backend
      // aún no se ha redesplegado.
      final queued = res['queued'] == true;
      final totalEstim = res['total_mensajes_estimados'] ?? res['enviados'] ?? 0;
      final tiempoSeg = res['tiempo_estimado_segundos'];
      final tiempoStr = tiempoSeg is num
          ? '~${(tiempoSeg / 60).ceil()} min'
          : 'unos minutos';
      final filtroStr = seleccion.soloDisponibles
          ? ' Sólo productos con stock: los agotados se omiten del envío.'
          : '';
      final alcanceStr =
          seleccion.idAlmacen == null ? '' : ' Alcance: $alcance.';

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: AppColors.success,
          duration: const Duration(seconds: 5),
          content: Text(
            queued
                ? '✅ $totalEstim mensaje(s) en cola. Tiempo estimado: $tiempoStr. '
                    'Puedes seguir usando la app — revisa el historial para ver el progreso.'
                    '$filtroStr$alcanceStr'
                : '$totalEstim mensaje(s) encolados. '
                    'Se enviarán con jitter aleatorio para evitar bloqueos.'
                    '$filtroStr$alcanceStr',
          ),
        ),
      );
      await _reloadData();
    } catch (e) {
      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          backgroundColor: Colors.red, content: Text('Error: $e')));
    }
  }

  // ── Avisos de agotado ──────────────────────────────────────────────────

  /// Carga el estado de los avisos de agotado APARTE del resto de datos.
  ///
  /// Sus tablas se crean en otra migración: si aún no están, la pantalla de
  /// difusión debe seguir funcionando y limitarse a avisar. Por eso no entra
  /// en el `Future.wait` de [_reloadData] (un fallo ahí tumbaría todo).
  Future<void> _cargarAgotado() async {
    if (_idTienda == null) return;
    try {
      final cfg = await _service.getAgotadoConfig(_idTienda!);
      if (!mounted) return;
      setState(() {
        _agotadoConfig = cfg;
        _agotadoNoDisponible = false;
        _agotadoCargando = false;
      });
    } on WapiAgotadoNoDisponible {
      if (!mounted) return;
      setState(() {
        _agotadoConfig = null;
        _agotadoNoDisponible = true;
        _agotadoCargando = false;
      });
    } catch (_) {
      // Fallo puntual (red): no borramos lo que ya mostrábamos.
      if (!mounted) return;
      setState(() => _agotadoCargando = false);
    }
  }

  Future<void> _onConfigurarAgotado() async {
    if (!_ensureActive()) return;
    if (_agotadoNoDisponible) {
      _aviso(WapiAgotadoNoDisponible.mensaje, color: AppColors.warning);
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => WapiAgotadoConfigScreen(
        idTienda: _idTienda!,
        sesiones: _sesiones,
        existente: _agotadoConfig,
      ),
    ));
    if (!mounted) return;
    setState(() => _agotadoCargando = true);
    await _cargarAgotado();
  }

  Widget _buildAgotadoCard() {
    if (_agotadoNoDisponible) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.warning.withOpacity(0.08),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.warning.withOpacity(0.35)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.construction, color: AppColors.warning),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: const [
                  Text(
                    'Avisos de agotado no disponibles todavía: falta aplicar '
                    'la migración.',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  SizedBox(height: 4),
                  Text(
                    'El envío manual y la difusión diaria siguen funcionando '
                    'con normalidad. Cuando el backend aplique la migración, '
                    'esta sección se activará sola.',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Reintentar',
              icon: const Icon(Icons.refresh, size: 20),
              onPressed: () {
                setState(() => _agotadoCargando = true);
                _cargarAgotado();
              },
            ),
          ],
        ),
      );
    }

    if (_agotadoCargando) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 18),
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }

    final cfg = _agotadoConfig;
    if (cfg == null) {
      return _EmptyCard(
        icon: Icons.notifications_off_outlined,
        title: 'Sin avisos de agotado',
        subtitle: 'Avisa a tus grupos cuando un producto llegue a stock 0, '
            'con tu propio mensaje y horario.',
        action: ElevatedButton.icon(
          onPressed: _onConfigurarAgotado,
          icon: const Icon(Icons.add),
          label: const Text('Configurar avisos'),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primary,
            foregroundColor: Colors.white,
          ),
        ),
      );
    }

    final resumenDestinos = cfg.tieneDestinatarios
        ? '${cfg.destinatarioIds.length} grupo(s)/número(s)'
        : 'Sin destinatarios';
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: (cfg.activo ? AppColors.success : AppColors.textLight)
                  .withOpacity(0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              cfg.activo
                  ? Icons.notifications_active
                  : Icons.notifications_off,
              color: cfg.activo ? AppColors.success : AppColors.textLight,
              size: 28,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  cfg.activo ? 'Avisos activos' : 'Avisos pausados',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14.5,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '$resumenDestinos • cooldown ${cfg.cooldownMinutos} min • '
                  'delay ${cfg.delayMinSeconds}-${cfg.delayMaxSeconds} s',
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.textSecondary),
                ),
                if (cfg.activo && !cfg.tieneDestinatarios) ...[
                  const SizedBox(height: 4),
                  const Text(
                    'No saldrá ningún aviso hasta que elijas destinatarios.',
                    style: TextStyle(fontSize: 11, color: AppColors.warning),
                  ),
                ],
                const SizedBox(height: 6),
                TextButton.icon(
                  onPressed: _onConfigurarAgotado,
                  icon: const Icon(Icons.edit, size: 16),
                  label: const Text('Editar avisos'),
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(0, 30),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
              ],
            ),
          ),
          Switch(
            value: cfg.activo,
            activeColor: AppColors.success,
            onChanged: (v) async {
              if (!_ensureActive()) return;
              try {
                await _service.setAgotadoActivo(cfg.id, v);
                if (!mounted) return;
                setState(() => _agotadoConfig = cfg.copyWith(activo: v));
              } on WapiAgotadoNoDisponible catch (e) {
                if (!mounted) return;
                setState(() => _agotadoNoDisponible = true);
                _aviso('$e', color: AppColors.warning);
              } catch (e) {
                if (!mounted) return;
                _aviso('No se pudo cambiar el estado: $e',
                    color: AppColors.error);
              }
            },
          ),
        ],
      ),
    );
  }

  // ── Debug del envío automático ─────────────────────────────────────────
  Future<void> _onDebugDispatch() async {
    if (_idTienda == null) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    Map<String, dynamic>? snapshot;
    Object? err;
    try {
      snapshot = await _service.getDispatchDebug(_idTienda!);
    } catch (e) {
      err = e;
    }
    if (!mounted) return;
    Navigator.of(context).pop(); // cerrar loading
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        backgroundColor: Colors.red,
        content: Text('Error al leer debug: $err'),
      ));
      return;
    }
    await showDialog(
      context: context,
      builder: (_) => _DispatchDebugDialog(
        snapshot: snapshot!,
        onForce: _programacion == null
            ? null
            : () => _onForceDispatch(_programacion!.id),
        onRefresh: () async {
          final s = await _service.getDispatchDebug(_idTienda!);
          return s;
        },
      ),
    );
  }

  Future<void> _onForceDispatch(int idProgramacion) async {
    try {
      final res = await _service.forceDispatch(idProgramacion);
      if (!mounted) return;

      // El backend puede negarse a propósito: ya hay un envío en curso, la
      // programación está apagada o el cron la va a despachar en el próximo
      // minuto. Eso no es un error, pero tampoco es un envío: antes se pintaba
      // en verde con "request_id=null" y el usuario creía que había salido.
      if (res['success'] != true || res['omitido'] == true) {
        final mensaje = (res['message'] as String?) ??
            switch (res['motivo']) {
              'ya_en_curso' => 'Ya hay un envío de esta programación en marcha.',
              'programacion_inactiva' =>
                'La difusión está apagada. Actívala para probarla.',
              'cron_pendiente' =>
                'El envío automático sale solo en el próximo minuto.',
              _ => 'No se disparó el envío.',
            };
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          backgroundColor: AppColors.warning,
          duration: const Duration(seconds: 6),
          content: Text(mensaje),
        ));
        return;
      }

      final ref = res['request_id'];
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        backgroundColor: AppColors.success,
        duration: const Duration(seconds: 6),
        content: Text(
          'Envío de prueba disparado${ref == null ? '' : ' (ref. $ref)'}. '
          'Espera unos segundos y refresca para ver el resultado.',
        ),
      ));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        backgroundColor: Colors.red,
        content: Text('Error al forzar dispatch: $e'),
      ));
    }
  }

  Future<void> _onConfigureSchedule() async {
    if (!_ensureActive()) return;
    final connected =
        _sesiones.where((s) => s.status == WapiStatus.connected).toList();
    if (connected.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Necesitas al menos un bot conectado.'),
      ));
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => WapiScheduleConfigScreen(
        idTienda: _idTienda!,
        sesiones: connected,
        existente: _programacion,
      ),
    ));
    await _reloadData();
  }

  // ── Build ──────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final isWeb = MediaQuery.of(context).size.width >= 800;
    final showSendButton =
        !_loading && _error == null && _licencia?.isActive == true;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        leading: const AdminBackButton(color: Colors.white),
        title: const Text('Notificación a Clientes'),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Tutorial de esta pantalla',
            icon: const Icon(Icons.school_outlined),
            onPressed: _abrirTutorial,
          ),
          IconButton(
            tooltip: 'Refrescar',
            icon: const Icon(Icons.refresh),
            onPressed: _loading ? null : _bootstrap,
          ),
          if (isWeb && showSendButton)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: ElevatedButton.icon(
                key: _kEnvio,
                icon: const Icon(Icons.send),
                label: const Text('Enviar productos ahora'),
                onPressed: _onSendNow,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: AppColors.primary,
                  elevation: 0,
                ),
              ),
            ),
        ],
      ),
      endDrawer: const AdminDrawer(),
      floatingActionButton: (!isWeb && showSendButton)
          ? FloatingActionButton.extended(
              key: _kEnvio,
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
              icon: const Icon(Icons.send),
              label: const Text('Enviar ahora'),
              onPressed: _onSendNow,
            )
          : null,
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? _ErrorState(error: _error!, onRetry: _bootstrap)
              : _buildBody(isWeb),
    );
  }

  Widget _buildBody(bool isWeb) {
    // 0) No pudimos LEER la licencia (red o servidor caído). Eso NO significa
    //    "esta tienda no tiene el módulo": se ofrece reintentar, y jamás se le
    //    enseña la pantalla de venta a alguien que ya pagó.
    final errorLic = _errorLicencia;
    if (errorLic != null && _licencia == null) {
      return _ErrorState(
        error: '${errorLic.titulo}.\n${errorLic.explicacion}'
            '${errorLic.queHacer == null ? '' : '\n\n${errorLic.queHacer}'}',
        onRetry: _bootstrap,
      );
    }

    // 1) Sin licencia o estados terminales → oferta
    final lic = _licencia;
    if (lic == null ||
        lic.estado == WapiLicenciaEstado.rechazada ||
        lic.estado == WapiLicenciaEstado.vencida ||
        lic.estado == WapiLicenciaEstado.cancelada ||
        lic.vencida) {
      return _WapiLicenseOfferView(
        plan: _planVigente,
        licenciaPrevia: lic, // para mostrar contexto si fue rechazada/vencida
        onSolicitar: _onSolicitarLicencia,
      );
    }

    // 2) En verificación → pantalla bloqueada
    if (lic.isEnVerificacion) {
      return _WapiLicensePendingView(
        licencia: lic,
        onRefresh: _bootstrap,
      );
    }

    // 3) Activa → UI completa
    return RefreshIndicator(
      // `avisarFallo` para que un refresco fallido no se quede mudo: antes el
      // spinner se apagaba, la lista seguía vieja y no pasaba nada visible.
      onRefresh: () => _reloadData(avisarFallo: true),
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Fase 5 · portado de Stitch: el veredicto primero (bot conectado +
          // totales del día), y sólo después la licencia y las secciones.
          _buildCentroControl(isWeb),
          const SizedBox(height: 12),
          _buildBannerAtencion(),
          _LicenseBadge(licencia: lic),
          _SectionHeader(
            icon: Icons.smart_toy,
            title: 'Bots activos',
            subtitle: '${_sesiones.length} sesión(es) registrada(s)',
            action: TextButton.icon(
              onPressed: _onAddBot,
              icon: const Icon(Icons.add),
              label: const Text('Añadir bot'),
            ),
          ),
          const SizedBox(height: 8),
          KeyedSubtree(key: _kBots, child: _buildSesionesGrid(isWeb)),
          const SizedBox(height: 22),
          _SectionHeader(
            icon: Icons.schedule,
            title: 'Envío automático diario',
            subtitle: 'Configura una difusión diaria automática',
            action: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Diagnosticar envío automático',
                  icon: const Icon(Icons.bug_report, color: AppColors.warning),
                  onPressed: _onDebugDispatch,
                ),
                TextButton.icon(
                  onPressed: _onConfigureSchedule,
                  icon: const Icon(Icons.settings),
                  label: Text(_programacion == null ? 'Configurar' : 'Editar'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          KeyedSubtree(key: _kProgramacion, child: _buildProgramacionCard()),
          const SizedBox(height: 22),
          _SectionHeader(
            icon: Icons.notifications_active_outlined,
            title: 'Avisos de agotado',
            subtitle: 'Avisa a tus grupos cuando un producto llega a stock 0',
            action: _agotadoNoDisponible
                ? null
                : IconButton(
                    tooltip: 'Actualizar',
                    icon: const Icon(Icons.refresh, size: 20),
                    color: AppColors.textSecondary,
                    onPressed: () {
                      setState(() => _agotadoCargando = true);
                      _cargarAgotado();
                    },
                  ),
          ),
          const SizedBox(height: 8),
          KeyedSubtree(key: _kAgotado, child: _buildAgotadoCard()),
          const SizedBox(height: 22),
          _SectionHeader(
            icon: _hayEnvioActivo ? Icons.podcasts : Icons.history,
            title: _hayEnvioActivo ? 'Envío en progreso' : 'Envíos recientes',
            subtitle: _hayEnvioActivo
                ? 'Actualizándose automáticamente cada 8 segundos'
                : 'Toca un envío para ver el detalle por destino',
            action: _hayEnvioActivo
                ? const _PuntoVivo()
                : IconButton(
                    tooltip: 'Actualizar',
                    icon: const Icon(Icons.refresh, size: 20),
                    color: AppColors.textSecondary,
                    onPressed: _refrescarLogs,
                  ),
          ),
          const SizedBox(height: 8),
          KeyedSubtree(key: _kHistorial, child: _buildLogsList()),
          const SizedBox(height: 100),
        ],
      ),
    );
  }

  /// Hero del bot + KPIs del día (diseño "Centro de control" de Stitch).
  ///
  /// Si falló alguna sección al cargar, se avisa AQUÍ, encima de los datos que
  /// sí llegaron, en vez de sustituir toda la pantalla por un error: el usuario
  /// conserva los bots y la programación que ya tenía.
  Widget _buildCentroControl(bool isWeb) {
    final principal = _sesiones.isEmpty
        ? null
        : _sesiones.firstWhere(
            (s) => s.status == WapiStatus.connected,
            orElse: () => _sesiones.first,
          );
    final fallo = _fallos.hayFallos ? _fallos.principal : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (principal != null) ...[
          WapiHeroBot(
            nombre: principal.nombre,
            telefono: principal.phoneNumber,
            estadoLabel: principal.status.label,
            estadoColor: principal.status.color,
            ultimaSenal: principal.lastStatusAt,
            vinculado: principal.estaVinculado,
            onSalud: () => _showHealth(principal),
          ),
          const SizedBox(height: 10),
        ],
        WapiKpiGrid(
          resumen: WapiResumenHoy.desdeTandas(_tandas),
          columnas: isWeb ? 4 : 2,
        ),
        if (fallo != null) ...[
          const SizedBox(height: 10),
          WapiTiraFallo(
            titulo: fallo.titulo,
            cuerpo: fallo.explicacion,
            detalle: fallo.detalle,
            onReintentar: fallo.reintentable
                ? () => _reloadData(avisarFallo: true)
                : null,
          ),
        ],
      ],
    );
  }

  Widget _buildBannerAtencion() {
    final s = _sesionQueUrge;
    if (s == null) return const SizedBox.shrink();
    // `scanQr` sólo significa "hay que vincular" cuando NO hay teléfono
    // guardado. Si el bot ya estaba vinculado, `scanQr` es un estado de paso
    // mientras restaura la sesión: se reconecta, no se reescanea nada.
    final esQr = s.status == WapiStatus.scanQr && !s.estaVinculado;
    final sinEntregar = _mensajesSinEntregar;

    final String mensaje;
    if (esQr) {
      mensaje = 'Escanea el QR con el WhatsApp del negocio para poder '
          'difundir. Sin eso, los envíos no salen.';
    } else if (s.puedeReconectarSinQr) {
      mensaje = 'El bot ya está vinculado a tu teléfono, así que no hay que '
          'escanear nada: se reconecta solo con la sesión guardada.'
          '${sinEntregar > 0 ? ' Hay $sinEntregar mensaje(s) en cola esperando.' : ''}';
    } else if (!s.watchdogEnabled) {
      mensaje = 'La reconexión automática está desactivada para este bot: hay '
          'que reconectarlo a mano.';
    } else if (sinEntregar > 0) {
      mensaje = sinEntregar == 1
          ? 'Hay 1 mensaje en cola que no va a salir hasta que lo reconectes. '
              'El sistema lo intenta reconectar solo cada 5 minutos.'
          : 'Hay $sinEntregar mensajes en cola que no van a salir hasta que lo '
              'reconectes. El sistema lo intenta reconectar solo cada 5 minutos.';
    } else {
      mensaje = 'Los envíos no saldrán hasta que lo reconectes. El sistema lo '
          'intenta reconectar solo cada 5 minutos.';
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: _BannerAtencion(
        titulo: esQr ? 'Falta vincular tu bot' : 'Tu bot está desconectado',
        mensaje: mensaje,
        accionLabel: esQr ? 'Mostrar QR para vincular' : 'Reconectar ahora',
        onAccion: () => _onSessionAction(s, esQr ? 'qr' : 'recover'),
        onDetalles: () => _showDetails(s),
      ),
    );
  }

  Widget _buildSesionesGrid(bool isWeb) {
    if (_sesiones.isEmpty) {
      return _EmptyCard(
        icon: Icons.smart_toy_outlined,
        title: 'Aún no tienes bots',
        subtitle:
            'Crea un bot, escanea el QR con tu WhatsApp y empieza a difundir.',
        action: ElevatedButton.icon(
          onPressed: _onAddBot,
          icon: const Icon(Icons.add),
          label: const Text('Crear primer bot'),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primary,
            foregroundColor: Colors.white,
          ),
        ),
      );
    }
    if (isWeb) {
      // Wrap en vez de GridView: los cards crecen a su contenido, así no se
      // recortan cuando el nombre/session-id ocupan más de una línea.
      return LayoutBuilder(
        builder: (context, constraints) {
          const spacing = 12.0;
          const minCardWidth = 440.0;
          final maxW = constraints.maxWidth;
          var cols = ((maxW + spacing) / (minCardWidth + spacing)).floor();
          if (cols < 1) cols = 1;
          if (cols > _sesiones.length) cols = _sesiones.length;
          final cardWidth = (maxW - spacing * (cols - 1)) / cols;
          return Wrap(
            spacing: spacing,
            runSpacing: spacing,
            children: _sesiones
                .map((s) => SizedBox(
                      width: cardWidth,
                      child: WapiSessionCard(
                        session: s,
                        mensajesEnEspera: _mensajesSinEntregar,
                        onAction: (a) => _onSessionAction(s, a),
                      ),
                    ))
                .toList(),
          );
        },
      );
    }
    return Column(
      children: _sesiones
          .map((s) => Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: WapiSessionCard(
                  session: s,
                  mensajesEnEspera: _mensajesSinEntregar,
                  onAction: (a) => _onSessionAction(s, a),
                ),
              ))
          .toList(),
    );
  }

  Widget _buildProgramacionCard() {
    final p = _programacion;
    if (p == null) {
      return _EmptyCard(
        icon: Icons.schedule_outlined,
        title: 'Sin programación configurada',
        subtitle:
            'Elige hora, productos y destinatarios para activar el envío automático diario.',
        action: ElevatedButton.icon(
          onPressed: _onConfigureSchedule,
          icon: const Icon(Icons.add),
          label: const Text('Configurar'),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primary,
            foregroundColor: Colors.white,
          ),
        ),
      );
    }
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: AppColors.primary.withOpacity(0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
                p.activa ? Icons.play_circle_fill : Icons.pause_circle_filled,
                color: p.activa ? AppColors.success : AppColors.textLight,
                size: 32),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(p.nombre,
                    style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14.5,
                        color: AppColors.textPrimary)),
                const SizedBox(height: 2),
                Text(
                  'Hora: ${p.horaEnvio.format(context)} • '
                  '${p.productIds.length} producto(s) • '
                  '${p.destinatarioIds.length} destino(s)',
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.textSecondary),
                ),
                if (p.soloDisponibles) ...[
                  const SizedBox(height: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: const [
                      Icon(Icons.inventory_2,
                          size: 13, color: AppColors.success),
                      SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          'Sólo productos con stock disponible',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: AppColors.success,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                if (p.nextRunAt != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    'Próximo envío: ${_formatNextRun(p.nextRunAt!)} '
                    '(${p.timezone})',
                    style: const TextStyle(
                        fontSize: 11, color: AppColors.textLight),
                  ),
                ],
              ],
            ),
          ),
          Switch(
            value: p.activa,
            activeColor: AppColors.success,
            onChanged: (v) async {
              if (!_ensureActive()) return;
              // Escritura que puede fallar. Sin este try, el Switch volvía a su
              // posición y el usuario se quedaba creyendo que había apagado la
              // difusión cuando en realidad seguía programada.
              try {
                await _service.setProgramacionActiva(p.id, v);
              } catch (e) {
                if (!mounted) return;
                _aviso(
                  'No se pudo ${v ? 'activar' : 'desactivar'} la difusión '
                  'automática. Comprueba la conexión e inténtalo otra vez.',
                  color: AppColors.error,
                );
                return;
              }
              await _reloadData(avisarFallo: true);
            },
          ),
        ],
      ),
    );
  }

  /// Formatea `nextRunAt` (UTC en el modelo) a la zona local del dispositivo
  /// en un formato legible — la zona IANA en la que se programó se muestra
  /// aparte para que el usuario entienda la correspondencia.
  String _formatNextRun(DateTime utc) {
    final local = utc.toLocal();
    // Sin locale: evita depender de initializeDateFormatting, que no se llama
    // en ningún sitio del proyecto.
    return DateFormat('dd/MM/yyyy HH:mm').format(local);
  }

  /// Reanuda una tanda que quedó a medias: manda al backend sólo los ids de
  /// log sin entregar. El backend reutiliza esas filas, así que la tanda se
  /// completa en el historial en vez de duplicarse.
  Future<void> _reanudarTanda(WapiEnvioTanda tanda) async {
    if (!_ensureActive()) return;
    final idSesion = tanda.idSesion;
    final pendientes = tanda.logIdsSinEnviar;
    if (idSesion == null || pendientes.isEmpty) return;

    final messenger = ScaffoldMessenger.of(context);
    final sesion = _sesionDeTanda(tanda);
    try {
      final res = await _service.resumeTanda(
        idSesion: idSesion,
        logIds: pendientes,
        // Todos los productos de la tanda, no sólo los pendientes: así el
        // resumen final vuelve a listar el catálogo completo.
        summaryProductIds: tanda.productos,
        // El alcance se guardó en cada fila del log: reanudar con otro alcance
        // cambiaría qué productos son «las mismas» filas de la tanda.
        idAlmacen: tanda.idAlmacen,
        idUbicacion: tanda.idUbicacion,
      );
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(
        content: Text(
          (res['message'] as String?) ??
              'Reintentando ${pendientes.length} mensaje(s)…',
        ),
        backgroundColor: AppColors.success,
        action: _accionVerEstado(res, sesion),
      ));
      // El backend ya devolvió los logs a `pendiente`; refrescamos para que la
      // tanda vuelva a "en curso" y arranque el auto-refresh.
      await _refrescarLogs();
    } catch (e) {
      if (!mounted) return;
      _mostrarErrorReanudacion(e, sesion);
    }
  }

  Widget _buildLogsList() {
    if (_tandas.isEmpty) {
      return _EmptyCard(
        icon: Icons.inbox_outlined,
        title: 'Todavía no has difundido nada',
        subtitle: 'Cuando envíes productos verás aquí cada envío con su '
            'resultado, y podrás reintentar los que no lleguen.',
        action: ElevatedButton.icon(
          onPressed: _onSendNow,
          icon: const Icon(Icons.send_rounded),
          label: const Text('Enviar productos ahora'),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primary,
            foregroundColor: Colors.white,
          ),
        ),
      );
    }

    // La tanda en curso va primero y destacada. `agrupar` ya devuelve las
    // tandas de más reciente a más antigua, así que basta con subir la activa
    // al tope si no lo estuviera.
    final ahora = DateTime.now();
    final orden = [..._tandas];
    final iActiva = orden
        .indexWhere((t) => t.estadoPara(ahora) == WapiTandaEstado.enCurso);
    if (iActiva > 0) {
      orden.insert(0, orden.removeAt(iActiva));
    }

    return Column(
      children: [
        for (final t in orden)
          WapiEnvioTandaCard(
            key: ValueKey(t.id),
            tanda: t,
            destacada: t.estadoPara(ahora) == WapiTandaEstado.enCurso,
            etiquetas: _etiquetasChat,
            productoNombre: (id) => id == null
                ? 'Producto'
                : (_nombresProducto[id] ?? 'Producto #$id'),
            onReanudar: _reanudarTanda,
            // Permite reconectar el bot desde la propia tarjeta cuando el
            // motivo del corte fue la sesión caída: reintentar sin reconectar
            // volvería a fallar.
            onReconectar: _sesionDeTanda(t) == null
                ? null
                : () => _reconectar(_sesionDeTanda(t)!),
          ),
      ],
    );
  }

  /// Sesión asociada a una tanda (por el `id_sesion` de sus logs).
  WapiSession? _sesionDeTanda(WapiEnvioTanda tanda) {
    final idSesion = tanda.idSesion;
    if (idSesion == null) return null;
    for (final s in _sesiones) {
      if (s.id == idSesion) return s;
    }
    return null;
  }

  /// Acción "Ver estado" de la snackbar de reanudación, sólo si el backend
  /// tuvo que tocar la sesión para aceptar el envío.
  SnackBarAction? _accionVerEstado(
    Map<String, dynamic> res,
    WapiSession? sesion,
  ) {
    if (sesion == null || res['sesion_estado_openwa'] == null) return null;
    return SnackBarAction(
      label: 'Ver estado',
      textColor: Colors.white,
      onPressed: () => _showDetails(sesion),
    );
  }

  /// Error al reanudar, traducido. Si el origen es la sesión, ofrece
  /// reconectar en el sitio.
  void _mostrarErrorReanudacion(Object e, WapiSession? sesion) {
    final messenger = ScaffoldMessenger.of(context);
    final diag = diagnosticarExcepcion(e);
    messenger.showSnackBar(SnackBar(
      backgroundColor: diag.color,
      duration: const Duration(seconds: 8),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(diag.titulo,
              style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          Text(diag.queHacer ?? diag.explicacion,
              style: const TextStyle(fontSize: 12.5)),
        ],
      ),
      action: (diag.requiereReconectar && sesion != null)
          ? SnackBarAction(
              label: 'Reconectar',
              textColor: Colors.white,
              onPressed: () => _reconectar(sesion),
            )
          : null,
    ));
  }
}

// =========================================================================
// Sub-widgets
// =========================================================================

/// Vista para usuarios sin licencia activa o con licencia terminal.
class _WapiLicenseOfferView extends StatelessWidget {
  final WapiLicenciaPlan? plan;
  final WapiLicencia? licenciaPrevia;
  final VoidCallback onSolicitar;
  const _WapiLicenseOfferView({
    required this.plan,
    required this.licenciaPrevia,
    required this.onSolicitar,
  });

  @override
  Widget build(BuildContext context) {
    if (plan == null) {
      return _ErrorState(
        error: 'No hay planes disponibles en este momento. '
            'Contacta al soporte.',
        onRetry: onSolicitar,
      );
    }
    final p = plan!;
    final esGratis = p.esPruebaGratis;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (licenciaPrevia != null) _PreviousLicenseNotice(licenciaPrevia!),
          if (licenciaPrevia != null) const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              gradient: AppColors.primaryGradient,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.campaign,
                        color: Colors.white, size: 32),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        p.denominacion,
                        style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 18),
                      ),
                    ),
                    if (esGratis)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: const Text(
                          'GRATIS',
                          style: TextStyle(
                              color: AppColors.primary,
                              fontWeight: FontWeight.w800,
                              fontSize: 11),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                if (p.descripcion != null && p.descripcion!.isNotEmpty)
                  Text(
                    p.descripcion!,
                    style: const TextStyle(
                        color: Colors.white70, fontSize: 13),
                  ),
                const SizedBox(height: 14),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      esGratis
                          ? 'US\$0.00'
                          : 'US\$${p.precioVigente.toStringAsFixed(2)}',
                      style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                          fontSize: 28),
                    ),
                    const SizedBox(width: 6),
                    const Padding(
                      padding: EdgeInsets.only(bottom: 5),
                      child: Text('/mes',
                          style: TextStyle(
                              color: Colors.white70, fontSize: 13)),
                    ),
                  ],
                ),
                if (esGratis && p.precioMensual > 0) ...[
                  const SizedBox(height: 2),
                  Text(
                    'Precio normal: US\$${p.precioMensual.toStringAsFixed(2)} — '
                    'gratis durante el periodo de prueba',
                    style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 11,
                        fontStyle: FontStyle.italic),
                  ),
                ],
                const SizedBox(height: 6),
                Text(
                  'Duración: ${p.duracionMesesDefault} mes(es)',
                  style: const TextStyle(
                      color: Colors.white70, fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          _BulletItem(
              icon: Icons.smart_toy,
              text: 'Crea bots de WhatsApp y conéctalos por QR.'),
          _BulletItem(
              icon: Icons.send,
              text: 'Envío manual de catálogos a contactos y grupos.'),
          _BulletItem(
              icon: Icons.schedule,
              text: 'Envío automático diario programable.'),
          _BulletItem(
              icon: Icons.history,
              text: 'Historial completo de mensajes enviados.'),
          const SizedBox(height: 18),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.warning.withOpacity(0.08),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                  color: AppColors.warning.withOpacity(0.4), width: 1),
            ),
            child: const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline,
                    color: AppColors.warning, size: 20),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Al solicitar, tu licencia quedará en verificación hasta '
                    'que el equipo de soporte la acredite. Normalmente esto '
                    'toma menos de 24 horas.',
                    style: TextStyle(
                        fontSize: 12.5, color: AppColors.textPrimary),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          ElevatedButton.icon(
            onPressed: onSolicitar,
            icon: const Icon(Icons.rocket_launch),
            label: Text(
              esGratis ? 'Activar prueba gratis' : 'Adquirir licencia',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
          ),
        ],
      ),
    );
  }
}

/// Tarjeta de aviso cuando hay una licencia previa (rechazada / vencida).
class _PreviousLicenseNotice extends StatelessWidget {
  final WapiLicencia licencia;
  const _PreviousLicenseNotice(this.licencia);

  @override
  Widget build(BuildContext context) {
    Color color;
    IconData icon;
    String title;
    String? subtitle;
    switch (licencia.estado) {
      case WapiLicenciaEstado.rechazada:
        color = Colors.red;
        icon = Icons.cancel_outlined;
        title = 'Tu solicitud anterior fue rechazada';
        subtitle = licencia.notas;
        break;
      case WapiLicenciaEstado.vencida:
        color = AppColors.warning;
        icon = Icons.event_busy_outlined;
        title = 'Tu licencia anterior venció';
        subtitle = licencia.fechaFin == null
            ? null
            : 'El ${DateFormat('dd/MM/yyyy').format(licencia.fechaFin!.toLocal())}';
        break;
      case WapiLicenciaEstado.cancelada:
        color = AppColors.textLight;
        icon = Icons.block_outlined;
        title = 'Tu licencia anterior fue cancelada';
        subtitle = licencia.notas;
        break;
      default:
        // Si la licencia "activa" venció por fecha
        color = AppColors.warning;
        icon = Icons.event_busy_outlined;
        title = 'Tu licencia venció';
        subtitle = licencia.fechaFin == null
            ? null
            : 'El ${DateFormat('dd/MM/yyyy').format(licencia.fechaFin!.toLocal())}';
    }
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withOpacity(0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withOpacity(0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title,
                    style: TextStyle(
                        color: color, fontWeight: FontWeight.w700)),
                if (subtitle != null && subtitle.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(subtitle,
                      style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.textSecondary)),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Vista de licencia en verificación (bloquea toda la feature).
class _WapiLicensePendingView extends StatelessWidget {
  final WapiLicencia licencia;
  final VoidCallback onRefresh;
  const _WapiLicensePendingView({
    required this.licencia,
    required this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    final dfmt = DateFormat('dd/MM/yyyy HH:mm');
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 24),
          Center(
            child: Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: AppColors.warning.withOpacity(0.12),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.hourglass_top,
                  color: AppColors.warning, size: 56),
            ),
          ),
          const SizedBox(height: 18),
          const Text(
            'Solicitud en revisión',
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w800,
                color: AppColors.textPrimary),
          ),
          const SizedBox(height: 8),
          const Text(
            'Te notificaremos cuando tu licencia quede acreditada. '
            'Normalmente esto toma menos de 24 horas.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
          ),
          const SizedBox(height: 22),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              children: [
                _kv('Plan',
                    licencia.plan?.denominacion ?? 'WAPI'),
                _kv('Solicitada',
                    dfmt.format(licencia.fechaSolicitud.toLocal())),
                _kv('Duración', '${licencia.duracionMeses} mes(es)'),
                _kv(
                    'Monto',
                    licencia.montoPagado == 0
                        ? 'Gratis (prueba)'
                        : 'US\$${licencia.montoPagado.toStringAsFixed(2)}'),
                if (licencia.referenciaPago != null &&
                    licencia.referenciaPago!.isNotEmpty)
                  _kv('Referencia pago', licencia.referenciaPago!),
              ],
            ),
          ),
          const SizedBox(height: 18),
          ElevatedButton.icon(
            onPressed: onRefresh,
            icon: const Icon(Icons.refresh),
            label: const Text('Refrescar estado'),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 12),
            ),
          ),
        ],
      ),
    );
  }

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 110,
              child: Text(k,
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.textSecondary)),
            ),
            Expanded(
              child: Text(v,
                  style: const TextStyle(
                      fontSize: 13,
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w600)),
            ),
          ],
        ),
      );
}

/// Badge superior mostrado cuando la licencia está activa.
class _LicenseBadge extends StatelessWidget {
  final WapiLicencia licencia;
  const _LicenseBadge({required this.licencia});

  @override
  Widget build(BuildContext context) {
    final dias = licencia.diasRestantes;
    final nombrePlan = licencia.plan?.denominacion ?? 'Licencia WAPI';
    final showAlerta = dias != null && dias <= 7;
    final dfmt = DateFormat('dd/MM/yyyy');

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        gradient: AppColors.primaryGradient,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          const Icon(Icons.verified, color: Colors.white, size: 28),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '$nombrePlan activa',
                  style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: Colors.white),
                ),
                const SizedBox(height: 2),
                Text(
                  licencia.fechaFin == null
                      ? 'Sin fecha de vencimiento.'
                      : dias != null && dias > 0
                          ? 'Vence el ${dfmt.format(licencia.fechaFin!.toLocal())} '
                              '($dias día(s) restantes)'
                          : 'Vence hoy (${dfmt.format(licencia.fechaFin!.toLocal())})',
                  style: TextStyle(
                      fontSize: 12,
                      color: showAlerta
                          ? Colors.yellow.shade100
                          : Colors.white70,
                      fontWeight: showAlerta
                          ? FontWeight.w600
                          : FontWeight.normal),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _BulletItem extends StatelessWidget {
  final IconData icon;
  final String text;
  const _BulletItem({required this.icon, required this.text});
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Icon(icon, color: AppColors.primary, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(text,
                style: const TextStyle(
                    fontSize: 13.5, color: AppColors.textPrimary)),
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? action;
  const _SectionHeader({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.action,
  });
  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Icon(icon, color: AppColors.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title,
                  style: const TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary)),
              Text(subtitle,
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.textSecondary)),
            ],
          ),
        ),
        if (action != null) action!,
      ],
    );
  }
}

/// Punto rojo pulsante estilo "LIVE": indica que la vista se está
/// actualizando sola porque hay un envío corriendo.
class _PuntoVivo extends StatefulWidget {
  const _PuntoVivo();
  @override
  State<_PuntoVivo> createState() => _PuntoVivoState();
}

class _PuntoVivoState extends State<_PuntoVivo>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: AppColors.info.withOpacity(0.10),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          FadeTransition(
            opacity: Tween(begin: 0.35, end: 1.0).animate(
              CurvedAnimation(parent: _c, curve: Curves.easeInOut),
            ),
            child: Container(
              width: 8,
              height: 8,
              decoration: const BoxDecoration(
                color: AppColors.info,
                shape: BoxShape.circle,
              ),
            ),
          ),
          const SizedBox(width: 6),
          const Text(
            'EN VIVO',
            style: TextStyle(
              fontSize: 9.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.5,
              color: AppColors.info,
            ),
          ),
        ],
      ),
    );
  }
}

class _BannerAtencion extends StatelessWidget {
  final String titulo;
  final String mensaje;
  final String accionLabel;
  final VoidCallback onAccion;
  final VoidCallback onDetalles;

  const _BannerAtencion({
    required this.titulo,
    required this.mensaje,
    required this.accionLabel,
    required this.onAccion,
    required this.onDetalles,
  });

  @override
  Widget build(BuildContext context) {
    const color = AppColors.warning;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: color.withOpacity(0.07),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withOpacity(0.35)),
      ),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: color.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: const Icon(Icons.warning_amber_rounded,
                    color: color, size: 21),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      titulo,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      mensaje,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textPrimary,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: onAccion,
                  icon: const Icon(Icons.refresh, size: 19),
                  label: Text(accionLabel),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                    minimumSize: const Size(0, 44),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    textStyle: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: onDetalles,
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 44),
                  foregroundColor: AppColors.textSecondary,
                ),
                child: const Text('Detalles'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _EmptyCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? action;
  const _EmptyCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.action,
  });
  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 56, color: AppColors.textLight),
          const SizedBox(height: 12),
          Text(title,
              style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary)),
          const SizedBox(height: 4),
          Text(subtitle,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontSize: 12.5, color: AppColors.textSecondary)),
          if (action != null) ...[
            const SizedBox(height: 12),
            action!,
          ],
        ],
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  final String error;
  final VoidCallback onRetry;
  const _ErrorState({required this.error, required this.onRetry});
  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, color: AppColors.error, size: 64),
            const SizedBox(height: 14),
            Text(error,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.textSecondary)),
            const SizedBox(height: 14),
            ElevatedButton.icon(
              icon: const Icon(Icons.refresh),
              label: const Text('Reintentar'),
              onPressed: onRetry,
            ),
          ],
        ),
      ),
    );
  }
}

/// Diálogo de diagnóstico del dispatcher de envío automático.
///
/// Muestra:
///   * Si los secretos de Vault están presentes.
///   * Si el cron job pg_cron está registrado y su última ejecución.
///   * Estado actual de la programación (next_run_at, last_run_at, timezone,
///     overdue, etc.).
///   * Últimas respuestas HTTP que pg_net hizo hacia la edge function.
///   * Botón para FORZAR un envío ahora (ignora next_run_at).
class _DispatchDebugDialog extends StatefulWidget {
  final Map<String, dynamic> snapshot;
  final Future<void> Function()? onForce;
  final Future<Map<String, dynamic>> Function() onRefresh;
  const _DispatchDebugDialog({
    required this.snapshot,
    required this.onForce,
    required this.onRefresh,
  });

  @override
  State<_DispatchDebugDialog> createState() => _DispatchDebugDialogState();
}

class _DispatchDebugDialogState extends State<_DispatchDebugDialog> {
  late Map<String, dynamic> _snap;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _snap = widget.snapshot;
  }

  Future<void> _refresh() async {
    setState(() => _busy = true);
    try {
      final s = await widget.onRefresh();
      if (!mounted) return;
      setState(() => _snap = s);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error: $e'), backgroundColor: Colors.red),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _force() async {
    if (widget.onForce == null) return;
    setState(() => _busy = true);
    try {
      await widget.onForce!();
      // Tras forzar, refrescamos con un pequeño delay para alcanzar el response
      await Future.delayed(const Duration(seconds: 4));
      // El usuario puede haber cerrado el diálogo en esos 4 s: sin esta guarda,
      // `_refresh` hacía `setState` sobre un State muerto.
      if (!mounted) return;
      await _refresh();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Convierte a Map sin romper. El RPC devuelve jsonb y no hay garantía de que
  /// `cron_job`/`programacion` vengan como objeto: un cast directo en `build`
  /// lanzaba una excepción de tipo y dejaba el diálogo en rojo.
  static Map<String, dynamic>? _mapa(dynamic v) =>
      v is Map ? Map<String, dynamic>.from(v) : null;

  /// Igual, para listas de objetos (se descartan las entradas que no sean Map).
  static List<Map<String, dynamic>> _listaMapas(dynamic v) => v is List
      ? v
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(growable: false)
      : const [];

  void _copyJson() {
    final pretty = const JsonEncoder.withIndent('  ').convert(_snap);
    Clipboard.setData(ClipboardData(text: pretty));
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('JSON copiado al portapapeles'),
      duration: Duration(seconds: 2),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final vaultUrl = _snap['vault_url_present'] == true;
    final vaultTok = _snap['vault_token_present'] == true;
    final cronJob = _mapa(_snap['cron_job']);
    final prog = _mapa(_snap['programacion']);
    final http = _listaMapas(_snap['last_http_responses']);
    final runs = _listaMapas(_snap['last_cron_runs']);
    final dbNow = _snap['db_now']?.toString() ?? '—';

    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720, maxHeight: 720),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.bug_report, color: AppColors.warning),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text('Diagnóstico envío automático',
                        style: TextStyle(
                            fontSize: 17, fontWeight: FontWeight.w700)),
                  ),
                  IconButton(
                    tooltip: 'Copiar JSON',
                    icon: const Icon(Icons.copy, size: 20),
                    onPressed: _copyJson,
                  ),
                  IconButton(
                    tooltip: 'Refrescar',
                    icon: const Icon(Icons.refresh, size: 20),
                    onPressed: _busy ? null : _refresh,
                  ),
                ],
              ),
              const Divider(),
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _kvRow('Hora del servidor (UTC)', dbNow),
                      const SizedBox(height: 8),
                      _DebugCheck(
                        label: 'Vault: wapi_supabase_url',
                        ok: vaultUrl,
                        hint:
                            'Si falla, la migración 20260527_wapi_dispatch_vault no se aplicó.',
                      ),
                      _DebugCheck(
                        label: 'Vault: wapi_service_role_key',
                        ok: vaultTok,
                        hint:
                            'Si falla, la migración 20260527_wapi_dispatch_vault no se aplicó.',
                      ),
                      _DebugCheck(
                        label: 'pg_cron job "wapi_dispatch_diario"',
                        ok: cronJob != null,
                        hint: cronJob == null
                            ? 'El cron NO está registrado. Reaplica la migración 20260525_wapi_notifications.'
                            : 'schedule=${cronJob['schedule']} active=${cronJob['active']}',
                      ),
                      const SizedBox(height: 12),
                      const Text('Programación actual',
                          style:
                              TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                      const SizedBox(height: 4),
                      if (prog == null)
                        const Text('No hay programación configurada para esta tienda.',
                            style:
                                TextStyle(color: AppColors.textSecondary, fontSize: 12))
                      else ...[
                        _kvRow('ID', '${prog['id']}'),
                        _kvRow('Activa', '${prog['activa']}'),
                        _kvRow('Hora envío', '${prog['hora_envio']}'),
                        _kvRow('Timezone', '${prog['timezone']}'),
                        _kvRow('next_run_at (UTC)', '${prog['next_run_at']}'),
                        _kvRow('next_run_at (local TZ)',
                            '${prog['next_run_at_local']}'),
                        _kvRow('last_run_at', '${prog['last_run_at'] ?? '—'}'),
                        _kvRow('overdue (ya debió ejecutarse)',
                            '${prog['overdue']}'),
                        _kvRow('Sesión bot status', '${prog['sesion_status']}',
                            warnIf: prog['sesion_status'] != 'CONNECTED'),
                        _kvRow('Productos', '${prog['productos']}'),
                        _kvRow('Destinatarios', '${prog['destinatarios']}'),
                      ],
                      const SizedBox(height: 14),
                      const Text('Últimas corridas del cron',
                          style:
                              TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                      const SizedBox(height: 4),
                      if (runs.isEmpty)
                        const Text(
                          'Sin corridas. ¿pg_cron está habilitado en este proyecto Supabase?',
                          style: TextStyle(
                              color: AppColors.textSecondary, fontSize: 12),
                        )
                      else
                        ...runs.take(5).map((r) => _runTile(r as Map)),
                      const SizedBox(height: 14),
                      const Text('Últimas respuestas HTTP (pg_net → edge)',
                          style:
                              TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                      const SizedBox(height: 4),
                      if (http.isEmpty)
                        const Text('Aún sin respuestas registradas.',
                            style: TextStyle(
                                color: AppColors.textSecondary, fontSize: 12))
                      else
                        ...http.take(5).map((r) => _httpTile(r as Map)),
                    ],
                  ),
                ),
              ),
              const Divider(),
              Row(
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Cerrar'),
                  ),
                  const Spacer(),
                  ElevatedButton.icon(
                    icon: _busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white),
                          )
                        : const Icon(Icons.flash_on),
                    label: const Text('Forzar dispatch ahora'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.warning,
                      foregroundColor: Colors.white,
                    ),
                    onPressed:
                        (widget.onForce == null || _busy) ? null : _force,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _kvRow(String k, String v, {bool warnIf = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 170,
            child: Text(k,
                style: const TextStyle(
                    fontSize: 12, color: AppColors.textSecondary)),
          ),
          Expanded(
            child: Text(v,
                style: TextStyle(
                    fontSize: 12,
                    color: warnIf ? Colors.red : AppColors.textPrimary,
                    fontWeight:
                        warnIf ? FontWeight.w700 : FontWeight.w500,
                    fontFamily: 'monospace')),
          ),
        ],
      ),
    );
  }

  Widget _runTile(Map r) {
    final status = r['status']?.toString() ?? '—';
    final ok = status == 'succeeded';
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 3),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: (ok ? AppColors.success : Colors.red).withOpacity(0.06),
        border: Border.all(
            color: (ok ? AppColors.success : Colors.red).withOpacity(0.3)),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(ok ? Icons.check_circle : Icons.error,
                size: 14, color: ok ? AppColors.success : Colors.red),
            const SizedBox(width: 6),
            Text('$status  •  ${r['start_time'] ?? '—'}',
                style: const TextStyle(fontSize: 11, fontFamily: 'monospace')),
          ]),
          if ((r['return_message'] ?? '').toString().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2, left: 20),
              child: Text(r['return_message'].toString(),
                  style: const TextStyle(
                      fontSize: 10.5,
                      color: AppColors.textSecondary,
                      fontFamily: 'monospace')),
            ),
        ],
      ),
    );
  }

  Widget _httpTile(Map r) {
    final code = r['status_code'];
    final ok = code is num && code >= 200 && code < 300;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 3),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: (ok ? AppColors.success : Colors.red).withOpacity(0.06),
        border: Border.all(
            color: (ok ? AppColors.success : Colors.red).withOpacity(0.3)),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(ok ? Icons.check_circle : Icons.error,
                size: 14, color: ok ? AppColors.success : Colors.red),
            const SizedBox(width: 6),
            Text('HTTP $code  •  id=${r['id']}  •  ${r['created'] ?? '—'}',
                style: const TextStyle(fontSize: 11, fontFamily: 'monospace')),
          ]),
          if ((r['error_msg'] ?? '').toString().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2, left: 20),
              child: Text('error: ${r['error_msg']}',
                  style: const TextStyle(
                      fontSize: 10.5,
                      color: Colors.red,
                      fontFamily: 'monospace')),
            ),
          if ((r['content'] ?? '').toString().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2, left: 20),
              child: Text(r['content'].toString(),
                  style: const TextStyle(
                      fontSize: 10.5,
                      color: AppColors.textSecondary,
                      fontFamily: 'monospace')),
            ),
        ],
      ),
    );
  }
}

class _DebugCheck extends StatelessWidget {
  final String label;
  final bool ok;
  final String? hint;
  const _DebugCheck({required this.label, required this.ok, this.hint});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(ok ? Icons.check_circle : Icons.cancel,
              color: ok ? AppColors.success : Colors.red, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(label,
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w600)),
                if (hint != null && hint!.isNotEmpty)
                  Text(hint!,
                      style: const TextStyle(
                          fontSize: 11, color: AppColors.textSecondary)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
