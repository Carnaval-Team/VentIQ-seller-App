import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../config/net_policy.dart';
import 'escrituras_en_vuelo.dart';
import 'user_preferences_service.dart';
import 'puntos_local_service.dart';
import 'category_service.dart';
import 'expense_subcategory_service.dart';
import 'product_service.dart';
import 'payment_method_service.dart';
import '../models/payment_method.dart' as pm;
import '../models/price_list_cache.dart';
import 'turno_service.dart';
import 'reauthentication_service.dart';
import 'store_config_service.dart';
import 'cxc_solicitud_service.dart';
import 'servicentro_service.dart';
import 'shift_workers_service.dart';
import 'promotion_service.dart';
import 'product_detail_service.dart';
import 'offline_license_service.dart';
import 'admin_inventory_service.dart';
import 'inventory_service.dart';
import 'offline_database_service.dart';
import 'connectivity_service.dart';
import 'currency_service.dart';
import 'product_recipe_cache_service.dart';
import 'price_list_cache_service.dart';
import '../utils/price_utils.dart';
import '../utils/uuid_generator.dart';
import '../utils/fecha_rpc.dart';
import '../utils/cadena_por_clave.dart';
import '../money/fondo_caja_moneda.dart';
import '../money/politica_moneda_store.dart';
import '../money/venta_v1_envio.dart';
import 'venta_v1_cliente.dart';
import 'rpc_m01.dart';
import '../models/expense.dart';

/// Servicio para sincronización automática periódica de datos
/// Se ejecuta cuando el modo offline NO está activado para mantener datos actualizados
class AutoSyncService {
  static final AutoSyncService _instance = AutoSyncService._internal();
  factory AutoSyncService() => _instance;
  AutoSyncService._internal();

  final UserPreferencesService _userPreferencesService =
      UserPreferencesService();
  final ReauthenticationService _reauthService = ReauthenticationService();
  final PromotionService _promotionService = PromotionService();
  final ProductDetailService _productDetailService = ProductDetailService();

  Timer? _syncTimer;
  bool _isRunning = false;

  /// Fuente del jitter del intervalo. En una instancia, no `Random()` por uso.
  final Random _azar = Random();
  // Toda escritura contra el servidor o la cola local pasa por [_enExclusiva]:
  // dos pasadas simultáneas subían la misma venta o cerraban un turno antes
  // de que llegaran sus ventas.
  Completer<void>? _syncActivo;
  final Set<SyncModule> _modulosEncolados = {};
  Future<Map<String, dynamic>>? _turnoQueueInFlight;
  final Map<String, Future<int?>> _aperturaInFlight = {};
  // Dos entradas de cola del mismo turno real (distinto local_id) abrían en
  // paralelo: se encadenan por TPV + vendedor.
  final CadenaPorClave _aperturaPorTpv = CadenaPorClave();
  DateTime? _lastSyncTime;
  DateTime? _lastReconnectSyncAt;
  int _syncCount = 0;

  // Configuración
  static const Duration _syncInterval = Duration(minutes: 1); // Cada 1 minuto

  /// Intervalo de la sync de fondo según la red.
  ///
  /// En 2G una pasada puede ocupar el enlace minutos: sondear cada minuto es
  /// gastar el ancho de banda en nosotros mismos. En wifi/4G se mantiene el
  /// minuto de siempre.
  Duration get _intervaloSync =>
      NetPolicy.instance.esLenta
          ? const Duration(minutes: 5)
          : _syncInterval;

  /// Variación aleatoria del intervalo (hacia arriba o hacia abajo).
  ///
  /// Sin ella, tres cajas que abren a la misma hora sincronizan en lockstep y
  /// pican al servidor a la vez.
  static const double _jitterFraccion = 0.15;
  static const Duration _syncTimeout = Duration(
    minutes: 5,
  ); // Timeout de 5 minutos
  /// Evita sync ligera en ráfaga (Wi‑Fi inestable, resume + stream duplicado).
  static const Duration _reconnectSyncDebounce = Duration(seconds: 45);

  // Stream para notificar eventos de sincronización
  final StreamController<AutoSyncEvent> _syncEventController =
      StreamController<AutoSyncEvent>.broadcast();
  Stream<AutoSyncEvent> get syncEventStream => _syncEventController.stream;

  /// Estado actual del servicio
  bool get isRunning => _isRunning;
  bool get isSyncing => _syncActivo != null;
  bool get _isSyncing => _syncActivo != null;

  /// Ejecuta [tarea] cuando no haya otra sincronización activa. Las llamadas
  /// concurrentes esperan su turno en vez de descartarse.
  Future<T> _enExclusiva<T>(Future<T> Function() tarea) async {
    while (_syncActivo != null) {
      await _syncActivo!.future;
    }
    final activo = Completer<void>();
    _syncActivo = activo;
    try {
      return await tarea();
    } finally {
      _syncActivo = null;
      activo.complete();
      _lanzarEncolados();
    }
  }

  void _lanzarEncolados() {
    if (_modulosEncolados.isEmpty) return;
    final modulos = Set<SyncModule>.from(_modulosEncolados);
    _modulosEncolados.clear();
    print('🔁 Ejecutando sincronización encolada (${modulos.length} módulos)');
    unawaited(_pasadaDeFondo(modulos, motivo: 'encolada'));
  }

  /// Pasada automática (timer, reconexión, encolada). Si hay otra activa, sus
  /// módulos se suman a la siguiente pasada en lugar de perderse.
  Future<void> _pasadaDeFondo(
    Set<SyncModule> modulos, {
    required String motivo,
  }) async {
    if (!await _canRunSync(motivo)) return;
    if (_syncActivo != null) {
      _modulosEncolados.addAll(modulos);
      print('⏳ Sync en curso; pasada "$motivo" encolada');
      return;
    }

    try {
      final result = await _enExclusiva(() => _syncModulesSinLock(modulos));
      if (result.syncedItems.isNotEmpty || result.success) {
        _lastSyncTime = DateTime.now();
        _syncCount++;
      }
      print(
        '✅ Sincronización "$motivo" #$_syncCount '
        'en ${result.duration.inSeconds}s '
        '(${result.syncedItems.join(", ")})',
      );
      if (result.errors.isNotEmpty) {
        print('⚠️ Errores parciales: ${result.errors.join("; ")}');
      }
    } catch (e) {
      print('❌ Error en sincronización "$motivo": $e');
      _syncEventController.add(
        AutoSyncEvent(
          type: AutoSyncEventType.syncFailed,
          timestamp: DateTime.now(),
          message: 'Error en sincronización: $e',
          error: e.toString(),
        ),
      );
    }
  }
  DateTime? get lastSyncTime => _lastSyncTime;
  int get syncCount => _syncCount;

  /// ¿Hay contexto mínimo (sesión + tienda) para sincronizar con el servidor?
  Future<bool> _canRunSync(String reason) async {
    if (await _userPreferencesService.isOfflineModeEnabled()) {
      print('🔌 Sync omitida ($reason): modo offline activo');
      return false;
    }

    final loggedIn = await _userPreferencesService.isLoggedIn();
    if (!loggedIn) {
      print('🚫 Sync omitida ($reason): no hay usuario logueado');
      return false;
    }

    final idTienda = await _userPreferencesService.getIdTienda();
    if (idTienda == null) {
      print('🚫 Sync omitida ($reason): sin tienda configurada');
      return false;
    }

    return true;
  }

  /// Iniciar la sincronización automática periódica
  Future<void> startAutoSync() async {
    if (_isRunning) {
      print('🔄 AutoSyncService ya está ejecutándose');
      return;
    }

    if (!await _canRunSync('startAutoSync')) {
      return;
    }

    print('🚀 Iniciando sincronización automática periódica...');
    print('⏰ Intervalo de sincronización: ${_syncInterval.inMinutes} minutos');

    _isRunning = true;

    // Pasada inicial completa (login / arranque con sesión).
    await _performSync();

    _startPeriodicSyncTimer();

    _syncEventController.add(
      AutoSyncEvent(
        type: AutoSyncEventType.started,
        timestamp: DateTime.now(),
        message: 'Sincronización automática iniciada',
      ),
    );

    print('✅ Sincronización automática iniciada');
  }

  /// Programa el timer periódico sin ejecutar sync inmediata (p.ej. tras reconexión).
  Future<void> ensurePeriodicSyncScheduled() async {
    if (_isRunning) return;
    if (!await _canRunSync('ensurePeriodicSyncScheduled')) return;

    print('⏰ Programando sync periódica (sin pasada completa inmediata)...');
    _isRunning = true;
    _startPeriodicSyncTimer();

    _syncEventController.add(
      AutoSyncEvent(
        type: AutoSyncEventType.started,
        timestamp: DateTime.now(),
        message: 'Sincronización periódica programada',
      ),
    );
  }

  void _startPeriodicSyncTimer() {
    _syncTimer?.cancel();
    _programarSiguienteSync();
  }

  /// Programa la próxima pasada con jitter.
  ///
  /// `Timer.periodic` no sirve aquí: el periodo es fijo y queremos variarlo por
  /// clase de red y desincronizarlo entre dispositivos. Se reagenda cada vez.
  void _programarSiguienteSync() {
    _syncTimer?.cancel();
    final Duration base = _intervaloSync;
    final double variacion = (_azar.nextDouble() * 2 - 1) * _jitterFraccion;
    final Duration espera = Duration(
      milliseconds: (base.inMilliseconds * (1 + variacion)).round(),
    );

    _syncTimer = Timer(espera, () async {
      if (!_isRunning) return;

      // Prioridad al cobro: no arrancar una pasada de catálogo mientras hay una
      // venta en vuelo. Se reintenta en el siguiente turno del temporizador.
      if (EscriturasEnVuelo.hayEscritura) {
        print('⏸️ Sync aplazada: hay una venta en vuelo');
        _programarSiguienteSync();
        return;
      }

      if (!await _canRunSync('timer')) {
        await stopAutoSync();
        return;
      }

      await _performSync();
      if (_isRunning) _programarSiguienteSync();
    });
  }

  /// Sync ligera al recuperar conexión: sube pendientes + datos operativos del
  /// turno. **No** baja catálogo completo (productos/categorías/layouts).
  Future<void> performReconnectSync() async {
    if (!await _canRunSync('performReconnectSync')) return;

    final now = DateTime.now();
    if (_lastReconnectSyncAt != null &&
        now.difference(_lastReconnectSyncAt!) < _reconnectSyncDebounce) {
      print(
        '⏳ Sync por reconexión omitida (debounce '
        '${_reconnectSyncDebounce.inSeconds}s)',
      );
      return;
    }

    _lastReconnectSyncAt = now;
    print('📶 Sync ligera por reconexión (pendientes + turno)...');
    await _pasadaDeFondo(await _modulesForReconnectPass(), motivo: 'reconexión');
  }

  /// Ejecutar una sincronización inmediata sin iniciar el timer periódico
  /// Útil para ejecutar la primera sincronización rápidamente
  Future<void> performImmediateSync() async {
    try {
      print('⚡ Ejecutando sincronización inmediata...');

      if (!await _canRunSync('performImmediateSync')) {
        return;
      }

      if (_isSyncing) {
        await waitUntilIdle();
        return;
      }
      await _performSync();

      print('✅ Sincronización inmediata completada');
    } catch (e) {
      print('❌ Error en sincronización inmediata: $e');
      rethrow;
    }
  }

  /// Detener la sincronización automática
  Future<void> stopAutoSync() async {
    if (!_isRunning) return;

    print('🛑 Deteniendo sincronización automática...');
    _isRunning = false;

    // Una pasada encolada no debe relanzarse tras detener el servicio (p. ej.
    // al activar modo offline): sobrescribiría el estado offline.
    _modulosEncolados.clear();

    _syncTimer?.cancel();
    _syncTimer = null;

    _syncEventController.add(
      AutoSyncEvent(
        type: AutoSyncEventType.stopped,
        timestamp: DateTime.now(),
        message: 'Sincronización automática detenida',
      ),
    );

    print('✅ Sincronización automática detenida');
  }

  /// Realizar una sincronización completa (delega en [syncModules]).
  Future<void> _performSync() async {
    print('🔄 Iniciando sincronización automática #${_syncCount + 1}...');
    await _pasadaDeFondo(await _modulesForAutoSyncPass(), motivo: 'automática');
  }

  /// Descargas que reemplazan estado local (turno, egresos, órdenes, personal
  /// de turno y productos/stock): no corren mientras haya datos sin subir.
  static const Set<SyncModule> descargasSensiblesAPendientes = {
    SyncModule.turno,
    SyncModule.egresos,
    SyncModule.orders,
    SyncModule.shiftWorkers,
    SyncModule.products,
  };

  /// Módulos de subida, en el orden del pipeline.
  /// Ventas y egresos antes del turno: el cierre de la cola no debe irse al
  /// servidor sin la info del turno ya registrada.
  static const Set<SyncModule> modulosSubida = {
    SyncModule.uploadSales,
    SyncModule.uploadEgresos,
    SyncModule.uploadTurno,
    SyncModule.uploadShiftWorkers,
    SyncModule.uploadAdminOps,
  };

  /// Vía única para que una pantalla pida subir lo pendiente y espere el
  /// resultado. Espera a la sincronización activa si la hay; nunca la omite.
  Future<SyncResult> subirPendientes({Set<SyncModule>? modulos}) {
    return syncModules(modulos ?? modulosSubida);
  }

  /// Lo que sigue sin llegar al servidor. Las pantallas de cierre y apertura
  /// online lo consultan después de [subirPendientes].
  Future<PendientesSubida> contarPendientesSubida({
    Map<String, dynamic>? turno,
  }) async {
    final orders = await _userPreferencesService.getPendingOrders();
    final ventas =
        orders.where((o) {
          if (o['synced'] == true) return false;
          return turno == null || _orderBelongsToTurno(o, turno);
        }).length;

    final turnoLocalId = turno?['local_id']?.toString();
    final turnoServerId = _parseTurnoId(turno?['server_id_turno'] ?? turno?['id']);
    final egresos =
        (await _userPreferencesService.getEgresosOffline()).where((e) {
          if (turno == null) return true;
          final lid = e['local_turno_id']?.toString();
          if (lid != null) return lid == turnoLocalId;
          return turnoServerId != null &&
              _parseTurnoId(e['id_turno']) == turnoServerId;
        }).length;

    final ops = await _userPreferencesService.getPendingOperations();
    final cambiosEstado =
        ops.where((o) => o['type'] == 'order_status_change').length;

    final cola = await _userPreferencesService.getOfflineTurnosPendingSync();
    final cierres =
        cola
            .where(
              (t) =>
                  t['status'] ==
                  UserPreferencesService.offlineTurnoStatusClosedPending,
            )
            .length;

    // Sin filtro de turno cuenta todo lo local, no solo ventas y egresos.
    var aperturas = 0;
    var trabajadores = 0;
    var otras = 0;
    var admin = 0;
    if (turno == null) {
      final todo = await _userPreferencesService.getUnsyncedOfflineCounts();
      aperturas = todo['aperturas'] ?? 0;
      trabajadores = todo['trabajadores'] ?? 0;
      otras = todo['otrasOperaciones'] ?? 0;
      admin = todo['adminOps'] ?? 0;
      // Si no se pudo comprobar, se cuenta como pendiente.
      if ((todo['sinVerificar'] ?? 0) > 0) otras += 1;
    }

    return PendientesSubida(
      ventas: ventas,
      egresos: egresos,
      cambiosEstado: cambiosEstado,
      cierresTurno: cierres,
      aperturasTurno: aperturas,
      cambiosTrabajadores: trabajadores,
      otrasOperaciones: otras,
      operacionesAdmin: admin,
    );
  }

  /// Sube lo pendiente y devuelve lo que sigue sin llegar al servidor
  /// (cuenta global). Lo usan las operaciones online que exigen el estado
  /// local al día, como registrar una venta. Sin pendientes no sincroniza.
  Future<PendientesSubida> asegurarSubidaPendientes() async {
    final pendientes = await contarPendientesSubida();
    if (pendientes.vacio) return pendientes;
    try {
      await subirPendientes();
    } catch (e) {
      print('⚠️ asegurarSubidaPendientes: la subida falló: $e');
    }
    return contarPendientesSubida();
  }

  /// Tras logout online (`prefs.clear`) el catálogo offline queda vacío. El
  /// contador [_syncCount] vive en el singleton y puede seguir > 0, así que
  /// las frecuencias %3/%5 saltaban categorías/productos hasta varios minutos.
  Future<bool> _offlineCatalogoVacio() async {
    final data = await _userPreferencesService.getOfflineData();
    final cats = data?['categories'];
    final products = data?['products'];
    final expCats = data?['expense_subcategories'];
    final sinCategorias = cats is! List || cats.isEmpty;
    final sinProductos = products is! Map || products.isEmpty;
    final sinCategoriasGasto = expCats is! List || expCats.isEmpty;
    return sinCategorias || sinProductos || sinCategoriasGasto;
  }

  /// Módulos de la pasada automática (respeta frecuencias periódicas).
  Future<Set<SyncModule>> _modulesForAutoSyncPass() async {
    final modules = <SyncModule>{
      SyncModule.uploadSales,
      SyncModule.uploadEgresos,
      SyncModule.uploadTurno,
      SyncModule.uploadShiftWorkers,
      SyncModule.uploadAdminOps,
      SyncModule.license,
      SyncModule.paymentMethods,
      SyncModule.credentials,
      SyncModule.promotions,
      SyncModule.priceList,
      SyncModule.storeConfig,
      SyncModule.cxcTpv,
      SyncModule.turno,
      SyncModule.egresos,
    };

    final catalogoVacio = await _offlineCatalogoVacio();
    if (catalogoVacio) {
      // Primera pasada post-login / wipe: no esperar al ciclo %3/%5.
      _syncCount = 0;
      modules.add(SyncModule.categories);
      modules.add(SyncModule.expenseSubcategories);
      modules.add(SyncModule.products);
      modules.add(SyncModule.layouts);
      print(
        '📦 Cache offline sin catálogo → forzando categorías/productos/layouts',
      );
    } else {
      if (_syncCount == 0 || _syncCount % 3 == 0) {
        modules.add(SyncModule.categories);
        modules.add(SyncModule.expenseSubcategories);
      }
      if (_syncCount == 0 || _syncCount % 5 == 0) {
        modules.add(SyncModule.products);
        modules.add(SyncModule.layouts);
      }
    }
    if (_syncCount % 2 == 0) {
      modules.add(SyncModule.orders);
    }

    return modules;
  }

  /// Pasada al recuperar conexión: prioriza subir pendientes y refrescar turno.
  Future<Set<SyncModule>> _modulesForReconnectPass() async {
    final modules = <SyncModule>{
      SyncModule.uploadSales,
      SyncModule.uploadEgresos,
      SyncModule.uploadTurno,
      SyncModule.uploadShiftWorkers,
      SyncModule.uploadAdminOps,
      SyncModule.license,
      SyncModule.storeConfig,
      SyncModule.cxcTpv,
      SyncModule.paymentMethods,
      SyncModule.promotions,
      SyncModule.priceList,
      SyncModule.turno,
      SyncModule.egresos,
      SyncModule.orders,
      // Necesario para egresos offline con "Contabilizar en Fondo de Caja".
      SyncModule.defaultCashFund,
    };
    if (await _offlineCatalogoVacio()) {
      modules.add(SyncModule.categories);
      modules.add(SyncModule.expenseSubcategories);
      modules.add(SyncModule.products);
      modules.add(SyncModule.layouts);
    }
    return modules;
  }

  /// Sincronizar credenciales del usuario
  Future<Map<String, dynamic>> _syncCredentials() async {
    final userData = await _userPreferencesService.getUserData();
    final credentials = await _userPreferencesService.getSavedCredentials();

    final email = userData['email'] ?? credentials['email'];
    final password = credentials['password'];
    final userId = userData['userId'];

    if (email != null && password != null && userId != null) {
      // Actualizar usuario en el array de usuarios offline
      await _userPreferencesService.saveOfflineUser(
        email: email,
        password: password,
        userId: userId,
      );

      return {'email': email, 'password': password, 'userId': userId};
    }

    return {};
  }

  /// Sincronizar promociones globales
  Future<Map<String, dynamic>> _syncPromotions() async {
    final idTienda = await _userPreferencesService.getIdTienda();
    if (idTienda == null) {
      print('  ⚠️ No se pudo obtener ID de tienda para promociones');
      return {};
    }

    final globalPromotion = await _promotionService.getGlobalPromotion(
      idTienda,
    );

    if (globalPromotion != null) {
      await _promotionService.saveGlobalPromotion(
        idPromocion: globalPromotion['id_promocion'],
        codigoPromocion: globalPromotion['codigo_promocion'],
        valorDescuento: globalPromotion['valor_descuento'],
        tipoDescuento: globalPromotion['tipo_descuento'],
        idTipoPromocion: globalPromotion['id_tipo_promocion'],
        minCompra: (globalPromotion['min_compra'] as num?)?.toDouble(),
        aplicaTodo: globalPromotion['aplica_todo'],
        requiereMedioPago: globalPromotion['requiere_medio_pago'],
        idMedioPagoRequerido: globalPromotion['id_medio_pago_requerido'],
      );
      print('  🎯 Promoción global actualizada');
    } else {
      await _promotionService.saveGlobalPromotion(
        idPromocion: null,
        codigoPromocion: null,
        valorDescuento: null,
        tipoDescuento: null,
      );
      print('  ℹ️ No hay promoción global activa');
    }

    return globalPromotion ?? {};
  }

  /// Sincronizar la lista de precios del TPV (`fn_lista_precio_tpv`).
  ///
  /// La respuesta se guarda tal cual en la sección de offline data que usa
  /// `PriceListCacheService` (`price_list`): lista, ítems con el **CUP que
  /// calcula el servidor**, tasa, método, `version` y fecha. El TPV no
  /// recalcula nada (D2/D21); si no hay lista, el payload viene con
  /// `id_lista: null` e `items: []` y así queda registrado, para que el bloqueo
  /// de D11 distinga «no tiene lista» de «no se ha sincronizado».
  ///
  /// Con el TPV sin asignar (sin `id_tpv` en sesión) no se toca la caché.
  Future<Map<String, dynamic>> _syncPriceList() async {
    final idTpv = await _userPreferencesService.getIdTpv();
    if (idTpv == null) {
      print('  ⚠️ Lista de precios: sin TPV en sesión, se conserva la caché');
      return {};
    }

    late final dynamic response;
    try {
      response = await Supabase.instance.client.rpc(
        'fn_lista_precio_tpv',
        params: {'p_id_tpv': idTpv},
      );
    } catch (e) {
      // Cliente nuevo contra un proyecto sin F1 (una web en release apuntando a
      // main antes del pase). Ese proyecto **no puede tener listas**, así que se
      // registra «TPV sin lista» y se deja vender a precio general en vez de
      // bloquear la caja con «Sincroniza la lista de precios».
      if (_esFuncionDeListasAusente(e)) {
        print(
          '⚠️ fn_lista_precio_tpv no existe en este proyecto: el TPV vende a '
          'precio general hasta que se aplique la migración de listas (F1)',
        );
        await PriceListCacheService().guardarCache(
          PriceListCache(idTpv: idTpv, esActiva: false),
        );
        return {};
      }
      rethrow;
    }

    final Map<String, dynamic> payload;
    if (response is Map) {
      payload = Map<String, dynamic>.from(response);
    } else if (response is List && response.length == 1 && response[0] is Map) {
      payload = Map<String, dynamic>.from(response[0] as Map);
    } else {
      throw Exception(
        'fn_lista_precio_tpv devolvió un formato inesperado (${response.runtimeType})',
      );
    }

    if (payload['success'] == false) {
      throw Exception(
        'fn_lista_precio_tpv falló para el TPV $idTpv: '
        '${payload['message'] ?? payload['error'] ?? 'sin detalle'}',
      );
    }

    await PriceListCacheService().guardar(payload);
    final idLista = payload['id_lista'];
    final items = payload['items'];
    print(
      '  🏷️ Lista de precios del TPV $idTpv: '
      '${idLista == null ? 'sin lista' : 'lista $idLista'} '
      '(${items is List ? items.length : 0} ítems)',
    );
    return payload;
  }

  /// ¿El error significa «esta función no existe en el proyecto»?
  ///
  /// PostgREST devuelve `PGRST202` («Could not find the function ... in the
  /// schema cache») y PostgreSQL `42883` cuando se llama a una función que no
  /// está: es el caso de un cliente nuevo contra una base sin las migraciones
  /// de listas de precios. Cualquier otro error (permisos, red, timeout) NO se
  /// trata como ausencia.
  static bool _esFuncionDeListasAusente(Object error) {
    if (error is PostgrestException) {
      final codigo = error.code ?? '';
      if (codigo == 'PGRST202' || codigo == '42883') return true;
      final mensaje = error.message.toLowerCase();
      if (mensaje.contains('could not find the function')) return true;
      if (mensaje.contains('function') && mensaje.contains('does not exist')) {
        return true;
      }
      return false;
    }
    final texto = error.toString().toLowerCase();
    return texto.contains('could not find the function') ||
        (texto.contains('fn_lista_precio') && texto.contains('does not exist'));
  }

  /// Fuerza la descarga de la lista del TPV y espera el resultado.
  /// Lo usa el guard de D11 (`PriceListSaleGuard`) cuando detecta que la caché
  /// no sirve y hay red: así el vendedor online no tiene que pulsar
  /// «sincronizar» para poder agregar el primer producto. Pasa por
  /// [syncModules], que es la vía con el candado exclusivo: si hay una
  /// sincronización en curso, esta espera en vez de competir con ella.
  Future<bool> refrescarListaPrecios() async {
    try {
      await syncModules(const {SyncModule.priceList});
    } catch (e) {
      print('⚠️ refrescarListaPrecios: $e');
    }
    try {
      final idTpv = await _userPreferencesService.getIdTpv();
      final cache = await PriceListCacheService().leer();
      // Solo cuenta como refresco si la caché es de este TPV (o no declara TPV).
      return cache != null && (cache.idTpv == null || cache.idTpv == idTpv);
    } catch (e) {
      print('⚠️ refrescarListaPrecios: no se pudo leer la caché: $e');
      return false;
    }
  }

  /// Sincronizar métodos de pago
  Future<List<Map<String, dynamic>>> _syncPaymentMethods() async {
    final paymentMethods = await PaymentMethodService.getActivePaymentMethods();

    if (paymentMethods.isEmpty) {
      final offlineData = await _userPreferencesService.getOfflineData();
      final cached = offlineData?['payment_methods'];
      if (cached is List) {
        print('  ⚠️ Sin métodos de pago en línea - usando cache offline');
        return List<Map<String, dynamic>>.from(cached);
      }
    }

    return paymentMethods.map((pm) => pm.toJson()).toList();
  }

  /// Sincronizar categorías
  Future<List<Map<String, dynamic>>> _syncCategories() async {
    final categoryService = CategoryService();
    final categories = await categoryService.getCategories();
    return categories
        .map(
          (cat) => {
            'id': cat.id,
            'name': cat.name,
            'imageUrl': cat.imageUrl,
            'color': cat.color.value,
          },
        )
        .toList();
  }

  /// Categorías de gasto que el TPV puede usar sin conexión. Solo se ofrecen
  /// las que mueven dinero (`sale_dinero = true`).
  Future<List<Map<String, dynamic>>> _syncExpenseSubcategories() async {
    final idTienda = await _userPreferencesService.getIdTienda();
    if (idTienda == null) throw Exception('Sin id de tienda');
    return ExpenseSubcategoryService().descargar(idTienda);
  }

