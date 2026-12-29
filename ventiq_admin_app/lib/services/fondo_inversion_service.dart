import 'dart:math';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/fdi_inversiones.dart';
import '../models/fondo_inversion.dart';

/// Servicio del módulo Fondo de Inversión.
/// Todas las escrituras pasan por RPCs SECURITY DEFINER (validan rol en
/// servidor); las lecturas estructurales van a las tablas con RLS.
class FondoInversionService {
  static final FondoInversionService _instance =
      FondoInversionService._internal();
  factory FondoInversionService() => _instance;
  FondoInversionService._internal();

  final _supabase = Supabase.instance.client;

  /// Genera una clave de idempotencia (uuid v4). Debe crearse UNA vez por
  /// diálogo/operación y reutilizarse en reintentos.
  String newIdempotencyKey() {
    final r = Random.secure();
    String h(int n) =>
        List.generate(n, (_) => r.nextInt(16).toRadixString(16)).join();
    return '${h(8)}-${h(4)}-4${h(3)}-${(8 + r.nextInt(4)).toRadixString(16)}${h(3)}-${h(12)}';
  }

  /// Adapta lo que captura la UI (monto en moneda destino + T(destino→origen))
  /// al contrato de `fn_fdi_transferir_v2`, que exige `monto_origen` y
  /// T(origen→destino).
  ///
  /// Pura y estática a propósito: es la aritmética que decide cuánto sale del
  /// fondo, así que se prueba sin red ni Supabase.
  static ({double montoOrigen, double tasaOrigenADestino}) adaptarTransferenciaV2({
    required double montoDestino,
    required double tasa,
  }) {
    final t = (!tasa.isFinite || tasa <= 0) ? 1.0 : tasa;
    final monto = double.parse((montoDestino * t).toStringAsFixed(2));
    return (montoOrigen: monto, tasaOrigenADestino: 1 / t);
  }

  Map<String, dynamic> _asMap(dynamic resp) =>
      resp is Map ? Map<String, dynamic>.from(resp) : <String, dynamic>{};

  // ==========================================================================
  // Estructura: conceptos y cuentas
  // ==========================================================================

