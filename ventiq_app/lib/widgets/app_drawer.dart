import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'dart:convert';
import '../screens/tutorial_venta_screen.dart';
import '../tutorial/tutorial_flujos.dart';
import '../services/admin_access_service.dart';
import '../services/auth_service.dart';
import '../services/auto_sync_service.dart';
import '../services/connectivity_service.dart';
import '../services/user_preferences_service.dart';
import '../services/store_config_service.dart';
import '../services/servicentro_service.dart';
import '../services/comanda_service.dart';
import '../services/sales_mode_service.dart';
import '../theme/ventiq_home_theme.dart';
import '../utils/global_navigator.dart';
import 'usd_rate_chip.dart';

class AppDrawer extends StatefulWidget {
  const AppDrawer({Key? key}) : super(key: key);

  /// Cerrar sesión o abrir selector local (full offline).
  /// Usable desde AppBar / tiles fuera del drawer.
  static Future<void> promptLogoutOrSwitchUser(BuildContext context) =>
      _promptLogoutOrSwitchUser(context);

  @override
  State<AppDrawer> createState() => _AppDrawerState();
}

void _goAfterLogout(String routeName) {
  final nav = globalNavigatorKey.currentState;
  if (nav != null) {
    nav.pushNamedAndRemoveUntil(routeName, (route) => false);
    return;
  }
  // Fallback si el key aún no está montado
  final ctx = globalNavigatorKey.currentContext;
  if (ctx != null) {
    Navigator.of(ctx).pushNamedAndRemoveUntil(routeName, (route) => false);
  }
}

/// Sube lo pendiente antes de cerrar la sesión online, con un diálogo de
/// progreso. Un fallo no impide salir: lo que no suba se conserva localmente.
Future<void> _subirPendientesAntesDeSalir(BuildContext dialogContext) async {
  showDialog<void>(
    context: dialogContext,
    barrierDismissible: false,
    builder:
        (_) => const PopScope(
          canPop: false,
          child: AlertDialog(
            content: Row(
              children: [
                SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: 16),
                Expanded(child: Text('Sincronizando datos pendientes...')),
              ],
            ),
          ),
        ),
  );
  try {
    await AutoSyncService().subirPendientes();
  } catch (e) {
    print('⚠️ No se pudo subir lo pendiente antes de cerrar sesión: $e');
  } finally {
    globalNavigatorKey.currentState?.pop();
  }
}

