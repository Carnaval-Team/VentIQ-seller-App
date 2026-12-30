import 'package:supabase_flutter/supabase_flutter.dart';
import 'user_preferences_service.dart';

/// Servicio para gestionar permisos y acceso por roles
class PermissionsService {
  static final PermissionsService _instance = PermissionsService._internal();
  factory PermissionsService() => _instance;
  PermissionsService._internal();

  final SupabaseClient _supabase = Supabase.instance.client;
  final UserPreferencesService _userPrefs = UserPreferencesService();

  // Cache del rol del usuario
  UserRole? _cachedRole;
  int? _cachedRoleStoreId;
  int? _cachedWarehouseId;
  String? _cachedUserId;

  // Cache de roles por tienda
  Map<int, UserRole>? _cachedRolesByStore;

  // SOLO PARA DESARROLLO: Forzar un rol específico
  UserRole? _forcedRole;

  /// SOLO PARA DESARROLLO: Forzar un rol específico para pruebas
  void forceRole(UserRole role) {
    print('⚠️ MODO DESARROLLO: Forzando rol a ${getRoleName(role)}');
    _forcedRole = role;
    _cachedRole = role;
  }

  /// SOLO PARA DESARROLLO: Limpiar rol forzado
  void clearForcedRole() {
    print('✅ Limpiando rol forzado');
    _forcedRole = null;
    clearCache();
  }

  Future<void> initializeSessionPermissions() async {
    final user = _supabase.auth.currentUser;
    if (user == null) {
      clearAllCache();
      return;
    }

    if (_cachedUserId == user.id && _cachedRolesByStore != null) return;

    clearAllCache();
    _cachedUserId = user.id;
    final storedUserId = await _userPrefs.getUserId();
    if (storedUserId == user.id) {
      final storedRoles = await _userPrefs.getUserRolesByStore();
      if (storedRoles.isNotEmpty) {
        _cachedRolesByStore = await _withDuenoOverride(
          storedRoles.map(
            (storeId, roleName) =>
                MapEntry(storeId, _convertStringToUserRole(roleName)),
          ),
        );
        final currentStoreId = await _userPrefs.getIdTienda();
        if (currentStoreId != null) {
          _cachedRole = _cachedRolesByStore![currentStoreId];
          _cachedRoleStoreId = currentStoreId;
        }
        return;
      }
    }

    await getUserRolesByStore();
  }

  /// Obtener el rol del usuario actual
  /// Primero intenta obtener del caché, luego de preferencias guardadas, y finalmente de la BD
  Future<UserRole> getUserRole() async {
    // Si hay un rol forzado (modo desarrollo), usarlo
    if (_forcedRole != null) {
      print('⚠️ USANDO ROL FORZADO: ${getRoleName(_forcedRole!)}');
      return _forcedRole!;
    }

    final currentStoreId = await _userPrefs.getIdTienda();

    // Si hay una tienda seleccionada, el rol debe ser store-aware
    if (currentStoreId != null) {
      if (_cachedRole != null && _cachedRoleStoreId == currentStoreId) {
        print(
          '💾 Usando rol en caché (tienda $currentStoreId): ${getRoleName(_cachedRole!)}',
        );
        return _cachedRole!;
      }

      final storeRole = await getUserRoleForStore(currentStoreId);
      if (storeRole != UserRole.none) {
        _cachedRole = storeRole;
        _cachedRoleStoreId = currentStoreId;
        return storeRole;
      }
    } else {
      // Sin tienda seleccionada, usar caché global si existe
      if (_cachedRole != null) {
        print('💾 Usando rol en caché: ${getRoleName(_cachedRole!)}');
        return _cachedRole!;
      }
    }

    try {
      final user = _supabase.auth.currentUser;
      if (user == null) {
        print('❌ No hay usuario autenticado');
        return UserRole.none;
      }

      _cachedUserId = user.id;
      print('🔍 Verificando roles para UUID: ${user.id}');

      // Obtener todos los roles por tienda para soportar usuarios con múltiples roles/tiendas
      final rolesByStore = await getUserRolesByStore();

      if (rolesByStore.isEmpty) {
        print('❌ No se encontró ningún rol para este usuario');
        _cachedRole = UserRole.none;
        _cachedRoleStoreId = currentStoreId;
        return UserRole.none;
      }

      // Si hay tienda actual, usar ese rol; de lo contrario, usar el rol de mayor jerarquía
      final role =
          currentStoreId != null && rolesByStore.containsKey(currentStoreId)
          ? rolesByStore[currentStoreId]!
          : _getHighestRole(rolesByStore);

      print('✅ ROL DETECTADO Y GUARDADO EN CACHÉ: ${getRoleName(role)}');
      _cachedRole = role;
      _cachedRoleStoreId = currentStoreId;
      return role;
    } catch (e) {
      print('❌ Error al obtener rol del usuario: $e');
      return UserRole.none;
    }
  }

