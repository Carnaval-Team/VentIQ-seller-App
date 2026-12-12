import 'dart:async';
import '../money/offline_readiness.dart';
import 'connectivity_service.dart';
import 'auto_sync_service.dart';
import 'user_preferences_service.dart';
import 'reauthentication_service.dart';
import 'network_request_queue.dart';
import 'store_config_service.dart';
import 'offline_license_service.dart';
import 'subscription_guard_service.dart';
import 'session_refresh_service.dart';
import 'mandatory_update_gate.dart';

/// Gestor inteligente del modo offline
/// Coordina la activación automática del modo offline y la sincronización automática
/// basándose en el estado de conectividad
class SmartOfflineManager {
  static final SmartOfflineManager _instance = SmartOfflineManager._internal();
  factory SmartOfflineManager() => _instance;
  SmartOfflineManager._internal();

  final ConnectivityService _connectivityService = ConnectivityService();
  final AutoSyncService _autoSyncService = AutoSyncService();
  final UserPreferencesService _userPreferencesService =
      UserPreferencesService();
  final ReauthenticationService _reauthService = ReauthenticationService();

  StreamSubscription<bool>? _connectivitySubscription;
  StreamSubscription<ConnectivityEvent>? _connectivityEventSubscription;
  StreamSubscription<AutoSyncEvent>? _autoSyncEventSubscription;

  bool _isInitialized = false;
  bool _wasOfflineModeManuallyEnabled = false;
  DateTime? _lastAutoActivation;

  bool _connectionLostDialogPending = false;
  bool _connectionRestoredDialogPending = false;
  DateTime? _lastNetworkFailureReport;
  bool? _lastHandledConnectionStatus;

  // Configuración
  static const Duration _connectionLostThreshold = Duration(
    seconds: 3,
  ); // Reducido de 10s a 3s para activación más rápida

  /// Espera antes de reaccionar a reconexión (evita flapping Wi‑Fi).
  static const Duration _connectionRestoredThreshold = Duration(seconds: 2);

  DateTime? _lastReconnectHandledAt;
  static const Duration _reconnectHandlerDebounce = Duration(seconds: 30);

  // Stream para notificar eventos del manager
  final StreamController<SmartOfflineEvent> _eventController =
      StreamController<SmartOfflineEvent>.broadcast();
  Stream<SmartOfflineEvent> get eventStream => _eventController.stream;

  /// Estado actual del manager
  bool get isInitialized => _isInitialized;
  DateTime? get lastAutoActivation => _lastAutoActivation;

  /// Inicializar el gestor inteligente
  Future<void> initialize() async {
    if (_isInitialized) {
      print('🧠 SmartOfflineManager ya está inicializado');
      return;
    }

    print('🚀 Inicializando SmartOfflineManager...');

    try {
      final loggedIn = await _userPreferencesService.isLoggedIn();
      if (!loggedIn) {
        print(
          '🚫 SmartOfflineManager: sin sesión activa — '
          'no se inicia monitoreo ni sync',
        );
        return;
      }

      // Verificar estado inicial del modo offline
      final isOfflineModeEnabled =
          await _userPreferencesService.isOfflineModeEnabled();
      _wasOfflineModeManuallyEnabled = isOfflineModeEnabled;

      print('📊 Estado inicial:');
      print(
        '  - Modo offline: ${isOfflineModeEnabled ? "Activado" : "Desactivado"}',
      );

      // Iniciar monitoreo de conectividad
      await _connectivityService.startMonitoring();

      // Configurar listeners
      _setupConnectivityListeners();
      _setupAutoSyncListeners();

      // Decidir qué servicio iniciar basándose en el estado actual
      if (isOfflineModeEnabled) {
        print(
          '🔌 Modo offline activado - No iniciando sincronización automática',
        );
        _eventController.add(
          SmartOfflineEvent(
            type: SmartOfflineEventType.offlineModeActive,
            timestamp: DateTime.now(),
            message: 'Modo offline ya estaba activado',
          ),
        );
      } else {
        print('🌐 Modo online - Iniciando sincronización automática');
        await _autoSyncService.startAutoSync();
        _eventController.add(
          SmartOfflineEvent(
            type: SmartOfflineEventType.autoSyncStarted,
            timestamp: DateTime.now(),
            message: 'Sincronización automática iniciada',
          ),
        );
      }

      _isInitialized = true;

      _eventController.add(
        SmartOfflineEvent(
          type: SmartOfflineEventType.initialized,
          timestamp: DateTime.now(),
          message: 'SmartOfflineManager inicializado correctamente',
        ),
      );

      print('✅ SmartOfflineManager inicializado correctamente');
    } catch (e) {
      print('❌ Error inicializando SmartOfflineManager: $e');

      _eventController.add(
        SmartOfflineEvent(
          type: SmartOfflineEventType.error,
          timestamp: DateTime.now(),
          message: 'Error inicializando SmartOfflineManager: $e',
          error: e.toString(),
        ),
      );

      throw e;
    }
  }