Future<void> _promptLogoutOrSwitchUser(BuildContext context) async {
  try {
    final prefs = UserPreferencesService();
    final fullOfflineReady = await prefs.isDeviceFullOfflineReady();
    final stayFullyOffline = await prefs.shouldStayFullyOffline();
    final online = ConnectivityService().isConnected;

    // Si hay conexión real, reconciliar la cola local de turnos contra el
    // servidor antes de decidir si hay "pendientes de sincronizar": una
    // entrada local puede haber quedado huérfana (turno ya cerrado o
    // resuelto en el servidor por otra vía) y sin esto el aviso aparecería
    // siempre aunque en el servidor ya no quede nada pendiente.
    if (online) {
      try {
        await AutoSyncService().reconcileStaleOfflineTurnos();
      } catch (e) {
        print('⚠️ No se pudo reconciliar turnos offline antes del logout: $e');
      }
    }

    final hasUnsynced = await prefs.hasUnsyncedOfflineData();
    final storeId = await prefs.getOfflineInventoryStoreId();

    // Selector local solo si el dispositivo está preparado Y
    // (sin red O modo offline completo activo). Con red + modo online
    // hay que cerrar la sesión real en Supabase.
    final useLocalSwitch = fullOfflineReady && (!online || stayFullyOffline);

    // Usar el navigator raíz: el context del drawer se desmonta al cerrarlo.
    final dialogContext = globalNavigatorKey.currentContext ?? context;

    if (useLocalSwitch) {
      final bool? confirm = await showDialog<bool>(
        context: dialogContext,
        builder: (BuildContext ctx) {
          return AlertDialog(
            title: const Text('Cambiar de usuario'),
            content: Text(
              hasUnsynced
                  ? 'Hay operaciones sin sincronizar (se conservan). '
                      'Se abrirá el selector local sin salir al servidor.'
                  : 'Se abrirá el selector local (admin/vendedor) sin '
                      'conexión al servidor. Inventario de la tienda'
                      '${storeId != null ? ' #$storeId' : ''} conservado.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Cancelar'),
              ),
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text('Cambiar usuario'),
              ),
            ],
          );
        },
      );

      if (confirm == true) {
        // Si hay red, cerrar JWT de Supabase para no dejar sesión del
        // trabajador abierta en el servidor.
        if (online) {
          try {
            await AuthService().signOut();
          } catch (e) {
            print('⚠️ signOut en cambio local (continuando): $e');
            AdminAccessService().clearMemoryCache();
          }
        } else {
          AdminAccessService().clearMemoryCache();
        }
        await prefs.clearSessionKeepingStoreOffline();
        _goAfterLogout('/offline-user-switch');
      }
      return;
    }

    final bool? confirm = await showDialog<bool>(
      context: dialogContext,
      builder: (BuildContext ctx) {
        return AlertDialog(
          title: const Text('Cerrar Sesión'),
          content: Text(
            online
                ? hasUnsynced
                    ? 'Hay datos sin sincronizar. Se intentarán subir antes de cerrar la sesión; '
                        'lo que no se pueda subir se conserva en este dispositivo. ¿Continuar?'
                    : '¿Cerrar sesión? Se eliminarán todos los datos locales y la caché de este dispositivo.'
                : hasUnsynced
                ? 'Hay ventas u operaciones sin sincronizar y se conservarán localmente '
                    '(incluida la configuración de la tienda). ¿Cerrar sesión?'
                : '¿Cerrar sesión? Se conserva la configuración y el catálogo de la tienda '
                    'en este dispositivo.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancelar'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              style: TextButton.styleFrom(foregroundColor: Colors.red),
              child: const Text('Cerrar Sesión'),
            ),
          ],
        );
      },
    );

    if (confirm != true) return;

    // Con conexión, lo pendiente se sube mientras la sesión sigue activa:
    // después del signOut ya no hay con qué autenticar la subida.
    if (online && hasUnsynced) {
      await _subirPendientesAntesDeSalir(dialogContext);
    }

    // Cierre real online: siempre signOut de Supabase.
    try {
      await AuthService().signOut();
    } catch (e) {
      print('⚠️ signOut falló, limpiando sesión local igual: $e');
      AdminAccessService().clearMemoryCache();
    }

    if (online) {
      final pendientes = await prefs.getUnsyncedOfflineCounts();
      final borroTodo = await prefs.clearAllCachedDataForOnlineLogout();
      if (borroTodo) {
        print('🔓 Sesión online cerrada y caché eliminada → login');
        _goAfterLogout('/login');
      } else {
        print('🔓 Sesión cerrada; datos sin sincronizar conservados');
        globalScaffoldMessengerKey.currentState?.showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 8),
            content: Text(
              'Sesión cerrada. Quedan sin sincronizar: '
              '${UserPreferencesService.describirPendientesOffline(pendientes)}. '
              'Se conservan en este dispositivo; inicia sesión con un usuario '
              'de la tienda para subirlos.',
            ),
          ),
        );
        _goAfterLogout(fullOfflineReady ? '/offline-user-switch' : '/login');
      }
    } else {
      // Offline: nunca clearUserData/clearStoreConfig — se pierde la config
      // de tienda (flags, tickets, multimoneda) y el TPV queda inutilizable.
      await prefs.clearSessionKeepingStoreOffline();
      if (fullOfflineReady) {
        print('🔓 Sesión cerrada offline → selector local de usuarios');
        _goAfterLogout('/offline-user-switch');
      } else {
        print('🔓 Sesión cerrada offline → login (config de tienda conservada)');
        _goAfterLogout('/login');
      }
    }
  } catch (e) {
    print('❌ Error al cerrar sesión: $e');
    final messenger = globalScaffoldMessengerKey.currentState;
    messenger?.showSnackBar(
      SnackBar(
        content: Text('Error al cerrar sesión: $e'),
        backgroundColor: Colors.red,
      ),
    );
  }
}

class _AppDrawerState extends State<AppDrawer> {
  /// Separador suave entre entradas del menú (misma familia que el Home).
  static const Divider _kSoftDivider = Divider(
    height: 1,
    thickness: 1,
    color: VentiqHomeTheme.border,
    indent: 68,
    endIndent: 20,
  );

  String _userName = '';
  String _userEmail = '';
  bool _isLoading = true;
  String _appVersion = 'Cargando...';
  bool _modoRestaurante = false;
  bool _modoServicentro = false;
  bool _tieneCocinas = false;
  bool _isSuperAdmin = false;
  bool _canManageInventory = false;
  bool _inventoryOnly = false;
  int _closedPendingCount = 0;