  /// Retorna el rol de mayor jerarquía a partir de un mapa de roles por tienda
  UserRole _getHighestRole(Map<int, UserRole> rolesByStore) {
    final priority = {
      UserRole.dueno: 7,
      UserRole.gerente: 6,
      UserRole.supervisor: 5,
      UserRole.auditor: 4,
      UserRole.almacenero: 3,
      UserRole.recursosHumanos: 2,
      UserRole.vendedor: 1,
      UserRole.none: 0,
    };

    return rolesByStore.values.reduce(
      (a, b) => (priority[a] ?? 0) >= (priority[b] ?? 0) ? a : b,
    );
  }

  /// El Dueño también está en app_dat_gerente. Si la sesión guardó Gerente,
  /// se vuelve a leer app_dat_dueno para no ocultarle las ganancias.
  Future<Map<int, UserRole>> _withDuenoOverride(
    Map<int, UserRole> roles,
  ) async {
    final user = _supabase.auth.currentUser;
    if (user == null) return roles;

    try {
      final duenoData = await _supabase
          .from('app_dat_dueno')
          .select('id_tienda')
          .eq('uuid', user.id);
      if (duenoData.isEmpty) return roles;

      final upgraded = Map<int, UserRole>.from(roles);
      for (final record in duenoData) {
        final idTienda = (record['id_tienda'] as num).toInt();
        upgraded[idTienda] = UserRole.dueno;
      }
      return upgraded;
    } catch (e) {
      print('❌ No se pudo confirmar el rol Dueño: $e');
      return roles;
    }
  }

  /// Convertir string de rol a UserRole enum
  UserRole _convertStringToUserRole(String roleName) {
    switch (roleName.toLowerCase()) {
      case 'dueño':
      case 'dueno':
        return UserRole.dueno;
      case 'gerente':
        return UserRole.gerente;
      case 'supervisor':
        return UserRole.supervisor;
      case 'auditor':
        return UserRole.auditor;
      case 'almacenero':
        return UserRole.almacenero;
      case 'vendedor':
        return UserRole.vendedor;
      case 'recursos humanos':
        return UserRole.recursosHumanos;
      default:
        return UserRole.none;
    }
  }

