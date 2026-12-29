import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'user_preferences_service.dart';
import 'session_cache_manager.dart';
import 'drawer_menu_service.dart';
import '../utils/platform_utils.dart';
import '../utils/web_reload.dart' as web_reload;

class Store {
  final int id;
  final String denominacion;
  final String? direccion;
  final String? ubicacion;
  final DateTime createdAt;

  Store({
    required this.id,
    required this.denominacion,
    this.direccion,
    this.ubicacion,
    required this.createdAt,
  });

  factory Store.fromJson(Map<String, dynamic> json) {
    return Store(
      id: _idDe(json['id_tienda']),
      denominacion: json['denominacion'] as String,
      direccion: json['direccion'] as String?,
      ubicacion: json['ubicacion'] as String?,
      createdAt: DateTime.parse(json['created_at'] as String),
    );
  }

  static int _idDe(Object? valor) {
    if (valor is int) return valor;
    if (valor is num) return valor.toInt();
    return int.parse(valor.toString());
  }

  Map<String, dynamic> toJson() {
    return {
      'id_tienda': id,
      'denominacion': denominacion,
      'direccion': direccion,
      'ubicacion': ubicacion,
      'created_at': createdAt.toIso8601String(),
    };
  }
}

class StoreSelectorService extends ChangeNotifier {
  static final StoreSelectorService _instance =
      StoreSelectorService._internal();
  factory StoreSelectorService() => _instance;
  StoreSelectorService._internal();

  static const String _selectedStoreKey = 'selected_store_id';
  final SupabaseClient _supabase = Supabase.instance.client;
  final UserPreferencesService _userPreferencesService =
      UserPreferencesService();

  List<Store> _userStores = [];
  Store? _selectedStore;
  bool _isLoading = false;
  bool _isInitialized = false;
  Future<void>? _initializationFuture;

  List<Store> get userStores => _userStores;
  Store? get selectedStore => _selectedStore;
  bool get isLoading => _isLoading;
  bool get hasMultipleStores => _userStores.length > 1;
  bool get isInitialized => _isInitialized;

  /// Inicializar el servicio cargando las tiendas del usuario
  Future<void> initialize() {
    if (_isInitialized) {
      return _refreshSelectedStore();
    }

    if (_initializationFuture != null) {
      return _initializationFuture!;
    }

    _initializationFuture = _initializeInternal();
    return _initializationFuture!;
  }

  Future<void> _refreshSelectedStore() async {
    try {
      if (_userStores.isEmpty) {
        await _loadUserStores();
      }
      await _loadSelectedStore();
      notifyListeners();
    } catch (e) {
      print('❌ Error refreshing selected store: $e');
    }
  }

  Future<void> _initializeInternal() async {
    _isLoading = true;
    notifyListeners();

    try {
      await _loadUserStores();
      await _loadSelectedStore();
      _isInitialized = true;
    } catch (e) {
      print('Error initializing StoreSelectorService: $e');
    } finally {
      _isLoading = false;
      _initializationFuture = null;
      notifyListeners();
    }
  }

  /// Cargar tiendas del usuario desde la base de datos
  Future<void> _loadUserStores() async {
    try {
      final user = _supabase.auth.currentUser;
      if (user == null) {
        throw Exception('Usuario no autenticado');
      }

      print('🏪 Cargando tiendas para usuario: ${user.id}');

      final response = await _supabase.rpc(
        'fn_listar_tiendas_gerente',
        params: {'p_uuid_usuario': user.id},
      );

      print('🏪 Respuesta tiendas: $response');

      final cargadas = <Store>[];
      if (response != null && response is List && response.isNotEmpty) {
        cargadas.addAll(
          response.map(
            (storeData) => Store.fromJson(storeData as Map<String, dynamic>),
          ),
        );
      }

      // La RPC solo devuelve gerencias y auditorías. El dueño de una tienda
      // donde no figura como gerente (caso Los Chanas) no aparece, y al
      // recargar el selector sustituía esa tienda por la primera de la lista.
      await _agregarTiendasDueno(user.id, cargadas);

      if (cargadas.isNotEmpty) {
        _userStores = cargadas;
        print('🏪 Tiendas cargadas: ${_userStores.length}');
      } else {
        // Ni gerencia ni dueño: supervisor, almacenero o RRHH.
        print('⚠️ No se encontraron tiendas de gerente o dueño, verificando otros roles admin...');
        await _loadAdminRoleStores(user.id);
      }
    } catch (e) {
      print('❌ Error cargando tiendas: $e');
      // Sin tiendas no se inventan: el selector muestra vacío y la pantalla
      // que dependa de una tienda debe pedir selección (fase 3 del plan).
      _userStores = [];
    }
  }