  /// Configurar listeners de conectividad
  void _setupConnectivityListeners() {
    // Escuchar cambios de estado de conexión
    _connectivitySubscription = _connectivityService.connectionStatusStream
        .listen(
          _onConnectionStatusChanged,
          onError: (error) {
            print('❌ Error en stream de conectividad: $error');
          },
        );

    // Escuchar eventos detallados de conectividad
    _connectivityEventSubscription = _connectivityService
        .connectivityEventStream
        .listen(
          _onConnectivityEvent,
          onError: (error) {
            print('❌ Error en stream de eventos de conectividad: $error');
          },
        );
  }

  /// Configurar listeners de sincronización automática
  void _setupAutoSyncListeners() {
    _autoSyncEventSubscription = _autoSyncService.syncEventStream.listen(
      _onAutoSyncEvent,
      onError: (error) {
        print('❌ Error en stream de sincronización automática: $error');
      },
    );
  }

  /// Manejar cambios de estado de conexión
  Future<void> _onConnectionStatusChanged(bool isConnected) async {
    if (_lastHandledConnectionStatus == isConnected) {
      return;
    }
    _lastHandledConnectionStatus = isConnected;

    print(
      '🔄 Cambio de estado de conexión: ${isConnected ? "Conectado" : "Desconectado"}',
    );

    if (!isConnected) {
      await _handleConnectionLost();
    } else {
      await _handleConnectionRestored();
    }
  }

  /// Manejar eventos detallados de conectividad
  Future<void> _onConnectivityEvent(ConnectivityEvent event) async {
    print('📡 Evento de conectividad: ${event.type} - ${event.reason}');

    _eventController.add(
      SmartOfflineEvent(
        type: SmartOfflineEventType.connectivityChanged,
        timestamp: event.timestamp,
        message: event.reason,
        connectivityEvent: event,
      ),
    );
  }

  /// Manejar eventos de sincronización automática
  void _onAutoSyncEvent(AutoSyncEvent event) {
    print('🔄 Evento de sincronización: ${event.type} - ${event.message}');

    _eventController.add(
      SmartOfflineEvent(
        type: SmartOfflineEventType.autoSyncEvent,
        timestamp: event.timestamp,
        message: event.message,
        autoSyncEvent: event,
      ),
    );
  }

  /// Manejar pérdida de conexión
  Future<void> _handleConnectionLost() async {
    print('📵 Manejando pérdida de conexión...');

    // Verificar si el modo offline ya está activado manualmente
    final isOfflineModeEnabled =
        await _userPreferencesService.isOfflineModeEnabled();

    if (isOfflineModeEnabled) {
      print('🔌 Modo offline ya está activado - No se requiere acción');
      return;
    }

    if (_connectionLostDialogPending) {
      print('⚠️ Diálogo de pérdida ya pendiente - omitiendo');
      return;
    }

    // Esperar un poco para confirmar que la conexión realmente se perdió
    print(
      '⏳ Esperando ${_connectionLostThreshold.inSeconds}s para confirmar pérdida de conexión...',
    );
    await Future.delayed(_connectionLostThreshold);

    // Verificar nuevamente el estado de conexión
    print('🔍 Verificando estado de conexión después del threshold...');
    final isStillDisconnected = !_connectivityService.isConnected;

    if (isStillDisconnected) {
      // Verificación adicional: intentar hacer una petición real
      print('🌐 Haciendo verificación adicional de conectividad real...');
      final hasRealConnection = await _connectivityService.checkConnectivity();

      if (!hasRealConnection) {
        // Modo offline completo: activar automáticamente sin diálogo
        if (await _shouldAutoActivateOfflineCompleto()) {
          print(
            '🚀 Modo offline completo habilitado - activando offline automáticamente',
          );
          await _activateOfflineModeAutomatically();
          return;
        }

        print(
          '🚨 Conexión perdida confirmada - Solicitando confirmación al usuario',
        );
        _emitConnectionLostPendingConfirmation();
      } else {
        print(
          '✅ Conexión real detectada en verificación adicional - No solicitando confirmación',
        );
      }
    } else {
      print(
        '📶 Conexión restaurada durante verificación - No solicitando confirmación',
      );
    }
  }