  /// Obtener todos los roles del usuario para cada tienda
  /// Retorna: Map<idTienda, UserRole>
  Future<Map<int, UserRole>> getUserRolesByStore() async {
    final user = _supabase.auth.currentUser;
    if (user == null) {
      print('❌ No hay usuario autenticado');
      return {};
    }

    if (_cachedUserId == user.id && _cachedRolesByStore != null) {
      print('💾 Usando roles por tienda en caché: $_cachedRolesByStore');
      return _cachedRolesByStore!;
    }

    try {
      _cachedUserId = user.id;
      final storedUserId = await _userPrefs.getUserId();
      if (storedUserId == user.id) {
        final storedRoles = await _userPrefs.getUserRolesByStore();
        if (storedRoles.isNotEmpty) {
          _cachedRolesByStore = await _withDuenoOverride(
            storedRoles.map(
              (storeId, roleName) =>
                  MapEntry(storeId, _convertStringToUserRole(roleName)),
            ),
          );
          return _cachedRolesByStore!;
        }
      }

      final rolesByStore = <int, UserRole>{};
      print('🔍 Verificando roles por tienda para UUID: ${user.id}');

      // 0. Dueño: por encima del resto. También puede figurar como gerente
      // para que las RPC históricas lo autoricen, pero la app lo trata como Dueño.
      final duenoData = await _supabase
          .from('app_dat_dueno')
          .select('id_tienda')
          .eq('uuid', user.id);

      if (duenoData.isNotEmpty) {
        for (final record in duenoData) {
          final idTienda = (record['id_tienda'] as num).toInt();
          rolesByStore[idTienda] = UserRole.dueno;
          print('  ✅ Dueño en tienda: $idTienda');
        }
      }

      // 1. Gerentes - puede serlo en múltiples tiendas
      final gerenteData = await _supabase
          .from('app_dat_gerente')
          .select('id_tienda')
          .eq('uuid', user.id);

      if (gerenteData.isNotEmpty) {
        for (final record in gerenteData) {
          final idTienda = (record['id_tienda'] as num).toInt();
          // Dueño también se guarda como gerente para las RPC históricas.
          // Ese registro no debe bajar el rol de la tienda.
          if (rolesByStore.containsKey(idTienda)) continue;
          rolesByStore[idTienda] = UserRole.gerente;
          print('  ✅ Gerente en tienda: $idTienda');
        }
      }

      // 2. Supervisores - puede serlo en múltiples tiendas
      final supervisorData = await _supabase
          .from('app_dat_supervisor')
          .select('id_tienda')
          .eq('uuid', user.id);

      if (supervisorData.isNotEmpty) {
        for (final record in supervisorData) {
          final idTienda = record['id_tienda'] as int;
          // Si ya es gerente en esta tienda, mantener el rol más alto
          if (!rolesByStore.containsKey(idTienda)) {
            rolesByStore[idTienda] = UserRole.supervisor;
            print('  ✅ Supervisor en tienda: $idTienda');
          }
        }
      }

      // 3. Auditores - puede serlo en múltiples tiendas
      final auditorData = await _supabase
          .from('auditor')
          .select('id_tienda')
          .eq('uuid', user.id);

      if (auditorData.isNotEmpty) {
        for (final record in auditorData) {
          final idTienda = (record['id_tienda'] as num).toInt();
          // Si ya es gerente o supervisor en esta tienda, mantener el rol más alto
          if (!rolesByStore.containsKey(idTienda)) {
            rolesByStore[idTienda] = UserRole.auditor;
            print('  ✅ Auditor en tienda: $idTienda');
          }
        }
      }

      // 4. Almaceneros - puede serlo en múltiples almacenes (pero de una sola tienda)
      final almaceneroData = await _supabase
          .from('app_dat_almacenero')
          .select('id_almacen, app_dat_almacen(id_tienda)')
          .eq('uuid', user.id);

      if (almaceneroData.isNotEmpty) {
        for (final record in almaceneroData) {
          final idTienda = record['app_dat_almacen']['id_tienda'] as int;
          // Si ya es gerente o supervisor en esta tienda, mantener el rol más alto
          if (!rolesByStore.containsKey(idTienda)) {
            rolesByStore[idTienda] = UserRole.almacenero;
            print('  ✅ Almacenero en tienda: $idTienda');
          }
        }
      }

      // 5. Recursos Humanos - puede serlo en múltiples tiendas
      final rrhhData = await _supabase
          .from('app_dat_recursos_humanos')
          .select('id_tienda')
          .eq('uuid', user.id);

      if (rrhhData.isNotEmpty) {
        for (final record in rrhhData) {
          final idTienda = (record['id_tienda'] as num).toInt();
          // Si ya tiene un rol de mayor jerarquía, mantenerlo
          if (!rolesByStore.containsKey(idTienda)) {
            rolesByStore[idTienda] = UserRole.recursosHumanos;
            print('  ✅ Recursos Humanos en tienda: $idTienda');
          }
        }
      }

      // Nota: Los vendedores no se incluyen aquí porque no tienen acceso a la administración

      _cachedRolesByStore = rolesByStore;
      print('✅ Roles por tienda detectados: ${rolesByStore.length} tiendas');
      return rolesByStore;
    } catch (e) {
      print('❌ Error al obtener roles por tienda: $e');
      return {};
    }
  }

  /// Obtener el rol del usuario para una tienda específica
  /// Si la tienda está en el mapa, retorna ese rol
  /// Si no está pero el usuario tiene un solo rol, retorna ese rol
  /// Si no está y hay múltiples roles, retorna none
  Future<UserRole> getUserRoleForStore(int storeId) async {
    final cachedRole = _cachedRolesByStore?[storeId];
    if (cachedRole != null) return cachedRole;

    final rolesByStore = await getUserRolesByStore();

    // Si la tienda está en el mapa, retornar ese rol
    if (rolesByStore.containsKey(storeId)) {
      return rolesByStore[storeId]!;
    }

    // Si hay un solo rol en el mapa, asumir que es para esta tienda también
    if (rolesByStore.length == 1) {
      return rolesByStore.values.first;
    }

    // Si no hay roles o hay múltiples pero no coincide, retornar none
    return UserRole.none;
  }