  /// Sincronizar productos con detalles completos
  Future<Map<String, List<Map<String, dynamic>>>> _syncProducts() async {
    final productService = ProductService();
    final categoryService = CategoryService();
    final Map<String, List<Map<String, dynamic>>> productsByCategory = {};

    final categories = await categoryService.getCategories();
    print(
      '🔄 AutoSync: Sincronizando productos de ${categories.length} categorías...',
    );

    for (var category in categories) {
      // Sincronizar todas las categorías para cobertura completa
      print('  📂 Procesando categoría: ${category.name} (ID: ${category.id})');
      final productsMap = await productService.getProductsByCategory(
        category.id,
      );
      final List<Map<String, dynamic>> allProducts = [];

      // 1) Aplanar todas las subcategorías a una sola lista de productos de la
      //    categoría (sin pedir detalles todavía), conservando 'subcategoria'.
      for (var entry in productsMap.entries) {
        final subcategory = entry.key;
        final products = entry.value;

        print(
          '    📦 Subcategoría "$subcategory": ${products.length} productos',
        );

        for (var prod in products) {
          allProducts.add(<String, dynamic>{
            'id': prod.id,
            'denominacion': prod.denominacion,
            'precio': prod.precio,
            'foto': prod.foto,
            'categoria': prod.categoria,
            'descripcion': prod.descripcion,
            'cantidad': prod.cantidad,
            'subcategoria': subcategory,
            // Columnas reales, no el OR de get_detalle_producto. Sin esto un
            // servicio offline queda como elaborado y la preorden le exige receta.
            'es_elaborado': prod.esElaborado,
            'es_servicio': prod.esServicio,
          });
        }
      }

      // 2) 🚀 BATCH POR CATEGORÍA: obtener los detalles completos de TODOS los
      //    productos de la categoría en UNA sola llamada (antes era 1 RPC por
      //    subcategoría; igualamos el patrón ya usado para presentaciones).
      if (allProducts.isNotEmpty) {
        final productIds = allProducts.map((p) => p['id'] as int).toList();
        Map<int, dynamic> detallesPorId = {};
        try {
          detallesPorId = await _productDetailService.getProductDetailsBatch(
            productIds,
          );
          print(
            '    ✅ Detalles batch (categoría): ${detallesPorId.length}/${productIds.length}',
          );

          // Precios vigentes CUP/USD por variante: el detalle online los une
          // con app_v_precio_venta_vigente; sin cachearlos aquí el detalle
          // offline sale sin precio en las divisas. Una sola consulta por
          // categoría, mismo pipeline que el resto del catálogo.
          if (detallesPorId.isNotEmpty) {
            try {
              final filasPrecio = <Map<String, dynamic>>[];
              const lote = 80;
              for (var i = 0; i < productIds.length; i += lote) {
                final fin = i + lote > productIds.length
                    ? productIds.length
                    : i + lote;
                final parte = await Supabase.instance.client
                    .from('app_v_precio_venta_vigente')
                    .select(
                      'id_producto, id_variante, precio_venta_cup, precio_venta_usd',
                    )
                    .inFilter('id_producto', productIds.sublist(i, fin));
                filasPrecio.addAll(
                  ProductDetailService.normalizarFilasPrecioVigente(parte),
                );
              }
              final porProducto = <int, List<Map<String, dynamic>>>{};
              for (final fila in filasPrecio) {
                final id = fila['id_producto'];
                if (id is! int) continue;
                (porProducto[id] ??= []).add(fila);
              }
              for (final entry in detallesPorId.entries) {
                final filas = porProducto[entry.key];
                final detalle = entry.value;
                if (filas == null || detalle is! Map) continue;
                detalle['precios_vigentes'] = filas;
                final bloque = detalle['producto'];
                final usd = ProductDetailService.precioUsdBase(filas);
                if (bloque is Map && usd != null) {
                  bloque['precio_venta_usd'] = usd;
                }
              }
              print(
                '    💱 Precios vigentes: ${porProducto.length}/${productIds.length} productos',
              );
            } catch (e) {
              print('    ⚠️ Error obteniendo precios vigentes: $e');
            }
          }
        } catch (e) {
          print('    ⚠️ Error obteniendo detalles batch de categoría: $e');
        }

        // Solo añadir detalles_completos si vinieron del servidor; si no, el
        // producto queda con datos básicos (igual que el fallback previo).
        for (var product in allProducts) {
          final detalle = detallesPorId[product['id'] as int];
          if (detalle != null) {
            product['detalles_completos'] = detalle;
            final usd = ProductDetailService.precioUsdDeProductoCache(product);
            if (usd != null) product['precio_venta_usd'] = usd;
            _normalizeInventarioUbicaciones(product);
            _alignProductCantidadWithInventario(product);
          }
        }
      }

      // 🎯 OPTIMIZACIÓN: Obtener presentaciones en batch para TODOS los productos de la categoría
      if (allProducts.isNotEmpty) {
        try {
          final productIds = allProducts.map((p) => p['id'] as int).toList();
          print(
            '  📦 Obteniendo presentaciones para ${productIds.length} productos en batch...',
          );

          // Una sola consulta con WHERE IN para todas las presentaciones
          final allPresentations = await Supabase.instance.client
              .from('app_dat_producto_presentacion')
              .select('''
                id,
                id_producto,
                id_presentacion,
                cantidad,
                es_base,
                presentacion:app_nom_presentacion!inner(
                  id,
                  denominacion,
                  descripcion,
                  sku_codigo,
                  es_fraccionable
                )
              ''')
              .inFilter('id_producto', productIds)
              .order('es_base', ascending: false);

          print('  ✅ ${allPresentations.length} presentaciones obtenidas');

          // Agrupar presentaciones por id_producto
          final Map<int, List<dynamic>> presentationsByProduct = {};
          for (var presentation in allPresentations) {
            final productId = presentation['id_producto'] as int;
            if (!presentationsByProduct.containsKey(productId)) {
              presentationsByProduct[productId] = [];
            }
            presentationsByProduct[productId]!.add(presentation);
          }

          // Asignar presentaciones a cada producto
          for (var product in allProducts) {
            final productId = product['id'] as int;
            product['presentaciones'] = presentationsByProduct[productId] ?? [];
          }

          print(
            '  ✅ Presentaciones asignadas a ${productIds.length} productos',
          );
        } catch (presError) {
          print('  ⚠️ Error obteniendo presentaciones en batch: $presError');
          // Si falla, los productos quedan sin presentaciones (array vacío)
          for (var product in allProducts) {
            product['presentaciones'] = [];
          }
        }
      }

      // Métricas de ubicación para diagnóstico.
      var withDetalles = 0;
      var withUbicacion = 0;
      for (final p in allProducts) {
        if (p['detalles_completos'] != null) withDetalles++;
        if (p['ubicacion_nombre'] != null &&
            p['ubicacion_nombre'].toString().isNotEmpty) {
          withUbicacion++;
        }
      }
      print(
        '  📍 Categoría "${category.name}": '
        '$withDetalles/${allProducts.length} productos con detalles, '
        '$withUbicacion con ubicación',
      );

      productsByCategory[category.id.toString()] = allProducts;
      print(
        '  ✅ Categoría "${category.name}": ${allProducts.length} productos sincronizados',
      );
    }

    final totalProducts = productsByCategory.values.fold(
      0,
      (sum, list) => sum + list.length,
    );
    print('🎉 AutoSync: Total de productos sincronizados: $totalProducts');

    // Recetas de elaborados → cache local (gasto ingredientes offline).
    try {
      final catalogIds = <int>{};
      for (final list in productsByCategory.values) {
        for (final p in list) {
          final id = (p['id'] as num?)?.toInt();
          if (id != null) catalogIds.add(id);
        }
      }
      await ProductRecipeCacheService().syncRecipesForProductIds(
        catalogIds,
        replaceAll: true,
      );
    } catch (e) {
      print('⚠️ Sync recetas tras productos (no bloqueante): $e');
    }

    return productsByCategory;
  }

  /// Si el detalle trae inventario con stock, alinea `cantidad` del listado.
  /// Si el inventario viene vacío, conserva la cantidad del listado (RPC).
  void _alignProductCantidadWithInventario(Map<String, dynamic> product) {
    final detalle = product['detalles_completos'];
    if (detalle is! Map) return;
    final inv = detalle['inventario'];
    if (inv is! List || inv.isEmpty) return;

    num sum = 0;
    for (final row in inv) {
      if (row is Map) {
        sum += (row['cantidad_disponible'] as num?) ?? 0;
      }
    }
    if (sum > 0) {
      product['cantidad'] = sum;
    }
  }

  /// Aplana `ubicacion` anidada del RPC a campos que Admin Lite / POS usan:
  /// `id_ubicacion`, `ubicacion_nombre`, `denominacion_ubicacion`, `almacen_nombre`.
  void _normalizeInventarioUbicaciones(Map<String, dynamic> product) {
    final detalle = product['detalles_completos'];
    if (detalle is! Map) return;
    final invRaw = detalle['inventario'];
    if (invRaw is! List || invRaw.isEmpty) return;

    final normalized = <Map<String, dynamic>>[];
    for (final row in invRaw) {
      if (row is! Map) continue;
      final inv = Map<String, dynamic>.from(row);
      final ubicacion =
          inv['ubicacion'] is Map
              ? Map<String, dynamic>.from(inv['ubicacion'] as Map)
              : null;
      final almacen =
          ubicacion?['almacen'] is Map
              ? Map<String, dynamic>.from(ubicacion!['almacen'] as Map)
              : null;

      final idUbicacion =
          (inv['id_ubicacion'] as num?)?.toInt() ??
          (ubicacion?['id'] as num?)?.toInt();
      final nombreUbicacion =
          inv['ubicacion_nombre']?.toString() ??
          inv['denominacion_ubicacion']?.toString() ??
          ubicacion?['denominacion']?.toString();
      final nombreAlmacen =
          inv['almacen_nombre']?.toString() ??
          almacen?['denominacion']?.toString();

      if (idUbicacion != null) {
        inv['id_ubicacion'] = idUbicacion;
      }
      if (nombreUbicacion != null && nombreUbicacion.isNotEmpty) {
        inv['ubicacion_nombre'] = nombreUbicacion;
        inv['denominacion_ubicacion'] = nombreUbicacion;
        // String corto para UIs que hacen `ubicacion.toString()` sobre el map.
        if (inv['ubicacion'] is! String) {
          inv['ubicacion_label'] = nombreUbicacion;
        }
      }
      if (nombreAlmacen != null && nombreAlmacen.isNotEmpty) {
        inv['almacen_nombre'] = nombreAlmacen;
      }
      if (ubicacion != null && inv['sku_ubicacion'] == null) {
        inv['sku_ubicacion'] = ubicacion['sku_codigo'];
      }
      normalized.add(inv);
    }

    product['detalles_completos'] = {
      ...Map<String, dynamic>.from(detalle),
      'inventario': normalized,
    };

    // Primer ubicación a nivel producto (atajos admin / ajuste).
    final first = normalized.isNotEmpty ? normalized.first : null;
    if (first != null) {
      if (first['id_ubicacion'] != null) {
        product['id_ubicacion'] = first['id_ubicacion'];
      }
      if (first['ubicacion_nombre'] != null) {
        product['ubicacion_nombre'] = first['ubicacion_nombre'];
      }
      if (first['almacen_nombre'] != null) {
        product['almacen_nombre'] = first['almacen_nombre'];
      }
    }
  }

  /// Sincronizar promociones específicas por producto
  Future<int> _syncProductPromotions(Map<String, dynamic> productsData) async {
    final productIds = _extractProductIdsFromProductsData(productsData);

    if (productIds.isEmpty) {
      return 0;
    }

    print(
      '  🎯 Sincronizando promociones de ${productIds.length} productos...',
    );

    int productsWithPromotions = 0;

    // 🚀 BATCH: todas las promociones de todos los productos en UNA llamada.
    final promosPorProducto = await _promotionService.getProductPromotionsBatch(
      productIds,
    );

    // Persistir por producto. Para los que no tienen promos, guardar lista
    // vacía para limpiar promos viejas que ya no apliquen.
    for (final productId in productIds) {
      final promotions = promosPorProducto[productId] ?? const [];
      try {
        await _userPreferencesService.saveProductPromotions(
          productId,
          List<Map<String, dynamic>>.from(promotions),
        );
        if (promotions.isNotEmpty) productsWithPromotions++;
      } catch (e) {
        print('  ❌ Error guardando promociones del producto $productId: $e');
      }
    }

    return productsWithPromotions;
  }

  List<int> _extractProductIdsFromProductsData(
    Map<String, dynamic> productsData,
  ) {
    final ids = <int>{};

    for (final categoryProducts in productsData.values) {
      if (categoryProducts is List) {
        for (final product in categoryProducts) {
          if (product is Map<String, dynamic>) {
            final rawId = product['id'] ?? product['id_producto'];
            if (rawId is int) {
              ids.add(rawId);
            } else if (rawId is num) {
              ids.add(rawId.toInt());
            }
          }
        }
      }
    }

    return ids.toList();
  }

  /// Sincronizar turno actual
  Future<Map<String, dynamic>?> _syncTurno() async {
    final hasOpenShift = await TurnoService.hasOpenShift();

    if (hasOpenShift) {
      final userPrefs = UserPreferencesService();
      final idTpv = await userPrefs.getIdTpv();

      if (idTpv != null) {
        final response = await Supabase.instance.client
            .from('app_dat_caja_turno')
            .select('*')
            .eq('id_tpv', idTpv)
            .eq('estado', 1)
            .order('fecha_apertura', ascending: false, nullsFirst: false)
            .limit(1);

        if (response.isNotEmpty) {
          return response.first;
        }
      }
    }

    return null;
  }

  /// Resuelve el UUID EXACTO que exige `cerrar_turno` en el servidor para
  /// poder cerrar el turno abierto de [idTpv].
  ///
  /// La función real (`fn_cerrar_turno_tpv`, verificada directamente en la
  /// base) filtra así:
  /// ```sql
  /// WHERE ct.id_tpv = p_id_tpv AND ct.estado = 1 AND ct.creado_por = p_usuario
  /// ```
  /// Es decir, `p_usuario` debe coincidir con `app_dat_caja_turno.creado_por`
  /// (el usuario que ejecutó la apertura), NO con el UUID del vendedor en
  /// `app_dat_vendedor.uuid` (son campos distintos; usar el segundo es lo
  /// que causaba que el cierre siguiera fallando aunque "coincidiera" el
  /// vendedor). Se lee `creado_por` directo de la fila del turno.
  Future<String?> _resolveUsuarioForOpenTpvTurno(int idTpv) async {
    try {
      final turnoRow =
          await Supabase.instance.client
              .from('app_dat_caja_turno')
              .select('creado_por')
              .eq('id_tpv', idTpv)
              .eq('estado', 1)
              .order('fecha_apertura', ascending: false, nullsFirst: false)
              .limit(1)
              .maybeSingle();
      final creadoPor = turnoRow?['creado_por']?.toString();
      if (creadoPor != null && creadoPor.isNotEmpty) {
        print(
          '  🔎 Usuario real (creado_por) del turno TPV $idTpv → $creadoPor',
        );
        return creadoPor;
      }
      return null;
    } catch (e) {
      print(
        '  ⚠️ No se pudo resolver creado_por del turno abierto para TPV '
        '$idTpv: $e',
      );
      return null;
    }
  }

  Future<Map<String, dynamic>?> _getOnlineOpenShift({
    required int idTpv,
    required int idVendedor,
  }) async {
    final response = await Supabase.instance.client
        .from('app_dat_caja_turno')
        .select('*')
        .eq('id_tpv', idTpv)
        .eq('id_vendedor', idVendedor)
        .eq('estado', 1)
        .order('fecha_apertura', ascending: false, nullsFirst: false)
        .limit(1);

    if (response.isNotEmpty) {
      return response.first;
    }

    return null;
  }

  int? _parseTurnoId(dynamic raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return int.tryParse('$raw');
  }

  /// Lleva `fecha_apertura` del turno del servidor a la apertura offline real
  /// cuando el sync reutiliza un turno ya abierto sin pasar por la apertura
  /// con clave: si no, queda la hora del sync y las ventas offline previas
  /// caen fuera del turno. El servidor valida (solo hacia atrás, nunca
  /// futura, sin pisar el turno anterior).
  Future<void> _alinearFechaAperturaEnServidor(
    int serverId,
    Map<String, dynamic> entry,
  ) async {
    final aperturaRaw = entry['apertura'];
    final fecha = fechaUtcParaRpc(
      entry['fecha_apertura'] ??
          (aperturaRaw is Map ? aperturaRaw['fecha_apertura'] : null),
    );
    if (fecha == null) return;
    try {
      final resp = await RpcM01.call(
        'fn_alinear_apertura_turno_offline',
        params: {'p_id_turno': serverId, 'p_fecha_apertura': fecha},
      );
      print('[TURNO_SYNC] 🕒 alinear apertura $serverId ← $fecha: $resp');
    } catch (e) {
      if (_isRpcUnavailable(
        e,
        functionName: 'fn_alinear_apertura_turno_offline',
      )) {
        print('[TURNO_SYNC] ⚠️ fn_alinear_apertura_turno_offline no desplegada');
        return;
      }
      print('[TURNO_SYNC] ⚠️ No se pudo alinear apertura de $serverId: $e');
    }
  }

  Future<bool> _isServerTurnoOpen(int serverId) async {
    final estado = await _queryTurnoEstado(serverId);
    return estado == 1;
  }

  /// Estado del turno en servidor. `null` = no se pudo consultar (no asumir
  /// cerrado: eso provocaba una segunda apertura). `0` = no existe.
  Future<int?> _queryTurnoEstado(int serverId) async {
    try {
      final row =
          await Supabase.instance.client
              .from('app_dat_caja_turno')
              .select('id, estado')
              .eq('id', serverId)
              .maybeSingle();
      if (row == null) return 0;
      return (row['estado'] as num?)?.toInt() ?? 0;
    } catch (e) {
      print('  ⚠️ No se pudo verificar estado del turno $serverId: $e');
      return null;
    }
  }

  /// Diagnostica un turno `closed_pending_sync` atascado: consulta en el
  /// servidor el estado real y el `id_tpv` real del turno para detectar
  /// discrepancias. Caso típico: el turno sigue abierto en el servidor pero
  /// para un TPV distinto al guardado localmente, por lo que
  /// `fn_cerrar_turno_offline`/`cerrar_turno` (que busca por TPV) nunca lo
  /// encuentra y el cierre queda atascado en la cola para siempre.
  Future<Map<String, dynamic>> diagnoseStuckTurno(String localId) async {
    final entry = await _userPreferencesService.getOfflineTurnoByLocalId(
      localId,
    );
    if (entry == null) {
      return {
        'found': false,
        'message': 'El turno ya no está en la cola local.',
      };
    }

    final serverId = _parseTurnoId(entry['server_id_turno']);
    if (serverId == null) {
      return {
        'found': true,
        'hasServerId': false,
        'message':
            'Este turno nunca llegó a abrirse en el servidor '
            '(sin server_id_turno registrado).',
      };
    }

    try {
      final row =
          await Supabase.instance.client
              .from('app_dat_caja_turno')
              .select('id, id_tpv, id_vendedor, estado')
              .eq('id', serverId)
              .maybeSingle();

      if (row == null) {
        return {
          'found': true,
          'hasServerId': true,
          'serverId': serverId,
          'existsOnServer': false,
          'message': 'El turno $serverId ya no existe en el servidor.',
        };
      }

      final serverEstado = (row['estado'] as num?)?.toInt();
      final serverIdTpv = _parseTurnoId(row['id_tpv']);
      final localIdTpv = _parseTurnoId(entry['id_tpv']);
      final tpvMismatch =
          serverIdTpv != null &&
          localIdTpv != null &&
          serverIdTpv != localIdTpv;

      return {
        'found': true,
        'hasServerId': true,
        'serverId': serverId,
        'existsOnServer': true,
        'serverEstado': serverEstado,
        'serverIsOpen': serverEstado == 1,
        'serverIdTpv': serverIdTpv,
        'localIdTpv': localIdTpv,
        'tpvMismatch': tpvMismatch,
        'message':
            tpvMismatch
                ? 'El turno $serverId sigue abierto en el servidor pero para '
                    'el TPV $serverIdTpv, no para el TPV $localIdTpv guardado '
                    'localmente. Por eso el cierre falla ("no se encontró un '
                    'turno abierto para el TPV $localIdTpv").'
                : (serverEstado == 1
                    ? 'El turno $serverId sigue abierto en el servidor '
                        '(TPV $serverIdTpv).'
                    : 'El turno $serverId ya está cerrado en el servidor '
                        '(estado=$serverEstado).'),
      };
    } catch (e) {
      return {
        'found': true,
        'error': e.toString(),
        'message': 'No se pudo consultar el servidor: $e',
      };
    }
  }

  /// Reconciliación automática y silenciosa de la cola de turnos offline
  /// contra el estado real del servidor. Pensada para llamarse antes de
  /// mostrar avisos de "hay datos sin sincronizar" (p.ej. al cerrar sesión):
  /// si una entrada local quedó huérfana (el servidor ya no la tiene abierta
  /// o ya no existe, algo que puede pasar tras resoluciones manuales o
  /// cierres hechos desde el backoffice), se retira de la cola local sin
  /// pedir confirmación. Nunca fuerza el cierre de un turno que el servidor
  /// SÍ reporta como abierto (eso requiere el flujo normal o la resolución
  /// manual desde Admin). Requiere conexión; si falla, no hace nada.
  Future<void> reconcileStaleOfflineTurnos() async {
    if (_isSyncing) {
      print('⏳ reconcileStaleOfflineTurnos omitido: hay una sync en curso');
      return;
    }
    await _enExclusiva(() async {
      List<Map<String, dynamic>> pending;
      try {
        pending = await _userPreferencesService.getOfflineTurnosPendingSync();
      } catch (e) {
        print('⚠️ reconcileStaleOfflineTurnos: no se pudo leer la cola: $e');
        return;
      }
      if (pending.isEmpty) return;

      for (final t in pending) {
        final localId = t['local_id']?.toString();
        if (localId == null || localId.isEmpty) continue;
        try {
          final diag = await diagnoseStuckTurno(localId);
          // Sin server_id el turno solo existe en este dispositivo y sin
          // respuesta del servidor no se sabe nada: ninguno de los dos casos
          // es un huérfano. Tampoco si le quedan ventas o egresos sin subir.
          final cerradoEnServidor =
              diag['found'] == true &&
              diag['error'] == null &&
              diag['hasServerId'] == true &&
              (diag['existsOnServer'] == false ||
                  diag['serverIsOpen'] == false);
          if (!cerradoEnServidor) continue;
          if (await _pendientesDelTurno(t) > 0) {
            print(
              '⚠️ reconcileStaleOfflineTurnos: $localId cerrado en servidor '
              'pero con datos sin subir; se conserva en la cola',
            );
            continue;
          }
          print(
            '🧹 reconcileStaleOfflineTurnos: turno $localId huérfano '
            '(${diag['message']}); retirando de la cola local',
          );
          await _userPreferencesService.markOfflineTurnoSynced(localId);
        } catch (e) {
          print('⚠️ reconcileStaleOfflineTurnos: error con $localId: $e');
        }
      }
    });
  }

  /// Intenta resolver manualmente (desde Admin) un turno
  /// `closed_pending_sync` atascado que el replay normal no puede cerrar:
  ///  - Si el servidor ya no tiene ese turno abierto (cerrado o inexistente),
  ///    no hay nada que cerrar: se retira la entrada de la cola local.
  ///  - Si sigue abierto pero para un TPV distinto (ver [diagnoseStuckTurno]),
  ///    se reintenta el cierre usando el `id_tpv` REAL reportado por el
  ///    servidor en vez del guardado localmente.
  Future<Map<String, dynamic>> forceResolveStuckTurno(String localId) =>
      _enExclusiva(() => _forceResolveStuckTurno(localId));