  /// True si la tienda tiene modo offline completo y licencia local válida.
  Future<bool> _shouldAutoActivateOfflineCompleto() async {
    try {
      final storeId = await _userPreferencesService.getIdTienda();
      if (storeId == null) return false;

      final permitido =
          await StoreConfigService.getPermitirModoOfflineCompleto(storeId);
      if (!permitido) return false;

      final status =
          await OfflineLicenseService().validateLocalLicense(storeId: storeId);
      return status.isValid;
    } catch (e) {
      print('⚠️ Error evaluando auto-offline completo: $e');
      return false;
    }
  }

  void _emitConnectionLostPendingConfirmation() {
    _connectionLostDialogPending = true;
    _eventController.add(
      SmartOfflineEvent(
        type: SmartOfflineEventType.connectionLostPendingConfirmation,
        timestamp: DateTime.now(),
        message: 'Pérdida de conexión - esperando decisión del usuario',
      ),
    );
  }

  void _emitConnectionRestoredPendingConfirmation() {
    _connectionRestoredDialogPending = true;
    _eventController.add(
      SmartOfflineEvent(
        type: SmartOfflineEventType.connectionRestoredPendingConfirmation,
        timestamp: DateTime.now(),
        message: 'Conexión restaurada - esperando decisión del usuario',
      ),
    );
  }

  /// Reportar fallo de red detectado por una petición real (interceptor).
  Future<void> reportNetworkFailure(String description, Object error) async {
    print('🚨 reportNetworkFailure: "$description" → $error');

    final isOfflineModeEnabled =
        await _userPreferencesService.isOfflineModeEnabled();
    if (isOfflineModeEnabled) {
      print('🔌 Ya en modo offline - no se solicita confirmación');
      return;
    }

    if (_connectionLostDialogPending) {
      print('⚠️ Diálogo de pérdida ya pendiente');
      return;
    }

    // Debounce: no spamear el ping de verificación
    final now = DateTime.now();
    if (_lastNetworkFailureReport != null &&
        now.difference(_lastNetworkFailureReport!).inSeconds < 2) {
      print('⏳ Debounce activo en reportNetworkFailure');
      return;
    }
    _lastNetworkFailureReport = now;

    final hasRealConnection =
        await _connectivityService.performImmediateCheck();

    if (!hasRealConnection) {
      if (await _shouldAutoActivateOfflineCompleto()) {
        print(
          '🚀 Modo offline completo (interceptor) - activando automáticamente',
        );
        await _activateOfflineModeAutomatically();
        return;
      }

      print(
        '🚨 Confirmado sin internet por interceptor - Solicitando confirmación',
      );
      _emitConnectionLostPendingConfirmation();
    } else {
      print(
        '✅ Internet OK pese al fallo reportado - probablemente error puntual',
      );
    }
  }

  /// Usuario presionó "Reintentar" en el diálogo de pérdida de conexión.
  /// Retorna true si la conexión se restauró exitosamente.
  Future<bool> userChoseRetry() async {
    print('👤 Usuario eligió Reintentar');
    final hasConnection = await _connectivityService.performImmediateCheck();

    if (hasConnection) {
      print('✅ Conexión confirmada al reintentar - reintentando cola');
      _connectionLostDialogPending = false;
      _lastNetworkFailureReport = null;
      // Rotar el token antes de reintentar la cola: si expiró mientras
      // estábamos offline, las peticiones encoladas saldrían 401.
      try {
        await SessionRefreshService().ensureFreshSession();
      } catch (e) {
        print('⚠️ Refresh de sesión previo a cola falló: $e');
      }
      await NetworkRequestQueue().retryAll();

      _eventController.add(
        SmartOfflineEvent(
          type: SmartOfflineEventType.connectionConfirmedOnline,
          timestamp: DateTime.now(),
          message: 'Conexión confirmada por reintento del usuario',
        ),
      );
      return true;
    }

    print('❌ Reintento falló - sigue sin conexión');
    return false;
  }

  /// Usuario presionó "Modo Offline" en el diálogo de pérdida de conexión.
  Future<void> userChoseOffline() async {
    print('👤 Usuario eligió Modo Offline');
    _connectionLostDialogPending = false;

    NetworkRequestQueue().rejectAll(
      Exception('Usuario eligió modo offline'),
    );

    await _activateOfflineModeAutomatically();
  }