  /// Obtener el almacén asignado al almacenero
  Future<int?> getAssignedWarehouse() async {
    if (_cachedWarehouseId != null) return _cachedWarehouseId;

    try {
      final user = _supabase.auth.currentUser;
      if (user == null) return null;

      final almaceneroData = await _supabase
          .from('app_dat_almacenero')
          .select('id_almacen')
          .eq('uuid', user.id)
          .maybeSingle();

      if (almaceneroData != null) {
        _cachedWarehouseId = almaceneroData['id_almacen'] as int?;
        return _cachedWarehouseId;
      }

      return null;
    } catch (e) {
      print('❌ Error al obtener almacén asignado: $e');
      return null;
    }
  }

  /// Limpiar caché de permisos
  /// NOTA: No limpia _cachedRolesByStore porque los roles por tienda no cambian
  /// al cambiar de tienda. Solo se limpia el rol individual y el almacén.
  void clearCache() {
    _cachedRole = null;
    _cachedRoleStoreId = null;
    _cachedWarehouseId = null;
    _cachedUserId = null;
    // NO limpiar _cachedRolesByStore - se mantiene durante toda la sesión
    print('🧹 Caché de permisos limpiado (roles por tienda preservados)');
  }

  /// Limpiar TODO el caché incluyendo roles por tienda
  /// Solo usar al cerrar sesión
  void clearAllCache() {
    _cachedRole = null;
    _cachedRoleStoreId = null;
    _cachedWarehouseId = null;
    _cachedUserId = null;
    _cachedRolesByStore = null;
    print('🧹 TODO el caché de permisos limpiado');
  }

  /// Superadmin global (`app_dat_superadmin.activo`), independiente del rol de tienda.
  Future<bool> isSuperAdmin() async {
    final user = _supabase.auth.currentUser;
    if (user == null) return false;
    try {
      final row = await _supabase
          .from('app_dat_superadmin')
          .select('id')
          .eq('uuid', user.id)
          .eq('activo', true)
          .maybeSingle();
      return row != null;
    } catch (e) {
      print('❌ Error verificando superadmin: $e');
      return false;
    }
  }

  /// Verificar si el usuario puede acceder a una pantalla
  /// Usa el rol de la tienda actualmente seleccionada
  Future<bool> canAccessScreen(String screenRoute) async {
    final currentStoreId = await _userPrefs.getIdTienda();
    UserRole role;

    if (currentStoreId != null) {
      // Obtener rol para la tienda actual
      role = await getUserRoleForStore(currentStoreId);
    } else {
      // Fallback al rol principal si no hay tienda seleccionada
      role = await getUserRole();
    }

    final permissions = _screenPermissions[screenRoute];

    if (role == UserRole.dueno) return true;

    if (permissions == null) {
      // Si no está en la matriz, permitir acceso por defecto
      return true;
    }

    return permissions.contains(role);
  }

  /// Verificar si el usuario puede realizar una acción
  /// Usa el rol de la tienda actualmente seleccionada
  Future<bool> canPerformAction(String action) async {
    final currentStoreId = await _userPrefs.getIdTienda();
    UserRole role;

    if (currentStoreId != null) {
      // Obtener rol para la tienda actual
      role = await getUserRoleForStore(currentStoreId);
    } else {
      // Fallback al rol principal si no hay tienda seleccionada
      role = await getUserRole();
    }

    final permissions = _actionPermissions[action];

    print('🔍 canPerformAction("$action")');
    print('  • Tienda actual: $currentStoreId');
    print('  • Rol detectado: ${getRoleName(role)}');
    print(
      '  • Permisos para esta acción: ${permissions?.map((r) => getRoleName(r)).join(", ") ?? "NO DEFINIDOS"}',
    );

    if (role == UserRole.dueno) {
      print('  ✅ Dueño: acceso completo');
      return true;
    }

    if (permissions == null) {
      // Si no está en la matriz, denegar por defecto
      print('  ❌ Acción no definida en matriz - DENEGADO');
      return false;
    }

    final hasPermission = permissions.contains(role);
    print(
      '  ${hasPermission ? "✅" : "❌"} Resultado: ${hasPermission ? "PERMITIDO" : "DENEGADO"}',
    );
    return hasPermission;
  }