  @override
  void initState() {
    super.initState();
    _loadUserData();
    _loadAppVersion();
    _loadModoRestaurante();
    _loadSuperAdminFlag();
    _loadAdminAccess();
    _loadClosedPendingCount();
  }

  Future<void> _loadClosedPendingCount() async {
    try {
      final closed =
          await UserPreferencesService().getClosedPendingOfflineTurnos();
      if (!mounted) return;
      if (closed.length != _closedPendingCount) {
        setState(() => _closedPendingCount = closed.length);
      }
    } catch (e) {
      print('❌ Error cargando cierres pendientes en drawer: $e');
    }
  }

  /// Carga el flag de superadmin (cacheado en login). Controla la visibilidad
  /// de la entrada oculta "Datos Offline". Funciona también offline.
  Future<void> _loadSuperAdminFlag() async {
    try {
      final value = await UserPreferencesService().isSuperAdmin();
      if (mounted && value != _isSuperAdmin) {
        setState(() => _isSuperAdmin = value);
      }
    } catch (e) {
      print('❌ Error cargando flag superadmin en drawer: $e');
    }
  }

  /// Solo gerente/supervisor → menú Administración.
  /// Si es sesión solo-gestión, se ocultan opciones de venta/caja.
  Future<void> _loadAdminAccess() async {
    try {
      final admin = AdminAccessService();
      final can = await admin.canManageInventory();
      final only = await admin.isInventoryOnlySession();
      if (!mounted) return;
      setState(() {
        _canManageInventory = can;
        _inventoryOnly = only;
      });
    } catch (e) {
      print('❌ Error cargando acceso admin en drawer: $e');
    }
  }

  /// Carga flags de modo (restaurante tienda / servicentro TPV) desde cache.
  Future<void> _loadModoRestaurante() async {
    try {
      final config = await StoreConfigService.getStoreConfigFromCache();
      final restaurante = config?['modo_restaurante'] ?? false;
      final servicentro = ServicentroService.modoServicentroSync;
      if (mounted &&
          (restaurante != _modoRestaurante ||
              servicentro != _modoServicentro)) {
        setState(() {
          _modoRestaurante = restaurante;
          _modoServicentro = servicentro;
        });
      }

      if (restaurante == true) {
        final cocinas = await ComandaService().listarMisCocinas();
        if (mounted && cocinas.isNotEmpty != _tieneCocinas) {
          setState(() => _tieneCocinas = cocinas.isNotEmpty);
        }
      }
    } catch (e) {
      print('❌ Error cargando modo_restaurante en drawer: $e');
    }
  }

  /// Cargar versión de la app desde changelog.json
  Future<void> _loadAppVersion() async {
    try {
      final String changelogString = await rootBundle.loadString(
        'assets/changelog.json',
      );
      final Map<String, dynamic> changelog = json.decode(changelogString);
      final String version = changelog['current_version'] ?? '1.0.0';

      if (mounted) {
        setState(() {
          _appVersion = 'v$version';
        });
      }

      print('✅ Versión de la app cargada en drawer: $_appVersion');
    } catch (e) {
      print('❌ Error cargando versión desde changelog.json en drawer: $e');
      if (mounted) {
        setState(() {
          _appVersion = 'v1.0.0'; // Fallback
        });
      }
    }
  }

  Future<void> _loadUserData() async {
    try {
      final userPrefs = UserPreferencesService();

      print('=== DEBUG DRAWER USER DATA ===');

      // Obtener perfil del trabajador
      final workerProfile = await userPrefs.getWorkerProfile();
      print('Worker Profile: $workerProfile');

      final nombres = workerProfile['nombres'] as String?;
      final apellidos = workerProfile['apellidos'] as String?;

      print('Nombres: $nombres');
      print('Apellidos: $apellidos');

      // Obtener email del usuario
      final email = await userPrefs.getUserEmail();
      print('Email: $email');

      String displayName = '';
      if (nombres != null && apellidos != null) {
        displayName = '$nombres $apellidos';
      } else if (nombres != null) {
        displayName = nombres;
      } else {
        displayName = 'Usuario';
      }

      print('Display Name: $displayName');
      print('==============================');

      setState(() {
        _userName = displayName;
        _userEmail = email ?? 'Sin email';
        _isLoading = false;
      });
    } catch (e) {
      print('Error loading user data in drawer: $e');
      setState(() {
        _userName = 'Usuario';
        _userEmail = 'Sin email';
        _isLoading = false;
      });
    }
  }