  /// Usuario presionó "Activar Modo Online" en el diálogo de restauración.
  Future<void> userChoseGoOnline() async {
    print('👤 Usuario eligió Activar Modo Online');

    // Full offline: el diálogo no debería mostrarse; si llega aquí, bloquear
    // hasta que un admin desactive offline desde Settings.
    if (await _userPreferencesService.shouldStayFullyOffline()) {
      print(
        '📦 Full offline: no se permite volver online desde el diálogo. '
        'El administrador debe desactivar el modo offline.',
      );
      _connectionRestoredDialogPending = false;
      _wasOfflineModeManuallyEnabled = true;
      return;
    }

    _connectionRestoredDialogPending = false;

    try {
      await _userPreferencesService.setOfflineMode(false);
      _wasOfflineModeManuallyEnabled = false;

      // Reautenticar si es necesario (primero refresh barato del token)
      try {
        await SessionRefreshService().ensureFreshSession();
      } catch (e) {
        print('⚠️ Refresh de sesión al volver online falló: $e');
      }
      try {
        final needsReauth = await _reauthService.needsReauthentication();
        if (needsReauth) {
          await _reauthService.reauthenticateUser();
        }
      } catch (e) {
        print('⚠️ Error reautenticando tras volver online: $e');
      }

      // Revalidación de licencia: automática y obligatoria al recuperar conexión
      try {
        print('🔐 Revalidando licencia firmada tras volver online...');
        final probed = await _connectivityService.performImmediateCheck();
        print('📡 Probe de conexión antes de revalidar: $probed');
        final ok = await SubscriptionGuardService().forceCheck();
        print(ok
            ? '✅ Licencia revalidada correctamente'
            : '❌ Licencia no válida tras revalidación '
                '(isConnected=${_connectivityService.isConnected})');
      } catch (e) {
        print('⚠️ Error revalidando licencia: $e');
      }

      if (!_autoSyncService.isRunning) {
        await _triggerReconnectSync(reason: 'Usuario volvió a modo online');
      } else {
        await _autoSyncService.performReconnectSync();
      }

      // Actualización obligatoria: al volver online el servidor puede exigir
      // una versión nueva y el vendedor no puede seguir trabajando. Va después
      // del sync a propósito: la cola de pendientes se sube igual y solo se
      // bloquea la entrada al home (la pantalla de bloqueo cubre la UI).
      await MandatoryUpdateGate.instance.bloquearSiObligatoria();

      _eventController.add(
        SmartOfflineEvent(
          type: SmartOfflineEventType.offlineModeAutoDeactivated,
          timestamp: DateTime.now(),
          message: 'Modo offline desactivado por el usuario',
        ),
      );
    } catch (e) {
      print('❌ Error activando modo online: $e');
      _eventController.add(
        SmartOfflineEvent(
          type: SmartOfflineEventType.error,
          timestamp: DateTime.now(),
          message: 'Error activando modo online: $e',
          error: e.toString(),
        ),
      );
    }
  }

  /// Usuario presionó "Continuar Offline" en el diálogo de restauración.
  Future<void> userChoseStayOffline() async {
    print('👤 Usuario eligió Continuar Offline');
    _connectionRestoredDialogPending = false;
    _wasOfflineModeManuallyEnabled = true;

    _eventController.add(
      SmartOfflineEvent(
        type: SmartOfflineEventType.offlineModeManuallyEnabled,
        timestamp: DateTime.now(),
        message:
            'Usuario eligió continuar offline; no se volverá a preguntar '
            'hasta que cambie de modo',
      ),
    );
  }

  /// Activa modo offline desde la UI (ícono AppBar / Ajustes).
  /// Retorna `null` si OK, o un mensaje de error para mostrar al usuario.
  Future<String?> enableOfflineModeFromUi() async {
    try {
      final readiness = await OfflineReadiness.inspeccionar(
        _userPreferencesService,
      );
      if (!readiness.listo) {
        return readiness.mensaje;
      }

      await _autoSyncService.stopAutoSync();
      await _userPreferencesService.setOfflineMode(true);
      _wasOfflineModeManuallyEnabled = true;
      _connectionRestoredDialogPending = false;

      _eventController.add(
        SmartOfflineEvent(
          type: SmartOfflineEventType.offlineModeManuallyEnabled,
          timestamp: DateTime.now(),
          message: 'Modo offline activado desde el indicador de conexión',
        ),
      );
      return null;
    } catch (e) {
      return 'No se pudo activar el modo offline: $e';
    }
  }