  /// Obtener lista de pantallas permitidas para el rol
  /// Usa el rol de la tienda actualmente seleccionada
  Future<List<String>> getAllowedScreens() async {
    final currentStoreId = await _userPrefs.getIdTienda();
    UserRole role;

    if (currentStoreId != null) {
      // Obtener rol para la tienda actual
      role = await getUserRoleForStore(currentStoreId);
    } else {
      // Fallback al rol principal si no hay tienda seleccionada
      role = await getUserRole();
    }

    final allowedScreens = <String>[];

    _screenPermissions.forEach((route, roles) {
      if (role == UserRole.dueno || roles.contains(role)) {
        allowedScreens.add(route);
      }
    });

    return allowedScreens;
  }

  /// Obtener nombre del rol en español
  String getRoleName(UserRole role) {
    switch (role) {
      case UserRole.dueno:
        return 'Dueño';
      case UserRole.gerente:
        return 'Gerente';
      case UserRole.supervisor:
        return 'Supervisor';
      case UserRole.auditor:
        return 'Auditor';
      case UserRole.almacenero:
        return 'Almacenero';
      case UserRole.vendedor:
        return 'Dependiente';
      case UserRole.recursosHumanos:
        return 'Recursos Humanos';
      case UserRole.none:
        return 'Sin Rol';
    }
  }

  // =====================================================
  // MATRIZ DE PERMISOS POR PANTALLA
  // =====================================================
  static const Map<String, List<UserRole>> _screenPermissions = {
    // Dashboard
    '/dashboard': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.auditor,
      UserRole.almacenero,
    ],
    '/unified-dashboard': [UserRole.gerente, UserRole.auditor],
    '/dashboard-web': [UserRole.gerente, UserRole.auditor],