  Future<List<FdiConcepto>> listConceptos(
    int idTienda, {
    bool soloActivos = false,
  }) async {
    var q = _supabase
        .from('fdi_dat_concepto')
        .select()
        .eq('id_tienda', idTienda);
    if (soloActivos) q = q.eq('activo', true);
    final rows = await q.order('denominacion');
    return (rows as List)
        .map((e) => FdiConcepto.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<List<FdiCuenta>> listCuentas(
    int idTienda, {
    int? idInversor,
    bool soloActivas = false,
  }) async {
    var q = _supabase.from('fdi_dat_cuenta').select().eq('id_tienda', idTienda);
    if (idInversor != null) q = q.eq('id_inversor', idInversor);
    if (soloActivas) q = q.eq('activo', true);
    final rows = await q.order('nombre');
    return (rows as List)
        .map((e) => FdiCuenta.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<FdiConcepto> crearConcepto(
    int idTienda, {
    required String denominacion,
    String? descripcion,
  }) async {
    final row = await _supabase
        .from('fdi_dat_concepto')
        .insert({
          'id_tienda': idTienda,
          'denominacion': denominacion,
          'descripcion': descripcion,
        })
        .select()
        .single();
    return FdiConcepto.fromJson(Map<String, dynamic>.from(row));
  }

  Future<FdiCuenta> crearCuenta(
    int idTienda, {
    required int idInversor,
    required String nombre,
    String? descripcion,
  }) async {
    final row = await _supabase
        .from('fdi_dat_cuenta')
        .insert({
          'id_inversor': idInversor,
          'id_tienda': idTienda,
          'nombre': nombre,
          'descripcion': descripcion,
        })
        .select()
        .single();
    return FdiCuenta.fromJson(Map<String, dynamic>.from(row));
  }

  /// Retiro del dueño. El servidor exige motivo, descripción y saldo.
  Future<Map<String, dynamic>> extraer({
    required int idTienda,
    required int idCuenta,
    required int idMedioPago,
    required String moneda,
    required double monto,
    required String motivo,
    required String descripcion,
    String? idempotencyKey,
  }) async {
    final resp = await _supabase.rpc(
      'fn_fdi_extraer',
      params: {
        'p_id_tienda': idTienda,
        'p_id_cuenta': idCuenta,
        'p_id_medio_pago': idMedioPago,
        'p_moneda': moneda,
        'p_monto': monto,
        'p_motivo': motivo,
        'p_descripcion': descripcion,
        'p_idempotency_key': idempotencyKey,
      },
    );
    return _asMap(resp);
  }

  Future<Map<String, dynamic>> participacionProducto({
    required int idTienda,
    required int idProducto,
  }) async {
    final resp = await _supabase.rpc(
      'fn_fdi_participacion_producto',
      params: {'p_id_tienda': idTienda, 'p_id_producto': idProducto},
    );
    return _asMap(resp);
  }

  Future<void> actualizarConcepto(
    int id, {
    String? denominacion,
    String? descripcion,
    bool? activo,
  }) async {
    final data = <String, dynamic>{
      'updated_at': DateTime.now().toIso8601String(),
    };
    if (denominacion != null) data['denominacion'] = denominacion;
    if (descripcion != null) data['descripcion'] = descripcion;
    if (activo != null) data['activo'] = activo;
    await _supabase.from('fdi_dat_concepto').update(data).eq('id', id);
  }

  Future<void> actualizarCuenta(
    int id, {
    String? nombre,
    String? descripcion,
    bool? activo,
  }) async {
    final data = <String, dynamic>{
      'updated_at': DateTime.now().toIso8601String(),
    };
    if (nombre != null) data['nombre'] = nombre;
    if (descripcion != null) data['descripcion'] = descripcion;
    if (activo != null) data['activo'] = activo;
    await _supabase.from('fdi_dat_cuenta').update(data).eq('id', id);
  }

  /// Borrado solo permitido si la cuenta no tiene saldos ni movimientos;
  /// la FK lo bloquea en base de datos de todas formas.
  Future<bool> cuentaTieneMovimientos(int idCuenta) async {
    final rows = await _supabase
        .from('fdi_dat_movimiento')
        .select('id')
        .eq('id_cuenta', idCuenta)
        .limit(1);
    return (rows as List).isNotEmpty;
  }

  Future<void> eliminarCuenta(int id) async {
    await _supabase.from('fdi_dat_cuenta').delete().eq('id', id);
  }

  /// Eliminar concepto — solo si no tiene cuentas (la FK bloquea de todas
  /// formas, la UI lo valida antes).
  Future<void> eliminarConcepto(int id) async {
    await _supabase.from('fdi_dat_concepto').delete().eq('id', id);
  }

  // ==========================================================================
  // Config
  // ==========================================================================

  Future<List<Map<String, dynamic>>> listInversores(int idTienda) async {
    final rows = await _supabase
        .from('fdi_dat_inversor')
        .select()
        .eq('id_tienda', idTienda)
        .order('id');
    return rows.map((r) => Map<String, dynamic>.from(r)).toList();
  }

  Future<void> guardarInversor(
    int idTienda, {
    int? id,
    required String nombre,
    required double porcentaje,
    required bool activo,
  }) async {
    await _supabase.rpc(
      'fn_fdi_guardar_inversor',
      params: {
        'p_id_tienda': idTienda,
        'p_id': id,
        'p_nombre': nombre,
        'p_porcentaje': porcentaje,
        'p_activo': activo,
      },
    );
  }

  Future<List<Map<String, dynamic>>> historialInversores(
    int idTienda, {
    DateTime? desde,
    DateTime? hasta,
  }) async {
    final rows = await _supabase.rpc(
      'fn_fdi_historial_inversores',
      params: {
        'p_id_tienda': idTienda,
        'p_desde': desde?.toIso8601String().split('T').first,
        'p_hasta': hasta?.toIso8601String().split('T').first,
      },
    );
    return (rows as List)
        .map((r) => Map<String, dynamic>.from(r as Map))
        .toList();
  }

  /// Observaciones de movimientos que acreditan retorno de inversión
  /// (no ganancia) en la cuenta de cada inversor.
  static const _obsInversionLiquidacion = [
    'Inversión de liquidación al fondo del inversor',
    'Devolución de capital de la liquidación general',
  ];

  /// Capital devuelto y ganancia repartida de una liquidación, por inversor.
  ///
  /// La ganancia sale de `fdi_dat_inversor_reparto`. La inversión, en el flujo
  /// actual, se acredita como movimientos a la cuenta de cada inversor
  /// (`destinos_capital.depositos`); `fdi_dat_inversor_devolucion` solo aplica
  /// cuando hubo devolución FIFO explícita.
  Future<({
    List<Map<String, dynamic>> capital,
    List<Map<String, dynamic>> ganancia,
  })> distribucionLiquidacion({
    required int idTienda,
    required int idLiquidacion,
    DateTime? desde,
    DateTime? hasta,
  }) async {
    final results = await Future.wait([
      historialInversores(idTienda, desde: desde, hasta: hasta),
      _supabase
          .from('fdi_dat_inversor_devolucion')
          .select(
            'id_inversor, nombre_snapshot, moneda, monto, destino, '
            'id_cuenta, id_medio_pago',
          )
          .eq('id_tienda', idTienda)
          .eq('id_liquidacion', idLiquidacion),
      _supabase
          .from('fdi_dat_movimiento')
          .select('id_cuenta, moneda, monto, observacion')
          .eq('id_liquidacion', idLiquidacion)
          .inFilter('observacion', _obsInversionLiquidacion),
      listCuentas(idTienda),
      listInversores(idTienda),
    ]);
    final ganancia = (results[0] as List<Map<String, dynamic>>)
        .where((r) => (r['id_liquidacion'] as num?)?.toInt() == idLiquidacion)
        .toList();
    final devoluciones = ((results[1] as List?) ?? [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    if (devoluciones.isNotEmpty) {
      return (capital: devoluciones, ganancia: ganancia);
    }

    final cuentas = results[3] as List<FdiCuenta>;
    final inversores = results[4] as List<Map<String, dynamic>>;
    final nombreDe = <int, String>{
      for (final i in inversores)
        if ((i['id'] as num?) != null)
          (i['id'] as num).toInt(): i['nombre']?.toString() ?? 'Inversor',
    };
    final inversorDeCuenta = <int, int>{
      for (final c in cuentas)
        if (c.idInversor != null) c.id: c.idInversor!,
    };

    final capital = <Map<String, dynamic>>[];
    for (final raw in (results[2] as List?) ?? const []) {
      final m = Map<String, dynamic>.from(raw as Map);
      final idCuenta = (m['id_cuenta'] as num?)?.toInt();
      final idInversor = idCuenta == null ? null : inversorDeCuenta[idCuenta];
      if (idInversor == null) continue;
      final moneda = m['moneda']?.toString() ?? '';
      final monto = (m['monto'] as num?)?.toDouble() ?? 0;
      if (moneda.isEmpty || monto == 0) continue;
      capital.add({
        'id_inversor': idInversor,
        'nombre_snapshot': nombreDe[idInversor] ?? 'Inversor',
        'moneda': moneda,
        'monto': monto,
        'id_cuenta': idCuenta,
        'destino': 'cuenta',
      });
    }
    return (capital: capital, ganancia: ganancia);
  }

  Future<void> pagarInversor(int idReparto, String referencia) async {
    await _supabase.rpc(
      'fn_fdi_pagar_inversor',
      params: {'p_id_reparto': idReparto, 'p_referencia': referencia},
    );
  }

  Future<({
    List<Map<String, dynamic>> saldos,
    List<Map<String, dynamic>> movimientos,
  })> cuentaCorrienteInversores(int idTienda) async {
    final res = await _supabase.rpc(
      'fn_fdi_cuenta_corriente_inversores',
      params: {'p_id_tienda': idTienda},
    );
    final map = Map<String, dynamic>.from(res as Map);
    final saldos = (map['saldos'] as List? ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    final movimientos = (map['movimientos'] as List? ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    return (saldos: saldos, movimientos: movimientos);
  }

  Future<Map<String, dynamic>> registrarPagoInversor({
    required int idTienda,
    required int idInversor,
    required String moneda,
    required double monto,
    required String referencia,
    String? observacion,
    String? idempotencyKey,
  }) async {
    final res = await _supabase.rpc(
      'fn_fdi_registrar_pago_inversor',
      params: {
        'p_id_tienda': idTienda,
        'p_id_inversor': idInversor,
        'p_moneda': moneda,
        'p_monto': monto,
        'p_referencia': referencia,
        'p_observacion': observacion,
        'p_idempotency_key': idempotencyKey,
      },
    );
    return Map<String, dynamic>.from(res as Map);
  }

  Future<int> getDiasAlertaRevision(int idTienda) async {
    final row = await _supabase
        .from('fdi_dat_config')
        .select('dias_alerta_revision')
        .eq('id_tienda', idTienda)
        .maybeSingle();
    return (row?['dias_alerta_revision'] as num?)?.toInt() ?? 15;
  }

  Future<void> setDiasAlertaRevision(int idTienda, int dias) async {
    await _supabase.from('fdi_dat_config').upsert({
      'id_tienda': idTienda,
      'dias_alerta_revision': dias,
      'updated_at': DateTime.now().toIso8601String(),
    });
  }

  // ==========================================================================
  // Liquidación
  // ==========================================================================

  Future<FdiVentasPeriodo> ventasPorMedioMoneda({
    required int idTienda,
    required DateTime? desde,
    required DateTime? hasta,
    required String modo,
  }) async {
    String? d(DateTime? x) => x?.toIso8601String().split('T').first;
    final resp = await _supabase.rpc(
      'fn_fdi_ventas_por_medio_moneda',
      params: {
        'p_id_tienda': idTienda,
        'p_desde': d(desde),
        'p_hasta': d(hasta),
        'p_modo': modo,
      },
    );
    return FdiVentasPeriodo.fromJson(_asMap(resp));
  }

  /// Aportes vigentes de la tienda. El peso de cada inversor es lo que puso.
  Future<List<Map<String, dynamic>>> listAportes(int idTienda) async {
    final rows = await _supabase
        .from('fdi_dat_compra_aporte')
        .select('id_inversor, moneda, monto, monto_eq_total, estado')
        .eq('id_tienda', idTienda)
        .eq('estado', 'aportado');
    return (rows as List)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  /// Capital a devolver y pendiente acumulado del periodo. No escribe.
  Future<Map<String, dynamic>> previewLiquidacionGeneral({
    required int idTienda,
    required DateTime desde,
    required DateTime hasta,
    required String modo,
  }) async {
    String d(DateTime x) => x.toIso8601String().split('T').first;
    final resp = await _supabase.rpc(
      'fn_fdi_liquidacion_general_preview',
      params: {
        'p_id_tienda': idTienda,
        'p_desde': d(desde),
        'p_hasta': d(hasta),
        'p_modo': modo,
      },
    );
    return _asMap(resp);
  }

  /// [detalle]: lista de pagos, o {pagos, destinos_capital, destinos_ganancia}.
  Future<Map<String, dynamic>> crearLiquidacion({
    required int idTienda,
    required DateTime desde,
    required DateTime hasta,
    required String modo,
    required int idCuentaDestino,
    required Object detalle,
    double? tasaValidacion,
    bool confirmarDiferencia = false,
    String? observacion,
    String? idempotencyKey,
    bool repartirIgual = false,
  }) async {
    String d(DateTime x) => x.toIso8601String().split('T').first;
    final resp = await _supabase.rpc(
      'fn_fdi_crear_liquidacion',
      params: {
        'p_id_tienda': idTienda,
        'p_desde': d(desde),
        'p_hasta': d(hasta),
        'p_modo': modo,
        'p_id_cuenta_destino': idCuentaDestino,
        'p_detalle': detalle,
        'p_tasa_validacion': tasaValidacion,
        'p_confirmar_diferencia': confirmarDiferencia,
        'p_observacion': observacion,
        'p_idempotency_key': idempotencyKey,
        'p_repartir_igual': repartirIgual,
      },
    );
    return _asMap(resp);
  }

  Future<List<FdiLiquidacion>> listLiquidaciones(
    int idTienda, {
    DateTime? desde,
    DateTime? hasta,
  }) async {
    String? d(DateTime? x) => x?.toIso8601String().split('T').first;
    final resp = await _supabase.rpc(
      'fn_fdi_liquidaciones',
      params: {
        'p_id_tienda': idTienda,
        'p_desde': d(desde),
        'p_hasta': d(hasta),
      },
    );
    return ((resp as List?) ?? [])
        .map(
          (e) => FdiLiquidacion.fromJson(Map<String, dynamic>.from(e as Map)),
        )
        .toList();
  }

  Future<Map<String, dynamic>> ajusteCorreccionLiquidacion({
    required int idTienda,
    required int idLiquidacion,
    required int idMedioPago,
    required String moneda,
    required double monto,
    required String motivo,
    String? idempotencyKey,
  }) async {
    final resp = await _supabase.rpc(
      'fn_fdi_ajuste_correccion_liquidacion',
      params: {
        'p_id_tienda': idTienda,
        'p_id_liquidacion': idLiquidacion,
        'p_id_medio_pago': idMedioPago,
        'p_moneda': moneda,
        'p_monto': monto,
        'p_motivo': motivo,
        'p_idempotency_key': idempotencyKey,
      },
    );
    return _asMap(resp);
  }

  // ==========================================================================
  // Saldos y movimientos
  // ==========================================================================

  /// Capital invertido: compras por recoger e inventario a costo real.
  Future<FdiInversionesResumen> inversionesResumen(int idTienda) async {
    final resp = await _supabase.rpc(
      'fn_fdi_inversiones_resumen',
      params: {'p_id_tienda': idTienda},
    );
    return FdiInversionesResumen.fromJson(_asMap(resp));
  }

  Future<FdiSaldosResult> saldos(int idTienda) async {
    final resp = await _supabase.rpc(
      'fn_fdi_saldos',
      params: {'p_id_tienda': idTienda},
    );
    return FdiSaldosResult.fromJson(_asMap(resp));
  }

  Future<List<FdiMovimiento>> movimientos(
    int idTienda, {
    DateTime? desde,
    DateTime? hasta,
    int? idConcepto,
    int? idCuenta,
    int? idMedioPago,
    String? moneda,
    String? tipo,
    int limite = 500,
  }) async {
    String? d(DateTime? x) => x?.toIso8601String().split('T').first;
    final resp = await _supabase.rpc(
      'fn_fdi_movimientos',
      params: {
        'p_id_tienda': idTienda,
        'p_desde': d(desde),
        'p_hasta': d(hasta),
        'p_id_concepto': idConcepto,
        'p_id_cuenta': idCuenta,
        'p_id_medio_pago': idMedioPago,
        'p_moneda': moneda,
        'p_tipo': tipo,
        'p_limite': limite,
      },
    );
    return ((resp as List?) ?? [])
        .map((e) => FdiMovimiento.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  // ==========================================================================
  // Transferencias
  // ==========================================================================

  Future<Map<String, dynamic>> transferir({
    required int idTienda,
    required int idCuentaOrigen,
    required int idMedioPagoOrigen,
    required String monedaOrigen,
    required int idCuentaDestino,
    required int idMedioPagoDestino,
    required String monedaDestino,
    required double montoDestino,
    double tasa = 1,
    double porcentajeCosto = 0,
    int? idTransferenciaCorregida,
    String? observacion,
    String? idempotencyKey,
  }) async {
    // v2 exige el par explícito T(origen→destino) = unidades de destino por 1
    // unidad de origen. La UI sigue hablando en monto destino y tasa
    // T(destino→origen); el adaptador hace la conversión y es una función pura
    // con su propio test.
    // Ventaja sobre la v1: la v2 valida la tasa contra la última transferencia
    // del mismo par (±20 %) y guarda la inversa desnormalizada.
    final adaptada = adaptarTransferenciaV2(
      montoDestino: montoDestino,
      tasa: tasa,
    );
    final resp = await _supabase.rpc(
      'fn_fdi_transferir_v2',
      params: {
        'p_id_tienda': idTienda,
        'p_id_cuenta_origen': idCuentaOrigen,
        'p_id_medio_pago_origen': idMedioPagoOrigen,
        'p_moneda_origen': monedaOrigen,
        'p_id_cuenta_destino': idCuentaDestino,
        'p_id_medio_pago_destino': idMedioPagoDestino,
        'p_moneda_destino': monedaDestino,
        'p_monto_origen': adaptada.montoOrigen,
        'p_tasa_origen_a_destino': adaptada.tasaOrigenADestino,
        'p_porcentaje_costo': porcentajeCosto,
        'p_id_transferencia_corregida': idTransferenciaCorregida,
        'p_observacion': observacion,
        'p_idempotency_key': idempotencyKey,
      },
    );
    return _asMap(resp);
  }

  Future<List<FdiTransferencia>> listTransferencias(int idTienda) async {
    final rows = await _supabase
        .from('fdi_dat_transferencia')
        .select()
        .eq('id_tienda', idTienda)
        .order('created_at', ascending: false);
    return (rows as List)
        .map(
          (e) => FdiTransferencia.fromJson(Map<String, dynamic>.from(e as Map)),
        )
        .toList();
  }

  // ==========================================================================
  // Ingreso manual y ajuste
  // ==========================================================================

  Future<Map<String, dynamic>> ingresoManual({
    required int idTienda,
    required int idCuenta,
    required int idMedioPago,
    required String moneda,
    required double monto,
    DateTime? fecha,
    String? motivo,
    String? idempotencyKey,
  }) async {
    final resp = await _supabase.rpc(
      'fn_fdi_ingreso_manual',
      params: {
        'p_id_tienda': idTienda,
        'p_id_cuenta': idCuenta,
        'p_id_medio_pago': idMedioPago,
        'p_moneda': moneda,
        'p_monto': monto,
        'p_fecha': fecha?.toIso8601String().split('T').first,
        'p_motivo': motivo,
        'p_idempotency_key': idempotencyKey,
      },
    );
    return _asMap(resp);
  }

  Future<Map<String, dynamic>> ajuste({
    required int idTienda,
    required int idCuenta,
    required int idMedioPago,
    required String moneda,
    required double monto,
    required String motivo,
    String? idempotencyKey,
  }) async {
    final resp = await _supabase.rpc(
      'fn_fdi_ajuste',
      params: {
        'p_id_tienda': idTienda,
        'p_id_cuenta': idCuenta,
        'p_id_medio_pago': idMedioPago,
        'p_moneda': moneda,
        'p_monto': monto,
        'p_motivo': motivo,
        'p_idempotency_key': idempotencyKey,
      },
    );
    return _asMap(resp);
  }

  /// Descuenta saldo del fondo hacia un destino que no es inversión.
  Future<Map<String, dynamic>> gasto({
    required int idTienda,
    required int idCuenta,
    required int idMedioPago,
    required String moneda,
    required double monto,
    required String destino,
    String? motivo,
    String? idempotencyKey,
  }) async {
    final resp = await _supabase.rpc(
      'fn_fdi_gasto',
      params: {
        'p_id_tienda': idTienda,
        'p_id_cuenta': idCuenta,
        'p_id_medio_pago': idMedioPago,
        'p_moneda': moneda,
        'p_monto': monto,
        'p_destino': destino,
        'p_motivo': motivo,
        'p_idempotency_key': idempotencyKey,
      },
    );
    return _asMap(resp);
  }

  // ==========================================================================
  // Inversiones — LEGADO DE SOLO LECTURA
  // ==========================================================================
  //
  // `fdi_dat_inversion` quedó congelada como legado del carril B: el módulo de
  // compras no la usa. Desde aquí solo se consulta.
  //
  // Los métodos de escritura del legado (`crearInversion`,
  // `cambiarEstadoInversion`, `resolverRevision`) se retiraron a propósito en
  // la fase 8, junto con el alta en la UI: el dinero del fondo se compromete
  // ahora desde Compras (reserva y pago) y los aportes de inversores desde el
  // detalle de cada compra. Sin métodos aquí no hay forma de reintroducir una
  // escritura por accidente. La tabla y sus RPC
  // (`fn_fdi_crear_inversion`, `fn_fdi_cambiar_estado_inversion`,
  // `fn_fdi_inversion_anular`, `fn_fdi_recalcular_inversion`) siguen existiendo
  // porque otra app o una consulta manual pueden necesitarlas; la app no las
  // llama.

  /// Listado de inversiones del legado (solo lectura).
  Future<List<FdiInversion>> listInversiones(
    int idTienda, {
    String? estado,
    bool soloRevision = false,
  }) async {
    final resp = await _supabase.rpc(
      'fn_fdi_inversiones',
      params: {
        'p_id_tienda': idTienda,
        'p_estado': estado,
        'p_solo_revision': soloRevision,
      },
    );
    return ((resp as List?) ?? [])
        .map((e) => FdiInversion.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  /// Detalle del legado (fuentes, recepciones vinculadas e historial de
  /// estados). Solo lectura: el diálogo de la app lo muestra y nada más.
  Future<Map<String, dynamic>> detalleInversion(int idInversion) async {
    final resp = await _supabase.rpc(
      'fn_fdi_detalle_inversion',
      params: {'p_id_inversion': idInversion},
    );
    return _asMap(resp);
  }

  /// Vincula una recepción ya registrada a una inversión.
  /// Devuelve status `requires_confirmation`/`exceso_recepcion` si supera el
  /// total esperado — reintentar con [confirmarExceso] = true tras confirmar
  /// en UI.
  ///
  /// Se conserva aunque el alta del legado esté retirada: lo usa la recepción
  /// financiada con el fondo (`inventory_reception_screen.dart`), que vincula
  /// la operación a una inversión ya existente. No se ofrece desde la pestaña
  /// «Inversiones».
  Future<Map<String, dynamic>> vincularRecepcion({
    required int idOperacion,
    required int idInversion,
    required double monto,
    required String moneda,
    double tasaARef = 1,
    bool confirmarExceso = false,
  }) async {
    final resp = await _supabase.rpc(
      'fn_fdi_vincular_recepcion',
      params: {
        'p_id_operacion': idOperacion,
        'p_id_inversion': idInversion,
        'p_monto': monto,
        'p_moneda': moneda,
        'p_tasa_a_ref': tasaARef,
        'p_confirmar_exceso': confirmarExceso,
      },
    );
    return _asMap(resp);
  }

  // ==========================================================================
  // Catálogos de apoyo
  // ==========================================================================

  /// Medios de pago globales (app_nom_medio_pago).
  Future<List<Map<String, dynamic>>> listMediosPago() async {
    final rows = await _supabase
        .from('app_nom_medio_pago')
        .select('id, denominacion, es_efectivo, es_digital')
        .eq('es_activo', true)
        .order('id');
    return (rows as List)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  /// Monedas activas de la nomenclatura global.
  Future<List<String>> listMonedas() async {
    final rows = await _supabase
        .from('monedas')
        .select('codigo')
        .eq('activo', true)
        .order('codigo');
    return (rows as List)
        .map((e) => (e['codigo']?.toString() ?? '').trim())
        .where((c) => c.isNotEmpty)
        .toList();
  }
}