  /// Desactiva modo offline desde la UI. Aplica las mismas reglas que
  /// Ajustes (admin en full-offline, red real, limpieza de preparación).
  ///
  /// [clearFullOfflinePrep] debe ser true si el usuario confirmó eliminar
  /// la preparación full-offline del dispositivo.
  Future<String?> disableOfflineModeFromUi({
    bool clearFullOfflinePrep = false,
  }) async {
    try {
      final fullOfflineReady =
          await _userPreferencesService.isDeviceFullOfflineReady();
      if (fullOfflineReady) {
        final isAdmin =
            await _userPreferencesService.isInventoryOnlySession();
        if (!isAdmin) {
          return 'Solo el administrador puede desactivar el modo offline '
              'en este dispositivo.';
        }
        if (!clearFullOfflinePrep) {
          return 'FULL_OFFLINE_CONFIRM_REQUIRED';
        }
      }

      final hasConnection =
          await _connectivityService.performImmediateCheck();
      if (!hasConnection) {
        return 'No hay conexión con el servidor. Mantén el modo offline '
            'hasta recuperar red.';
      }

      await _userPreferencesService.setOfflineMode(false);
      if (fullOfflineReady && clearFullOfflinePrep) {
        await _userPreferencesService.clearDeviceFullOffline();
      }

      _wasOfflineModeManuallyEnabled = false;
      _connectionRestoredDialogPending = false;

      final onlineErr = await onOfflineModeManuallyDisabled();
      if (onlineErr != null) return onlineErr;
      return null;
    } catch (e) {
      return 'No se pudo activar el modo en línea: $e';
    }
  }

  /// True si el dispositivo está preparado full-offline (para UI).
  Future<bool> isFullOfflinePrepared() {
    return _userPreferencesService.isDeviceFullOfflineReady();
  }

  /// True si la sesión actual puede desactivar full-offline.
  Future<bool> canDisableFullOfflineAsAdmin() {
    return _userPreferencesService.isInventoryOnlySession();
  }

  /// Sync ligera tras reconexión + timer periódico (sin catálogo completo).
  Future<void> _triggerReconnectSync({required String reason}) async {
    if (!await _userPreferencesService.isLoggedIn()) {
      print('🚫 $reason — sin sesión, omitiendo sync');
      return;
    }

    print('📶 $reason — sync ligera de pendientes + turno');
    await _autoSyncService.performReconnectSync();
    await _autoSyncService.ensurePeriodicSyncScheduled();

    _eventController.add(
      SmartOfflineEvent(
        type: SmartOfflineEventType.autoSyncStarted,
        timestamp: DateTime.now(),
        message: 'Sync por reconexión ($reason)',
      ),
    );
  }