  /// Relanza el tutorial guiado (overlay con foco) del modo actual.
  ///
  /// Vivía en los chips rápidos del Home; al retirarse esa sección pasó al
  /// drawer. Usa el navigator raíz porque el context del drawer se desmonta
  /// al cerrarlo y el overlay del tutorial necesita un contexto que siga
  /// montado sobre el Home.
  void _abrirTutorial() {
    Navigator.pop(context);
    final BuildContext ctx = globalNavigatorKey.currentContext ?? context;
    final bool restaurante =
        StoreConfigService.modoRestauranteSync ||
        StoreConfigService.cocinaActivaSync;
    final String uuid = Supabase.instance.client.auth.currentUser?.id ?? '';
    if (uuid.isEmpty) {
      // Sin sesión no hay tutorial que recordar: se abre el recorrido simple.
      Navigator.push(
        ctx,
        MaterialPageRoute<void>(
          builder: (_) => TutorialVentaScreen(modoRestaurante: restaurante),
        ),
      );
      return;
    }
    TutorialAutoStart.reiniciarIntento();
    TutorialFlujos.iniciarVenta(
      ctx,
      restaurante: restaurante,
      uuidUsuario: uuid,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Drawer(
      backgroundColor: VentiqHomeTheme.surface,
      child: Column(
        children: [
          // Header
          Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: VentiqHomeTheme.heroGradient,
              ),
            ),
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18.0, 20.0, 16.0, 16.0),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    CircleAvatar(
                      radius: 26,
                      backgroundColor: Colors.white.withValues(alpha: 0.16),
                      child: const Icon(
                        Icons.person,
                        size: 30,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            'Inventtia® Caja',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 19,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.2,
                            ),
                          ),
                          const SizedBox(height: 6),
                          if (_isLoading)
                            const Row(
                              children: [
                                SizedBox(
                                  height: 12,
                                  width: 12,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    valueColor: AlwaysStoppedAnimation<Color>(
                                      Colors.white70,
                                    ),
                                  ),
                                ),
                                SizedBox(width: 8),
                                Text(
                                  'Cargando...',
                                  style: TextStyle(
                                    color: Colors.white70,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            )
                          else ...[
                            Text(
                              _userName,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                            const SizedBox(height: 3),
                            Text(
                              _userEmail,
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.78),
                                fontSize: 12,
                              ),
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Gestión de Ventas',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.62),
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 0.6,
                              ),
                            ),
                          ],
                          // Tasa del dólar del día. Vivía flotando sobre el
                          // Home; se movió aquí, debajo de la info del
                          // usuario, porque no es algo que el vendedor
                          // necesite tener siempre a la vista. El chip se
                          // oculta solo si no hay tasa configurada.
                          const Padding(
                            padding: EdgeInsets.only(top: 8),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: UsdRateChip(),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          // Opciones del menú
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(8, 10, 8, 8),
              children: [
                // Gerente/supervisor: solo gestión de inventario/productos
                if (_inventoryOnly) ...[
                  _buildDrawerItem(
                    context,
                    icon: Icons.admin_panel_settings,
                    title: 'Administración',
                    subtitle: 'Inventario y productos',
                    onTap: () {
                      Navigator.pop(context);
                      Navigator.pushNamedAndRemoveUntil(
                        context,
                        '/admin-home',
                        (route) => false,
                      );
                    },
                  ),
                  _kSoftDivider,
                  _buildDrawerItem(
                    context,
                    icon: Icons.money_off,
                    title: 'Crear Egreso',
                    subtitle: 'Registrar salida de dinero',
                    onTap: () {
                      Navigator.pop(context);
                      Navigator.pushNamed(context, '/egreso');
                    },
                  ),
                  _kSoftDivider,
                  _buildDrawerItem(
                    context,
                    icon: Icons.settings,
                    title: 'Configuración',
                    subtitle: 'Sync, offline y preferencias',
                    onTap: () {
                      Navigator.pop(context);
                      Navigator.pushNamed(context, '/settings');
                    },
                  ),
                  _kSoftDivider,
                  if (_closedPendingCount > 0) ...[
                    _buildDrawerItem(
                      context,
                      icon: Icons.cloud_upload_outlined,
                      title: _closedPendingCount == 1
                          ? 'Cierre pendiente'
                          : 'Cierres pendientes ($_closedPendingCount)',
                      subtitle: 'Ver lo guardado para sincronizar',
                      onTap: () {
                        Navigator.pop(context);
                        Navigator.pushNamed(context, '/cierre-pendiente');
                      },
                    ),
                    _kSoftDivider,
                  ],
                ] else ...[
                  // Servicentro: solo combustibles (sin catálogo / mesas).
                  if (_modoServicentro) ...[
                    _buildDrawerItem(
                      context,
                      icon: Icons.local_gas_station,
                      title: 'Combustibles',
                      subtitle: 'Venta de servicentro',
                      onTap: () {
                        Navigator.pop(context);
                        Navigator.pushNamedAndRemoveUntil(
                          context,
                          '/servicentro',
                          (route) => false,
                        );
                      },
                    ),
                    _kSoftDivider,
                  ] else ...[
                    // Modo restaurante: el item de mesas va primero como entrada
                    // principal de la operación. La "Venta de Productos" se
                    // mantiene debajo (útil para venta de mostrador puntual).
                    if (_modoRestaurante) ...[
                      _buildDrawerItem(
                        context,
                        icon: Icons.table_restaurant,
                        title: 'Mesas y Comensales',
                        subtitle: 'Gestionar mesas y cuentas abiertas',
                        onTap: () {
                          Navigator.pop(context);
                          // Volver al flujo de mesas: si veníamos de una venta
                          // de mostrador puntual, ese contexto termina aquí.
                          SalesModeService.salirDeMostrador();
                          Navigator.pushNamedAndRemoveUntil(
                            context,
                            '/mesas',
                            (route) => false,
                          );
                        },
                      ),
                      _kSoftDivider,
                    ],

                    // Cocina (KDS). Solo si el usuario tiene cocinas asignadas:
                    // un vendedor sin cocina no debe verla, y un cocinero la ve
                    // aunque no maneje mesas.
                    if (_tieneCocinas) ...[
                      _buildDrawerItem(
                        context,
                        icon: Icons.soup_kitchen_outlined,
                        title: 'Cocina',
                        subtitle: 'Comandas pendientes de preparar',
                        onTap: () {
                          Navigator.pop(context);
                          Navigator.pushNamed(context, '/kds');
                        },
                      ),
                      _kSoftDivider,
                      _buildDrawerItem(
                        context,
                        icon: Icons.outdoor_grill_outlined,
                        title: 'Produccion',
                        subtitle: 'Tandas y porciones preparadas',
                        onTap: () {
                          Navigator.pop(context);
                          Navigator.pushNamed(context, '/produccion');
                        },
                      ),
                      _kSoftDivider,
                    ],

                    _buildDrawerItem(
                      context,
                      icon: Icons.shopping_cart,
                      title:
                          _modoRestaurante
                              ? 'Venta de Mostrador'
                              : 'Venta de Productos',
                      subtitle: 'Ir al catálogo de productos',
                      onTap: () {
                        Navigator.pop(context);
                        // Venta de mostrador = venta normal: no hay mesa ni
                        // comensal, así que el flujo vuelve a ser preorden local
                        // + checkout que pide cliente. No-op si la tienda no
                        // está en modo restaurante.
                        SalesModeService.activarMostrador();
                        Navigator.pushNamedAndRemoveUntil(
                          context,
                          '/categories',
                          (route) => false,
                        );
                      },
                    ),
                    _kSoftDivider,
                  ],

                  _buildDrawerItem(
                    context,
                    icon: Icons.lock_open,
                    title: 'Crear Apertura',
                    subtitle: 'Abrir caja para el día',
                    onTap: () {
                      Navigator.pop(context);
                      Navigator.pushNamed(context, '/apertura');
                    },
                  ),
                  _kSoftDivider,

                  _buildDrawerItem(
                    context,
                    icon: Icons.money_off,
                    title: 'Crear Egreso',
                    subtitle: 'Registrar salida de dinero',
                    onTap: () {
                      Navigator.pop(context);
                      Navigator.pushNamed(context, '/egreso');
                    },
                  ),
                  _kSoftDivider,

                  _buildDrawerItem(
                    context,
                    icon: Icons.receipt_long,
                    title: 'Venta Total',
                    subtitle: 'Ver productos vendidos',
                    onTap: () {
                      Navigator.pop(context);
                      Navigator.pushNamed(context, '/venta-total');
                    },
                  ),
                  _kSoftDivider,

                  _buildDrawerItem(
                    context,
                    icon: Icons.lock,
                    title: 'Crear Cierre',
                    subtitle: 'Cerrar caja del día',
                    onTap: () {
                      Navigator.pop(context);
                      Navigator.pushNamed(context, '/cierre');
                    },
                  ),
                  _kSoftDivider,
                  if (_closedPendingCount > 0) ...[
                    _buildDrawerItem(
                      context,
                      icon: Icons.cloud_upload_outlined,
                      title: _closedPendingCount == 1
                          ? 'Cierre pendiente'
                          : 'Cierres pendientes ($_closedPendingCount)',
                      subtitle: 'Ver lo guardado para sincronizar',
                      onTap: () {
                        Navigator.pop(context);
                        Navigator.pushNamed(context, '/cierre-pendiente');
                      },
                    ),
                    _kSoftDivider,
                  ],

                  _buildDrawerItem(
                    context,
                    icon: Icons.people,
                    title: 'Trabajadores de Turno',
                    subtitle: 'Gestionar trabajadores del turno',
                    onTap: () {
                      Navigator.pop(context);
                      Navigator.pushNamed(context, '/shift-workers');
                    },
                  ),
                  _kSoftDivider,

                  if (_canManageInventory) ...[
                    _buildDrawerItem(
                      context,
                      icon: Icons.admin_panel_settings,
                      title: 'Administración',
                      subtitle: 'Inventario y productos',
                      onTap: () {
                        Navigator.pop(context);
                        Navigator.pushNamed(context, '/admin-home');
                      },
                    ),
                    _kSoftDivider,
                  ],
                  _buildDrawerItem(
                    context,
                    icon: Icons.school_rounded,
                    title: 'Tutorial',
                    subtitle: 'Repetir el recorrido guiado',
                    onTap: _abrirTutorial,
                  ),
                  _kSoftDivider,

                  _buildDrawerItem(
                    context,
                    icon: Icons.settings,
                    title: 'Configuración',
                    subtitle: 'Sync, offline y preferencias',
                    onTap: () {
                      Navigator.pop(context);
                      Navigator.pushNamed(context, '/settings');
                    },
                  ),
                  _kSoftDivider,
                ],

                // Entrada oculta: solo visible para superadmins. Diagnóstico de
                // los datos guardados para trabajar offline.
                if (_isSuperAdmin) ...[
                  _buildDrawerItem(
                    context,
                    icon: Icons.storage,
                    title: 'Datos Offline',
                    subtitle: 'Ver datos guardados sin conexión',
                    onTap: () {
                      Navigator.pop(context);
                      Navigator.pushNamed(context, '/offline-data-viewer');
                    },
                  ),
                  _kSoftDivider,
                ],

                _buildDrawerItem(
                  context,
                  icon: Icons.logout,
                  title:
                      _inventoryOnly || _canManageInventory
                          ? 'Cambiar usuario / Salir'
                          : 'Cerrar Sesión',
                  subtitle: 'Salir o cambiar de cuenta en este dispositivo',
                  onTap: () {
                    // Cerrar drawer; la navegación post-logout usa globalNavigatorKey.
                    Navigator.pop(context);
                    AppDrawer.promptLogoutOrSwitchUser(
                      globalNavigatorKey.currentContext ?? context,
                    );
                  },
                ),
              ],
            ),
          ),

          // Footer
          Container(
            padding: EdgeInsets.fromLTRB(
              18,
              14,
              18,
              16 + MediaQuery.paddingOf(context).bottom,
            ),
            decoration: const BoxDecoration(
              color: VentiqHomeTheme.card,
              border: Border(top: BorderSide(color: VentiqHomeTheme.border)),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.info_outline,
                  size: 16,
                  color: VentiqHomeTheme.textSecondary,
                ),
                const SizedBox(width: 8),
                Text(
                  'Inventtia® Caja $_appVersion',
                  style: const TextStyle(
                    fontSize: 12,
                    color: VentiqHomeTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDrawerItem(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: ListTile(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        selectedTileColor: VentiqHomeTheme.primary.withValues(alpha: 0.10),
        tileColor: Colors.transparent,
        leading: Container(
          width: 38,
          height: 38,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: VentiqHomeTheme.primary.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, color: VentiqHomeTheme.primary, size: 20),
        ),
        title: Text(
          title,
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: VentiqHomeTheme.textPrimary,
          ),
        ),
        subtitle: Text(
          subtitle,
          style: const TextStyle(
            fontSize: 12,
            color: VentiqHomeTheme.textSecondary,
          ),
        ),
        onTap: onTap,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
        horizontalTitleGap: 12,
        minVerticalPadding: 9,
      ),
    );
  }
}
