import 'package:flutter/material.dart';
import '../services/user_preferences_service.dart';
import '../theme/ventiq_home_theme.dart';
import '../services/auth_service.dart';
import '../services/settings_integration_service.dart';
import '../services/auto_sync_service.dart';
import '../services/subscription_guard_service.dart';
import '../services/connectivity_service.dart';
import '../services/mandatory_update_gate.dart';
import '../services/smart_offline_manager.dart';
import '../services/servicentro_service.dart';
import '../utils/navigation_helper.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  final _userPreferencesService = UserPreferencesService();
  final _authService = AuthService();
  final _integrationService = SettingsIntegrationService();

  @override
  void initState() {
    super.initState();
    _checkAuthStatus();
  }

  Future<void> _checkAuthStatus() async {
    // Add a small delay for splash screen effect
    await Future.delayed(const Duration(seconds: 2));

    try {
      // Check if user has a valid session
      final hasValidSession = await _userPreferencesService.hasValidSession();

      if (hasValidSession) {
        // Full offline: forzar modo offline y no disparar sync al reabrir la app.
        final fullOfflineReady =
            await _userPreferencesService.isDeviceFullOfflineReady();
        if (fullOfflineReady) {
          await _userPreferencesService.setOfflineMode(true);
          print('📦 Sesión + full offline: se mantiene offline sin auto-sync');
        } else {
          // User has valid session, initialize smart services and go to categories
          print(
            '✅ Sesión válida encontrada - Inicializando servicios inteligentes...',
          );
          _initializeSmartServices();
        }

        // Actualizar anti-rollback y verificar licencia antes de entrar
        await _userPreferencesService.updateLastSeenTimestamp();
        final hasLicense =
            await SubscriptionGuardService().hasActiveSubscription();

        if (mounted) {
          if (!hasLicense) {
            Navigator.of(context).pushReplacementNamed('/subscription-detail');
          } else {
            await ServicentroService.primeCache();
            if (!mounted) return;
            // El guardián decide antes de entrar al home. En full offline no
            // se consulta al servidor: manda el veredicto cacheado (G3/G4).
            await MandatoryUpdateGate.instance.entrarAlHome(
              context,
              hayRed: fullOfflineReady ? false : null,
              resolverHome: NavigationHelper.homeRoute,
            );
          }
        }
      } else {
        // Dispositivo preparado full offline → selector local
        final fullOffline =
            await _userPreferencesService.isDeviceFullOfflineReady();
        if (fullOffline && mounted) {
          Navigator.of(context).pushReplacementNamed('/offline-user-switch');
          return;
        }

        // Check if user has saved credentials for auto-login
        final shouldRemember = await _userPreferencesService.shouldRememberMe();

        if (shouldRemember) {
          final credentials =
              await _userPreferencesService.getSavedCredentials();
          final email = credentials['email'];
          final password = credentials['password'];

          if (email != null &&
              password != null &&
              email.isNotEmpty &&
              password.isNotEmpty) {
            // Si no hay conexión, intentar login offline automático con las
            // credenciales guardadas para que el usuario pueda seguir
            // trabajando sin volver a pedir usuario/contraseña.
            final hasInternet = await ConnectivityService().checkConnectivity();
            if (hasInternet) {
              await _attemptAutoLogin(email, password);
            } else {
              print('📵 Splash sin conexión - intentando auto-login offline');
              await _attemptOfflineAutoLogin(email, password);
            }
            return;
          }
        }

        // No valid session or saved credentials, go to login
        if (mounted) {
          await SettingsIntegrationService().stop();
          await AutoSyncService().stopAutoSync();
          Navigator.of(context).pushReplacementNamed('/login');
        }
      }
    } catch (e) {
      print('Error checking auth status: $e');
      // On error, go to login screen
      if (mounted) {
        await SettingsIntegrationService().stop();
        await AutoSyncService().stopAutoSync();
        Navigator.of(context).pushReplacementNamed('/login');
      }
    }
  }

  Future<void> _attemptAutoLogin(String email, String password) async {
    try {
      final response = await _authService.signInWithEmailAndPassword(
        email: email,
        password: password,
      );

      if (response.user != null) {
        // Update user data with new token
        await _userPreferencesService.saveUserData(
          userId: response.user!.id,
          email: response.user!.email ?? email,
          accessToken: response.session?.accessToken ?? '',
        );

        // Auto-login successful, initialize smart services and go to categories
        print('✅ Auto-login exitoso - Inicializando servicios inteligentes...');
        _initializeSmartServices();

        await _userPreferencesService.updateLastSeenTimestamp();
        final hasLicense = await SubscriptionGuardService()
            .hasActiveSubscription(forceRefresh: true);

        if (mounted) {
          if (!hasLicense) {
            Navigator.of(context).pushReplacementNamed('/subscription-detail');
          } else {
            await ServicentroService.primeCache();
            // Tras auto-login, refrescar flags del TPV si hay red.
            try {
              final idTpv = await _userPreferencesService.getIdTpv();
              if (idTpv != null) {
                await ServicentroService.syncForTpv(idTpv);
              }
            } catch (_) {
              await ServicentroService.primeCache();
            }
            if (!mounted) return;
            // Guardián de actualización obligatoria antes del home.
            await MandatoryUpdateGate.instance.entrarAlHome(
              context,
              resolverHome: NavigationHelper.homeRoute,
            );
          }
        }
      } else {
        // Auto-login failed, go to login screen
        if (mounted) {
          await SettingsIntegrationService().stop();
          await AutoSyncService().stopAutoSync();
          Navigator.of(context).pushReplacementNamed('/login');
        }
      }
    } catch (e) {
      print('Auto-login failed: $e');
      // Si falló por falta de conexión, intentar login offline automático
      // con las credenciales guardadas antes de mandar al login manual.
      final hasInternet = await ConnectivityService().checkConnectivity();
      if (!hasInternet) {
        print('📵 Auto-login falló por conexión - intentando offline');
        await _attemptOfflineAutoLogin(email, password);
        return;
      }
      if (mounted) {
        await SettingsIntegrationService().stop();
        await AutoSyncService().stopAutoSync();
        Navigator.of(context).pushReplacementNamed('/login');
      }
    }
  }

  /// Auto-login offline con credenciales guardadas. Útil cuando se reabre
  /// la app sin conexión y no hay sesión online vigente.
  Future<void> _attemptOfflineAutoLogin(String email, String password) async {
    try {
      final offlineUser = await _userPreferencesService
          .restoreOfflineUserSession(email, password);

      if (offlineUser == null) {
        print('❌ Auto-login offline fallido: credenciales inválidas');
        if (mounted) {
          await SettingsIntegrationService().stop();
          await AutoSyncService().stopAutoSync();
          Navigator.of(context).pushReplacementNamed('/login');
        }
        return;
      }

      print('✅ Auto-login offline exitoso - Restaurando sesión...');

      // En full offline no inicializar auto-sync; en offline temporal sí
      // (initialize respeta el flag offline y no arranca sync).
      if (!await _userPreferencesService.isDeviceFullOfflineReady()) {
        _initializeSmartServices();
      } else {
        try {
          await SmartOfflineManager().onOfflineModeManuallyEnabled();
        } catch (_) {}
      }

      await _userPreferencesService.updateLastSeenTimestamp();
      final hasLicense =
          await SubscriptionGuardService().hasActiveSubscription();

      if (mounted) {
        if (hasLicense) {
          // Guardián de actualización obligatoria antes del home. Aquí no hay
          // red conocida: se decide con la caché del veredicto (G3/G4).
          await MandatoryUpdateGate.instance.entrarAlHome(
            context,
            hayRed: false,
            resolverHome: NavigationHelper.homeRoute,
          );
        } else {
          Navigator.of(context).pushReplacementNamed('/subscription-detail');
        }
      }
    } catch (e) {
      print('❌ Error en auto-login offline: $e');
      if (mounted) {
        await SettingsIntegrationService().stop();
        await AutoSyncService().stopAutoSync();
        Navigator.of(context).pushReplacementNamed('/login');
      }
    }
  }

  /// Inicializar servicios inteligentes después del login exitoso
  Future<void> _initializeSmartServices() async {
    try {
      print('🚀 Inicializando servicios inteligentes desde SplashScreen...');

      // ✅ MEJORADO: Ejecutar primera sincronización inmediatamente
      // Inicializar el servicio de integración en segundo plano
      _integrationService
          .initialize()
          .then((_) {
            print(
              '✅ Servicios inteligentes inicializados correctamente desde SplashScreen',
            );
          })
          .catchError((e) {
            print(
              '❌ Error inicializando servicios inteligentes desde SplashScreen: $e',
            );
            // No mostramos error al usuario ya que no es crítico para la navegación
          });

      // Ejecutar primera sincronización inmediatamente sin esperar la inicialización completa
      print(
        '⚡ Ejecutando primera sincronización inmediata desde SplashScreen...',
      );
      final autoSyncService = AutoSyncService();
      autoSyncService
          .performImmediateSync()
          .then((_) {
            print(
              '✅ Primera sincronización inmediata completada desde SplashScreen',
            );
          })
          .catchError((e) {
            print(
              '❌ Error en primera sincronización inmediata desde SplashScreen: $e',
            );
          });
    } catch (e) {
      print(
        '❌ Error configurando servicios inteligentes desde SplashScreen: $e',
      );
      // No lanzamos el error para no afectar el flujo de navegación
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
        top: false,
        child: Scaffold(
      body: Container(
        decoration: const BoxDecoration(color: VentiqHomeTheme.primary),
        child: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // Logo
              ColorFiltered(
                colorFilter: const ColorFilter.mode(
                  Colors.white,
                  BlendMode.srcIn,
                ),
                child: Image.asset(
                  'assets/inventia_logo.png',
                  width: 120,
                  height: 120,
                  fit: BoxFit.contain,
                ),
              ),
              const SizedBox(height: 32),
              // Loading indicator
              const CircularProgressIndicator(
                valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                strokeWidth: 3,
              ),
              const SizedBox(height: 24),
              // Loading text
              const Text(
                'Iniciando Inventtia Caja...',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    ));
  }
}