  /// Manejar restauración de conexión
  Future<void> _handleConnectionRestored() async {
    print('📶 Manejando restauración de conexión...');

    if (!await _userPreferencesService.isLoggedIn()) {
      print('🚫 Conexión restaurada pero sin sesión — omitiendo sync');
      return;
    }

    // Debounce handler (resume + stream pueden duplicar el evento).
    final now = DateTime.now();
    if (_lastReconnectHandledAt != null &&
        now.difference(_lastReconnectHandledAt!) <
            _reconnectHandlerDebounce) {
      print('⏳ Restauración de conexión debounced — omitiendo sync');
      return;
    }

    // Confirmar que la conexión se mantiene (anti-flapping).
    print(
      '⏳ Esperando ${_connectionRestoredThreshold.inSeconds}s '
      'para confirmar reconexión estable...',
    );
    await Future.delayed(_connectionRestoredThreshold);
    if (!_connectivityService.isConnected) {
      print('📵 Conexión no estable tras espera — omitiendo sync');
      return;
    }

    _lastReconnectHandledAt = now;

    // Full offline: no diálogo ni auto-sync de catálogo. Sí se sube la
    // cola de turnos cerrados pendientes: si no, la apertura puede llegar
    // al servidor (sync parcial/admin) y el turno queda abierto online.
    if (await _userPreferencesService.shouldStayFullyOffline()) {
      final closedPending =
          await _userPreferencesService.getClosedPendingOfflineTurnos();
      if (closedPending.isNotEmpty) {
        print(
          '📦 Full offline con ${closedPending.length} cierre(s) pendiente(s) — '
          'subiendo cola de turnos al detectar red',
        );
        try {
          // Subir la cola necesita JWT válido: refrescar antes si la sesión
          // existe (no-op en sesión offline_mode sin sesión Supabase).
          await SessionRefreshService().ensureFreshSession();
          await _autoSyncService.syncOfflineTurnosFromAdmin(
            includeRelatedUploads: true,
          );
        } catch (e) {
          print('⚠️ No se pudo sync turnos cerrados en full-offline: $e');
        }
      }

      final stored =
          await _userPreferencesService.getSignedOfflineLicense();
      if (stored == null) {
        final storeId = await _userPreferencesService.getIdTienda();
        print(
          '📦 Full offline sin licencia local — '
          'aprovechando la red solo para obtener el token firmado',
        );
        if (storeId != null) {
          await OfflineLicenseService().fetchAndStoreSignedLicense(storeId);
        }
      } else if (closedPending.isEmpty) {
        print(
          '📦 Full offline activo: se ignora la conexión detectada '
          '(sin diálogo ni llamadas al servidor)',
        );
      }
      return;
    }

    // Revalidación de licencia: automática y obligatoria cuando hay red
    try {
      print('🔐 Revalidación obligatoria de licencia al recuperar conexión...');
      await SubscriptionGuardService().forceCheck();
    } catch (e) {
      print('⚠️ Error en revalidación de licencia al restaurar conexión: $e');
    }

    final isOfflineModeEnabled =
        await _userPreferencesService.isOfflineModeEnabled();

    if (!isOfflineModeEnabled) {
      // El modo offline no está activado - reautenticar y sincronizar
      print('🔐 Verificando autenticación tras restauración de conexión...');

      try {
        // Rotación de token primero: si el JWT expiró offline, un refresh
        // barato evita el relogin completo con password.
        try {
          await SessionRefreshService().ensureFreshSession();
        } catch (e) {
          print('⚠️ Refresh de sesión tras reconexión falló: $e');
        }

        // Verificar si necesita reautenticación
        final needsReauth = await _reauthService.needsReauthentication();

        if (needsReauth) {
          print('🔄 Reautenticando usuario automáticamente...');

          _eventController.add(
            SmartOfflineEvent(
              type: SmartOfflineEventType.reauthenticationStarted,
              timestamp: DateTime.now(),
              message:
                  'Iniciando reautenticación automática tras restauración de conexión',
            ),
          );

          final reauthSuccess = await _reauthService.reauthenticateUser();

          if (reauthSuccess) {
            print('✅ Reautenticación exitosa');

            _eventController.add(
              SmartOfflineEvent(
                type: SmartOfflineEventType.reauthenticationSuccess,
                timestamp: DateTime.now(),
                message: 'Reautenticación automática completada exitosamente',
              ),
            );
          } else {
            print('❌ Error en reautenticación automática');

            _eventController.add(
              SmartOfflineEvent(
                type: SmartOfflineEventType.reauthenticationFailed,
                timestamp: DateTime.now(),
                message:
                    'Error en reautenticación automática - Puede requerir login manual',
              ),
            );

            // No bloquear la sincronización por error de reautenticación
            // El usuario puede seguir trabajando con datos locales
          }
        } else {
          print('✅ Usuario ya autenticado correctamente');
        }

        await _triggerReconnectSync(
          reason: 'conexión restaurada (modo online activo)',
        );

        // Actualización obligatoria: se comprueba al recuperar la red. El sync
        // de pendientes ya se lanzó arriba; esto solo bloquea la UI si el
        // servidor exige actualizar.
        await MandatoryUpdateGate.instance.bloquearSiObligatoria();
      } catch (e) {
        print('❌ Error en proceso de restauración de conexión: $e');

        _eventController.add(
          SmartOfflineEvent(
            type: SmartOfflineEventType.error,
            timestamp: DateTime.now(),
            message: 'Error en restauración de conexión: $e',
            error: e.toString(),
          ),
        );
      }
    } else {
      // Ya en modo offline: solo preguntar si el modo se activó
      // automáticamente por pérdida de red. Si el usuario eligió
      // "Continuar offline" (o lo activó desde Ajustes / el ícono),
      // no molestar de nuevo en cada flap de conectividad.
      if (_wasOfflineModeManuallyEnabled) {
        print(
          '🔌 Modo offline mantenido por el usuario — '
          'no se vuelve a preguntar al detectar red',
        );
        _eventController.add(
          SmartOfflineEvent(
            type: SmartOfflineEventType.connectionRestoredWhileOffline,
            timestamp: DateTime.now(),
            message:
                'Conexión disponible; el usuario eligió permanecer offline',
          ),
        );
        return;
      }

      print(
        '🔌 Modo offline (auto) — Solicitando confirmación al usuario...',
      );

      if (_connectionRestoredDialogPending) {
        print('⚠️ Diálogo de restauración ya pendiente - omitiendo');
        return;
      }

      _emitConnectionRestoredPendingConfirmation();
    }
  }