  /// Añade las tiendas donde el usuario es dueño y todavía no están en [destino].
  Future<void> _agregarTiendasDueno(String userUuid, List<Store> destino) async {
    try {
      final duenoData = await _supabase
          .from('app_dat_dueno')
          .select(
            'id_tienda, app_dat_tienda(id, denominacion, direccion, created_at)',
          )
          .eq('uuid', userUuid);

      final vistos = destino.map((store) => store.id).toSet();
      for (final record in duenoData) {
        final idTienda = Store._idDe(record['id_tienda']);
        if (!vistos.add(idTienda)) continue;
        final tienda = record['app_dat_tienda'];
        if (tienda is Map) {
          destino.add(_storeFromTiendaMap(Map<String, dynamic>.from(tienda)));
          continue;
        }
        final fila = await _supabase
            .from('app_dat_tienda')
            .select('id, denominacion, direccion, created_at')
            .eq('id', idTienda)
            .maybeSingle();
        if (fila != null) destino.add(_storeFromTiendaMap(fila));
      }
      print('🏪 Tiendas de dueño incorporadas: ${destino.length}');
    } catch (e) {
      print('❌ Error cargando tiendas de dueño: $e');
    }
  }

  /// Cargar tiendas asignadas a roles administrativos distintos de gerente
  Future<void> _loadAdminRoleStores(String userUuid) async {
    try {
      // Dueño sin fila de gerente: la RPC vacía no debe dejarlo sin tiendas.
      final deDueno = <Store>[];
      await _agregarTiendasDueno(userUuid, deDueno);
      if (deDueno.isNotEmpty) {
        _userStores = deDueno;
        print('🏪 Tiendas Dueño cargadas: ${_userStores.length}');
        return;
      }

      // Supervisor
      final supervisorData = await _supabase
          .from('app_dat_supervisor')
          .select('id_tienda, app_dat_tienda(id, denominacion, direccion, created_at)')
          .eq('uuid', userUuid);

      if (supervisorData.isNotEmpty) {
        _userStores = _mapRoleDataToStores(supervisorData);
        print('🏪 Tiendas Supervisor cargadas: ${_userStores.length}');
        return;
      }

      // Auditor
      final auditorData = await _supabase
          .from('auditor')
          .select('id_tienda, app_dat_tienda(id, denominacion, direccion, created_at)')
          .eq('uuid', userUuid);

      if (auditorData.isNotEmpty) {
        _userStores = _mapRoleDataToStores(auditorData);
        print('🏪 Tiendas Auditor cargadas: ${_userStores.length}');
        return;
      }

      // Almacenero
      final almaceneroData = await _supabase
          .from('app_dat_almacenero')
          .select('id_almacen, app_dat_almacen(id_tienda, app_dat_tienda(id, denominacion, direccion, created_at))')
          .eq('uuid', userUuid);

      if (almaceneroData.isNotEmpty) {
        final stores = <Store>[];
        for (final record in almaceneroData) {
          final almacen = record['app_dat_almacen'] as Map<String, dynamic>?;
          final tienda = almacen?['app_dat_tienda'] as Map<String, dynamic>?;
          if (tienda != null) {
            stores.add(_storeFromTiendaMap(tienda));
          }
        }
        _userStores = stores;
        print('🏪 Tiendas Almacenero cargadas: ${_userStores.length}');
        return;
      }

      // Recursos Humanos
      await _loadHRStores(userUuid);
    } catch (e) {
      print('❌ Error cargando tiendas por rol admin: $e');
      _userStores = [];
    }
  }

  /// Helper para convertir registros de rol a lista de Store
  List<Store> _mapRoleDataToStores(List<dynamic> roleData) {
    return roleData
        .where((r) => r['app_dat_tienda'] != null)
        .map((r) => _storeFromTiendaMap(r['app_dat_tienda'] as Map<String, dynamic>))
        .toList();
  }