    // Productos (Almacenero tiene acceso solo lectura)
    '/products': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.auditor,
      UserRole.almacenero,
    ],
    '/products-dashboard': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.auditor,
      UserRole.almacenero,
    ],
    '/add-product': [UserRole.gerente, UserRole.supervisor],
    '/categories': [UserRole.gerente, UserRole.supervisor, UserRole.auditor],

    /// Listas de precios por TPV (D8): solo gerente; el dueño pasa siempre y
    /// el supervisor no la ve.
    '/price-lists': [UserRole.gerente],

    // Inventario (Almacenero NO tiene acceso a vista general)
    '/inventory': [UserRole.gerente, UserRole.supervisor, UserRole.auditor],
    '/inventory-operations': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.auditor,
      UserRole.almacenero,
    ],
    '/inventory-reception': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.almacenero,
    ],
    '/inventory-extraction': [UserRole.gerente],
    '/inventory-transfer': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.almacenero,
    ],
    '/inventory-adjustment': [UserRole.gerente, UserRole.supervisor],
    '/inventory-history': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.auditor,
      UserRole.almacenero,
    ],

    // Almacenes (Almacenero solo ve su almacén)
    '/warehouse': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.auditor,
      UserRole.almacenero,
    ],
    '/add-warehouse': [UserRole.gerente],

    // Ventas (Almacenero NO tiene acceso)
    '/sales': [UserRole.gerente, UserRole.supervisor, UserRole.auditor],
    '/promotions': [UserRole.gerente, UserRole.auditor],

    // Finanzas (Solo Gerente)
    '/financial': [UserRole.gerente, UserRole.auditor],
    '/financial-dashboard': [UserRole.gerente, UserRole.auditor],
    '/financial-reports': [UserRole.gerente, UserRole.auditor],
    '/financial-expenses': [UserRole.gerente, UserRole.auditor],
    '/financial-setup': [UserRole.gerente, UserRole.auditor],
    '/financial-configuration': [UserRole.gerente, UserRole.auditor],
    '/production-costs': [UserRole.gerente, UserRole.auditor],
    '/cost-assignments': [UserRole.gerente, UserRole.auditor],
    '/cost-audit': [UserRole.gerente, UserRole.auditor],
    '/exchange-rates': [UserRole.gerente, UserRole.auditor],

    // Marketing y CRM (Solo Gerente)
    '/marketing-dashboard': [UserRole.gerente],
    '/campaigns': [UserRole.gerente, UserRole.auditor],
    '/communications': [UserRole.gerente, UserRole.auditor],
    '/segments': [UserRole.gerente, UserRole.auditor],
    '/loyalty': [UserRole.gerente, UserRole.auditor],
    '/crm-dashboard': [UserRole.gerente, UserRole.auditor],
    '/crm-analytics': [UserRole.gerente, UserRole.auditor],
    // Compatibilidad: algunas pantallas usan /relationships
    '/crm-relationships': [UserRole.gerente, UserRole.auditor],
    '/relationships': [UserRole.gerente, UserRole.auditor],
    '/customers': [UserRole.gerente, UserRole.auditor],
    '/interacciones-clientes': [UserRole.gerente, UserRole.auditor],

    // Proveedores
    '/suppliers': [UserRole.gerente, UserRole.supervisor, UserRole.auditor],
    '/supplier-detail': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.auditor,
    ],
    '/add-supplier': [UserRole.gerente],
    '/supplier-reports': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.auditor,
    ],

    // Personal
    '/workers': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.auditor,
      UserRole.recursosHumanos,
    ],
    '/tpv-management': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.auditor,
    ],
    '/vendor-management': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.auditor,
    ],
    // Cocinas: configuración de estaciones (Fase 1 restaurante/cocina).
    // El almacenero no entra: administra almacenes de venta, no estaciones.
    '/cocinas-management': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.auditor,
    ],
    // Servicentro: config de combustibles (gerente).
    '/servicentro-management': [UserRole.gerente],

    // Recursos Humanos (Gerente, Supervisor y Recursos Humanos)
    '/hr-dashboard': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.recursosHumanos,
    ],
    '/hr-checkin': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.recursosHumanos,
    ],
    '/hr-checkout': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.recursosHumanos,
    ],
    '/hr-salary-report': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.recursosHumanos,
    ],
    '/hr-worker-config': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.recursosHumanos,
    ],

    // Configuración (Gerente y Supervisor)
    '/settings': [UserRole.gerente, UserRole.supervisor],
    '/excel-import': [UserRole.gerente],

    // Consignaciones
    '/consignacion': [UserRole.gerente, UserRole.supervisor, UserRole.auditor],

    // Cuentas por Cobrar (solo gerente/supervisor)
    '/cuentas-por-cobrar': [UserRole.gerente, UserRole.supervisor],
    '/fondo-inversion': [UserRole.dueno, UserRole.gerente],
    // Crear liquidación: misma puerta que el Fondo; el botón/card se
    // oculta además con canViewGanancias (solo dueño) en la UI.
    '/fondo-inversion/liquidacion': [UserRole.dueno, UserRole.gerente],
    '/compras': [UserRole.dueno, UserRole.gerente],
    // Fase 9 de Compras: el almacenero entra al panel de pendientes y a la
    // vista de facturas porque es quien recibe la mercancía, pero **sin
    // importes** (ver `canViewImportesCompras`). Dueño y gerente ven todo y
    // exportan.
    '/compras/pendientes': [
      UserRole.dueno,
      UserRole.gerente,
      UserRole.almacenero,
    ],
    '/compras/pendientes/detalle': [
      UserRole.dueno,
      UserRole.gerente,
      UserRole.almacenero,
    ],
    '/compras/facturas': [
      UserRole.dueno,
      UserRole.gerente,
      UserRole.almacenero,
    ],
    '/reportes': [UserRole.dueno, UserRole.gerente],

    // Dispositivos
    '/wifi-printers': [UserRole.gerente, UserRole.auditor],

    // Análisis
    '/analytics': [UserRole.gerente, UserRole.supervisor, UserRole.auditor],

    // Costos (alias de rutas históricas)
    '/restaurant-costs': [UserRole.gerente, UserRole.auditor],
  };

  // =====================================================
  // MATRIZ DE PERMISOS POR ACCIÓN
  // =====================================================
  static const Map<String, List<UserRole>> _actionPermissions = {
    // Productos
    'product.create': [UserRole.gerente, UserRole.supervisor],
    'product.edit': [UserRole.gerente, UserRole.supervisor],
    'product.delete': [UserRole.gerente],
    'product.view': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.auditor,
      UserRole.almacenero,
    ],

    // Inventario
    'inventory.create_reception': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.almacenero,
    ],
    'inventory.create_extraction': [UserRole.gerente],
    'inventory.create_transfer': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.almacenero,
    ],
    'inventory.complete_transfer': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.almacenero,
    ],
    'inventory.create_adjustment': [UserRole.gerente],
    'inventory.approve_adjustment': [UserRole.gerente, UserRole.supervisor],

    /// Etiquetar stock sin lote (código + fecha) en productos es_por_lotes.
    'inventory.assign_lote': [UserRole.gerente, UserRole.supervisor],

    /// Combustibles: «Recibir más» y «Existencia inicial» del isotanque
    /// (`fn_combustible_recibir_mas` / `fn_combustible_asignar_inicial`).
    /// El dueño pasa siempre; el servidor vuelve a validar el rol.
    'inventory.receive_fuel': [UserRole.gerente],

    /// Combustibles: «Mermar» del isotanque
    /// (`fn_combustible_registrar_merma`, que crea la extracción).
    'inventory.shrink_fuel': [UserRole.gerente],

    /// Combustibles: «Liquidar» del isotanque
    /// (`fn_fdi_crear_liquidacion_combustible`, que exige gerente/superadmin).
    /// El dueño pasa siempre; el servidor vuelve a validar el rol.
    'inventory.liquidate_fuel': [UserRole.gerente],
    'inventory.view': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.auditor,
      UserRole.almacenero,
    ],

    // Almacenes
    'warehouse.create': [UserRole.gerente],
    'warehouse.edit': [UserRole.gerente],
    'warehouse.delete': [UserRole.gerente],
    'warehouse.view': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.auditor,
      UserRole.almacenero,
    ],

    // Trabajadores
    'worker.create': [UserRole.gerente],
    'worker.edit': [UserRole.gerente],
    'worker.delete': [UserRole.gerente],
    'worker.view': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.auditor,
      UserRole.recursosHumanos,
    ],

    // Ventas
    'sales.view': [UserRole.gerente, UserRole.supervisor, UserRole.auditor],
    'sales.view_realtime': [UserRole.gerente, UserRole.auditor],
    'sales.modify': [UserRole.gerente],

    // Proveedores
    'supplier.create': [UserRole.gerente],
    'supplier.edit': [UserRole.gerente],
    'supplier.delete': [UserRole.gerente],
    'supplier.view': [UserRole.gerente, UserRole.supervisor, UserRole.auditor],
    'supplier.invoice.delete': [UserRole.gerente],

    // Finanzas
    'financial.view': [UserRole.gerente, UserRole.auditor],
    'financial.edit': [UserRole.gerente],
    'financial.approve': [UserRole.dueno],
    'financial.limit': [UserRole.dueno],

    // Configuración
    'settings.view': [UserRole.gerente, UserRole.supervisor],
    'settings.edit': [UserRole.gerente],

    // TPVs
    'tpv.create': [UserRole.gerente],
    'tpv.edit': [UserRole.gerente],
    'tpv.delete': [UserRole.gerente],

    // Listas de precios por TPV (D8): gerente y dueño. El supervisor no edita
    // ni ve la pantalla; el servidor vuelve a validar el rol.
    'price_list.view': [UserRole.gerente],
    'price_list.edit': [UserRole.gerente],
    'price_list.import': [UserRole.gerente],

    // Vendedores / asignación TPV
    'vendor.assign_tpv': [UserRole.gerente],
    'vendor.unassign_tpv': [UserRole.gerente],
    'vendor.create': [UserRole.gerente],
    'vendor.delete': [UserRole.gerente],
    'vendor.edit_price_permission': [UserRole.gerente],

    // Clientes (CRM)
    'customer.create': [UserRole.gerente],
    'customer.edit': [UserRole.gerente],
    'customer.delete': [UserRole.gerente],

    // CRM - Relaciones
    'crm.relationship.create': [UserRole.gerente],
    'crm.relationship.edit': [UserRole.gerente],
    'crm.relationship.delete': [UserRole.gerente],

    // Marketing
    'marketing.create': [UserRole.gerente],
    'marketing.edit': [UserRole.gerente],
    'marketing.delete': [UserRole.gerente],

    // Consignaciones
    'consignacion.create': [UserRole.gerente, UserRole.supervisor],
    'consignacion.edit': [UserRole.gerente, UserRole.supervisor],
    'consignacion.delete': [UserRole.gerente, UserRole.supervisor],
    'consignacion.confirm': [UserRole.gerente, UserRole.supervisor],

    // Carnaval: exportar órdenes mostradas (datos de clientes y ventas)
    'carnaval.export': [UserRole.gerente, UserRole.supervisor],

    // Cuentas por Cobrar
    'cxc.view': [UserRole.gerente, UserRole.supervisor],
    'cxc.liquidate': [UserRole.gerente, UserRole.supervisor],
    'cxc.block': [UserRole.gerente, UserRole.supervisor],

    // Impresoras / dispositivos
    'printers.edit': [UserRole.gerente],

    // Recursos Humanos
    'hr.checkin': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.recursosHumanos,
    ],
    'hr.checkout': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.recursosHumanos,
    ],
    'hr.salary_report': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.recursosHumanos,
    ],
    'hr.worker_config': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.recursosHumanos,
    ],
    'hr.dashboard': [
      UserRole.gerente,
      UserRole.supervisor,
      UserRole.recursosHumanos,
    ],
  };

  /// Ganancias, márgenes y costos de venta: solo el Dueño.
  Future<bool> canViewGanancias() async {
    final currentStoreId = await _userPrefs.getIdTienda();
    final role = currentStoreId != null
        ? await getUserRoleForStore(currentStoreId)
        : await getUserRole();
    return role == UserRole.dueno;
  }

  // =====================================================
  // EXPORTACIÓN DE INVENTARIO CON PRECIOS
  // =====================================================

  /// Roles que exportan el inventario con costos, ganancias y % de ganancia.
  /// Excepción acotada a esa exportación: el Auditor la necesita para auditar
  /// existencias valoradas. En el resto de la app los costos y márgenes siguen
  /// siendo solo del Dueño ([canViewGanancias]).
  static const List<UserRole> rolesExportInventarioConCostos = [
    UserRole.dueno,
    UserRole.auditor,
  ];

  /// Roles que exportan el inventario con el precio de venta (sin costos).
  static const List<UserRole> rolesExportInventarioConPrecioVenta = [
    UserRole.dueno,
    UserRole.gerente,
    UserRole.auditor,
  ];

  static bool puedeExportarInventarioConCostosPara(UserRole rol) =>
      rolesExportInventarioConCostos.contains(rol);

  static bool puedeExportarInventarioConPrecioVentaPara(UserRole rol) =>
      rolesExportInventarioConPrecioVenta.contains(rol);

  /// «Exportar IPV» (inventario + columna Disponible): Dueño y Gerente.
  static bool puedeExportarIpvPara(UserRole rol) =>
      rol == UserRole.dueno || rol == UserRole.gerente;

  /// En el IPV los precios (costo, venta y ganancia) solo los ve el Dueño; al
  /// Gerente le llegan únicamente los movimientos de inventario.
  static bool puedeVerPreciosIpvPara(UserRole rol) => rol == UserRole.dueno;

  /// Detalle de una operación de Apertura/Cierre de caja en Inventario →
  /// Movimientos. El Dueño entra (antes quedaba fuera de la lista y recibía
  /// «Acceso Denegado» aunque la operación ya estuviera visible). Comparar el
  /// enum evita depender del nombre en español del rol.
  static bool puedeVerDetallesAperturaCierre(UserRole rol) =>
      rol == UserRole.dueno ||
      rol == UserRole.gerente ||
      rol == UserRole.supervisor ||
      rol == UserRole.almacenero;

  // =====================================================
  // IMPORTES DE COMPRAS (fase 9: pendientes y facturas)
  // =====================================================

  /// Roles que ven importes, costos y pueden exportar en Compras →
  /// Pendientes/Facturas.
  ///
  /// El almacenero entra a esas pantallas para saber **qué falta por recibir**,
  /// pero no ve dinero: las columnas de importe desaparecen y los bloques de
  /// monto se sustituyen por conteos.
  static const List<UserRole> rolesConImportesCompras = [
    UserRole.dueno,
    UserRole.gerente,
  ];

  /// Deriva «puede ver importes» del rol de la tienda seleccionada.
  ///
  /// No es un toggle libre: la regla sale de [rolesConImportesCompras] y las
  /// pantallas reciben el booleano ya resuelto (o lo piden aquí si se abren
  /// por ruta).
  Future<bool> canViewImportesCompras() async {
    final currentStoreId = await _userPrefs.getIdTienda();
    final role = currentStoreId != null
        ? await getUserRoleForStore(currentStoreId)
        : await getUserRole();
    return puedeVerImportesPara(role);
  }

  /// La regla de «sin importes», aislada del I/O para poder probarla con
  /// cualquier rol sin sesión.
  static bool puedeVerImportesPara(UserRole rol) =>
      rolesConImportesCompras.contains(rol);

  /// Puede asignar o quitar el rol Dueño.
  Future<bool> canAssignDueno() async {
    if (await isSuperAdmin()) return true;
    return canViewGanancias();
  }
}

/// Enum de roles de usuario
enum UserRole {
  dueno,
  gerente,
  supervisor,
  auditor,
  almacenero,
  vendedor,
  recursosHumanos,
  none,
}