  /// Activar modo offline automáticamente
  Future<void> _activateOfflineModeAutomatically() async {
    try {
      print('🔌 Activando modo offline automáticamente...');

      // Verificar que tenemos datos offline disponibles
      final hasOfflineData = await _userPreferencesService.hasOfflineData();

      if (!hasOfflineData) {
        print(
          '⚠️ No hay datos offline disponibles - No se puede activar modo offline automáticamente',
        );

        _eventController.add(
          SmartOfflineEvent(
            type: SmartOfflineEventType.autoActivationFailed,
            timestamp: DateTime.now(),
            message:
                'No hay datos offline disponibles para activación automática',
          ),
        );

        return;
      }

      // Detener sincronización automática
      await _autoSyncService.stopAutoSync();

      // Activar modo offline
      await _userPreferencesService.setOfflineMode(true);

      _lastAutoActivation = DateTime.now();
      _wasOfflineModeManuallyEnabled = false; // Fue activado automáticamente

      _eventController.add(
        SmartOfflineEvent(
          type: SmartOfflineEventType.offlineModeAutoActivated,
          timestamp: _lastAutoActivation!,
          message:
              'Modo offline activado automáticamente por pérdida de conexión',
        ),
      );

      print('✅ Modo offline activado automáticamente');
    } catch (e) {
      print('❌ Error activando modo offline automáticamente: $e');

      _eventController.add(
        SmartOfflineEvent(
          type: SmartOfflineEventType.autoActivationFailed,
          timestamp: DateTime.now(),
          message: 'Error activando modo offline automáticamente: $e',
          error: e.toString(),
        ),
      );
    }
  }

  /// Manejar activación manual del modo offline
  Future<void> onOfflineModeManuallyEnabled() async {
    print('👤 Modo offline activado manualmente por el usuario');

    _wasOfflineModeManuallyEnabled = true;

    // Detener sincronización automática
    await _autoSyncService.stopAutoSync();

    _eventController.add(
      SmartOfflineEvent(
        type: SmartOfflineEventType.offlineModeManuallyEnabled,
        timestamp: DateTime.now(),
        message: 'Modo offline activado manualmente por el usuario',
      ),
    );
  }

  /// Manejar desactivación manual del modo offline.
  ///
  /// Tras un login offline no hay JWT de Supabase (`accessToken` =
  /// `offline_mode`). Hay que reautenticar **antes** de sync/RPC; si no,
  /// el TPV queda «online» localmente y el servidor responde sin permisos.
  ///
  /// Retorna mensaje de error o `null` si OK.
  Future<String?> onOfflineModeManuallyDisabled() async {
    print('👤 Modo offline desactivado manualmente por el usuario');

    _wasOfflineModeManuallyEnabled = false;

    if (_connectivityService.isConnected) {
      try {
        await SessionRefreshService().ensureFreshSession();
      } catch (e) {
        print('⚠️ Refresh al volver online falló: $e');
      }

      final authOk = await _reauthService.ensureAuthenticated();
      if (!authOk) {
        print('❌ Sin sesión Supabase tras volver online — revirtiendo');
        await _userPreferencesService.setOfflineMode(true);
        _wasOfflineModeManuallyEnabled = true;
        _eventController.add(
          SmartOfflineEvent(
            type: SmartOfflineEventType.reauthenticationFailed,
            timestamp: DateTime.now(),
            message:
                'No se pudo restaurar la sesión al volver online',
          ),
        );
        return 'No se pudo restaurar la sesión con el servidor. '
            'Sigue en offline o cierra sesión e inicia online con tu contraseña.';
      }

      print('📶 Hay conexión — sync ligera tras desactivar modo offline');
      await _triggerReconnectSync(
        reason: 'modo offline desactivado manualmente',
      );
    } else {
      print('📵 Sin conexión - No iniciando sincronización');
    }

    _eventController.add(
      SmartOfflineEvent(
        type: SmartOfflineEventType.offlineModeManuallyDisabled,
        timestamp: DateTime.now(),
        message: 'Modo offline desactivado manualmente por el usuario',
      ),
    );
    return null;
  }