  /// Helper para construir un Store desde un mapa de app_dat_tienda
  Store _storeFromTiendaMap(Map<String, dynamic> tienda) {
    return Store(
      id: Store._idDe(tienda['id']),
      denominacion: tienda['denominacion'] as String,
      direccion: tienda['direccion'] as String?,
      ubicacion: null,
      createdAt: tienda['created_at'] != null
          ? DateTime.parse(tienda['created_at'] as String)
          : DateTime.now(),
    );
  }

  /// Cargar tienda seleccionada desde preferencias
  Future<void> _loadSelectedStore() async {
    try {
      if (_userStores.isEmpty) {
        _selectedStore = null;
        return;
      }

      final prefs = await SharedPreferences.getInstance();
      final storedStoreId = prefs.getInt(_selectedStoreKey);
      final currentStoreId = await _userPreferencesService.getIdTienda();
      int? selectedStoreId = currentStoreId;

      if (selectedStoreId == null && storedStoreId != null) {
        selectedStoreId = storedStoreId;
        await _userPreferencesService.updateSelectedStore(storedStoreId);
      }

      if (selectedStoreId != null) {
        _selectedStore = tiendaSeleccionada(
          tiendas: _userStores,
          idGuardado: selectedStoreId,
        );
      } else {
        // Seleccionar la tienda principal por defecto
        _selectedStore = _userStores.firstWhere(
          (store) => store.denominacion == 'Tienda Principal',
          orElse: () => _userStores.first,
        );
        await _userPreferencesService.updateSelectedStore(_selectedStore!.id);
        selectedStoreId = _selectedStore!.id;
      }

      // La preferencia manda. Si el id guardado no está en la lista, se
      // conserva: no se reescribe con otra tienda.
      final resolvedStoreId = _selectedStore?.id;
      if (resolvedStoreId != null && storedStoreId != resolvedStoreId) {
        await prefs.setInt(_selectedStoreKey, resolvedStoreId);
      }

      print(
        '🏪 Tienda seleccionada: ${_selectedStore?.denominacion} (ID: ${_selectedStore?.id})',
      );
    } catch (e) {
      print('❌ Error cargando tienda seleccionada: $e');
      if (_userStores.isNotEmpty) {
        _selectedStore = _userStores.first;
      } else {
        _selectedStore = null;
      }
    }
  }

  /// Cambiar tienda seleccionada
  Future<void> selectStore(Store store) async {
    if (_selectedStore?.id == store.id) return;

    _selectedStore = store;

    // Guardar en preferencias ANTES de invalidar cachés / recargar, para que
    // al re-resolver el rol y (en Web) al recargar la página, la tienda nueva
    // ya esté persistida.
    await _userPreferencesService.updateSelectedStore(store.id);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_selectedStoreKey, store.id);

    // Invalidar los cachés en memoria que dependen de la tienda (rol,
    // suscripción, consignaciones). Sin esto, los singletons muestran datos
    // de la tienda anterior.
    await SessionCacheManager.clearForStoreSwitch();
    await DrawerMenuService.prepare();

    print('🏪 Tienda cambiada a: ${store.denominacion} (ID: ${store.id})');