  Future<Map<String, dynamic>> _forceResolveStuckTurno(String localId) async {
    final diag = await diagnoseStuckTurno(localId);
    if (diag['found'] != true || diag['error'] != null) {
      return {'success': false, 'message': diag['message']};
    }

    // Sin server_id o turno inexistente en servidor: no hay nada que cerrar
    // remotamente. Descartar la entrada local (turno huérfano).
    if (diag['hasServerId'] != true || diag['existsOnServer'] == false) {
      final removed = await _userPreferencesService.markOfflineTurnoSynced(
        localId,
      );
      return {
        'success': removed,
        'discarded': true,
        'message':
            removed
                ? '${diag['message']} Se retiró de la cola local.'
                : 'No se pudo retirar el turno de la cola local.',
      };
    }

    if (diag['serverIsOpen'] != true) {
      // Ya cerrado en servidor: nada que cerrar, solo purgar localmente.
      final removed = await _userPreferencesService.markOfflineTurnoSynced(
        localId,
      );
      return {
        'success': removed,
        'discarded': true,
        'message':
            removed
                ? 'El turno ya estaba cerrado en el servidor; se retiró de '
                    'la cola local.'
                : 'No se pudo retirar el turno de la cola local.',
      };
    }

    final entry = await _userPreferencesService.getOfflineTurnoByLocalId(
      localId,
    );
    if (entry == null) {
      return {'success': false, 'message': 'El turno ya no está en la cola.'};
    }

    // Sin datos de cierre locales (turno todavía "open", nunca se llegó a
    // pedir el cierre desde la app): no hay efectivo final/productos reales
    // que enviar, así que no se puede forzar un cierre aquí sin arriesgar
    // datos incorrectos. Sólo se informa al admin.
    final cierreRaw = entry['cierre'];
    if (cierreRaw is! Map) {
      return {
        'success': false,
        'message':
            'El turno sigue abierto en el servidor (TPV ${diag['serverIdTpv']}) '
            'y no tiene un cierre local pendiente de enviar. Debe cerrarse '
            'normalmente desde la app del vendedor (verifica que el TPV '
            'configurado en el dispositivo coincida con el TPV '
            '${diag['serverIdTpv']}).',
      };
    }

    // Sigue abierto y SÍ hay datos de cierre pendientes: reintentar con el
    // id_tpv REAL del servidor.
    final serverIdTpv = diag['serverIdTpv'] as int?;
    if (serverIdTpv == null) {
      return {
        'success': false,
        'message': 'No se pudo determinar el TPV real del turno en servidor.',
      };
    }

    // Ver comentario en `_clearStaleFechaCierre`: un `fecha_cierre` residual
    // de un cierre/apertura anterior puede hacer que `cerrar_turno` no
    // encuentre el turno como abierto aunque `estado=1`.
    final serverIdForCierre = diag['serverId'] as int?;
    if (serverIdForCierre != null) {
      await _clearStaleFechaCierre(serverIdForCierre);
    }

    final serverIdTurno = diag['serverId'] as int?;
    if (serverIdTurno != null) {
      await _syncOfflineSales(forTurno: entry);
      await _syncOfflineEgresos(
        forLocalTurnoId: localId,
        serverIdTurno: serverIdTurno,
      );
    }
    final faltan = await _pendientesDelTurno(entry);
    if (faltan > 0) {
      return {
        'success': false,
        'message':
            'El turno tiene $faltan venta(s)/egreso(s) sin subir al servidor. '
            'Revisa el error de esas ventas antes de forzar el cierre.',
      };
    }

    final cierreData = Map<String, dynamic>.from(cierreRaw);
    // Igual que en _syncCierreForQueueEntry: priorizar el UUID real del
    // vendedor propietario del turno en el servidor.
    final resolvedRealUsuarioForce = await _resolveUsuarioForOpenTpvTurno(
      serverIdTpv,
    );
    final aperturaRawForce = entry['apertura'];
    final aperturaUsuarioForce =
        aperturaRawForce is Map
            ? aperturaRawForce['usuario']?.toString()
            : null;
    final usuario =
        resolvedRealUsuarioForce ??
        ((aperturaUsuarioForce != null && aperturaUsuarioForce.isNotEmpty)
            ? aperturaUsuarioForce
            : (entry['usuario'] ?? cierreData['usuario']));
    final efectivoFinal = cierreData['efectivo_final'] ?? 0.0;
    final efectivoFinalUsd = cierreData['efectivo_real_usd'];
    final observaciones = cierreData['observaciones'] as String?;
    final productos =
        (cierreData['productos'] as List<dynamic>? ?? [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
    final clientUuid =
        entry['client_uuid_cierre']?.toString() ??
        cierreData['client_uuid']?.toString() ??
        UuidGenerator.v4();

    try {
      final resp = await RpcM01.call(
        efectivoFinalUsd == null
            ? 'fn_cerrar_turno_offline'
            : 'fn_cerrar_turno_offline_usd',
        params: {
          'p_client_uuid': clientUuid,
          'p_id_tpv': serverIdTpv,
          'p_efectivo_real': efectivoFinal,
          if (efectivoFinalUsd != null)
            'p_efectivo_real_usd': efectivoFinalUsd,
          'p_usuario': usuario,
          'p_productos': productos,
          'p_observaciones': observaciones,
        },
      );
      final map = _asRpcMap(resp);
      final ok = _rpcStatusSuccess(map);
      if (ok) {
        final removed = await _userPreferencesService.markOfflineTurnoSynced(
          localId,
          serverIdTurno: serverIdForCierre,
        );
        return {
          'success': removed,
          'message': 'Cierre forzado con el TPV real ($serverIdTpv) exitoso.',
        };
      }
      return {
        'success': false,
        'message':
            'El servidor rechazó el cierre incluso con el TPV correcto: '
            '${map?['message'] ?? resp}',
      };
    } catch (e) {
      return {'success': false, 'message': 'Error forzando el cierre: $e'};
    }
  }

  /// Garantiza que la entrada de la cola tenga un `usuario` (UUID) válido
  /// guardado (a nivel superior y dentro de `apertura`). Si falta —típico
  /// en entradas antiguas o en turnos abiertos online y luego cacheados—
  /// usa como fallback el usuario actualmente autenticado y PERSISTE el
  /// resultado, para que apertura y cierre usen siempre el mismo usuario
  /// (`cerrar_turno` resuelve el vendedor a partir de `p_usuario`; si no
  /// coincide con el que abrió el turno, el servidor no lo encuentra).
  /// Devuelve el usuario resuelto, o `null` si no hay ninguno disponible.
  Future<String?> _ensureEntryHasUsuario(
    Map<String, dynamic> entry,
    Map<String, dynamic> aperturaData,
    String localId,
  ) async {
    var usuario =
        (aperturaData['usuario'] ?? entry['usuario'] ?? '').toString();
    if (usuario.isNotEmpty) return usuario;

    final userData = await _userPreferencesService.getUserData();
    usuario = (userData['userId'] ?? '').toString();
    if (usuario.isEmpty) {
      print(
        '  ❌ Turno $localId sin usuario válido (ni guardado ni '
        'autenticado)',
      );
      return null;
    }

    print(
      '  ⚠️ Turno $localId sin usuario guardado; usando usuario '
      'autenticado actual como fallback',
    );
    aperturaData['usuario'] = usuario;
    await _userPreferencesService.upsertOfflineTurno({
      ...entry,
      'usuario': usuario,
      'apertura': aperturaData,
    });
    return usuario;
  }

  /// Asegura en servidor la apertura de UN turno de la cola offline.
  /// Devuelve el `server_id_turno` (abierto) o null si falló.
  Future<int?> _ensureAperturaForQueueEntry(Map<String, dynamic> entry) {
    final localId = entry['local_id']?.toString();
    if (localId == null) {
      print('[TURNO_SYNC] ❌ _ensureApertura: sin local_id');
      return Future<int?>.value(null);
    }
    final running = _aperturaInFlight[localId];
    if (running != null) {
      print(
        '[TURNO_SYNC] ♻️ _ensureApertura ya en curso para $localId; se reutiliza',
      );
      return running;
    }
    final aperturaRaw = entry['apertura'];
    final apertura = aperturaRaw is Map ? aperturaRaw : const {};
    final clave =
        '${entry['id_tpv'] ?? apertura['id_tpv']}:'
        '${entry['id_vendedor'] ?? apertura['id_vendedor']}';
    final future = _aperturaPorTpv.ejecutar(
      clave,
      () => _ensureAperturaForQueueEntryUnlocked(entry),
    );
    _aperturaInFlight[localId] = future;
    return future.whenComplete(() {
      if (identical(_aperturaInFlight[localId], future)) {
        _aperturaInFlight.remove(localId);
      }
    });
  }

  Future<int?> _ensureAperturaForQueueEntryUnlocked(
    Map<String, dynamic> entry,
  ) async {
    final localId = entry['local_id']?.toString();
    if (localId == null) {
      print('[TURNO_SYNC] ❌ _ensureApertura: sin local_id');
      return null;
    }

    print(
      '[TURNO_SYNC] ▶ _ensureApertura START '
      '${UserPreferencesService.describeOfflineTurnoEntry(entry)}',
    );

    // Si ya hay server_id, solo reutilizarlo si SIGUE abierto.
    // Un id de un turno ya cerrado hace fallar el cierre ("no hay turno abierto").
    final existingRaw = entry['server_id_turno'];
    final existingId = _parseTurnoId(existingRaw);
    if (existingId != null) {
      final estado = await _queryTurnoEstado(existingId);
      print(
        '[TURNO_SYNC] _ensureApertura server_id=$existingId estado=$estado',
      );
      if (estado == 1) {
        print('[TURNO_SYNC] ✅ reutiliza server_id=$existingId (sigue abierto)');
        final aperturaRawEarly = entry['apertura'];
        final aperturaDataEarly =
            aperturaRawEarly is Map
                ? Map<String, dynamic>.from(aperturaRawEarly)
                : <String, dynamic>{};
        await _ensureEntryHasUsuario(entry, aperturaDataEarly, localId);
        await _clearStaleFechaCierre(existingId);
        await _alinearFechaAperturaEnServidor(existingId, entry);
        return existingId;
      }

      if (estado == null) {
        print(
          '[TURNO_SYNC] ⚠️ no se pudo verificar server_id=$existingId; '
          'NO se crea otra apertura',
        );
        return existingId;
      }

      // Confirmado cerrado / inexistente.
      if (entry['status'] ==
          UserPreferencesService.offlineTurnoStatusClosedPending) {
        print(
          '[TURNO_SYNC] ✅ closed_pending $localId ya cerrado en servidor '
          '(id=$existingId) — no se reabre',
        );
        return existingId;
      }

      print(
        '  ⚠️ server_id_turno=$existingId ya cerrado/inexistente; '
        'se reabre la apertura offline (RPC idempotente)',
      );
    }

    final aperturaRaw = entry['apertura'];
    final aperturaData =
        aperturaRaw is Map
            ? Map<String, dynamic>.from(aperturaRaw)
            : Map<String, dynamic>.from(entry);

    final idTpvRaw = entry['id_tpv'] ?? aperturaData['id_tpv'];
    final idVendedorRaw = entry['id_vendedor'] ?? aperturaData['id_vendedor'];
    final idTpv =
        (idTpvRaw is int
            ? idTpvRaw
            : (idTpvRaw is num
                ? idTpvRaw.toInt()
                : int.tryParse('$idTpvRaw'))) ??
        await _userPreferencesService.getIdTpv();
    final idVendedor =
        (idVendedorRaw is int
            ? idVendedorRaw
            : (idVendedorRaw is num
                ? idVendedorRaw.toInt()
                : int.tryParse('$idVendedorRaw'))) ??
        await _userPreferencesService.getIdSeller();

    if (idTpv == null || idVendedor == null) {
      print('  ⚠️ No se pudo obtener TPV o vendedor para turno $localId');
      return null;
    }

    // Preferir reutilizar un turno YA abierto en servidor para este
    // TPV/vendedor ANTES de crear otro. `_getOnlineOpenShift` ya filtra
    // estado=1: no reconsultar (un fallo de red se interpretaba como
    // "cerrado" y se creaba una segunda apertura).
    Map<String, dynamic>? alreadyOpen;
    try {
      alreadyOpen = await _getOnlineOpenShift(
        idTpv: idTpv,
        idVendedor: idVendedor,
      );
    } catch (e) {
      print('[TURNO_SYNC] ⚠️ no se pudo consultar turno abierto: $e');
    }
    final alreadyOpenId = _parseTurnoId(alreadyOpen?['id']);
    if (alreadyOpenId != null) {
      print(
        '[TURNO_SYNC] ✅ _ensureApertura reutiliza turno ya abierto '
        'id=$alreadyOpenId (sin nueva apertura)',
      );
      await _userPreferencesService.setOfflineTurnoServerId(
        localId,
        alreadyOpenId,
      );
      await _ensureEntryHasUsuario(entry, aperturaData, localId);
      await _clearStaleFechaCierre(alreadyOpenId);
      await _alinearFechaAperturaEnServidor(alreadyOpenId, entry);
      return alreadyOpenId;
    }

    var clientUuid =
        entry['client_uuid_apertura']?.toString() ??
        aperturaData['client_uuid']?.toString();
    if (clientUuid == null || clientUuid.isEmpty) {
      clientUuid = UuidGenerator.v4();
      entry['client_uuid_apertura'] = clientUuid;
      aperturaData['client_uuid'] = clientUuid;
      await _userPreferencesService.upsertOfflineTurno({
        ...entry,
        'apertura': aperturaData,
        'client_uuid_apertura': clientUuid,
      });
    }

    final efectivoInicial =
        (aperturaData['efectivo_inicial'] as num?)?.toDouble() ?? 0.0;
    final efectivoInicialUsd =
        (aperturaData['efectivo_inicial_usd'] as num?)?.toDouble();
    // Desglose por divisa que pide la RPC multimoneda. En una cola anterior a
    // la migración no existe el jsonb: `_efectivoPorDivisa` lo deriva de los
    // dos escalares de arriba para no perder el arqueo.
    final efectivoInicialPorMoneda = _efectivoPorDivisa(
      aperturaData,
      mapaKey: 'efectivo_inicial_por_moneda',
      escalares: _escalaresEfectivoInicial,
    );
    final usuario = await _ensureEntryHasUsuario(entry, aperturaData, localId);
    if (usuario == null) return null;
    final manejaInventario =
        aperturaData['maneja_inventario'] as bool? ?? false;
    final observaciones = aperturaData['observaciones'] as String?;
    final productosRaw = aperturaData['productos'] as List<dynamic>? ?? [];
    final productos =
        productosRaw
            .map((item) => Map<String, dynamic>.from(item as Map))
            .toList();
    final fechaApertura = fechaUtcParaRpc(
      entry['fecha_apertura'] ?? aperturaData['fecha_apertura'],
    );

    print('  🔄 Apertura cola turno $localId (TPV $idTpv)...');
    bool aperturaOk = false;
    int? serverId;
    var rpcMissing = false;

    Future<void> tryAperturaRpc({required bool withFecha}) async {
      final fecha = withFecha ? fechaApertura : null;
      final resp = await _rpcTurnoOfflineMonedas(
        monedasRpc: 'fn_apertura_turno_offline_monedas',
        monedasParams: <String, dynamic>{
          'p_client_uuid': clientUuid,
          'p_id_tpv': idTpv,
          'p_id_vendedor': idVendedor,
          'p_usuario': usuario,
          'p_maneja_inventario': manejaInventario,
          'p_productos': productos,
          'p_efectivo_inicial_por_moneda': efectivoInicialPorMoneda,
          'p_observaciones': observaciones,
          if (fecha != null) 'p_fecha_apertura': fecha,
        },
        // Respaldo vigente: solo conoce moneda base + USD escalares.
        respaldoRpc: efectivoInicialUsd == null
            ? 'fn_apertura_turno_offline'
            : 'fn_apertura_turno_offline_usd',
        respaldoParams: <String, dynamic>{
          'p_client_uuid': clientUuid,
          'p_efectivo_inicial': efectivoInicial,
          if (efectivoInicialUsd != null)
            'p_efectivo_inicial_usd': efectivoInicialUsd,
          'p_id_tpv': idTpv,
          'p_id_vendedor': idVendedor,
          'p_usuario': usuario,
          'p_maneja_inventario': manejaInventario,
          'p_productos': productos,
          'p_observaciones': observaciones,
          if (fecha != null) 'p_fecha_apertura': fecha,
        },
      );
      final map = _asRpcMap(resp);
      if (_rpcStatusSuccess(map)) {
        aperturaOk = true;
        serverId = _parseTurnoId(map!['id_turno']);
        print(
          '  ✅ Apertura $localId → id_turno=$serverId'
          '${map['idempotent'] == true ? ' (idempotente)' : ''}',
        );
      }
    }

    // `functionName` es el prefijo de la familia (apertura / `_usd` /
    // `_monedas`): `_isRpcUnavailable` compara por subcadena, así que la
    // detección sigue cubriendo las tres variantes al decidir el v3.
    try {
      try {
        await tryAperturaRpc(withFecha: true);
      } catch (e) {
        if (_isRpcUnavailable(e, functionName: 'fn_apertura_turno_offline') &&
            fechaApertura != null) {
          print(
            '  ⚠️ fn_apertura_turno_offline con fecha no disponible; '
            'reintento sin p_fecha_apertura',
          );
          try {
            await tryAperturaRpc(withFecha: false);
          } catch (e2) {
            if (_isRpcUnavailable(
              e2,
              functionName: 'fn_apertura_turno_offline',
            )) {
              rpcMissing = true;
            } else {
              print(
                '  ⚠️ Error en RPC de apertura (posible commit ya hecho): $e2',
              );
            }
          }
        } else if (_isRpcUnavailable(
          e,
          functionName: 'fn_apertura_turno_offline',
        )) {
          rpcMissing = true;
        } else {
          print(
            '  ⚠️ Error en RPC de apertura (posible commit ya hecho): $e',
          );
        }
      }
    } catch (e) {
      print('  ⚠️ fn_apertura_turno_offline falló ($e)');
    }

    // Si el RPC idempotente ya corrió (o pudo haber commiteado), NUNCA
    // llamar registrar_apertura_turno_v3: esa función no es idempotente y
    // duplicaba la apertura al desactivar el modo offline.
    if (!aperturaOk) {
      final raced = await _getOnlineOpenShift(
        idTpv: idTpv,
        idVendedor: idVendedor,
      );
      final racedId = _parseTurnoId(raced?['id']);
      if (racedId != null && await _queryTurnoEstado(racedId) == 1) {
        aperturaOk = true;
        serverId = racedId;
        print('  ♻️ Se reutiliza turno $racedId ya abierto en servidor');
        await _alinearFechaAperturaEnServidor(racedId, entry);
      } else if (rpcMissing) {
        print(
          '  ⚠️ fn_apertura_turno_offline no existe. Fallback v3.',
        );
        final result = await TurnoService.registrarAperturaTurno(
          efectivoInicial: efectivoInicial,
          efectivoInicialUsd: efectivoInicialUsd,
          idTpv: idTpv,
          idVendedor: idVendedor,
          usuario: usuario,
          manejaInventario: manejaInventario,
          productos: productos.isEmpty ? null : productos,
          observaciones: observaciones,
        );
        aperturaOk = result['success'] == true;
        serverId = _parseTurnoId(result['operacion_id']);
      }
    }

    // RPC idempotente devolvió un id YA CERRADO: reintentar el mismo RPC
    // (la función borra el mapeo stale y abre uno nuevo). No usar v3.
    if (aperturaOk && serverId != null) {
      final estado = await _queryTurnoEstado(serverId!);
      if (estado != null && estado != 1) {
        print(
          '  ⚠️ Apertura idempotente devolvió turno cerrado $serverId; '
          'reintento RPC (sin registrar_apertura_turno_v3)',
        );
        aperturaOk = false;
        serverId = null;
        try {
          await tryAperturaRpc(withFecha: fechaApertura != null);
        } catch (e) {
          print('  ⚠️ Reintento de apertura falló: $e');
        }
      }
    }

    // Si la apertura falló (p.ej. "ya hay turno abierto"), reutilizar el
    // turno abierto existente en servidor para este TPV/vendedor.
    if (!aperturaOk || serverId == null) {
      try {
        final online = await _getOnlineOpenShift(
          idTpv: idTpv,
          idVendedor: idVendedor,
        );
        final existingOpenId = _parseTurnoId(online?['id']);
        if (existingOpenId != null) {
          print(
            '  ♻️ Reutilizando turno ya abierto en servidor id=$existingOpenId '
            'para cola $localId',
          );
          aperturaOk = true;
          serverId = existingOpenId;
          await _alinearFechaAperturaEnServidor(existingOpenId, entry);
        }
      } catch (e) {
        print('  ⚠️ No se pudo consultar turno abierto tras RPC: $e');
      }
    }

    if (!aperturaOk) return null;

    if (serverId == null) {
      final online = await _getOnlineOpenShift(
        idTpv: idTpv,
        idVendedor: idVendedor,
      );
      serverId = _parseTurnoId(online?['id']);
      if (serverId != null) {
        await _alinearFechaAperturaEnServidor(serverId!, entry);
      }
    }

    if (serverId == null) {
      print('  ❌ Apertura OK pero sin id_turno resoluble para $localId');
      return null;
    }

    final estadoFinal = await _queryTurnoEstado(serverId!);

    // closed_pending cuyo id ya está cerrado: OK (idempotente).
    // Solo si el estado se pudo confirmar (no asumir cerrado ante error).
    final alreadyClosedPending =
        entry['status'] ==
            UserPreferencesService.offlineTurnoStatusClosedPending &&
        estadoFinal != null &&
        estadoFinal != 1;
    if (alreadyClosedPending) {
      print(
        '[TURNO_SYNC] ✅ apertura/cierre ya aplicados en servidor '
        'id=$serverId para $localId',
      );
      await _userPreferencesService.setOfflineTurnoServerId(localId, serverId!);
      return serverId;
    }

    if (estadoFinal != null && estadoFinal != 1) {
      print('  ❌ Tras apertura, el turno $serverId no quedó abierto');
      return null;
    }

    await _userPreferencesService.setOfflineTurnoServerId(localId, serverId!);
    if (estadoFinal == 1) {
      await _clearStaleFechaCierre(serverId!);
    }
    return serverId;
  }

  /// Un turno reabierto (misma fila reutilizada tras cerrar/reabrir varias
  /// veces) puede conservar un `fecha_cierre` de un cierre anterior aunque
  /// `estado` vuelva a 1 (abierto) — visto en logs con
  /// `fecha_cierre` anterior a `fecha_apertura` y duración negativa. Un
  /// `fecha_cierre` residual puede hacer que `cerrar_turno` en el servidor
  /// no encuentre el turno como realmente abierto ("No se encontró un
  /// turno abierto para el TPV X") aunque `estado=1`. Se limpia por las
  /// dudas cada vez que confirmamos que un turno está abierto.
  Future<void> _clearStaleFechaCierre(int serverId) async {
    try {
      final row =
          await Supabase.instance.client
              .from('app_dat_caja_turno')
              .select('fecha_cierre, cierre_solicitado_at')
              .eq('id', serverId)
              .maybeSingle();
      if (row != null &&
          (row['fecha_cierre'] != null ||
              row['cierre_solicitado_at'] != null)) {
        print(
          '  🧹 Turno $serverId abierto con marcadores de cierre residuales '
          '(fecha_cierre=${row['fecha_cierre']}, '
          'cierre_solicitado_at=${row['cierre_solicitado_at']}); limpiando',
        );
        try {
          await Supabase.instance.client.rpc(
            'fn_m01_limpiar_marcador_cierre',
            params: {
              'p_client_uuid': UuidGenerator.v4(),
              'p_id_turno': serverId,
            },
          );
        } catch (e) {
          if (!_isRpcUnavailable(e, functionName: 'fn_m01_limpiar_marcador_cierre')) {
            rethrow;
          }
          await Supabase.instance.client
              .from('app_dat_caja_turno')
              .update({'fecha_cierre': null, 'cierre_solicitado_at': null})
              .eq('id', serverId)
              .eq('estado', 1);
        }
      }
      // La fila está confirmada abierta: el marcador local de cierre no debe
      // taparla (cubre filas reutilizadas al reabrir).
      await _userPreferencesService.clearClosedTurnoMarker(serverId);
    } catch (e) {
      print('  ⚠️ No se pudo verificar/limpiar fecha_cierre residual: $e');
    }
  }

  /// Turnos de la cola cuya apertura aún no existe en el servidor. Sus ventas
  /// y egresos solo los sube la cola, después de la apertura.
  Future<List<Map<String, dynamic>>> _turnosEnColaSinApertura() async {
    final cola = await _userPreferencesService.getOfflineTurnosPendingSync();
    return cola
        .where(
          (t) => _parseTurnoId(t['server_id_turno'] ?? t['id_turno']) == null,
        )
        .toList(growable: false);
  }

  /// Ventas y egresos del turno que todavía no llegaron al servidor. Con
  /// alguno pendiente no se envía el cierre: el servidor cerraría el turno
  /// sin ellos.
  Future<int> _pendientesDelTurno(Map<String, dynamic> turno) async {
    final pendientes = await contarPendientesSubida(turno: turno);
    return pendientes.ventas + pendientes.egresos;
  }

  DateTime? _parseTurnoDt(dynamic raw) {
    if (raw == null) return null;
    if (raw is DateTime) return raw.toUtc();
    return DateTime.tryParse(raw.toString())?.toUtc();
  }

  /// ¿La orden pertenece a este turno de la cola?
  bool _orderBelongsToTurno(
    Map<String, dynamic> order,
    Map<String, dynamic> turno,
  ) {
    final orderLid = order['local_turno_id']?.toString();
    final turnoLid = turno['local_id']?.toString();
    if (orderLid != null && orderLid.isNotEmpty) {
      return orderLid == turnoLid;
    }
    // Fallback legacy: ventana [apertura, cierre].
    final created = _parseTurnoDt(
      order['fecha_creacion'] ?? order['created_offline_at'],
    );
    if (created == null) return false;
    final from = _parseTurnoDt(turno['fecha_apertura']);
    final to = _parseTurnoDt(turno['fecha_cierre']);
    if (from != null && created.isBefore(from)) return false;
    if (to != null && created.isAfter(to)) return false;
    if (from == null && to == null) return false;
    return true;
  }

  /// Normaliza respuestas RPC jsonb (Map, List\<Map\> o String JSON).
  Map<String, dynamic>? _asRpcMap(dynamic resp) {
    if (resp == null) return null;
    if (resp is Map) return Map<String, dynamic>.from(resp);
    if (resp is List && resp.isNotEmpty && resp.first is Map) {
      return Map<String, dynamic>.from(resp.first as Map);
    }
    if (resp is String && resp.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(resp);
        return _asRpcMap(decoded);
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  bool _rpcStatusSuccess(Map<String, dynamic>? map) {
    if (map == null) return false;
    final status = map['status']?.toString().toLowerCase();
    return status == 'success' || map['success'] == true;
  }

  /// Escalares heredados que respaldan cada jsonb de efectivo por divisa.
  ///
  /// Los pendientes encolados antes de la migración multimoneda solo traen
  /// estos importes; el mapa se deriva de ellos cuando falta (ver
  /// `_efectivoPorDivisa`). La divisa es un dato de la tabla, no un `if` por
  /// código.
  static const Map<String, String> _escalaresEfectivoInicial = {
    'efectivo_inicial': PriceUtils.baseCurrency,
    'efectivo_inicial_usd': 'USD',
  };
  static const Map<String, String> _escalaresEfectivoReal = {
    'efectivo_final': PriceUtils.baseCurrency,
    'efectivo_real_usd': 'USD',
  };

  /// Único punto que normaliza el efectivo por divisa de un turno.
  ///
  /// Devuelve el `Map<String, double>` que hablan las RPC `*_monedas` —el
  /// jsonb `{"CUP":1000,"USD":20}`— con códigos en mayúsculas y sin
  /// entradas vacías; es lo que el servidor replica en
  /// `app_dat_caja_turno_moneda`.
  ///
  /// Los pendientes nuevos ya guardan [mapaKey]. Los de antes de la migración
  /// multimoneda no: solo tienen los escalares de [escalares]
  /// (`efectivo_inicial`/`efectivo_inicial_usd` en la apertura,
  /// `efectivo_final`/`efectivo_real_usd` en el cierre). Se derivan **a
  /// propósito** para no perder el arqueo de una cola antigua: la RPC
  /// multimoneda exige un objeto por divisa y, sin esta derivación, un cierre
  /// antiguo viajaría como `{}` y el servidor lo cerraría sin sembrar ninguna
  /// divisa (efectivo real 0 → diferencia falsa en el arqueo).
  ///
  /// Un 0 solo se descarta cuando viene de los escalares heredados; en el
  /// mapa explícito es un conteo real y se conserva (ver los comentarios de
  /// cada rama).
  Map<String, double> _efectivoPorDivisa(
    Map<String, dynamic> data, {
    required String mapaKey,
    required Map<String, String> escalares,
  }) {
    final porDivisa = <String, double>{};

    final mapa = data[mapaKey];
    if (mapa is Map) {
      // Mapa explícito: cada cero es un conteo del cajero («conté 0 de esa
      // divisa»), no un hueco, así que se conserva.
      mapa.forEach((codigo, monto) {
        final divisa = codigo.toString().trim().toUpperCase();
        if (divisa.isEmpty || monto is! num) return;
        porDivisa[divisa] = (porDivisa[divisa] ?? 0) + monto.toDouble();
      });
    }

    if (porDivisa.isEmpty) {
      // Cola antigua sin jsonb: el desglose vive en dos columnas escalares.
      // Ahí un 0 no se distingue de un placeholder (las pantallas antiguas
      // escribían `?? 0` aunque la divisa ni existiera), así que se descarta
      // para no inventar un arqueo que nunca se contó.
      escalares.forEach((campo, divisa) {
        final monto = data[campo];
        if (monto is! num) return;
        porDivisa[divisa] = (porDivisa[divisa] ?? 0) + monto.toDouble();
      });
      porDivisa.removeWhere((_, monto) => monto == 0);
    }

    return porDivisa;
  }

  /// Llama a la RPC multimoneda del turno offline y, si el proyecto todavía
  /// no la tiene aplicada, cae a la variante vigente.
  ///
  /// Apertura y cierre comparten este único punto: la detección de «función
  /// inexistente» vive en `_isRpcUnavailable` y no se duplica aquí. El
  /// respaldo legacy solo entiende moneda base + USD, así que recibe su
  /// propio payload escalar; recortar el resto del desglose es preferible a
  /// bloquear el turno en un entorno sin la migración.
  Future<dynamic> _rpcTurnoOfflineMonedas({
    required String monedasRpc,
    required Map<String, dynamic> monedasParams,
    required String respaldoRpc,
    required Map<String, dynamic> respaldoParams,
  }) async {
    try {
      // `<monedasRpc>_m01` primero, luego el nombre antiguo; solo si ambos
      // faltan se cae al respaldo escalar.
      return await RpcM01.call(monedasRpc, params: monedasParams);
    } catch (e) {
      if (!_isRpcUnavailable(e, functionName: monedasRpc)) rethrow;
      print(
        '[TURNO_SYNC] ⚠️ $monedasRpc no disponible; respaldo $respaldoRpc '
        '(desglose recortado a moneda base/USD)',
      );
      return Supabase.instance.client.rpc(respaldoRpc, params: respaldoParams);
    }
  }

  int? _asPositiveInt(dynamic raw) {
    final n =
        raw is int ? raw : (raw is num ? raw.toInt() : int.tryParse('$raw'));
    if (n == null || n <= 0) return null;
    return n;
  }

  int? _ubicacionIdFromInvRow(Map<String, dynamic> inv) {
    final direct = _asPositiveInt(inv['id_ubicacion']);
    if (direct != null) return direct;
    final ubic = inv['ubicacion'];
    if (ubic is Map) {
      return _asPositiveInt(ubic['id']);
    }
    return _asPositiveInt(inv['ubicacion_id']);
  }

  int? _almacenIdFromInvRow(Map<String, dynamic> inv) {
    final direct = _asPositiveInt(inv['id_almacen']);
    if (direct != null) return direct;
    final ubic = inv['ubicacion'];
    if (ubic is Map) {
      final alm = ubic['almacen'];
      if (alm is Map) return _asPositiveInt(alm['id']);
      return _asPositiveInt(ubic['id_almacen']);
    }
    return null;
  }

  Future<int?> _fallbackUbicacionId(int? idAlmacen) async {
    try {
      final layouts = await OfflineDatabaseService().getCachedLayouts();
      for (final l in layouts) {
        final alm = _asPositiveInt(l['id_almacen']);
        if (idAlmacen != null && alm != null && alm != idAlmacen) continue;
        final id = _asPositiveInt(l['id']);
        if (id != null) return id;
      }
    } catch (e) {
      print('  ⚠️ No se pudo leer layouts cache para ubicación: $e');
    }
    return null;
  }

  /// Índice productoId → filas de inventario offline (con ubicación válida).
  Future<Map<int, List<Map<String, dynamic>>>> _offlineInventarioByProduct({
    int? idAlmacen,
  }) async {
    final byProduct = <int, List<Map<String, dynamic>>>{};
    Map<String, dynamic>? productsData;
    try {
      final offlineData = await _userPreferencesService.getOfflineData();
      final raw = offlineData?['products'];
      if (raw is Map && raw.isNotEmpty) {
        productsData = Map<String, dynamic>.from(raw);
      }
    } catch (_) {}
    if (productsData == null || productsData.isEmpty) {
      final grouped =
          await OfflineDatabaseService().getProductsGroupedByCategory();
      if (grouped.isNotEmpty) {
        productsData = {for (final e in grouped.entries) e.key: e.value};
      }
    }
    if (productsData == null) return byProduct;

    for (final categoryProducts in productsData.values) {
      if (categoryProducts is! List) continue;
      for (final prodDataRaw in categoryProducts) {
        if (prodDataRaw is! Map) continue;
        final prodData = Map<String, dynamic>.from(prodDataRaw);
        final detallesRaw = prodData['detalles_completos'];
        final detalles =
            detallesRaw is Map ? Map<String, dynamic>.from(detallesRaw) : null;
        final productoInfo =
            detalles?['producto'] is Map
                ? Map<String, dynamic>.from(detalles!['producto'] as Map)
                : null;
        final productId =
            _asPositiveInt(productoInfo?['id']) ??
            _asPositiveInt(prodData['id']);
        if (productId == null) continue;

        final invRaw = detalles?['inventario'];
        if (invRaw is! List) continue;
        for (final row in invRaw) {
          if (row is! Map) continue;
          final inv = Map<String, dynamic>.from(row);
          final almId = _almacenIdFromInvRow(inv);
          if (idAlmacen != null && almId != null && almId != idAlmacen) {
            continue;
          }
          final ubicId = _ubicacionIdFromInvRow(inv);
          if (ubicId == null) continue;
          final variante =
              inv['variante'] is Map
                  ? Map<String, dynamic>.from(inv['variante'] as Map)
                  : null;
          final presentacion =
              inv['presentacion'] is Map
                  ? Map<String, dynamic>.from(inv['presentacion'] as Map)
                  : null;
          byProduct.putIfAbsent(productId, () => []).add({
            'id_producto': productId,
            'id_variante': _asPositiveInt(
              variante?['id'] ?? inv['id_variante'],
            ),
            'id_ubicacion': ubicId,
            'id_presentacion': _asPositiveInt(
              presentacion?['id'] ?? inv['id_presentacion'],
            ),
            'cantidad_disponible':
                (inv['cantidad_disponible'] as num?)?.toDouble() ?? 0.0,
          });
        }
      }
    }
    return byProduct;
  }

  /// Si el cierre offline guardó `productos: []` (o con ubicaciones inválidas)
  /// y el turno maneja inventario, reconstruye filas válidas para el RPC.
  Future<List<Map<String, dynamic>>> _resolveCierreProductos({
    required Map<String, dynamic> latest,
    required Map<String, dynamic> cierreData,
    required List<Map<String, dynamic>> productos,
    int? idTpv,
  }) async {
    final apertura =
        latest['apertura'] is Map
            ? Map<String, dynamic>.from(latest['apertura'] as Map)
            : <String, dynamic>{};
    final manejaInventario =
        cierreData['maneja_inventario'] == true ||
        apertura['maneja_inventario'] == true;

    if (!manejaInventario) {
      return productos;
    }

    final counts = await _userPreferencesService.getInventoryCountCierre(idTpv);
    final idAlmacen = await _userPreferencesService.getIdAlmacen();
    final invByProduct = await _offlineInventarioByProduct(
      idAlmacen: idAlmacen,
    );
    final fallbackUbic = await _fallbackUbicacionId(idAlmacen);

    List<Map<String, dynamic>> sanitize(List<Map<String, dynamic>> src) {
      final out = <Map<String, dynamic>>[];
      for (final raw in src) {
        final id = _asPositiveInt(raw['id_producto'] ?? raw['id']);
        if (id == null) continue;
        var ubic = _asPositiveInt(raw['id_ubicacion']);
        if (ubic == null) {
          final invRows = invByProduct[id];
          if (invRows != null && invRows.isNotEmpty) {
            ubic = _asPositiveInt(invRows.first['id_ubicacion']);
          }
        }
        ubic ??= fallbackUbic;
        if (ubic == null) {
          print('  ⚠️ Producto $id sin id_ubicacion válido; se omite');
          continue;
        }
        final qty =
            (raw['cantidad'] as num?)?.toDouble() ??
            counts[id.toString()] ??
            0.0;
        out.add({
          'id_producto': id,
          'id_variante': _asPositiveInt(raw['id_variante']),
          'id_ubicacion': ubic,
          'id_presentacion': _asPositiveInt(raw['id_presentacion']),
          'cantidad': qty,
        });
      }
      return out;
    }

    // 1) Sanear los que ya venían en el payload (puede traer ubicacion=0).
    var rebuilt = sanitize(productos);

    // 2) Plantilla de apertura.
    if (rebuilt.isEmpty) {
      final aperturaProds = apertura['productos'];
      if (aperturaProds is List && aperturaProds.isNotEmpty) {
        final mapped = <Map<String, dynamic>>[];
        for (final raw in aperturaProds) {
          if (raw is! Map) continue;
          final p = Map<String, dynamic>.from(raw);
          final id = _asPositiveInt(p['id_producto'] ?? p['id']);
          if (id == null) continue;
          mapped.add({
            ...p,
            'cantidad':
                counts[id.toString()] ??
                (p['cantidad'] as num?)?.toDouble() ??
                0.0,
          });
        }
        rebuilt = sanitize(mapped);
      }
    }

    // 3) Filas reales de inventario offline (ubicación válida).
    if (rebuilt.isEmpty) {
      print(
        '  ⚠️ Cierre con inventario sin productos válidos; '
        'reconstruyendo desde inventario offline...',
      );
      final seen = <String>{};
      for (final entry in invByProduct.entries) {
        final productId = entry.key;
        final qtyCounted = counts[productId.toString()];
        for (final row in entry.value) {
          final ubic = _asPositiveInt(row['id_ubicacion']);
          if (ubic == null) continue;
          final key =
              '$productId|$ubic|${row['id_variante']}|${row['id_presentacion']}';
          if (!seen.add(key)) continue;
          rebuilt.add({
            'id_producto': productId,
            'id_variante': row['id_variante'],
            'id_ubicacion': ubic,
            'id_presentacion': row['id_presentacion'],
            // Si hay conteo por producto, úsalo en la primera ubicación;
            // si no, cantidad disponible del cache.
            'cantidad':
                qtyCounted ??
                (row['cantidad_disponible'] as num?)?.toDouble() ??
                0.0,
          });
          // El conteo de cierre es por producto (no por ubicación): solo una vez.
          if (qtyCounted != null) break;
        }
      }
    }

    // 4) Último recurso: productos del InventoryService + layout fallback.
    if (rebuilt.isEmpty && fallbackUbic != null) {
      try {
        final cached = await InventoryService.buildFromOfflineCache();
        for (final product in cached) {
          final ubic = _asPositiveInt(product.idUbicacion) ?? fallbackUbic;
          rebuilt.add({
            'id_producto': product.id,
            'id_variante': product.idVariante,
            'id_ubicacion': ubic,
            'id_presentacion': product.idPresentacion,
            'cantidad': counts[product.id.toString()] ?? product.cantidadFinal,
          });
        }
      } catch (e) {
        print('  ⚠️ No se pudo reconstruir productos desde cache: $e');
      }
    }

    final invalid =
        rebuilt.where((p) => _asPositiveInt(p['id_ubicacion']) == null).length;
    if (invalid > 0) {
      rebuilt =
          rebuilt
              .where((p) => _asPositiveInt(p['id_ubicacion']) != null)
              .toList();
    }

    print(
      '  📦 Productos para cierre: ${rebuilt.length} '
      '(con id_ubicacion válido)',
    );
    return rebuilt;
  }

  /// UUID `creado_por` de un turno concreto en servidor.
  Future<String?> _resolveUsuarioForServerTurnoId(int serverId) async {
    try {
      final row =
          await Supabase.instance.client
              .from('app_dat_caja_turno')
              .select('creado_por')
              .eq('id', serverId)
              .maybeSingle();
      final creadoPor = row?['creado_por']?.toString();
      if (creadoPor != null && creadoPor.isNotEmpty) {
        print('  🔎 creado_por del turno $serverId → $creadoPor');
        return creadoPor;
      }
    } catch (e) {
      print('  ⚠️ No se pudo leer creado_por del turno $serverId: $e');
    }
    return null;
  }

  /// Cierra un turno abierto que no es el que se conserva. La RPC exige actor
  /// y huella, y no mueve inventario. Si no existe, el turno queda abierto.
  Future<void> _cerrarTurnoResidual(int idTurno) async {
    try {
      final resp = await Supabase.instance.client.rpc(
        'fn_m01_cerrar_turno_residual',
        params: {
          'p_client_uuid': UuidGenerator.v4(),
          'p_id_turno': idTurno,
          'p_observaciones': 'Cierre de turno duplicado (sync offline)',
        },
      );
      final map = _asRpcMap(resp);
      if (map != null && map['status'] == 'error') {
        print(
          '[TURNO_SYNC] turno $idTurno no se cierra como residual: '
          '${map['message']}',
        );
        return;
      }
      print('[TURNO_SYNC] turno residual $idTurno cerrado por RPC');
    } catch (e) {
      print(
        '[TURNO_SYNC] turno $idTurno sigue abierto. '
        'No se cierra por UPDATE directo ($e)',
      );
    }
  }

  /// Cierra TODOS los turnos abiertos de un TPV/usuario (post-cierre limpio).
  Future<void> _closeAllRemainingOpenTurnos({
    required int idTpv,
    required String usuario,
  }) async {
    try {
      final rows = await Supabase.instance.client
          .from('app_dat_caja_turno')
          .select('id')
          .eq('id_tpv', idTpv)
          .eq('estado', 1)
          .eq('creado_por', usuario);
      for (final row in rows as List) {
        final id = _parseTurnoId((row as Map)['id']);
        if (id == null) continue;
        await _cerrarTurnoResidual(id);
      }
    } catch (e) {
      print('[TURNO_SYNC] ⚠️ closeAllRemaining falló: $e');
    }
  }

  /// Si hay varios turnos abiertos del mismo TPV/usuario (sync duplicado),
  /// deja solo [keepServerId] (o el más reciente). El resto se cierra con
  /// la RPC residual, no con un UPDATE directo.
  Future<int?> _collapseDuplicateOpenTurnos({
    required int idTpv,
    required String usuario,
    int? keepServerId,
  }) async {
    try {
      final rows = await Supabase.instance.client
          .from('app_dat_caja_turno')
          .select('id, fecha_apertura, creado_por')
          .eq('id_tpv', idTpv)
          .eq('estado', 1)
          .eq('creado_por', usuario)
          .order('fecha_apertura', ascending: false, nullsFirst: false);

      final opens = List<Map<String, dynamic>>.from(
        (rows as List).map((e) => Map<String, dynamic>.from(e as Map)),
      );
      if (opens.length <= 1) {
        return keepServerId ??
            _parseTurnoId(opens.isEmpty ? null : opens.first['id']);
      }

      print(
        '[TURNO_SYNC] ⚠️ ${opens.length} turnos abiertos duplicados '
        'TPV=$idTpv usuario=$usuario — colapsando',
      );

      int? keep = keepServerId;
      if (keep == null || !opens.any((o) => _parseTurnoId(o['id']) == keep)) {
        keep = _parseTurnoId(opens.first['id']);
      }

      for (final row in opens) {
        final id = _parseTurnoId(row['id']);
        if (id == null || id == keep) continue;
        await _cerrarTurnoResidual(id);
        print('[TURNO_SYNC] duplicado $id enviado a cierre residual; se conserva $keep');
      }
      return keep;
    } catch (e) {
      print('[TURNO_SYNC] ⚠️ collapse duplicados falló: $e');
      return keepServerId;
    }
  }

  /// Cierra en servidor un turno de la cola (closed_pending_sync).
  /// Solo retorna true si el servidor aceptó el cierre Y se marcó synced local.
  Future<bool> _syncCierreForQueueEntry(Map<String, dynamic> entry) async {
    final localId = entry['local_id']?.toString() ?? '';
    if (localId.isEmpty) {
      print('[TURNO_SYNC] ❌ _syncCierre: sin local_id');
      return false;
    }

    print(
      '[TURNO_SYNC] ▶ _syncCierreForQueueEntry START '
      '${UserPreferencesService.describeOfflineTurnoEntry(entry)}',
    );

    // Releer desde disco para no usar un snapshot stale sin `cierre`.
    var latest =
        await _userPreferencesService.getOfflineTurnoByLocalId(localId) ??
        entry;
    print(
      '[TURNO_SYNC] _syncCierre re-leído desde disco: '
      '${UserPreferencesService.describeOfflineTurnoEntry(latest)}',
    );

    if (latest['status'] !=
        UserPreferencesService.offlineTurnoStatusClosedPending) {
      print(
        '[TURNO_SYNC] ℹ️ _syncCierre omitido: status=${latest['status']} '
        '(esperado closed_pending_sync)',
      );
      return latest['status'] ==
          UserPreferencesService.offlineTurnoStatusSynced;
    }

    final cierreRaw = latest['cierre'];
    if (cierreRaw is! Map) {
      print('[TURNO_SYNC] ❌ _syncCierre: closed_pending SIN payload cierre');
      return false;
    }
    final cierreData = Map<String, dynamic>.from(cierreRaw);

    // Idempotencia: si el server_id ya está cerrado, solo marcar synced.
    // Si no se pudo consultar el estado, no saltar el cierre real.
    final earlyServerId = _parseTurnoId(latest['server_id_turno']);
    if (earlyServerId != null) {
      final earlyEstado = await _queryTurnoEstado(earlyServerId);
      if (earlyEstado != null && earlyEstado != 1) {
        print(
          '[TURNO_SYNC] ✅ _syncCierre: turno $earlyServerId ya cerrado '
          'en servidor — marcando synced',
        );
        await _userPreferencesService.purgeFinalizedSyncedOrdersForTurno(
          localId,
        );
        return _userPreferencesService.markOfflineTurnoSynced(
          localId,
          serverIdTurno: earlyServerId,
        );
      }
    }

    final aperturaRaw = latest['apertura'];
    final aperturaIdTpv = aperturaRaw is Map ? aperturaRaw['id_tpv'] : null;
    final idTpvRaw =
        latest['id_tpv'] ??
        aperturaIdTpv ??
        cierreData['id_tpv'] ??
        await _userPreferencesService.getIdTpv();
    final idTpv =
        idTpvRaw is int
            ? idTpvRaw
            : (idTpvRaw is num ? idTpvRaw.toInt() : int.tryParse('$idTpvRaw'));

    var serverId = _parseTurnoId(latest['server_id_turno']);
    final resolvedByServer =
        serverId != null
            ? await _resolveUsuarioForServerTurnoId(serverId)
            : null;
    final resolvedRealUsuario =
        resolvedByServer ??
        (idTpv != null ? await _resolveUsuarioForOpenTpvTurno(idTpv) : null);
    final aperturaUsuario =
        aperturaRaw is Map ? aperturaRaw['usuario']?.toString() : null;
    final usuarioRaw =
        resolvedRealUsuario ??
        ((aperturaUsuario != null && aperturaUsuario.isNotEmpty)
            ? aperturaUsuario
            : (latest['usuario'] ?? cierreData['usuario']));
    final usuario = usuarioRaw?.toString();
    final efectivoFinal =
        (cierreData['efectivo_final'] as num?)?.toDouble() ?? 0.0;
    final efectivoFinalUsd =
        (cierreData['efectivo_real_usd'] as num?)?.toDouble();
    // Desglose por divisa que pide la RPC multimoneda. Las colas antiguas no
    // traen el jsonb: `_efectivoPorDivisa` lo deriva de
    // `efectivo_final`/`efectivo_real_usd` para que el cierre no se envíe con
    // el mapa vacío (el servidor cerraría el turno sin arqueo por divisa).
    final efectivoRealPorMoneda = _efectivoPorDivisa(
      cierreData,
      mapaKey: 'efectivo_real_por_moneda',
      escalares: _escalaresEfectivoReal,
    );
    final observaciones = cierreData['observaciones'] as String?;
    var productosRaw = cierreData['productos'] as List<dynamic>? ?? [];
    var productos =
        productosRaw.map((e) => Map<String, dynamic>.from(e as Map)).toList();

    print(
      '[TURNO_SYNC] _syncCierre params: '
      'idTpv=$idTpv '
      'usuario=$usuario '
      '(creado_por=$resolvedRealUsuario apertura_u=$aperturaUsuario '
      'entry_u=${latest['usuario']} cierre_u=${cierreData['usuario']}) '
      'efectivo_final=$efectivoFinal '
      'efectivo_por_moneda=$efectivoRealPorMoneda '
      'productos_raw=${productos.length} '
      'server_id=$serverId '
      'uuid_cierre=${latest['client_uuid_cierre'] ?? cierreData['client_uuid']}',
    );

    if (idTpv == null || usuario == null || usuario.isEmpty) {
      print(
        '[TURNO_SYNC] ❌ _syncCierre abortado: id_tpv=$idTpv usuario=$usuario',
      );
      return false;
    }

    // Colapsar duplicados ANTES del RPC de cierre.
    final keepId = await _collapseDuplicateOpenTurnos(
      idTpv: idTpv,
      usuario: usuario,
      keepServerId: serverId,
    );
    if (keepId != null && keepId != serverId) {
      serverId = keepId;
      await _userPreferencesService.setOfflineTurnoServerId(localId, keepId);
      latest =
          await _userPreferencesService.getOfflineTurnoByLocalId(localId) ??
          latest;
    }

    productos = await _resolveCierreProductos(
      latest: latest,
      cierreData: cierreData,
      productos: productos,
      idTpv: idTpv,
    );
    print(
      '[TURNO_SYNC] _syncCierre productos tras resolve=${productos.length}',
    );
    final manejaInventario =
        cierreData['maneja_inventario'] == true ||
        (latest['apertura'] is Map &&
            latest['apertura']['maneja_inventario'] == true);
    if (manejaInventario && productos.isEmpty) {
      // No abortar el cierre: el servidor rechazará si realmente exige
      // inventario; si el turno en BD no maneja inventario, debe cerrar.
      print(
        '[TURNO_SYNC] ⚠️ cierre con inventario declarado pero sin productos; '
        'se intenta el cierre igual (el servidor valida)',
      );
    }
    if (productos.isNotEmpty) {
      await _userPreferencesService.upsertOfflineTurno({
        ...latest,
        'cierre': {...cierreData, 'productos': productos},
      });
    }

    var clientUuid =
        latest['client_uuid_cierre']?.toString() ??
        cierreData['client_uuid']?.toString();
    if (clientUuid == null || clientUuid.isEmpty) {
      clientUuid = UuidGenerator.v4();
      print('[TURNO_SYNC] _syncCierre generó client_uuid_cierre=$clientUuid');
      await _userPreferencesService.upsertOfflineTurno({
        ...latest,
        'client_uuid_cierre': clientUuid,
        'cierre': {
          ...cierreData,
          'client_uuid': clientUuid,
          'productos': productos,
        },
      });
    }

    bool cerrado = false;
    String? cierreMessage;
    Map<String, dynamic>? cierreRespMap;

    Future<void> tryCierreRpc({required bool withFecha}) async {
      final fecha =
          withFecha
              ? fechaUtcParaRpc(
                cierreData['fecha_cierre'] ?? latest['fecha_cierre'],
              )
              : null;
      final paramsMonedas = <String, dynamic>{
        'p_client_uuid': clientUuid,
        'p_id_tpv': idTpv,
        'p_usuario': usuario,
        'p_productos': productos,
        'p_efectivo_real_por_moneda': efectivoRealPorMoneda,
        'p_observaciones': observaciones,
        if (fecha != null) 'p_fecha_cierre': fecha,
      };
      // Respaldo vigente: solo conoce moneda base + USD escalares.
      final paramsLegacy = <String, dynamic>{
        'p_client_uuid': clientUuid,
        'p_id_tpv': idTpv,
        'p_efectivo_real': efectivoFinal,
        if (efectivoFinalUsd != null)
          'p_efectivo_real_usd': efectivoFinalUsd,
        'p_usuario': usuario,
        'p_productos': productos,
        'p_observaciones': observaciones,
        if (fecha != null) 'p_fecha_cierre': fecha,
      };
      final paramsLog = {
        ...paramsMonedas,
        'p_productos': '(${productos.length} items)',
      };
      print(
        '[TURNO_SYNC] RPC fn_cerrar_turno_offline_monedas '
        'withFecha=$withFecha params=$paramsLog',
      );
      final resp = await _rpcTurnoOfflineMonedas(
        monedasRpc: 'fn_cerrar_turno_offline_monedas',
        monedasParams: paramsMonedas,
        respaldoRpc: efectivoFinalUsd == null
            ? 'fn_cerrar_turno_offline'
            : 'fn_cerrar_turno_offline_usd',
        respaldoParams: paramsLegacy,
      );
      cierreRespMap = _asRpcMap(resp);
      cerrado = _rpcStatusSuccess(cierreRespMap);
      cierreMessage = cierreRespMap?['message']?.toString();
      print(
        '[TURNO_SYNC] RPC respuesta: cerrado=$cerrado '
        'resp=$resp map=$cierreRespMap',
      );
    }

    Future<bool> tryFallbackCierre() async {
      try {
        final result = await TurnoService.cerrarTurnoDetailed(
          efectivoReal: efectivoFinal,
          efectivoRealUsd: efectivoFinalUsd,
          productos: productos,
          observaciones: observaciones,
        );
        print(
          '[TURNO_SYNC] fallback cerrarTurnoDetailed '
          'success=${result.success} msg=${result.message}',
        );
        return result.success;
      } catch (e2) {
        print('[TURNO_SYNC] ❌ fallback cierre falló: $e2');
        return false;
      }
    }

    try {
      try {
        await tryCierreRpc(withFecha: true);
      } catch (e) {
        // Prefijo de la familia (`fn_cerrar_turno_offline` / `_usd` /
        // `_monedas`): `_isRpcUnavailable` compara por subcadena.
        if (_isRpcUnavailable(
          e,
          functionName: 'fn_cerrar_turno_offline',
        )) {
          print(
            '[TURNO_SYNC] ⚠️ firma con fecha no encontrada; reintento sin fecha',
          );
          await tryCierreRpc(withFecha: false);
        } else {
          print(
            '[TURNO_SYNC] ⚠️ RPC cierre error: $e — reintento tras colapsar',
          );
          await _collapseDuplicateOpenTurnos(
            idTpv: idTpv,
            usuario: usuario,
            keepServerId: serverId,
          );
          try {
            await tryCierreRpc(withFecha: true);
          } catch (e2) {
            print(
              '[TURNO_SYNC] ❌ RPC cierre rechazado: $e2. '
              'No se cierra sin clave.',
            );
          }
        }
      }
    } catch (e) {
      if (_isRpcUnavailable(
        e,
        functionName: 'fn_cerrar_turno_offline',
      )) {
        print(
          '[TURNO_SYNC] ⚠️ fn_cerrar_turno_offline no disponible → fallback',
        );
        cerrado = await tryFallbackCierre();
      } else {
        print(
          '[TURNO_SYNC] ❌ _syncCierre falló ($e). No se cierra sin clave.',
        );
      }
    }

    // Si el RPC dijo OK por "no hay turno abierto" pero nuestro id sigue
    // abierto, no marcar synced. Si hay otros abiertos, cerrarlos.
    final sidCheck = serverId ?? _parseTurnoId(latest['server_id_turno']);
    if (cerrado) {
      final noOpenMsg = (cierreMessage ?? '').toLowerCase().contains(
        'no hay turno abierto',
      );
      if (sidCheck != null && await _isServerTurnoOpen(sidCheck)) {
        print(
          '[TURNO_SYNC] ⚠️ RPC OK pero turno $sidCheck sigue abierto'
          '${noOpenMsg ? ' (msg sin turno abierto)' : ''} — reintento',
        );
        await _collapseDuplicateOpenTurnos(
          idTpv: idTpv,
          usuario: usuario,
          keepServerId: sidCheck,
        );
        try {
          await tryCierreRpc(withFecha: true);
        } catch (e) {
          print(
            '[TURNO_SYNC] reintento de cierre rechazado: $e. '
            'No se cierra sin clave.',
          );
        }
        if (await _isServerTurnoOpen(sidCheck)) {
          // La fila sigue abierta: no se marca sincronizada ni se cierra
          // con un UPDATE directo. El próximo sync reintenta la RPC con clave.
          cerrado = false;
          print(
            '[TURNO_SYNC] turno $sidCheck sigue abierto. '
            'No se cierra por UPDATE directo.',
          );
        }
      }
    }

    if (!cerrado) {
      // El cierre sin clave solo cubre la RPC ausente. Un rechazo o una
      // denegación dejan el turno en cola.
      print(
        '[TURNO_SYNC] ❌ _syncCierre sin cierre confirmado '
        'msg=$cierreMessage resp=$cierreRespMap',
      );
      // Solo un estado leído (≠ 1) cuenta como cerrado: un fallo de red al
      // consultar marcaba el turno como sincronizado sin cierre.
      final estado =
          sidCheck != null ? await _queryTurnoEstado(sidCheck) : null;
      if (estado != null && estado != 1) {
        cerrado = true;
      }
      if (!cerrado) {
        print(
          '[TURNO_SYNC] ❌ _syncCierre: servidor NO cerró '
          'msg=$cierreMessage resp=$cierreRespMap',
        );
        return false;
      }
    }

    // Verificar estado final: nuestro server_id (si existe) debe constar
    // cerrado. Sin respuesta del servidor se reintenta en el próximo pase.
    if (sidCheck != null) {
      final estadoFinal = await _queryTurnoEstado(sidCheck);
      if (estadoFinal == null || estadoFinal == 1) {
        print(
          '[TURNO_SYNC] ❌ post-cierre: turno $sidCheck estado=$estadoFinal '
          '(abierto o sin confirmar)',
        );
        return false;
      }
    }

    // Cerrar cualquier otro abierto residual del mismo TPV/usuario.
    await _closeAllRemainingOpenTurnos(idTpv: idTpv, usuario: usuario);

    await _userPreferencesService.purgeFinalizedSyncedOrdersForTurno(localId);
    final sid = sidCheck ?? _parseTurnoId(cierreRespMap?['id_turno']);
    print('[TURNO_SYNC] marcando synced localId=$localId serverId=$sid');
    final marked = await _userPreferencesService.markOfflineTurnoSynced(
      localId,
      serverIdTurno: sid,
    );
    if (!marked) {
      print(
        '[TURNO_SYNC] ❌ cierre OK en servidor pero markSynced falló '
        'localId=$localId',
      );
      return false;
    }
    print('[TURNO_SYNC] ✅ _syncCierreForQueueEntry OK localId=$localId');
    return true;
  }

  /// Replay ordenado por turno pending: apertura → ventas → egresos →
  /// cambios de estado → cierre (solo si ya no quedan pendientes del turno).
  Future<Map<String, dynamic>> _syncOfflineTurnoQueue() {
    final running = _turnoQueueInFlight;
    if (running != null) {
      print('[TURNO_SYNC] ♻️ Replay ya activo; reutilizando la misma ejecución');
      return running;
    }

    final future = _runOfflineTurnoQueue();
    _turnoQueueInFlight = future;
    return future.whenComplete(() {
      if (identical(_turnoQueueInFlight, future)) {
        _turnoQueueInFlight = null;
      }
    });
  }

  Future<Map<String, dynamic>> _runOfflineTurnoQueue() async {
    print('[TURNO_SYNC] ▶ _syncOfflineTurnoQueue START');
    await _hydrateTurnosFromLegacyPendingOps();

    final pending = await _userPreferencesService.getOfflineTurnosPendingSync();
    await _userPreferencesService.dumpOfflineTurnosQueue(
      'cola pending=${pending.length}',
    );
    if (pending.isEmpty) {
      print('[TURNO_SYNC] cola vacía — nada que sync');
      return {
        'turnos': 0,
        'sales': 0,
        'egresos': 0,
        'cierres': 0,
        'closed_remaining': 0,
        'pending_remaining': 0,
      };
    }

    print('[TURNO_SYNC] Replay de ${pending.length} turno(s)...');
    int salesTotal = 0;
    int egresosTotal = 0;
    int cierres = 0;
    int aperturas = 0;
    final failedCierres = <String>[];
    final cierresBloqueados = <String>[];
    String? aperturaFallida;

    for (final entry in pending) {
      final localId = entry['local_id']?.toString() ?? '';
      if (localId.isEmpty) {
        print('[TURNO_SYNC] ⚠️ entrada sin local_id; omitida');
        continue;
      }
      print(
        '[TURNO_SYNC] ——— queue item '
        '${UserPreferencesService.describeOfflineTurnoEntry(entry)} ———',
      );

      final serverId = await _ensureAperturaForQueueEntry(entry);
      if (serverId == null) {
        aperturaFallida = localId;
        print('[TURNO_SYNC] ❌ no se pudo abrir $localId; se DETIENE el replay');
        break;
      }
      aperturas++;

      // Refrescar entry tras set server_id
      final refreshed =
          await _userPreferencesService.getOfflineTurnoByLocalId(localId) ??
          entry;

      final sales = await _syncOfflineSales(forTurno: refreshed);
      salesTotal += sales;
      print('[TURNO_SYNC] queue $localId ventas=$sales');

      final egresos = await _syncOfflineEgresos(
        forLocalTurnoId: localId,
        serverIdTurno: serverId,
      );
      egresosTotal += egresos;
      print('[TURNO_SYNC] queue $localId egresos=$egresos');

      // Workers: remapear id_turno local → server antes de sync global.
      await _remapShiftWorkerOpsForTurno(localId, serverId);

      if (refreshed['status'] ==
          UserPreferencesService.offlineTurnoStatusClosedPending) {
        await _syncOrderStatusChanges();
        final faltan = await _pendientesDelTurno(refreshed);
        if (faltan > 0) {
          cierresBloqueados.add(localId);
          failedCierres.add(localId);
          print(
            '[TURNO_SYNC] ⏸️ cierre de $localId retenido: $faltan venta(s)/'
            'egreso(s) del turno sin subir; se detiene replay',
          );
          break;
        }
        final ok = await _syncCierreForQueueEntry(refreshed);
        if (ok) {
          cierres++;
          print('[TURNO_SYNC] ✅ cierre OK en queue: $localId');
        } else {
          failedCierres.add(localId);
          print(
            '[TURNO_SYNC] ❌ cierre FALLÓ en queue: $localId; se detiene replay',
          );
          break;
        }
      } else {
        print(
          '[TURNO_SYNC] queue $localId status=${refreshed['status']} '
          '— sin cierre en este pase',
        );
      }
    }

    // Sync workers restantes (ya remapeados).
    try {
      await ShiftWorkersService.syncPendingOperations();
    } catch (e) {
      print('[TURNO_SYNC] ⚠️ Error sync trabajadores tras cola: $e');
    }

    final remaining =
        await _userPreferencesService.getOfflineTurnosPendingSync();
    final closedRemaining =
        remaining
            .where(
              (t) =>
                  t['status'] ==
                  UserPreferencesService.offlineTurnoStatusClosedPending,
            )
            .length;

    final result = {
      'turnos': aperturas,
      'sales': salesTotal,
      'egresos': egresosTotal,
      'cierres': cierres,
      'closed_remaining': closedRemaining,
      'pending_remaining': remaining.length,
      'failed_cierres': failedCierres,
      'cierres_bloqueados': cierresBloqueados,
      'apertura_fallida': aperturaFallida,
    };
    print('[TURNO_SYNC] ◀ _syncOfflineTurnoQueue END $result');
    await _userPreferencesService.dumpOfflineTurnosQueue(
      'FIN queue result=$result',
    );
    return result;
  }

  /// Incorpora apertura/cierre legacy de pending_operations a la cola.
  Future<void> _hydrateTurnosFromLegacyPendingOps() async {
    final ops = await _userPreferencesService.getPendingOperations();
    final aperturas = ops.where((o) => o['type'] == 'apertura_turno').toList();
    final cierres = ops.where((o) => o['type'] == 'cierre_turno').toList();
    if (aperturas.isEmpty && cierres.isEmpty) return;

    final existing = await _userPreferencesService.getOfflineTurnos();
    final knownClients =
        existing
            .map((t) => t['client_uuid_apertura']?.toString())
            .whereType<String>()
            .toSet();
    final knownLocalIds =
        existing
            .map((t) => t['local_id']?.toString())
            .whereType<String>()
            .toSet();

    for (final op in aperturas) {
      final data = op['data'];
      if (data is! Map) continue;
      final map = Map<String, dynamic>.from(data);
      final cu = map['client_uuid']?.toString();
      final legacyLocalId =
          map['local_id']?.toString() ?? map['local_turno_id']?.toString();
      if (cu != null && knownClients.contains(cu)) continue;
      if (legacyLocalId != null && knownLocalIds.contains(legacyLocalId)) {
        continue;
      }

      // ¿Hay cierre legacy pareado? (mismo id_tpv, posterior)
      Map<String, dynamic>? cierreMatch;
      for (final cOp in cierres) {
        final cData = cOp['data'];
        if (cData is! Map) continue;
        final cMap = Map<String, dynamic>.from(cData);
        if (cMap['id_tpv'] == map['id_tpv']) {
          cierreMatch = cMap;
          break;
        }
      }

      try {
        if (cierreMatch != null) {
          final localId =
              map['local_id']?.toString() ??
              map['local_turno_id']?.toString() ??
              UuidGenerator.v4();
          await _userPreferencesService.upsertOfflineTurno({
            'local_id': localId,
            'client_uuid_apertura':
                map['client_uuid']?.toString() ?? UuidGenerator.v4(),
            'client_uuid_cierre':
                cierreMatch['client_uuid']?.toString() ?? UuidGenerator.v4(),
            'status': UserPreferencesService.offlineTurnoStatusClosedPending,
            'id_tpv': map['id_tpv'],
            'id_vendedor': map['id_vendedor'],
            'usuario': map['usuario'],
            'fecha_apertura': map['fecha_apertura'],
            'fecha_cierre': cierreMatch['fecha_cierre'],
            'apertura': {...map, 'local_id': localId},
            'cierre': {...cierreMatch, 'local_turno_id': localId},
          });
        } else if (await _userPreferencesService.getOpenOfflineTurno() ==
            null) {
          await _userPreferencesService.createOpenOfflineTurno(
            aperturaPayload: map,
          );
        }
      } catch (e) {
        print('  ⚠️ hydrate legacy apertura: $e');
      }
    }

    // Limpiar ops de turno legacy: la cola es fuente de verdad.
    await _userPreferencesService.reemplazarPendingOperations(
      procesadas:
          [...aperturas, ...cierres]
              .map(UserPreferencesService.claveOperacion)
              .toSet(),
      pendientes: const [],
    );
    print('  🧹 Ops legacy apertura/cierre movidas a cola offline_turnos');
  }

  Future<void> _remapShiftWorkerOpsForTurno(
    String localTurnoId,
    int serverId,
  ) async {
    final ops = await _userPreferencesService.getPendingOperations();
    final remapeadas = <Map<String, dynamic>>[];
    for (final op in ops) {
      if (op['type'] != 'add_shift_worker') continue;
      final data = op['data'];
      if (data is! Map) continue;
      final map = Map<String, dynamic>.from(data);
      final lid = map['local_turno_id']?.toString();
      final idTurno = map['id_turno'];
      final matches =
          lid == localTurnoId ||
          idTurno?.toString() == localTurnoId ||
          (idTurno is! int && lid == null);
      if (!matches && lid != null && lid != localTurnoId) continue;
      if (lid == localTurnoId || idTurno?.toString() == localTurnoId) {
        map['id_turno'] = serverId;
        map['local_turno_id'] = localTurnoId;
        op['data'] = map;
        remapeadas.add(op);
      }
    }
    if (remapeadas.isNotEmpty) {
      await _userPreferencesService.reemplazarPendingOperations(
        procesadas:
            remapeadas.map(UserPreferencesService.claveOperacion).toSet(),
        pendientes: remapeadas,
      );
    }
  }

  /// Sincronizar resumen de turno anterior (solo turnos cerrados).
  /// No usar getResumenTurnoKPI a ciegas: si el TPV tiene turno abierto,
  /// el KPI pisa el cache del cierre y la apertura muestra datos vacíos/malos.
  Future<void> _syncTurnoResumen() async {
    final resumenTurno = await TurnoService.getResumenUltimoTurnoCerrado();

    if (resumenTurno != null) {
      final normalized = _userPreferencesService.normalizePreviousShiftSummary(
        resumenTurno,
      );
      await _userPreferencesService.saveTurnoResumenCache({
        ...normalized,
        'cerrado_online': true,
        'status': UserPreferencesService.offlineTurnoStatusSynced,
      });
      await _userPreferencesService.saveResumenCierreCache({
        ...normalized,
        'total_ventas': normalized['ventas_totales'],
        'efectivo_real':
            normalized['efectivo_real'] ?? normalized['efectivo_final'],
      });
    }
  }

  /// Sincronizar resumen de cierre diario
  Future<void> _syncResumenCierre() async {
    try {
      // Obtener datos del usuario para llamar a fn_resumen_diario_cierre
      final idTpv = await _userPreferencesService.getIdTpv();
      final userID = await _userPreferencesService.getUserId();

      if (idTpv != null && userID != null) {
        // Llamar a la función RPC fn_resumen_diario_cierre_v2
        //
        // FASE 3 presentaciones: v2. La original devolvia productos_vendidos
        // como integer y REDONDEABA las ventas fraccionadas. La original sigue
        // viva para las apps sin actualizar.
        dynamic resumenCierreResponse;
        try {
          resumenCierreResponse = await Supabase.instance.client.rpc(
            'fn_resumen_diario_cierre_v3',
            params: {'id_tpv_param': idTpv, 'id_usuario_param': userID},
          );
        } catch (_) {
          resumenCierreResponse = await Supabase.instance.client.rpc(
            'fn_resumen_diario_cierre_v2',
            params: {'id_tpv_param': idTpv, 'id_usuario_param': userID},
          );
        }

        if (resumenCierreResponse != null) {
          Map<String, dynamic> resumenCierre;

          // Manejar tanto List como Map de respuesta
          if (resumenCierreResponse is List &&
              resumenCierreResponse.isNotEmpty) {
            // Si es una lista, tomar el primer elemento
            resumenCierre = resumenCierreResponse[0] as Map<String, dynamic>;
          } else if (resumenCierreResponse is Map<String, dynamic>) {
            // Si ya es un mapa, usarlo directamente
            resumenCierre = resumenCierreResponse;
          } else {
            print(
              '⚠️ AutoSync: Formato de respuesta no reconocido para resumen de cierre',
            );
            return;
          }

          // Guardar en cache para uso offline
          await _userPreferencesService.saveResumenCierreCache(resumenCierre);
          print('  📊 Resumen de cierre sincronizado automáticamente');
        }
      }
    } catch (e) {
      print('  ❌ Error en sincronización automática de resumen de cierre: $e');
    }
  }

  /// Sincronizar egresos del turno actual (download). Conserva en cache los
  /// egresos offline aún pendientes para que no desaparezcan de la UI.
  ///
  /// Usa el turno en display (abierto o recién cerrado/sincronizado). Si no
  /// hay id de turno, **no** borra el cache: tras subir la cola el turno ya
  /// no está abierto y un clear aquí hacía desaparecer el egreso recién
  /// subido de la lista.
  Future<void> _syncEgresos() async {
    try {
      final turno = await TurnoService.getTurnoForDisplay();
      final idTurno = TurnoService.resolveTurnoIdForEgresos(turno);
      final pending = await _userPreferencesService.getEgresosOffline();
      final pendingRows =
          _userPreferencesService.egresosOfflineAsCacheRows(pending);

      if (idTurno == null) {
        if (pendingRows.isNotEmpty) {
          await _userPreferencesService.saveEgresosCache(pendingRows);
          print(
            '  📊 Sin turno para bajar egresos; '
            '${pendingRows.length} offline pendientes en cache',
          );
        } else {
          print(
            '  📊 Sin turno para bajar egresos; se conserva cache existente',
          );
        }
        return;
      }

      final egresos = await TurnoService.getEgresosEnriquecidos();
      await _persistEgresosCache(egresos, pendingRows);
    } catch (e) {
      print('  ❌ Error en sincronización automática de egresos: $e');
    }
  }

  /// Reescribe el cache de egresos con filas del servidor + pendientes offline.
  Future<void> _persistEgresosCache(
    List<Expense> egresos,
    List<Map<String, dynamic>> pendingRows,
  ) async {
    if (egresos.isNotEmpty) {
      final egresosData =
          egresos
              .map(
                (egreso) => {
                  'id_egreso': egreso.idEgreso,
                  'monto_entrega': egreso.montoEntrega,
                  // La divisa viaja con el importe porque `monto_entrega` es
                  // su importe NATIVO: sin ella, al bajar los egresos una
                  // fila de 20 USD se cachearía como 20 CUP y la UI la
                  // mostraría y sumaría contra la moneda base.
                  'moneda': egreso.moneda,
                  'motivo_entrega': egreso.motivoEntrega,
                  'nombre_autoriza': egreso.nombreAutoriza,
                  'nombre_recibe': egreso.nombreRecibe,
                  'es_digital': egreso.esDigital,
                  'fecha_entrega': egreso.fechaEntrega.toIso8601String(),
                  'id_medio_pago': egreso.idMedioPago,
                  'turno_estado': egreso.turnoEstado,
                  'medio_pago': egreso.medioPago,
                },
              )
              .toList();
      await _userPreferencesService.saveEgresosCache([
        ...egresosData,
        ...pendingRows,
      ]);
      print(
        '  📊 ${egresos.length} egresos servidor + '
        '${pendingRows.length} offline pendientes en cache',
      );
    } else if (pendingRows.isNotEmpty) {
      await _userPreferencesService.saveEgresosCache(pendingRows);
      print(
        '  📊 Solo ${pendingRows.length} egresos offline pendientes en cache',
      );
    } else {
      await _userPreferencesService.clearEgresosCache();
      print('  📊 No hay egresos para sincronizar');
    }
  }

  /// Tras subir egresos offline, rellena el cache con la copia del servidor
  /// del turno (las filas locales con `offline_id` ya se quitaron).
  Future<void> _refreshEgresosCacheForTurno(int idTurno) async {
    try {
      final egresos = await TurnoService.getEgresosPorTurno(idTurno);
      final paymentMethods =
          await PaymentMethodService.getActivePaymentMethods();
      final paymentMethodMap = <int, String>{};
      final paymentMethodDigitalMap = <int, bool>{};
      for (final method in paymentMethods) {
        paymentMethodMap[method.id] = method.denominacion;
        paymentMethodDigitalMap[method.id] = method.esDigital;
      }
      final enriched =
          egresos.map((expense) {
            if (expense.idMedioPago != null &&
                paymentMethodMap.containsKey(expense.idMedioPago)) {
              return expense.copyWith(
                medioPago: paymentMethodMap[expense.idMedioPago!],
                esDigital:
                    paymentMethodDigitalMap[expense.idMedioPago!] ?? false,
              );
            }
            return expense;
          }).toList();
      final pending = await _userPreferencesService.getEgresosOffline();
      final pendingRows =
          _userPreferencesService.egresosOfflineAsCacheRows(pending);
      await _persistEgresosCache(enriched, pendingRows);
    } catch (e) {
      print('  ⚠️ No se pudo refrescar cache de egresos del turno $idTurno: $e');
    }
  }

  /// Sincronizar egresos offline pendientes.
  /// Si [forLocalTurnoId] se indica, solo sube egresos de ese turno y usa
  /// [serverIdTurno] como id_turno en el RPC.
  Future<int> _syncOfflineEgresos({
    String? forLocalTurnoId,
    int? serverIdTurno,
  }) async {
    final egresosOffline = await _userPreferencesService.getEgresosOffline();
    final sinApertura =
        forLocalTurnoId == null
            ? (await _turnosEnColaSinApertura())
                .map((t) => t['local_id']?.toString())
                .whereType<String>()
                .toSet()
            : const <String>{};

    final filtered =
        forLocalTurnoId == null
            ? egresosOffline
                .where(
                  (e) => !sinApertura.contains(
                    e['local_turno_id']?.toString(),
                  ),
                )
                .toList()
            : egresosOffline.where((e) {
              final lid = e['local_turno_id']?.toString();
              if (lid != null) return lid == forLocalTurnoId;
              if (serverIdTurno != null &&
                  _asInt(e['id_turno']) == serverIdTurno) {
                return true;
              }
              return false;
            }).toList();

    if (filtered.isEmpty) {
      print(
        '  📝 No hay egresos offline pendientes'
        '${forLocalTurnoId != null ? ' para turno $forLocalTurnoId' : ''}',
      );
      return 0;
    }

    print('  🔄 Sincronizando ${filtered.length} egresos offline...');
    int syncedCount = 0;
    final syncedOfflineIds = <String>[];
    final userId = await _userPreferencesService.getUserId();

    for (var egresoData in filtered) {
      final offlineId = egresoData['offline_id']?.toString();
      try {
        print('    - Procesando egreso offline: $offlineId');

        var idTurno =
            serverIdTurno ??
            _asInt(egresoData['id_turno']);

        // Remap: apertura offline ya sincronizada → server_id en la cola.
        if (idTurno == null) {
          final lid = egresoData['local_turno_id']?.toString();
          if (lid != null && lid.isNotEmpty) {
            final entry =
                await _userPreferencesService.getOfflineTurnoByLocalId(lid);
            idTurno = _parseTurnoId(entry?['server_id_turno']);
          }
        }

        if (idTurno == null) {
          print(
            '    ⚠️ Egreso $offlineId sin id_turno servidor aún '
            '(turno no sincronizado); se omite',
          );
          continue;
        }

        // Persistir remap para que un sync global posterior no lo pierda.
        if (offlineId != null &&
            _asInt(egresoData['id_turno']) != idTurno) {
          egresoData['id_turno'] = idTurno;
          await _userPreferencesService.updateOfflineEgreso(offlineId, {
            'id_turno': idTurno,
          });
        }

        final montoEntrega = (egresoData['monto_entrega'] ?? 0.0).toDouble();
        final motivoEntrega = egresoData['motivo_entrega'] as String;
        final nombreAutoriza = egresoData['nombre_autoriza'] as String;
        final nombreRecibe = egresoData['nombre_recibe'] as String;
        final idMedioPago = _asInt(egresoData['id_medio_pago']);

        var clientUuid = egresoData['client_uuid']?.toString();
        if (clientUuid == null || clientUuid.isEmpty) {
          clientUuid = UuidGenerator.v4();
          egresoData['client_uuid'] = clientUuid;
          if (offlineId != null) {
            await _userPreferencesService.updateOfflineEgreso(offlineId, {
              'client_uuid': clientUuid,
            });
          }
        }

        final contabilizarFondoCaja =
            egresoData['contabilizar_fondo_caja'] == true;
        // La clasificación del TPV solo aplica a egresos que no van al Fondo
        // de Caja (esos son traslados). Las colas antiguas no traen la clave.
        final idSubcategoria =
            contabilizarFondoCaja ? null : _asInt(egresoData['id_subcategoria_gasto']);
        // Divisa NATIVA del importe. La cola de la Fase 4 ya la escribe; las
        // anteriores no la traen y se registraron en la moneda base, así que el
        // normalizador compartido las devuelve a ella en vez de inventar un
        // código. Sin esto, un egreso de 20 USD se descontaba del cajón como
        // 20 CUP.
        final moneda = PriceUtils.paymentCurrency(egresoData);
        Map<String, dynamic>? result;
        var rpcMissing = false;
        try {
          final storeId = await _userPreferencesService.getIdTienda();
          if (contabilizarFondoCaja && storeId == null) {
            throw Exception('Sin id de tienda para Fondo de Caja');
          }
          // Un solo mapa para las dos firmas del egreso offline —la v2 es la
          // vigente + `p_moneda`—, de modo que la caída de una a otra no pueda
          // desincronizar los argumentos.
          final params = <String, dynamic>{
            'p_client_uuid': clientUuid,
            if (contabilizarFondoCaja) 'p_idtienda': storeId,
            'p_id_turno': idTurno,
            'p_monto_entrega': montoEntrega,
            'p_nombre_recibe': nombreRecibe,
            'p_nombre_autoriza': nombreAutoriza,
            'p_motivo_entrega': motivoEntrega,
            'p_id_medio_pago': idMedioPago,
            'p_uuid_usuario': userId,
          };
          // El Fondo de Caja tiene su propia RPC —con `p_idtienda`—. La v2
          // registra el egreso en su moneda y exige que sea la de la cuenta
          // del fondo; la original lo dejaba en la moneda base y sumaba el
          // importe a la cuenta sin mirar su moneda. Sin la v2 no hay camino
          // seguro: el egreso queda pendiente en la cola hasta desplegarla.
          final resp =
              contabilizarFondoCaja
                  ? await Supabase.instance.client.rpc(
                    'fn_registrar_egreso_fondo_caja_v2',
                    params: {...params, 'p_moneda': moneda},
                  )
                  : await _rpcEgresoOfflineConDivisa(
                    params,
                    moneda,
                    idSubcategoria,
                  );
          if (resp is Map) {
            result = Map<String, dynamic>.from(resp);
          }
        } catch (e) {
          if (contabilizarFondoCaja) rethrow;
          if (_isRpcUnavailable(e, functionName: 'fn_registrar_egreso_offline')) {
            rpcMissing = true;
            print(
              '    ⚠️ fn_registrar_egreso_offline no disponible. '
              'Fallback registrarEgresoParcial.',
            );
          } else {
            // Posible commit ya hecho: no usar fallback no-idempotente.
            print(
              '    ⚠️ Error en RPC egreso (sin fallback no-idempotente): $e',
            );
            rethrow;
          }
        }

        if (result == null && rpcMissing) {
          // Último recurso: el camino online, que también sabe de divisas
          // (`registrar_egreso_parcial_v3` con su propia caída a la v2).
          result = await TurnoService.registrarEgresoParcial(
            idTurno: idTurno,
            montoEntrega: montoEntrega,
            motivoEntrega: motivoEntrega,
            nombreAutoriza: nombreAutoriza,
            nombreRecibe: nombreRecibe,
            idMedioPago: idMedioPago,
            moneda: moneda,
          );
        }

        final fullyApplied =
            result != null &&
            result['success'] == true &&
            (!contabilizarFondoCaja ||
                (result['fondo_caja_aplicado'] == true &&
                    result['recarga_id'] != null));
        if (fullyApplied) {
          syncedCount++;
          if (offlineId != null) syncedOfflineIds.add(offlineId);
          print(
            '    ✅ Egreso offline sincronizado: ${result['egreso_id']}'
            '${result['idempotent'] == true ? " (idempotente)" : ""}',
          );
        } else {
          print('    ❌ Error en servicio de egreso: ${result?['message']}');
        }
      } catch (e) {
        print('    ❌ Error sincronizando egreso offline $offlineId: $e');
      }
    }

    if (syncedOfflineIds.isNotEmpty) {
      await _userPreferencesService.removeEgresosOfflineByIds(syncedOfflineIds);
      // Las filas con offline_id salieron del cache de UI; reponer con la
      // copia del servidor para que el egreso no desaparezca tras la subida.
      int? refreshId = serverIdTurno;
      if (refreshId == null) {
        for (final e in filtered) {
          final offlineId = e['offline_id']?.toString();
          if (offlineId == null || !syncedOfflineIds.contains(offlineId)) {
            continue;
          }
          final raw = e['id_turno'] ?? e['server_id_turno'];
          refreshId =
              raw is int
                  ? raw
                  : (raw is num
                      ? raw.toInt()
                      : int.tryParse(raw?.toString() ?? ''));
          if (refreshId != null) break;
        }
      }
      if (refreshId != null) {
        await _refreshEgresosCacheForTurno(refreshId);
      }
    }

    return syncedCount;
  }

  /// Registra el egreso offline en su divisa y cae a la firma vigente.
  ///
  /// `fn_registrar_egreso_offline_v2` **envuelve** a `fn_registrar_egreso_offline`
  /// y solo añade `p_moneda`: la vigente hace la idempotencia por `client_uuid`
  /// y las validaciones, y la v2 fija la divisa en la fila que acaba de crear.
  /// Por eso el respaldo funciona con el mismo mapa: si el proyecto todavía no
  /// tiene la migración aplicada, el egreso se registra igual y la base le pone
  /// su divisa por defecto —se pierde el desglose, no la operación—. La
  /// detección de «función inexistente» vive solo en [_isRpcUnavailable] y no
  /// se duplica aquí.
  Future<dynamic> _rpcEgresoOfflineConDivisa(
    Map<String, dynamic> params,
    String moneda,
    int? idSubcategoria,
  ) async {
    const fnV3 = 'fn_registrar_egreso_offline_v3';
    try {
      return await RpcM01.call(
        fnV3,
        params: {
          ...params,
          'p_moneda': moneda,
          'p_id_subcategoria': idSubcategoria,
        },
      );
    } catch (e) {
      if (!_isRpcUnavailable(e, functionName: fnV3)) rethrow;
      print(
        '    ⚠️ $fnV3 no disponible ($e). '
        'Se registra el egreso sin clasificación de gasto.',
      );
    }
    const fn = 'fn_registrar_egreso_offline_v2';
    try {
      // `fn_registrar_egreso_offline_v2_m01` primero; luego el nombre antiguo.
      return await RpcM01.call(
        fn,
        params: {...params, 'p_moneda': moneda},
      );
    } catch (e) {
      if (!_isRpcUnavailable(e, functionName: fn)) rethrow;
      print(
        '    ⚠️ $fn no disponible ($e). '
        'Fallback a fn_registrar_egreso_offline '
        '(el egreso queda en la divisa por defecto de la base).',
      );
      return RpcM01.call('fn_registrar_egreso_offline', params: params);
    }
  }

  /// Ventana [apertura, cierre] del turno actual (offline / pending / servidor).
  /// Las operaciones del turno son las que caen dentro de ese intervalo.
  Future<({DateTime? from, DateTime? to})>
  _resolveTurnoOperacionesWindow() async {
    DateTime? from;
    DateTime? to;

    DateTime? parseDt(dynamic raw) {
      if (raw == null) return null;
      if (raw is DateTime) return raw.toUtc();
      return DateTime.tryParse(raw.toString())?.toUtc();
    }

    final offlineTurno = await _userPreferencesService.getOfflineTurno();
    if (offlineTurno != null) {
      from = parseDt(offlineTurno['fecha_apertura']);
      to = parseDt(offlineTurno['fecha_cierre']);
    }

    // Cola multi-turno: usar el turno open o el más reciente closed_pending.
    if (from == null) {
      final pending =
          await _userPreferencesService.getOfflineTurnosPendingSync();
      if (pending.isNotEmpty) {
        final last = pending.last;
        from = parseDt(last['fecha_apertura']);
        to = parseDt(last['fecha_cierre']);
      }
    }

    final pendingOps = await _userPreferencesService.getPendingOperations();
    for (final op in pendingOps) {
      final type = op['type']?.toString();
      final data = op['data'];
      if (data is! Map) continue;
      final map = Map<String, dynamic>.from(data);
      if (type == 'apertura_turno') {
        from ??= parseDt(map['fecha_apertura']);
      } else if (type == 'cierre_turno') {
        to ??= parseDt(map['fecha_cierre']);
        from ??= parseDt(map['fecha_apertura']);
      }
    }

    // Si aún no hay apertura local, usar el turno abierto en servidor.
    if (from == null) {
      try {
        final idTpv = await _userPreferencesService.getIdTpv();
        final idVendedor = await _userPreferencesService.getIdSeller();
        if (idTpv != null && idVendedor != null) {
          final online = await _getOnlineOpenShift(
            idTpv: idTpv,
            idVendedor: idVendedor,
          );
          from = parseDt(online?['fecha_apertura']);
          to ??= parseDt(online?['fecha_cierre']);
        }
      } catch (e) {
        print('  ⚠️ No se pudo leer turno online para ventana: $e');
      }
    }

    // Turno abierto: hasta "ahora".
    to ??= DateTime.now().toUtc();

    return (from: from, to: to);
  }

  String? _toDateParam(DateTime? dt) {
    if (dt == null) return null;
    final local = dt.toLocal();
    final y = local.year.toString().padLeft(4, '0');
    final m = local.month.toString().padLeft(2, '0');
    final d = local.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  /// Filtra filas de listar_ordenes al intervalo exacto del turno.
  List<Map<String, dynamic>> _filterOrdersByTurnoWindow(
    List<Map<String, dynamic>> orders, {
    required DateTime? from,
    required DateTime? to,
  }) {
    if (from == null && to == null) return orders;

    DateTime? parseDt(dynamic raw) {
      if (raw == null) return null;
      if (raw is DateTime) return raw.toUtc();
      return DateTime.tryParse(raw.toString())?.toUtc();
    }

    final filtered =
        orders.where((row) {
          final fo = parseDt(
            row['fecha_operacion'] ?? row['created_at'] ?? row['fecha'],
          );
          if (fo == null) return true;
          if (from != null && fo.isBefore(from)) return false;
          if (to != null && fo.isAfter(to)) return false;
          return true;
        }).toList();

    print(
      '  📅 Filtro turno: ${orders.length} → ${filtered.length} ops '
      '(desde=${from?.toIso8601String()} hasta=${to?.toIso8601String()})',
    );
    return filtered;
  }

  /// Sincronizar órdenes del turno actual (apertura → cierre/ahora).
  Future<List<Map<String, dynamic>>> _syncOrders() async {
    final userData = await _userPreferencesService.getUserData();
    final idTienda = await _userPreferencesService.getIdTienda();
    final idTpv = await _userPreferencesService.getIdTpv();
    final userId = userData['userId'];

    if (idTienda == null || idTpv == null || userId == null) {
      return [];
    }

    final window = await _resolveTurnoOperacionesWindow();
    final fechaDesde = _toDateParam(window.from);
    final fechaHasta = _toDateParam(window.to);

    print(
      '  📅 listar_ordenes por turno: desde=$fechaDesde hasta=$fechaHasta '
      '(apertura=${window.from?.toIso8601String()}, '
      'cierre=${window.to?.toIso8601String()})',
    );

    final response = await Supabase.instance.client.rpc(
      'listar_ordenes',
      params: {
        'con_inventario_param': false,
        // Fechas de calendario para acotar en servidor (el RPC usa DATE).
        // El filtro fino por hora del turno se aplica después en cliente.
        'fecha_desde_param': fechaDesde,
        'fecha_hasta_param': fechaHasta,
        'id_estado_param': null,
        'id_tienda_param': idTienda,
        'id_tipo_operacion_param': null,
        'id_tpv_param': idTpv,
        'id_usuario_param': userId,
        'limite_param': 200,
        'pagina_param': 1,
        'solo_pendientes_param': false,
      },
    );

    if (response is! List || response.isEmpty) {
      return [];
    }

    final raw = response.cast<Map<String, dynamic>>();
    return _filterOrdersByTurnoWindow(raw, from: window.from, to: window.to);
  }

  /// Baja al cache local las órdenes/operaciones del servidor (turno abierto)
  /// e incluye las que solo existen allá. Reconcilia pending locales synced
  /// que ya aparecen en servidor para no duplicar en el listado.
  Future<int> _pullServerOrdersIntoCache() async {
    print('  ⬇️ Descargando operaciones del turno actual al dispositivo...');
    final window = await _resolveTurnoOperacionesWindow();
    if (window.from == null) {
      print(
        '  ⚠️ Sin fecha_apertura de turno: no se bajará cache de órdenes '
        '(evita mezclar turnos)',
      );
      return 0;
    }

    final orders = await _syncOrders();
    if (orders.isEmpty) {
      print(
        '  ℹ️ No hay operaciones en el rango del turno '
        '(${window.from?.toIso8601String()} → ${window.to?.toIso8601String()})',
      );
      // Limpia cache de órdenes de turnos anteriores para este dispositivo.
      await _userPreferencesService.mergeOfflineData({'orders': <dynamic>[]});
      return 0;
    }

    await _userPreferencesService.mergeOfflineData({'orders': orders});

    final serverOpIds = <int>{};
    for (final row in orders) {
      final raw = row['id_operacion'] ?? row['id'];
      final id =
          raw is int ? raw : (raw is num ? raw.toInt() : int.tryParse('$raw'));
      if (id != null) serverOpIds.add(id);
    }

    await _userPreferencesService.removeSyncedPendingPresentOnServer(
      serverOpIds,
    );

    try {
      await _syncResumenCierre();
      await _syncTurnoResumen();
    } catch (e) {
      print('  ⚠️ No se pudo refrescar resumen tras bajar órdenes: $e');
    }

    print('  ✅ Cache local actualizado con ${orders.length} órdenes del turno');
    return orders.length;
  }

  /// API pública: baja operaciones del turno actual (apertura→cierre/ahora).
  /// Escribe el mismo cache que la subida: espera a la sync activa.
  Future<int> pullServerOrdersForCurrentShift() =>
      _enExclusiva(_pullServerOrdersIntoCache);

  /// Sincronizar ventas offline pendientes.
  /// Si [forTurno] se indica, solo sube órdenes de ese turno (local_turno_id
  /// o ventana de fechas legacy).
  Future<int> _syncOfflineSales({Map<String, dynamic>? forTurno}) async {
    final pendingOrders = await _userPreferencesService.getPendingOrders();
    var toSync = pendingOrders
        .where((o) => o['synced'] != true)
        .toList(growable: false);

    if (forTurno != null) {
      toSync = toSync
          .where((o) => _orderBelongsToTurno(o, forTurno))
          .toList(growable: false);
    } else {
      final sinApertura = await _turnosEnColaSinApertura();
      if (sinApertura.isNotEmpty) {
        final antes = toSync.length;
        toSync = toSync
            .where((o) => !sinApertura.any((t) => _orderBelongsToTurno(o, t)))
            .toList(growable: false);
        if (toSync.length != antes) {
          print(
            '  ⏸️ ${antes - toSync.length} venta(s) esperan la apertura de '
            'su turno en el servidor',
          );
        }
      }
    }

    if (toSync.isEmpty) {
      print(
        '  📝 No hay ventas offline pendientes de subir'
        '${forTurno != null ? ' para turno ${forTurno['local_id']}' : ''}',
      );
      await _repairMissingSalePayments(pendingOrders, forTurno: forTurno);
      return 0;
    }

    print('  🔄 Sincronizando ${toSync.length} ventas offline...');
    int syncedCount = 0;
    final syncedOrderIds = <String>[];
    final syncedOperationIds = <String, int>{};

    for (var orderData in toSync) {
      final orderId = orderData['id']?.toString();
      try {
        if (orderId == null || orderId.isEmpty) {
          throw Exception('Orden offline sin ID');
        }

        print('    - Procesando venta offline: $orderId');

        await _userPreferencesService.clearPendingOrderError(orderId);
        await _registerClientFromOfflineData(orderData);
        await _registerSaleInSupabase(orderData);

        final estado = (orderData['estado'] ?? 'completada').toString();
        await _completeOrderWithStatus(orderId, estado);

        final opId = orderData['_operation_id'];
        if (opId is int) {
          syncedOperationIds[orderId] = opId;
        }

        syncedCount++;
        syncedOrderIds.add(orderId);
        print('    ✅ Venta offline sincronizada: $orderId');
      } catch (e) {
        print('    ❌ Error sincronizando venta offline ${orderData['id']}: $e');
        if (orderId != null && orderId.isNotEmpty) {
          await _persistPendingOrderSyncKeys(orderData);
          await _userPreferencesService.markPendingOrderSyncFailure(
            orderId,
            e.toString(),
          );
        }
      }
    }

    if (syncedOrderIds.isNotEmpty) {
      await _userPreferencesService.markOrdersSyncedById(
        syncedOrderIds,
        operationIds: syncedOperationIds,
      );
      print('  synced conservadas hasta cierre: ${syncedOrderIds.length}');
    }

    await _repairMissingSalePayments(pendingOrders, forTurno: forTurno);

    return syncedCount;
  }

  /// Repara ventas ya marcadas `synced` que quedaron sin app_dat_pago_venta.
  Future<void> _repairMissingSalePayments(
    List<Map<String, dynamic>> pendingOrders, {
    Map<String, dynamic>? forTurno,
  }) async {
    final userData = await _userPreferencesService.getUserData();
    final userId = userData['userId'];

    for (final orderData in pendingOrders) {
      if (orderData['synced'] != true) continue;
      if (orderData['version_monetaria'] == 'producto-v1') continue;
      if (orderData['pagos_registrados'] == true) continue;
      if (forTurno != null && !_orderBelongsToTurno(orderData, forTurno)) {
        continue;
      }

      final pagos = _pagosParaSincronizar(orderData);
      if (pagos.isEmpty) {
        if (!_ventaRequierePagoVenta(orderData)) {
          orderData['pagos_registrados'] = true;
          await _persistPendingOrderSyncKeys(orderData);
        }
        continue;
      }

      final operationId = _asInt(
        orderData['id_operacion'] ?? orderData['_operation_id'],
      );
      if (operationId == null) continue;

      try {
        if (await _pagosCoincidenConEsperado(operationId, pagos)) {
          orderData['pagos_registrados'] = true;
          await _persistPendingOrderSyncKeys(orderData);
          continue;
        }
        print(
          '    🔧 Reparando app_dat_pago_venta faltante/parcial de op $operationId',
        );
        await _registerPaymentBreakdownFromOfflineData(
          operationId,
          pagos,
          orderData,
          userId,
        );
        if (await _pagosCoincidenConEsperado(operationId, pagos)) {
          orderData['pagos_registrados'] = true;
          await _persistPendingOrderSyncKeys(orderData);
        }
      } catch (e) {
        print('    ⚠️ No se pudo reparar pagos de op $operationId: $e');
      }
    }
  }

  /// Sube la cola `order_status_change` con la RPC que lleva clave.
  Future<int> syncPendingOrderStatusChanges() =>
      _enExclusiva(_syncOrderStatusChanges);

  /// Sube cambios de estado hechos offline sobre órdenes ya existentes en el
  /// servidor (creadas en modo online).
  Future<int> _syncOrderStatusChanges() async {
    final ops = await _userPreferencesService.getPendingOperations();
    final statusOps =
        ops.where((o) => o['type'] == 'order_status_change').toList();
    if (statusOps.isEmpty) return 0;

    print('  🔄 Sincronizando ${statusOps.length} cambios de estado...');
    final userData = await _userPreferencesService.getUserData();
    final userId = userData['userId'];
    final pendingOrders = await _userPreferencesService.getPendingOrders();
    final procesadas =
        statusOps.map(UserPreferencesService.claveOperacion).toSet();
    final remaining = <Map<String, dynamic>>[];
    var synced = 0;

    for (final op in statusOps) {
      try {
        final orderId = op['order_id']?.toString() ?? '';
        int? operationId = _asInt(op['id_operacion']);

        // ¿La orden fue creada offline (existe en pending_orders)? Su id local
        // es ORD-{millisecondsSinceEpoch}, NO un id_operacion real, por lo que
        // NUNCA se debe derivar el id_operacion quitando el prefijo ORD-.
        Map<String, dynamic>? matchedPending;
        for (final pendingOrder in pendingOrders) {
          final pendingId = pendingOrder['id']?.toString();
          final pOp = _asInt(
            pendingOrder['id_operacion'] ?? pendingOrder['_operation_id'],
          );
          final pDisplay = pOp != null ? 'ORD-$pOp' : null;
          if (pendingId == orderId || pDisplay == orderId) {
            matchedPending = pendingOrder;
            break;
          }
        }

        if (matchedPending != null) {
          // Orden creada offline: el estado ya viaja con la propia venta
          // (pending_orders.estado se aplica al subirla). Solo se aplica el
          // cambio por RPC si ya tiene un id_operacion real del servidor.
          operationId ??= _asInt(
            matchedPending['id_operacion'] ?? matchedPending['_operation_id'],
          );
          if (operationId == null) {
            // Aún no sincronizada: reintentar en el próximo pase (tras subir la
            // venta). No fabricar un id_operacion desde el id local.
            remaining.add(Map<String, dynamic>.from(op));
            continue;
          }
        } else {
          // Orden creada online: su id ES ORD-{id_operacion} real.
          operationId ??= int.tryParse(
            orderId.replaceFirst(RegExp(r'^ORD-'), ''),
          );
        }

        if (operationId == null) {
          // Orden 100% local sin id de operación: el estado viaja con
          // pending_orders al subirla.
          remaining.add(Map<String, dynamic>.from(op));
          continue;
        }

        final statusStr = op['new_status']?.toString() ?? 'completada';
        final nuevoEstado = _estadoOperacionNumero(statusStr);
        if (nuevoEstado == null) {
          remaining.add(Map<String, dynamic>.from(op));
          continue;
        }
        if (userId == null) {
          throw Exception('Usuario no encontrado para actualización de estado');
        }

        final carrier = matchedPending ?? op;
        await _registerCambioEstadoIdempotente(
          operationId: operationId,
          nuevoEstado: nuevoEstado,
          userId: userId,
          orderData: carrier,
        );
        synced++;
        print('    ✅ Estado sync $orderId (op $operationId) -> $statusStr');
      } catch (e) {
        remaining.add(Map<String, dynamic>.from(op));
        print('    ❌ Error sync cambio de estado: $e');
      }
    }

    await _userPreferencesService.reemplazarPendingOperations(
      procesadas: procesadas,
      pendientes: remaining,
    );
    return synced;
  }

  int? _estadoOperacionNumero(String status) {
    switch (status.toLowerCase()) {
      case 'enviada':
      case 'pendiente':
      case 'procesando':
        return 1;
      case 'pago_confirmado':
      case 'pagoconfirmado':
      case 'completada':
        return 2;
      case 'devuelta':
        return 3;
      case 'cancelada':
        return 4;
      default:
        return null;
    }
  }

  /// Sincronizar una sola orden pendiente (para reintentos manuales desde la UI)
  /// Retorna true si la sincronización fue exitosa
  Future<bool> syncSinglePendingOrder(String orderId) =>
      _enExclusiva(() => _syncSinglePendingOrder(orderId));

  Future<bool> _syncSinglePendingOrder(String orderId) async {
    Map<String, dynamic> orderData = {};
    try {
      // Verificar autenticación antes de intentar
      final isAuthenticated = await _reauthService.ensureAuthenticated();
      if (!isAuthenticated) {
        throw Exception('No se pudo autenticar al usuario');
      }

      final pendingOrders = await _userPreferencesService.getPendingOrders();
      orderData = pendingOrders.firstWhere(
        (o) => o['id']?.toString() == orderId,
        orElse: () => <String, dynamic>{},
      );

      if (orderData.isEmpty) {
        print('⚠️ Orden $orderId no encontrada en pendientes');
        return false;
      }

      final sinApertura = await _turnosEnColaSinApertura();
      if (sinApertura.any((t) => _orderBelongsToTurno(orderData, t))) {
        print(
          '⏸️ Orden $orderId: su turno aún no está abierto en el servidor; '
          'se sube con la cola de turnos',
        );
        return false;
      }

      print('🔁 Reintento manual de orden offline: $orderId');
      await _userPreferencesService.clearPendingOrderError(orderId);

      await _registerClientFromOfflineData(orderData);
      await _registerSaleInSupabase(orderData);

      final estado = (orderData['estado'] ?? 'completada').toString();
      await _completeOrderWithStatus(orderId, estado);

      // Igual que el sync batch: asociar id_operacion y marcar sincronizada.
      final opId = orderData['_operation_id'];
      final operationIds = <String, int>{};
      if (opId is int) {
        operationIds[orderId] = opId;
      }

      await _userPreferencesService.markOrdersSyncedById([
        orderId,
      ], operationIds: operationIds.isEmpty ? null : operationIds);
      // Conservar en dispositivo hasta cierre de turno.
      print('✅ Reintento manual exitoso: $orderId (op=$opId)');
      return true;
    } catch (e) {
      print('❌ Reintento manual falló para $orderId: $e');
      if (orderData.isNotEmpty) {
        await _persistPendingOrderSyncKeys(orderData);
      }
      await _userPreferencesService.markPendingOrderSyncFailure(
        orderId,
        e.toString(),
      );
      return false;
    }
  }

  /// Registrar cliente desde datos offline
  Future<void> _registerClientFromOfflineData(
    Map<String, dynamic> orderData,
  ) async {
    final buyerName = orderData['buyer_name'] ?? orderData['buyerName'];
    final buyerPhone = orderData['buyer_phone'] ?? orderData['buyerPhone'];

    if (buyerName != null && buyerName.isNotEmpty) {
      try {
        print('    👤 Registrando cliente desde datos offline: $buyerName');

        // Generar código de cliente único basado en el nombre
        final clientCode = 'CLI-${buyerName.hashCode.abs()}';

        // Usar RPC fn_insertar_cliente_con_contactos
        final response = await Supabase.instance.client.rpc(
          'fn_insertar_cliente_con_contactos',
          params: {
            'p_codigo_cliente': clientCode,
            'p_contactos': null,
            'p_direccion': null,
            'p_documento_identidad': null,
            'p_email': null,
            'p_fecha_nacimiento': null,
            'p_genero': null,
            'p_limite_credito': 0,
            'p_nombre_completo': buyerName,
            'p_telefono': buyerPhone?.isNotEmpty == true ? buyerPhone : null,
            'p_tipo_cliente': 1,
          },
        );

        if (response != null && response['status'] == 'success') {
          final idCliente = response['id_cliente'] as int;
          orderData['idCliente'] = idCliente;
          print('    ✅ Cliente registrado con ID: $idCliente');
        }
      } catch (e) {
        print('    ⚠️ Error registrando cliente: $e');
        // No interrumpir el flujo por errores de cliente
      }
    }
  }

  bool _isRpcUnavailable(Object error, {String? functionName}) {
    final text = error.toString().toLowerCase();
    // 42501 y el resto de denegaciones no son una función ausente. Si el
    // mensaje menciona "schema cache", igual no se abre otra vía de escritura.
    if (text.contains('42501') ||
        text.contains('insufficient_privilege') ||
        text.contains('permission denied') ||
        text.contains('acceso denegado')) {
      return false;
    }
    final fn = (functionName ?? 'fn_registrar_venta_offline').toLowerCase();
    return text.contains('pgrst202') ||
        text.contains('could not find the function') ||
        text.contains('schema cache') ||
        (text.contains('does not exist') && text.contains(fn));
  }

  int? _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse('$value');
  }

  /// Pagos reales a persistir en app_dat_pago_venta.
  /// Excluye CxC (998). El método 999 viaja con su id real (catálogo).
  List<Map<String, dynamic>> _pagosParaSincronizar(
    Map<String, dynamic> orderData,
  ) {
    final aggregated = <String, Map<String, dynamic>>{};

    void addPago(
      int? rawId,
      num? montoRaw, {
      int? tipoPago,
      String? moneda,
      num? tasaUsd,
      num? tasaCambio,
      String? denominacion,
    }) {
      if (rawId == null || rawId == pm.PaymentMethod.pagoPendienteId) return;
      final monto = montoRaw?.toDouble() ?? 0;
      if (monto <= 0) return;

      // 999 ya es un método real del catálogo; se envía con su id.
      // tipo_pago: 1 para efectivo oferta (id 1), 2 para el resto.
      final id = rawId;
      final tipo = tipoPago ?? (id == 1 ? 1 : 2);

      // Moneda REAL de la línea. Antes se colapsaba a CUP/USD, así que una
      // línea en EUR se replicaba como CUP al sincronizar.
      final rawMoneda = (moneda ?? '').toString().trim().toUpperCase();
      final normalizedCurrency = RegExp(r'^[A-Z]{3}$').hasMatch(rawMoneda)
          ? rawMoneda
          : 'CUP';

      // Tasa de la divisa a CUP. `tasa_cambio` es la genérica; `tasa_usd` la
      // histórica. CUP siempre vale 1.
      final rate = normalizedCurrency == 'CUP'
          ? 1.0
          : (tasaCambio?.toDouble() ?? tasaUsd?.toDouble() ?? 0.0);

      final key = '$id|$normalizedCurrency';
      final existing = aggregated[key];
      if (existing == null) {
        aggregated[key] = {
          'id_medio_pago': id,
          'monto': monto,
          'tipo_pago': tipo,
          'moneda': normalizedCurrency,
          'tasa_cambio': rate > 0 ? rate : null,
          'tasa_usd': normalizedCurrency == 'USD' && rate > 0 ? rate : null,
          'monto_cup_equivalente': rate > 0 ? monto * rate : monto,
          if (denominacion != null) 'denominacion': denominacion,
        };
      } else {
        existing['monto'] = (existing['monto'] as double) + monto;
        final rateExistente = (existing['tasa_cambio'] as num?)?.toDouble() ?? 0;
        existing['monto_cup_equivalente'] = rateExistente > 0
            ? (existing['monto'] as double) * rateExistente
            : existing['monto'];
        if (tipo == 2) existing['tipo_pago'] = 2;
      }
    }

    final desglose = orderData['desglose_pagos'];
    if (desglose is List && desglose.isNotEmpty) {
      for (final raw in desglose) {
        if (raw is! Map) continue;
        final p = Map<String, dynamic>.from(raw);
        addPago(
          _asInt(p['id_medio_pago']),
          p['monto'] as num?,
          tipoPago: _asInt(p['tipo_pago']),
          moneda: p['moneda']?.toString(),
          tasaCambio: p['tasa_cambio'] as num?,
          tasaUsd: p['tasa_usd'] as num?,
          denominacion: p['denominacion']?.toString(),
        );
      }
    }

    if (aggregated.isEmpty) {
      final items = orderData['items'] as List<dynamic>? ?? [];
      for (final raw in items) {
        if (raw is! Map) continue;
        final item = Map<String, dynamic>.from(raw);
        final subtotal =
            (item['subtotal'] as num?)?.toDouble() ??
            ((item['precio_unitario'] as num?)?.toDouble() ?? 0) *
                ((item['cantidad'] as num?)?.toDouble() ?? 0);
        addPago(_asInt(item['id_medio_pago']), subtotal);
      }
    }

    final refBase = orderData['client_uuid'] ?? orderData['id'];
    return aggregated.values
        .map((p) => {...p, 'referencia_pago': 'Pago Offline - $refBase'})
        .toList();
  }

  bool _ventaRequierePagoVenta(Map<String, dynamic> orderData) {
    bool itemRequierePago(Map<String, dynamic> item) {
      if (_asInt(item['id_medio_pago']) == pm.PaymentMethod.pagoPendienteId) {
        return false;
      }
      final subtotal =
          (item['subtotal'] as num?)?.toDouble() ??
          ((item['precio_unitario'] as num?)?.toDouble() ?? 0) *
              ((item['cantidad'] as num?)?.toDouble() ?? 0);
      return subtotal > 0;
    }

    final items = orderData['items'] as List<dynamic>? ?? [];
    for (final raw in items) {
      if (raw is Map && itemRequierePago(Map<String, dynamic>.from(raw))) {
        return true;
      }
    }

    final desglose = orderData['desglose_pagos'];
    if (desglose is List) {
      for (final raw in desglose) {
        if (raw is! Map) continue;
        final p = Map<String, dynamic>.from(raw);
        if (_asInt(p['id_medio_pago']) == pm.PaymentMethod.pagoPendienteId) {
          continue;
        }
        if (((p['monto'] as num?)?.toDouble() ?? 0) > 0) return true;
      }
    }
    return false;
  }

  bool _ordenTieneCxC(Map<String, dynamic> orderData) {
    final desglose = orderData['desglose_pagos'];
    if (desglose is List) {
      for (final raw in desglose) {
        if (raw is Map &&
            _asInt(raw['id_medio_pago']) == pm.PaymentMethod.pagoPendienteId &&
            ((raw['monto'] as num?)?.toDouble() ?? 0) > 0) {
          return true;
        }
      }
    }
    final items = orderData['items'] as List<dynamic>? ?? [];
    for (final raw in items) {
      if (raw is Map &&
          _asInt(raw['id_medio_pago']) == pm.PaymentMethod.pagoPendienteId) {
        return true;
      }
      if (raw is Map && raw['seleccion'] is Map) {
        final cobro = (raw['seleccion'] as Map)['seleccion_cobro'];
        if (cobro is Map && cobro['tipo']?.toString() == 'pendiente') {
          return true;
        }
      }
    }
    return false;
  }

  /// Compara el desglose esperado con lo ya guardado en `app_dat_pago_venta`.
  /// Agrupa por (id_medio_pago, moneda) y suma montos: un solo pago parcial
  /// o un medio faltante → `false` (permite reparar con el RPC idempotente).
  Future<bool> _pagosCoincidenConEsperado(
    int operationId,
    List<Map<String, dynamic>> expectedPagos,
  ) async {
    try {
      final existingResponse = await Supabase.instance.client
          .from('app_dat_pago_venta')
          .select('id_medio_pago, moneda, monto')
          .eq('id_operacion_venta', operationId);

      if (existingResponse.isEmpty) return false;

      final existing = <String, double>{};
      for (final raw in existingResponse) {
        final p = Map<String, dynamic>.from(raw);
        final id = (p['id_medio_pago'] as num?)?.toInt();
        if (id == null) continue;
        // Código REAL de la moneda: colapsar a CUP/USD hacía que una línea en
        // EUR se agrupara como CUP y nunca coincidiera con lo esperado.
        final rawMoneda = p['moneda']?.toString().trim().toUpperCase();
        final currency = RegExp(r'^[A-Z]{3}$').hasMatch(rawMoneda ?? '')
            ? rawMoneda!
            : 'CUP';
        final key = '$id|$currency';
        existing[key] =
            (existing[key] ?? 0.0) + ((p['monto'] as num?)?.toDouble() ?? 0.0);
      }

      final expected = <String, double>{};
      for (final raw in expectedPagos) {
        final p = Map<String, dynamic>.from(raw);
        final id = (p['id_medio_pago'] as num?)?.toInt();
        if (id == null) continue;
        // Código REAL de la moneda: colapsar a CUP/USD hacía que una línea en
        // EUR se agrupara como CUP y nunca coincidiera con lo esperado.
        final rawMoneda = p['moneda']?.toString().trim().toUpperCase();
        final currency = RegExp(r'^[A-Z]{3}$').hasMatch(rawMoneda ?? '')
            ? rawMoneda!
            : 'CUP';
        final key = '$id|$currency';
        expected[key] =
            (expected[key] ?? 0.0) + ((p['monto'] as num?)?.toDouble() ?? 0.0);
      }

      if (existing.length != expected.length) return false;

      const tolerance = 0.0001;
      for (final entry in expected.entries) {
        final actual = existing[entry.key];
        if (actual == null) return false;
        if ((actual - entry.value).abs() > tolerance) return false;
      }
      return true;
    } catch (e) {
      print(
        '    ⚠️ No se pudo verificar desglose de pagos de op $operationId: $e',
      );
      return false;
    }
  }

  Future<void> _persistPendingOrderSyncKeys(
    Map<String, dynamic> orderData,
  ) async {
    final orderId = orderData['id']?.toString();
    if (orderId == null || orderId.isEmpty) return;

    final fields = <String, dynamic>{};
    for (final entry in orderData.entries) {
      final key = entry.key.toString();
      if (key == 'client_uuid' ||
          key == 'client_uuid_pago' ||
          key == '_operation_id' ||
          key == 'pagos_registrados' ||
          key.startsWith('client_uuid_estado_')) {
        fields[key] = entry.value;
      }
    }
    if (fields.isEmpty) return;
    await _userPreferencesService.patchPendingOrder(orderId, fields);
  }

  /// Registrar venta en Supabase usando RPC directamente.
  /// La operación NO se considera sincronizada si falta app_dat_pago_venta
  /// (salvo CxC / total 0, que no generan ese desglose).
  Future<void> _registerSaleInSupabase(Map<String, dynamic> orderData) async {
    // Obtener datos del usuario
    final userData = await _userPreferencesService.getUserData();
    final idTpv = await _userPreferencesService.getIdTpv();
    final userId = userData['userId'];

    if (idTpv == null || userId == null) {
      throw Exception('Datos de usuario incompletos para sincronización');
    }

    final idTienda = await _userPreferencesService.getIdTienda();
    final version = orderData['version_monetaria']?.toString();
    final items = orderData['items'];
    final selecciones = <Map<String, dynamic>?>[
      if (items is List)
        for (final item in items)
          item is Map && item['seleccion'] is Map
              ? Map<String, dynamic>.from(item['seleccion'] as Map)
              : null,
    ];
    final politica = await PoliticaMonedaStore.leer();
    final origen = EnvioV1.origenDe(
      orderData,
      mesa: orderData['id_mesa'] != null,
    );
    final completas = version != 'producto-v1' ||
        (selecciones.isNotEmpty && selecciones.every((s) => s != null));
    final decision = EnvioV1.decidir(
      version: version,
      modoActivo: politica.modoActivo,
      bloqueaOrdenNueva: politica.bloqueaOrdenNueva,
      tieneTasa: !completas
          ? true
          : VentaV1Lineas.todasConTasa(selecciones.whereType<Map<String, dynamic>>().toList()),
      lineasCompletas: completas,
      origen: origen,
    );
    if (decision.ruta == RutaEnvio.productoV1) {
      if (idTienda == null) {
        throw Exception('Falta la tienda. La orden se conserva.');
      }
      final idVendedor = await _userPreferencesService.getIdSeller();
      if (idVendedor == null) {
        throw Exception('Falta el vendedor. La orden se conserva.');
      }
      final resultado = await VentaV1Cliente.enviar(
        orderId: orderData['id'].toString(),
        orderData: orderData,
        lineas: selecciones.whereType<Map<String, dynamic>>().toList(),
        idTienda: idTienda,
        idTpv: idTpv,
        idVendedor: idVendedor,
        origen: origen,
        prefs: _userPreferencesService,
      );
      if (resultado['success'] != true) {
        throw Exception(resultado['error'] ?? 'La venta v1 no se envio');
      }
      // El alta diferida no cobra. El pago de la venta queda en la orden,
      // con sus importes 0, hasta que se confirme.
      final guardado = orderData['desglose_pagos'] ?? orderData['pagos'];
      final pagos =
          guardado is List
              ? [
                for (final pago in guardado)
                  if (pago is Map) Map<String, dynamic>.from(pago),
              ]
              : <Map<String, dynamic>>[];
      orderData['pagos'] = pagos;
      orderData['desglose_pagos'] = pagos;
      final op = resultado['operationId'];
      await _userPreferencesService.guardarPagosVenta(
        orderId: orderData['id']?.toString(),
        operationId: op is int ? op : (op is num ? op.toInt() : null),
        clientUuid: orderData['client_uuid']?.toString(),
        payments: pagos,
      );
      return;
    }
    if (decision.ruta != RutaEnvio.legacy) {
      throw Exception(decision.motivo);
    }

    // Preparar productos desde los datos offline
    final productos = <Map<String, dynamic>>[];
    final itemsData = orderData['items'] as List<dynamic>? ?? [];

    for (final itemData in itemsData) {
      final inventoryMetadata = itemData['inventory_metadata'] ?? {};
      print('    🔄 AUTO SYNC - Inventory Metadata: $inventoryMetadata');

      // ✅ CORREGIDO: Calcular precio unitario correcto desde subtotal
      final subtotal =
          itemData['subtotal'] ??
          (itemData['precio_unitario'] * itemData['cantidad']);
      final cantidad = itemData['cantidad'] as num;
      final precioUnitarioCorrect =
          cantidad > 0 ? (subtotal / cantidad) : itemData['precio_unitario'];

      print(
        '    🔄 AUTO SYNC - Producto: ${itemData['denominacion'] ?? itemData['id_producto']}',
      );
      print('      - Precio unitario base: \$${itemData['precio_unitario']}');
      print('      - Subtotal con método de pago: \$${subtotal}');
      print('      - Precio unitario correcto: \$${precioUnitarioCorrect}');

      productos.add({
        'id_producto': itemData['id_producto'],
        'id_variante': inventoryMetadata['id_variante'],
        'id_opcion_variante': inventoryMetadata['id_opcion_variante'],
        'id_ubicacion': inventoryMetadata['id_ubicacion'],
        // FASE 4: la presentación elegida vive en `inventory_metadata` (la pone
        // `_buildInventoryData`), pero la orden pendiente también la guarda al
        // nivel del ítem. Se prefiere la del ítem por si una metadata vieja no
        // la trae. `null` → el servidor resuelve la base.
        'id_presentacion':
            itemData['id_presentacion'] ?? inventoryMetadata['id_presentacion'],
        'cantidad': itemData['cantidad'],
        'precio_unitario':
            precioUnitarioCorrect, // ✅ Precio correcto según método de pago
        'sku_producto':
            inventoryMetadata['sku_producto'] ??
            itemData['id_producto'].toString(),
        'sku_ubicacion': inventoryMetadata['sku_ubicacion'],
        'es_producto_venta': true,
      });
    }

    // 🔑 IDEMPOTENCIA: usar client_uuid para que reintentos no dupliquen.
    String? clientUuid = orderData['client_uuid']?.toString();
    if (clientUuid == null || clientUuid.isEmpty) {
      clientUuid = UuidGenerator.v4();
      orderData['client_uuid'] = clientUuid;
    }
    var pagoUuid = orderData['client_uuid_pago']?.toString();
    if (pagoUuid == null || pagoUuid.isEmpty) {
      pagoUuid = UuidGenerator.v4();
      orderData['client_uuid_pago'] = pagoUuid;
    }
    await _persistPendingOrderSyncKeys(orderData);

    final pagos = _pagosParaSincronizar(orderData);
    // Cualquier divisa distinta de CUP necesita tasa; sin ella el replay
    // guardaría un equivalente incorrecto. Antes solo se miraba USD.
    final divisaSinTasa = pagos
        .where((pago) {
          final moneda = pago['moneda']?.toString().toUpperCase() ?? 'CUP';
          if (moneda == 'CUP') return false;
          final tasa =
              (pago['tasa_cambio'] as num?)?.toDouble() ??
              (pago['tasa_usd'] as num?)?.toDouble() ??
              0;
          return tasa <= 0;
        })
        .toList();
    if (divisaSinTasa.isNotEmpty) {
      final monedas = divisaSinTasa
          .map((p) => p['moneda'].toString())
          .toSet()
          .join(', ');
      throw Exception(
        'La venta offline ${orderData['id']} contiene pagos en $monedas sin tasa válida',
      );
    }
    final requierePago = pagos.isNotEmpty || _ventaRequierePagoVenta(orderData);
    if (requierePago && pagos.isEmpty) {
      throw Exception(
        'La orden ${orderData['id']} no tiene desglose de pagos válido para sincronizar',
      );
    }

    final ventaParams = <String, dynamic>{
      'p_client_uuid': clientUuid,
      'p_codigo_promocion': orderData['promo_code'] ?? orderData['promoCode'],
      'p_denominacion': 'Venta Offline - ${orderData['id']}',
      'p_estado_inicial': 1,
      'p_id_tpv': idTpv,
      'p_observaciones':
          orderData['notas'] ?? 'Sincronización de venta offline',
      'p_productos': productos,
      'p_uuid': userId,
      'p_id_cliente': orderData['idCliente'],
      'p_fecha_creacion': fechaUtcParaRpc(
        orderData['fecha_creacion'] ?? orderData['created_offline_at'],
      ),
      'p_pagos': pagos,
    };

    dynamic response;
    var usedAtomicPagos = false;
    try {
      // Preferir v4. Si PostgREST confirma que no existe, v3 y después la
        // sobrecarga offline que todavía lleva client_uuid. No se llama
        // fn_registrar_venta: no tiene clave de idempotencia.
        try {
          response = await RpcM01.call(
            'fn_registrar_venta_offline_v4',
            params: ventaParams,
          );
        } catch (eV4) {
          if (!_isRpcUnavailable(
            eV4,
            functionName: 'fn_registrar_venta_offline_v4',
          )) {
            rethrow;
          }
          print(
            '⚠️ fn_registrar_venta_offline_v4 no disponible ($eV4). '
            'Usando la cadena previa (_v3 → viva).',
          );
          // Preferir v3: registra los pagos con fn_registrar_pago_venta_v2
          // (idempotente) en lugar de la guarda binaria NOT EXISTS.
          try {
            response = await Supabase.instance.client.rpc(
              'fn_registrar_venta_offline_v3',
              params: ventaParams,
            );
          } catch (e0) {
            if (!_isRpcUnavailable(
              e0,
              functionName: 'fn_registrar_venta_offline_v3',
            )) {
              rethrow;
            }
            response = await Supabase.instance.client.rpc(
              'fn_registrar_venta_offline',
              params: ventaParams,
            );
          }
        }
      usedAtomicPagos = pagos.isNotEmpty;
    } catch (e) {
      if (!_isRpcUnavailable(e)) rethrow;
      // RPC desplegado sin p_pagos (07) o sin p_fecha_creacion (04).
      try {
        final withoutPagos = Map<String, dynamic>.from(ventaParams)
          ..remove('p_pagos');
        response = await Supabase.instance.client.rpc(
          'fn_registrar_venta_offline',
          params: withoutPagos,
        );
      } catch (e2) {
        if (!_isRpcUnavailable(e2)) rethrow;
        try {
          final classicOffline =
              Map<String, dynamic>.from(ventaParams)
                ..remove('p_pagos')
                ..remove('p_fecha_creacion');
          response = await Supabase.instance.client.rpc(
            'fn_registrar_venta_offline',
            params: classicOffline,
          );
        } catch (e3) {
          if (!_isRpcUnavailable(e3)) rethrow;
          throw Exception(
            'fn_registrar_venta_offline no está disponible ($e3). '
            'La orden se conserva con su client_uuid para reintento.',
          );
        }
      }
    }

    if (response != null && response['status'] == 'success') {
      // Obtener el ID de operación de la respuesta
      final operationId = response['id_operacion'] as int?;
      final bool yaExistia = response['idempotent'] == true;
      if (operationId == null) {
        throw Exception(
          'La venta no devolvió id_operacion. '
          'La orden se conserva para revisión.',
        );
      }

      // Guardar el ID de operación para usarlo en la actualización de estado
      orderData['_operation_id'] = operationId;
        await _persistPendingOrderSyncKeys(orderData);

        // Puntos: la venta ya existe en el servidor. Si se emitió un código de
        // reclamo offline para ella, se registra ahora. Nunca bloquea la
        // sincronización: el servicio se traga el fallo y el token queda
        // pendiente para la próxima subida.
        await PuntosLocalService.instance.registrarPendiente(
          clave: (orderData['client_uuid'] ?? orderData['id'])?.toString(),
          idOperacion: operationId,
        );

        if (yaExistia) {
          print(
            '    ♻️ Operación $operationId ya existía (idempotente); no se reescriben los pagos',
          );
        }

        if (_ordenTieneCxC(orderData)) {
          try {
            final idClienteCxcRaw =
                orderData['id_cliente_cxc'] ?? orderData['idClienteCxc'];
            var idClienteCxc = _asInt(idClienteCxcRaw);
            if (idClienteCxc == null) {
              print(
                '    ⚠️ CxC sync sin id_cliente_cxc en orden local '
                '(op=$operationId) — la venta no se asocia a cartera',
              );
            } else {
              var cache = await CxcSolicitudService.clientesCache();
              var local = CxcSolicitudService.clienteEnCache(
                cache,
                idClienteCxc,
              );
              if (local == null) {
                try {
                  await CxcSolicitudService.syncClientes();
                  cache = await CxcSolicitudService.clientesCache();
                  local = CxcSolicitudService.clienteEnCache(
                    cache,
                    idClienteCxc,
                  );
                } catch (_) {}
              }
              if (local == null) {
                print(
                  '    ⚠️ CxC sync con cliente $idClienteCxc fuera del padrón '
                  'sincronizado (op=$operationId)',
                );
                idClienteCxc = null;
              } else if (local['bloqueado_cxc'] == true) {
                print(
                  '    ⚠️ CxC sync con cliente $idClienteCxc bloqueado '
                  '(op=$operationId)',
                );
                idClienteCxc = null;
              }
            }
            if (idClienteCxc != null) {
              try {
                await Supabase.instance.client.rpc(
                  'fn_m01_marcar_venta_cxc',
                  params: {
                    'p_client_uuid': UuidGenerator.v4(),
                    'p_id_operacion': operationId,
                    'p_id_cliente_cxc': idClienteCxc,
                  },
                );
              } catch (e) {
                if (!_isRpcUnavailable(e, functionName: 'fn_m01_marcar_venta_cxc')) rethrow;
                await Supabase.instance.client
                    .from('app_dat_operacion_venta')
                    .update({
                      'es_pagada': false,
                      'id_cliente_cxc': idClienteCxc,
                    })
                    .eq('id_operacion', operationId);
              }
            }
            final idTpv = _asInt(orderData['id_tpv'] ?? orderData['idTpv']);
            final hash = orderData['cxc_llave_hash']?.toString();
            final autorizo =
                orderData['cxc_autorizado_por_nombre']?.toString() ?? '';
            if (idClienteCxc != null && idTpv != null) {
              if (hash != null && hash.isNotEmpty && autorizo.isNotEmpty) {
                await CxcSolicitudService.registrarOffline(
                  idOperacion: operationId,
                  idClienteCxc: idClienteCxc,
                  idTpv: idTpv,
                  autorizadoPorNombre: autorizo,
                  llaveHash: hash,
                );
              } else {
                await CxcSolicitudService.crearOnline(
                  idOperacion: operationId,
                  idClienteCxc: idClienteCxc,
                  idTpv: idTpv,
                );
              }
            }
          } catch (e) {
            print(
              '    ⚠️ No se pudo marcar es_pagada=false en $operationId: $e',
            );
          }
        }

        if (pagos.isNotEmpty) {
          // Siempre verificar el desglose completo (no basta "hay alguna fila").
          var pagosOk = await _pagosCoincidenConEsperado(operationId, pagos);
          if (!pagosOk && yaExistia) {
            throw Exception(
              'La operación $operationId ya estaba registrada y el desglose '
              'no coincide. Se conserva para revisión, sin reescribir pagos.',
            );
          }
          if (!pagosOk) {
            await _registerPaymentBreakdownFromOfflineData(
              operationId,
              pagos,
              orderData,
              userId,
            );
            pagosOk = await _pagosCoincidenConEsperado(operationId, pagos);
          }
          if (!pagosOk) {
            throw Exception(
              'La operación $operationId se creó sin el desglose completo de pagos',
            );
          }
          orderData['pagos_registrados'] = true;
          // La copia local que queda en la cola hasta el cierre de turno debe
          // mostrar el desglose que quedó registrado en el servidor.
          orderData['pagos'] = pagos;
          await _persistPendingOrderSyncKeys(orderData);
          await _userPreferencesService.patchPendingOrder(
            orderData['id'].toString(),
            {'pagos': pagos},
          );
        }

        // Cambio de estado final según el estado de NEGOCIO de la orden.
        // 'estado' puede valer 'pendiente_sincronizacion' (estado de sync, no
        // de negocio); en ese caso se usa 'estado_final' (default 'completada'
        // para ventas de checkout). Idempotente.
        var estado = orderData['estado'];
        if (estado == null || estado == 'pendiente_sincronizacion') {
          estado = orderData['estado_final'] ?? 'completada';
        }
        int? nuevoEstado;
        if (estado == 'completada') {
          nuevoEstado = 2;
        } else if (estado == 'cancelada') {
          nuevoEstado = 4;
        } else if (estado == 'devuelta') {
          nuevoEstado = 3;
        }

        if (nuevoEstado != null) {
          await _registerCambioEstadoIdempotente(
            operationId: operationId,
            nuevoEstado: nuevoEstado,
            userId: userId,
            orderData: orderData,
          );
          await _persistPendingOrderSyncKeys(orderData);
        }

        // Subir foto de operación pendiente (si se capturó offline)
        await _uploadPendingOperationPhoto(operationId, orderData);
    } else {
      throw Exception(response?['message'] ?? 'Error en el registro de venta');
    }
  }

  /// Sube la foto guardada localmente (o en base64) y la asocia a la operación.
  Future<void> _uploadPendingOperationPhoto(
    int operationId,
    Map<String, dynamic> orderData,
  ) async {
    try {
      Uint8List? bytes;
      final mime = orderData['foto_operacion_mime']?.toString() ?? 'image/jpeg';
      final localPath = orderData['foto_operacion_local_path']?.toString();
      final b64 = orderData['foto_operacion_base64']?.toString();

      if (localPath != null && localPath.isNotEmpty) {
        final file = File(localPath);
        if (await file.exists()) {
          bytes = await file.readAsBytes();
        }
      } else if (b64 != null && b64.isNotEmpty) {
        bytes = Uint8List.fromList(base64Decode(b64));
      }

      if (bytes == null || bytes.isEmpty) return;

      final ext = mime.contains('png') ? 'png' : 'jpg';
      final path =
          'operaciones/${operationId}_${DateTime.now().millisecondsSinceEpoch}.$ext';
      await Supabase.instance.client.storage
          .from('productos')
          .uploadBinary(
            path,
            bytes,
            fileOptions: FileOptions(contentType: mime),
          );
      final url = Supabase.instance.client.storage
          .from('productos')
          .getPublicUrl(path);

      try {
        await Supabase.instance.client.rpc(
          'fn_m01_adjuntar_foto_operacion',
          params: {
            'p_client_uuid': UuidGenerator.v4(),
            'p_id_operacion': operationId,
            'p_url': url,
          },
        );
      } catch (e) {
        if (!_isRpcUnavailable(e, functionName: 'fn_m01_adjuntar_foto_operacion')) rethrow;
        await Supabase.instance.client
            .from('app_dat_operacion_venta')
            .update({'foto_operacion_url': url})
            .eq('id_operacion', operationId);
      }

      // Limpiar archivo local
      if (localPath != null) {
        try {
          final file = File(localPath);
          if (await file.exists()) await file.delete();
        } catch (_) {}
      }
      orderData.remove('foto_operacion_local_path');
      orderData.remove('foto_operacion_base64');
      print('    📷 Foto de operación $operationId subida');
    } catch (e) {
      // No fallar toda la sync por la foto; se reintentará en el próximo pase
      // mientras el archivo local siga existiendo.
      print('    ⚠️ Error subiendo foto de operación $operationId: $e');
    }
  }

  /// Aplica un cambio de estado de operación de forma idempotente.
  /// Usa un client_uuid propio por (orden, estado) persistido en orderData para
  /// que un reintento no duplique el registro de auditoría. Si la RPC con clave
  /// no está disponible, la orden se conserva y no se llama la función original.
  Future<void> _registerCambioEstadoIdempotente({
    required int operationId,
    required int nuevoEstado,
    required dynamic userId,
    required Map<String, dynamic> orderData,
  }) async {
    // client_uuid estable por cambio de estado (uno por estado destino).
    final key = 'client_uuid_estado_$nuevoEstado';
    var estadoUuid = orderData[key]?.toString();
    if (estadoUuid == null || estadoUuid.isEmpty) {
      estadoUuid = UuidGenerator.v4();
      orderData[key] = estadoUuid;
    }
    await _persistPendingOrderSyncKeys(orderData);

    try {
      await RpcM01.call(
        'fn_registrar_cambio_estado_offline',
        params: {
          'p_client_uuid': estadoUuid,
          'p_id_operacion': operationId,
          'p_nuevo_estado': nuevoEstado,
          'p_uuid_usuario': userId,
        },
      );
      print(
        '    ✅ Estado $nuevoEstado aplicado (idempotente) a op $operationId',
      );
    } catch (e) {
      if (!_isRpcUnavailable(
        e,
        functionName: 'fn_registrar_cambio_estado_offline',
      )) {
        rethrow;
      }
      throw Exception(
        'fn_registrar_cambio_estado_offline no está disponible ($e). '
        'El cambio de estado se conserva con su client_uuid para reintento.',
      );
    }
  }

  /// Registrar desgloses de pago desde datos offline (idempotente).
  ///
  /// Falla con excepción si el pago no queda en app_dat_pago_venta: la orden
  /// NO debe marcarse sincronizada.
  Future<void> _registerPaymentBreakdownFromOfflineData(
    int operationId,
    List<dynamic> paymentBreakdown,
    Map<String, dynamic> orderData,
    dynamic userId,
  ) async {
    final refBase = orderData['client_uuid'] ?? orderData['id'] ?? operationId;
    final pagos = <Map<String, dynamic>>[];

    for (final payment in paymentBreakdown) {
      if (payment is! Map) continue;
      final paymentData = Map<String, dynamic>.from(payment);
      final idMedio = _asInt(paymentData['id_medio_pago']);
      if (idMedio == null || idMedio == pm.PaymentMethod.pagoPendienteId) {
        continue;
      }
      final id = idMedio;
      final tipo =
          _asInt(paymentData['tipo_pago']) ?? (id == 1 ? 1 : 2);
      pagos.add({
        'id_medio_pago': id,
        'monto': paymentData['monto'],
        'tipo_pago': tipo,
        'moneda': paymentData['moneda'] ?? 'CUP',
        // `tasa_cambio` es la genérica y debe reenviarse o la RPC no puede
        // consolidar una divisa distinta de USD (su `tasa_usd` es NULL).
        'tasa_cambio':
            paymentData['tasa_cambio'] ?? paymentData['tasa_usd'],
        'tasa_usd': paymentData['tasa_usd'],
        'monto_cup_equivalente': paymentData['monto_cup_equivalente'],
        if (paymentData['denominacion'] != null)
          'denominacion': paymentData['denominacion'],
        'referencia_pago':
            paymentData['referencia_pago'] ?? 'Pago Offline - $refBase',
      });
    }

    if (pagos.isEmpty) {
      throw Exception(
        'No hay pagos válidos para registrar en la operación $operationId',
      );
    }

    // Solo salimos temprano si el desglose completo ya coincide.
    if (await _pagosCoincidenConEsperado(operationId, pagos)) {
      print(
        '    ♻️ Desglose de pagos ya completo para op $operationId',
      );
      return;
    }

    var pagoUuid = orderData['client_uuid_pago']?.toString();
    if (pagoUuid == null || pagoUuid.isEmpty) {
      pagoUuid = UuidGenerator.v4();
      orderData['client_uuid_pago'] = pagoUuid;
    }
    await _persistPendingOrderSyncKeys(orderData);

    bool ok = false;

    // Si el desglose trae divisas distintas de CUP/USD, SOLO sirve `_v3`:
    // las RPC antiguas las rechazan (Fase 3.1c). No se intenta el fallback
    // para dar un error claro en vez de uno genérico.
    final monedasNuevas = pagos
        .map((p) => p['moneda']?.toString().toUpperCase() ?? 'CUP')
        .where((m) => m != 'CUP' && m != 'USD')
        .toSet();

    try {
      // Preferir v3 (genérica). Si no está desplegada, v2 (idempotente).
      dynamic response;
      try {
        response = await Supabase.instance.client.rpc(
          'fn_registrar_pago_venta_v3',
          params: {'p_id_operacion_venta': operationId, 'p_pagos': pagos},
        );
      } catch (e3) {
        if (!_isRpcUnavailable(
          e3,
          functionName: 'fn_registrar_pago_venta_v3',
        )) {
          rethrow;
        }
        if (monedasNuevas.isNotEmpty) {
          throw Exception(
            'El servidor no soporta cobros en ${monedasNuevas.join(', ')}: '
            'falta desplegar fn_registrar_pago_venta_v3',
          );
        }
        response = await Supabase.instance.client.rpc(
          'fn_registrar_pago_venta_v2',
          params: {'p_id_operacion_venta': operationId, 'p_pagos': pagos},
        );
      }
      ok = response == true;
    } catch (e) {
      if (!_isRpcUnavailable(e, functionName: 'fn_registrar_pago_venta_v2')) {
        rethrow;
      }
      print(
        '    ⚠️ fn_registrar_pago_venta_v2 no disponible ($e). Intentando offline.',
      );
      try {
        final resp = await RpcM01.call(
          'fn_registrar_pago_venta_offline',
          params: {
            'p_client_uuid': pagoUuid,
            'p_id_operacion_venta': operationId,
            'p_pagos': pagos,
            'p_uuid_usuario': userId,
          },
        );
        ok = resp is Map && resp['success'] == true;
      } catch (e2) {
        if (!_isRpcUnavailable(
          e2,
          functionName: 'fn_registrar_pago_venta_offline',
        )) {
          rethrow;
        }
        throw Exception(
          'fn_registrar_pago_venta_offline no está disponible ($e2). '
          'El cobro se conserva con su client_uuid para reintento.',
        );
      }
    }

    if (ok && await _pagosCoincidenConEsperado(operationId, pagos)) {
      print('    ✅ Desgloses de pago registrados para operación: $operationId');
      return;
    }
    if (ok) {
      // El RPC dijo ok pero el desglose no cuadra (caso raro / carrera).
      throw Exception(
        'Pagos de op $operationId registrados pero el desglose no coincide',
      );
    }
    throw Exception(
      'Error en el registro de pagos de la operación $operationId',
    );
  }

  /// Completar orden con estado específico
  Future<void> _completeOrderWithStatus(String orderId, String estado) async {
    // Implementación similar a la de OrdersScreen para cambiar estado
    // Por ahora solo registramos que se completó
    print('    📝 Orden $orderId marcada como $estado');
  }

  /// Sincroniza la cola de turnos offline (apertura → ventas → egresos → cierre).
  /// Pensado para Admin Lite en full offline cuando el gerente tiene red.
  Future<Map<String, dynamic>> syncOfflineTurnosFromAdmin({
    bool includeRelatedUploads = true,
  }) {
    return _enExclusiva(
      () => _conModoOfflineSuspendido(() async {
        final start = DateTime.now();
        try {
          final isAuthenticated = await _reauthService.ensureAuthenticated();
          if (!isAuthenticated) {
            throw Exception(
              'No se pudo autenticar. Inicia sesión online o registra '
              'credenciales en Preparar dispositivo.',
            );
          }

          _syncEventController.add(
            AutoSyncEvent(
              type: AutoSyncEventType.syncStarted,
              timestamp: start,
              message: 'Sincronizando turnos offline (admin)',
            ),
          );

          final subida = await _subirTodoSinLock(
            incluirRelacionados: includeRelatedUploads,
          );

          final duration = DateTime.now().difference(start);
          _syncEventController.add(
            AutoSyncEvent(
              type: AutoSyncEventType.syncCompleted,
              timestamp: DateTime.now(),
              message: 'Turnos offline sincronizados',
              duration: duration,
            ),
          );

          return {
            'success': true,
            ...subida,
            'duration_ms': duration.inMilliseconds,
          };
        } catch (e) {
          _syncEventController.add(
            AutoSyncEvent(
              type: AutoSyncEventType.syncFailed,
              timestamp: DateTime.now(),
              message: 'Error sincronizando turnos: $e',
              error: e.toString(),
            ),
          );
          rethrow;
        }
      }),
    );
  }

  /// Subida completa: primero ventas/egresos/estados (turnos ya abiertos en
  /// servidor y sueltos), después la cola (apertura → ventas → egresos →
  /// cierre). Así el cierre no se envía sin la info del turno ya registrada
  /// cuando el turno ya tenía `server_id`.
  Future<Map<String, dynamic>> _subirTodoSinLock({
    bool incluirRelacionados = true,
  }) async {
    final ventasSueltas = await _syncOfflineSales();
    final egresosSueltos = await _syncOfflineEgresos();
    final cambiosEstado = await _syncOrderStatusChanges();
    final queue = await _syncOfflineTurnoQueue();
    final related = <String, dynamic>{};

    if (incluirRelacionados) {
      try {
        related['shift_workers'] =
            await ShiftWorkersService.syncPendingOperations();
      } catch (e) {
        print('⚠️ Sync trabajadores: $e');
        related['shift_workers_error'] = e.toString();
      }
      try {
        related['admin_ops'] = await AdminInventoryService().syncPendingOps();
      } catch (e) {
        print('⚠️ Sync ops admin: $e');
        related['admin_ops_error'] = e.toString();
      }
    }

    return {
      'queue': queue,
      'sales': ventasSueltas,
      'egresos': egresosSueltos,
      'status_changes': cambiosEstado,
      'related': related,
    };
  }

  /// Los servicios de subida consultan el flag de modo offline; mientras dura
  /// la subida explícita se apaga y siempre se restaura al terminar.
  Future<T> _conModoOfflineSuspendido<T>(Future<T> Function() tarea) async {
    final modoOfflineActivo =
        await _userPreferencesService.isOfflineModeEnabled();
    if (modoOfflineActivo) {
      await _userPreferencesService.setOfflineMode(false);
    }
    try {
      return await tarea();
    } finally {
      if (modoOfflineActivo) {
        await _userPreferencesService.setOfflineMode(true);
        print('[TURNO_SYNC] restaurado modo offline=true');
      }
    }
  }

  /// Tras un cierre local de un turno offline: sube la cola completa en orden
  /// (los turnos anteriores primero) y reporta si [localId] quedó cerrado en
  /// el servidor. Retorna un mapa: `{success: bool, message: String?}`.
  ///
  /// Con modo offline activo no sincroniza (salvo [allowWhileOffline]):
  /// desactivar el modo offline es el momento de subir la cola. Subir ahora
  /// y otra vez al volver online duplicaba la apertura.
  Future<Map<String, dynamic>> syncOfflineTurnoAfterLocalCierre({
    String? localId,
    bool allowWhileOffline = false,
  }) async {
    print(
      '[TURNO_SYNC] ▶▶▶ syncOfflineTurnoAfterLocalCierre START '
      'localId=$localId isSyncing=$_isSyncing',
    );

    if (!allowWhileOffline &&
        await _userPreferencesService.isOfflineModeEnabled()) {
      print(
        '[TURNO_SYNC] modo offline activo → no se sincroniza el turno ahora '
        '(quedará en cola hasta desactivar offline)',
      );
      return {
        'success': false,
        'skipped_offline': true,
        'message':
            'Modo offline activo. El turno se sincronizará al desactivar '
            'el modo offline.',
      };
    }

    return _enExclusiva(
      () => _conModoOfflineSuspendido(() async {
        try {
          final isAuthenticated = await _reauthService.ensureAuthenticated();
          print('[TURNO_SYNC] autenticado=$isAuthenticated');
          if (!isAuthenticated) {
            return {
              'success': false,
              'message':
                  'No se pudo autenticar. El cierre quedó pendiente de sync.',
            };
          }

          final subida = await _subirTodoSinLock();
          final queue = Map<String, dynamic>.from(subida['queue'] as Map);

          bool ok;
          if (localId != null && localId.isNotEmpty) {
            final entry = await _userPreferencesService
                .getOfflineTurnoByLocalId(localId);
            ok =
                entry == null ||
                entry['status'] ==
                    UserPreferencesService.offlineTurnoStatusSynced;
          } else {
            ok = (queue['closed_remaining'] as int? ?? 0) == 0;
          }

          final detail =
              ok ? null : await _describirTurnoSinSubir(queue, localId);
          print(
            '[TURNO_SYNC] ◀◀◀ syncOfflineTurnoAfterLocalCierre END '
            'ok=$ok detail=$detail',
          );
          await _userPreferencesService.dumpOfflineTurnosQueue(
            'SALIDA syncOfflineTurnoAfterLocalCierre ok=$ok',
          );
          return {'success': ok, 'message': detail};
        } catch (e, st) {
          print('[TURNO_SYNC] ❌ syncOfflineTurnoAfterLocalCierre falló: $e');
          print(st);
          return {
            'success': false,
            'message': 'Error sincronizando el cierre: $e',
          };
        }
      }),
    );
  }

  Future<String?> _problemaDeCola(Map<String, dynamic> queue) async {
    final failed = queue['failed_cierres'];
    final hayFallo =
        (failed is List && failed.isNotEmpty) ||
        queue['apertura_fallida'] != null;
    return hayFallo ? await _describirTurnoSinSubir(queue, null) : null;
  }

  /// Errores guardados en órdenes aún no subidas (p. ej. DNS, RPC, tasa).
  Future<List<String>> _erroresVentasPendientes({
    Map<String, dynamic>? turno,
  }) async {
    final orders = await _userPreferencesService.getPendingOrders();
    final errs = <String>[];
    for (final o in orders) {
      if (o['synced'] == true) continue;
      if (turno != null && !_orderBelongsToTurno(o, turno)) continue;
      final err = o['last_sync_error']?.toString().trim();
      if (err == null || err.isEmpty) continue;
      final id = o['id']?.toString() ?? '?';
      errs.add('Orden $id: ${_acortarErrorSync(err)}');
    }
    return errs;
  }

  String _acortarErrorSync(String err) {
    if (_looksLikeConnectionError(err)) {
      return 'sin red/DNS hacia el servidor (reintenta con conexión estable)';
    }
    return err.length > 180 ? '${err.substring(0, 180)}…' : err;
  }

  String _resumirErroresVenta(List<String> errs, {int max = 2}) {
    if (errs.isEmpty) return '';
    final shown = errs.take(max).join(' | ');
    final extra = errs.length > max ? ' (+${errs.length - max} más)' : '';
    return '$shown$extra';
  }

  Future<String> _describirTurnoSinSubir(
    Map<String, dynamic> queue,
    String? localId,
  ) async {
    final bloqueados = queue['cierres_bloqueados'];
    if (bloqueados is List && bloqueados.isNotEmpty) {
      final detalle = _resumirErroresVenta(await _erroresVentasPendientes());
      if (detalle.isNotEmpty) {
        return 'Hay ventas o egresos del turno sin subir; el cierre se '
            'enviará cuando suban. $detalle';
      }
      return 'Hay ventas o egresos del turno sin subir al servidor; el cierre '
          'se enviará cuando suban. Revisa las órdenes con error.';
    }
    if (queue['apertura_fallida'] != null) {
      final otro =
          localId != null && queue['apertura_fallida'] != localId
              ? ' (un turno anterior de la cola)'
              : '';
      return 'No se pudo abrir el turno en el servidor$otro. '
          'Revisa inventario/productos o reintenta desde Admin.';
    }
    final failed = queue['failed_cierres'];
    if (failed is List && failed.isNotEmpty) {
      return 'Falló el cierre de: ${failed.join(", ")}';
    }
    return 'Quedaron turnos pendientes de sincronizar';
  }

  /// Esperar a que NO haya ningún pase de sincronización en curso.
  ///
  /// El [timeout] es una red de seguridad: si se agota, retorna igualmente
  /// (no lanza) para no dejar la UI bloqueada.
  ///
  /// Se usa al cambiar el modo offline para drenar cualquier sincronización
  /// (automática o forzada) antes de cambiar de estado y evitar inconsistencias.
  Future<void> waitUntilIdle({
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final limite = DateTime.now().add(timeout);
    while (_syncActivo != null) {
      final restante = limite.difference(DateTime.now());
      if (restante <= Duration.zero) {
        print('⚠️ waitUntilIdle agotó el timeout; continuando de todos modos');
        return;
      }
      print('⏳ Esperando a que termine la sincronización en curso...');
      try {
        await _syncActivo!.future.timeout(restante);
      } on TimeoutException {
        print('⚠️ waitUntilIdle agotó el timeout; continuando de todos modos');
        return;
      }
    }
  }

  /// Obtener estadísticas de sincronización
  Map<String, dynamic> getSyncStats() {
    return {
      'isRunning': _isRunning,
      'isSyncing': _isSyncing,
      'lastSyncTime': _lastSyncTime?.toIso8601String(),
      'syncCount': _syncCount,
      'syncInterval': _syncInterval.inMinutes,
    };
  }

  /// Sincronizar configuración de tienda
  Future<void> _syncStoreConfig() async {
    try {
      print('🔧 Sincronizando configuración de tienda...');

      // Obtener ID de tienda
      final idTienda = await _userPreferencesService.getIdTienda();

      if (idTienda == null) {
        print(
          '❌ No se pudo obtener ID de tienda para sincronizar configuración',
        );
        return;
      }

      // Sincronizar configuración usando StoreConfigService
      final success = await StoreConfigService.syncStoreConfig(idTienda);

      // Tasa actual + historial USD→CUP (conversión offline por fecha de orden)
      await CurrencyService.syncUsdRatesForOffline();

      if (success) {
        print('✅ Configuración de tienda sincronizada exitosamente');

        // Lista satélite de combustibles (modo servicentro)
        try {
          final idTpv = await _userPreferencesService.getIdTpv();
          await ServicentroService.syncProductos(
            idTienda: idTienda,
            idTpv: idTpv,
          );
        } catch (e) {
          print('⚠️ Sync combustibles servicentro (no bloqueante): $e');
        }

        // Renovar licencia firmada junto con la config: solo si la tienda
        // tiene modo offline completo (sin él no se usa).
        try {
          final licenseRequired = await StoreConfigService
              .getPermitirModoOfflineCompleto(idTienda);
          if (licenseRequired) {
            print('🔐 Renovando licencia firmada...');
            final fetched = await OfflineLicenseService()
                .fetchAndStoreSignedLicense(idTienda);
            print(
              fetched
                  ? '✅ Licencia firmada renovada'
                  : '⚠️ No se pudo renovar licencia firmada',
            );
          }
        } catch (e) {
          print('⚠️ Error renovando licencia firmada: $e');
        }
      } else {
        print('⚠️ No se pudo sincronizar configuración de tienda');
      }
    } catch (e) {
      print('❌ Error sincronizando configuración de tienda: $e');
    }
  }

  /// Limpiar recursos
  void dispose() {
    stopAutoSync();
    _syncEventController.close();
  }

  // ========== SYNC SELECTIVA POR MÓDULOS (Fase 4) ==========

  /// Sincroniza solo los módulos indicados, por partes y con recuperación.
  ///
  /// - Timeout por módulo (no cuelga indefinido si cae la red).
  /// - Si se pierde la conexión, aborta el resto y guarda checkpoint.
  /// - En la siguiente corrida reanuda saltando módulos ya OK.
  /// - El resultado reporta OK / fallidos / omitidos aunque sea parcial.
  ///
  /// Si hay otra sincronización activa, espera a que termine (no se descarta).
  /// [suspenderModoOffline]: sync pedida explícitamente por el usuario con el
  /// modo offline activo; el flag se apaga y se restaura dentro del bloqueo.
  Future<SyncResult> syncModules(
    Set<SyncModule> modules, {
    bool requireAuth = true,
    bool resumeFromCheckpoint = true,
    bool suspenderModoOffline = false,
  }) {
    Future<SyncResult> tarea() => _syncModulesSinLock(
      modules,
      requireAuth: requireAuth,
      resumeFromCheckpoint: resumeFromCheckpoint,
    );
    return _enExclusiva(
      suspenderModoOffline ? () => _conModoOfflineSuspendido(tarea) : tarea,
    );
  }

  Future<SyncResult> _syncModulesSinLock(
    Set<SyncModule> modules, {
    bool requireAuth = true,
    bool resumeFromCheckpoint = true,
  }) async {
    final startTime = DateTime.now();
    final syncedItems = <String>[];
    final errors = <String>[];
    final skippedItems = <String>[];
    final completedModuleNames = <String>[];
    final syncedData = <String, dynamic>{};
    final connectivity = ConnectivityService();
    // Una subida que excede su timeout sigue corriendo: el bloqueo no se
    // libera hasta que termine, o una segunda pasada la duplicaría.
    final subidasEnCurso = <Future<void>>[];

    // Licencia siempre si hay módulos de descarga — pero solo cuando la
    // tienda tiene modo offline completo; sin él la licencia firmada no se
    // usa y un fallo del servidor no debe marcar el sync como parcial.
    final hasDownload = modules.any((m) => m.isDownload);
    final effective = Set<SyncModule>.from(modules);
    if (hasDownload) {
      final syncStoreId = await _userPreferencesService.getIdTienda();
      final licenseRequired = syncStoreId != null &&
          await StoreConfigService.getPermitirModoOfflineCompleto(
            syncStoreId,
          );
      if (licenseRequired) {
        effective.add(SyncModule.license);
      } else {
        effective.remove(SyncModule.license);
      }
    }

    // Descargar estado del servidor sin haber subido lo local lo pisaría: si
    // se pide alguna de esas descargas sin ninguna subida, se suben primero.
    final pideDescargaSensible = effective.any(
      descargasSensiblesAPendientes.contains,
    );
    if (pideDescargaSensible && !effective.any((m) => m.isUpload)) {
      effective.addAll(modulosSubida);
    }
    // Motivo por el que las descargas sensibles se omiten en esta pasada.
    String? pendientesSinSubir;

    try {
      if (requireAuth) {
        final isAuthenticated = await _reauthService.ensureAuthenticated();
        if (!isAuthenticated) {
          throw Exception(
            'No se pudo autenticar al usuario para sincronización',
          );
        }
      }

      _syncEventController.add(
        AutoSyncEvent(
          type: AutoSyncEventType.syncStarted,
          timestamp: startTime,
          message: 'Sincronización iniciada',
        ),
      );

      // Orden fijo del pipeline (solo cuentan los seleccionados en [effective]).
      // Ventas/egresos antes de la cola de turno: el cierre no debe adelantarse
      // a la info del turno cuando éste ya tiene server_id.
      const pipelineOrder = [
        SyncModule.uploadSales,
        SyncModule.uploadEgresos,
        SyncModule.uploadTurno,
        SyncModule.uploadShiftWorkers,
        SyncModule.uploadAdminOps,
        SyncModule.license,
        SyncModule.storeConfig,
        SyncModule.cxcTpv,
        SyncModule.credentials,
        SyncModule.paymentMethods,
        SyncModule.promotions,
        SyncModule.priceList,
        SyncModule.categories,
        SyncModule.expenseSubcategories,
        SyncModule.products,
        SyncModule.layouts,
        SyncModule.turno,
        SyncModule.egresos,
        SyncModule.orders,
        SyncModule.shiftWorkers,
        SyncModule.defaultCashFund,
      ];
      final ordered = pipelineOrder.where(effective.contains).toList();
      final totalSteps = ordered.length;
      var stepIndex = 0;

      final skipCompleted = <SyncModule>{};
      if (resumeFromCheckpoint) {
        final cp = await _userPreferencesService.getSyncModulesCheckpoint();
        if (cp != null) {
          final completed =
              (cp['completed'] as List?)?.map((e) => '$e').toSet() ?? {};
          // Las subidas nunca se dan por hechas: lo pendiente pudo crecer
          // desde el checkpoint.
          for (final m in ordered) {
            if (completed.contains(m.name) && !m.isUpload) {
              skipCompleted.add(m);
            }
          }
          if (skipCompleted.isNotEmpty) {
            print(
              '♻️ Reanudando sync: saltando ${skipCompleted.length} '
              'módulo(s) ya OK del checkpoint',
            );
          }
        }
      }

      var aborted = false;
      String? abortReason;
      final deadline = startTime.add(_syncTimeout);

      Future<bool> connectionAlive({bool probe = false}) async {
        if (!connectivity.isConnected || probe) {
          return connectivity.probeInternetSilent();
        }
        return true;
      }

      Future<void> persistCheckpoint() async {
        final pending =
            ordered
                .where((m) => !completedModuleNames.contains(m.name))
                .map((m) => m.name)
                .toList();
        if (completedModuleNames.isEmpty && pending.isEmpty) return;
        if (errors.isEmpty && pending.isEmpty) {
          await _userPreferencesService.clearSyncModulesCheckpoint();
          return;
        }
        await _userPreferencesService.saveSyncModulesCheckpoint(
          completedModules: List<String>.from(completedModuleNames),
          pendingModules: pending,
          errors: List<String>.from(errors),
          abortReason: abortReason,
        );
      }

      Future<void> run(
        SyncModule module,
        String label,
        Future<void> Function() action,
      ) async {
        if (!effective.contains(module)) return;

        if (aborted) {
          skippedItems.add(label);
          return;
        }

        if (DateTime.now().isAfter(deadline)) {
          aborted = true;
          abortReason = 'Tiempo máximo de sincronización agotado';
          errors.add(abortReason!);
          skippedItems.add(label);
          return;
        }

        stepIndex++;

        if (pendientesSinSubir != null &&
            descargasSensiblesAPendientes.contains(module)) {
          skippedItems.add('$label (omitido: hay datos sin subir)');
          return;
        }

        if (skipCompleted.contains(module)) {
          syncedItems.add('$label (reanudado)');
          completedModuleNames.add(module.name);
          _syncEventController.add(
            AutoSyncEvent(
              type: AutoSyncEventType.syncProgress,
              timestamp: DateTime.now(),
              message: '$label (ya OK)',
              progressCurrent: stepIndex,
              progressTotal: totalSteps,
            ),
          );
          return;
        }

        final online = await connectionAlive();
        if (!online) {
          aborted = true;
          abortReason = 'Conexión perdida';
          errors.add('Interrumpido: conexión perdida antes de $label');
          skippedItems.add(label);
          await persistCheckpoint();
          return;
        }

        try {
          _syncEventController.add(
            AutoSyncEvent(
              type: AutoSyncEventType.syncProgress,
              timestamp: DateTime.now(),
              message: label,
              progressCurrent: stepIndex,
              progressTotal: totalSteps,
            ),
          );
          final ejecucion = action();
          if (module.isUpload) {
            subidasEnCurso.add(ejecucion.catchError((_) {}));
          }
          await ejecucion.timeout(_timeoutForModule(module));
          syncedItems.add(label);
          completedModuleNames.add(module.name);
          await persistCheckpoint();
        } on TimeoutException catch (e) {
          print('⏱️ Timeout en módulo $label: $e');
          errors.add('$label: tiempo agotado (posible pérdida de red)');
          final stillOnline = await connectionAlive(probe: true);
          if (!stillOnline) {
            aborted = true;
            abortReason = 'Conexión perdida';
            errors.add('Interrumpido tras timeout en $label');
          }
          await persistCheckpoint();
        } catch (e) {
          print('❌ Error en módulo $label: $e');
          errors.add('$label: $e');
          if (_looksLikeConnectionError(e)) {
            final stillOnline = await connectionAlive(probe: true);
            if (!stillOnline) {
              aborted = true;
              abortReason = 'Conexión perdida';
              errors.add('Interrumpido por red en $label');
            }
          }
          await persistCheckpoint();
        }
      }

      // --- Upload primero (para no perder ventas locales) ---
      // 1) Ventas y egresos de turnos ya abiertos en servidor (y sueltos).
      // 2) Cola de turnos: apertura → ventas → egresos → cierre.
      // Así el cierre no se adelanta a la info del turno. Lo que aún no tiene
      // apertura en servidor lo sube la cola (nunca se cierra sin ellos).
      await run(SyncModule.uploadSales, 'Ventas offline (subir)', () async {
        final n = await _syncOfflineSales();
        if (n > 0) syncedData['offline_sales'] = n;
        final statusN = await _syncOrderStatusChanges();
        if (statusN > 0) {
          syncedData['order_status_changes'] = statusN;
        }
        // Si quedaron ventas con error, el módulo no puede figurar como OK:
        // el diálogo debe mostrar la causa (red/DNS, RPC, tasa, etc.).
        final errs = await _erroresVentasPendientes();
        if (errs.isNotEmpty) {
          throw Exception(
            'Quedan ${errs.length} venta(s) sin subir: '
            '${_resumirErroresVenta(errs, max: 3)}',
          );
        }
      });

      await run(SyncModule.uploadEgresos, 'Egresos offline (subir)', () async {
        final n = await _syncOfflineEgresos();
        if (n > 0) syncedData['offline_egresos'] = n;
      });

      await run(SyncModule.uploadTurno, 'Turnos offline (cola)', () async {
        final result = await _syncOfflineTurnoQueue();
        if ((result['turnos'] as int? ?? 0) > 0) {
          syncedData['offline_turnos'] = result;
        }
        final problema = await _problemaDeCola(result);
        if (problema != null) throw Exception(problema);
      });

      await run(
        SyncModule.uploadShiftWorkers,
        'Trabajadores de turno (subir)',
        () async {
          final n = await ShiftWorkersService.syncPendingOperations();
          if (n > 0) syncedData['shift_workers_synced'] = n;
        },
      );

      await run(
        SyncModule.uploadAdminOps,
        'Admin inventario/productos (subir)',
        () async {
          final n = await AdminInventoryService().syncPendingOps();
          if (n > 0) syncedData['admin_ops_synced'] = n;
        },
      );

      // Antes de descargar, comprobar que lo local ya llegó al servidor.
      if (pideDescargaSensible && !aborted) {
        final faltan = await contarPendientesSubida();
        if (!faltan.vacio) {
          pendientesSinSubir = faltan.describir();
          errors.add(
            'Quedan datos sin subir (${faltan.describir()}): no se '
            'descargaron turno, egresos, órdenes, trabajadores ni productos '
            'para no pisarlos',
          );
        }
      }

      // --- Download ---
      await run(SyncModule.license, 'Licencia', () async {
        final idTienda = await _userPreferencesService.getIdTienda();
        if (idTienda == null) throw Exception('Sin id de tienda');
        final ok = await OfflineLicenseService().fetchAndStoreSignedLicense(
          idTienda,
        );
        if (!ok) throw Exception('No se pudo renovar la licencia firmada');
      });

      await run(SyncModule.storeConfig, 'Configuración de tienda', () async {
        await _syncStoreConfig();
      });

      await run(SyncModule.cxcTpv, 'Solicitudes CxC del TPV', () async {
        await CxcSolicitudService.syncConfig();
      });

      await run(SyncModule.credentials, 'Credenciales', () async {
        syncedData['credentials'] = await _syncCredentials();
      });

      await run(SyncModule.paymentMethods, 'Métodos de pago', () async {
        final methods = await _syncPaymentMethods();
        if (methods.isNotEmpty) {
          syncedData['payment_methods'] = methods;
        }
      });

      await run(SyncModule.promotions, 'Promociones', () async {
        syncedData['promotions'] = await _syncPromotions();
      });

      // Antes de `products`: el catálogo aplica el precio de lista desde esta
      // caché (`PriceListCacheService`), y el bloqueo de venta de D11 la lee.
      await run(SyncModule.priceList, 'Lista de precios del TPV', () async {
        await _syncPriceList();
      });

      await run(SyncModule.categories, 'Categorías', () async {
        syncedData['categories'] = await _syncCategories();
      });

      await run(
        SyncModule.expenseSubcategories,
        'Categorías de gasto',
        () async {
          syncedData['expense_subcategories'] =
              await _syncExpenseSubcategories();
        },
      );

      await run(SyncModule.products, 'Productos', () async {
        syncedData['products'] = await _syncProducts();
        final productsData = syncedData['products'];
        if (productsData is Map<String, dynamic> && productsData.isNotEmpty) {
          await _syncProductPromotions(productsData);
        }
        try {
          final crm = await AdminInventoryService().syncCrmCacheFromServer();
          print(
            '✅ CRM cache admin: ${crm['suppliers']} proveedores, '
            '${crm['customers']} clientes',
          );
        } catch (e) {
          print('⚠️ Sync CRM admin (no bloqueante): $e');
        }
        try {
          final tpv =
              await AdminInventoryService().syncTpvsVendorsAndWarehouses();
          print(
            '✅ TPV cache admin: ${tpv['tpvs']} TPVs, '
            '${tpv['vendors']} vendedores',
          );
        } catch (e) {
          print('⚠️ Sync TPVs/vendedores admin (no bloqueante): $e');
        }
      });

      await run(SyncModule.layouts, 'Ubicaciones / layouts', () async {
        final n = await AdminInventoryService().syncLayoutsFromServer();
        print('✅ Layouts/ubicaciones cacheados: $n');
      });

      await run(SyncModule.turno, 'Turno (bajar)', () async {
        final turnoData = await _syncTurno();
        syncedData['turno'] = turnoData;
        if (turnoData != null) {
          await _userPreferencesService.saveOfflineTurno(turnoData);
        }
        await _syncTurnoResumen();
        await _syncResumenCierre();
      });

      await run(SyncModule.egresos, 'Egresos (bajar)', () async {
        await _syncEgresos();
      });

      await run(SyncModule.orders, 'Órdenes (bajar)', () async {
        await _pullServerOrdersIntoCache();
      });

      await run(SyncModule.shiftWorkers, 'Trabajadores del turno', () async {
        final workers = await ShiftWorkersService.getAvailableWorkers(
          fallbackToCache: false,
        );
        syncedData['available_workers'] =
            workers
                .map(
                  (w) => {
                    'id': w.id,
                    'nombres': w.nombres,
                    'apellidos': w.apellidos,
                    'rol': w.rol,
                    'id_roll': w.idRol,
                  },
                )
                .toList();
      });

      await run(
        SyncModule.defaultCashFund,
        'Cuenta predeterminada de Fondo de Caja',
        () async {
          final storeId = await _userPreferencesService.getIdTienda();
          if (storeId == null) throw Exception('Sin id de tienda');
          final account =
              await Supabase.instance.client
                  .from('dep_dat_banco')
                  .select(FondoCajaMoneda.selectCuenta)
                  .eq('idtienda', storeId)
                  .eq('activo', true)
                  .eq('es_predeterminada_fondo_caja', true)
                  .maybeSingle();
          if (account == null) {
            print(
              '⚠️ Módulo defaultCashFund: no hay cuenta predeterminada activa. '
              'Se omite sin bloquear el resto del sync.',
            );
            // Guardar null explícitamente para limpiar cache si existía una
            // cuenta anterior y ahora está desactivada/elimina.
            syncedData['default_cash_fund'] = null;
            return;
          }
          syncedData['default_cash_fund'] = account;
        },
      );

      // Si abortamos a mitad, marcar el resto del pipeline como omitido.
      if (aborted) {
        for (final m in ordered) {
          if (completedModuleNames.contains(m.name)) continue;
          final label = m.label;
          if (!skippedItems.contains(label) &&
              !syncedItems.any((s) => s.startsWith(label)) &&
              !errors.any((e) => e.startsWith(label))) {
            skippedItems.add(label);
          }
        }
      }

      if (syncedData.isNotEmpty) {
        await _userPreferencesService.mergeOfflineData(syncedData);
        if (syncedData.containsKey('products')) {
          _productDetailService.limpiarCacheDetalle();
        }
      }

      final duration = DateTime.now().difference(startTime);
      final fullyOk = errors.isEmpty && !aborted;
      final isPartial =
          syncedItems.isNotEmpty && (errors.isNotEmpty || aborted);
      final hardFail = syncedItems.isEmpty && (errors.isNotEmpty || aborted);

      if (fullyOk) {
        await _userPreferencesService.clearSyncModulesCheckpoint();
      } else {
        await persistCheckpoint();
      }

      final summary = SyncResult.buildSummary(
        syncedItems: syncedItems,
        errors: errors,
        skippedItems: skippedItems,
        interrupted: aborted,
        abortReason: abortReason,
      );

      _syncEventController.add(
        AutoSyncEvent(
          type:
              hardFail
                  ? AutoSyncEventType.syncFailed
                  : AutoSyncEventType.syncCompleted,
          timestamp: DateTime.now(),
          message: summary,
          duration: duration,
          itemsSynced: syncedItems,
          skippedItems: skippedItems,
          error: fullyOk ? null : errors.join('; '),
          isPartial: isPartial || aborted,
          progressCurrent: totalSteps,
          progressTotal: totalSteps,
        ),
      );

      return SyncResult(
        success: fullyOk,
        interrupted: aborted,
        syncedItems: syncedItems,
        errors: errors,
        skippedItems: skippedItems,
        duration: duration,
        abortReason: abortReason,
      );
    } catch (e) {
      final duration = DateTime.now().difference(startTime);
      errors.add(e.toString());
      if (completedModuleNames.isNotEmpty || syncedItems.isNotEmpty) {
        await _userPreferencesService.saveSyncModulesCheckpoint(
          completedModules: completedModuleNames,
          pendingModules:
              modules
                  .where((m) => !completedModuleNames.contains(m.name))
                  .map((m) => m.name)
                  .toList(),
          errors: errors,
          abortReason: e.toString(),
        );
      }

      final summary = SyncResult.buildSummary(
        syncedItems: syncedItems,
        errors: errors,
        skippedItems: skippedItems,
        interrupted: true,
        abortReason: e.toString(),
      );

      _syncEventController.add(
        AutoSyncEvent(
          type:
              syncedItems.isEmpty
                  ? AutoSyncEventType.syncFailed
                  : AutoSyncEventType.syncCompleted,
          timestamp: DateTime.now(),
          message: summary,
          duration: duration,
          itemsSynced: syncedItems,
          skippedItems: skippedItems,
          error: e.toString(),
          isPartial: syncedItems.isNotEmpty,
        ),
      );
      return SyncResult(
        success: false,
        interrupted: true,
        syncedItems: syncedItems,
        errors: errors,
        skippedItems: skippedItems,
        duration: duration,
        abortReason: e.toString(),
      );
    } finally {
      if (subidasEnCurso.isNotEmpty) {
        try {
          await Future.wait(subidasEnCurso).timeout(_syncTimeout);
        } on TimeoutException {
          print('⚠️ Subidas sin terminar tras ${_syncTimeout.inMinutes} min');
        }
      }
    }
  }

  Duration _timeoutForModule(SyncModule module) {
    switch (module) {
      case SyncModule.products:
        return const Duration(seconds: 120);
      case SyncModule.uploadTurno:
        return const Duration(minutes: 3);
      case SyncModule.uploadSales:
      case SyncModule.orders:
        return const Duration(seconds: 120);
      case SyncModule.layouts:
      case SyncModule.categories:
        return const Duration(seconds: 90);
      default:
        return const Duration(seconds: 60);
    }
  }

  bool _looksLikeConnectionError(Object e) {
    if (e is TimeoutException || e is SocketException) return true;
    final s = e.toString().toLowerCase();
    return s.contains('socket') ||
        s.contains('network') ||
        s.contains('connection') ||
        s.contains('timed out') ||
        s.contains('timeout') ||
        s.contains('failed host lookup') ||
        s.contains('clientexception') ||
        s.contains('connection closed') ||
        s.contains('software caused connection abort') ||
        s.contains('sin red/dns');
  }
}

/// Tipos de eventos de sincronización automática
enum AutoSyncEventType {
  started,
  stopped,
  syncStarted,
  syncProgress, // Evento de progreso durante la sincronización
  syncCompleted,
  syncFailed,
}

/// Evento de sincronización automática
class AutoSyncEvent {
  final AutoSyncEventType type;
  final DateTime timestamp;
  final String message;
  final Duration? duration;
  final List<String>? itemsSynced;
  final List<String>? skippedItems;
  final String? error;

  /// Paso actual (1-based) durante [syncProgress].
  final int? progressCurrent;

  /// Total de pasos del pase actual.
  final int? progressTotal;

  /// True si hubo avance parcial (algunos módulos OK, otros no).
  final bool isPartial;

  AutoSyncEvent({
    required this.type,
    required this.timestamp,
    required this.message,
    this.duration,
    this.itemsSynced,
    this.skippedItems,
    this.error,
    this.progressCurrent,
    this.progressTotal,
    this.isPartial = false,
  });

  double? get progressFraction {
    final c = progressCurrent;
    final t = progressTotal;
    if (c == null || t == null || t <= 0) return null;
    return (c / t).clamp(0.0, 1.0);
  }

  @override
  String toString() {
    return 'AutoSyncEvent(type: $type, timestamp: $timestamp, message: $message, '
        'duration: $duration, itemsSynced: $itemsSynced, error: $error, '
        'progress: $progressCurrent/$progressTotal, partial: $isPartial)';
  }
}

/// Módulos seleccionables para sincronización manual/selectiva.
enum SyncModule {
  // Download
  license,
  storeConfig,
  cxcTpv,
  credentials,
  paymentMethods,
  promotions,
  /// Lista de precios del TPV (`fn_lista_precio_tpv`, D11/D21). Va antes de
  /// `products`: el merge de productos aplica el precio de lista desde esta
  /// caché.
  priceList,
  categories,
  expenseSubcategories,
  products,
  layouts,
  orders,
  turno,
  egresos,
  shiftWorkers,
  defaultCashFund,
  // Upload
  uploadSales,
  uploadEgresos,
  uploadTurno,
  uploadShiftWorkers,
  uploadAdminOps,
}

/// Listas canónicas para UI y sync manual: no inventar subconjuntos a medias.
///
/// `storeConfig` incluye monedas/tasas/política de moneda y satélites
/// (p. ej. combustibles servicentro). No hay módulos aparte para eso.
abstract final class SyncModuleCatalog {
  static const List<SyncModule> uploads = [
    SyncModule.uploadSales,
    SyncModule.uploadEgresos,
    SyncModule.uploadTurno,
    SyncModule.uploadShiftWorkers,
    SyncModule.uploadAdminOps,
  ];

  static const List<SyncModule> downloads = [
    SyncModule.license,
    SyncModule.storeConfig,
    SyncModule.cxcTpv,
    SyncModule.credentials,
    SyncModule.paymentMethods,
    SyncModule.promotions,
    SyncModule.priceList,
    SyncModule.categories,
    SyncModule.expenseSubcategories,
    SyncModule.products,
    SyncModule.layouts,
    SyncModule.turno,
    SyncModule.egresos,
    SyncModule.orders,
    SyncModule.shiftWorkers,
    SyncModule.defaultCashFund,
  ];

  /// Todo el pipeline (subida + bajada). Equivale a [SyncModule.values].
  static Set<SyncModule> get all => {...uploads, ...downloads};

  /// Obligatorios para vender offline. `defaultCashFund` es opcional (la
  /// tienda puede no tenerlo) y no bloquea la activación del modo offline.
  /// `priceList` sí es obligatorio: sin su caché el TPV bloquea la venta (D11).
  static const Set<SyncModule> offlineReadinessRequired = {
    SyncModule.license,
    SyncModule.storeConfig,
    SyncModule.cxcTpv,
    SyncModule.credentials,
    SyncModule.paymentMethods,
    SyncModule.promotions,
    SyncModule.priceList,
    SyncModule.categories,
    SyncModule.products,
    SyncModule.layouts,
    SyncModule.turno,
    SyncModule.egresos,
    SyncModule.orders,
    SyncModule.shiftWorkers,
  };
}

extension SyncModuleX on SyncModule {
  bool get isDownload => switch (this) {
    SyncModule.uploadSales ||
    SyncModule.uploadEgresos ||
    SyncModule.uploadTurno ||
    SyncModule.uploadShiftWorkers ||
    SyncModule.uploadAdminOps => false,
    _ => true,
  };

  bool get isUpload => !isDownload;

  /// Licencia no se puede deseleccionar en la UI de descarga.
  bool get isRequired => this == SyncModule.license;

  String get label => switch (this) {
    SyncModule.license => 'Licencia (obligatoria)',
    SyncModule.storeConfig => 'Configuración de tienda',
    SyncModule.cxcTpv => 'Solicitudes CxC del TPV',
    SyncModule.credentials => 'Credenciales',
    SyncModule.paymentMethods => 'Métodos de pago',
    SyncModule.promotions => 'Promociones',
    SyncModule.priceList => 'Lista de precios del TPV',
    SyncModule.categories => 'Categorías',
    SyncModule.expenseSubcategories => 'Categorías de gasto',
    SyncModule.products => 'Productos',
    SyncModule.layouts => 'Ubicaciones / layouts',
    SyncModule.orders => 'Órdenes',
    SyncModule.turno => 'Turno',
    SyncModule.egresos => 'Egresos',
    SyncModule.shiftWorkers => 'Trabajadores del turno',
    SyncModule.defaultCashFund => 'Cuenta predeterminada de Fondo de Caja',
    SyncModule.uploadSales => 'Ventas offline',
    SyncModule.uploadEgresos => 'Egresos offline',
    SyncModule.uploadTurno => 'Turno (apertura/cierre)',
    SyncModule.uploadShiftWorkers => 'Cambios de trabajadores',
    SyncModule.uploadAdminOps => 'Admin inventario/productos',
  };
}

/// Datos locales que aún no llegaron al servidor.
class PendientesSubida {
  final int ventas;
  final int egresos;
  final int cambiosEstado;
  final int cierresTurno;

  /// Solo en la cuenta global (sin filtrar por turno): aperturas sin subir,
  /// cambios de trabajadores, otras operaciones y operaciones de admin.
  final int aperturasTurno;
  final int cambiosTrabajadores;
  final int otrasOperaciones;
  final int operacionesAdmin;

  const PendientesSubida({
    required this.ventas,
    required this.egresos,
    required this.cambiosEstado,
    required this.cierresTurno,
    this.aperturasTurno = 0,
    this.cambiosTrabajadores = 0,
    this.otrasOperaciones = 0,
    this.operacionesAdmin = 0,
  });

  bool get vacio =>
      ventas == 0 &&
      egresos == 0 &&
      cambiosEstado == 0 &&
      cierresTurno == 0 &&
      aperturasTurno == 0 &&
      cambiosTrabajadores == 0 &&
      otrasOperaciones == 0 &&
      operacionesAdmin == 0;

  String describir() {
    final partes = <String>[
      if (ventas > 0) '$ventas venta(s)',
      if (egresos > 0) '$egresos egreso(s)',
      if (cambiosEstado > 0) '$cambiosEstado cambio(s) de estado',
      if (aperturasTurno > 0) '$aperturasTurno apertura(s) de turno',
      if (cierresTurno > 0) '$cierresTurno cierre(s) de turno',
      if (cambiosTrabajadores > 0)
        '$cambiosTrabajadores cambio(s) de trabajadores',
      if (otrasOperaciones > 0) '$otrasOperaciones otra(s) operación(es)',
      if (operacionesAdmin > 0)
        '$operacionesAdmin operación(es) de inventario/productos',
    ];
    return partes.join(', ');
  }
}

class SyncResult {
  /// True solo si todos los módulos pedidos terminaron sin error.
  final bool success;

  /// True si se cortó el pipeline (red caída, timeout global, etc.).
  final bool interrupted;
  final List<String> syncedItems;
  final List<String> errors;
  final List<String> skippedItems;
  final Duration duration;
  final String? abortReason;

  const SyncResult({
    required this.success,
    required this.syncedItems,
    required this.errors,
    required this.duration,
    this.interrupted = false,
    this.skippedItems = const [],
    this.abortReason,
  });

  bool get isPartial =>
      syncedItems.isNotEmpty && (errors.isNotEmpty || interrupted);

  bool get hasProgress => syncedItems.isNotEmpty;

  String get userSummary => buildSummary(
    syncedItems: syncedItems,
    errors: errors,
    skippedItems: skippedItems,
    interrupted: interrupted,
    abortReason: abortReason,
  );

  static String buildSummary({
    required List<String> syncedItems,
    required List<String> errors,
    required List<String> skippedItems,
    required bool interrupted,
    String? abortReason,
  }) {
    final parts = <String>[];
    if (syncedItems.isNotEmpty) {
      parts.add('OK (${syncedItems.length}): ${syncedItems.join(", ")}');
    }
    if (errors.isNotEmpty) {
      parts.add('Errores (${errors.length}): ${errors.join("; ")}');
    }
    if (skippedItems.isNotEmpty) {
      parts.add(
        'Pendientes (${skippedItems.length}): ${skippedItems.join(", ")}',
      );
    }
    if (interrupted) {
      parts.insert(
        0,
        'Sincronización interrumpida'
        '${abortReason != null ? " ($abortReason)" : ""}',
      );
    } else if (errors.isEmpty && skippedItems.isEmpty) {
      return 'Sincronización completada: ${syncedItems.join(", ")}';
    } else if (syncedItems.isNotEmpty) {
      parts.insert(0, 'Sincronización parcial');
    } else {
      parts.insert(0, 'Sincronización fallida');
    }
    return parts.join(' · ');
  }
}