  /// Obtener estado actual del manager
  Future<SmartOfflineStatus> getStatus() async {
    final isOfflineModeEnabled =
        await _userPreferencesService.isOfflineModeEnabled();
    final connectivityInfo = await _connectivityService.getConnectivityInfo();
    final syncStats = _autoSyncService.getSyncStats();

    return SmartOfflineStatus(
      isInitialized: _isInitialized,
      isConnected: _connectivityService.isConnected,
      isOfflineModeEnabled: isOfflineModeEnabled,
      wasOfflineModeManuallyEnabled: _wasOfflineModeManuallyEnabled,
      isAutoSyncRunning: _autoSyncService.isRunning,
      isSyncingNow: _autoSyncService.isSyncing,
      lastAutoActivation: _lastAutoActivation,
      connectivityInfo: connectivityInfo,
      syncStats: syncStats,
    );
  }

  /// Detener el gestor inteligente
  Future<void> stop() async {
    if (!_isInitialized) return;

    print('🛑 Deteniendo SmartOfflineManager...');

    await _connectivitySubscription?.cancel();
    await _connectivityEventSubscription?.cancel();
    await _autoSyncEventSubscription?.cancel();

    await _connectivityService.stopMonitoring();
    await _autoSyncService.stopAutoSync();

    _isInitialized = false;

    _eventController.add(
      SmartOfflineEvent(
        type: SmartOfflineEventType.stopped,
        timestamp: DateTime.now(),
        message: 'SmartOfflineManager detenido',
      ),
    );

    print('✅ SmartOfflineManager detenido');
  }

  /// Limpiar recursos
  void dispose() {
    stop();
    _eventController.close();
    _connectivityService.dispose();
    _autoSyncService.dispose();
  }
}

/// Tipos de eventos del gestor inteligente
enum SmartOfflineEventType {
  initialized,
  stopped,
  connectivityChanged,
  offlineModeActive,
  offlineModeAutoActivated,
  offlineModeAutoDeactivated,
  offlineModeManuallyEnabled,
  offlineModeManuallyDisabled,
  autoActivationFailed,
  connectionRestoredWhileOffline,
  connectionLostPendingConfirmation,
  connectionRestoredPendingConfirmation,
  connectionConfirmedOnline,
  autoSyncStarted,
  autoSyncEvent,
  reauthenticationStarted,
  reauthenticationSuccess,
  reauthenticationFailed,
  error,
}

/// Evento del gestor inteligente
class SmartOfflineEvent {
  final SmartOfflineEventType type;
  final DateTime timestamp;
  final String message;
  final String? error;
  final ConnectivityEvent? connectivityEvent;
  final AutoSyncEvent? autoSyncEvent;

  SmartOfflineEvent({
    required this.type,
    required this.timestamp,
    required this.message,
    this.error,
    this.connectivityEvent,
    this.autoSyncEvent,
  });

  @override
  String toString() {
    return 'SmartOfflineEvent(type: $type, timestamp: $timestamp, message: $message, error: $error)';
  }
}

/// Estado del gestor inteligente
class SmartOfflineStatus {
  final bool isInitialized;
  final bool isConnected;
  final bool isOfflineModeEnabled;
  final bool wasOfflineModeManuallyEnabled;

  /// La sincronización automática está **activada** (tiene su temporizador
  /// vivo). No significa que haya una pasada en curso: para eso está
  /// [isSyncingNow].
  final bool isAutoSyncRunning;

  /// ¿Hay una pasada de sincronización **en curso ahora mismo**?
  ///
  /// Ojo, no es lo mismo que [isAutoSyncRunning], que significa «la
  /// sincronización automática está activada» (y lo está casi siempre, con su
  /// temporizador). El indicador de conexión tiene que distinguir las dos: si
  /// usa la segunda, se queda en «Sincronizando» para siempre porque el
  /// temporizador sigue vivo aunque no haya nada sincronizándose.
  final bool isSyncingNow;

  final DateTime? lastAutoActivation;
  final ConnectivityInfo connectivityInfo;
  final Map<String, dynamic> syncStats;

  SmartOfflineStatus({
    required this.isInitialized,
    required this.isConnected,
    required this.isOfflineModeEnabled,
    required this.wasOfflineModeManuallyEnabled,
    required this.isAutoSyncRunning,
    this.isSyncingNow = false,
    this.lastAutoActivation,
    required this.connectivityInfo,
    required this.syncStats,
  });

  @override
  String toString() {
    return 'SmartOfflineStatus(isInitialized: $isInitialized, isConnected: $isConnected, isOfflineModeEnabled: $isOfflineModeEnabled, wasOfflineModeManuallyEnabled: $wasOfflineModeManuallyEnabled, isAutoSyncRunning: $isAutoSyncRunning, isSyncingNow: $isSyncingNow)';
  }
}