    notifyListeners();
  }

  /// Recarga la página en Web para descartar el estado en memoria de las
  /// pantallas ya montadas (listas, controllers) que sobreviven al cambio de
  /// tienda y seguirían mostrando datos de la tienda anterior.
  ///
  /// DEBE llamarse al FINAL del flujo de cambio de tienda, después de haber
  /// persistido todo en preferencias, porque tras esta llamada el navegador
  /// descarga la página y el código posterior podría no ejecutarse.
  /// En móvil/desktop es un no-op (allí se confía en notifyListeners + la
  /// invalidación de cachés).
  void reloadAfterStoreSwitchIfWeb() {
    if (PlatformUtils.isWeb) {
      web_reload.reloadPage();
    }
  }

  /// Obtener ID de la tienda seleccionada (compatibilidad con código existente)
  int? getSelectedStoreId() {
    return _selectedStore?.id;
  }

  /// Id que deben usar las consultas: el persistido en preferencias.
  ///
  /// `getSelectedStoreId()` es solo la copia en memoria. Si el app bar guardó
  /// otra tienda, esta lectura alinea la memoria antes de devolver el id.
  /// La primera vez inicializa el selector (elige y persiste una tienda si
  /// todavía no había ninguna).
  Future<int?> resolveSelectedStoreId() async {
    if (!_isInitialized) {
      await initialize();
    } else {
      await syncSelectedStore(notify: false);
    }
    return _selectedStore?.id ?? await _userPreferencesService.getIdTienda();
  }

  /// Sincronizar tienda seleccionada con preferencias (Dashboard).
  ///
  /// La preferencia manda. Si el id guardado no está en la lista cargada, se
  /// conserva ese id: no se sustituye por la primera tienda.
  Future<void> syncSelectedStore({bool notify = true}) async {
    final selectedStoreId = await _userPreferencesService.getIdTienda();
    if (selectedStoreId == null) return;
    if (_selectedStore?.id == selectedStoreId) return;

    if (_userStores.isEmpty) {
      await _loadUserStores();
    }

    final coincidencia = _userStores.where((store) => store.id == selectedStoreId);
    if (coincidencia.isNotEmpty) {
      _selectedStore = coincidencia.first;
    } else {
      _selectedStore = Store(
        id: selectedStoreId,
        denominacion: 'Tienda $selectedStoreId',
        createdAt: DateTime.now(),
      );
    }

    final prefs = await SharedPreferences.getInstance();
    if (prefs.getInt(_selectedStoreKey) != selectedStoreId) {
      await prefs.setInt(_selectedStoreKey, selectedStoreId);
    }
    if (notify) {
      notifyListeners();
    }
  }

  /// Refrescar lista de tiendas
  Future<void> refresh() async {
    await _loadUserStores();
    await _loadSelectedStore();
    notifyListeners();
  }

  /// Cargar tiendas asignadas a un usuario de Recursos Humanos
  Future<void> _loadHRStores(String userUuid) async {
    try {
      final rrhhData = await _supabase
          .from('app_dat_recursos_humanos')
          .select('id_tienda, app_dat_tienda(id, denominacion, direccion, created_at)')
          .eq('uuid', userUuid);

      print('🏪 Tiendas HR encontradas: ${rrhhData.length}');

      if (rrhhData.isNotEmpty) {
        _userStores = rrhhData
            .where((r) => r['app_dat_tienda'] != null)
            .map((r) {
              final tienda = r['app_dat_tienda'] as Map<String, dynamic>;
              return Store(
                id: Store._idDe(tienda['id']),
                denominacion: tienda['denominacion'] as String,
                direccion: tienda['direccion'] as String?,
                ubicacion: null,
                createdAt: tienda['created_at'] != null
                    ? DateTime.parse(tienda['created_at'] as String)
                    : DateTime.now(),
              );
            })
            .toList();
        print('🏪 Tiendas HR cargadas: ${_userStores.length}');
      } else {
        print('⚠️ No se encontraron tiendas para el usuario Recursos Humanos');
        _userStores = [];
      }
    } catch (e) {
      print('❌ Error cargando tiendas HR: $e');
      _userStores = [];
    }
  }

  /// Limpia el caché en memoria de tiendas y selección. Usar al cerrar sesión
  /// para forzar la recarga de tiendas/roles del nuevo usuario.
  void clear() {
    _userStores = [];
    _selectedStore = null;
    _isInitialized = false;
    _initializationFuture = null;
    notifyListeners();
    print('🧹 StoreSelectorService limpiado (logout)');
  }
}

/// Tienda que debe quedar activa.
///
/// Si [idGuardado] está en [tiendas], esa. Si no está, se conserva el id
/// guardado en vez de caer en la primera tienda de la lista.
Store? tiendaSeleccionada({
  required List<Store> tiendas,
  required int? idGuardado,
}) {
  if (idGuardado != null) {
    for (final tienda in tiendas) {
      if (tienda.id == idGuardado) return tienda;
    }
    return Store(
      id: idGuardado,
      denominacion: 'Tienda $idGuardado',
      createdAt: DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
  if (tiendas.isEmpty) return null;
  return tiendas.first;
}
